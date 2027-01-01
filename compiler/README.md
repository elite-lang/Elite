# Elite 自举编译器

当前完成[自举计划](../doc/design/bootstrap.md#roadmap)的 B0 至 B3（源码包和单模块文法读取）。这个用 Elite 写的命令行程序可以枚举源码文件、定位字节区间、解析源码依赖和读取 SDF3 声明。Elite 程序的语法解析、类型检查和生成机器码仍由 Stage 0 提供。

[B5 AST 模块](ast/README.md)已支持内建节点构造、校验、遍历和局部改写，当前由独立测试验证，尚未接入命令行驱动。

## 构建与运行

在仓库根目录按[构建说明](../README.zh-CN.md#启用-llvm-和-jit)配置启用 LLVM 23、`llc` 和测试的 Linux 原生构建。默认构建会生成 `build/bin/elite-bootstrap`。也可以只构建这个目标。

```sh
cmake --build build --target elite_bootstrap
build/bin/elite-bootstrap --help
build/bin/elite-bootstrap --sources compiler/source
build/bin/elite-bootstrap --deps compiler
build/bin/elite-bootstrap --sdf src/Parser/Elite.sdf3
build/bin/elite-bootstrap --locate compiler/main.e 0
build/bin/elite-bootstrap --span compiler/main.e 0 6
cmake --build build --target sdf_reference
ctest --test-dir build -L bootstrap --output-on-failure --no-tests=error
```

已有可用的 Stage 0 时，可以直接执行 `elite --build compiler -o elite-bootstrap`，也可以用 `elite --run compiler -- --version` 快速调试。要验证外部种子，在单独的 CMake 构建目录配置时追加 `-DELITE_BOOTSTRAP_SEED=/absolute/path/to/elite`，再构建 `elite_bootstrap`。该编译器须能访问配套运行库、LLVM 工具和系统链接器。

## B9 代码生成实验

在启用测试和 LLVM 23 的 Linux 本机构建中，[Elite 翻译器](codegen/Lower.e)通过[只读适配器](../bootstrap/TypedIR.cpp)读取 Stage 0 的类型化 IR，使用 [LLVM C API](llvm/Core.e) 生成代码。独立入口接受一个源文件，入口函数为 `func main() -> Int`。其他公开函数支持多个 Int 和 Bool 参数，返回 Int 或 Bool。支持这两种类型的局部变量、赋值、整数后缀自增自减、加减乘、整数比较、布尔取反和短路求值、直接调用、递归及条件表达式。语句支持 if、for、while、do-while、do-until、break、continue、return 和 defer。清理动作只能使用已支持的语句和表达式。失败时向标准错误报告原因，不输出部分 IR。

```sh
cmake --build build --target bootstrap_codegen elite-jit
printf '%s\n' 'func main() -> Int { return 6 * 7; }' > answer.e
build/bin/bootstrap_codegen answer.e > answer.ll
build/bin/elite-jit answer.ll
echo "$?"  # 42
ctest --test-dir build -R '^Bootstrap(LLVM|TypedIR)$' --output-on-failure
```

## 模块和约定

- [main.e](main.e) 只调用 [driver](driver/Driver.e)。驱动解析命令行、输出结果和诊断。成功返回 0，文件、位置或输出错误返回 1，参数错误返回 2。
- [package](package/Sources.e) 提供 `collectSources`。`--sources DIR` 按名称排序，每行输出一个直接位于该目录的普通 `.e` 文件名，保留扩展名，跳过符号链接和子目录。查看传递依赖请用 `--deps`。
- [source](source/SourceFile.e) 提供 `loadSource` 和 `locate`。[诊断格式化](source/Diagnostic.e) 输出 `路径:行:列`。`--locate FILE OFFSET` 使用从 0 开始的字节偏移，允许指向文件末尾。行和字节列从 1 开始，在 LF 后换行。UTF-8 多字节字符按字节计数。文件读取沿用标准库对嵌入 NUL 的限制。

## 源码区间

`--span FILE START END` 接受从零开始的半开字节区间 `[START, END)`，输出 `路径:起始行:列-结束行:列`，下一行输出原始片段并追加换行。结束位置允许等于文件长度，空区间可用于插入点诊断。调用方需要自行选择 UTF-8 字符边界。

使用 `makeSourceFiles()` 建立一组文件快照。通过 `addSource(files, loadSource(path))` 追加文件，或用 `indexSource(path, text)` 接收内存文本。编号从 1 开始，0 表示失败。编号仅在同一集合内有效，保留快照期间不要删除或重排元素。每个快照记录字节长度和各行起点，定位时二分查找行号。CRLF 中的 CR 仍计入前一行。

`resolveSpan(files, SourceSpan(id, start, end))` 返回路径、起止位置和片段。检查 `ok` 后再调用 `formatSpan`。参见[跨文件测试](../bootstrap/SourceTest.e)。

## 源码包依赖

`--deps ENTRY` 接受目录或单个 `.e` 文件，每行输出一个项目相对路径或内置模块名（如 `@std.io`）。目录按文件名排序，同一模块只输出一次，依赖先于使用它的文件。遇到错误时仅向标准错误输出诊断。

[加载器](package/Loader.e) 从入口向上寻找最近的 `.elite-root`，未找到时以入口目录的父目录为根。它依次搜索导入文件所在目录、入口目录的父目录、项目根和带标记项目的 `library/`，最后尝试内置标准库。每处优先选择同名源码文件，再查目录。规范化后越出根目录的导入会失败。

调用 `loadPackage(entry, files, graph, order)` 时分别传入新建的 `makeSourceFiles()`、`makePackageGraph()`、`makeSourceNames()`。空串表示成功，此时可按 `order` 消费依赖。图节点保留直接导入、导入位置及对应的文件编号，内置模块编号为 0。失败时丢弃这三组输出。

[扫描器](package/Imports.e) 只提取顶层源码导入，跳过字符串、行注释和花括号内的内容。它不执行宏和模板，也不负责完整语法检查。二进制 `.elp` 暂由 Stage 0 处理。内置模块名和依赖目前在加载器中显式列出，增改标准库时需同步维护。运行[对照测试](../bootstrap/CheckPackages.cmake)可检查自举工程和样例的模块集合、遍历顺序及诊断。

## SDF3 文法读取

`--sdf FILE` 读取单个模块，先输出模块名、去重排序的导入、按声明顺序排列的起始符号和按名称排序的非重复文法符号（sort），再按原文顺序输出声明。例如 `lex` 表示词法产生式，`syntax` 表示上下文无关产生式，`restrictions` 和 `priorities` 分别表示后继限制和优先级。每条声明以半开字节区间开头，随后是节名和逐个带字节长度的词元，保留引号、字符类和转义。

[读取器](grammar/Reader.e) 的 `readSdf(file)` 返回 `SdfModule`。每条 `SdfLine` 持有源码范围 `[start, end)` 和模块词元池中的范围 `[first, limit)`。调用 [validateSdf](grammar/Validate.e) 检查读取错误、产生式结构、属性、分隔列表、优先级链和字符范围。返回空串才可继续处理。跨模块符号解析、优先级环检测和解析表生成留给后续阶段。

[BootstrapGrammar](../bootstrap/CheckGrammar.cmake) 从仓库外启动原生驱动，与直接调用 Stage 0 读取器的 `sdf_reference` 对比输出和诊断。该对照程序只用于测试，独立驱动运行时无需加载它。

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

## 控制流图与分析

[compiler.ir.flow](ir/flow/Graph.e) 定义独立的函数体模型。槽位和基本块从 0 编号，入口为块 0。每块可先写入一个布尔或整数字面量，然后跳转、按布尔槽分支或返回槽值。此包与编译期反射库 `compiler.ir` 分开使用。

```elite
import compiler.ir.flow;
import compiler.analysis;

func main() -> Int {
    let slots = makeSlotTypes();
    slots.push("Int");
    let blocks = makeFlowBlocks();
    blocks.push(returnSlot(storeInt(0, 42), 0));
    let check = verifyFlow(blocks, slots, "Int");
    if (check.ok && check.reachable == 1) { return 0; }
    return 1;
}
```

[verifyFlow](analysis/Flow.e) 成功时返回可达块数。失败时查看 `message` 和 `block`，初始化错误另有 `slot`，无对应编号时为 -1。所有块都要通过结构检查，只有可达的读取需要证明已经初始化。两条分支均参与检查，不做常量传播。

运行 `ctest --test-dir build -R '^BootstrapFlow$' --output-on-failure`，通过 JIT 和原生可执行文件运行[同一组用例](../bootstrap/Flow.e)。当前由测试直接构造图，驱动尚未从源码生成该表示。

### SSA 值和汇合

[指令表](ir/flow/Values.e) 的下标就是值编号，每条指令产生一个值。同一块内按表中顺序执行，最后执行终结指令。下面的函数体返回两数之和。

```elite
import compiler.ir.flow;
import compiler.analysis;

func main() -> Int {
    let blocks = makeFlowBlocks();
    blocks.push(returnValueId(2));
    let code = makeInstructions();
    code.push(intValue(0, 40));
    code.push(intValue(0, 2));
    code.push(addValue(0, 0, 1));
    if (verifySSA(blocks, code, "Int").ok) { return 0; }
    return 1;
}
```

`lessValue` 比较两个整数并产生 Bool，`branchValue` 读取该值。汇合块开头可写 `phiValue(3, "Int", 1, 3, 2, 4)`，表示从块 1 进入块 3 时取值 3，从块 2 进入时取值 4。更多前驱使用 `phiInputsValue(block, kind, inputs)`，其中 `inputs` 由 `makePhiInputs()` 创建，每个不同前驱恰好对应一个 `PhiInput(predecessor, value)`。循环回边可以引用表中靠后的定义。

`verifySSA` 要求所有块可达，不允许混入槽写入。失败时 `FlowCheck.slot` 表示出错的指令编号或终结指令读取的值编号。该接口也可验证手工构造的 SSA。

### 自动构造 SSA

对通过验证的槽图，使用两个空容器接收结果。输入保持不变。只有返回的 `ok` 为真时才使用输出，失败时丢弃两个容器。

```elite
let output = makeFlowBlocks();
let code = makeInstructions();
let check = buildSSA(blocks, slots, "Int", output, code);
```

`dominatorTree(blocks, parent)` 要求已验证、全部可达的图和空的 `makeFlowQueue()`。成功后按块编号读取直接支配者，入口对应 -1。`inFrontier(blocks, parent, d, target)` 判断 target 是否位于 d 的支配边界。仅在槽值仍活跃时插入 phi，汇合后立即覆盖的槽无需合并。转换保留块编号，允许三个及以上前驱汇合。

### 从已绑定的函数生成 SSA

[TypedFlow.e](../bootstrap/TypedFlow.e) 演示如何在 Stage 0 反射函数体，再交给 Elite 实现的 CFG 和 SSA 构造器。

```elite
let projected = projectFlow(irOf(score));
let f = scalarFlow();
let check = lowerScalar(projected.text, f);
```

[projectFlow](ir/bridge/Project.e) 只在编译期运行。每个函数独立投影为一串事件，每行包含操作、整数参数、行、列。第一行声明返回类型，随后按顺序声明形参。符号编号仅在当前投影中有效，不可写入包接口或跨函数比较。这是临时的编译期到运行时传递格式，避免将宿主节点和指针带入自举程序。

[lowerScalar](ir/lowering/Scalar.e) 接收空的输出容器。每个基本块可有多条指令。按值编号读取 `f.code` 和 `f.locations`，按块编号读取 `f.blocks`。分支合并仍可达的定义，循环先保留头部 phi，再填回边。只有通过 `verifySSA` 的输出才能使用。失败时丢弃该容器。

当前支持已初始化的 Int、Bool 局部和参数、整数加减乘、整数比较、短路逻辑、条件表达式、分支、`for`、`while`、`do while`、`do until`、标量赋值清理和返回。循环通过绑定编号核对 `break` 和 `continue` 的目标。清理完成后，继续路径在步进或后测之前合并，退出路径在循环之后合并。当所有路径都退出时，循环头的 phi 只有入口操作数。调用、指针和资源析构尚未接入这个转换器。该路径独立于原生驱动，仍由 Stage 0 负责绑定和类型检查。

`TypedFlowCheck` 验证投影与类型检查。启用 LLVM 后，`BootstrapTypedFlow`、`BootstrapLoopJumps`、`BootstrapLoopPost` 和 `BootstrapLoopNested` 分别用 JIT 和原生构建运行差分测试，对照 SSA 解释结果和原函数。
