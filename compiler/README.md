# Elite 自举编译器

[自举驱动](../doc/design/bootstrap.md#roadmap)能枚举源码文件、定位字节区间、解析源码依赖，链接多模块 SDF3 文法并解析单个输入文件。B6 已接入部分类型推导和语义检查。标量程序可以由自举驱动独立生成 LLVM IR。完整语言检查和编译器自身的构建仍依赖 Stage 0。

[B5 AST 模块](ast/README.md)已支持内建节点构造、校验、遍历和局部改写，已通过 `--ast` 接入驱动，覆盖部分内建构造器。

## 构建与运行

在仓库根目录按[构建说明](../README.zh-CN.md#启用-llvm-和-jit)配置启用 LLVM 23、`llc` 和测试的 Linux 原生构建。默认构建会生成 `build/bin/elite-bootstrap`。也可以只构建这个目标。

```sh
cmake --build build --target elite_bootstrap
build/bin/elite-bootstrap --help
build/bin/elite-bootstrap --sources compiler/source
build/bin/elite-bootstrap --deps compiler
build/bin/elite-bootstrap --sdf src/Parser/Elite.sdf3
build/bin/elite-bootstrap --check src/Parser/Elite.sdf3 compiler/sema/Types.e
build/bin/elite-bootstrap --locate compiler/main.e 0
build/bin/elite-bootstrap --span compiler/main.e 0 6
cmake --build build --target sdf_reference
ctest --test-dir build -L bootstrap --output-on-failure --no-tests=error
```

已有可用的 Stage 0 时，可以直接执行 `elite --build compiler -o elite-bootstrap`，也可以用 `elite --run compiler -- --version` 快速调试。要验证外部种子，在单独的 CMake 构建目录配置时追加 `-DELITE_BOOTSTRAP_SEED=/absolute/path/to/elite`，再构建 `elite_bootstrap`。该编译器须能访问配套运行库、LLVM 工具和系统链接器。

## B9 从源码生成 LLVM IR

已有 `elite-bootstrap` 时，可以只用该驱动、文法文件和系统工具链构建[标量子集](#从源码生成-ssa)的程序。以下命令使用 LLVM 23。

```sh
printf '%s\n' 'func main() -> Int { let n = 0; while (n < 6) { n++; } return n * 7; }' > answer.e
build/bin/elite-bootstrap --emit-llvm src/Parser/Elite.sdf3 answer.e > answer.ll
opt -passes=verify -disable-output answer.ll
llc -filetype=obj -relocation-model=pic answer.ll -o answer.o
cc answer.o -o answer
./answer
echo "$?"  # 42
```

`--emit-llvm` 和 `--ssa` 共享 B6 分析及 B8 验证。[标量后端](codegen/Scalar.e)用 Elite 写出 LLVM 文本，驱动无需加载 LLVM 或调用 Stage 0。入口文件或入口目录必须提供唯一的 `func main() -> Int`。其他函数以声明编号获得模块内部名称，包括依赖包中的同名函数。Int 和 Bool 分别使用 i32 和 i1，整数比较使用有符号语义。失败时请检查退出状态和标准错误。

## B9 基于 Stage 0 类型化 IR 的代码生成实验

在启用测试和 LLVM 23 的 Linux 本机构建中，[Elite 翻译器](codegen/Lower.e)通过[只读适配器](../bootstrap/TypedIR.cpp)读取 Stage 0 的类型化 IR，使用 [LLVM C API](llvm/Core.e) 生成代码。独立入口接受一个源文件，入口函数为 `func main() -> Int`。其他公开函数的参数和返回值支持 Int、Bool 以及由它们组成的非空嵌套结构体。支持结构体构造、按值复制、字段读写、局部变量、赋值、整数后缀自增自减、加减乘、整数比较、布尔取反和短路求值、直接调用、递归及条件表达式。语句支持 if、for、while、do-while、do-until、break、continue、return 和 defer。清理动作只能使用已支持的语句和表达式。失败时向标准错误报告原因，不输出部分 IR。

普通 Elite 函数直接按值传递结构体。在 x86-64 Linux 上，`@c` 函数按 SysV ABI 传递上述结构体。大小不超过 16 字节时最多使用两个整数寄存器，寄存器不足时整体转入栈上。更大的参数使用 `byval`，更大的返回值使用 `sret`。联合体和浮点字段暂不支持。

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

## ELP 容器

```sh
build/bin/elite --lib examples/elp/diamond/operations.e -o operations.elp
build/bin/elite-bootstrap --inspect operations.elp
build/bin/elite-bootstrap --repack operations.elp copy.elp
build/bin/elite-bootstrap --deps copy.elp
build/bin/elite --inspect copy.elp
ctest --test-dir build -R '^BootstrapELP$' --output-on-failure
```

[容器实现](elp/Package.e)读取 ELP v1 和 v2，按键的字节序列排序，写出 v2。大小上限为 128 MiB，记录数上限为 65,536，键长为 1 到 1,024 字节。包整体读入内存，记录使用起始偏移和长度引用[二进制缓冲区](elp/Binary.e)。`readElp(path)` 的返回值有非空 `error` 时不可消费。`writeElp(path, data, directory)` 也可从独立的字节数组和记录表创建包，见[写入示例](../bootstrap/ElpWriter.e)。

`--inspect` 只检查容器结构并输出目录。`--repack` 保留未知记录和原始载荷，支持原地重写。输出路径须以 `.elp` 结尾。先独占创建同目录的 `<output>.tmp`，写入并关闭成功后替换目标。临时文件已存在时操作失败，已有文件保持不变。构建自举驱动需要含 `std.io.openExclusive` 的种子。

## ELP 中的 AST

```sh
build/bin/elite --lib test/fixtures/elp/mixed.e -o mixed.elp
build/bin/elite-bootstrap --elp-ast mixed.elp mixed.e
build/bin/elite-bootstrap --repack-ast mixed.elp restored.elp
cmp mixed.elp restored.elp
ctest --test-dir build -R '^BootstrapElpAst$' --output-on-failure
```

`--elp-ast` 按包内文件名选取 `ast/<文件名>`，输出 [Elite AST](ast/README.md) 的结构。混合单元通常只保留宏等剩余声明。仅含 IR 的单元没有对应的 AST，查询会报错。

`--repack-ast` 对每条 AST 记录先构树再编码，其余记录保留原始载荷。旧版参数和枚举按当前字段布局输出。遇到未知节点、损坏字段或不支持的 AST 记录版本时，驱动拒绝写入，保留原有目标。仅转存未知语法扩展时可用 `--repack`。这两个命令均不执行包内代码。

## 包依赖

`--deps ENTRY` 接受目录、单个 `.e` 文件或 `.elp` 归档，每行输出一个项目相对路径或内置模块名（如 `@std.io`）。目录按文件名排序，同一模块只输出一次，依赖先于使用它的文件。遇到错误时仅向标准错误输出诊断。

[加载器](package/Loader.e) 从入口向上寻找最近的 `.elite-root`，未找到时以入口目录的父目录为根。它依次搜索导入文件所在目录、入口目录的父目录、项目根和带标记项目的 `library/`，最后尝试内置标准库。每处按同名源码文件、包目录、ELP 归档的顺序查找。规范化后越出根目录的导入会失败。

调用 `loadPackage(entry, files, graph, order)` 时分别传入新建的 `makeSourceFiles()`、`makePackageGraph()`、`makeSourceNames()`。空串表示成功，此时可按 `order` 消费依赖。图节点保留直接导入、导入位置及对应的文件编号，内置模块编号为 0，二进制模块编号为 -1。失败时丢弃这三组输出。

[扫描器](package/Imports.e) 只提取顶层源码导入，跳过字符串、行注释和花括号内的内容。它不执行宏和模板，也不负责完整语法检查。[ELP 清单](elp/Manifest.e)按规范路径缓存，合并同名 `ir/` 和 `ast/` 记录，输出如 `lib.elp/util.e` 的虚拟模块名。包级 `import/` 记录对所有成员可见，从归档所在目录开始解析。未知必需记录和不支持的核心版本在此阶段拒绝。依赖图不解码载荷，因此无法恢复仅存在于 IR 或延迟语法中的逐文件导入。内置模块名和依赖目前在加载器中显式列出，增改标准库时需同步维护。运行[对照测试](../bootstrap/CheckPackages.cmake)可检查自举工程和样例的模块集合、遍历顺序及诊断。

## B6 语义检查

`--check <grammar> <entry>` 从源码文件或包目录开始，按依赖顺序加载源码，使用指定文法构造 AST，再检查声明和函数体。成功输出 `checked`，失败返回 1 并报告首个诊断。`--types` 使用相同流程，成功时按节点编号输出声明的路径、行、字节列、名称与类型。函数行显示返回类型。两个入口都在原生自举驱动中执行，不调用 Stage 0。

```sh
build/bin/elite-bootstrap --types src/Parser/Elite.sdf3 compiler/sema/Types.e
ctest --test-dir build -R '^BootstrapSema$' --output-on-failure
```

- [Project.e](sema/Project.e) 复用源码包图与文件快照。多个文件共用 AST 节点池，节点保存各自的文件编号。函数查找允许同文件声明和直接导入的公开声明。
- [Model.e](sema/Model.e) 保存声明编号、使用处绑定和推导类型。[Types.e](sema/Types.e) 定义标量转换和公共数值类型。严格模式默认要求同类型，整数字面量按目标范围检查。`import inference;` 在所在作用域开启数值拓宽和局部 `_` 推导。当前按标准策略执行，要求导入的 `inference/rules.e` 与文法所在仓库的 `library/inference/rules.e` 内容一致。
- [Expressions.e](sema/Expressions.e) 检查运算符、调用、结构体字段和一维定长数组。重载按转换、默认参数和泛型约束排序。支持函数值调用、部分标注的函数引用和表达式 Lambda。嵌套调用可以从外层返回类型和其他实参获得类型信息。具名实参按候选函数的参数名匹配，暂不支持跳过中间的默认参数。
- [Shapes.e](sema/Shapes.e) 在泛型结构体、定长数组、指针和 `Fn` 签名中推导多个类型参数，按整组实参区分泛型实例。[Constraints.e](sema/Constraints.e) 检查数值、字段和二元运算符约束，复用标准推导包的运算符映射和默认返回类型。支持 `AllOf`、`AnyOf` 和 `Not` 组合。
- [Reflection.e](sema/Reflection.e) 按声明文件的直接导入解析公开谓词。支持单条返回语句包装的 `hasField`、`sameType`，以及旧式 `(Int, Int, String) -> Bool` 谓词对类型类别、位宽和名称的字面量比较。暂不支持读取类型实参或自定义约束组合器。
- 仅含类型参数的结构体支持推导构造、具名字段、嵌套字段访问和部分类型标注。显式构造支持 `Pair(Int, Bool)(42, true)` 这类使用简单类型名的调用。
- [Statements.e](sema/Statements.e) 从返回类型、带标注的别名和调用实参反推局部变量与 Lambda 参数类型，并反复传播直到稳定。`if` 和布尔 `match` 分支共享类型约束，各自记录确定赋值的变量。合流只保留每条可继续执行路径都已写入的变量。循环体可能执行零次。
- [BootstrapSema](../bootstrap/CheckSema.cmake) 用相同输入对照 Stage 0 的接受与拒绝、错误类别、部分位置以及类型化 IR 中的局部引用类型。

当前范围不含嵌入式标准库、ELP、用户自定义推导策略、带值参数的结构体和通用编译期函数求值。闭包、指针和控制流检查仍只覆盖部分形式。语义表尚未降低为可执行 IR。`--check` 适合验证上述子集，不能替代发布前的完整检查。

## SDF3 文法读取

`--sdf FILE` 读取单个模块，先输出模块名、去重排序的导入、按声明顺序排列的起始符号和按名称排序的非重复文法符号（sort），再按原文顺序输出声明。例如 `lex` 表示词法产生式，`syntax` 表示上下文无关产生式，`restrictions` 和 `priorities` 分别表示后继限制和优先级。每条声明以半开字节区间开头，随后是节名和逐个带字节长度的词元，保留引号、字符类和转义。

[读取器](grammar/Reader.e) 的 `readSdf(file)` 返回 `SdfModule`。每条 `SdfLine` 持有源码范围 `[start, end)` 和模块词元池中的范围 `[first, limit)`。调用 [validateSdf](grammar/Validate.e) 检查读取错误、产生式结构、属性、分隔列表、优先级链和字符范围。返回空串才可继续处理。[链接器](grammar/Link.e) 从入口文法所在目录按 `模块名.sdf3` 加载传递依赖。共享依赖只加载一次。导入环、缺失模块、模块名不符、重复构造器和优先级环均会导致链接失败。不同模块声明同名符号时用 `模块名.符号` 限定。

[BootstrapGrammar](../bootstrap/CheckGrammar.cmake) 从仓库外启动原生驱动，与直接调用 Stage 0 读取器的 `sdf_reference` 对比输出和诊断。该对照程序只用于测试，独立驱动运行时无需加载它。

[BootstrapGoldenAst](../bootstrap/CheckGoldenAst.cmake) 复用 `golden_test` 读取每个 AST 用例，包括显式指定 Power 的输入。先比较 Stage 0 的打印结果和黄金文件，再用相同的输入逐字比较自举驱动的 `--ast` 输出。失败时保留输入和预期结果，文件名中的数字为黄金文件中预期输出的行号。运行 `ctest --test-dir build -R '^BootstrapGoldenAst$' -V` 可查看对照数量。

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

[文法读取器](grammar/Grammar.e) 支持单个起始符号，每行一条产生式。支持空右部、双引号字面量、字节集合和范围、非终结符引用以及单个符号后的 `?`、`*`、`+`。支持分隔列表、`embed(Sort)`、`reject`、后继限制和直接递归操作数的优先级、结合性约束。词法规则逐字节匹配，上下文无关规则允许在符号之间及重复项之间出现零个或多个 `LAYOUT`，起始符号两端也允许布局。

[解析器](parser/Sglr.e) 对二元化产生式按需计算 LR(0) 状态。它直接移入输入字节，按偏移和状态共享栈顶，归约到不再增加前驱边为止。用 `newGrammar()` 创建文法，`linkGrammar(g, file)` 返回空串后再调用 `parseGuarded(g.rules, text, g.guards)`。`readGrammar(text)` 只用于无导入、无词法限制的内存文法。成功时从 `ParseResult.root` 出发，用 `linkAt` 读取半开字节区间和候选项索引，用 `choiceAt` 沿 `next` 访问各归约及左右子节点。索引 -1 表示缺失。可空递归能形成环，遍历时须记录已访问的节点。

在仓库根目录用完整文法解析自举入口，或用菱形导入样例检查构造器树。

```sh
build/bin/elite-bootstrap --ast src/Parser/Elite.sdf3 compiler/main.e
printf '(r)' > build/sample.txt
build/bin/elite-bootstrap --tree doc/design/grammar-cases/sdf3/Both.sdf3 build/sample.txt
```

`--tree` 输出构造器和词法文本。驱动比较候选时忽略布局分配差异，保留用户产生式身份。`--ast` 对唯一解析结果按 Schema 构造节点，文件编号为 1，区间为原始字节偏移。已验证调用、参数、函数、导入、整数、字符串和常用运算符。已支持扩展文法的 `@ir binary`、`@ir unary` 运算符绑定。其他扩展绑定、可空前后缀的间接递归优先级和任意可选字段的槽位匹配仍不完整。树转换的递归深度限制为 512。

`--recover` 先严格解析。失败后在独立文法中启用标点插入、布局处逐字节跳过和显式恢复规则。最多修复两处，优先选择修复数少、跳过次数少的路径。每行输出原始字节区间 `begin-end`、空格和期望内容。严格通过时输出 `accepted`，超过预算时返回原始错误。恢复只报告一条路径，不生成 AST。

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

### 从源码生成 SSA

```sh
printf 'func main() -> Int { let n = 0; while (n < 6) { n++; } return n * 7; }\n' > answer.e
build/bin/elite-bootstrap --ssa src/Parser/Elite.sdf3 answer.e
```

[源码转换器](ir/frontend/Source.e)读取 B6 的类型和声明绑定，按求值顺序生成事件，交给 B8 构造控制流图并验证 SSA。Stage 0 只需预先构建驱动。处理输入时无需 Stage 0 的 IR 反射或外部编译器。输出中的 `@N` 是本次分析的函数声明编号，`bN` 和 `%N` 分别是函数内的基本块和值编号。phi 的每一对编号给出前驱块和对应的值。整个程序验证通过后才输出。

当前支持 Int 和 Bool、带初值的局部变量、加减乘、比较、短路逻辑、赋值、后缀自增自减、if、while、for、break、continue 和按位置传入全部参数的直接调用。支持重载、跨文件调用和递归。所有加载的函数都必须属于该子集。暂不处理泛型特化、聚合类型、闭包和清理动作。[对照测试](../bootstrap/CheckSourceSSA.cmake)比较 Stage 0、SSA 测试解释器、LLVM JIT 和原生程序的执行结果。

### 从已绑定的函数生成 SSA

[TypedFlow.e](../bootstrap/TypedFlow.e) 演示如何在 Stage 0 反射函数体，再交给 Elite 实现的 CFG 和 SSA 构造器。

```elite
let projected = projectFlow(irOf(score));
let f = scalarFlow();
let check = lowerScalar(projected.text, f);
```

[projectFlow](ir/bridge/Project.e) 只在编译期运行。每个函数独立投影为一串事件，每行包含操作、整数参数、行、列。第一行声明返回类型和函数绑定编号，随后按顺序声明形参。绑定编号仅在同一编译上下文内有效，不能持久化或用于跨编译比较。这是临时的编译期到运行时传递格式，避免将宿主节点和指针带入自举程序。

[lowerScalar](ir/lowering/Scalar.e) 接收空的输出容器。每个基本块可有多条指令。按值编号读取 `f.code` 和 `f.locations`，按块编号读取 `f.blocks`。分支合并仍可达的定义，循环先保留头部 phi，再填回边。只有通过 SSA 验证的输出才能使用。失败时丢弃该容器。

当前支持已初始化的 Int、Bool 局部和参数、整数加减乘、整数比较、短路逻辑、条件表达式、分支、`for`、`while`、`do while`、`do until`、标量赋值清理和返回。循环通过绑定编号核对 `break` 和 `continue` 的目标。清理完成后，继续路径在步进或后测之前合并，退出路径在循环之后合并。当所有路径都退出时，循环头的 phi 只有入口操作数。间接调用、指针和资源析构尚未接入这个转换器。该路径独立于原生驱动，仍由 Stage 0 负责绑定和类型检查。

`TypedFlowCheck` 验证投影与类型检查。启用 LLVM 后，`BootstrapTypedFlow`、`BootstrapLoopJumps`、`BootstrapLoopPost` 和 `BootstrapLoopNested` 分别用 JIT 和原生构建运行差分测试，对照 SSA 解释结果和原函数。

### 直接调用和递归

[FlowClosure.e](../bootstrap/FlowClosure.e) 从一个入口自动收集直接调用的函数，包含嵌套实参、跨模块调用和私有依赖。入口始终位于下标 0。每个绑定只投影一次，递归和相互递归无需指定依赖顺序。

```elite
let projected = projectProgram(irOf(entry));
let program = scalarProgram();
let check = lowerProjected(projected.text, program);
```

`projected.count` 包含入口本身。编译期按结构遍历所有分支，即使某个调用在运行时未执行，也必须能解析到受支持的函数体。单个函数仍使用原有的逐行事件格式，函数之间以空行分隔。只有在 `check.ok` 为真时才能使用结果。

如需显式控制输入，[FlowCalls.e](../bootstrap/FlowCalls.e) 将入口和所有被调函数的投影显式放入同一组。函数可以按任意顺序提供。缺少目标或重复定义会导致验证失败。

```elite
let entry = projectFlow(irOf(caller));
let helper = projectFlow(irOf(increment));
let sources = makeProjections();
sources.push(entry.text);
sources.push(helper.text);
let program = scalarProgram();
let check = lowerProgram(sources, program);
```

`lowerProgram` 先收集签名，再生成并验证各函数体。`program.bodies` 和 `program.signatures` 的下标与输入顺序一致。仅在 `check.ok` 时使用结果。调用目标按函数绑定编号解析，允许前向引用、自递归和相互递归。单函数的 `lowerScalar` 也可以解析自身。

`DirectCall` 指令的 `left` 保存目标绑定编号，`arguments` 按从左到右的求值顺序保存实参值编号。参数和返回值限于 Int 和 Bool。验证器检查每个实参在调用点是否可用、参数数量与类型以及结果类型。[FlowRecursion.e](../bootstrap/FlowRecursion.e) 和调用测试分别通过 JIT 和原生执行，对照源函数和独立 SSA 解释器的结果。
