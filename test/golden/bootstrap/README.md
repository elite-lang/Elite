# 自举 golden 测试

用 `ctest --test-dir build -L bootstrap --output-on-failure` 运行自举测试。
单独检查语义时可用 `ctest --test-dir build -R '^BootstrapSema$' --output-on-failure`。

已有的 AST 样例放在上层目录，`BootstrapGoldenAst` 直接读取它们。
需要比较两个编译器的行为或执行编译产物时，在本目录相应的文件中添加用例。
例如，[sema.golden](sema.golden) 中的输入和诊断可以写成

```text
#case names
<<< unknown
func f() -> Int { return unknown; }
>>> bootstrap
Unbound variable: unknown
#case end
```

每个 `#case` 组可包含多对输入和预期。组名与输入 ID 可用字母、数字、下划线和连字符。
[golden_test](../../Golden.cpp) 通过 `--export-bootstrap` 导出源码和预期，
[Golden.cmake](../../bootstrap/Golden.cmake) 按文件顺序调用各套测试的 `run_case`。
失败日志显示 golden 行号、组名和输入 ID。

| 文件 | 第一行预期 | 后续各行 |
| --- | --- | --- |
| [parser](parser.golden) | 退出码 | 可选的恢复次数上限。组名对应 [原生 .e 文法](../../fixtures/bootstrap/parser/)，输入末尾去掉一个换行符 |
| [lr-sema](lr-sema.golden) | `ok` 或两个驱动都应匹配的诊断正则 | 无 |
| [sema](sema.golden) 和 [inference](inference.golden) | `ok` 或 Stage 0 诊断正则 | 可选的自举类型输出或诊断正则，`\n` 表示换行。省略时两个驱动共用诊断正则 |
| [sema](sema.golden) 的局部类型检查 | `local` | 依次为变量名、自举类型、Stage 0 IR 类型 |
| [ssa](ssa.golden) | 程序退出码或诊断正则 | 成功用例每行一个 SSA 正则，SSA_ONLY 表示只检查 SSA 和解释执行 |
| [llvm-entry](llvm-entry.golden) | 程序退出码或诊断正则 | 无 |
| [typed-ir](typed-ir.golden) 和 [x86-64 专用用例](typed-ir-x86_64.golden) | 程序退出码或生成器诊断正则 | 无 |

跨包依赖和 C 调用方放在 [fixtures](../../fixtures/bootstrap/)。
部分测试用输入 ID 命名源文件、目标文件和 LLVM IR，改名时需同步检查依赖这些文件的脚本。
