#include "Elite/JIT/JIT.h"
#include "Elite/CodeGen/CodeGen.h"
#include <llvm/AsmParser/Parser.h>
#include <llvm/ExecutionEngine/Orc/LLJIT.h>
#include <llvm-c/LLJIT.h>
#include <llvm-c/Target.h>
#include "CodeGen/LLVMMessage.h"
#include <llvm/Support/SourceMgr.h>
#include <unordered_map>
#include "stdlib_api.h"

namespace Elite::JIT {
namespace {
void check(LLVMErrorRef error) {
    if (!error) return;
    std::unique_ptr<char, decltype(&LLVMDisposeErrorMessage)> message(
        LLVMGetErrorMessage(error), LLVMDisposeErrorMessage);
    throw std::runtime_error(message.get());
}

struct JitOwner {
    LLVMOrcLLJITRef ref = nullptr;
    JitOwner() {
        static const bool ready = !LLVMInitializeNativeTarget() && !LLVMInitializeNativeAsmPrinter() && !LLVMInitializeNativeAsmParser();
        if (!ready) throw std::runtime_error("LLVM native target unavailable");
    }
    JitOwner(const JitOwner&) = delete;
    JitOwner& operator=(const JitOwner&) = delete;
    ~JitOwner() {
        if (ref) {
            if (auto error = LLVMOrcDisposeLLJIT(ref)) LLVMConsumeError(error);
        }
    }
};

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
    // LLVM can report an assembly error and still return an address.
    // Keep the diagnostic alive until the last ORC context is released.
    std::string codegenError;
    JitOwner jit;
    // LLVM 23 has no C bindings for LLJIT::initialize/deinitialize.
    std::unique_ptr<llvm::orc::LLJIT> lifecycleJit;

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
                  std::string_view library, int level) {
        check(LLVMOrcCreateLLJIT(&jit.ref, nullptr));
        auto ctx = std::make_unique<llvm::LLVMContext>();
        llvm::DataLayout layout(LLVMOrcLLJITGetDataLayoutStr(jit.ref));
        auto module = CodeGen::lower(source, *ctx, layout, dependencies);
        CodeGen::optimize(*module, level);
        if (!library.empty()) {
            LLVMOrcDefinitionGeneratorRef generator = nullptr;
            check(LLVMOrcCreateDynamicLibrarySearchGeneratorForPath(&generator, std::string(library).c_str(),
                LLVMOrcLLJITGetGlobalPrefix(jit.ref), nullptr, nullptr));
            LLVMOrcJITDylibAddGenerator(LLVMOrcLLJITGetMainJITDylib(jit.ref), generator);
        }
        LLVMContextSetDiagnosticHandler(llvm::wrap(ctx.get()), [](LLVMDiagnosticInfoRef info, void* data) {
            if (LLVMGetDiagInfoSeverity(info) != LLVMDSError) return;
            CodeGen::LLVMMessage message(LLVMGetDiagInfoDescription(info), LLVMDisposeMessage);
            *static_cast<std::string*>(data) = message.get();
        }, &codegenError);
        install(std::move(module), std::move(ctx));
    }

    Impl(std::unique_ptr<llvm::Module>&& module, std::unique_ptr<llvm::LLVMContext>&& ctx) {
        if (module->getNamedGlobal("llvm.global_ctors") || module->getNamedGlobal("llvm.global_dtors"))
            lifecycleJit = unwrap(llvm::orc::LLJITBuilder().create());
        else
            check(LLVMOrcCreateLLJIT(&jit.ref, nullptr));
        install(std::move(module), std::move(ctx));
    }

    void install(std::unique_ptr<llvm::Module>&& module, std::unique_ptr<llvm::LLVMContext>&& ctx) {
        const auto host = lifecycleJit ? lifecycleJit->getTargetTriple() : llvm::Triple(LLVMOrcLLJITGetTripleString(jit.ref));
        const auto& triple = module->getTargetTriple();
        if (!triple.str().empty() && !triple.isCompatibleWith(host))
            throw std::invalid_argument("Module target incompatible with host: " + triple.str());
        module->setTargetTriple(host);
        if (module->getDataLayout().isDefault()) {
            if (lifecycleJit) module->setDataLayout(lifecycleJit->getDataLayout());
            else module->setDataLayout(LLVMOrcLLJITGetDataLayoutStr(jit.ref));
        }
        CodeGen::verifyModule<std::invalid_argument>(llvm::wrap(module.get()), "");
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
        std::vector<std::pair<const char*, uintptr_t>> symbols;
        auto runtime = [&](const char* name, auto fn) {
            if (auto* decl = module->getFunction(name); decl && decl->isDeclaration())
                symbols.emplace_back(name, reinterpret_cast<uintptr_t>(fn));
        };
        runtime("elite_bootstrap_concat", &elite_bootstrap_concat);
        runtime("elite_bootstrap_slice", &elite_bootstrap_slice);
        runtime("elite_string_export", &elite_string_export);
        runtime("elite_string_free", &elite_string_free);
        runtime("elite_string_retain", &elite_string_retain);
        runtime("elite_string_release", &elite_string_release);
        runtime("elite_string_slice", &elite_string_slice);
        runtime("elite_string_concat", &elite_string_concat);
        runtime("elite_format_int", &elite_format_int);
        runtime("elite_thread_start", &elite_thread_start);
        runtime("elite_thread_join", &elite_thread_join);
        runtime("elite_thread_sleep", &elite_thread_sleep);
        runtime("elite_sync_fail", &elite_sync_fail);
        runtime("elite_sync_held", &elite_sync_held);
        runtime("elite_mutex_create", &elite_mutex_create);
        runtime("elite_mutex_retain", &elite_mutex_retain);
        runtime("elite_mutex_release", &elite_mutex_release);
        runtime("elite_mutex_lock", &elite_mutex_lock);
        runtime("elite_mutex_trylock", &elite_mutex_trylock);
        runtime("elite_mutex_unlock", &elite_mutex_unlock);
        runtime("elite_mutex_get", &elite_mutex_get);
        runtime("elite_mutex_set", &elite_mutex_set);
        runtime("elite_atomic_create", &elite_atomic_create);
        runtime("elite_atomic_retain", &elite_atomic_retain);
        runtime("elite_atomic_release", &elite_atomic_release);
        runtime("elite_atomic_load", &elite_atomic_load);
        runtime("elite_atomic_store", &elite_atomic_store);
        runtime("elite_atomic_fetch_add", &elite_atomic_fetch_add);
        runtime("elite_cond_create", &elite_cond_create);
        runtime("elite_cond_retain", &elite_cond_retain);
        runtime("elite_cond_release", &elite_cond_release);
        runtime("elite_cond_wait", &elite_cond_wait);
        runtime("elite_cond_notify", &elite_cond_notify);
        runtime("elite_cond_notify_all", &elite_cond_notify_all);
        runtime("elite_channel_create", &elite_channel_create);
        runtime("elite_channel_retain", &elite_channel_retain);
        runtime("elite_channel_release", &elite_channel_release);
        runtime("elite_channel_send", &elite_channel_send);
        runtime("elite_channel_recv", &elite_channel_recv);
        runtime("elite_channel_close", &elite_channel_close);
        runtime("elite_arena_epoch", &elite_arena_epoch);
        runtime("elite_compile_project", &elite_compile_project);
        runtime("elite_build_executable_opt", &elite_build_executable_opt);
        runtime("elite_build_executable", &elite_build_executable);
        runtime("elite_arg_count", &elite_arg_count);
        runtime("elite_arg", &elite_arg);
        runtime("elite_write_error", &elite_write_error);
        runtime("elite_read_chunk", &elite_read_chunk);
        runtime("elite_read_into", &elite_read_into);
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
        runtime("elite_errno", &elite_errno);
        runtime("elite_io_einval", &elite_io_einval);
        runtime("elite_io_eio", &elite_io_eio);
        runtime("elite_io_enomem", &elite_io_enomem);
        runtime("elite_io_open", &elite_io_open);
        runtime("elite_io_close", &elite_io_close);
        runtime("elite_io_read", &elite_io_read);
        runtime("elite_io_write", &elite_io_write);
        runtime("elite_io_tell", &elite_io_tell);
        runtime("elite_io_seek", &elite_io_seek);
        runtime("elite_io_flush", &elite_io_flush);
        runtime("elite_fs_walk", &elite_fs_walk);
        runtime("elite_fs_temp_dir", &elite_fs_temp_dir);
        runtime("elite_fs_temp_create", &elite_fs_temp_create);
        runtime("elite_fs_mtime", &elite_fs_mtime);
        runtime("elite_get_env", &elite_get_env);
        runtime("elite_command_create", &elite_command_create);
        runtime("elite_command_arg", &elite_command_arg);
        runtime("elite_command_cwd", &elite_command_cwd);
        runtime("elite_command_env", &elite_command_env);
        runtime("elite_command_unset_env", &elite_command_unset_env);
        runtime("elite_command_input", &elite_command_input);
        runtime("elite_command_run", &elite_command_run);
        runtime("elite_command_capture", &elite_command_capture);
        runtime("elite_command_stdout", &elite_command_stdout);
        runtime("elite_command_stdout_size", &elite_command_stdout_size);
        runtime("elite_command_stderr", &elite_command_stderr);
        runtime("elite_command_stderr_size", &elite_command_stderr_size);
        runtime("elite_command_release", &elite_command_release);
        runtime("elite_parse_float", &elite_parse_float);
        runtime("elite_float_class", &elite_float_class);
        runtime("elite_format_float", &elite_format_float);
        runtime("elite_unix_seconds", &elite_unix_seconds);
        runtime("elite_unix_millis", &elite_unix_millis);
        runtime("elite_monotonic_millis", &elite_monotonic_millis);
        if (lifecycleJit) {
            auto& jd = lifecycleJit->getMainJITDylib();
            llvm::orc::SymbolMap defs;
            for (auto [name, address] : symbols)
                defs[lifecycleJit->mangleAndIntern(name)] = llvm::orc::ExecutorSymbolDef(
                    llvm::orc::ExecutorAddr(address), llvm::JITSymbolFlags::Exported | llvm::JITSymbolFlags::Callable);
            if (!defs.empty()) check(jd.define(llvm::orc::absoluteSymbols(std::move(defs))));
            check(lifecycleJit->addIRModule(llvm::orc::ThreadSafeModule(std::move(module), std::move(ctx))));
            check(lifecycleJit->initialize(jd));
            return;
        }
        auto jd = LLVMOrcLLJITGetMainJITDylib(jit.ref);
        if (!symbols.empty()) {
            std::vector<LLVMOrcCSymbolMapPair> defs;
            defs.reserve(symbols.size());
            for (auto [name, address] : symbols)
                defs.push_back({LLVMOrcLLJITMangleAndIntern(jit.ref, name),
                    {address, {LLVMJITSymbolGenericFlagsExported | LLVMJITSymbolGenericFlagsCallable, 0}}});
            auto unit = LLVMOrcAbsoluteSymbols(defs.data(), defs.size());
            if (auto failure = LLVMOrcJITDylibDefine(jd, unit)) {
                LLVMOrcDisposeMaterializationUnit(unit);
                check(failure);
            }
        }
        // The TSM retains the shared context. AddLLVMIRModule consumes the TSM even on error.
        auto context = LLVMOrcCreateNewThreadSafeContextFromLLVMContext(llvm::wrap(ctx.release()));
        auto tsm = LLVMOrcCreateNewThreadSafeModule(llvm::wrap(module.release()), context);
        LLVMOrcDisposeThreadSafeContext(context);
        check(LLVMOrcLLJITAddLLVMIRModule(jit.ref, jd, tsm));
    }

    ~Impl() {
        if (lifecycleJit)
            llvm::consumeError(lifecycleJit->deinitialize(lifecycleJit->getMainJITDylib()));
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
               std::string_view library, int level)
    : impl(std::make_unique<Impl>(source, dependencies, library, level)) {}

Engine::~Engine() = default;

std::uintptr_t Engine::lookup(std::string_view name, Kind result, std::vector<Kind> args) {
    auto it = impl->entries.find(std::string(name));
    if (it == impl->entries.end())
        throw std::invalid_argument("No exported C entry: " + std::string(name));
    if (result != it->second.result || args != it->second.args)
        throw std::invalid_argument("JIT signature mismatch: " + std::string(name));
    if (impl->lifecycleJit) return unwrap(impl->lifecycleJit->lookup(name)).getValue();
    LLVMOrcExecutorAddress address = 0;
    check(LLVMOrcLLJITLookup(impl->jit.ref, &address, it->first.c_str()));
    if (!impl->codegenError.empty()) throw std::runtime_error(impl->codegenError);
    return address;
}
}
