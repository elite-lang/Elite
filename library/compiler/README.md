# compiler.model

用 `import compiler.model;` 在编译期读取 Elite 代码和类型的逻辑结构。接口由 [model.e](model.e) 中的 Elite 结构体和函数定义。[可运行示例](../../examples/compiler/inspect.e)从一段引用的函数中提取调用实参。

```elite
let code = quote { func read(x: Int) -> Int { return x + adjust(10); } };
let declarations = describeBlock(code);
let fn = describeFunction(statementAt(declarations, 0));
let param = parameterAt(fn, 0);
```

`fn.name` 是 `"read"`，`param.name` 是 `"x"`。参数声明中的 `Int` 仍是一段语法。引用不要求 `adjust` 已绑定，可以检查或提取实参而不调用它。

| 输入及入口 | 返回的 Elite 结构 | 可读取的内容 |
| --- | --- | --- |
| `describeNode(s)` | `NodeInfo` | 原始语法、种类、行、列 |
| `describeBlock(s)` | `BlockInfo` | 语句数，按 `statementAt(block, i)` 取语句 |
| `directImports(s)` | `ImportList` | 当前程序或语句块中直接声明的普通包导入，按源码顺序保留重复项，数量为 `count` |
| `describeImport(s)`、`importAt(imports, i)` | `ImportInfo` | [包导入示例](../../examples/compiler/imports.e)中的点分路径 `path` 和位置 `node.line`、`node.column`。下标从 0 开始，不解析磁盘路径或传递依赖 |
| `describeFunction(s)` | `FunctionInfo` | 名称、参数数量、返回类型语法、是否有函数体，按 `bodyOf(fn)` 取函数体 |
| `parameterAt(fn, i)` | `ParameterInfo` | 名称、类型语法、是否有默认值 |
| `describeBinary(s)` | `BinaryInfo` | 运算符、左右操作数语法 |
| `describeCall(s)` | `CallInfo` | 被调用者语法、实参数量，按 `argumentAt(call, i)` 取实参 |
| `describeType(T)` | `TypeInfo` | 类型身份、显示名称 |
| `describeInteger(T)`、`describeFloat(T)` | `IntegerInfo`、`FloatInfo` | 基础类型描述、位宽，整数另有符号性 |
| `describeRecord(T)` | `RecordInfo` | 基础类型描述和字段列表 |
| `fieldAt(record, i)` | `FieldInfo` | 字段描述符、名称、类型描述和可写性 |

下标从零开始。`returnValue(s)` 从带值的返回语句提取表达式语法。按需访问子节点，避免在读取签名时递归复制函数体。修改描述值不会回写原程序。要比较类型，请保留 `TypeInfo.identity` 并使用 `sameType`。

当前接口接受显式传入的 `Syntax` 和 `Type`，尚不能枚举当前模块的所有已绑定函数或访问 SSA。ELP 保留这些结构体和生成器的语法，导入后可在编译期调用。消费端示例使用推断出的描述值类型。

语法模式目录不依赖具体节点，查询参数须在编译期确定。`syntaxKindCount()` 与 `syntaxKind(i)` 按 [EliteNodes.def](../../src/AST/EliteNodes.def) 的登记顺序给出种类名。`syntaxHasKind(kind)`、`syntaxFieldCount(kind)` 和 `syntaxFieldName(kind, i)` 读取字段表。`syntaxFieldType`、`syntaxFieldCard`、`syntaxFieldTarget` 和 `syntaxFieldMatch` 给出值类别、基数、目标和匹配方式。值类别为 `child`、`text`、`integer` 或 `reference`。基数为 `one`、`optional`、`many` 或 `oneOrMore`。匹配方式为 `category` 或 `exactKind`。已有节点也可用 `s.fieldCard(key)`、`s.fieldTarget(key)` 和 `s.fieldMatch(key)` 读取同一份模式。Stage 0 与自举编译器都提供这些查询。参见[模式示例](../../examples/compiler/schema.e)。

## compiler.ir

用 `import compiler.ir;` 查询已绑定的函数。[typed.e](../../examples/compiler/typed.e) 展示如何检查实际调用目标、替换实参并比较两份函数体。

```elite
let fn = irFunction(irOf(compute));
let body = irBody(fn);
let call = irCall(irReturnValue(irStatement(body, 0)));
let copy = replaceIR(fn, irArgument(call, 0), irConstant(41));
```

[ir.e](ir.e) 定义以下编译期视图。下标从零开始。

| 入口 | 描述值 | 内容 |
| --- | --- | --- |
| `describeIR(n)` | `IRNodeInfo` | 节点、种类、行列、结构子节点数 |
| `irFunction(n)` | `IRFunctionInfo` | 节点、名称、参数数、返回类型、是否有函数体 |
| `irParameter(fn, i)` | `IRParameterInfo` | 名称和参数类型 |
| `irCall(n)` | `IRCallInfo` | 调用节点、目标名、签名、结果类型、实参数量 |

`irOf` 接受能唯一确定的具体运行时函数名，也可使用模块限定名。用 `call.node.sameBinding(irOf(increment))` 比较符号身份，名称只用于显示。用 `sameType` 比较类型。底层 `IRNode` 支持按结构顺序读取 `n[i]`，不沿符号引用递归。返回和调用可能附带其他信息，建议通过 `irReturnValue`、`irArgument` 读取。

IR 模式目录按 [Nodes.def](../../src/IR/Nodes.def) 的登记顺序给出种类。`irKindCount()`、`irKind(i)`、`irHasKind(kind)`、`irFieldCount(kind)` 和 `irFieldName(kind, i)` 读取构造字段名，包括符号、类型和标量字段。查询参数须在编译期确定。Stage 0 与自举编译器都提供这些目录查询。节点上可用 `n.fieldCount`、`n.fieldName(i)` 和 `n.hasField(key)`；这三项依赖 `irOf`，目前由 Stage 0 提供。结构子节点仍按 `childCount` 与 `n[i]` 遍历，符号和类型不进入这条边。

`irConstant` 从可折叠的标量表达式构造常量节点。`replaceIR` 按节点身份替换函数内的表达式，检查类型、值类别及完整函数的合法性。副本可继续分析，也可通过 `functionOf(copy)` 生成可调用的新函数，原函数保持不变。见[示例](../../examples/compiler/materialize.e)。节点只在本次编译上下文内有效，不支持检查正在构造的函数。

### 用 Elite 折叠标量表达式

`foldIRScalar(expr)` 从空调用帧开始，返回保留表达式类型的常量节点。支持有符号和无符号整数、`Float32`、`Float64`、`Bool` 和 `String`。可用 `sameType(result.type, Float64)` 检查结果类型，用 `result.value` 读取值。

[fold_scalar.e](../../examples/compiler/fold_scalar.e) 拼接字符串 `"IR42"`，取出后两个字节，用 `UInt16` 计算数位，再经 `Float32` 乘法和数值转换得到 `Float64` 常量 42。字符串支持拼接、比较、字节长度、索引和左闭右开切片。越界访问和超范围浮点转整数会产生编译期诊断。

求值器按 IR 的操作数类型执行运算，保留窄整数的回绕和单精度浮点的舍入。遇到 `Numeric` 转换时，按节点的目标类型显式转换。

[fold.e](../../examples/compiler/fold.e) 用 `foldIRInt(expr)` 递归读取已绑定的表达式，再用 `replaceIR` 把结果写入函数副本。示例将 `((3 + 4) * (14 - 2)) >> 1` 折叠为值为 42 的 `IntegerConstant`。

`foldIRInt` 从空环境开始，接受 `Int` 常量、一元负号和按位取反、二元运算及直接调用。求值使用 `n.operation`（如 `Add`）、`n.left` 和 `n.right`。`n.op` 仍可读取源码拼写。条件表达式只求选中分支的值，块表达式先保存尾表达式的值，再执行清理。支持四则运算、取余、位运算、移位和扩展语法产生的整数幂。负指数会报错，零次幂为 1。普通 `eval` 仍由宿主编译器处理。

### 枚举直接调用依赖

`let functions = irOf(entry).directCallClosure;` 返回编译期节点数组。使用 `functions.length` 和 `functions[i]` 读取函数声明。下标 0 是传入的声明，保留对函数副本的改写。随后按广度优先、函数体内结构先序的顺序加入首次看到的直接调用目标，按符号身份去重。每个节点保留原有的模块解析环境。外部声明缺少函数体时会报错，遍历计入编译期预算。内建、虚、泛型和间接调用不作为直接依赖展开。

### 固定数组与记录

`foldIRValue(expr)` 可以返回标量、固定数组或普通记录。标量用 `.value` 读取，数组和记录用 `.elementCount` 及 `.element(i)` 逐层读取。记录按字段声明顺序排列，多维数组按行展开。例如，对返回二维数组的调用求值后，`foldIRValue(call).element(2).value` 读取第三个标量元素。

[fold_aggregate.e](../../examples/compiler/fold_aggregate.e) 将带数组字段的记录传给 `adjusted`。函数复制参数，执行 `copy.points[i++] += copy.bonus` 后返回副本。原记录的首项仍为 18，副本首项为 23，`i` 只增加一次，最终得到 42。

构造时从左到右求值。写入时先确定目标位置并检查每个下标，再求值右侧，最后从当前根值重建被修改的路径。这样可以保留右侧对其他元素的写入。多维下标由 Elite 从左到右各求值一次，每一维检查通过后才计算下一维。偏移量按行优先顺序累积，单个下标按展平后的长度检查。未初始化的局部记录和定长数组可以逐项写入。已写入的字段或元素可立即读取，读取缺失项或复制尚未完整初始化的聚合值会报错。参见[逐项初始化示例](../../examples/compiler/fold_partial.e)。暂不支持联合体、动态数组、数组切片或需要运行时资源管理的对象。

### 调用帧和控制流

[fold_loop.e](../../examples/compiler/fold_loop.e) 中的 `compute` 调用 `sum(6)`。求值器在 `for` 中跳过 0，依次调用 `twice(1)` 到 `twice(5)` 得到总和 30，再用 `while` 累加 6 次，每次加 2。最终生成的 `main` 直接返回 42。

```elite
let fn = irFunction(irOf(compute));
let expr = irReturnValue(irStatement(irBody(fn), 0));
let result = foldIRInt(expr);
```

直接调用通过 `expr.callee` 沿已绑定的函数符号查找定义，支持嵌套、递归和 ELP 导入。若要指定函数副本，可以像 [fold_call.e](../../examples/compiler/fold_call.e) 一样调用 `foldIRCallInt(irFunction(irOf(score)), irCall(expr))`。求值器会先核对目标的符号身份。

每次调用都通过 `fn.node.newFrame` 创建独立的 `IRFrame`。实参在调用方从左到右求值。`fn.node.parameterRef(i)` 提供形参的符号引用，`bindIRSlot` 按声明类型检查并绑定实参和局部变量。函数内的语句共享这个帧，递归调用使用新帧。

Elite 将每个槽位存为一对节点，前者是形参引用或局部声明，后者是当前值。`findIRSlot` 使用 `sameBinding` 线性查找符号，因此同名变量可以相互遮蔽。循环重新执行声明时复用原槽位。无初始值的声明用声明节点本身标记未初始化，并重置聚合值的部分初始化状态。普通赋值只能更新已有的可写局部变量。

- 支持上述标量、固定数组和记录局部变量。赋值表达式返回写入的新值，数值后缀自增、自减返回更新前的值。表达式语句会执行调用并丢弃结果。
- 支持块、`if/else`、`for`、`while`、`do while`、`do until`、`break`、`continue` 和提前返回。条件支持布尔常量、变量、直接调用、布尔相等性比较、数值和字符串比较、逻辑非和短路与或。
- 只解释有函数体的直接调用，参数与返回值可以是上述标量、固定数组或记录。需要限定结果类型时，可用 `foldIRInt` 要求 `Int`，或用 `foldIRCondition` 要求 `Bool`。作为语句执行的直接调用也可以返回 `Void`。不支持全局存储、指针和间接调用。未绑定读取和不支持的节点会报错。循环和递归受编译期求值预算限制。

### 分支选择和延迟执行

`match` 语句和表达式只计算一次待匹配的标量，按源码顺序选择第一个匹配的分支或默认分支。条件表达式也只执行选中的一侧。分支内可以使用块表达式。

[fold_match.e](../../examples/compiler/fold_match.e) 中，内层块将 `total` 设为 18。离开块时，两个 `defer` 先加 1 再乘 2，得到 38。随后 `match` 语句加 2，返回表达式再加 2。返回值 42 在最后一个 `defer` 将 `total` 清零前就已保存。

`CleanupStmt` 只标记注册位置。正常离开块时执行块的清理列表，`return`、`break` 和 `continue` 则执行跳转节点的清理列表。IR 已按执行顺序列出跨越作用域的动作，传播跳转时不会再次执行块尾清理。块表达式和返回语句都先保存结果再清理。清理动作中的求值错误会使编译失败。

### 求值器和宿主的职责

Elite 代码负责选择支持的值类型、聚合构造与路径写回、求值顺序、控制流、调用帧的创建时机和实参绑定。Elite 将整数加减乘、幂、取负和位运算统一到 UInt64 上计算，再按结果位宽截断。移位量必须非负且小于操作数位宽，有符号负数右移时补符号位。整数除法和取余由 Elite 使用无符号移位和减法计算，商向零截断，非零余数与被除数同号。除零以及有符号最小值除以或对 -1 取余都会报错。UInt64 基础运算、浮点运算和类型转换仍依赖宿主的常量折叠能力。

宿主通过 `nodeCountIR`、`nodeAtIR` 和 `putNodeIR` 提供可共享的节点缓冲区及下标检查。旧版 ELP 使用的符号槽位表仍保留供兼容。当前 C++ 还按路径记录聚合值的部分初始化状态、检查元素类型、按符号定位字段、提供数组形状并校验最终偏移量，通过符号查找函数体。这些属于待迁移的编译器数据结构和逻辑。等 Elite 能直接持有符号表和已绑定 IR 后，可逐步把这些职责移入库。

在仍需访问宿主 IR 的阶段，底层接口只需提供稳定的节点与符号身份、受检的属性与子节点访问、常量构造和求值预算。

### 用 Elite 执行普通 eval

在调用方显式导入 [compiler.evaluator](evaluator.e) 后，当前作用域中返回整数、浮点数、Bool、String、定长数组或记录的内建 `eval` 会把已绑定的表达式交给 `evaluateBoundIR`。参见[循环求和](../../examples/compiler/eval.e)和[构造含数组的记录](../../examples/compiler/eval_aggregate.e)。函数体按调用方可见的模块和符号解析。求值失败直接报告诊断，宿主检查结果类型、数组长度和字段布局，逐层确认所有元素都是常量。未完整初始化的聚合值、联合体和需要运行时生命周期处理的结果均不支持。

未导入该模块时（包括仅导入 `compiler.ir` 的情况），普通 `eval` 保留宿主路径。使用 ELP 时同时提供 `compiler/evaluator.elp` 和 `compiler/ir.elp`，导入名仍是 `compiler.evaluator` 与 `compiler.ir`。

## 在编译期规划本地包依赖

`packageOrder(project, root)` 接受一个引用的清单块和入口包名，返回由可达包组成的语句块。每个子块的第一条语句是非空的包名字符串，后面只允许普通导入。用 `packageName(plan[i])` 读取名称，用 `directImports(plan[i])` 查看原始导入位置。

```elite
let manifest = quote {
    func packages() -> Void {
        { "app"; import util.math; }
        { "util.math"; }
    }
};
let project = bodyOf(describeFunction(manifest[0]));
let plan = packageOrder(project, "app");
```

上例依次得到 `util.math` 和 `app`。遍历按导入顺序深度优先进行，依赖先于使用者，每个包只出现一次。所有条目都会检查结构和重名，缺包和循环只检查从入口可达的路径。错误会给出导入链，例如 `Import cycle: app -> a -> b -> a`。

清单按名称精确匹配，所有可达依赖都需显式列出，包括标准库模块。此接口只分析传入的语法，不读取项目文件或安装包。[完整示例](../../examples/compiler/packages.e)演示共享依赖、重复导入和不可达包。

## compiler.project 与 compiler.native

[Elite 驱动](../../examples/compiler/link.e)支持单个 `.e` 文件、包目录和 LLVM IR 文本文件。在启用 LLVM 23 和 llc 的 Linux 原生构建中，从仓库根目录执行以下命令。最后一条命令的预期退出码为 42。

```sh
build/bin/elite --build examples/compiler/link.e -o elite-link
./elite-link examples/compiler/link.e elite-link-next
./elite-link-next examples/basics/sum.e sum
./sum
```

- [compiler.project](project.e) 的 `compileSource(path: String) -> LLVMResult` 使用 [compiler.loader](loader.e) 读取源码和解析包路径，按编译会话记录正在访问和已完成的模块。宿主前端检查入口 `func main() -> Int`。成功时 `ok` 为 true，`ir` 为 LLVM IR 文本。失败时向标准错误输出诊断并返回空文本。返回的字符串在进程内驻留。
- [compiler.native](native.e) 的 `buildExecutable(ir: String, output: String) -> Bool` 接受可信的 LLVM IR 文本。目标的父目录必须存在。链接成功后原子替换目标，失败时返回 false 并向标准错误报告原因。已有 IR 可以直接用 `./elite-link input.ll app` 构建。

驱动依赖构建时记录的 `libEliteCompiler.so`、LLVM、llc、C++ 链接驱动和静态运行库路径。移动或删除这些文件会影响驱动。普通程序无需加载编译器库。

## compiler.dispatch

[独立示例](../../examples/compiler/receivers.e)用整数标识接收者和实现。先以 `registerReceiver` 注册父类型和本地方法，再用 `resolveMethod` 沿父链选择最近的实现。声明顺序不限，0 表示无父类型或未找到实现。调用方负责校验继承关系、方法签名和接收者可见性。

自举后端通过同一接口构造目标表。调用方加载运行时标签后，`emitDispatch` 为已验证的闭合集合生成 LLVM 分支与直接调用，未识别的标签进入 trap。

## compiler.loader

[加载器](loader.e)从入口目录向上查找最近的 `.elite-root`。没有标记时使用入口包的父目录。每个包只收录直接子目录项中的普通 `.e` 文件，按名称排序并跳过符号链接。编译器从这些文件提取顶层 `syntax` 声明，语法可以单独放在一个文件里，也可以与函数和类型混写。

导入名按点分隔，每一段都必须是 ASCII 标识符。搜索顺序为导入者所在目录、入口包父目录、项目根目录，最后在有标记的项目中尝试 `library`。标准库名称和显式 `library.*` 路径跳过最后一步。每个目录内优先选择 `.e` 文件，然后是包目录、`.elp` 归档。只有直接包含 `.e` 文件的目录才算包；仅含子目录的命名空间会继续向后查找。因此仓库根下的 `compiler/ir` 不会挡住 `import compiler.ir`。规范路径越界会立即报错。磁盘上没有匹配时，宿主检查内嵌标准库。

[依赖状态表](project.e)在一次同步编译中有效。首次进入模块时标记为访问中，再次进入会报告循环。成功完成后，其余导入者复用该模块。语法分析、作用域内导入的发现、ELP 解码和模板实例化仍在宿主中执行。

### 构造和组合函数

`irNewFunction(Result)` 创建只在本次编译中有效的 `FunctionBuilder`。构造操作在编译时执行，参数和局部变量句柄属于创建它们的函数。表达式句柄描述一次求值，在两个位置使用同一个表达式可能求值两次。需要共享结果时先调用 `local`。

| 操作 | 行为 |
|---|---|
| `parameter(T)`、`constant(x)` | 增加一个形参并返回读取表达式，或返回折叠后的常量 |
| `local(init)`、`store(local, value)` | 声明已初始化的局部变量或写入同一构造器的局部变量 |
| `unary(op, x)`、`binary(op, x, y)`、`convert(x, T)` | 取负、逻辑非、算术、整数比较或数值转换 |
| `getField(x, name)`、`index(x, i)` | 读取可寻址操作数的字段或数组元素 |
| `branch(cond)`、`loop(cond)`、`end()` | 打开条件块或前测循环，关闭最内层块 |
| `call(f, args...)`、`inline(f, args...)` | 保留直接调用或复制具体函数体，为实参分配独立的局部绑定 |
| `emit(expr)` | 执行表达式并丢弃结果 |
| `ret(value)`、`ret()` | 关闭全部块后，添加有值或无值返回并验证定义 |
| `build()` | 取得完整定义的 IRNode，传给 `irFunction` 检查或传给 `functionOf` 物化 |

[组合](../../examples/compiler/compose.e)与[循环](../../examples/compiler/build_loop.e)展示调用顺序。内联使用独立的退出目标处理提前返回，递归调用保留原调用目标。内联要求具体函数体和完整实参，也支持[携带捕获值的编译时闭包](../../examples/compiler/staged_control.e)。call 和 inline 支持托管实参与返回值，emit 会清理丢弃的托管临时值。local 暂不支持托管局部变量。[重复物化同一定义](../../examples/compiler/reuse.e)在本次翻译中共享一个生成函数。首次物化会复制定义并把递归自调用重定向到新函数。带外部捕获的闭包可通过普通求值生成，不能仅凭函数体恢复捕获值。

## compiler.flow

`import compiler.flow;` 提供控制流图、反向边、去重工作队列和前向状态传播。参见[分支汇合与自环](../../examples/compiler/flow/main.e)。运行 `elite --run examples/compiler/flow/main.e` 应返回 42。自举驱动目前可检查该示例，运行示例仍需 Stage 0 的容器代码生成支持。

用 `makeEdges()` 建图，每个程序点追加一个 `makePoints()`，从 0 编号。用 `addEdge` 连接有效的点。调用 `propagate(graph, entry, budget, visit, merge)` 前由调用方初始化入口状态。

- `visit(point)` 计算出边共用的状态。返回 false 会中止分析。
- `merge(from, to, first)` 更新目标的入口状态。首次到达时保存新状态并自动调度，以后只有返回 true 才重新调度目标。
- 成功收敛时返回 true。入口或边越界、超出访问预算、调用方中止都会返回 false。调用方负责诊断，不能将未收敛的结果当成检查通过。

[所有权分析](../../compiler/translater/ownership/Check.e)使用同一套接口。活跃性计算沿反向边调度，资源状态沿正向边传播，具体的转移与合并由规则包提供。

## compiler.propagation

[独立的传播内核](propagation.e)只依赖定长工作空间和回调。`propagatePoints` 先接收点数、入口和访问预算，再接收后继数量、后继查询、访问与合并函数。图结构由调用方保存。`compiler.flow` 的 `propagate` 使用同一内核，提供基于向量的图适配。

运行 `elite-bootstrap --run examples/compiler/propagation/main.e` 可验证分支汇合、自环收敛和预算耗尽。Stage 0 与自举驱动都应返回 42。
