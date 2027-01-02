#include "IR/Builtin.h"
#include "Elite/CodeGen/CodeGen.h"
#include "CrossTarget.h"
#include <llvm-c/Transforms/PassBuilder.h>
#include "IR/Traversal.h"
#include "Translater/IRTranslate.h"
#include "IR/Reflection.h"
#include "CBuilder.h"
#include <llvm-c/Target.h>
#include "LLVMMessage.h"
#include <memory>
#include <unordered_map>
#include <unordered_set>
#include <algorithm>
#include <cstring>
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
    CBuilder b;
    // Borrow the module's layout. Index widths still require DataLayout in LLVM 23.
    LLVMTargetDataRef target = LLVMGetModuleDataLayout(llvm::wrap(&module));
    uint64_t sizeOf(llvm::Type* t) const { return LLVMABISizeOfType(target, llvm::wrap(t)); }
    llvm::Align alignmentOf(llvm::Type* t) const { return llvm::Align(LLVMABIAlignmentOfType(target, llvm::wrap(t))); }
    uint64_t offsetOf(llvm::StructType* t, unsigned i) const { return LLVMOffsetOfElement(target, llvm::wrap(t), i); }
    llvm::Type* wordType() const {
        return llvm::unwrap(LLVMIntPtrTypeInContext(llvm::wrap(&module.getContext()), target));
    }

    std::unordered_map<const FunctionSymbol*, llvm::Function*> functions;
    std::unordered_map<const Type*, Value*> descriptors;
    std::unordered_set<const FunctionSymbol*> textExports;
    std::unordered_set<const VariableSymbol*> addressTaken;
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
    const LocalSymbol* nrvo = nullptr;

    // Resolve nominal identity once per module. Pointer fields never recurse into
    // their pointee. An opaque record reached by value is an illegal layout cycle.
    std::unordered_map<const TypeSymbol*, llvm::StructType*> records;

    std::uint64_t maxBytes() const {
        // Object sizes must fit a signed GEP index and LLVM's fixed bit count.
        const auto bits = std::min(61u, module.getDataLayout().getIndexSizeInBits(0) - 1);
        return (std::uint64_t{1} << bits) - 1;
    }

    // Keep the named type distinct from ordinary two-word records. The
    // layout and tag bits are shared with runtime/src/stdlib_api.h.
    llvm::StructType* stringTy = nullptr;
    llvm::StructType* textType() {
        if (!stringTy) {
            stringTy = b.namedStruct("elite.String");
            b.setBody(stringTy, {b.getInt64Ty(), b.getInt64Ty()});
        }
        return stringTy;
    }

    Value* literal(const std::string& bytes) {
        Value* first;
        uint64_t second = 0;
        if (bytes.size() <= 14) {
            uint64_t words[2] = {(bytes.size() << 1) | 1, 0};
            for (size_t i = 0; i < bytes.size(); ++i)
                words[(i+1)/8] |= uint64_t(uint8_t(bytes[i])) << (8*((i+1)%8));
            first = b.getInt64(words[0]);
            second = words[1];
        } else {
            auto* data = b.CreateGlobalString(bytes);
            first = b.CreatePtrToInt(b.CreateGEP(b.getInt8Ty(), data, b.getInt64(2)), b.getInt64Ty());
            second = bytes.size();
        }
        auto* v = b.CreateInsertValue(b.undef(textType()), first, 0);
        return b.CreateInsertValue(v, b.getInt64(second), 1);
    }

    Value* raw(Value* v, Value* storage = nullptr) {
        if (v->getType() != textType()) return v;
        if (!storage) {
            storage = scratch(textType(), "text.bytes");
            b.CreateStore(v, storage);
        }
        auto* bits = b.CreateExtractValue(v, 0);
        auto* small = b.CreateTrunc(bits, b.getInt1Ty());
        auto* fixed = b.CreateIsNotNull(b.CreateAnd(bits, b.getInt64(2)));
        auto* offset = b.CreateSelect(fixed, b.getInt64(-2), b.getInt64(8));
        auto* external = b.CreateIntToPtr(b.CreateAdd(bits, offset), b.getPtrTy());
        auto* local = b.CreateGEP(b.getInt8Ty(), storage, b.getInt64(1));
        return b.CreateSelect(b.CreateOr(small, b.CreateIsNull(bits)), local, external);
    }

    Value* textValue(Value* v) {
        // A C result may be unaligned or borrowed. Copy before dropping args.
        guard(b.CreateIsNotNull(v), "null.string");
        auto* n = b.CreateCall(module.getOrInsertFunction("strlen", wordType(), b.getPtrTy()), {v});
        guard(b.CreateICmp(LLVMIntULE, n, b.integer(wordType(), INT32_MAX)), "string.too.long");
        auto copy = module.getOrInsertFunction("elite_string_slice", textType(), b.getPtrTy(), b.getInt32Ty());
        return b.CreateCall(copy, {v, b.CreateIntCast(n, b.getInt32Ty(), false)});
    }

    llvm::Function *textRetain = nullptr, *textRelease = nullptr;

    // Mirror runtime/src/strings.cpp. Only non-null, untagged words own
    // heap storage. Keep this check visible to the inliner and constant folding.
    llvm::Function* textOperation(bool retain) {
        auto*& op = retain ? textRetain : textRelease;
        if (op) return op;
        CBuilder::InsertPointGuard restore(b);
        auto* sig = b.signature(b.getVoidTy(), {b.getInt64Ty()}, false);
        op = b.addFunction(sig, LLVMInternalLinkage, retain ? "text.retain" : "text.release", module);
        b.SetInsertPoint(b.appendBlock("entry", op));
        auto* update = b.appendBlock("update", op);
        auto* done = b.appendBlock("done", op);
        auto* bits = op->getArg(0);
        auto* untagged = b.CreateIsNull(b.CreateAnd(bits, b.getInt64(3)));
        b.CreateCondBr(b.CreateAnd(b.CreateIsNotNull(bits), untagged), update, done);
        b.SetInsertPoint(update);
        auto runtime = module.getOrInsertFunction(retain ? "elite_string_retain" : "elite_string_release",
                                                  b.getVoidTy(), b.getInt64Ty());
        b.CreateCall(runtime, {bits});
        b.CreateBr(done);
        b.SetInsertPoint(done);
        b.CreateRetVoid();
        return op;
    }

    void textRef(Value* data, bool retain) {
        if (llvm::isa<llvm::Constant>(data)) return;
        b.CreateCall(textOperation(retain), {b.CreateExtractValue(data, 0)});
    }

    // Option and Result overlap their alternatives. Only the enclosing
    // record knows which payload owns native references.
    struct Alternatives { llvm::Type *yes, *no; };
    std::unordered_map<llvm::Type*, Alternatives> tagged;

    llvm::StructType* record(const StructDecl& decl) {
        if (auto it = records.find(&decl.record); it != records.end()) {
            if (it->second->isOpaque()) fail(decl, "recursive struct layout");
            return it->second;
        }
        auto* result = b.namedStruct(decl.record.name);
        records.emplace(&decl.record, result);
        std::vector<llvm::Type*> fields;
        std::uint64_t bytes = 0;
        for (auto* field : decl.fields) {
            auto* element = type(field->type);
            if (!llvm::StructType::isValidElementType(element) || !element->isSized())
                fail(*field, "unsized struct field");
            if (decl.isUnion) {
                bytes = std::max(bytes, sizeOf(element));
                if (fields.empty() || alignmentOf(element) > alignmentOf(fields.front()))
                    fields = {element};
                continue;
            }
            // Bound the running size before LLVM computes offsets and bit sizes.
            bytes = llvm::alignTo(bytes, alignmentOf(element));
            auto size = sizeOf(element);
            if (bytes > maxBytes() || size > maxBytes() - bytes)
                fail(*field, "struct layout overflow");
            bytes += size;
            fields.push_back(element);
        }
        if (decl.isUnion) {
            // A zero-length array supplies alignment without creating padding
            // inside the payload. Aggregate copies preserve every storage byte.
            if (fields.empty() || bytes > maxBytes()) fail(decl, "invalid union layout");
            fields = {b.array(fields.front(), 0), b.array(b.getInt8Ty(), bytes)};
        }
        b.setBody(result, fields);
        if (!decl.isUnion && fields.size() == 2 && fields[0] == b.getInt1Ty() &&
            decl.fields[1]->name.ends_with("$payload") && decl.fields[1]->type.kind == TypeKind::Struct) {
            const auto& payload = definition(decl.fields[1]->type);
            bool option = decl.fields[0]->name.ends_with("$present");
            if (payload.isUnion && payload.fields.size() == 2 &&
                (option || decl.fields[0]->name.ends_with("$ok"))) {
                auto* yes = type(payload.fields[option ? 1 : 0]->type);
                auto* no = type(payload.fields[option ? 0 : 1]->type);
                if (managed(yes) || managed(no)) tagged.emplace(result, Alternatives{yes, no});
            }
        }
        if (sizeOf(result) > maxBytes())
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
            auto result = b.structure(fields);
            if (sizeOf(result) > maxBytes())
                fail(t, "tuple layout overflow");
            return result;
        }
        case TypeKind::Array: {
            auto* array = dynamic_cast<const ArrayType*>(&t);
            if (!array) fail(t, "invalid array type");
            auto* element = type(array->element);
            if (!llvm::ArrayType::isValidElementType(element) || !element->isSized())
                fail(t, "unsized array element");
            const auto stride = sizeOf(element);
            if (stride && array->length > maxBytes() / stride)
                fail(t, "array layout overflow");
            return b.array(element, array->length);
        }
        case TypeKind::Void: return b.getVoidTy();
        case TypeKind::Enum: return type(static_cast<const EnumType&>(t).underlying);
        case TypeKind::Bool: return b.getInt1Ty();
        case TypeKind::Function:
            if (static_cast<const FunctionType&>(t).convention == Convention::CPointer) return b.getPtrTy();
            return fnType();
        case TypeKind::Slice: return b.structure({b.getPtrTy(), b.getInt64Ty()});
        case TypeKind::String: return textType();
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
        bool rawText = false;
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
            auto* ty = record(d);
            for (unsigned i = 0; i < d.fields.size(); ++i)
                classify(d.fields[i]->type, offset + offsetOf(ty, i), integer);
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
            if (sig.convention != Convention::Elite && t.kind == TypeKind::String) {
                a.rawText = true;
                ty = b.getPtrTy();
                if (result) plan.result = a;
            }
            if (sig.convention == Convention::Elite || !ty->isAggregateType()) {
                // SysV returns aggregates larger than 16 bytes through a hidden
                // pointer. Use that buffer directly so callers can supply the
                // destination slot. Smaller Elite structs stay by value so they
                // can travel in registers.
                if (result && sig.convention == Convention::Elite && t.kind == TypeKind::Struct &&
                    ty->isAggregateType() && sizeOf(ty) > 16) {
                    a.memory = ty;
                    args.push_back(b.getPtrTy());
                    plan.result = a;
                    ++gp;
                    return b.getVoidTy();
                }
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
            if (auto triple = EliteTarget::triple()) {
                llvm::Triple abi(triple);
                if (abi.getArch() != llvm::Triple::x86_64 || !abi.isOSLinux())
                    fail(t, "C records require x86-64 Linux");
            }
            if (LLVMPointerSize(target) != 8 || LLVMByteOrder(target) != LLVMLittleEndian) fail(t, "Unsupported C data layout");
            bool integer[2]{};
            classify(t, 0, integer);
            auto size = sizeOf(ty);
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
                ty = a.parts.size() == 1 ? a.parts.front() : b.structure(a.parts);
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
        plan.signature = b.signature(ret, args, sig.convention == Convention::CVariadic);
        return plan;
    }

    llvm::FunctionType* signature(const FunctionType& sig, bool environment = false) {
        return abi(sig, environment).signature;
    }

    Value* partAddress(Value* ptr, unsigned i) {
        return b.CreateGEP(b.getInt8Ty(), ptr, b.getInt64(i * 8));
    }

    void explode(Value* v, const ABIArg& a, std::vector<Value*>& out) {
        if (!a.memory && a.parts.empty()) return out.push_back(a.rawText ? raw(v) : v);
        auto* ptr = scratch(v->getType(), "c.arg");
        b.CreateStore(v, ptr);
        if (a.memory) return out.push_back(ptr);
        for (unsigned i = 0; i < a.parts.size(); ++i)
            out.push_back(b.CreateLoad(a.parts[i], partAddress(ptr, i), 1));
    }

    template<class Get>
    Value* unpack(const Type& t, const ABIArg& a, Get get) {
        if (a.memory) return b.CreateLoad(type(t), get(0));
        if (a.parts.empty()) return a.rawText ? textValue(get(0)) : get(0);
        auto* ptr = scratch(type(t), "c.record");
        for (unsigned i = 0; i < a.parts.size(); ++i)
            b.CreateStore(get(i), partAddress(ptr, i), 1);
        return b.CreateLoad(type(t), ptr);
    }

    // Narrow scalar ABI attributes belong on both declarations and call sites.
    template<class F>
    void convention(F& fn, const FunctionType& sig) {
        auto ref = llvm::wrap(&fn);
        constexpr bool call = std::is_same_v<F, llvm::CallInst>;
        if constexpr (call) LLVMSetInstructionCallConv(ref, LLVMCCallConv);
        else LLVMSetFunctionCallConv(ref, LLVMCCallConv);
        auto ctx = llvm::wrap(&b.getContext());
        auto add = [&](unsigned index, std::string_view name, llvm::Type* ty = nullptr, uint64_t value = 0) {
            auto kind = LLVMGetEnumAttributeKindForName(name.data(), name.size());
            if (!kind) throw std::logic_error("Unknown LLVM attribute: " + std::string(name));
            auto attr = ty ? LLVMCreateTypeAttribute(ctx, kind, llvm::wrap(ty))
                           : LLVMCreateEnumAttribute(ctx, kind, value);
            if constexpr (call) LLVMAddCallSiteAttribute(ref, index, attr);
            else LLVMAddAttributeAtIndex(ref, index, attr);
        };
        auto plan = abi(sig);
        // LLVM C attribute indices use 0 for the result and 1 for the first argument.
        if (plan.result.memory) add(1, "sret", plan.result.memory);
        if (sig.convention == Convention::Elite) return;
        auto extend = [&](const Type& t, unsigned index) {
            auto* ty = type(t);
            if (ty->isIntegerTy() && ty->getIntegerBitWidth() < 32)
                add(index, signedInt(t) ? "signext" : "zeroext");
        };
        extend(sig.result, LLVMAttributeReturnIndex);
        for (unsigned i = 0; i < sig.parameters.size(); ++i) {
            auto& a = plan.params[i];
            if (a.memory) {
                add(1 + a.first, "byval", a.memory);
                add(1 + a.first, "align", nullptr, 8);
            }
            extend(*sig.parameters[i], 1 + a.first);
        }
    }

    llvm::Function* function(const FunctionSymbol& f) {
        auto it = functions.find(&f);
        if (it == functions.end()) fail(f, "undeclared function " + f.name);
        return it->second;
    }

    Block* block(const char* name) {
        return b.appendBlock(name, function(*current));
    }
    bool done() { return b.GetInsertBlock()->hasTerminator(); }

    Value* allocateSlot(const VariableSymbol& v) {
        if (v.type.kind == TypeKind::Void || slots.contains(&v))
            fail(v, "invalid variable " + v.name);
        Value* slot = nullptr;
        if (nrvo && &v == nrvo) slot = function(*current)->getArg(0);
        else {
            // Allocate once even when a declaration executes inside a loop.
            auto& entry = function(*current)->getEntryBlock();
            CBuilder alloc(&entry, entry.begin());
            slot = alloc.CreateAlloca(type(v.type), nullptr, v.name + ".addr");
        }
        slots.emplace(&v, slot);
        return slot;
    }

    void bind(const VariableSymbol& v, Value* init, bool imported = false) {
        auto* slot = allocateSlot(v);
        if (!imported && dynamic_cast<const ParameterSymbol*>(&v)) b.CreateStore(init, slot); // borrowed
        else initialize(slot, type(v.type), init, nrvo && &v == nrvo);
    }

    void guard(Value* valid, const char* reason) {
        if (auto c = llvm::dyn_cast<llvm::ConstantInt>(valid); c && c->isOne()) return;
        auto* ok = block("checked");
        auto* trap = block(reason);
        b.CreateCondBr(valid, ok, trap);
        b.SetInsertPoint(trap);
        b.trap();
        b.CreateUnreachable();
        b.SetInsertPoint(ok);
    }

    // A heap array points at its allocation base. The header stores total
    // length followed by each extent, then padding for the element ABI.
    uint64_t headerSize(llvm::Type* element, size_t rank) {
        if (!rank) return 0;
        return llvm::alignTo(8 * (rank + 1), alignmentOf(element));
    }

    Value* buffer(llvm::Type* element, llvm::ArrayRef<Value*> shape) {
        auto stride = std::max<uint64_t>(1, sizeOf(element));
        auto header = headerSize(element, shape.size());
        auto* limit = b.getInt64((maxBytes() - header) / stride);
        Value* total = b.getInt64(1);
        for (auto* n : shape) {
            guard(b.CreateICmp(LLVMIntULE, n, limit), "invalid.length");
            auto* divisor = b.CreateSelect(b.CreateIsNull(n), b.getInt64(1), n);
            guard(b.CreateICmp(LLVMIntULE, total, b.CreateUDiv(limit, divisor)), "array.overflow");
            total = b.CreateMul(total, n);
        }
        auto* bytes = b.CreateAdd(b.getInt64(header), b.CreateMul(total, b.getInt64(stride)));
        auto* word = wordType();
        auto callocFn = module.getOrInsertFunction("calloc", b.getPtrTy(), word, word);
        auto* ptr = b.CreateCall(callocFn, {b.integer(word, 1), b.CreateIntCast(bytes, word, false)});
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
        auto stride = std::max<uint64_t>(1, sizeOf(cell));
        guard(b.CreateICmp(LLVMIntULE, shape.at(1), b.getInt64((maxBytes() - headerSize(cell, 1)) / stride)),
              "invalid.columns");
        auto* ptr = buffer(element, {shape[0]});
        auto* data = b.CreateInBoundsGEP(b.getInt8Ty(), ptr, b.getInt64(headerSize(element, 1)));
        auto* start = b.GetInsertBlock();
        auto* test = block("rows.test");
        auto* body = block("rows.init");
        auto* end = block("rows.done");
        b.CreateBr(test);
        b.SetInsertPoint(test);
        auto* i = b.CreatePHI(b.getInt64Ty());
        b.incoming(i, b.getInt64(0), start);
        b.CreateCondBr(b.CreateICmp(LLVMIntULT, i, shape[0]), body, end);
        b.SetInsertPoint(body);
        auto* cells = buffer(cell, {shape[1]});
        b.CreateStore(cells, b.CreateInBoundsGEP(element, data, i));
        b.incoming(i, b.CreateAdd(i, b.getInt64(1)), b.GetInsertBlock());
        b.CreateBr(test);
        b.SetInsertPoint(end);
        return ptr;
    }

    Value* stringLength(Value* text) {
        auto* bits = b.CreateExtractValue(text, 0);
        auto* tag = b.CreateAnd(bits, b.getInt64(255));
        auto* n = b.CreateSelect(b.CreateTrunc(bits, b.getInt1Ty()),
                                 b.CreateLShr(tag, b.getInt64(1)), b.CreateExtractValue(text, 1));
        return b.CreateTrunc(n, b.getInt32Ty());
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
            CBuilder alloc(&entry, entry.begin());
            auto* slot = alloc.CreateAlloca(type(tmp->type), nullptr, "temporary");
            initialize(slot, type(tmp->type), value(tmp->value));
            return slot;
        }
        if (auto* item = dynamic_cast<const IndexExpr*>(&p)) {
            if (item->object.type.kind == TypeKind::String) {
                if (item->indices.size() != 1 || item->indices.front()->type.kind != TypeKind::Integer)
                    fail(p, "invalid string index");
                auto* storage = address(item->object);
                auto* text = b.CreateLoad(textType(), storage);
                auto& i = *item->indices.front();
                auto* index = b.CreateIntCast(value(i), b.getInt64Ty(), signedInt(i.type));
                auto* size = b.CreateZExt(stringLength(text), b.getInt64Ty());
                guard(b.CreateICmp(LLVMIntULT, index, size), "string.bounds");
                return b.CreateInBoundsGEP(b.getInt8Ty(), raw(text, storage), index);
            }
            if (item->object.type.kind == TypeKind::Slice) {
                auto* view = b.CreateLoad(type(item->object.type), address(item->object));
                auto& i = *item->indices.at(0);
                auto* index = b.CreateIntCast(value(i), b.getInt64Ty(), signedInt(i.type));
                guard(b.CreateICmp(LLVMIntULT, index, b.CreateExtractValue(view, 1)), "index.out.of.bounds");
                return b.CreateInBoundsGEP(type(p.type), b.CreateExtractValue(view, 0), index);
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
                guard(b.CreateICmp(LLVMIntULT, part, extent), "index.out.of.bounds");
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
        auto* zero = b.integer(base->getType(), 0);
        auto* one = b.integer(base->getType(), 1);
        if (sign) {
            auto* invalid = block("power.negative");
            auto* ok = block("power.start");
            b.CreateCondBr(b.CreateICmp(LLVMIntSLT, exponent, zero), invalid, ok);
            b.SetInsertPoint(invalid);
            b.trap();
            b.CreateUnreachable();
            b.SetInsertPoint(ok);
        }
        auto* start = b.GetInsertBlock();
        auto* test = block("power.test");
        auto* step = block("power.step");
        auto* end = block("power.end");
        b.CreateBr(test);
        b.SetInsertPoint(test);
        auto* factor = b.CreatePHI(base->getType());
        auto* n = b.CreatePHI(base->getType());
        auto* result = b.CreatePHI(base->getType());
        b.incoming(factor, base, start);
        b.incoming(n, exponent, start);
        b.incoming(result, one, start);
        b.CreateCondBr(b.CreateICmp(LLVMIntEQ, n, zero), end, step);
        b.SetInsertPoint(step);
        auto* odd = b.CreateICmp(LLVMIntNE, b.CreateAnd(n, one), zero);
        b.incoming(result, b.CreateSelect(odd, b.CreateMul(result, factor), result), step);
        b.incoming(factor, b.CreateMul(factor, factor), step);
        b.incoming(n, b.CreateLShr(n, one), step);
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
            auto concat = module.getOrInsertFunction("elite_string_concat", textType(), b.getPtrTy(),
                                                     b.getInt32Ty(), b.getPtrTy(), b.getInt32Ty());
            auto* joined = b.CreateCall(concat, {raw(a), stringLength(a), raw(c), stringLength(c)});
            release(a);
            release(c);
            return joined;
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
        if (!element->isSized() || !sizeOf(element))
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
            return b.CreateIntCast(count, b.getInt64Ty(), true);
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
        bool sign = signedInt(x.left.type);
        if (x.left.type.kind == TypeKind::String) {
            auto cmp = module.getOrInsertFunction("strcmp", b.getInt32Ty(), b.getPtrTy(), b.getPtrTy());
            auto* order = b.CreateCall(cmp, {raw(a), raw(c)});
            release(a);
            release(c);
            a = order;
            c = b.getInt32(0);
            sign = true;
        }
        bool fp = a->getType()->isFloatingPointTy();
        if (!fp && !a->getType()->isIntOrPtrTy()) fail(x, "invalid comparison");
        switch (x.operation) {
        case CompareOp::Equal: return fp ? b.CreateFCmp(LLVMRealOEQ, a,c) : b.CreateICmp(LLVMIntEQ, a,c);
        case CompareOp::NotEqual: return fp ? b.CreateFCmp(LLVMRealUNE, a,c) : b.CreateICmp(LLVMIntNE, a,c);
        case CompareOp::Less: return fp ? b.CreateFCmp(LLVMRealOLT, a,c) : b.CreateICmp(sign ? LLVMIntSLT : LLVMIntULT,a,c);
        case CompareOp::LessEqual: return fp ? b.CreateFCmp(LLVMRealOLE, a,c) : b.CreateICmp(sign ? LLVMIntSLE : LLVMIntULE,a,c);
        case CompareOp::Greater: return fp ? b.CreateFCmp(LLVMRealOGT, a,c) : b.CreateICmp(sign ? LLVMIntSGT : LLVMIntUGT,a,c);
        case CompareOp::GreaterEqual: return fp ? b.CreateFCmp(LLVMRealOGE, a,c) : b.CreateICmp(sign ? LLVMIntSGE : LLVMIntUGE,a,c);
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
        Value* result = nullptr;
        if constexpr (std::is_same_v<Match, MatchExpr>) {
            b.SetInsertPoint(join);
            result = b.CreatePHI(type(x.type));
        }
        auto saved = slots;
        for (const auto& arm : x.cases) {
            auto* target = fallback;
            if (arm.pattern) {
                target = block("match.case");
                auto* key = llvm::dyn_cast<llvm::ConstantInt>(value(*arm.pattern));
                if (!key || key->getType() != subject->getType() || dispatch->findCaseValue(key) != dispatch->case_default())
                    fail(x, "invalid match pattern");
                LLVMAddCase(llvm::wrap(dispatch), llvm::wrap(key), llvm::wrap(target));
            }
            b.SetInsertPoint(target);
            if constexpr (std::is_same_v<Match, MatchExpr>) {
                auto* v = value(arm.body);
                b.incoming(result, v, b.GetInsertBlock());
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
        auto* phi = b.CreatePHI(a->getType());
        b.incoming(phi, a, left);
        b.incoming(phi, c, right);
        return phi;
    }

    llvm::ArrayType* environmentType() {
        return b.array(b.getInt8Ty(), sizeof(FunctionStorage::environment));
    }

    llvm::StructType* captureLayout(const FunctionDecl& d) {
        std::vector<llvm::Type*> fields;
        for (auto* p : d.captures) fields.push_back(type(p->type));
        return b.structure(fields);
    }

    llvm::StructType* headerType() {
        return b.structure({b.getInt64Ty(), b.getPtrTy()});
    }

    llvm::StructType* fnType() {
        if (!callable) {
            callable = b.namedStruct("elite.fn");
            b.setBody(callable, {b.getPtrTy(), b.getPtrTy(), environmentType()});
        }
        return callable;
    }

    // Only owned, out-of-line environments need lifetime management. The
    // destroy callback knows the concrete capture types behind an erased Fn.
    // Loads acquire a reference. Stores and returns transfer it. Parameters
    // borrow from caller-owned arguments until the call completes.
    llvm::Function* refOperation(bool retain) {
        auto*& op = retain ? retainFn : releaseFn;
        if (op) return op;
        CBuilder::InsertPointGuard restore(b);
        auto* sig = b.signature(b.getVoidTy(), {b.getPtrTy()}, false);
        op = b.addFunction(sig, LLVMInternalLinkage,
                                    retain ? "closure.retain" : "closure.release", module);
        auto next = [&](const char* name) { return b.appendBlock(name, op); };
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
        if (ty == textType() || ty == fnType() || tagged.contains(ty)) return true;
        if (auto* array = llvm::dyn_cast<llvm::ArrayType>(ty)) return managed(array->getElementType());
        if (auto* record = llvm::dyn_cast<llvm::StructType>(ty))
            for (auto* field : record->elements()) if (managed(field)) return true;
        return false;
    }

    void manageRange(llvm::Type* ty, Value* data, Value* length, bool retain) {
        auto* start = b.GetInsertBlock();
        auto next = [&](const char* name) { return b.appendBlock(name, start->getParent()); };
        auto* test = next("refs.test");
        auto* body = next("refs.body");
        auto* exit = next("refs.end");
        b.CreateBr(test);
        b.SetInsertPoint(test);
        auto* i = b.CreatePHI(b.getInt64Ty());
        b.incoming(i, b.getInt64(0), start);
        b.CreateCondBr(b.CreateICmp(LLVMIntULT, i, length), body, exit);
        b.SetInsertPoint(body);
        manageAt(ty, b.CreateInBoundsGEP(ty, data, i), retain);
        auto* step = b.CreateAdd(i, b.getInt64(1));
        b.incoming(i, step, b.GetInsertBlock());
        b.CreateBr(test);
        b.SetInsertPoint(exit);
    }

    void manageAt(llvm::Type* ty, Value* ptr, bool retain) {
        if (!managed(ty)) return;
        if (ty == textType()) {
            textRef(b.CreateLoad(ty, ptr, 1), retain);
        } else if (auto it = tagged.find(ty); it != tagged.end()) {
            auto [yes, no] = it->second;
            auto* fn = b.GetInsertBlock()->getParent();
            auto* present = b.appendBlock("payload.yes", fn);
            auto* absent = b.appendBlock("payload.no", fn);
            auto* end = b.appendBlock("payload.end", fn);
            auto* data = b.CreateStructGEP(ty, ptr, 1);
            b.CreateCondBr(b.CreateLoad(b.getInt1Ty(), ptr, 1), present, absent);
            b.SetInsertPoint(present);
            manageAt(yes, data, retain);
            b.CreateBr(end);
            b.SetInsertPoint(absent);
            manageAt(no, data, retain);
            b.CreateBr(end);
            b.SetInsertPoint(end);
        } else if (ty == fnType()) {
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

    llvm::AllocaInst* scratch(llvm::Type* ty, const char* name) {
        auto& entry = function(*current)->getEntryBlock();
        CBuilder alloc(&entry, entry.begin());
        return alloc.CreateAlloca(ty, nullptr, name);
    }

    void release(Value* v) {
        if (!v || !managed(v->getType())) return;
        if (v->getType() == textType()) return textRef(v, false);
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
    // The NRVO destination belongs to the caller, so it is written but not dropped.
    void initialize(Value* slot, llvm::Type* ty, Value* init, bool resultSlot = false) {
        if (managed(ty)) {
            if (!resultSlot) {
                if (auto* local = llvm::dyn_cast<llvm::AllocaInst>(slot)) {
                    CBuilder zero(local->getParent(), std::next(local->getIterator()));
                    zero.CreateStore(b.nullValue(ty), slot);
                } else b.CreateStore(b.nullValue(ty), slot);
                owned.push_back(llvm::cast<llvm::AllocaInst>(slot));
                manageAt(ty, slot, false);
            }
            if (!init) init = b.nullValue(ty);
        }
        if (init) b.CreateStore(init, slot);
    }

    llvm::Function* destructor(llvm::StructType* layout) {
        auto*& drop = destructors[layout];
        if (drop) return drop;
        CBuilder::InsertPointGuard restore(b);
        auto* sig = b.signature(b.getVoidTy(), {b.getPtrTy()}, false);
        drop = b.addFunction(sig, LLVMInternalLinkage, "closure.destroy", module);
        b.SetInsertPoint(b.appendBlock("entry", drop));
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
        thunk = b.addFunction(signature(f.signature, true), LLVMInternalLinkage,
                                       f.name + ".adapter", module);
        convention(*thunk, f.signature);
        CBuilder ir(b.appendBlock("entry", thunk));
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
        const auto bytes = sizeOf(layout);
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
        auto* pair = b.CreateInsertValue(b.nullValue(fnType()), function(x.function), 0);
        const auto strategy = storageFor(layout, local);
        Value* env;
        if (strategy == Storage::Inline) {
            env = scratch(environmentType(), "env.inline");
            b.CreateStore(b.nullValue(environmentType()), env);
        } else {
            auto* storage = b.structure({headerType(), layout});
            const bool stack = strategy == Storage::Stack;
            Value* owner = stack ? scratch(storage, "env.stack") : buffer(storage, {});
            b.CreateStore(b.getInt64(1), owner);
            Value* destroy = stack ? b.nullValue(b.getPtrTy())
                                   : destructor(layout);
            b.CreateStore(destroy, b.CreateStructGEP(headerType(), owner, 1));
            env = b.CreateStructGEP(storage, owner, 1);
            pair = b.CreateInsertValue(pair, owner, 1);
        }
        for (unsigned i = 0; i < x.elements.size(); ++i) {
            if (&d.captures[i]->type != &x.elements[i]->type) fail(x, "closure binding type mismatch");
            auto* field = b.CreateStructGEP(layout, env, i);
            b.CreateStore(value(*x.elements[i]), field, 1);
        }
        if (strategy == Storage::Inline)
            return b.CreateInsertValue(pair, b.CreateLoad(environmentType(), env), 2);
        return pair;
    }

    // Address identity distinguishes even equal-sized, nominally different types.
    // Do not give these constants unnamed_addr: their addresses are observable.
    // Plain descriptors remain a single size word, including foreign types.
    // Managed descriptors additionally supply operations on erased storage.
    static constexpr uint64_t managedFlag = uint64_t{1} << 63;
    std::vector<Value*> erasedResults;

    Value* erasedOperation(llvm::Type* ty, bool retain) {
        CBuilder::InsertPointGuard restore(b);
        auto* sig = b.signature(b.getVoidTy(), {b.getPtrTy()}, false);
        auto* op = b.addFunction(sig, LLVMInternalLinkage, retain ? "type.retain" : "type.release", module);
        b.SetInsertPoint(b.appendBlock("entry", op));
        manageAt(ty, op->getArg(0), retain);
        b.CreateRetVoid();
        return op;
    }

    void manageErased(Value* slot, bool retain) {
        auto* tag = function(*current)->getArg(0);
        auto* word = b.CreateLoad(b.getInt64Ty(), tag);
        auto* run = block("type.managed");
        auto* end = block("type.done");
        b.CreateCondBr(b.CreateICmp(LLVMIntSLT, word, b.getInt64(0)), run, end);
        b.SetInsertPoint(run);
        auto* layout = b.structure({b.getInt64Ty(), b.getPtrTy(), b.getPtrTy()});
        auto* op = b.CreateLoad(b.getPtrTy(), b.CreateStructGEP(layout, tag, retain ? 1 : 2));
        b.CreateCall(b.signature(b.getVoidTy(), {b.getPtrTy()}, false), op, {slot});
        b.CreateBr(end);
        b.SetInsertPoint(end);
    }

    Value* descriptor(const Type& t) {
        auto& global = descriptors[&t];
        if (!global) {
            auto size = sizeOf(type(t));
            // Independently compiled units must agree on built-in identities.
            // User-defined types currently have identity within one import graph.
            bool builtin = t.kind == TypeKind::Integer || t.kind == TypeKind::Float ||
                           t.kind == TypeKind::String || t.kind == TypeKind::Bool;
            auto* init = b.getInt64(size);
            if (managed(type(t)))
                init = b.constantStruct({b.getInt64(size | managedFlag), erasedOperation(type(t), true),
                                         erasedOperation(type(t), false)});
            global = b.constantGlobal(module, builtin ? "__elite.type." + typeName(t) : "elite.type",
                                      builtin ? LLVMWeakODRLinkage : LLVMPrivateLinkage, init);
        }
        return global;
    }

    Value* erased(const ValueExpr& input) {
        auto* v = value(input);
        if (input.type.kind == TypeKind::Parameter) return v;
        auto* slot = scratch(v->getType(), "generic.arg");
        initialize(slot, v->getType(), v);
        return slot;
    }

    Value* resultStorage(const Type& result) {
        if (result.kind != TypeKind::Parameter) return scratch(type(result), "generic.result");
        // The enclosing function forwards its own unknown T. Allocate once
        // per call site per frame, even if this expression occurs in a loop.
        auto* fn = function(*current);
        auto& entry = fn->getEntryBlock();
        CBuilder alloc(&entry, entry.begin());
        auto* bytes = alloc.CreateAnd(alloc.CreateLoad(b.getInt64Ty(), fn->getArg(0)), b.getInt64(~managedFlag));
        auto* slot = alloc.CreateAlloca(b.getInt8Ty(), bytes, "generic.result");
        LLVMSetAlignment(llvm::wrap(slot), 16);
        alloc.zeroBytes(slot, bytes);
        erasedResults.push_back(slot);
        manageErased(slot, false);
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
        b.CreateStore(b.nullValue(environmentType()), env);
        b.CreateStore(function(x.function), env, 1);
        auto* tag = b.CreateGEP(b.getPtrTy(), env, b.getInt32(1));
        b.CreateStore(value(x.descriptor), tag, 1);
        return b.CreateInsertValue(b.nullValue(fnType()), b.CreateLoad(environmentType(), env), 2);
    }

    Value* boundCall(const Type& result, Value* env, const std::vector<Value*>& values) {
        auto* code = b.CreateLoad(b.getPtrTy(), env, 1);
        auto* tag = b.CreateGEP(b.getPtrTy(), env, b.getInt32(1));
        std::vector<Value*> args{b.CreateLoad(b.getPtrTy(), tag, 1)};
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
        auto* sig = b.signature(b.getVoidTy(), std::vector<llvm::Type*>(args.size(), b.getPtrTy()), false);
        b.CreateCall(sig, code, args);
        return result.kind == TypeKind::Parameter ? output : b.CreateLoad(type(result), output);
    }

    // Read a field or constant element from a temporary aggregate without
    // spilling the whole value into a stack slot.
    Value* readTemporary(const PlaceExpr& p) {
        std::vector<unsigned> path;
        const PlaceExpr* currentPlace = &p;
        while (true) {
            if (auto* tmp = dynamic_cast<const MaterializeExpr*>(currentPlace)) {
                auto* result = value(tmp->value);
                for (auto it = path.rbegin(); it != path.rend(); ++it)
                    result = b.CreateExtractValue(result, *it);
                return result;
            }
            if (auto* field = dynamic_cast<const FieldRefExpr*>(currentPlace)) {
                const auto& decl = definition(field->object.type);
                if (decl.isUnion) return nullptr;
                auto it = std::find(decl.fields.begin(), decl.fields.end(), &field->field);
                if (it == decl.fields.end()) fail(p, "field not in record");
                path.push_back(static_cast<unsigned>(it - decl.fields.begin()));
                currentPlace = &field->object;
                continue;
            }
            if (auto* item = dynamic_cast<const IndexExpr*>(currentPlace)) {
                if (item->object.type.kind != TypeKind::Array || item->indices.size() != 1)
                    return nullptr;
                auto* literal = dynamic_cast<const IntegerConstant*>(item->indices.front());
                if (!literal || literal->value < 0) return nullptr;
                auto* array = dynamic_cast<const ArrayType*>(&item->object.type);
                if (!array || static_cast<std::uint64_t>(literal->value) >= array->length) return nullptr;
                path.push_back(static_cast<unsigned>(literal->value));
                currentPlace = &item->object;
                continue;
            }
            return nullptr;
        }
    }

    Value* call(const CallExpr& x, Value* dest = nullptr) {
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
        std::vector<Value*> args, originals, forwarded;
        if (plan.result.memory)
            args.push_back(dest ? dest : scratch(plan.result.memory, "sret"));
        for (unsigned i = 0; i < x.arguments.size(); ++i) {
            auto* arg = x.arguments[i];
            // A parameter (including a snapshot capture) is immutable and
            // already borrowed for the entire invocation. Forward that loan.
            auto* load = dynamic_cast<const LoadExpr*>(arg);
            bool borrowed = load && dynamic_cast<const ParameterRefExpr*>(&load->place);
            auto* v = borrowed ? b.CreateLoad(type(arg->type), address(load->place)) : value(*arg);
            if (!borrowed) originals.push_back(v);
            forwarded.push_back(v);
            if (i < plan.params.size()) {
                explode(v, plan.params[i], args);
                continue;
            }
            auto* ty = v->getType();
            if ((ty->isAggregateType() && ty != textType()) || ty->isVoidTy() || arg->type.kind == TypeKind::HeapArray)
                fail(*arg, "Expected scalar C variadic argument");
            if (ty->isFloatTy()) v = b.CreateFPExt(v, b.getDoubleTy());
            if (ty->isIntegerTy() && ty->getIntegerBitWidth() < 32)
                v = b.CreateIntCast(v, b.getInt32Ty(), signedInt(arg->type));
            args.push_back(raw(v));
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
        } else if (env && !forwarded.empty() &&
                   std::all_of(x.signature.parameters.begin(), x.signature.parameters.end(),
                               [&](auto* p) { return p == &x.type; })) {
            auto* shared = block("generic");
            auto* normal = block("ordinary");
            auto* merge = block("call.end");
            b.CreateCondBr(b.CreateIsNull(callee), shared, normal);
            b.SetInsertPoint(shared);
            auto* a = boundCall(x.type, env, forwarded);
            if (plan.result.memory) b.CreateStore(a, args.front());
            b.CreateBr(merge);
            b.SetInsertPoint(normal);
            auto* c = ordinary();
            b.CreateBr(merge);
            b.SetInsertPoint(merge);
            if (!plan.result.memory) {
                auto* phi = b.CreatePHI(type(x.type));
                b.incoming(phi, a, shared);
                b.incoming(phi, c, normal);
                result = phi;
            }
        } else result = ordinary();
        if (plan.result.rawText) {
            auto* data = result;
            result = textValue(data);
            // Direct calls to Elite-defined @c exports receive an owned C
            // copy. Ordinary foreign results are borrowed, including argv.
            auto* direct = dynamic_cast<const DirectCallExpr*>(&x);
            if (direct && textExports.contains(&direct->function)) {
                auto drop = module.getOrInsertFunction("elite_string_free", b.getVoidTy(), b.getPtrTy());
                b.CreateCall(drop, {data});
            }
            plan.result.rawText = false;
        }
        for (auto* v : originals) release(v);
        if (pair) release(pair);
        if (dest && plan.result.memory) return dest;
        auto* unpacked = unpack(x.signature.result, plan.result, [&](unsigned i) -> Value* {
            if (plan.result.memory) return args.front();
            if (plan.result.parts.size() < 2) return result;
            return b.CreateExtractValue(result, i);
        });
        if (dest) b.CreateStore(unpacked, dest);
        return unpacked;
    }

    Value* value(const Expr& e) {
        auto* result = emit(e);
        if (!result && e.type.kind == TypeKind::Void) return nullptr;
        if (!result || result->getType() != type(e.type)) fail(e, "expression result type mismatch");
        return result;
    }

    Value* extent(const Type& source, Value* base) {
        if (source.kind == TypeKind::Slice) return b.CreateExtractValue(base, 1);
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
        if (x.object.type.kind == TypeKind::String && x.type.kind == TypeKind::Slice) {
            // A view borrows a stable address, never an SSA spill of an
            // inline value. Each computed source has its own owning slot.
            Value* storage;
            auto* load = dynamic_cast<const LoadExpr*>(&x.object);
            const PlaceExpr* root = load ? &load->place : nullptr;
            while (auto* field = dynamic_cast<const FieldRefExpr*>(root)) root = &field->object;
            auto* local = dynamic_cast<const LocalRefExpr*>(root);
            if ((local && !addressTaken.contains(&local->variable)) || dynamic_cast<const ParameterRefExpr*>(root)) {
                storage = address(load->place);
            } else {
                auto* tmp = scratch(textType(), "view.owner");
                initialize(tmp, textType(), value(x.object));
                storage = tmp;
            }
            auto* text = b.CreateLoad(textType(), storage);
            auto* view = b.CreateInsertValue(b.undef(type(x.type)), raw(text, storage), 0);
            return b.CreateInsertValue(view, b.CreateZExt(stringLength(text), b.getInt64Ty()), 1);
        }
        auto* base = x.object.type.kind == TypeKind::Array
            ? address(dynamic_cast<const LoadExpr&>(x.object).place) : value(x.object);
        auto* size = extent(x.object.type, base);
        auto bound = [&](const ValueExpr* expr, Value* fallback) -> Value* {
            if (!expr) return fallback;
            return b.CreateIntCast(value(*expr), b.getInt64Ty(), signedInt(expr->type));
        };
        auto* first = bound(x.lower, b.getInt64(0));
        auto* last = bound(x.upper, size);
        guard(b.CreateAnd(b.CreateICmp(LLVMIntULE, first, last), b.CreateICmp(LLVMIntULE, last, size)), "slice.bounds");
        auto* count = b.CreateSub(last, first);
        if (x.type.kind == TypeKind::String) {
            auto helper = x.object.type.kind == TypeKind::Slice ? "elite_text_copy" : "elite_string_slice";
            auto fn = module.getOrInsertFunction(helper, textType(), b.getPtrTy(), b.getInt32Ty());
            if (x.object.type.kind == TypeKind::Slice) {
                guard(b.CreateICmp(LLVMIntULE, count, b.getInt64(INT32_MAX)), "string.too.long");
                base = b.CreateExtractValue(base, 0);
            }
            auto* start = b.CreateInBoundsGEP(b.getInt8Ty(), raw(base), first);
            auto* result = b.CreateCall(fn, {start, b.CreateTrunc(count, b.getInt32Ty())});
            release(base);
            return result;
        }
        auto* element = type(dynamic_cast<const SliceType&>(x.type).element);
        Value* data = base;
        if (auto* heap = dynamic_cast<const HeapArrayType*>(&x.object.type))
            data = b.CreateInBoundsGEP(b.getInt8Ty(), base, b.getInt64(headerSize(element, heap->rank)));
        else if (x.object.type.kind == TypeKind::Slice)
            data = b.CreateExtractValue(base, 0);
        auto* start = b.CreateInBoundsGEP(element, data, first);
        auto* view = b.CreateInsertValue(b.undef(type(x.type)), start, 0);
        return b.CreateInsertValue(view, count, 1);
    }

    Value* emit(const Expr& e) {
        if (auto* x = dynamic_cast<const TypeValueExpr*>(&e)) return descriptor(x->represented);
        if (auto* x = dynamic_cast<const TypeViewExpr*>(&e)) {
            if (x->type.kind == TypeKind::Parameter) return erased(x->operand);
            auto* storage = value(x->operand);
            manageAt(type(x->type), storage, true);
            return b.CreateLoad(type(x->type), storage, 1);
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
            Value* result = b.nullValue(type(e.type));
            for (unsigned i = 0; i < count; ++i) {
                auto* element = aggregate->elements[i];
                auto* expected = decl ? &decl->fields[i]->type : tuple ? tuple->elements[i] : &array->element;
                if (!element || &element->type != expected) fail(e, "invalid aggregate element");
                result = b.CreateInsertValue(result, value(*element), i);
            }
            return result;
        }
        if (auto* x = dynamic_cast<const EnumConstant*>(&e)) {
            const auto& enumeration = static_cast<const EnumType&>(x->type);
            return b.integer(type(x->type), enumeration.values.at(x->tag));
        }
        if (auto* x = dynamic_cast<const MatchExpr*>(&e)) return emitMatch(*x);
        if (auto* x = dynamic_cast<const UnsignedConstant*>(&e))
            return b.integer(type(e.type), x->value);
        if (auto* x = dynamic_cast<const IntegerConstant*>(&e)) {
            if (e.type.kind != TypeKind::Integer) fail(e, "expected integer");
            return b.integer(type(e.type), x->value);
        }
        if (auto* x = dynamic_cast<const FloatConstant*>(&e)) {
            if (e.type.kind != TypeKind::Float) fail(e, "expected float");
            return b.floating(type(e.type), x->value);
        }
        if (auto* x = dynamic_cast<const BoolConstant*>(&e)) return b.getInt1(x->value);
        if (auto* x = dynamic_cast<const StringConstant*>(&e)) return literal(x->value);
        if (dynamic_cast<const NullConstant*>(&e)) return b.nullValue(b.getPtrTy());
        if (auto* x = dynamic_cast<const FunctionRefExpr*>(&e)) {
            if (type(e.type)->isPointerTy()) return function(x->function);
            if (x->function.signature.convention == Convention::CVariadic)
                fail(e, "Variadic functions require a direct call");
            return b.CreateInsertValue(b.nullValue(type(e.type)), adapter(x->function), 0);
        }
        if (auto* x = dynamic_cast<const CallExpr*>(&e)) return call(*x);
        if (auto* x = dynamic_cast<const LoadExpr*>(&e)) {
            if (&x->place.type != &e.type || e.type.kind == TypeKind::Void) fail(e, "invalid load");
            if (auto* extracted = readTemporary(x->place)) {
                if (managed(extracted->getType())) {
                    auto* tmp = scratch(extracted->getType(), "temporary");
                    b.CreateStore(extracted, tmp);
                    manageAt(extracted->getType(), tmp, true);
                    return b.CreateLoad(type(e.type), tmp);
                }
                return extracted;
            }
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
                auto* one = b.floating(ty, 1.0);
                b.CreateStore(inc ? b.CreateFAdd(old, one) : b.CreateFSub(old, one), ptr);
            } else {
                auto* one = b.integer(ty, 1);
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
            if (x->operation == UnaryOp::Length) {
                // No user code runs between the load and the length query.
                auto* load = dynamic_cast<const LoadExpr*>(&x->operand);
                auto* v = load ? b.CreateLoad(type(load->type), address(load->place)) : value(x->operand);
                auto* size = extent(x->operand.type, v);
                guard(b.CreateICmp(LLVMIntULE, size, b.getInt64(INT32_MAX)), "length.overflow");
                if (!load) release(v);
                return b.CreateTrunc(size, b.getInt32Ty());
            }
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
            if (auto* invoked = dynamic_cast<const CallExpr*>(&x->initializer);
                invoked && abi(invoked->signature).result.memory) {
                auto* slot = allocateSlot(x->variable);
                initialize(slot, type(x->variable.type), nullptr, nrvo && &x->variable == nrvo);
                call(*invoked, slot);
            } else bind(x->variable, value(x->initializer));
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
            auto plan = abi(current->signature);
            Value* result = nullptr;
            if (plan.result.memory && x->result) {
                auto* dest = function(*current)->getArg(0);
                if (auto* invoked = dynamic_cast<const CallExpr*>(x->result);
                    invoked && abi(invoked->signature).result.memory) {
                    call(*invoked, dest);
                } else if (auto* load = dynamic_cast<const LoadExpr*>(x->result)) {
                    auto* local = dynamic_cast<const LocalRefExpr*>(&load->place);
                    if (!(nrvo && local && &local->variable == nrvo)) {
                        if (managed(type(x->result->type))) b.CreateStore(value(*x->result), dest);
                        else b.CreateMemCpy(dest, address(load->place), b.getInt64(sizeOf(type(x->result->type))));
                    }
                } else b.CreateStore(value(*x->result), dest);
            } else result = x->result ? value(*x->result) : nullptr;
            if (current->signature.result.kind == TypeKind::Parameter) {
                auto* fn = function(*current);
                auto* bytes = b.CreateLoad(b.getInt64Ty(), fn->getArg(0));
                manageErased(result, true);
                bytes = b.CreateAnd(bytes, b.getInt64(~managedFlag));
                b.CreateMemCpy(fn->getArg(fn->arg_size() - 1), result, bytes);
                result = nullptr;
            }
            cleanup(x->onExit);
            if (plan.result.memory) {
                b.CreateRetVoid();
            } else if (!plan.result.parts.empty()) {
                std::vector<Value*> parts;
                explode(result, plan.result, parts);
                Value* packed = parts.front();
                if (parts.size() > 1) {
                    packed = b.poison(plan.signature->getReturnType());
                    for (unsigned i = 0; i < parts.size(); ++i)
                        packed = b.CreateInsertValue(packed, parts[i], i);
                }
                b.CreateRet(packed);
            } else if (plan.result.rawText) {
                auto exportText = module.getOrInsertFunction("elite_string_export", b.getPtrTy(), b.getPtrTy());
                auto* data = b.CreateCall(exportText, {raw(result)});
                release(result);
                b.CreateRet(data);
            } else if (result) b.CreateRet(result);
            else b.CreateRetVoid();
        } else if (auto* x = dynamic_cast<const VariableDeclStmt*>(&s)) {
            if (auto* closure = dynamic_cast<const ClosureExpr*>(x->initializer))
                bind(x->variable, pack(*closure, &x->variable));
            else if (!x->initializer && x->variable.type.kind == TypeKind::Struct && definition(x->variable.type).isUnion)
                bind(x->variable, b.nullValue(type(x->variable.type)));
            else if (auto* invoked = x->initializer ? dynamic_cast<const CallExpr*>(x->initializer) : nullptr;
                     invoked && abi(invoked->signature).result.memory) {
                auto* slot = allocateSlot(x->variable);
                initialize(slot, type(x->variable.type), nullptr, nrvo && &x->variable == nrvo);
                call(*invoked, slot);
            } else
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
        StructLayout result{sizeOf(ty), alignmentOf(ty).value(), {}};
        for (unsigned i = 0; i < ty->getNumElements(); ++i)
            result.offsets.push_back(offsetOf(ty, i));
        return result;
    }

    void declare(const FunctionDecl& d, const std::string& prefix) {
        const auto& f = d.function;
        const auto name = prefix + f.name;
        if (name == "elite_string_concat" || name == "elite_string_slice" ||
            name == "elite_string_retain" || name == "elite_string_release" ||
            name == "elite_string_export" || name == "elite_string_free") fail(f, "reserved string runtime symbol");
        if (name == "calloc" || name == "free") fail(f, "reserved allocator symbol " + name);
        if (f.name.empty() || name.starts_with("llvm.") || module.getNamedValue(name))
            fail(f, "invalid or duplicate function " + f.name);
        auto linkage = !f.builtin.empty() || (d.body && !d.isPublic) ? LLVMInternalLinkage
                                             : LLVMExternalLinkage;
        if (!d.captures.empty()) closures.emplace(&f, &d);
        auto* fn = b.addFunction(signature(f.signature, !d.captures.empty()), linkage, name, module);
        convention(*fn, f.signature);
        if (!f.signature.parameters.empty() && f.signature.parameters.front()->kind == TypeKind::RuntimeType) {
            for (std::string_view attr : {"noinline", "noipa", "noduplicate"}) {
                auto kind = LLVMGetEnumAttributeKindForName(attr.data(), attr.size());
                if (!kind) throw std::logic_error("Unknown LLVM attribute: " + std::string(attr));
                LLVMAddAttributeAtIndex(llvm::wrap(fn), LLVMAttributeFunctionIndex,
                    LLVMCreateEnumAttribute(llvm::wrap(&b.getContext()), kind, 0));
            }
        }
        functions.emplace(&f, fn);
        auto plan = abi(f.signature);
        if (d.body && plan.result.rawText) textExports.insert(&f);
        for (unsigned i = 0; i < d.parameters.size(); ++i) {
            auto& param = d.parameters[i]->name;
            LLVMSetValueName2(LLVMGetParam(llvm::wrap(fn), plan.params[i].first), param.data(), param.size());
        }
    }

    const LocalSymbol* namedResult(const FunctionDecl& d) {
        if (!abi(d.function.signature).result.memory) return nullptr;
        const LocalSymbol* found = nullptr;
        bool unique = true;
        IR::walk(*d.body, [&](const IRNode& node) {
            auto* ret = dynamic_cast<const ReturnStmt*>(&node);
            if (!ret || &ret->target != &d.function) return;
            auto* load = ret->result ? dynamic_cast<const LoadExpr*>(ret->result) : nullptr;
            auto* local = load ? dynamic_cast<const LocalRefExpr*>(&load->place) : nullptr;
            if (!local) unique = false;
            else if (!found) found = &local->variable;
            else if (found != &local->variable) unique = false;
        });
        return unique ? found : nullptr;
    }

    void emitBuiltin(const FunctionSymbol& f) {
        const auto& sig = f.signature;
        auto op = checkBuiltin(f.builtin, &sig);
        auto fn = llvm::wrap(function(f));
        current = &f;
        b.SetInsertPoint(block("entry"));
        std::vector<Value*> args;
        for (unsigned i = 0; i < sig.parameters.size(); ++i)
            args.push_back(llvm::unwrap(LLVMGetParam(fn, i)));
        auto output = sig.result.kind != TypeKind::Void;
        LLVMValueRef callee;
        LLVMTypeRef ty;
        if (op.name == "asm" || op.name.starts_with("arm.") || op.name.starts_with("riscv.")) {
            std::string constraints = output ? "=&r" : "";
            for (size_t i = 0; i < args.size(); ++i)
                constraints += constraints.empty() ? "r" : ",r";
            if (!constraints.empty()) constraints += ",";
            if (targetFamily() == "x86") constraints += "~{flags},";
            if (targetFamily() == "arm") constraints += "~{cc},";
            constraints += "~{memory}";
            ty = LLVMGlobalGetValueType(fn);
            std::string code(op.llvmName);
            // AArch64 defaults to X registers even for i32 operands.
            if (targetFamily() == "arm" && targetRegisterBits() == 64) {
                for (size_t i = 0; i < code.size(); ++i) {
                    if (code[i] != '$' || code[++i] == '$') continue;
                    size_t index = code[i] - '0';
                    auto t = output && !index ? &sig.result : sig.parameters[index - output];
                    if (static_cast<const IntegerType*>(t)->bits == 32) {
                        code.replace(i, 1, "{" + std::to_string(index) + ":w}");
                        i += 4;
                    }
                }
            }
            callee = LLVMGetInlineAsm(ty, code.data(), code.size(),
                constraints.data(), constraints.size(), true, false,
                targetFamily() == "x86" ? LLVMInlineAsmDialectIntel : LLVMInlineAsmDialectATT, false);
        } else {
            auto id = LLVMLookupIntrinsicID(op.llvmName.data(), op.llvmName.size());
            if (!id) fail(f, "LLVM intrinsic unavailable: " + std::string(op.name));
            auto result = LLVMGetReturnType(LLVMGlobalGetValueType(fn));
            callee = LLVMGetIntrinsicDeclaration(llvm::wrap(&module), id, &result, op.arity ? 1 : 0);
            ty = LLVMGlobalGetValueType(callee);
            if (op.name == "clz" || op.name == "ctz") args.push_back(b.getFalse());
            if (op.arity == 2) args = {args.front(), args.front(), args.back()};
        }
        auto value = b.CreateCall(llvm::cast<llvm::FunctionType>(llvm::unwrap(ty)), llvm::unwrap(callee), args);
        if (output) b.CreateRet(value);
        else b.CreateRetVoid();
    }

    void define(const FunctionDecl& d) {
        if (!d.function.builtin.empty()) return emitBuiltin(d.function);
        if (!d.body) return;
        current = &d.function;
        frame = d.body;
        nrvo = namedResult(d);
        slots.clear();
        owned.clear();
        erasedResults.clear();
        // A pre-existing raw pointer can overwrite the owner behind a loan.
        // Materialize a stable source for these bindings just as for rvalues.
        addressTaken.clear();
        IR::walk(*d.body, [&](const IRNode& node) {
            auto* addr = dynamic_cast<const AddressOfExpr*>(&node);
            if (!addr) return;
            const PlaceExpr* root = &addr->place;
            while (auto* field = dynamic_cast<const FieldRefExpr*>(root)) root = &field->object;
            if (auto* local = dynamic_cast<const LocalRefExpr*>(root)) addressTaken.insert(&local->variable);
        });
        b.SetInsertPoint(block("entry"));
        auto plan = abi(current->signature);
        for (unsigned i = 0; i < d.parameters.size(); ++i) {
            auto& a = plan.params[i];
            bind(*d.parameters[i], unpack(d.parameters[i]->type, a, [&](unsigned j) -> Value* {
                return function(*current)->getArg(a.first + j);
            }), a.rawText);
        }
        if (!d.captures.empty()) {
            auto* layout = captureLayout(d);
            auto* env = function(*current)->getArg(d.parameters.size() + (plan.result.memory ? 1 : 0));
            for (unsigned i = 0; i < d.captures.size(); ++i) {
                auto* field = b.CreateStructGEP(layout, env, i);
                bind(*d.captures[i], b.CreateLoad(layout->getElementType(i), field, 1));
            }
        }
        statements(*d.body);
        if (!done()) {
            if (current->signature.result.kind != TypeKind::Void)
                fail(d, "missing return in " + current->name);
            b.CreateRetVoid();
        }
        nrvo = nullptr;
        if (owned.empty() && erasedResults.empty()) return;
        std::vector<llvm::ReturnInst*> exits;
        for (auto& bb : *function(*current))
            if (auto* ret = llvm::dyn_cast<llvm::ReturnInst>(bb.getTerminator())) exits.push_back(ret);
        for (auto* ret : exits) {
            auto* result = ret->getReturnValue();
            auto* bb = ret->getParent();
            ret->eraseFromParent();
            b.SetInsertPoint(bb);
            for (auto* slot : erasedResults) manageErased(slot, false);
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
    // Keep the layout through optimization so folded GEP offsets agree
    // with the allocation sizes computed during lowering.
    return lower(source, context, llvm::DataLayout("e-p:64:64-i64:64"), dependencies);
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
            gen.declare(*fn, fn->body || !fn->function.builtin.empty() ? prefix : "");
            functions.push_back(fn);
        }
    };
    declareAll(source, "");
    for (auto* dep : dependencies) {
        if (!dep || &dep->context != &source.context) fail(source, "invalid dependency");
        declareAll(*dep, "__elite." + dep->symbol.name + ".");
    }
    for (auto* fn : functions) gen.define(*fn);
    verifyModule<std::logic_error>(llvm::wrap(module.get()), "Invalid LLVM IR: ");
    return module;
}

void optimize(llvm::Module& module, int level) {
    if (level == 0) return;
    if (level < 0 || level > 3) throw std::invalid_argument("Invalid optimization level");
    auto pipeline = "default<O" + std::to_string(level) + ">";
    auto options = LLVMCreatePassBuilderOptions();
    auto error = LLVMRunPasses(llvm::wrap(&module), pipeline.c_str(), nullptr, options);
    LLVMDisposePassBuilderOptions(options);
    if (error) {
        LLVMMessage message(LLVMGetErrorMessage(error), LLVMDisposeErrorMessage);
        throw std::runtime_error(message.get());
    }
}

std::string emitIR(const IR::Module& source, std::span<const IR::Module* const> dependencies, int level) {
    llvm::LLVMContext context;
    auto module = EliteTarget::triple() ? lower(source, context, llvm::DataLayout(EliteTarget::layout()), dependencies)
                                         : lower(source, context, dependencies);
    if (EliteTarget::triple()) LLVMSetTarget(llvm::wrap(module.get()), EliteTarget::triple());
    optimize(*module, level);
    LLVMMessage result(LLVMPrintModuleToString(llvm::wrap(module.get())), LLVMDisposeMessage);
    if (!result) throw std::runtime_error("LLVM failed to print module");
    return result.get();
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
