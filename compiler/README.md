# Elite 自举编译器

当前完成[自举计划](../doc/design/bootstrap.md#roadmap)的 B0。这个用 Elite 写的命令行程序可以枚举源码文件、读取文本和定位字节偏移。另提供 B4 的独立 SGLR 解析入口。编译 Elite 工程仍由 Stage 0 完成。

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

## SGLR

用 `--parse <grammar> <file>` 单独验证文法和输入。下面的示例在仓库根目录运行。

```sh
cat > build/sum.sdf3 <<'SDF'
module Sum
context-free start-symbols Expr
lexical syntax
  LAYOUT = [\ \t\r\n]
  Number = [0-9]+
context-free syntax
  Expr.Add = Expr "+" Expr
  Expr = Number
SDF
printf '12 + 3\n' > build/sum.txt
build/bin/elite-bootstrap --parse build/sum.sdf3 build/sum.txt
```

唯一解析输出 `accepted`，退出码为 0。把输入换成 `1+2+3` 时，两种结合顺序都成立，驱动报告歧义节点的起点。输入 `1+` 时报告文件末尾的错误位置。歧义、语法错误和不支持的文法均返回 1。

[文法读取器](grammar/Grammar.e) 支持单个起始符号，每行一条产生式。支持空右部、双引号字面量、字节集合和范围、非终结符引用以及单个符号后的 `?`、`*`、`+`。构造器后缀仅用于区分文法中的产生式，暂不保留名称。词法规则逐字节匹配，上下文无关规则允许在符号之间及重复项之间出现零个或多个 `LAYOUT`，起始符号两端也允许布局。

[解析器](parser/Sglr.e) 对二元化产生式按需计算 LR(0) 状态。它直接移入输入字节，按偏移和状态共享栈顶，归约到不再增加前驱边为止。调用 `parseBytes(readGrammar(grammar), text)` 前应检查文法规则集非空。成功时从 `ParseResult.root` 出发，用 `linkAt` 读取半开字节区间和候选项索引，用 `choiceAt` 沿 `next` 访问各归约及左右子节点。索引 -1 表示缺失。可空递归能形成环，遍历时须记录已访问的节点。

当前入口用于小型文法。尚未实现模块组合、词法限制、优先级和结合性过滤、布局歧义消除、错误恢复或 AST 构造，不能直接加载完整的 `src/Parser/Elite.sdf3`。
