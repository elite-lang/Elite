# Elite 自举编译器

当前完成[自举计划](../doc/design/bootstrap.md#roadmap)的 B0。这个用 Elite 写的命令行程序可以枚举源码文件、读取文本和定位字节偏移。解析、类型检查和生成机器码仍由 Stage 0 提供。

## 构建与运行

在仓库根目录按[构建说明](../README.zh-CN.md#启用-llvm-和-jit)配置启用 LLVM 23、`llc` 和测试的 Linux 原生构建。默认构建会生成 `build/bin/elite-bootstrap`。也可以只构建这个目标。

```sh
cmake --build build --target elite_bootstrap
build/bin/elite-bootstrap --help
build/bin/elite-bootstrap --sources compiler/source
build/bin/elite-bootstrap --locate compiler/main.e 0
ctest --test-dir build -R '^BootstrapDriver$' --output-on-failure --no-tests=error
```

已有可用的 Stage 0 时，可以直接执行 `elite --build compiler -o elite-bootstrap`，也可以用 `elite --run compiler -- --version` 快速调试。要验证外部种子，在单独的 CMake 构建目录配置时追加 `-DELITE_BOOTSTRAP_SEED=/absolute/path/to/elite`，再构建 `elite_bootstrap`。该编译器须能访问配套运行库、LLVM 工具和系统链接器。

## 模块和约定

- [main.e](main.e) 只调用 [driver](driver/Driver.e)。驱动解析命令行、输出结果和诊断。成功返回 0，文件、位置或输出错误返回 1，参数错误返回 2。
- [package](package/Sources.e) 提供 `collectSources`。`--sources DIR` 按名称排序，每行输出一个直接位于该目录的普通 `.e` 文件名，保留扩展名，跳过符号链接和子目录。尚未解析导入关系。
- [source](source/SourceFile.e) 提供 `loadSource` 和 `locate`。[诊断格式化](source/Diagnostic.e) 输出 `路径:行:列`。`--locate FILE OFFSET` 使用从 0 开始的字节偏移，允许指向文件末尾。行和字节列从 1 开始，在 LF 后换行。UTF-8 多字节字符按字节计数。当前每次查询从头扫描，沿用标准库文本读取对嵌入 NUL 的限制。

下一步在 source 模块增加文件编号、行索引和源码区间，再让包加载器复用它。保持命令行与模块分离，方便独立测试。
