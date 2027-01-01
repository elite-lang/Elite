#include "Elite/CodeGen/CodeGen.h"
#include "IR/Traversal.h"
#include "Translater/IRTranslate.h"
#include "IR/Reflection.h"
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
    if (auto e = dynamic_cast<const EnumType*>(&t)) return e->underlying.isSigned;
    auto* i = dynamic_cast<const IntegerType*>(&t);
    return i && i->isSigned;
}

// Prove that a local is only ever used as a callee. Unknown uses (including
// address-taking, deferred code and projections) conservatively escape.
bool callOnly(const IRNode& node, const LocalSymbol& local) {
    auto safe = [&](const IRNode& n) { return callOnly(n, local); };
    if (auto* v = dynamic_cast<const LocalRefExpr*>(&node)) return &v->variable != &local;
    if (auto* call = dynamic_cast<const CallExpr*>(&node)) {
        if (auto* indirect = dynamic_cast<const IndirectCallExpr*>(call)) {
            auto* load = dynamic_cast<const LoadExpr*>(&indirect->callee);
            auto* ref = load ? dynamic_cast<const LocalRefExpr*>(&load->place) : nullptr;
            if ((!ref || &ref->variable != &local) && !safe(indirect->callee)) return false;
        } else if (!dynamic_cast<const DirectCallExpr*>(call)) return false;
        for (auto* arg : call->arguments) if (!safe(*arg)) return false;
        return true;
    }
    if (dynamic_cast<const CleanupStmt*>(&node)) return false;
    bool result = true;
    IR::forEachChild(node, [&](const IRNode& child) {
        if (result) result = safe(child);
    });
    return result;
}

class Generator {
    llvm::Module& module;
    llvm::IRBuilder<> b;
    std::unordered_map<const FunctionSymbol*, llvm::Function*> functions;
    std::unordered_map<const Type*, llvm::GlobalVariable*> descriptors;
    std::unordered_map<const VariableSymbol*, Value*> slots;
    std::unordered_map<const FunctionSymbol*, const FunctionDecl*> closures;
    std::unordered_map<const FunctionSymbol*, llvm::Function*> adapters;
    llvm::Function *retainFn = nullptr, *releaseFn = nullptr;
    llvm::StructType* callable = nullptr;
    std::unordered_map<llvm::StructType*, llvm::Function*> destructors;
    std::vector<llvm::AllocaInst*> owned;
    struct Loop { Block* exit; Block* next; };
    std::unordered_map<const LabelSymbol*, Loop> loops;
    const FunctionSymbol* current = nullptr;
    const BlockStmt* frame = nullptr;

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
            if (decl.isUnion) {
                bytes = std::max(bytes, dl.getTypeAllocSize(element).getFixedValue());
                if (fields.empty() || dl.getABITypeAlign(element) > dl.getABITypeAlign(fields.front()))
                    fields = {element};
                continue;
            }
            // Bound the running size before LLVM computes offsets and bit sizes.
            bytes = llvm::alignTo(bytes, dl.getABITypeAlign(element));
            auto size = dl.getTypeAllocSize(element).getFixedValue();
            if (bytes > maxBytes() || size > maxBytes() - bytes)
                fail(*field, "struct layout overflow");
            bytes += size;
            fields.push_back(element);
        }
        if (decl.isUnion) {
            // A zero-length array supplies alignment without creating padding
            // inside the payload. Aggregate copies preserve every storage byte.
            if (fields.empty() || bytes > maxBytes()) fail(decl, "invalid union layout");
            fields = {llvm::ArrayType::get(fields.front(), 0), llvm::ArrayType::get(b.getInt8Ty(), bytes)};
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
        case TypeKind::Tuple: {
            std::vector<llvm::Type*> fields;
            for (auto element : static_cast<const TupleType&>(t).elements) {
                auto field = type(*element);
                if (!llvm::StructType::isValidElementType(field) || !field->isSized())
                    fail(t, "invalid tuple element");
                fields.push_back(field);
            }
            auto result = llvm::StructType::get(b.getContext(), fields);
            if (module.getDataLayout().getTypeAllocSize(result).getFixedValue() > maxBytes())
                fail(t, "tuple layout overflow");
            return result;
        }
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
        case TypeKind::Enum: return type(static_cast<const EnumType&>(t).underlying);
        case TypeKind::Bool: return b.getInt1Ty();
        case TypeKind::Function:
            if (static_cast<const FunctionType&>(t).convention == Convention::CPointer) return b.getPtrTy();
            return fnType();
        case TypeKind::Slice: return llvm::StructType::get(b.getPtrTy(), b.getInt64Ty());
        case TypeKind::String:
        case TypeKind::HeapArray:
        case TypeKind::Pointer:
        case TypeKind::RuntimeType:
        case TypeKind::Parameter:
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

    // A SysV record occupies one or two eightbytes, or a single stack slot.
    struct ABIArg {
        unsigned first;
        llvm::Type* memory = nullptr;
        std::vector<llvm::Type*> parts;
    };
    struct ABI {
        llvm::FunctionType* signature;
        ABIArg result;
        std::vector<ABIArg> params;
    };

    void classify(const Type& t, uint64_t offset, bool integer[2]) {
        if (t.kind == TypeKind::Struct) {
            auto& d = definition(t);
            if (d.isUnion || d.fields.empty()) fail(t, "Expected nonempty C struct");
            auto* layout = module.getDataLayout().getStructLayout(record(d));
            for (unsigned i = 0; i < d.fields.size(); ++i)
                classify(d.fields[i]->type, offset + layout->getElementOffset(i), integer);
        } else {
            if (type(t)->isAggregateType() || t.kind == TypeKind::HeapArray)
                fail(t, "Unsupported C ABI field");
            if (offset < 16 && t.kind != TypeKind::Float) integer[offset / 8] = true;
        }
    }

    ABI abi(const FunctionType& sig, bool environment = false) {
        ABI plan{};
        std::vector<llvm::Type*> args;
        unsigned gp = 0, fp = 0;
        auto lower = [&](const Type& t, bool result) {
            ABIArg a{};
            a.first = args.size();
            auto* ty = type(t);
            if (sig.convention == Convention::Elite || !ty->isAggregateType()) {
                if (!result) {
                    args.push_back(ty);
                    plan.params.push_back(a);
                    if (ty->isFloatingPointTy()) ++fp;
                    else ++gp;
                }
                return ty;
            }
            if (t.kind != TypeKind::Struct) fail(t, "Unsupported C ABI aggregate");
#if !defined(__linux__) || !defined(__x86_64__)
            fail(t, "C records require x86-64 Linux");
#endif
            const auto& dl = module.getDataLayout();
            if (dl.getPointerSize() != 8 || !dl.isLittleEndian()) fail(t, "Unsupported C data layout");
            bool integer[2]{};
            classify(t, 0, integer);
            auto size = dl.getTypeAllocSize(ty).getFixedValue();
            unsigned ng = 0, nf = 0;
            for (unsigned off = 0; size <= 16 && off < size; off += 8) {
                unsigned bytes = std::min<uint64_t>(8, size - off);
                if (integer[off / 8]) {
                    ++ng;
                    a.parts.push_back(b.getIntNTy(bytes * 8));
                } else {
                    ++nf;
                    a.parts.push_back(bytes == 4 ? b.getFloatTy() : b.getDoubleTy());
                }
            }
            // Roll back both register classes if a split record cannot fit.
            if (size > 16 || (!result && a.parts.size() > 1 && (gp + ng > 6 || fp + nf > 8))) {
                a.memory = ty;
                a.parts.clear();
                args.push_back(b.getPtrTy());
                if (result) ++gp;
                ty = b.getVoidTy();
            } else if (result) {
                ty = a.parts.size() == 1 ? a.parts.front() : llvm::StructType::get(b.getContext(), a.parts);
            } else {
                gp += ng;
                fp += nf;
                args.insert(args.end(), a.parts.begin(), a.parts.end());
            }
            if (result) plan.result = a;
            else plan.params.push_back(a);
            return ty;
        };
        auto* ret = lower(sig.result, true);
        for (auto* p : sig.parameters) {
            if (!p || p->kind == TypeKind::Void) fail(sig, "invalid parameter type");
            lower(*p, false);
        }
        if (sig.result.kind == TypeKind::Parameter) {
            args.push_back(b.getPtrTy());
            ret = b.getVoidTy();
        }
        if (environment) args.push_back(b.getPtrTy());
        plan.signature = llvm::FunctionType::get(ret, args, sig.convention == Convention::CVariadic);
        return plan;
    }

    llvm::FunctionType* signature(const FunctionType& sig, bool environment = false) {
        return abi(sig, environment).signature;
    }

    Value* partAddress(Value* ptr, unsigned i) {
        return b.CreateConstGEP1_64(b.getInt8Ty(), ptr, i * 8);
    }

    void explode(Value* v, const ABIArg& a, std::vector<Value*>& out) {
        if (!a.memory && a.parts.empty()) return out.push_back(v);
        auto* ptr = scratch(v->getType(), "c.arg");
        b.CreateStore(v, ptr);
        if (a.memory) return out.push_back(ptr);
        for (unsigned i = 0; i < a.parts.size(); ++i)
            out.push_back(b.CreateAlignedLoad(a.parts[i], partAddress(ptr, i), llvm::Align(1)));
    }

    template<class Get>
    Value* unpack(const Type& t, const ABIArg& a, Get get) {
        if (a.memory) return b.CreateLoad(type(t), get(0));
        if (a.parts.empty()) return get(0);
        auto* ptr = scratch(type(t), "c.record");
        for (unsigned i = 0; i < a.parts.size(); ++i)
            b.CreateAlignedStore(get(i), partAddress(ptr, i), llvm::Align(1));
        return b.CreateLoad(type(t), ptr);
    }

    // Narrow scalar ABI attributes belong on both declarations and call sites.
    template<class F>
    void convention(F& fn, const FunctionType& sig) {
        fn.setCallingConv(llvm::CallingConv::C);
        if (sig.convention == Convention::Elite) return;
        auto plan = abi(sig);
        if (plan.result.memory)
            fn.addParamAttr(0, llvm::Attribute::getWithStructRetType(b.getContext(), plan.result.memory));
        auto extend = [&](const Type& t, unsigned index) {
            auto* ty = type(t);
            if (ty->isIntegerTy() && ty->getIntegerBitWidth() < 32)
                fn.addAttributeAtIndex(index, llvm::Attribute::get(b.getContext(), signedInt(t) ? llvm::Attribute::SExt
                                                          : llvm::Attribute::ZExt));
        };
        extend(sig.result, llvm::AttributeList::ReturnIndex);
        for (unsigned i = 0; i < sig.parameters.size(); ++i) {
            auto& a = plan.params[i];
            if (a.memory) {
                fn.addParamAttr(a.first, llvm::Attribute::getWithByValType(b.getContext(), a.memory));
                fn.addParamAttr(a.first, llvm::Attribute::getWithAlignment(b.getContext(), llvm::Align(8)));
            }
            extend(*sig.parameters[i], llvm::AttributeList::FirstArgIndex + a.first);
        }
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
        if (dynamic_cast<const ParameterSymbol*>(&v)) b.CreateStore(init, slot); // borrowed
        else initialize(slot, init);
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

    Value* stringLength(Value* text) {
        guard(b.CreateIsNotNull(text), "null.string");
        auto* word = module.getDataLayout().getIntPtrType(b.getContext());
        auto length = module.getOrInsertFunction("strlen", word, b.getPtrTy());
        auto* n = b.CreateCall(length, {text});
        guard(b.CreateICmpULE(n, llvm::ConstantInt::get(word, INT32_MAX)), "string.too.long");
        return b.CreateZExtOrTrunc(n, b.getInt32Ty());
    }

    Value* address(const PlaceExpr& p) {
        if (auto* field = dynamic_cast<const FieldRefExpr*>(&p)) {
            const auto& decl = definition(field->object.type);
            auto it = std::find(decl.fields.begin(), decl.fields.end(), &field->field);
            if (it == decl.fields.end()) fail(p, "field not in record");
            if (decl.isUnion) return address(field->object);
            return b.CreateStructGEP(record(decl), address(field->object),
                                     static_cast<unsigned>(it - decl.fields.begin()), field->field.name);
        }
        if (auto* tmp = dynamic_cast<const MaterializeExpr*>(&p)) {
            auto& entry = function(*current)->getEntryBlock();
            llvm::IRBuilder<> alloc(&entry, entry.begin());
            auto* slot = alloc.CreateAlloca(type(tmp->type), nullptr, "temporary");
            initialize(slot, value(tmp->value));
            return slot;
        }
        if (auto* item = dynamic_cast<const IndexExpr*>(&p)) {
            if (item->object.type.kind == TypeKind::String) {
                if (item->indices.size() != 1 || item->indices.front()->type.kind != TypeKind::Integer)
                    fail(p, "invalid string index");
                auto* text = b.CreateLoad(b.getPtrTy(), address(item->object));
                auto& i = *item->indices.front();
                auto* index = b.CreateIntCast(value(i), b.getInt64Ty(), signedInt(i.type));
                auto* size = b.CreateZExt(stringLength(text), b.getInt64Ty());
                guard(b.CreateICmpULT(index, size), "string.bounds");
                return b.CreateInBoundsGEP(b.getInt8Ty(), text, index);
            }
            if (item->object.type.kind == TypeKind::Slice) {
                auto* view = b.CreateLoad(type(item->object.type), address(item->object));
                auto& i = *item->indices.at(0);
                auto* index = b.CreateIntCast(value(i), b.getInt64Ty(), signedInt(i.type));
                guard(b.CreateICmpULT(index, b.CreateExtractValue(view, {1})), "index.out.of.bounds");
                return b.CreateInBoundsGEP(type(p.type), b.CreateExtractValue(view, {0}), index);
            }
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

    Value* power(Value* base, Value* exponent, bool sign) {
        auto* zero = llvm::ConstantInt::get(base->getType(), 0);
        auto* one = llvm::ConstantInt::get(base->getType(), 1);
        if (sign) {
            auto* invalid = block("power.negative");
            auto* ok = block("power.start");
            b.CreateCondBr(b.CreateICmpSLT(exponent, zero), invalid, ok);
            b.SetInsertPoint(invalid);
            b.CreateIntrinsic(llvm::Intrinsic::trap, {});
            b.CreateUnreachable();
            b.SetInsertPoint(ok);
        }
        auto* start = b.GetInsertBlock();
        auto* test = block("power.test");
        auto* step = block("power.step");
        auto* end = block("power.end");
        b.CreateBr(test);
        b.SetInsertPoint(test);
        auto* factor = b.CreatePHI(base->getType(), 2);
        auto* n = b.CreatePHI(base->getType(), 2);
        auto* result = b.CreatePHI(base->getType(), 2);
        factor->addIncoming(base, start);
        n->addIncoming(exponent, start);
        result->addIncoming(one, start);
        b.CreateCondBr(b.CreateICmpEQ(n, zero), end, step);
        b.SetInsertPoint(step);
        auto* odd = b.CreateICmpNE(b.CreateAnd(n, one), zero);
        result->addIncoming(b.CreateSelect(odd, b.CreateMul(result, factor), result), step);
        factor->addIncoming(b.CreateMul(factor, factor), step);
        n->addIncoming(b.CreateLShr(n, one), step);
        b.CreateBr(test);
        b.SetInsertPoint(end);
        return result;
    }

    Value* binary(const BinaryExpr& x) {
        if (&x.type != &x.left.type || &x.type != &x.right.type)
            fail(x, "operand types differ");
        auto* a = value(x.left);
        auto* c = value(x.right);
        if (x.type.kind == TypeKind::String) {
            if (x.operation != BinaryOp::Add) fail(x, "invalid string operation");
            guard(b.CreateAnd(b.CreateIsNotNull(a), b.CreateIsNotNull(c)), "null.string");
            auto concat = module.getOrInsertFunction("elite_string_concat", b.getPtrTy(), b.getPtrTy(), b.getPtrTy());
            return b.CreateCall(concat, {a, c});
        }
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
        case BinaryOp::Power: return power(a, c, sign);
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

    llvm::Type* pointee(const Type& t) {
        auto* ptr = dynamic_cast<const PointerType*>(&t);
        if (!ptr || ptr->element.kind == TypeKind::Void) fail(t, "expected typed pointer");
        auto* element = type(ptr->element);
        if (!element->isSized() || !module.getDataLayout().getTypeAllocSize(element).getFixedValue())
            fail(t, "pointer arithmetic requires nonzero element size");
        return element;
    }

    Value* advance(const Type& t, Value* ptr, Value* count, bool sign, bool subtract) {
        auto* indexType = module.getDataLayout().getIndexType(ptr->getType());
        auto* n = b.CreateIntCast(count, indexType, sign);
        guard(b.CreateIsNotNull(ptr), "null.pointer");
        // Raw pointers carry no bounds. Avoid promising LLVM an inbounds result.
        return b.CreateGEP(pointee(t), ptr, subtract ? b.CreateNeg(n) : n);
    }

    Value* pointer(const PointerExpr& x) {
        auto* left = value(x.left);
        auto* right = value(x.right);
        if (x.operation == PointerOp::Difference) {
            guard(b.CreateAnd(b.CreateIsNotNull(left), b.CreateIsNotNull(right)), "null.pointer");
            auto* count = b.CreatePtrDiff(pointee(x.left.type), left, right);
            return b.CreateSExtOrTrunc(count, b.getInt64Ty());
        }
        if (x.left.type.kind == TypeKind::Pointer)
            return advance(x.type, left, right, signedInt(x.right.type), x.operation == PointerOp::Subtract);
        return advance(x.type, right, left, signedInt(x.left.type), false);
    }

    Value* compare(const CompareExpr& x) {
        if (&x.left.type != &x.right.type) {
            auto lhs = dynamic_cast<const PointerType*>(&x.left.type);
            auto rhs = dynamic_cast<const PointerType*>(&x.right.type);
            if (!lhs || !rhs || &lhs->element != &rhs->element) fail(x, "comparison type mismatch");
        }
        auto* a = value(x.left);
        auto* c = value(x.right);
        using P = llvm::CmpInst;
        bool sign = signedInt(x.left.type);
        if (x.left.type.kind == TypeKind::String) {
            guard(b.CreateAnd(b.CreateIsNotNull(a), b.CreateIsNotNull(c)), "null.string");
            auto cmp = module.getOrInsertFunction("strcmp", b.getInt32Ty(), b.getPtrTy(), b.getPtrTy());
            a = b.CreateCall(cmp, {a, c});
            c = b.getInt32(0);
            sign = true;
        }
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
        if (x.operation == Conversion::Upcast) {
            auto from = dynamic_cast<const PointerType*>(&x.operand.type);
            auto to = dynamic_cast<const PointerType*>(&x.type);
            if (from && to && !to->writable && &from->element == &to->element) return value(x.operand);
        }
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
        if (yes && no && yes->type.kind == TypeKind::Void) return nullptr;
        if (a->getType() != c->getType())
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
        return llvm::StructType::get(b.getContext(), fields);
    }

    llvm::StructType* headerType() {
        return llvm::StructType::get(b.getInt64Ty(), b.getPtrTy());
    }

    llvm::StructType* fnType() {
        if (!callable)
            callable = llvm::StructType::create(b.getContext(), {b.getPtrTy(), b.getPtrTy(), environmentType()},
                                                "elite.fn");
        return callable;
    }

    // Only owned, out-of-line environments need lifetime management. The
    // destroy callback knows the concrete capture types behind an erased Fn.
    // Loads acquire a reference. Stores and returns transfer it. Parameters
    // borrow from caller-owned arguments until the call completes.
    llvm::Function* refOperation(bool retain) {
        auto*& op = retain ? retainFn : releaseFn;
        if (op) return op;
        llvm::IRBuilderBase::InsertPointGuard restore(b);
        auto* sig = llvm::FunctionType::get(b.getVoidTy(), {b.getPtrTy()}, false);
        op = llvm::Function::Create(sig, llvm::Function::InternalLinkage,
                                    retain ? "closure.retain" : "closure.release", module);
        auto next = [&](const char* name) { return Block::Create(b.getContext(), name, op); };
        b.SetInsertPoint(next("entry"));
        auto* check = next("check");
        auto* update = next("update");
        auto* exit = next("exit");
        auto* ptr = op->getArg(0);
        b.CreateCondBr(b.CreateIsNull(ptr), exit, check);
        b.SetInsertPoint(check);
        auto* destroy = b.CreateLoad(b.getPtrTy(), b.CreateStructGEP(headerType(), ptr, 1));
        b.CreateCondBr(b.CreateIsNull(destroy), exit, update);
        b.SetInsertPoint(update);
        auto* old = b.CreateLoad(b.getInt64Ty(), ptr);
        auto* count = b.CreateAdd(old, b.getInt64(retain ? 1 : -1));
        b.CreateStore(count, ptr);
        if (!retain) {
            auto* last = next("last");
            b.CreateCondBr(b.CreateIsNull(count), last, exit);
            b.SetInsertPoint(last);
            b.CreateCall(sig, destroy, {ptr});
        }
        b.CreateBr(exit);
        b.SetInsertPoint(exit);
        b.CreateRetVoid();
        return op;
    }

    bool managed(llvm::Type* ty) {
        if (ty == fnType()) return true;
        if (auto* array = llvm::dyn_cast<llvm::ArrayType>(ty)) return managed(array->getElementType());
        if (auto* record = llvm::dyn_cast<llvm::StructType>(ty))
            for (auto* field : record->elements()) if (managed(field)) return true;
        return false;
    }

    void manageRange(llvm::Type* ty, Value* data, Value* length, bool retain) {
        auto* start = b.GetInsertBlock();
        auto next = [&](const char* name) { return Block::Create(b.getContext(), name, start->getParent()); };
        auto* test = next("refs.test");
        auto* body = next("refs.body");
        auto* exit = next("refs.end");
        b.CreateBr(test);
        b.SetInsertPoint(test);
        auto* i = b.CreatePHI(b.getInt64Ty(), 2);
        i->addIncoming(b.getInt64(0), start);
        b.CreateCondBr(b.CreateICmpULT(i, length), body, exit);
        b.SetInsertPoint(body);
        manageAt(ty, b.CreateInBoundsGEP(ty, data, i), retain);
        auto* step = b.CreateAdd(i, b.getInt64(1));
        i->addIncoming(step, b.GetInsertBlock());
        b.CreateBr(test);
        b.SetInsertPoint(exit);
    }

    void manageAt(llvm::Type* ty, Value* ptr, bool retain) {
        if (!managed(ty)) return;
        if (ty == fnType()) {
            auto* owner = b.CreateLoad(b.getPtrTy(), b.CreateStructGEP(ty, ptr, 1));
            b.CreateCall(refOperation(retain), {owner});
        } else if (auto* array = llvm::dyn_cast<llvm::ArrayType>(ty)) {
            manageRange(array->getElementType(), ptr, b.getInt64(array->getNumElements()), retain);
        } else {
            auto* record = llvm::cast<llvm::StructType>(ty);
            for (unsigned i = 0; i < record->getNumElements(); ++i)
                if (managed(record->getElementType(i)))
                    manageAt(record->getElementType(i), b.CreateStructGEP(ty, ptr, i), retain);
        }
    }

    Value* scratch(llvm::Type* ty, const char* name) {
        auto& entry = function(*current)->getEntryBlock();
        llvm::IRBuilder<> alloc(&entry, entry.begin());
        return alloc.CreateAlloca(ty, nullptr, name);
    }

    void release(Value* v) {
        if (!v || !managed(v->getType())) return;
        if (v->getType() == fnType()) {
            b.CreateCall(refOperation(false), {b.CreateExtractValue(v, 1)});
            return;
        }
        auto* tmp = scratch(v->getType(), "drop");
        b.CreateStore(v, tmp);
        manageAt(v->getType(), tmp, false);
    }

    // Locals own their initializer. Entry zeroing makes branch-only bindings
    // safe to clean on every return, including returns emitted before the bind.
    void initialize(llvm::AllocaInst* slot, Value* init) {
        auto* ty = slot->getAllocatedType();
        if (managed(ty)) {
            llvm::IRBuilder<> zero(slot->getParent(), std::next(slot->getIterator()));
            zero.CreateStore(llvm::Constant::getNullValue(ty), slot);
            owned.push_back(slot);
            manageAt(ty, slot, false);
            if (!init) init = llvm::Constant::getNullValue(ty);
        }
        if (init) b.CreateStore(init, slot);
    }

    llvm::Function* destructor(llvm::StructType* layout) {
        auto*& drop = destructors[layout];
        if (drop) return drop;
        llvm::IRBuilderBase::InsertPointGuard restore(b);
        auto* sig = llvm::FunctionType::get(b.getVoidTy(), {b.getPtrTy()}, false);
        drop = llvm::Function::Create(sig, llvm::Function::InternalLinkage, "closure.destroy", module);
        b.SetInsertPoint(Block::Create(b.getContext(), "entry", drop));
        auto* ptr = drop->getArg(0);
        manageAt(layout, b.CreateInBoundsGEP(headerType(), ptr, b.getInt32(1)), false);
        auto freeFn = module.getOrInsertFunction("free", b.getVoidTy(), b.getPtrTy());
        b.CreateCall(freeFn, {ptr});
        b.CreateRetVoid();
        return drop;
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
        for (unsigned i = 0; i + 1 < thunk->arg_size(); ++i) args.push_back(thunk->getArg(i));
        auto* result = ir.CreateCall(function(f), args);
        convention(*result, f.signature);
        if (result->getType()->isVoidTy()) ir.CreateRetVoid();
        else ir.CreateRet(result);
        return thunk;
    }

    enum class Storage { Inline, Stack, Heap };

    Storage storageFor(llvm::StructType* layout, const LocalSymbol* local) {
        const auto bytes = module.getDataLayout().getTypeAllocSize(layout).getFixedValue();
        // Cap stack use per site. A captured Fn needs a destructor even if
        // the outer closure never leaves the frame.
        constexpr uint64_t stackBudget = 4096;
        if (!managed(layout)) {
            if (bytes <= sizeof(FunctionStorage::environment)) return Storage::Inline;
            if (local && bytes <= stackBudget && callOnly(*frame, *local)) return Storage::Stack;
        }
        return Storage::Heap;
    }

    Value* pack(const ClosureExpr& x, const LocalSymbol* local = nullptr) {
        auto it = closures.find(&x.function);
        if (it == closures.end() || it->second->captures.size() != x.elements.size())
            fail(x, "closure binding count mismatch");
        auto& d = *it->second;
        auto* layout = captureLayout(d);
        auto* pair = b.CreateInsertValue(llvm::Constant::getNullValue(fnType()), function(x.function), 0);
        const auto strategy = storageFor(layout, local);
        Value* env;
        if (strategy == Storage::Inline) {
            env = scratch(environmentType(), "env.inline");
            b.CreateStore(llvm::Constant::getNullValue(environmentType()), env);
        } else {
            auto* storage = llvm::StructType::get(headerType(), layout);
            const bool stack = strategy == Storage::Stack;
            Value* owner = stack ? scratch(storage, "env.stack") : buffer(storage, {});
            b.CreateStore(b.getInt64(1), owner);
            Value* destroy = stack ? static_cast<Value*>(llvm::ConstantPointerNull::get(b.getPtrTy()))
                                   : destructor(layout);
            b.CreateStore(destroy, b.CreateStructGEP(headerType(), owner, 1));
            env = b.CreateStructGEP(storage, owner, 1);
            pair = b.CreateInsertValue(pair, owner, 1);
        }
        for (unsigned i = 0; i < x.elements.size(); ++i) {
            if (&d.captures[i]->type != &x.elements[i]->type) fail(x, "closure binding type mismatch");
            auto* field = b.CreateStructGEP(layout, env, i);
            b.CreateAlignedStore(value(*x.elements[i]), field, llvm::Align(1));
        }
        if (strategy == Storage::Inline)
            return b.CreateInsertValue(pair, b.CreateLoad(environmentType(), env), 2);
        return pair;
    }

    // Address identity distinguishes even equal-sized, nominally different types.
    // Do not give these constants unnamed_addr: their addresses are observable.
    Value* descriptor(const Type& t) {
        auto& global = descriptors[&t];
        if (!global) {
            auto size = module.getDataLayout().getTypeAllocSize(type(t)).getFixedValue();
            // Independently compiled units must agree on built-in identities.
            // User-defined types currently have identity within one import graph.
            bool builtin = t.kind == TypeKind::Integer || t.kind == TypeKind::Float ||
                           t.kind == TypeKind::String || t.kind == TypeKind::Bool;
            global = new llvm::GlobalVariable(module, b.getInt64Ty(), true,
                builtin ? llvm::GlobalValue::WeakODRLinkage : llvm::GlobalValue::PrivateLinkage,
                b.getInt64(size), builtin ? "__elite.type." + typeName(t) : "elite.type");
        }
        return global;
    }

    Value* erased(const ValueExpr& input) {
        auto* v = value(input);
        if (input.type.kind == TypeKind::Parameter) return v;
        auto* slot = scratch(v->getType(), "generic.arg");
        b.CreateStore(v, slot);
        return slot;
    }

    Value* resultStorage(const Type& result) {
        if (result.kind != TypeKind::Parameter) return scratch(type(result), "generic.result");
        // The enclosing function forwards its own unknown T. Allocate once
        // per call site per frame, even if this expression occurs in a loop.
        auto* fn = function(*current);
        auto& entry = fn->getEntryBlock();
        llvm::IRBuilder<> alloc(&entry, entry.begin());
        auto* bytes = alloc.CreateLoad(b.getInt64Ty(), fn->getArg(0));
        auto* slot = alloc.CreateAlloca(b.getInt8Ty(), bytes, "generic.result");
        slot->setAlignment(llvm::Align(16));
        return slot;
    }

    Value* genericCall(const GenericCallExpr& x) {
        const auto& sig = x.function.signature;
        std::vector<Value*> args{value(x.descriptor)};
        for (size_t i = 0; i < x.arguments.size(); ++i) {
            auto& arg = *x.arguments[i];
            args.push_back(sig.parameters[i + 1]->kind == TypeKind::Parameter ? erased(arg) : value(arg));
        }
        Value* output = nullptr;
        if (sig.result.kind == TypeKind::Parameter) {
            output = resultStorage(x.type);
            args.push_back(output);
        }
        auto* call = b.CreateCall(function(x.function), args);
        convention(*call, sig);
        for (size_t i = 0; i < x.arguments.size(); ++i)
            if (sig.parameters[i + 1]->kind != TypeKind::Parameter) release(args[i + 1]);
        if (!output) return call;
        return x.type.kind == TypeKind::Parameter ? output : b.CreateLoad(type(x.type), output);
    }

    // A bound generic stores the entry and descriptor in a normal Fn value.
    // It never needs a per-signature adapter or a heap environment.
    Value* bindGeneric(const BoundGenericExpr& x) {
        auto* env = scratch(environmentType(), "generic.env");
        b.CreateStore(llvm::Constant::getNullValue(environmentType()), env);
        b.CreateAlignedStore(function(x.function), env, llvm::Align(1));
        auto* tag = b.CreateGEP(b.getPtrTy(), env, b.getInt32(1));
        b.CreateAlignedStore(value(x.descriptor), tag, llvm::Align(1));
        return b.CreateInsertValue(llvm::Constant::getNullValue(fnType()), b.CreateLoad(environmentType(), env), 2);
    }

    Value* boundCall(const Type& result, Value* env, const std::vector<Value*>& values) {
        auto* code = b.CreateAlignedLoad(b.getPtrTy(), env, llvm::Align(1));
        auto* tag = b.CreateGEP(b.getPtrTy(), env, b.getInt32(1));
        std::vector<Value*> args{b.CreateAlignedLoad(b.getPtrTy(), tag, llvm::Align(1))};
        for (auto* v : values) {
            if (result.kind == TypeKind::Parameter) args.push_back(v);
            else {
                auto* slot = scratch(v->getType(), "generic.arg");
                b.CreateStore(v, slot);
                args.push_back(slot);
            }
        }
        auto* output = resultStorage(result);
        args.push_back(output);
        auto* sig = llvm::FunctionType::get(b.getVoidTy(), std::vector<llvm::Type*>(args.size(), b.getPtrTy()), false);
        b.CreateCall(sig, code, args);
        return result.kind == TypeKind::Parameter ? output : b.CreateLoad(type(result), output);
    }

    Value* call(const CallExpr& x) {
        Value* pair = nullptr;
        Value* callee = nullptr;
        Value* env = nullptr;
        if (auto* direct = dynamic_cast<const DirectCallExpr*>(&x)) {
            if (!direct->typeArguments.empty() || dynamic_cast<const IntrinsicCallExpr*>(&x))
                fail(x, "unresolved generic or intrinsic");
            if (closures.contains(&direct->function)) fail(x, "missing closure environment");
            callee = function(direct->function);
        } else if (auto* indirect = dynamic_cast<const IndirectCallExpr*>(&x)) {
            if (x.signature.convention == Convention::CPointer) {
                callee = value(indirect->callee);
                guard(b.CreateIsNotNull(callee), "null.callback");
            } else {
                pair = value(indirect->callee);
                callee = b.CreateExtractValue(pair, 0);
                auto* inlineEnv = scratch(environmentType(), "env.inline");
                b.CreateStore(b.CreateExtractValue(pair, 2), inlineEnv);
                auto* owner = b.CreateExtractValue(pair, 1);
                auto* payload = b.CreateGEP(headerType(), owner, b.getInt32(1));
                env = b.CreateSelect(b.CreateIsNull(owner), inlineEnv, payload);
            }
        } else fail(x, "unsupported call");
        auto plan = abi(x.signature, env != nullptr);
        std::vector<Value*> args, originals;
        if (plan.result.memory) args.push_back(scratch(plan.result.memory, "c.sret"));
        for (unsigned i = 0; i < x.arguments.size(); ++i) {
            auto* arg = x.arguments[i];
            auto* v = value(*arg);
            originals.push_back(v);
            if (i < plan.params.size()) {
                explode(v, plan.params[i], args);
                continue;
            }
            auto* ty = v->getType();
            if (ty->isAggregateType() || ty->isVoidTy() || arg->type.kind == TypeKind::HeapArray)
                fail(*arg, "Expected scalar C variadic argument");
            if (ty->isFloatTy()) v = b.CreateFPExt(v, b.getDoubleTy());
            if (ty->isIntegerTy() && ty->getIntegerBitWidth() < 32)
                v = b.CreateIntCast(v, b.getInt32Ty(), signedInt(arg->type));
            args.push_back(v);
        }
        auto ordinary = [&]() -> Value* {
            if (env) args.push_back(env);
            auto* result = b.CreateCall(plan.signature, callee, args);
            convention(*result, x.signature);
            return result;
        };
        Value* result;
        // Both representations can flow through the same Fn parameter. The
        // callee and arguments above are evaluated once before dispatch.
        if (env && x.type.kind == TypeKind::Parameter) {
            result = boundCall(x.type, env, args);
        } else if (env && !args.empty() &&
                   std::all_of(x.signature.parameters.begin(), x.signature.parameters.end(),
                               [&](auto* p) { return p == &x.type; })) {
            auto* shared = block("generic");
            auto* normal = block("ordinary");
            auto* merge = block("call.end");
            b.CreateCondBr(b.CreateIsNull(callee), shared, normal);
            b.SetInsertPoint(shared);
            auto* a = boundCall(x.type, env, args);
            b.CreateBr(merge);
            b.SetInsertPoint(normal);
            auto* c = ordinary();
            b.CreateBr(merge);
            b.SetInsertPoint(merge);
            auto* phi = b.CreatePHI(type(x.type), 2);
            phi->addIncoming(a, shared);
            phi->addIncoming(c, normal);
            result = phi;
        } else result = ordinary();
        for (auto* v : originals) release(v);
        if (pair) release(pair);
        return unpack(x.signature.result, plan.result, [&](unsigned i) -> Value* {
            if (plan.result.memory) return args.front();
            if (plan.result.parts.size() < 2) return result;
            return b.CreateExtractValue(result, i);
        });
    }

    Value* value(const Expr& e) {
        auto* result = emit(e);
        if (!result && e.type.kind == TypeKind::Void) return nullptr;
        if (!result || result->getType() != type(e.type)) fail(e, "expression result type mismatch");
        return result;
    }

    Value* extent(const Type& source, Value* base) {
        if (source.kind == TypeKind::Slice) return b.CreateExtractValue(base, {1});
        if (source.kind == TypeKind::String)
            return b.CreateZExt(stringLength(base), b.getInt64Ty());
        if (auto* fixed = dynamic_cast<const ArrayType*>(&source))
            return b.getInt64(fixed->length);
        guard(b.CreateIsNotNull(base), "null.array");
        return b.CreateLoad(b.getInt64Ty(), base);
    }

    void destroyAllocation(const Type& target, Value* ptr) {
        auto release = module.getOrInsertFunction("free", b.getVoidTy(), b.getPtrTy());
        auto* array = dynamic_cast<const HeapArrayType*>(&target);
        auto* pointer = dynamic_cast<const PointerType*>(&target);
        if (!array && !pointer) fail(target, "expected pointer or heap array");
        auto* element = type(array ? array->element : pointer->element);
        if (managed(element)) {
            auto* drop = block("delete.elements");
            auto* end = block("delete.end");
            b.CreateCondBr(b.CreateIsNull(ptr), end, drop);
            b.SetInsertPoint(drop);
            if (array) {
                auto* offset = b.getInt64(headerSize(element, array->rank));
                auto* data = b.CreateInBoundsGEP(b.getInt8Ty(), ptr, offset);
                manageRange(element, data, b.CreateLoad(b.getInt64Ty(), ptr), false);
            } else manageAt(element, ptr, false);
            b.CreateBr(end);
            b.SetInsertPoint(end);
        }
        b.CreateCall(release, {ptr});
    }

    Value* slice(const SliceExpr& x) {
        auto* base = x.object.type.kind == TypeKind::Array
            ? address(dynamic_cast<const LoadExpr&>(x.object).place) : value(x.object);
        auto* size = extent(x.object.type, base);
        auto bound = [&](const ValueExpr* expr, Value* fallback) -> Value* {
            if (!expr) return fallback;
            return b.CreateIntCast(value(*expr), b.getInt64Ty(), signedInt(expr->type));
        };
        auto* first = bound(x.lower, b.getInt64(0));
        auto* last = bound(x.upper, size);
        guard(b.CreateAnd(b.CreateICmpULE(first, last), b.CreateICmpULE(last, size)), "slice.bounds");
        auto* count = b.CreateSub(last, first);
        if (x.type.kind == TypeKind::String) {
            auto fn = module.getOrInsertFunction("elite_string_slice", b.getPtrTy(), b.getPtrTy(), b.getInt32Ty());
            auto* start = b.CreateInBoundsGEP(b.getInt8Ty(), base, first);
            return b.CreateCall(fn, {start, b.CreateTrunc(count, b.getInt32Ty())});
        }
        auto* element = type(dynamic_cast<const SliceType&>(x.type).element);
        Value* data = base;
        if (auto* heap = dynamic_cast<const HeapArrayType*>(&x.object.type))
            data = b.CreateInBoundsGEP(b.getInt8Ty(), base, b.getInt64(headerSize(element, heap->rank)));
        else if (x.object.type.kind == TypeKind::Slice)
            data = b.CreateExtractValue(base, {0});
        auto* start = b.CreateInBoundsGEP(element, data, first);
        auto* view = b.CreateInsertValue(llvm::UndefValue::get(type(x.type)), start, {0});
        return b.CreateInsertValue(view, count, {1});
    }

    Value* emit(const Expr& e) {
        if (auto* x = dynamic_cast<const TypeValueExpr*>(&e)) return descriptor(x->represented);
        if (auto* x = dynamic_cast<const TypeViewExpr*>(&e)) {
            if (x->type.kind == TypeKind::Parameter) return erased(x->operand);
            return b.CreateAlignedLoad(type(x->type), value(x->operand), llvm::Align(1));
        }
        if (auto* x = dynamic_cast<const GenericCallExpr*>(&e)) return genericCall(*x);
        if (auto* x = dynamic_cast<const BoundGenericExpr*>(&e)) return bindGeneric(*x);
        if (auto* x = dynamic_cast<const SliceExpr*>(&e)) return slice(*x);
        if (auto* x = dynamic_cast<const AllocateExpr*>(&e)) return allocate(*x);
        if (auto* closure = dynamic_cast<const ClosureExpr*>(&e)) return pack(*closure);
        if (auto* aggregate = dynamic_cast<const AggregateExpr*>(&e)) {
            const StructDecl* decl = nullptr;
            const ArrayType* array = nullptr;
            if (dynamic_cast<const ConstructExpr*>(&e)) decl = &definition(e.type);
            if (dynamic_cast<const ArrayExpr*>(&e)) array = dynamic_cast<const ArrayType*>(&e.type);
            auto tuple = dynamic_cast<const TupleExpr*>(&e) ? dynamic_cast<const TupleType*>(&e.type) : nullptr;
            if (!decl && !array && !tuple) fail(e, "unsupported aggregate");
            const auto count = decl ? decl->fields.size() : tuple ? tuple->elements.size() : array->length;
            if (count != aggregate->elements.size() || count > std::numeric_limits<unsigned>::max())
                fail(e, "invalid aggregate length");
            Value* result = llvm::Constant::getNullValue(type(e.type));
            for (unsigned i = 0; i < count; ++i) {
                auto* element = aggregate->elements[i];
                auto* expected = decl ? &decl->fields[i]->type : tuple ? tuple->elements[i] : &array->element;
                if (!element || &element->type != expected) fail(e, "invalid aggregate element");
                result = b.CreateInsertValue(result, value(*element), {i});
            }
            return result;
        }
        if (auto* x = dynamic_cast<const EnumConstant*>(&e)) {
            const auto& enumeration = static_cast<const EnumType&>(x->type);
            return llvm::ConstantInt::get(type(x->type), enumeration.values.at(x->tag));
        }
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
        if (auto* x = dynamic_cast<const FunctionRefExpr*>(&e)) {
            if (type(e.type)->isPointerTy()) return function(x->function);
            if (x->function.signature.convention == Convention::CVariadic)
                fail(e, "Variadic functions require a direct call");
            return b.CreateInsertValue(llvm::Constant::getNullValue(type(e.type)), adapter(x->function), 0);
        }
        if (auto* x = dynamic_cast<const CallExpr*>(&e)) return call(*x);
        if (auto* x = dynamic_cast<const LoadExpr*>(&e)) {
            if (&x->place.type != &e.type || e.type.kind == TypeKind::Void) fail(e, "invalid load");
            auto* ptr = address(x->place);
            manageAt(type(e.type), ptr, true);
            auto* result = b.CreateLoad(type(e.type), ptr);
            return result;
        }
        if (auto* x = dynamic_cast<const AddressOfExpr*>(&e)) return address(x->place);
        if (auto* x = dynamic_cast<const BorrowExpr*>(&e)) return address(x->place);
        if (auto* x = dynamic_cast<const PointerExpr*>(&e)) return pointer(*x);
        if (dynamic_cast<const VoidExpr*>(&e)) return nullptr;
        if (auto* x = dynamic_cast<const PointerUpdateExpr*>(&e)) {
            auto* slot = address(x->target);
            auto* old = b.CreateLoad(b.getPtrTy(), slot);
            auto* next = advance(x->target.type, old, value(x->offset), signedInt(x->offset.type), x->subtract);
            b.CreateStore(next, slot);
            return next;
        }
        if (auto* x = dynamic_cast<const PostfixExpr*>(&e)) {
            auto* ptr = address(x->target);
            auto* ty = type(e.type);
            auto* old = b.CreateLoad(ty, ptr);
            bool inc = x->operation == BinaryOp::Add;
            if (e.type.kind == TypeKind::Pointer) {
                b.CreateStore(advance(e.type, old, b.getInt32(1), false, !inc), ptr);
            } else if (e.type.kind == TypeKind::Float) {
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
            auto* next = value(x->value);
            manageAt(next->getType(), ptr, false);
            auto* store = b.CreateStore(next, ptr);
            if (e.type.kind == TypeKind::Void) return store;
            manageAt(next->getType(), ptr, true);
            return next;
        }
        if (auto* x = dynamic_cast<const BinaryExpr*>(&e)) return binary(*x);
        if (auto* x = dynamic_cast<const CompareExpr*>(&e)) return compare(*x);
        if (auto* x = dynamic_cast<const ConversionExpr*>(&e)) return convert(*x);
        if (auto* x = dynamic_cast<const UnaryExpr*>(&e)) {
            auto* v = value(x->operand);
            if (x->operation == UnaryOp::Length) {
                auto* size = extent(x->operand.type, v);
                guard(b.CreateICmpULE(size, b.getInt64(INT32_MAX)), "length.overflow");
                release(v);
                return b.CreateTrunc(size, b.getInt32Ty());
            }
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
            statements(x->body, false);
            if (done()) fail(e, "block expression terminated before result");
            auto* result = value(x->result);
            cleanup(x->body.onFallthrough);
            slots = std::move(saved);
            return result;
        }
        fail(e, "unsupported expression");
    }

    void cleanup(const Cleanups& actions) {
        for (auto* action : actions) statement(action->action);
    }

    void statements(const BlockStmt& body, bool finish = true) {
        for (auto* s : body.statements) {
            if (done()) break;
            statement(*s);
        }
        if (finish && !done()) cleanup(body.onFallthrough);
    }

    void branch(const IfStmt& x) {
        if (auto literal = dynamic_cast<const BoolConstant*>(&x.condition)) {
            auto saved = slots;
            if (literal->value) statement(x.thenBranch);
            else if (x.elseBranch) statement(*x.elseBranch);
            slots = std::move(saved);
            return;
        }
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
            b.SetInsertPoint(body);
            statement(x.body);
            if (!done()) b.CreateBr(next);
            if (counted) {
                b.SetInsertPoint(next);
                release(value(counted->step));
                b.CreateBr(test);
            }
            // A do-loop can return or break on every path before the
            // first test. Do not manufacture a fallthrough from dead code.
            b.SetInsertPoint(test);
            if (llvm::pred_empty(test)) b.CreateUnreachable();
            else if (auto literal = dynamic_cast<const BoolConstant*>(&x.condition))
                b.CreateBr(literal->value != (x.test == Test::DoUntil) ? body : exit);
            else {
                auto* condition = value(x.condition);
                if (x.test == Test::DoUntil) condition = b.CreateNot(condition);
                b.CreateCondBr(condition, body, exit);
            }
            loops.erase(&x.label);
            b.SetInsertPoint(exit);
            if (llvm::pred_empty(exit)) b.CreateUnreachable();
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
            if (current->signature.result.kind == TypeKind::Parameter) {
                auto* fn = function(*current);
                auto* bytes = b.CreateLoad(b.getInt64Ty(), fn->getArg(0));
                b.CreateMemCpy(fn->getArg(fn->arg_size() - 1), llvm::MaybeAlign(), result, llvm::MaybeAlign(), bytes);
                result = nullptr;
            }
            cleanup(x->onExit);
            auto plan = abi(current->signature);
            if (plan.result.memory) {
                b.CreateStore(result, function(*current)->getArg(0));
                b.CreateRetVoid();
            } else if (!plan.result.parts.empty()) {
                std::vector<Value*> parts;
                explode(result, plan.result, parts);
                Value* packed = parts.front();
                if (parts.size() > 1) {
                    packed = llvm::PoisonValue::get(plan.signature->getReturnType());
                    for (unsigned i = 0; i < parts.size(); ++i)
                        packed = b.CreateInsertValue(packed, parts[i], i);
                }
                b.CreateRet(packed);
            } else if (result) b.CreateRet(result);
            else b.CreateRetVoid();
        } else if (auto* x = dynamic_cast<const VariableDeclStmt*>(&s)) {
            if (auto* closure = dynamic_cast<const ClosureExpr*>(x->initializer))
                bind(x->variable, pack(*closure, &x->variable));
            else if (!x->initializer && x->variable.type.kind == TypeKind::Struct && definition(x->variable.type).isUnion)
                bind(x->variable, llvm::Constant::getNullValue(type(x->variable.type)));
            else
                bind(x->variable, x->initializer ? value(*x->initializer) : nullptr);
        } else if (auto* x = dynamic_cast<const FreeStmt*>(&s)) {
            destroyAllocation(x->target.type, value(x->target));
        } else if (auto* x = dynamic_cast<const ExprStmt*>(&s)) {
            auto* result = value(x->expression);
            release(result);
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
        if (name == "elite_string_concat" || name == "elite_string_slice") fail(f, "reserved string runtime symbol");
        if (name == "calloc" || name == "free") fail(f, "reserved allocator symbol " + name);
        if (f.name.empty() || name.starts_with("llvm.") || module.getNamedValue(name))
            fail(f, "invalid or duplicate function " + f.name);
        auto linkage = d.body && !d.isPublic ? llvm::Function::InternalLinkage
                                             : llvm::Function::ExternalLinkage;
        if (!d.captures.empty()) closures.emplace(&f, &d);
        auto* fn = llvm::Function::Create(signature(f.signature, !d.captures.empty()), linkage, name, module);
        convention(*fn, f.signature);
        if (!f.signature.parameters.empty() && f.signature.parameters.front()->kind == TypeKind::RuntimeType) {
            fn->addFnAttr(llvm::Attribute::NoInline);
            fn->addFnAttr(llvm::Attribute::NoIPA);
            fn->addFnAttr(llvm::Attribute::NoDuplicate);
        }
        functions.emplace(&f, fn);
        auto plan = abi(f.signature);
        for (unsigned i = 0; i < d.parameters.size(); ++i)
            fn->getArg(plan.params[i].first)->setName(d.parameters[i]->name);
    }

    void define(const FunctionDecl& d) {
        if (!d.body) return;
        current = &d.function;
        frame = d.body;
        slots.clear();
        owned.clear();
        b.SetInsertPoint(block("entry"));
        auto plan = abi(current->signature);
        for (unsigned i = 0; i < d.parameters.size(); ++i) {
            auto& a = plan.params[i];
            bind(*d.parameters[i], unpack(d.parameters[i]->type, a, [&](unsigned j) -> Value* {
                return function(*current)->getArg(a.first + j);
            }));
        }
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
        if (owned.empty()) return;
        std::vector<llvm::ReturnInst*> exits;
        for (auto& bb : *function(*current))
            if (auto* ret = llvm::dyn_cast<llvm::ReturnInst>(bb.getTerminator())) exits.push_back(ret);
        for (auto* ret : exits) {
            auto* result = ret->getReturnValue();
            auto* bb = ret->getParent();
            ret->eraseFromParent();
            b.SetInsertPoint(bb);
            for (auto* slot : owned) manageAt(slot->getAllocatedType(), slot, false);
            if (result) b.CreateRet(result);
            else b.CreateRetVoid();
        }
    }
};
}

std::unique_ptr<llvm::Module> lower(const IR::Module& source, llvm::LLVMContext& context,
                                    std::span<const IR::Module* const> dependencies) {
#if defined(__linux__) && defined(__x86_64__)
    // LLVM's empty layout aligns i64 to four bytes, unlike SysV AMD64.
    auto module = lower(source, context, llvm::DataLayout("e-p:64:64-i64:64"), dependencies);
    // Text IR is consumed by llc or ORC, which supplies the full target layout.
    module->setDataLayout("");
    return module;
#else
    return lower(source, context, llvm::DataLayout(""), dependencies);
#endif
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
        IR::verify(package);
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
        if (stmt.is<AST::FunctionDecl>() || stmt.is<AST::UnionDecl>() || stmt.is<AST::StructDecl>() || stmt.is<AST::EnumDecl>())
            return emitIR(pass.translate(context, program, "Elite"));
    return emitIR(pass.translateMain(context, program));
}
}
