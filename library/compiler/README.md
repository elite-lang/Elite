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

## compiler.ir

用 `import compiler.ir;` 查询已绑定的函数。[typed.e](../../examples/compiler/typed.e) 展示如何检查实际调用目标、替换实参并比较两份函数体。

```elite
let fn = irFunction(irOf(compute));
let body = irBody(fn);
let call = irCall(irReturnValue(body[0]));
let copy = replaceIR(fn, irArgument(call, 0), irConstant(41));
```

[ir.e](ir.e) 定义以下编译期视图。下标从零开始。

| 入口 | 描述值 | 内容 |
| --- | --- | --- |
| `describeIR(n)` | `IRNodeInfo` | 节点、种类、行列、结构子节点数 |
| `irFunction(n)` | `IRFunctionInfo` | 节点、名称、参数数、返回类型、是否有函数体 |
| `irParameter(fn, i)` | `IRParameterInfo` | 名称和参数类型 |
| `irCall(n)` | `IRCallInfo` | 直接调用节点、目标名、签名、结果类型、实参数量 |

`irOf` 接受能唯一确定的具体运行时函数名，也可使用模块限定名。用 `call.node.sameBinding(irOf(increment))` 比较符号身份，名称只用于显示。用 `sameType` 比较类型。底层 `IRNode` 支持按结构顺序读取 `n[i]`，不沿符号引用递归。返回和调用可能附带其他信息，建议通过 `irReturnValue`、`irArgument` 读取。

`irConstant` 从可折叠的标量表达式构造常量节点。`replaceIR` 按节点身份替换函数内的表达式，检查类型、值类别及完整函数的合法性。副本仅供编译期继续分析，生成机器码时仍使用原函数。节点只在本次编译上下文内有效，不支持检查正在构造的函数。

### 用 Elite 折叠整数表达式

[fold.e](../../examples/compiler/fold.e) 用 `foldIRInt(expr)` 递归读取已绑定的表达式，再用 `replaceIR` 把结果写入函数副本。示例将 `((3 + 4) * (14 - 2)) >> 1` 折叠为值为 42 的 `IntegerConstant`。

`foldIRInt` 从空环境开始，接受 `Int` 常量、一元负号和按位取反、二元运算及直接调用。`BinaryExpr.op` 返回运算符文本，两个操作数分别是 `n[0]`、`n[1]`。支持四则运算、取余、位运算、移位和扩展语法产生的整数幂。负指数会报错，零次幂为 1。普通 `eval` 仍由宿主编译器处理。

### 调用帧和控制流

[fold_loop.e](../../examples/compiler/fold_loop.e) 中的 `compute` 调用 `sum(6)`。求值器在 `for` 中跳过 0，依次调用 `twice(1)` 到 `twice(5)` 得到总和 30，再用 `while` 累加 6 次，每次加 2。最终生成的 `main` 直接返回 42。

```elite
let fn = irFunction(irOf(compute));
let expr = irReturnValue(irBody(fn)[0]);
let result = foldIRInt(expr);
```

直接调用通过 `expr.callee` 沿已绑定的函数符号查找定义，支持嵌套、递归和 ELP 导入。若要指定函数副本，可以像 [fold_call.e](../../examples/compiler/fold_call.e) 一样调用 `foldIRCallInt(irFunction(irOf(score)), irCall(expr))`。求值器会先核对目标的符号身份。

每次调用都通过 `fn.node.newFrame` 创建独立的 `IRFrame`。实参在调用方从左到右求值，`bindIR` 按参数下标绑定结果。函数内的语句共享这个帧，`readIR` 和 `writeIR` 按符号身份读写槽位。局部声明每次执行都会重新初始化槽位，无初始值时由 `declareIR` 标为未初始化。求值过程不会改写原函数。

- 支持 `Int` 局部变量、赋值、复合赋值和作为语句或循环步进的自增、自减。
- 支持块、`if/else`、`for`、`while`、`do while`、`do until`、`break`、`continue` 和提前返回。条件支持布尔常量、整数比较、逻辑非和短路与或。
- 只解释有函数体的直接调用，参数与返回值限定为 `Int`。不支持全局存储、指针、间接调用或清理动作。未绑定读取和不支持的节点会报错。循环和递归受编译期求值预算限制。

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
