#include "Elite/CodeGen/CodeGen.h"
#include "Translater/IRTranslate.h"
#include <llvm/IR/IRBuilder.h>
#include <llvm/IR/Verifier.h>
#include <llvm/Support/raw_ostream.h>
#include <unordered_map>
#include <algorithm>
#include <limits>

namespace Elite::CodeGen {
namespace {
using namespace IR;
using Value = llvm::Value;
using Block = llvm::BasicBlock;

[[noreturn]] void fail(const IRNode& node, const std::string& message) {
    throw std::invalid_argument("IR node " + std::to_string(node.id) + ": " + message);
}

bool signedInt(const Type& t) {
    auto* i = dynamic_cast<const IntegerType*>(&t);
    return i && i->isSigned;
}

class Generator {
    llvm::Module& module;
    llvm::IRBuilder<> b;
    std::unordered_map<const FunctionSymbol*, llvm::Function*> functions;
    std::unordered_map<const VariableSymbol*, Value*> slots;
    std::unordered_map<const FunctionSymbol*, const FunctionDecl*> closures;
    std::unordered_map<const FunctionSymbol*, llvm::Function*> adapters;
    struct Loop { Block* exit; Block* next; };
    std::unordered_map<const LabelSymbol*, Loop> loops;
    const FunctionSymbol* current = nullptr;

    // Resolve nominal identity once per module. Pointer fields never recurse into
    // their pointee. An opaque record reached by value is an illegal layout cycle.
    std::unordered_map<const TypeSymbol*, llvm::StructType*> records;

    std::uint64_t maxBytes() const {
        // Object sizes must fit a signed GEP index and LLVM's fixed bit count.
        const auto bits = std::min(61u, module.getDataLayout().getIndexSizeInBits(0) - 1);
        return (std::uint64_t{1} << bits) - 1;
    }

    llvm::StructType* record(const StructDecl& decl) {
        if (auto it = records.find(&decl.record); it != records.end()) {
            if (it->second->isOpaque()) fail(decl, "recursive struct layout");
            return it->second;
        }
        auto* result = llvm::StructType::create(b.getContext(), decl.record.name);
        records.emplace(&decl.record, result);
        std::vector<llvm::Type*> fields;
        const auto& dl = module.getDataLayout();
        std::uint64_t bytes = 0;
        for (auto* field : decl.fields) {
            auto* element = type(field->type);
            if (!llvm::StructType::isValidElementType(element) || !element->isSized())
                fail(*field, "unsized struct field");
            // Bound the running size before LLVM computes offsets and bit sizes.
            bytes = llvm::alignTo(bytes, dl.getABITypeAlign(element));
            auto size = dl.getTypeAllocSize(element).getFixedValue();
            if (bytes > maxBytes() || size > maxBytes() - bytes)
                fail(*field, "struct layout overflow");
            bytes += size;
            fields.push_back(element);
        }
        result->setBody(fields, false);
        if (dl.getTypeAllocSize(result).getFixedValue() > maxBytes())
            fail(decl, "struct layout overflow");
        return result;
    }

    const StructDecl& definition(const Type& t) {
        auto* record = dynamic_cast<const StructType*>(&t);
        if (!record || !record->arguments.empty()) fail(t, "expected concrete struct");
        return t.context.definition(record->symbol);
    }

    llvm::Type* type(const Type& t) {
        switch (t.kind) {
        case TypeKind::Struct: return record(definition(t));
        case TypeKind::Array: {
            auto* array = dynamic_cast<const ArrayType*>(&t);
            if (!array) fail(t, "invalid array type");
            auto* element = type(array->element);
            if (!llvm::ArrayType::isValidElementType(element) || !element->isSized())
                fail(t, "unsized array element");
            const auto stride = module.getDataLayout().getTypeAllocSize(element).getFixedValue();
            if (stride && array->length > maxBytes() / stride)
                fail(t, "array layout overflow");
            return llvm::ArrayType::get(element, array->length);
        }
        case TypeKind::Void: return b.getVoidTy();
        case TypeKind::Enum: return b.getInt32Ty();
        case TypeKind::Bool: return b.getInt1Ty();
        case TypeKind::Function:
            return llvm::StructType::get(b.getPtrTy(), environmentType());
        case TypeKind::String:
        case TypeKind::HeapArray:
        case TypeKind::Pointer:
        case TypeKind::Reference: return b.getPtrTy();
        case TypeKind::Integer:
            if (auto* i = dynamic_cast<const IntegerType*>(&t)) {
                if (i->bits == 8 || i->bits == 16 || i->bits == 32 || i->bits == 64)
                    return b.getIntNTy(i->bits);
            }
            break;
        case TypeKind::Float:
            if (auto* f = dynamic_cast<const FloatType*>(&t)) {
                if (f->bits == 32) return b.getFloatTy();
                if (f->bits == 64) return b.getDoubleTy();
            }
            break;
        default: break;
        }
        fail(t, "unsupported scalar type or width");
    }

    llvm::FunctionType* signature(const FunctionType& sig, bool environment = false) {
        auto abiType = [&](const Type& t) {
            auto* ty = type(t);
            if (sig.convention == Convention::C && ty->isAggregateType())
                fail(t, "C aggregate by value requires target ABI classification");
            return ty;
        };
        std::vector<llvm::Type*> args;
        for (auto* p : sig.parameters) {
            if (!p || p->kind == TypeKind::Void) fail(sig, "invalid parameter type");
            args.push_back(abiType(*p));
        }
        if (environment) args.push_back(b.getPtrTy());
        return llvm::FunctionType::get(abiType(sig.result), args, false);
    }

    // Narrow scalar ABI attributes belong on both declarations and call sites.
    template<class F>
    void convention(F& fn, const FunctionType& sig) {
        fn.setCallingConv(llvm::CallingConv::C);
        if (sig.convention != Convention::C) return;
        auto extend = [&](const Type& t, unsigned index) {
            auto* ty = type(t);
            if (ty->isIntegerTy() && ty->getIntegerBitWidth() < 32)
                fn.addAttributeAtIndex(index, llvm::Attribute::get(b.getContext(), signedInt(t) ? llvm::Attribute::SExt
                                                          : llvm::Attribute::ZExt));
        };
        extend(sig.result, llvm::AttributeList::ReturnIndex);
        for (unsigned i = 0; i < sig.parameters.size(); ++i)
            extend(*sig.parameters[i], llvm::AttributeList::FirstArgIndex + i);
    }

    llvm::Function* function(const FunctionSymbol& f) {
        auto it = functions.find(&f);
        if (it == functions.end()) fail(f, "undeclared function " + f.name);
        return it->second;
    }

    Block* block(const char* name) {
        return Block::Create(b.getContext(), name, function(*current));
    }
    bool done() { return b.GetInsertBlock()->hasTerminator(); }

    void bind(const VariableSymbol& v, Value* init) {
        if (v.type.kind == TypeKind::Void || slots.contains(&v))
            fail(v, "invalid variable " + v.name);
        // Allocate once even when a declaration executes inside a loop.
        auto& entry = function(*current)->getEntryBlock();
        llvm::IRBuilder<> alloc(&entry, entry.begin());
        auto* slot = alloc.CreateAlloca(type(v.type), nullptr, v.name + ".addr");
        slots.emplace(&v, slot);
        if (init) b.CreateStore(init, slot);
    }

    void guard(Value* valid, const char* reason) {
        if (auto c = llvm::dyn_cast<llvm::ConstantInt>(valid); c && c->isOne()) return;
        auto* ok = block("checked");
        auto* trap = block(reason);
        b.CreateCondBr(valid, ok, trap);
        b.SetInsertPoint(trap);
        b.CreateIntrinsic(llvm::Intrinsic::trap, {});
        b.CreateUnreachable();
        b.SetInsertPoint(ok);
    }

    // A heap array points at its allocation base. The header stores total
    // length followed by each extent, then padding for the element ABI.
    uint64_t headerSize(llvm::Type* element, size_t rank) {
        if (!rank) return 0;
        return llvm::alignTo(8 * (rank + 1), module.getDataLayout().getABITypeAlign(element));
    }

    Value* buffer(llvm::Type* element, llvm::ArrayRef<Value*> shape) {
        const auto& layout = module.getDataLayout();
        auto stride = std::max<uint64_t>(1, layout.getTypeAllocSize(element).getFixedValue());
        auto header = headerSize(element, shape.size());
        auto* limit = b.getInt64((maxBytes() - header) / stride);
        Value* total = b.getInt64(1);
        for (auto* n : shape) {
            guard(b.CreateICmpULE(n, limit), "invalid.length");
            auto* divisor = b.CreateSelect(b.CreateIsNull(n), b.getInt64(1), n);
            guard(b.CreateICmpULE(total, b.CreateUDiv(limit, divisor)), "array.overflow");
            total = b.CreateMul(total, n);
        }
        auto* bytes = b.CreateAdd(b.getInt64(header), b.CreateMul(total, b.getInt64(stride)));
        auto* word = layout.getIntPtrType(b.getContext());
        auto callocFn = module.getOrInsertFunction("calloc", b.getPtrTy(), word, word);
        auto* ptr = b.CreateCall(callocFn, {llvm::ConstantInt::get(word, 1), b.CreateZExtOrTrunc(bytes, word)});
        guard(b.CreateIsNotNull(ptr), "allocation.failed");
        if (header) {
            b.CreateStore(total, ptr);
            for (size_t i = 0; i < shape.size(); ++i)
                b.CreateStore(shape[i], b.CreateInBoundsGEP(b.getInt64Ty(), ptr, b.getInt64(i + 1)));
        }
        return ptr;
    }

    Value* allocate(const AllocateExpr& x) {
        std::vector<Value*> shape;
        for (auto dim : x.dimensions)
            shape.push_back(b.CreateIntCast(value(*dim), b.getInt64Ty(), signedInt(dim->type)));
        auto* element = type(x.element);
        auto row = dynamic_cast<const HeapArrayType*>(&x.element);
        if (!row) {
            auto* ptr = buffer(element, shape);
            if (x.initial) b.CreateStore(value(*x.initial), ptr);
            return ptr;
        }

        // Both dimensions are evaluated once, even when there are no rows.
        auto* cell = type(row->element);
        auto stride = std::max<uint64_t>(1, module.getDataLayout().getTypeAllocSize(cell).getFixedValue());
        guard(b.CreateICmpULE(shape.at(1), b.getInt64((maxBytes() - headerSize(cell, 1)) / stride)),
              "invalid.columns");
        auto* ptr = buffer(element, {shape[0]});
        auto* data = b.CreateInBoundsGEP(b.getInt8Ty(), ptr, b.getInt64(headerSize(element, 1)));
        auto* start = b.GetInsertBlock();
        auto* test = block("rows.test");
        auto* body = block("rows.init");
        auto* end = block("rows.done");
        b.CreateBr(test);
        b.SetInsertPoint(test);
        auto* i = b.CreatePHI(b.getInt64Ty(), 2);
        i->addIncoming(b.getInt64(0), start);
        b.CreateCondBr(b.CreateICmpULT(i, shape[0]), body, end);
        b.SetInsertPoint(body);
        auto* cells = buffer(cell, {shape[1]});
        b.CreateStore(cells, b.CreateInBoundsGEP(element, data, i));
        i->addIncoming(b.CreateAdd(i, b.getInt64(1)), b.GetInsertBlock());
        b.CreateBr(test);
        b.SetInsertPoint(end);
        return ptr;
    }

    Value* address(const PlaceExpr& p) {
        if (auto* field = dynamic_cast<const FieldRefExpr*>(&p)) {
            const auto& decl = definition(field->object.type);
            auto it = std::find(decl.fields.begin(), decl.fields.end(), &field->field);
            if (it == decl.fields.end()) fail(p, "field not in record");
            return b.CreateStructGEP(record(decl), address(field->object),
                                     static_cast<unsigned>(it - decl.fields.begin()), field->field.name);
        }
        if (auto* tmp = dynamic_cast<const MaterializeExpr*>(&p)) {
            auto& entry = function(*current)->getEntryBlock();
            llvm::IRBuilder<> alloc(&entry, entry.begin());
            auto* slot = alloc.CreateAlloca(type(tmp->type), nullptr, "temporary");
            b.CreateStore(value(tmp->value), slot);
            return slot;
        }
        if (auto* item = dynamic_cast<const IndexExpr*>(&p)) {
            auto* array = dynamic_cast<const ArrayType*>(&item->object.type);
            const auto rank = item->indices.size();
            auto* heap = dynamic_cast<const HeapArrayType*>(&item->object.type);
            if ((!array && !heap) || &(heap ? heap->element : array->element) != &p.type ||
                (rank != 1 && rank != (heap ? heap->rank : array->shape.size())))
                fail(p, "invalid array projection");
            Value* base = address(item->object);
            if (heap) {
                base = b.CreateLoad(b.getPtrTy(), base);
                guard(b.CreateIsNotNull(base), "null.array");
            }
            Value* index = b.getInt64(0);
            for (size_t axis = 0; axis < rank; ++axis) {
                auto* coord = item->indices[axis];
                if (!coord || coord->type.kind != TypeKind::Integer) fail(p, "invalid array index");
                Value* extent;
                if (heap) {
                    auto* offset = b.getInt64(rank == 1 ? 0 : axis + 1);
                    extent = b.CreateLoad(b.getInt64Ty(), b.CreateInBoundsGEP(b.getInt64Ty(), base, offset));
                } else {
                    extent = b.getInt64(rank == 1 ? array->length : array->shape[axis]);
                }
                auto* part = b.CreateIntCast(value(*coord), b.getInt64Ty(), signedInt(coord->type));
                // Unsigned comparison also rejects sign-extended negative indices.
                guard(b.CreateICmpULT(part, extent), "index.out.of.bounds");
                index = b.CreateAdd(b.CreateMul(index, extent), part);
            }
            if (heap) {
                auto* element = type(heap->element);
                auto* data = b.CreateInBoundsGEP(b.getInt8Ty(), base, b.getInt64(headerSize(element, heap->rank)));
                return b.CreateInBoundsGEP(element, data, index);
            }
            return b.CreateInBoundsGEP(type(*array), base, {b.getInt32(0), index});
        }
        const VariableSymbol* v = nullptr;
        if (auto* x = dynamic_cast<const LocalRefExpr*>(&p)) v = &x->variable;
        if (auto* x = dynamic_cast<const ParameterRefExpr*>(&p)) v = &x->variable;
        if (auto* x = dynamic_cast<const DereferenceExpr*>(&p)) {
            auto* ptr = value(x->pointer);
            if (!ptr->getType()->isPointerTy()) fail(p, "expected pointer");
            guard(b.CreateIsNotNull(ptr), "null.pointer");
            return ptr;
        }
        if (!v || !slots.contains(v)) fail(p, "unbound or unsupported place");
        return slots.at(v);
    }

    Value* binary(const BinaryExpr& x) {
        if (&x.type != &x.left.type || &x.type != &x.right.type)
            fail(x, "operand types differ");
        auto* a = value(x.left);
        auto* c = value(x.right);
        if (x.type.kind == TypeKind::Float) {
            switch (x.operation) {
            case BinaryOp::Add: return b.CreateFAdd(a, c);
            case BinaryOp::Subtract: return b.CreateFSub(a, c);
            case BinaryOp::Multiply: return b.CreateFMul(a, c);
            case BinaryOp::Divide: return b.CreateFDiv(a, c);
            default: fail(x, "unsupported floating operation");
            }
        }
        if (!a->getType()->isIntegerTy()) fail(x, "expected integer");
        bool sign = signedInt(x.type);
        switch (x.operation) {
        case BinaryOp::Add: return b.CreateAdd(a, c);
        case BinaryOp::Subtract: return b.CreateSub(a, c);
        case BinaryOp::Multiply: return b.CreateMul(a, c);
        case BinaryOp::Divide: return sign ? b.CreateSDiv(a, c) : b.CreateUDiv(a, c);
        case BinaryOp::Remainder: return sign ? b.CreateSRem(a, c) : b.CreateURem(a, c);
        case BinaryOp::BitAnd: return b.CreateAnd(a, c);
        case BinaryOp::BitOr: return b.CreateOr(a, c);
        case BinaryOp::BitXor: return b.CreateXor(a, c);
        case BinaryOp::ShiftLeft: return b.CreateShl(a, c);
        case BinaryOp::ShiftRight: return sign ? b.CreateAShr(a, c) : b.CreateLShr(a, c);
        }
        fail(x, "invalid operation");
    }

    Value* compare(const CompareExpr& x) {
        if (&x.left.type != &x.right.type) fail(x, "comparison type mismatch");
        auto* a = value(x.left);
        auto* c = value(x.right);
        using P = llvm::CmpInst;
        bool sign = signedInt(x.left.type);
        bool fp = a->getType()->isFloatingPointTy();
        if (!fp && !a->getType()->isIntOrPtrTy()) fail(x, "invalid comparison");
        switch (x.operation) {
        case CompareOp::Equal: return fp ? b.CreateFCmpOEQ(a,c) : b.CreateICmpEQ(a,c);
        case CompareOp::NotEqual: return fp ? b.CreateFCmpUNE(a,c) : b.CreateICmpNE(a,c);
        case CompareOp::Less: return fp ? b.CreateFCmpOLT(a,c) : b.CreateICmp(sign ? P::ICMP_SLT : P::ICMP_ULT,a,c);
        case CompareOp::LessEqual: return fp ? b.CreateFCmpOLE(a,c) : b.CreateICmp(sign ? P::ICMP_SLE : P::ICMP_ULE,a,c);
        case CompareOp::Greater: return fp ? b.CreateFCmpOGT(a,c) : b.CreateICmp(sign ? P::ICMP_SGT : P::ICMP_UGT,a,c);
        case CompareOp::GreaterEqual: return fp ? b.CreateFCmpOGE(a,c) : b.CreateICmp(sign ? P::ICMP_SGE : P::ICMP_UGE,a,c);
        }
        fail(x, "invalid comparison");
    }

    Value* convert(const ConversionExpr& x) {
        if (x.operation != Conversion::Numeric) fail(x, "unsupported conversion");
        auto* v = value(x.operand);
        auto* to = type(x.type);
        bool sign = signedInt(x.operand.type);
        if (v->getType()->isIntegerTy()) {
            if (to->isIntegerTy()) return b.CreateIntCast(v, to, sign);
            if (to->isFloatingPointTy()) return sign ? b.CreateSIToFP(v,to) : b.CreateUIToFP(v,to);
        } else if (v->getType()->isFloatingPointTy()) {
            if (to->isFloatingPointTy()) return b.CreateFPCast(v,to);
            if (to->isIntegerTy()) return signedInt(x.type) ? b.CreateFPToSI(v,to) : b.CreateFPToUI(v,to);
        }
        fail(x, "invalid numeric conversion");
    }

    // A missing arm denotes the short-circuit result of && or ||.
    template<class Match>
    Value* emitMatch(const Match& x) {
        auto* subject = value(x.subject);
        auto* fallback = block("match.default");
        auto* join = block("match.end");
        auto* dispatch = b.CreateSwitch(subject, fallback, x.cases.size());
        llvm::PHINode* result = nullptr;
        if constexpr (std::is_same_v<Match, MatchExpr>) {
            b.SetInsertPoint(join);
            result = b.CreatePHI(type(x.type), x.cases.size());
        }
        auto saved = slots;
        for (const auto& arm : x.cases) {
            auto* target = fallback;
            if (arm.pattern) {
                target = block("match.case");
                auto* key = llvm::dyn_cast<llvm::ConstantInt>(value(*arm.pattern));
                if (!key || key->getType() != subject->getType() || dispatch->findCaseValue(key) != dispatch->case_default())
                    fail(x, "invalid match pattern");
                dispatch->addCase(key, target);
            }
            b.SetInsertPoint(target);
            if constexpr (std::is_same_v<Match, MatchExpr>) {
                auto* v = value(arm.body);
                result->addIncoming(v, b.GetInsertBlock());
            } else {
                statement(arm.body);
            }
            if (!done()) b.CreateBr(join);
            slots = saved;
        }
        if (fallback->empty()) {
            b.SetInsertPoint(fallback);
            b.CreateUnreachable();
        }
        b.SetInsertPoint(join);
        if (llvm::pred_empty(join)) b.CreateUnreachable();
        return result;
    }

    Value* choose(const ValueExpr& cond, const ValueExpr* yes, const ValueExpr* no) {
        auto* test = value(cond);
        if (!test->getType()->isIntegerTy(1)) fail(cond, "expected Bool");
        auto* left = block("then");
        auto* right = block("else");
        auto* join = block("merge");
        b.CreateCondBr(test, left, right);
        b.SetInsertPoint(left);
        auto* a = yes ? value(*yes) : b.getTrue();
        left = b.GetInsertBlock();
        b.CreateBr(join);
        b.SetInsertPoint(right);
        auto* c = no ? value(*no) : b.getFalse();
        right = b.GetInsertBlock();
        b.CreateBr(join);
        b.SetInsertPoint(join);
        if (a->getType() != c->getType() || a->getType()->isVoidTy())
            fail(cond, "invalid conditional result");
        auto* phi = b.CreatePHI(a->getType(), 2);
        phi->addIncoming(a, left);
        phi->addIncoming(c, right);
        return phi;
    }

    llvm::ArrayType* environmentType() {
        return llvm::ArrayType::get(b.getInt8Ty(), sizeof(FunctionStorage::environment));
    }

    llvm::StructType* captureLayout(const FunctionDecl& d) {
        std::vector<llvm::Type*> fields;
        for (auto* p : d.captures) fields.push_back(type(p->type));
        auto* layout = llvm::StructType::get(b.getContext(), fields);
        if (module.getDataLayout().getTypeAllocSize(layout) > sizeof(FunctionStorage::environment))
            fail(d, "Closure environment exceeds inline capacity of " +
                    std::to_string(sizeof(FunctionStorage::environment)) + " bytes");
        return layout;
    }

    Value* environmentSlot() {
        auto& entry = function(*current)->getEntryBlock();
        llvm::IRBuilder<> alloc(&entry, entry.begin());
        return alloc.CreateAlloca(environmentType(), nullptr, "env");
    }

    // Ordinary functions keep their direct ABI. Only a first-class reference
    // needs an adapter that ignores the trailing environment pointer.
    llvm::Function* adapter(const FunctionSymbol& f) {
        if (closures.contains(&f)) fail(f, "missing closure environment");
        auto& thunk = adapters[&f];
        if (thunk) return thunk;
        thunk = llvm::Function::Create(signature(f.signature, true), llvm::Function::InternalLinkage,
                                       f.name + ".adapter", module);
        convention(*thunk, f.signature);
        llvm::IRBuilder<> ir(Block::Create(b.getContext(), "entry", thunk));
        std::vector<Value*> args;
        for (unsigned i = 0; i < f.signature.parameters.size(); ++i) args.push_back(thunk->getArg(i));
        auto* result = ir.CreateCall(function(f), args);
        convention(*result, f.signature);
        if (result->getType()->isVoidTy()) ir.CreateRetVoid();
        else ir.CreateRet(result);
        return thunk;
    }

    Value* pack(const ClosureExpr& x) {
        auto it = closures.find(&x.function);
        if (it == closures.end() || it->second->captures.size() != x.elements.size())
            fail(x, "closure binding count mismatch");
        auto& d = *it->second;
        auto* layout = captureLayout(d);
        auto* env = environmentSlot();
        b.CreateStore(llvm::Constant::getNullValue(environmentType()), env);
        for (unsigned i = 0; i < x.elements.size(); ++i) {
            if (&d.captures[i]->type != &x.elements[i]->type) fail(x, "closure binding type mismatch");
            auto* field = b.CreateStructGEP(layout, env, i);
            b.CreateAlignedStore(value(*x.elements[i]), field, llvm::Align(1));
        }
        auto* pair = b.CreateInsertValue(llvm::Constant::getNullValue(type(x.type)), function(x.function), 0);
        return b.CreateInsertValue(pair, b.CreateLoad(environmentType(), env), 1);
    }

    Value* call(const CallExpr& x) {
        Value* callee = nullptr;
        Value* env = nullptr;
        if (auto* direct = dynamic_cast<const DirectCallExpr*>(&x)) {
            if (!direct->typeArguments.empty() || dynamic_cast<const IntrinsicCallExpr*>(&x))
                fail(x, "unresolved generic or intrinsic");
            if (closures.contains(&direct->function)) fail(x, "missing closure environment");
            callee = function(direct->function);
        } else if (auto* indirect = dynamic_cast<const IndirectCallExpr*>(&x)) {
            auto* pair = value(indirect->callee);
            callee = b.CreateExtractValue(pair, 0);
            env = environmentSlot();
            b.CreateStore(b.CreateExtractValue(pair, 1), env);
        } else fail(x, "unsupported call");
        std::vector<Value*> args;
        for (auto* arg : x.arguments) args.push_back(value(*arg));
        if (env) args.push_back(env);
        auto* result = b.CreateCall(signature(x.signature, env != nullptr), callee, args);
        convention(*result, x.signature);
        return result;
    }

    Value* value(const Expr& e) {
        auto* result = emit(e);
        if (result->getType() != type(e.type)) fail(e, "expression result type mismatch");
        return result;
    }

    Value* emit(const Expr& e) {
        if (auto* x = dynamic_cast<const AllocateExpr*>(&e)) return allocate(*x);
        if (auto* closure = dynamic_cast<const ClosureExpr*>(&e)) return pack(*closure);
        if (auto* aggregate = dynamic_cast<const AggregateExpr*>(&e)) {
            const StructDecl* decl = nullptr;
            const ArrayType* array = nullptr;
            if (dynamic_cast<const ConstructExpr*>(&e)) decl = &definition(e.type);
            if (dynamic_cast<const ArrayExpr*>(&e)) array = dynamic_cast<const ArrayType*>(&e.type);
            if (!decl && !array) fail(e, "unsupported aggregate");
            const auto count = decl ? decl->fields.size() : array->length;
            if (count != aggregate->elements.size() || count > std::numeric_limits<unsigned>::max())
                fail(e, "invalid aggregate length");
            Value* result = llvm::Constant::getNullValue(type(e.type));
            for (unsigned i = 0; i < count; ++i) {
                auto* element = aggregate->elements[i];
                auto* expected = decl ? &decl->fields[i]->type : &array->element;
                if (!element || &element->type != expected) fail(e, "invalid aggregate element");
                result = b.CreateInsertValue(result, value(*element), {i});
            }
            return result;
        }
        if (auto* x = dynamic_cast<const EnumConstant*>(&e)) return b.getInt32(x->tag);
        if (auto* x = dynamic_cast<const MatchExpr*>(&e)) return emitMatch(*x);
        if (auto* x = dynamic_cast<const UnsignedConstant*>(&e))
            return llvm::ConstantInt::get(type(e.type), x->value);
        if (auto* x = dynamic_cast<const IntegerConstant*>(&e)) {
            if (e.type.kind != TypeKind::Integer) fail(e, "expected integer");
            return llvm::ConstantInt::get(type(e.type), x->value);
        }
        if (auto* x = dynamic_cast<const FloatConstant*>(&e)) {
            if (e.type.kind != TypeKind::Float) fail(e, "expected float");
            return llvm::ConstantFP::get(type(e.type), x->value);
        }
        if (auto* x = dynamic_cast<const BoolConstant*>(&e)) return b.getInt1(x->value);
        if (auto* x = dynamic_cast<const StringConstant*>(&e)) return b.CreateGlobalString(x->value);
        if (dynamic_cast<const NullConstant*>(&e)) return llvm::ConstantPointerNull::get(b.getPtrTy());
        if (auto* x = dynamic_cast<const FunctionRefExpr*>(&e))
            return b.CreateInsertValue(llvm::Constant::getNullValue(type(e.type)), adapter(x->function), 0);
        if (auto* x = dynamic_cast<const CallExpr*>(&e)) return call(*x);
        if (auto* x = dynamic_cast<const LoadExpr*>(&e)) {
            if (&x->place.type != &e.type || e.type.kind == TypeKind::Void) fail(e, "invalid load");
            return b.CreateLoad(type(e.type), address(x->place));
        }
        if (auto* x = dynamic_cast<const AddressOfExpr*>(&e)) return address(x->place);
        if (auto* x = dynamic_cast<const BorrowExpr*>(&e)) return address(x->place);
        if (auto* x = dynamic_cast<const PostfixExpr*>(&e)) {
            auto* ptr = address(x->target);
            auto* ty = type(e.type);
            auto* old = b.CreateLoad(ty, ptr);
            bool inc = x->operation == BinaryOp::Add;
            if (e.type.kind == TypeKind::Float) {
                auto* one = llvm::ConstantFP::get(ty, 1.0);
                b.CreateStore(inc ? b.CreateFAdd(old, one) : b.CreateFSub(old, one), ptr);
            } else {
                auto* one = llvm::ConstantInt::get(ty, 1);
                b.CreateStore(inc ? b.CreateAdd(old, one) : b.CreateSub(old, one), ptr);
            }
            return old;
        }
        if (auto* x = dynamic_cast<const AssignExpr*>(&e)) {
            auto* ptr = address(x->target);
            return b.CreateStore(value(x->value), ptr);
        }
        if (auto* x = dynamic_cast<const BinaryExpr*>(&e)) return binary(*x);
        if (auto* x = dynamic_cast<const CompareExpr*>(&e)) return compare(*x);
        if (auto* x = dynamic_cast<const ConversionExpr*>(&e)) return convert(*x);
        if (auto* x = dynamic_cast<const UnaryExpr*>(&e)) {
            auto* v = value(x->operand);
            if (v->getType()->isFloatingPointTy() && x->operation == UnaryOp::Negate)
                return b.CreateFNeg(v);
            if (!v->getType()->isIntegerTy()) fail(e, "invalid unary operand");
            if (x->operation == UnaryOp::Not && !v->getType()->isIntegerTy(1)) fail(e, "expected Bool");
            return x->operation == UnaryOp::Negate ? b.CreateNeg(v) : b.CreateNot(v);
        }
        if (auto* x = dynamic_cast<const LogicalExpr*>(&e)) {
            bool both = x->operation == LogicalOp::And;
            return choose(x->left, both ? &x->right : nullptr, both ? nullptr : &x->right);
        }
        if (auto* x = dynamic_cast<const ConditionalExpr*>(&e))
            return choose(x->condition, &x->thenValue, &x->elseValue);
        if (auto* x = dynamic_cast<const LetExpr*>(&e)) {
            bind(x->variable, value(x->initializer));
            auto* result = value(x->body);
            slots.erase(&x->variable);
            return result;
        }
        if (auto* x = dynamic_cast<const BlockExpr*>(&e)) {
            auto saved = slots;
            statements(x->body);
            if (done()) fail(e, "block expression terminated before result");
            auto* result = value(x->result);
            slots = std::move(saved);
            return result;
        }
        fail(e, "unsupported expression");
    }

    void cleanup(const Cleanups& actions) {
        for (auto* action : actions) statement(action->action);
    }

    void statements(const BlockStmt& body) {
        for (auto* s : body.statements) {
            if (done()) break;
            statement(*s);
        }
        if (!done()) cleanup(body.onFallthrough);
    }

    void branch(const IfStmt& x) {
        auto* yes = block("if.then");
        auto* no = block("if.else");
        auto* join = block("if.end");
        b.CreateCondBr(value(x.condition), yes, no);
        auto saved = slots;
        b.SetInsertPoint(yes);
        statement(x.thenBranch);
        if (!done()) b.CreateBr(join);
        slots = saved;
        b.SetInsertPoint(no);
        if (x.elseBranch) statement(*x.elseBranch);
        if (!done()) b.CreateBr(join);
        slots = std::move(saved);
        b.SetInsertPoint(join);
        if (llvm::pred_empty(join)) b.CreateUnreachable();
    }

    void loop(const WhileStmt& x) {
        auto saved = slots;
        auto* counted = dynamic_cast<const ForStmt*>(&x);
        if (counted) statement(counted->init);
        if (!done()) {
            auto* test = block("loop.test");
            auto* body = block("loop.body");
            auto* exit = block("loop.exit");
            auto* next = counted ? block("loop.step") : test;
            if (!loops.emplace(&x.label, Loop{exit, next}).second) fail(x, "duplicate label");
            using Test = WhileStmt::Test;
            b.CreateBr(x.test == Test::While ? test : body);
            b.SetInsertPoint(test);
            auto* condition = value(x.condition);
            if (x.test == Test::DoUntil) condition = b.CreateNot(condition);
            b.CreateCondBr(condition, body, exit);
            b.SetInsertPoint(body);
            statement(x.body);
            if (!done()) b.CreateBr(next);
            if (counted) {
                b.SetInsertPoint(next);
                value(counted->step);
                b.CreateBr(test);
            }
            loops.erase(&x.label);
            b.SetInsertPoint(exit);
        }
        slots = std::move(saved);
    }

    void statement(const Stmt& s) {
        if (auto* x = dynamic_cast<const BlockStmt*>(&s)) {
            auto saved = slots;
            statements(*x);
            slots = std::move(saved);
        } else if (auto* x = dynamic_cast<const ReturnStmt*>(&s)) {
            if (&x->target != current) fail(s, "wrong return target");
            auto* result = x->result ? value(*x->result) : nullptr;
            cleanup(x->onExit);
            if (result) b.CreateRet(result);
            else b.CreateRetVoid();
        } else if (auto* x = dynamic_cast<const VariableDeclStmt*>(&s)) {
            bind(x->variable, x->initializer ? value(*x->initializer) : nullptr);
        } else if (auto* x = dynamic_cast<const FreeStmt*>(&s)) {
            auto release = module.getOrInsertFunction("free", b.getVoidTy(), b.getPtrTy());
            b.CreateCall(release, {value(x->target)});
        } else if (auto* x = dynamic_cast<const ExprStmt*>(&s)) {
            value(x->expression);
        } else if (auto* x = dynamic_cast<const MatchStmt*>(&s)) {
            emitMatch(*x);
        } else if (auto* x = dynamic_cast<const IfStmt*>(&s)) {
            branch(*x);
        } else if (auto* x = dynamic_cast<const WhileStmt*>(&s)) {
            loop(*x);
        } else if (auto* x = dynamic_cast<const JumpStmt*>(&s)) {
            if (!loops.contains(&x->target)) fail(s, "inactive loop label");
            cleanup(x->onExit);
            auto target = loops.at(&x->target);
            if (dynamic_cast<const BreakStmt*>(x)) b.CreateBr(target.exit);
            else if (dynamic_cast<const ContinueStmt*>(x)) b.CreateBr(target.next);
            else fail(s, "invalid jump");
        } else if (!dynamic_cast<const CleanupStmt*>(&s)) {
            // Cleanup registrations execute only on the exit edges listed in IR.
            fail(s, "unsupported statement");
        }
    }

public:
    explicit Generator(llvm::Module& m) : module(m), b(m.getContext()) {}

    StructLayout layout(const StructDecl& decl) {
        auto* ty = record(decl);
        const auto& dl = module.getDataLayout();
        const auto* info = dl.getStructLayout(ty);
        StructLayout result{dl.getTypeAllocSize(ty).getFixedValue(), dl.getABITypeAlign(ty).value(), {}};
        for (unsigned i = 0; i < ty->getNumElements(); ++i)
            result.offsets.push_back(info->getElementOffset(i).getFixedValue());
        return result;
    }

    void declare(const FunctionDecl& d, const std::string& prefix) {
        const auto& f = d.function;
        const auto name = prefix + f.name;
        if (name == "calloc" || name == "free") fail(f, "reserved allocator symbol " + name);
        if (f.name.empty() || name.starts_with("llvm.") || module.getNamedValue(name))
            fail(f, "invalid or duplicate function " + f.name);
        auto linkage = d.body && !d.isPublic ? llvm::Function::InternalLinkage
                                             : llvm::Function::ExternalLinkage;
        if (!d.captures.empty()) closures.emplace(&f, &d);
        auto* fn = llvm::Function::Create(signature(f.signature, !d.captures.empty()), linkage, name, module);
        convention(*fn, f.signature);
        functions.emplace(&f, fn);
        for (unsigned i = 0; i < d.parameters.size(); ++i)
            fn->getArg(i)->setName(d.parameters[i]->name);
    }

    void define(const FunctionDecl& d) {
        if (!d.body) return;
        current = &d.function;
        slots.clear();
        b.SetInsertPoint(block("entry"));
        for (unsigned i = 0; i < d.parameters.size(); ++i)
            bind(*d.parameters[i], function(*current)->getArg(i));
        if (!d.captures.empty()) {
            auto* layout = captureLayout(d);
            auto* env = function(*current)->getArg(d.parameters.size());
            for (unsigned i = 0; i < d.captures.size(); ++i) {
                auto* field = b.CreateStructGEP(layout, env, i);
                bind(*d.captures[i], b.CreateAlignedLoad(layout->getElementType(i), field, llvm::Align(1)));
            }
        }
        statements(*d.body);
        if (!done()) {
            if (current->signature.result.kind != TypeKind::Void)
                fail(d, "missing return in " + current->name);
            b.CreateRetVoid();
        }
    }
};
}

std::unique_ptr<llvm::Module> lower(const IR::Module& source, llvm::LLVMContext& context,
                                    std::span<const IR::Module* const> dependencies) {
    return lower(source, context, llvm::DataLayout(""), dependencies);
}

StructLayout layoutOf(const IR::StructDecl& record, const llvm::DataLayout& layout) {
    llvm::LLVMContext context;
    llvm::Module module("layout", context);
    module.setDataLayout(layout);
    return Generator(module).layout(record);
}

std::unique_ptr<llvm::Module> lower(const IR::Module& source, llvm::LLVMContext& context,
                                    const llvm::DataLayout& layout, std::span<const IR::Module* const> dependencies) {
    auto module = std::make_unique<llvm::Module>(source.symbol.name, context);
    module->setDataLayout(layout);
    Generator gen(*module);
    std::vector<const IR::FunctionDecl*> functions;
    // Resolve calls by symbol identity across the complete import graph.
    auto declareAll = [&](const IR::Module& package, const std::string& prefix) {
        for (auto* member : package.members) {
            if (dynamic_cast<const IR::EnumDecl*>(member)) continue;
            if (auto* record = dynamic_cast<const IR::StructDecl*>(member)) {
                gen.layout(*record);
                continue;
            }
            auto* fn = dynamic_cast<const IR::FunctionDecl*>(member);
            if (!fn) fail(*member, "unsupported declaration");
            gen.declare(*fn, fn->body ? prefix : "");
            functions.push_back(fn);
        }
    };
    declareAll(source, "");
    for (auto* dep : dependencies) {
        if (!dep || &dep->context != &source.context) fail(source, "invalid dependency");
        declareAll(*dep, "__elite." + dep->symbol.name + ".");
    }
    for (auto* fn : functions) gen.define(*fn);
    std::string error;
    llvm::raw_string_ostream diagnostics(error);
    if (llvm::verifyModule(*module, &diagnostics))
        throw std::logic_error("Invalid LLVM IR: " + error);
    return module;
}

std::string emitIR(const IR::Module& source, std::span<const IR::Module* const> dependencies) {
    llvm::LLVMContext context;
    std::string result;
    llvm::raw_string_ostream stream(result);
    lower(source, context, dependencies)->print(stream, nullptr);
    return result;
}

std::string emitIR(const AST::Module& module) {
    IR::IRContext context;
    return emitIR(Translater::IRTranslate{}.translate(context, module, "Elite"));
}

std::string emitIR(const AST::Program& program) {
    IR::IRContext context;
    Translater::IRTranslate pass;
    for (auto stmt : program.statements())
        if (stmt.is<AST::FunctionDecl>() || stmt.is<AST::StructDecl>() || stmt.is<AST::EnumDecl>())
            return emitIR(pass.translate(context, program, "Elite"));
    return emitIR(pass.translateMain(context, program));
}
}
