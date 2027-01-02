#pragma once

#include <llvm-c/Core.h>
#include <llvm/IR/Module.h>
#include <llvm/IR/Instructions.h>
#include <llvm/IR/Constants.h>
#include <llvm/ADT/SmallVector.h>
#include <stdexcept>

namespace Elite::CodeGen {
// The existing lowering tables still store C++ pointers. Keep conversions at
// the builder boundary until those tables move into Elite.
class CBuilder {
    using V = llvm::Value;
    using T = llvm::Type;
    using BB = llvm::BasicBlock;

    LLVMContextRef ctx;
    LLVMBuilderRef builder;

    static llvm::SmallVector<LLVMTypeRef, 8> types(llvm::ArrayRef<T*> input) {
        llvm::SmallVector<LLVMTypeRef, 8> refs;
        for (auto* t : input) refs.push_back(llvm::wrap(t));
        return refs;
    }

public:
    llvm::StructType* namedStruct(const std::string& name) {
        return llvm::cast<llvm::StructType>(llvm::unwrap(LLVMStructCreateNamed(ctx, name.c_str())));
    }
    void setBody(llvm::StructType* t, llvm::ArrayRef<T*> fields) {
        auto refs = types(fields);
        LLVMStructSetBody(llvm::wrap(t), refs.data(), refs.size(), false);
    }
    llvm::StructType* structure(llvm::ArrayRef<T*> fields) {
        auto refs = types(fields);
        return llvm::cast<llvm::StructType>(llvm::unwrap(LLVMStructTypeInContext(ctx, refs.data(), refs.size(), false)));
    }
    llvm::ArrayType* array(T* element, uint64_t length) {
        return llvm::cast<llvm::ArrayType>(llvm::unwrap(LLVMArrayType2(llvm::wrap(element), length)));
    }
    llvm::FunctionType* signature(T* result, llvm::ArrayRef<T*> params, bool variadic) {
        auto args = types(params);
        return llvm::cast<llvm::FunctionType>(llvm::unwrap(LLVMFunctionType(llvm::wrap(result), args.data(), args.size(), variadic)));
    }
    llvm::Function* addFunction(llvm::FunctionType* sig, LLVMLinkage linkage, const std::string& name, llvm::Module& module) {
        if (name.find('\0') != std::string::npos) throw std::invalid_argument("NUL in function name");
        auto fn = LLVMAddFunction(llvm::wrap(&module), name.c_str(), llvm::wrap(sig));
        LLVMSetLinkage(fn, linkage);
        return llvm::cast<llvm::Function>(llvm::unwrap(fn));
    }
    BB* appendBlock(const char* name, llvm::Function* fn) {
        return llvm::unwrap(LLVMAppendBasicBlockInContext(ctx, llvm::wrap(fn), name));
    }

    explicit CBuilder(llvm::LLVMContext& context)
        : ctx(llvm::wrap(&context)), builder(LLVMCreateBuilderInContext(ctx)) {}
    explicit CBuilder(BB* block) : CBuilder(block->getContext()) { SetInsertPoint(block); }
    CBuilder(BB* block, BB::iterator pos) : CBuilder(block) {
        if (pos != block->end()) LLVMPositionBuilderBefore(builder, llvm::wrap(&*pos));
    }
    CBuilder(const CBuilder&) = delete;
    CBuilder& operator=(const CBuilder&) = delete;
    ~CBuilder() { LLVMDisposeBuilder(builder); }

    llvm::LLVMContext& getContext() { return *llvm::unwrap(ctx); }
    BB* GetInsertBlock() { return llvm::unwrap(LLVMGetInsertBlock(builder)); }
    void SetInsertPoint(BB* block) {
        if (block) LLVMPositionBuilderAtEnd(builder, llvm::wrap(block));
        else LLVMClearInsertionPosition(builder);
    }
    // The main builder always appends. Entry-block allocas use a separate builder.
    struct InsertPointGuard {
        CBuilder& owner;
        BB* saved;
        explicit InsertPointGuard(CBuilder& b) : owner(b), saved(b.GetInsertBlock()) {}
        ~InsertPointGuard() { owner.SetInsertPoint(saved); }
    };

    T* getVoidTy() { return llvm::unwrap(LLVMVoidTypeInContext(ctx)); }
    T* getFloatTy() { return llvm::unwrap(LLVMFloatTypeInContext(ctx)); }
    T* getDoubleTy() { return llvm::unwrap(LLVMDoubleTypeInContext(ctx)); }
    llvm::PointerType* getPtrTy() { return llvm::cast<llvm::PointerType>(llvm::unwrap(LLVMPointerTypeInContext(ctx, 0))); }
    llvm::IntegerType* getIntNTy(unsigned bits) {
        return llvm::cast<llvm::IntegerType>(llvm::unwrap(LLVMIntTypeInContext(ctx, bits)));
    }
    llvm::IntegerType* getInt1Ty() { return getIntNTy(1); }
    llvm::IntegerType* getInt8Ty() { return getIntNTy(8); }
    llvm::IntegerType* getInt32Ty() { return getIntNTy(32); }
    llvm::IntegerType* getInt64Ty() { return getIntNTy(64); }
    V* integer(T* type, uint64_t n) {
        // LLVMConstInt leaves unused high bits intact in Release builds.
        const unsigned bits = type->getIntegerBitWidth();
        if (bits < 64) n &= (uint64_t{1} << bits) - 1;
        return llvm::unwrap(LLVMConstInt(llvm::wrap(type), n, false));
    }
    V* floating(T* type, double n) { return llvm::unwrap(LLVMConstReal(llvm::wrap(type), n)); }
    V* nullValue(T* type) { return llvm::unwrap(LLVMConstNull(llvm::wrap(type))); }
    V* undef(T* type) { return llvm::unwrap(LLVMGetUndef(llvm::wrap(type))); }
    V* poison(T* type) { return llvm::unwrap(LLVMGetPoison(llvm::wrap(type))); }
    V* getInt1(bool n) { return integer(getInt1Ty(), n); }
    V* getTrue() { return getInt1(true); }
    V* getFalse() { return getInt1(false); }
    V* getInt32(uint32_t n) { return integer(getInt32Ty(), n); }
    V* getInt64(uint64_t n) { return integer(getInt64Ty(), n); }

    void CreateBr(BB* dest) { LLVMBuildBr(builder, llvm::wrap(dest)); }
    void CreateCondBr(V* cond, BB* yes, BB* no) {
        LLVMBuildCondBr(builder, llvm::wrap(cond), llvm::wrap(yes), llvm::wrap(no));
    }
    void CreateRetVoid() { LLVMBuildRetVoid(builder); }
    void CreateRet(V* v) { LLVMBuildRet(builder, llvm::wrap(v)); }
    void CreateUnreachable() { LLVMBuildUnreachable(builder); }
    V* CreateSelect(V* cond, V* yes, V* no) {
        return llvm::unwrap(LLVMBuildSelect(builder, llvm::wrap(cond), llvm::wrap(yes), llvm::wrap(no), ""));
    }
    V* CreatePHI(T* type) { return llvm::unwrap(LLVMBuildPhi(builder, llvm::wrap(type), "")); }
    static void incoming(V* phi, V* v, BB* block) {
        auto value = llvm::wrap(v);
        auto source = llvm::wrap(block);
        LLVMAddIncoming(llvm::wrap(phi), &value, &source, 1);
    }
    llvm::SwitchInst* CreateSwitch(V* v, BB* fallback, unsigned count) {
        return llvm::cast<llvm::SwitchInst>(llvm::unwrap(LLVMBuildSwitch(builder, llvm::wrap(v), llvm::wrap(fallback), count)));
    }
    llvm::CallInst* CreateCall(llvm::FunctionType* sig, V* fn, llvm::ArrayRef<V*> args) {
        llvm::SmallVector<LLVMValueRef, 8> values;
        for (auto* arg : args) values.push_back(llvm::wrap(arg));
        return llvm::cast<llvm::CallInst>(llvm::unwrap(LLVMBuildCall2(builder, llvm::wrap(sig),
            llvm::wrap(fn), values.data(), values.size(), "")));
    }
    llvm::CallInst* CreateCall(llvm::FunctionCallee fn, llvm::ArrayRef<V*> args) {
        return CreateCall(fn.getFunctionType(), fn.getCallee(), args);
    }
    void trap() {
        auto module = LLVMGetGlobalParent(LLVMGetBasicBlockParent(LLVMGetInsertBlock(builder)));
        auto id = LLVMLookupIntrinsicID("llvm.trap", 9);
        auto fn = LLVMGetIntrinsicDeclaration(module, id, nullptr, 0);
        LLVMBuildCall2(builder, LLVMGlobalGetValueType(fn), fn, nullptr, 0, "");
    }

    V* CreateICmp(LLVMIntPredicate pred, V* x, V* y) {
        return llvm::unwrap(LLVMBuildICmp(builder, pred, llvm::wrap(x), llvm::wrap(y), ""));
    }
    V* CreateFCmp(LLVMRealPredicate pred, V* x, V* y) {
        return llvm::unwrap(LLVMBuildFCmp(builder, pred, llvm::wrap(x), llvm::wrap(y), ""));
    }
    V* CreateIntCast(V* x, T* type, bool sign) {
        return llvm::unwrap(LLVMBuildIntCast2(builder, llvm::wrap(x), llvm::wrap(type), sign, ""));
    }
#define BINARY(op) V* Create##op(V* x, V* y) { \
    return llvm::unwrap(LLVMBuild##op(builder, llvm::wrap(x), llvm::wrap(y), "")); }
    BINARY(Add) BINARY(Sub) BINARY(Mul) BINARY(SDiv) BINARY(UDiv) BINARY(SRem) BINARY(URem)
    BINARY(And) BINARY(Or) BINARY(Xor) BINARY(Shl) BINARY(LShr) BINARY(AShr)
    BINARY(FAdd) BINARY(FSub) BINARY(FMul) BINARY(FDiv)
#undef BINARY
#define UNARY(op) V* Create##op(V* x) { return llvm::unwrap(LLVMBuild##op(builder, llvm::wrap(x), "")); }
    UNARY(Neg) UNARY(Not) UNARY(FNeg) UNARY(IsNull) UNARY(IsNotNull)
#undef UNARY
#define CONVERT(op) V* Create##op(V* x, T* t) { \
    return llvm::unwrap(LLVMBuild##op(builder, llvm::wrap(x), llvm::wrap(t), "")); }
    CONVERT(PtrToInt) CONVERT(IntToPtr)
    CONVERT(ZExt) CONVERT(Trunc) CONVERT(FPExt) CONVERT(FPCast)
    CONVERT(SIToFP) CONVERT(UIToFP) CONVERT(FPToSI) CONVERT(FPToUI)
#undef CONVERT

    llvm::AllocaInst* CreateAlloca(T* t, V* count, const std::string& name) {
        auto slot = count ? LLVMBuildArrayAlloca(builder, llvm::wrap(t), llvm::wrap(count), name.c_str())
                          : LLVMBuildAlloca(builder, llvm::wrap(t), name.c_str());
        return llvm::cast<llvm::AllocaInst>(llvm::unwrap(slot));
    }
    V* CreateLoad(T* t, V* p, unsigned alignment = 0) {
        auto load = LLVMBuildLoad2(builder, llvm::wrap(t), llvm::wrap(p), "");
        if (alignment) LLVMSetAlignment(load, alignment);
        return llvm::unwrap(load);
    }
    V* CreateStore(V* v, V* p, unsigned alignment = 0) {
        auto store = LLVMBuildStore(builder, llvm::wrap(v), llvm::wrap(p));
        if (alignment) LLVMSetAlignment(store, alignment);
        return llvm::unwrap(store);
    }
    void zeroBytes(V* dest, V* size) {
        LLVMBuildMemSet(builder, llvm::wrap(dest), llvm::wrap(integer(getInt8Ty(), 0)), llvm::wrap(size), 1);
    }
    V* constantStruct(llvm::ArrayRef<V*> fields) {
        llvm::SmallVector<LLVMValueRef, 4> values;
        for (auto* field : fields) values.push_back(llvm::wrap(field));
        return llvm::unwrap(LLVMConstStructInContext(ctx, values.data(), values.size(), false));
    }
    void CreateMemCpy(V* dest, V* src, V* size) {
        LLVMBuildMemCpy(builder, llvm::wrap(dest), 1, llvm::wrap(src), 1, llvm::wrap(size));
    }
    V* CreateGEP(T* t, V* p, V* index) {
        auto i = llvm::wrap(index);
        return llvm::unwrap(LLVMBuildGEP2(builder, llvm::wrap(t), llvm::wrap(p), &i, 1, ""));
    }
    V* CreateInBoundsGEP(T* t, V* p, llvm::ArrayRef<V*> indices) {
        llvm::SmallVector<LLVMValueRef, 2> args;
        for (auto* index : indices) args.push_back(llvm::wrap(index));
        return llvm::unwrap(LLVMBuildInBoundsGEP2(builder, llvm::wrap(t), llvm::wrap(p), args.data(), args.size(), ""));
    }
    V* CreateStructGEP(T* t, V* p, unsigned field, const std::string& name = "") {
        return llvm::unwrap(LLVMBuildStructGEP2(builder, llvm::wrap(t), llvm::wrap(p), field, name.c_str()));
    }
    V* CreatePtrDiff(T* t, V* left, V* right) {
        return llvm::unwrap(LLVMBuildPtrDiff2(builder, llvm::wrap(t), llvm::wrap(left), llvm::wrap(right), ""));
    }
    V* CreateExtractValue(V* x, unsigned i) {
        return llvm::unwrap(LLVMBuildExtractValue(builder, llvm::wrap(x), i, ""));
    }
    V* CreateInsertValue(V* x, V* v, unsigned i) {
        return llvm::unwrap(LLVMBuildInsertValue(builder, llvm::wrap(x), llvm::wrap(v), i, ""));
    }
    V* constantGlobal(llvm::Module& module, const std::string& name, LLVMLinkage linkage, V* value) {
        auto init = llvm::wrap(value);
        auto global = LLVMAddGlobal(llvm::wrap(&module), LLVMTypeOf(init), name.c_str());
        LLVMSetInitializer(global, init);
        LLVMSetGlobalConstant(global, true);
        LLVMSetLinkage(global, linkage);
        return llvm::unwrap(global);
    }
    V* CreateGlobalString(const std::string& text) {
        // LLVMBuildGlobalString truncates embedded NUL bytes.
        auto value = LLVMConstStringInContext2(ctx, text.data(), text.size(), false);
        auto module = LLVMGetGlobalParent(LLVMGetBasicBlockParent(LLVMGetInsertBlock(builder)));
        auto global = llvm::wrap(constantGlobal(*llvm::unwrap(module), "", LLVMPrivateLinkage, llvm::unwrap(value)));
        LLVMSetUnnamedAddress(global, LLVMGlobalUnnamedAddr);
        LLVMSetAlignment(global, 4);
        return llvm::unwrap(global);
    }
};
}
