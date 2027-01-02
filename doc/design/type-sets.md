# 类型集合与 where 约束

[专题索引](README.md) · [编译期与运行期](stages.md) · [泛型开销](zero-cost.md)

## 从一个调用开始

```swift
func keep(x: T) -> T where T in Integer { return x; }
```

这里的 `T` 是函数局部的类型变量。每次调用引入一个新变量，参数和返回值共享同一个解。右侧的 `Integer` 描述允许的具体类型。若写成两个独立的绑定 `T in Integer, U in Integer`，两者可以分别取不同的整数类型。只有显式绑定引入新变量，参数注解中的拼写错误仍应报错。

### 当前可执行语法

有函数体的普通函数可在返回类型后加一个可选子句。每个绑定只声明一次。

```ebnf
WhereClause = "where" Binding { "," Binding } ;
Binding = Name "in" Union [ "&&" Expr ] ;
Union = Intersection { "|" Intersection } ;
Intersection = Atom { ("&" | "-") Atom } ;
Atom = Type | "~" Atom | "(" Union ")" ;
```

绑定右侧按 `~`、`&` 与 `-`、`|` 的顺序从高到低结合。差集 A - B 等价于 A & ~B。两套解析器将其降为 Not、AllOf、AnyOf 的调用，保留嵌套和短路顺序。叶子沿用现有 Type(...) 约束和声明处的包解析规则。

```swift
func keep(x: T) -> T where T in Bool | (Integer & ~Unsigned) { return x; }
func word(x: T) -> T where T in Int32 & Integer { return x; }
```

[运行示例](../../examples/inference/domains/main.e) 同时用 Bool 和 Int 调用同一个泛型函数。

内建标量类型和本地命名结构体可以作为单元素集合。Stage 0 将具体类型绑定到 IR 类型身份，Stage 1 对标量使用规范名称，对结构体比较声明节点。Int32 与 Int 共用身份。同布局的 Point 与 Vector 仍然是两个元素。候选的身份检查本身不执行隐式转换。带包前缀的名称仍用于查找谓词。

下列两种写法构造相同的函数 AST，因此也算重复签名。

```swift
func keep(x: T) -> T where T in AllOf(Integer, Not(Unsigned)) { return x; }
func keep(T: Type(AllOf(Integer, Not(Unsigned))), x: T) -> T { return x; }
```

两套前端都将尾部绑定按声明顺序放到参数表开头。普通参数顺序保持不变。Any 在最外层合取中被消去，和无约束参数 T: Type 同级。Never 使当前候选失败，其他重载继续参与选择。二者是内建约束名。嵌套表达式仍遵循 AllOf、AnyOf、Not 的短路语义。

## 编译期 Type 值

集合可以存入变量、传给编译期函数并作为 Type 返回。[完整示例](../../examples/comptime/domains/main.e) 演示了跨函数组合和查询。

```swift
@comptime func restrictTo(S: Type, allowed: Type) -> Type {
    return S & allowed;
}

func main() -> Int {
    let SmallInteger = restrictTo(Integer, Int8 | Int16);
    let Other: Type = ~SmallInteger;
    if (containsType(Other, Int32) && !containsType(Other, Int8)) {
        return 42;
    }
    return 1;
}
```

集合值表达式沿用普通表达式优先级。支持交集 `&`、并集 `|`、补集 `~` 和差集 `-`。建议混用时写括号。内建集合包括 Any、Never、Numeric、Integer、Floating、Signed 和 Unsigned。Signed 与 Unsigned 只包含整数。普通整数运算保持原语义。

`containsType(S, T)` 在编译期检查具体类型 T 是否属于 S。具体类型用于左侧时表示单元素集合，别名按同一身份匹配。此查询不进行数值提升。右侧需要具体类型。布局、位宽和字段反射也要求具体类型，即使某个表达式在数学上只含一个元素，也不会自动从中提取类型。

Stage 0 用不可变节点共享操作数，Stage 1 将操作数保存在编译期对象表中。返回值不依赖已退出的函数栈帧。查询按需遍历并短路，有深度和计算量限制。文件级绑定的计算结果可以在同一模块的 where 中按名字引用。[计算与重载示例](../../examples/inference/computed/main.e) 展示了先计算再过滤的过程。

### 判空、包含及重载排序

`isEmptyType(S)` 检查集合是否为空。`isSubsetType(A, B)` 检查 A - B 是否为空。对内建的整数与浮点类型、集合中出现的每个具体身份以及一个代表其余非数值类型的样本逐个验证。所有未提到的非数值身份在内建运算下具有相同的成员关系。因此补集也能精确判定，无需列举未来可能声明的结构体。这个证明仅适用于内建集合表达式。任意布尔程序没有相同的保证。

普通调用先按既有转换成本和泛型优先级排序。对同分且共享单一直接类型变量的签名，只有某个集合严格包含于其余每个集合时才选它。存在无法比较的布尔条件、未知谓词或交叉关系时保留歧义。多变量签名可通过条件过滤，但不按谓词逻辑自动排序。

### 多变量条件

```swift
func widen(x: T, y: U) -> U
    where T in Integer, U in Integer && bitWidth(T) < bitWidth(U)
{
    return y;
}
```

先收集每个变量的证据并求解，再把绑定带入声明环境计算条件。条件可调用返回 Bool 的编译期函数。false 淘汰候选，非 Bool 报错。复合条件用于检查已求出的替换，当前不为任意谓词反向搜索类型。

## 编译期函数的参数推断

```swift
@comptime func count(T: Type, N: Int, xs: [T; N], ys: [T; N]) -> Int {
    return N;
}
```

对这个函数，`count([1, 2], [3, 4])` 与 `count(Int, 2, [1, 2], [3, 4])` 的绑定相同。
两个数组都提供元素类型和长度。相同变量的所有证据必须一致，无法确定的参数需要显式给出。
这里的 `T` 由实参确定为具体类型。直接传入的类型集合仍是一个完整的 `Type` 值。

首版支持无默认值的位置调用。两个前端共同覆盖单个前导 `Type`、可选的 `Int` 长度参数以及后续的 `T` 或 `[T; N]`。
自举前端在调用时检查这类编译期函数的函数体。

同名编译期函数可按上述参数模式重载，当前覆盖本地、返回普通值的函数。位置调用可以省略整个前缀或完整给出前缀。
对于带 `where` 或存在同名重载的调用，显式类型必须与实参提供的类型证据一致。例如 `word(Int8, 1)` 中，字面量默认提供 `Int`，不能先用 `Int` 通过约束检查，再按 `Int8` 执行。
显式长度同样参与筛选。签名中的 `[T; N]` 与 `[T; M]` 引用不同的长度参数时，按参数位置区分。若调用省略了长度，且两个候选只在长度参数的排列上不同，无法据此选出唯一候选。
匹配时先过滤参数个数、元素类型和重复长度变量不一致的候选，再优先选择固定数组模式数量更多的候选。例如 `bytes([1,2,3])` 优先匹配 `[T; N]`，`bytes(7)` 匹配 `T`。

`where` 会引入类型参数。下面两个签名都能接收 `Int`，第二个签名的候选集合更小，所以 `pick(3)` 返回 42。

```swift
@comptime func pick(x: T) -> Int where T in Integer { return 7; }
@comptime func pick(x: T) -> Int where T in Int { return 42; }
```

推断出元素类型后，先检查类型集合和附加条件，再对剩余候选排序。固定数组模式数相同时，沿用普通泛型的严格子集判断。只有能证明某个候选的类型集合严格包含于其他所有候选时才据此选中它。`bitWidth(T) == 32` 这样的附加条件可以筛选候选，不用于证明集合包含关系。

目前不根据长度变量之间的等式进一步排序。若两个数组长度相等，`([T; N], [T; N])` 和 `([T; A], [T; B])` 同时适用时报告歧义。长度不同时只保留后者。

同一文件内，`@comptime` 函数可以逐层转传形参，调用可以出现在局部变量初始化、条件分支和算术表达式中。例如 `@comptime func width(x: Int) -> Int { return bytes(x); }` 会在绑定 `x` 后调用 `bytes(T: Type, x: T)`。声明顺序不影响结果。普通运行时形参仍不能作为编译期实参读取。
C++ 前端让模板和编译期函数共用参数推断，模板在展开前将绑定转换为语法节点，函数直接使用类型身份和整数值。

## 目标语义

设 Ω 为所有具体类型身份的集合。类型表达式表示 Ω 的子集。具体类型 A 在集合运算中提升为单元素集合 {A}，保留名义身份。两个布局相同的结构体可以满足相同的成员约束，同时拥有不同的身份。Any 表示 Ω，Never 表示空集。Void 仍有自己的类型身份。这里不引入运行期装箱或无返回函数语义。

| 目标表达式 | 含义 | 目前的约束写法 |
|---|---|---|
| A & B | 交集 | AllOf(A, B) |
| A &#124; B | 并集 | AnyOf(A, B) |
| ~A | 相对 Ω 的补集 | Not(A) |
| A - B | 差集 | AllOf(A, Not(B)) |

集合包含与无损转换分别判断。例如 Int32 可转换为 Int64，两个单元素集合仍然不相交。Array 这样的类型构造器是从参数到类型的函数，和表示候选范围的集合有不同的作用。

### 推断与选择

1. 为每个变量建立候选域，初始为 Any。约束对完整的类型替换进行过滤。涉及多个变量的关系必须保留，例如宽度相等不能只靠两个独立的集合表示。
2. 传播参数、返回上下文和约束带来的限制，直到稳定。稳定后仍可能需要搜索。对同一变量保留全部原始输入，避免提前两两提升。Int32、UInt32、Float64 都能无损转换到 Float64，若前两个先合为 Int64 就会丢掉这个解。
3. 空域排除当前候选，唯一完整解可实例化。多个可行解沿用转换代价、默认类型和重载排名。并列且无法区分时报告歧义。过滤阶段不执行落选函数的函数体。
4. 可判定片段中可用 A - B 为空证明 A 包含于 B。任意编译期谓词只要求能对给定候选求值。无法证明为空、等价或包含时保留未知状态，不据此淘汰候选或提升排名。一次成功的谓词求值也不能自动提供泛型体所需的运算符实现。

### 函数生成与捕获

[生成器示例](../../examples/inference/factories/main.e) 在同一文件中创建两个使用不同位宽的函数。

```swift
@comptime func makeKeep(S: Type, bits: Int) -> Function {
    func keep(x: T) -> T
        where T in S && bitWidth(T) >= bits
    { return x; }
    return keep;
}
```

文件级 `let keepWide = makeKeep(Integer, 32);` 生成一份新的函数声明。生成器接收位置参数，函数体由一个嵌套函数和返回该函数的语句组成。每次展开生成独立的捕获常量，按形参类型检查实参，并在命名空间绑定前分配独立函数身份。嵌套函数的参数遮蔽同名捕获。调用方的同名局部变量不会改变生成时的环境。这种声明生成形式不提供运行期闭包或任意控制流的工厂解释器。

### 验收与边界

- 同一文件的集合值、普通具体类型及编译期谓词都可参与筛选。直接重复的交集或并集操作数可按幂等律约简。旧式 AllOf 中的重复项继续报告原有诊断。
- 对多个有类型的直接实参保留去重后的原始下界。回归用例覆盖 Int、UInt32 和 Float 的排列。字面量、回调和嵌套结构继续使用原有的上下文推断规则。
- 两套前端共用 `test/bootstrap/CheckComptime.cmake` 与 `test/bootstrap/CheckRuleEval.cmake` 的正反例。约束求解和编译期求值均有限额，超出限额时应报告错误。

## 相关语言的取舍

| 参考 | 对 Elite 的启发 |
|---|---|
| [TypeScript 条件类型](https://www.typescriptlang.org/docs/handbook/2/conditional-types.html) | 分布式过滤和 never。其类型主要描述值，unknown 更接近顶类型。 |
| [Julia 类型](https://docs.julialang.org/en/v1/manual/types/) 与 [方法](https://docs.julialang.org/en/v1/manual/methods/) | 类型对象、where 绑定和按适用范围选择方法。Julia 的 where 绑定类型变量及其界限。 |
| [Zig comptime](https://ziglang.org/documentation/master/#comptime) | 用普通函数接收和返回编译期类型，解释函数生成与特化。 |
| [C++ Concepts](https://en.cppreference.com/w/cpp/language/constraints.html) | 把满足性与约束排序分开，限制可用于排序的证明规则。 |
| [Crystal 泛型](https://crystal-lang.org/reference/latest/syntax_and_semantics/generics.html) | 函数签名末尾绑定自由类型变量。 |
| [CDuce](https://www.cduce.org/) | 用交、并、补和空集判定研究语义子类型。Elite 此处的全集由具体类型身份构成。 |
| [D 模板约束](https://dlang.org/spec/template.html) | 编译期条件过滤候选。Nim 的 concepts 和 Raku 的 subset 也提供了谓词式约束的对照。 |
