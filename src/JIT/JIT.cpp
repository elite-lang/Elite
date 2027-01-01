#include "Elite/JIT/JIT.h"
#include "Elite/CodeGen/CodeGen.h"
#include <llvm/AsmParser/Parser.h>
#include <llvm/ExecutionEngine/Orc/LLJIT.h>
#include <llvm/ExecutionEngine/Orc/ExecutionUtils.h>
#include <llvm/IR/Verifier.h>
#include <llvm/Support/SourceMgr.h>
#include <llvm/Support/TargetSelect.h>
#include <unordered_map>
#include "stdlib_api.h"

namespace Elite::JIT {
namespace {
void check(llvm::Error error) {
    if (error) throw std::runtime_error(llvm::toString(std::move(error)));
}

template<class T>
T unwrap(llvm::Expected<T> value) {
    if (!value) throw std::runtime_error(llvm::toString(value.takeError()));
    return std::move(*value);
}
}

struct Engine::Impl {
    struct Signature {
        Kind result;
        std::vector<Kind> args;
    };
    std::unordered_map<std::string, Signature> entries;
    std::unique_ptr<llvm::orc::LLJIT> jit = createJIT();

    static Kind classify(llvm::Type* type) {
        if (type->isVoidTy()) return Kind::Void;
        if (type->isIntegerTy(32)) return Kind::I32;
        if (type->isIntegerTy(64)) return Kind::I64;
        if (type->isFloatTy()) return Kind::Float;
        if (type->isDoubleTy()) return Kind::Double;
        if (type->isPointerTy() && !type->getPointerAddressSpace()) return Kind::Pointer;
        return Kind::Unsupported;
    }

    explicit Impl(const IR::Module& source, std::span<const IR::Module* const> dependencies,
                  std::string_view library) {
        auto ctx = std::make_unique<llvm::LLVMContext>();
        auto module = CodeGen::lower(source, *ctx, jit->getDataLayout(), dependencies);
        if (!library.empty()) {
            auto generator = unwrap(llvm::orc::DynamicLibrarySearchGenerator::Load(
                std::string(library).c_str(), jit->getDataLayout().getGlobalPrefix()));
            jit->getMainJITDylib().addGenerator(std::move(generator));
        }
        install(std::move(module), std::move(ctx));
    }

    Impl(std::unique_ptr<llvm::Module>&& module, std::unique_ptr<llvm::LLVMContext>&& ctx) {
        install(std::move(module), std::move(ctx));
    }

    static std::unique_ptr<llvm::orc::LLJIT> createJIT() {
        static const bool ready = !llvm::InitializeNativeTarget() &&
                                  !llvm::InitializeNativeTargetAsmPrinter();
        if (!ready) throw std::runtime_error("LLVM native target unavailable");
        return unwrap(llvm::orc::LLJITBuilder().create());
    }

    void install(std::unique_ptr<llvm::Module>&& module, std::unique_ptr<llvm::LLVMContext>&& ctx) {
        const auto& triple = module->getTargetTriple();
        if (!triple.str().empty() && !triple.isCompatibleWith(jit->getTargetTriple()))
            throw std::invalid_argument("Module target incompatible with host: " + triple.str());
        module->setTargetTriple(jit->getTargetTriple());
        if (module->getDataLayout().isDefault()) module->setDataLayout(jit->getDataLayout());

        std::string error;
        llvm::raw_string_ostream stream(error);
        if (llvm::verifyModule(*module, &stream)) throw std::invalid_argument(error);
        // Record callable definitions before ORC takes ownership of the IR.
        for (auto& fn : *module) {
            if (fn.isDeclarationForLinker() || !fn.hasExternalLinkage() || fn.isVarArg() ||
                fn.getCallingConv() != llvm::CallingConv::C) continue;
            Signature sig{classify(fn.getReturnType()), {}};
            for (auto& arg : fn.args()) {
                if (arg.hasByValAttr() || arg.hasStructRetAttr() || arg.hasInAllocaAttr() ||
                    arg.hasInRegAttr() || arg.hasNestAttr() || arg.hasPreallocatedAttr())
                    sig.args.push_back(Kind::Unsupported);
                else sig.args.push_back(classify(arg.getType()));
            }
            entries.emplace(fn.getName().str(), std::move(sig));
        }
        llvm::orc::SymbolMap symbols;
        auto runtime = [&](const char* name, auto fn) {
            if (auto* decl = module->getFunction(name); decl && decl->isDeclaration())
                symbols[jit->mangleAndIntern(name)] = llvm::orc::ExecutorSymbolDef::fromPtr(fn);
        };
        runtime("elite_string_slice", &elite_string_slice);
        runtime("elite_string_concat", &elite_string_concat);
        runtime("elite_format_int", &elite_format_int);
        runtime("elite_arena_epoch", &elite_arena_epoch);
        runtime("elite_compile_project", &elite_compile_project);
        runtime("elite_build_executable", &elite_build_executable);
        runtime("elite_arg_count", &elite_arg_count);
        runtime("elite_arg", &elite_arg);
        runtime("elite_write_error", &elite_write_error);
        runtime("elite_read_chunk", &elite_read_chunk);
        runtime("elite_read_text", &elite_read_text);
        runtime("elite_write_text", &elite_write_text);
        runtime("elite_text_data", &elite_text_data);
        runtime("elite_text_copy", &elite_text_copy);
        runtime("elite_fs_path", &elite_fs_path);
        runtime("elite_fs_kind", &elite_fs_kind);
        runtime("elite_fs_size", &elite_fs_size);
        runtime("elite_fs_list", &elite_fs_list);
        runtime("elite_fs_entry", &elite_fs_entry);
        runtime("elite_fs_release", &elite_fs_release);
        runtime("elite_fs_change", &elite_fs_change);
        if (!symbols.empty())
            check(jit->getMainJITDylib().define(llvm::orc::absoluteSymbols(std::move(symbols))));
        check(jit->addIRModule(llvm::orc::ThreadSafeModule(std::move(module), std::move(ctx))));
        check(jit->initialize(jit->getMainJITDylib()));
    }

    ~Impl() {
        llvm::consumeError(jit->deinitialize(jit->getMainJITDylib()));
    }
};

Engine::Engine(std::string_view assembly) {
    auto context = std::make_unique<llvm::LLVMContext>();
    llvm::SMDiagnostic diagnostic;
    auto module = llvm::parseAssemblyString(std::string(assembly), diagnostic, *context);
    if (!module) {
        std::string error;
        llvm::raw_string_ostream stream(error);
        diagnostic.print("EliteJIT", stream);
        throw std::invalid_argument(error);
    }
    impl = std::make_unique<Impl>(std::move(module), std::move(context));
}

Engine::Engine(const IR::Module& source, std::span<const IR::Module* const> dependencies,
               std::string_view library)
    : impl(std::make_unique<Impl>(source, dependencies, library)) {}

Engine::~Engine() = default;

std::uintptr_t Engine::lookup(std::string_view name, Kind result, std::vector<Kind> args) {
    auto it = impl->entries.find(std::string(name));
    if (it == impl->entries.end())
        throw std::invalid_argument("No exported C entry: " + std::string(name));
    if (result != it->second.result || args != it->second.args)
        throw std::invalid_argument("JIT signature mismatch: " + std::string(name));
    return unwrap(impl->jit->lookup(name)).getValue();
}
}
