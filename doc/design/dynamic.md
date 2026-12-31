# 讨论 02　动态语言特性、语言自建模与一等对象

[专题目录](README.md) · [总稿第 2 章](../Elite-design.md#elite-2) · D01、D02

**阅读路线**　02.1–02.6 保留问题推导、候选核心和论文对照。完整模型从 [02.7 语言结构](#model) 开始，依次讨论[一等对象](#computation)、[行为语义](#semantics)、[编译环境](#integration)、[反射自身的生成器](#self-example)和[验证边界](#validation)。[02.13 领域对象](#domain-objects)用 Verilog 检查这套模型能否扩展到不同的计算系统。

**状态**　已确定的方向是使用 Elite 描述自身、统一函数定义、允许普通值、类型、语法和函数参与计算。后文的数据结构、求值顺序、版本策略与领域扩展接口均为候选，代码为设计示意。

## 核心思想　代码即数据，Elite 用自身为自身建模

Elite 用自己的类型和数据结构描述语言中的概念，用自己的函数表达对这些结构的操作。具体程序中的声明、表达式及其相互关系，都是这一模型中的数据。

以调用表达式为例。语言模型描述一次调用有哪些组成部分。程序中的 `draw(mesh)` 是一个具体实例。完成名称解析后，普通 Elite 函数可以查询这次调用绑定到哪个声明，区分同名的其他函数，再只改写指向目标声明的调用。编译期间执行这样的函数，便能改变正在编译的程序。

这个原则也适用于描述语言模型的代码。例如，用来描述“函数声明”的 Elite 类型，本身也是一条可以通过同一模型考察的类型声明。下文用有限的声明图和分阶段构建说明一种可能的实现。

## 02.1　同一个函数可以在编译时和运行时执行

**设计原则**　Elite 只有一种函数。所谓“编译时函数”，描述的是一次调用发生在编译期间。函数作者只需编写一份定义，同一个函数也能在运行时调用。

编译期间，程序能够把正在编译的代码作为操作对象。它可以通过反射取得高层程序结构，查询其中的声明及相互关系，再依据查询结果修改代码。例如，找出某个接口的调用位置并改写这些调用，这段操作逻辑本身也由普通 Elite 函数表达。

本轮先确定函数模型。如何触发编译时调用、能观察和修改哪些代码、修改何时生效，留待后续讨论。

<a id="bootstrap"></a>

## 02.2　描述 Elite 的第一份模型从哪里来？

**问题**　假如所有结构体的声明都用 Elite 的 StructDecl 描述，谁来描述 StructDecl 自己？假如访问这些声明的函数也是 Elite 函数，谁来执行第一次访问？

### 同一版本中的自描述

先把例子缩小到只描述结构体的名字和字段名字。下面用字符串与列表作为已知基础，暂不处理它们自己的定义。

```elite
struct StructDecl {
    name: String
    fields: List<String>
}
struct Point {
    x: int32
    y: int32
}
```

把两条声明都交给同一个反射操作，预期得到下面两条记录。表中的编号是引用，最后一列由存储模型维护，不是源代码里新增的字段。

| 记录编号 | name | fields | 描述这条记录所用的结构体声明 |
|---|---|---|---|
| 0 | StructDecl | [name, fields] | 0 |
| 1 | Point | [x, y] | 0 |

普通记录和描述自身的记录具有相同形状。问“记录 0 的结构由谁描述”时，沿引用回到记录 0。模型只有两条记录。若要求每条记录按值内嵌另一份完整描述，构造就无法结束。若采用引用，遍历器仍需识别已访问的节点。

这里有一个容易混淆的区别。源代码中的 StructDecl 是类型声明，表中第 0 条是描述该声明的数据。二者在模型中可以有紧密联系，但不能由这张表推出类型系统允许任意类型以自身为类型。将来如果 Elite 允许在类型层执行无限制的自应用，需要独立研究其一致性与类型检查的终止条件。

### 第一次读取依赖什么？

表中的 0 解决了引用指向谁，却没有解释怎样读出 0。若读取 fields 需要先查 StructDecl 的字段偏移，而查询偏移又需要先读取 fields，就形成了没有起点的计算。一个可行的实现必须有某种已知的读法。

一种候选是把模型的基础表示收缩到有编号的记录、槽位、基础值和引用。引导程序能按位置读取记录，先为所有声明分配身份，再填充引用，最后验证记录是否符合声明。建成后，常规代码可以按字段名查询。用位置读取第 0 条记录的引导规则可以在 Elite 中再次描述，但第一次执行仍由已有实现负责。若还要求从源码重建模型，引导程序还需理解一小段声明语法，或能执行读取这段源码的程序。

这个模型表达了结构。字段重名是否合法、名称如何绑定、函数调用怎样求值，还需要规则及其执行者。把这些规则写成 Elite 函数后，函数体也能被反射，但函数体的记录本身不会完成首次求值。

### 跨版本的自举

假设第 2 版把 fields 从名字列表改为字段记录列表，并为每个字段增加类型。旧包中只有字段名，靠修改模型定义无法恢复已丢失的字段类型。可重新读取源码、使用额外元数据，或明确保留未知状态。描述格式演进和编译器版本演进由此成为相关但可分离的两个问题。

| 起点 | 优势 | 要保留的依赖 |
|---|---|---|
| 上一个可用编译器 | 快速沿用已有工具链 | 旧编译器可运行，新源码可被它接受，或有过渡步骤 |
| 稳定的小型解释器 | 可从固定起点直接重建多个版本 | 一套可实现的基础语义，以及可用该子集表达的引导代码 |
| 预构建的模型与执行包 | 启动快，可直接载入循环引用 | 已知编码、载入器和执行器，另需说明怎样重建该包 |

建议把重建目标写成实验。移走历代完整 Elite 编译器，只保留明确列出的引导实现和当前源码。重建模型后，让 Elite 自己查询 Point 和 StructDecl，验证第 0 条记录的身份、字段和引用，再由新实现重新读取同一份声明。两次结构和行为一致是有用的检验，不能单凭这一点证明规则正确。

### 留待讨论

在不暴露完整语言模型之前，最小引导实现应当已经理解结构体与函数，还是只理解更小的记录、引用及求值操作？前一种方案方便复用现有编译器，后一种方案让更多语言规则能用 Elite 自己表达，但增加了从基础操作建立抽象的工作。此处尚未选定表示或引导路线。

<a id="growth"></a>

## 02.3　从小型类 C 核心逐步扩展语言

**本轮方向**　先用一个小型、类似 C 的核心语言实现第一批语言扩展，再允许后续扩展直接使用已经建立的能力。这里的“上一层”可以来自同一版本中先构建的库。无需为每增加一种能力就发布一代编译器。类 C 描述的是起点的表达能力，具体语法、内建类型和引导程序的边界仍待讨论。

### 例子：第一条 syntax 声明从哪里来？

假设最初已有简单记录、函数、条件、循环和访问输入字符的能力。引导程序能运行一段核心代码，并接收它构造的文法。下面各步骤是一条候选构建路径，代码仅为示意。

1. **用记录和函数构造规则。** 在没有 syntax 写法时，用核心语言实现规则表、序列、选择和重复匹配。先有能工作的构造函数，才能解释一条声明。
2. **给已有操作增加表示法。** 用第一步的函数写一个只认识简单 syntax 声明的读取器。它读到声明后，构造与手写函数相同的规则。这个读取器的第一份实现不依赖自己正在定义的记法。
3. **用新记法定义进一步的扩展。** 先用简单 syntax 描述带参数的规则声明，再配合普通函数实现参数绑定与实例化。此后可以定义并复用逗号列表，编写新语法时无需直接操作底层记录。
4. **回到语言自身。** 用参数化规则描述函数形参、调用实参，乃至 syntax 声明自己的参数表。新读取器可重新读取自身定义。若要移除早期实现，必须另有可再生的引导路径。

以“一个或多个实参”为例，同一条规则在三个阶段可以分别写成：

```elite
// 只有构造函数时
define("Args", seq(expr, repeat(seq(token(","), expr))))

// 已有基础语法声明时
syntax Args = Expr ("," Expr)*

// 已有参数化规则时
syntax Args = List<Expr, ",">
```

比较三种写法时，应当固定输入和结果约定。若 List 自动接受空列表或尾逗号，就已经改变了文法。候选实验要求三者对单参数、多参数、空列表和尾逗号的判断一致，并对成功输入返回相同顺序的参数节点。

### 引导顺序与最终模型

第一份读取器必须先可用，之后才能用 syntax 重写它。这一构建顺序并不禁止最终模型包含循环引用。也不要求全部语言特性排成一条链。不同扩展可以共享同一层基础能力并独立构建。需要检测的是“构建 A 必须先执行 B，而构建 B 又必须先执行 A”且没有已有实现可用的依赖环。

关键取舍在于第一步由谁完成。可以让引导程序内建注册文法的接口，也可以让核心语言写出的第一个程序直接读取下一层源码，生成核心语言已经能处理的表示。前者便于复用同一编译环境，后者对初始编译器要求更少，但必须额外维护跨层的来源映射和诊断。

<a id="minimal-core"></a>

## 02.4　最小语言核心以什么为基本单位？

**讨论起点**　02.3 选择类 C 的能力作为引导起点。这里重新考察它的内部构造。Lisp 家族常用表达式组织计算，C 则同时使用表达式、语句和函数定义。Elite 能否保留直接操作内存、控制执行顺序的能力，同时让生成代码的程序只需处理少数几种结构？以下方案均待验证。

### “最小”的三种度量

- **描述计算所需的原语。** 无类型 λ 演算只有变量、抽象和应用。用函数编码数据和控制流可以研究表达能力，却没有规定机器整数、内存布局和外部调用的代价。
- **第一次构建所需的实现。** 衡量从零读入、检查、执行第一批 Elite 程序需要多少机制。增加一个条件原语，可能省去第一版实现对延迟计算的通用支持。
- **所有扩展都要遵守的语义。** 衡量两个互不认识的库需要共享多少约定才能安全组合。首次引导可以暂时没有资源清理。正式编译时，库生成的退出路径仍须满足[清理约定](core.md)。

这三个指标可能给出不同答案。还应把源码写法和内部表示分开。Lisp 的列表可以统一表示多种形式，求值器仍须区分绑定、条件、引用和普通调用。C 的表达式本身也能产生副作用和选择求值路径。

### 先尝试用普通函数定义短路与

沿用 02.3 的读取器。要识别逗号，必须先检查位置有效。假定条件按需选择分支，普通函数的实参在进入函数体前求值。下列三种写法均为示意。

```elite
// 希望交给库定义的写法
i < n && read(input, i) == ','

// 表达式核心
if i < n then read(input, i) == ',' else false

// 语句核心
bool result = false
if (i < n) {
    result = read(input, i) == ','
}
```

若直接改写为 and(i < n, read(input, i) == ',')，当 i 等于 n 时，越界读取发生在 and 有机会判断之前。即使内联函数体，语言规定的实参求值行为也不能随优化开关变化。

这里有三条可行路径。

1. 核心提供条件表达式。库在编译期间接收两个操作数的代码，构造条件节点。结果可以直接嵌入另一个表达式，检查器须明确两个分支如何确定结果类型。
2. 核心提供分支语句。库生成临时绑定和赋值。若短路表达式位于循环条件内，临时量的计算也必须留在每次条件检查的位置。生成器还要避免名称捕获。
3. 把右操作数包装成零参数函数。普通函数 and 可以决定是否调用它。若右侧引用局部变量，就要处理环境捕获。最初的引导语言是否值得为此提供闭包，取决于其他基础库的需求。

第一条路径尤其能说明 02.1 的原则。构造条件节点的函数在被调用之前，两个参数也已求值，得到的是代码对象。调用生成的程序时，才根据条件决定是否读取字符。函数定义可以统一，处理一段代码与执行这段代码仍有不同的可观察结果。

### 用循环检验上述选择

继续把读取器扩展到跳过任意长度的连续空格。表达式核心可以用尾递归传递下一个位置。若要求额外栈空间有固定上界，就需要保证相应尾调用复用栈帧，或在生成阶段把递归转换成循环。语句核心可以直接更新位置并跳回条件检查处。两者都要规定读取发生的顺序。

**候选方案**　先试带显式顺序和状态操作的表达式核心。块依次执行各项并返回末项的值，无有用结果时返回单位值。条件只执行选中分支。另行比较内建循环、受限的局部回跳和保证尾调用三种实现。表达式可以有副作用，返回单位值也不代表纯。永不正常返回的路径不能当作产生单位值后继续执行。首版是否需要一等函数、闭包或任意跳转仍然开放。

**判别实验，尚未实施**　在编译期和运行时分别运行同一个读取器。输入为空时读取次数应为零，首字符为非空格时只读一次且位置不变，全为空格时返回末尾位置且不读越界。逐步增加输入长度，记录最大栈深、生成的临时绑定数，以及读取器需要引导程序直接支持的操作。再用带提前退出的 defer 检查两种表示如何保留清理语义。

### 对照阅读

- [SICP §4.1.1](https://sicp.sourceacademy.org/chapters/4.1.1.html) 的在线 JavaScript 改编版可与原书 Scheme 版对读，观察求值器怎样分别处理条件、顺序和应用。
- [R7RS Small](https://standards.scheme.org/corrected-r7rs/r7rs.html) §3.5、§4.1、§4.2.1。对照适当尾递归、基本表达式与派生条件形式，检查把循环和短路写成库需要哪些语言保证。
- [C11 委员会草案 N1570](https://www.open-std.org/jtc1/sc22/wg14/www/docs/n1570.pdf) §6.5.13、§6.5.15、§6.8。比较逻辑与、条件运算符和语句的执行规则。

<a id="first-class"></a>

## 02.5　编译期间，哪些语言元素是一等对象？

**本轮方向**　普通数据、类型、语法构造和函数都应当能参与编译期计算。上一节问“用哪些操作表达计算”，这一节问“这些操作可以作用于什么”。即使首次引导只认识记录和过程，完整的 Elite 仍可以在此基础上建立更丰富的对象模型。

### 如何判断一个对象是否是一等的

如果编译器只允许在特定位置写一个类型条件式，类型就已经有一定的可计算性。再要求它能作为普通参数传递、绑定到局部名字、存入合适的数据结构、从函数返回，并由另一个独立编写的函数继续使用，才得到这里所说的一等性。测试时尤其应检查中间结果能否脱离最初的生成器。

| 对象 | 函数可以做什么 | 后续程序怎样使用结果 |
|---|---|---|
| 普通值 | 统计枚举项、计算位宽、求常量 | 作为长度、边界或另一次计算的参数 |
| 类型 | 匹配输入类型，检查约束，选择或构造类型 | 声明字段、构造签名、继续做类型变换 |
| 语法 | 构造、匹配、拼接带来源信息的语法结构 | 作为子树继续生成，或送入相应的绑定与检查阶段 |
| 函数 | 选择已有实现、捕获参数形成闭包、按类型生成实现 | 直接调用、传给高阶函数，或在满足目标约束后用作目标程序的函数 |

在编译期的求值器看来，后三类也都是值。这里按使用方式分类，无需四套函数声明规则。能持有一个函数也不自动授予读取其私有实现的权限。

### 一个贯穿例子　从枚举生成通信协议的编码器

设协议规定枚举的显式非负编号按原值传输，选用能容纳全部编号的最窄无符号整数。仅支持至 uint32。下列为候选伪代码，假定 E 在形成具体函数签名时已知。

```elite
enum Event { Open = 1, Close = 2, Reset = 300 }

func wireType(E: Type) -> Type {
    require isEnum(E) && count(members(E)) > 0
    let ids = map(members(E), m => m.number)
    require min(ids) >= 0
    let n = max(ids)
    if n <= 255 { return uint8 }
    if n <= 65535 { return uint16 }
    require n <= 4294967295
    return uint32
}

func encoder(E: Type) -> Fn(E, wireType(E)) {
    let U = wireType(E)
    return (x: E) => convert<U>(number(x))
}

let T = wireType(Event)
let encode = encoder(Event)
let sample = encode(Event.Reset)
let body = Call(ref(encode), [ref(eventParameter)])
```

1. **值**。最大编号为 300。若误用枚举项数 3，生成的编码器会截断 Reset。
2. **类型**。T 可直接用作字段类型，也可传给另一个函数构造数组类型。只返回字符串 “uint16” 还需要重新解析和查找名字。
3. **函数**。encode 的具体签名为 Event → uint16。已知样本可在编译时验证，sample 应为 300。若要处理设备将来发来的事件，只需在编译时确定编码器，实际参数可以留到运行时。
4. **语法**。假定 encode 已绑定到目标可引用的实现，eventParameter 是待生成函数的形参绑定。body 描述一次调用，构造时无须取得事件值。可以先把 body 交给另一个库包装日志，再放入函数体检查。引用应保留绑定身份，避免使用处恰好有一个同名的 encode。

此例让输入类型参与返回签名。可先限制 E 必须在形成签名时已知，实例化后交给普通类型检查器。若 E 到运行时才确定，就需要另行表示具有未知具体签名的函数，例如连同类型证据一起封装。任意类型计算如何终止、何时求值及如何比较结果仍待讨论。

### 两组容易混淆的操作

**生成语法与生成文法。** 上例的 Call 产生一棵语法树。[02.3](#growth) 的 List 产生一条可匹配许多输入的文法规则。两者都可以由函数返回。规则可作为数据组合，安装到某个根语言的作用域时才涉及[专题 01](syntax.md)的冲突检查。构造一条规则不应暗中改变正在读取的文件。

**返回函数与返回函数的描述。** 返回 lambda 的结果可以调用。返回 lambda 的语法树，可以先改写参数、插入检查或生成多个版本，再经绑定和类型检查形成可调用实现。模板描述的是哪些参数先确定，闭包描述的是函数携带了哪些环境。两者可以同时出现。若捕获的是编译器中的临时语法树引用，闭包可以在本次编译中使用，直接复制宿主地址到目标程序则无效。

### 一等性是否要求扩充核心？

候选判据是考察库构造的结果在哪里重新进入语言。记录可以描述 uint16，却仍需某种约定使类型检查器接受该结果作为字段类型。这个约定也可以由 Elite 编写的类型检查库实现。引导核心只需足以实现第一版消费者。后续可用同一判据评估声明、模块、约束和诊断是否需要独立的一等接口。

**待验证**　用同一个适配器接收两个独立库提供的编码器生成函数。分别测试最大编号 255、256、负编号和运行时未知的事件值。检查跨库传递后能否保留签名、拒绝不合法类型、避免名称捕获，并且无需为了生成调用而提前执行它。以上示例尚未实现。

**对照阅读**　[Zig 语言参考的 comptime](https://ziglang.org/documentation/master/#comptime) 讨论类型作为参数与返回值。[Racket Syntax Objects](https://docs.racket-lang.org/reference/stxops.html) 展示语法对象携带的上下文。[Scala 3 的宏](https://docs.scala-lang.org/scala3/reference/metaprogramming/macros.html) 可用于比较带类型的代码与实际值之间的转换。

<a id="prior-art"></a>

## 02.6　相关研究如何让计算结果重新参与编译？

**研究问题**　对照 02.5 的编码器，库作者能否计算出一个类型，用它构造函数签名，生成引用该函数的代码，再让其他库继续加工？检索时分别考察 first-class types、staged compilation、typed metaprogramming、elaborator reflection 和 partial evaluation。以下核对了六篇论文的相关段落和四份语言文档，未运行各系统。这是围绕机制的选读，不能据此断言某种组合从未出现。

### 最直接的先例　Terra 把类型、变量、表达式和函数交给生成程序

DeVito 等，[Terra: A Multi-Stage Language for High-Performance Computing](https://terralang.org/pldi071-devito.pdf)，PLDI 2013，§2。论文明确把 Terra 函数、类型、变量和表达式列为 Lua 的一等值。这里的变量指代表目标变量的对象。持有这个对象时，目标程序甚至还没有开始运行。

论文的 Image 例子尤其值得复现。以下按原例删去方法和分配细节。

```lua
function Image(PixelType)
    struct ImageImpl {
        data : &PixelType,
        N : int
    }
    terra ImageImpl:get(x : int, y : int) : PixelType
        return self.data[x*self.N + y]
    end
    return ImageImpl
end
GreyscaleImage = Image(float)
```

Lua 函数接收像素类型，构造记录，把 get 挂到方法表上，再交回类型。后面的 Terra 函数可以直接在参数声明中使用 GreyscaleImage。论文还把方法定义展开成对方法表的赋值。这正好连接了泛型和批量增加成员方法两个需求。若移植到 Elite，还需要确定谁能修改方法表、两个库同时提供 get 时如何解析，以及重复执行 Image(float) 是否产生相同的类型身份。

Terra 用 Lua 执行生成逻辑，用 Terra 表达底层计算。Elite 希望同一份函数定义能在两个阶段调用。可借鉴的是目标实体如何成为普通参数。两种语言天然区分的执行阶段，在 Elite 中仍须有可观察的规则。

### 单语言路径　从类型描述返回真正的类型，从声明数据得到可调用的定义

**Zig 0.14.1**。[语言参考](https://ziglang.org/documentation/0.14.1/) 中的 ListTemplateFunction、@typeInfo、@Type 和 Functions 提供了三个不同层次的对照。接收 type 并返回 type 的函数可以构造容器。@typeInfo 取得类型描述，@Type 从受支持的合法描述构造类型。函数体与运行时函数指针又有不同的阶段限制。这支持把“可作为编译期值使用”和“有目标平台运行时表示”分开讨论。类型反射本身也没有给出任意源码的改写接口。

**Agda**。[Reflection 文档](https://agda.readthedocs.io/en/latest/language/reflection.html) 的 mkId 示例先用 quoteTC 取得多态恒等函数的类型表示，再用 declareDef 引入签名，用 defineFun 提交子句。unquoteDecl 把新名字带入作用域。若签名已在源码中给出，可以用 unquoteDef 仅生成实现。这为 Elite 提供了一个很具体的取舍。要求生成器一次交出完整函数较简单，允许先公布签名再生成实现则便于相互递归，也要求处理定义缺失和失败回滚。普通闭包无需注册全局名字。

**Lean 4**。de Moura 与 Ullrich，[The Lean 4 Theorem Prover and Programming Language](https://lean-lang.org/papers/lean4.pdf)，CADE 2021。重点读卫生宏与 elaborator 的讨论。宏可在语法层工作，进一步的扩展可以借助 Lean 自身实现的精化过程，在环境和期望类型下解释表达式。两处都能执行用户代码，但可用信息不同。以重载的 encode 为例，语法层可以保留名字和来源，判断它指向哪一个实现可能要等参数类型已知。逻辑内核验证证明项的保证不能直接推广为原生程序的内存安全保证。

### 类型可以计算时，如何约束生成的代码？

**Kovács**，[Staged Compilation with Two-Level Type Theory](https://arxiv.org/abs/2209.09729)，ICFP 2022，[DOI](https://doi.org/10.1145/3547641)。先读 §2 和列表 map 示例。论文让生成阶段既能操作目标项，也能操作目标类型，并为其形式系统给出分阶段求值算法与正确性证明。对 Elite 最直接的启示是区分生成器使用的类型和能放进目标程序签名的类型。即使两者在源码中都写成 Type，也应解释为何 uint16 可以成为设备字段，而编译器的一次性查询句柄不能直接进入设备布局。论文的证明限于文中的演算，未覆盖 Elite 的任意外部调用和指针操作。

**Kiselyov**，[The Design and Implementation of BER MetaOCaml](https://okmij.org/ftp/meta-programming/ber-design.pdf)，FLOPS 2014，§2.1。带类型的代码值可由普通函数组合。但若生成器能更新外部状态，它可以把引用局部变量的代码塞进外层容器，离开绑定范围后再拿出来。BER MetaOCaml 在生成期间动态检测这类作用域逃逸。对照 [Scala 3 宏文档](https://docs.scala-lang.org/scala3/reference/metaprogramming/macros.html) 的 Expr[T]、Type[T] 和 Quotes。一个表达式将产生什么类型的值，以及它在哪个环境中可以合法使用，是两个不同的问题。

### 谁来产生专用函数？

**Leißa 等**，[AnyDSL: A Partial Evaluation Framework for Programming High-Performance Libraries](https://compilers.cs.uni-saarland.de/papers/anydsl.pdf)，OOPSLA 2018，§4。库可以写高阶算法，用过滤条件控制部分求值器何时特化。论文研究图像处理、光线追踪和序列比对。若像素类型和滤波半径已知，图像数据未知，库作者可尝试让专用循环从通用算法中产生。代价是必须解释哪些调用会被特化，并测量代码体积和编译成本。函数可以返回函数，并不保证编译器会为它生成独立机器码。

**Julia**。[Generated functions](https://docs.julialang.org/en/v1/manual/metaprogramming/#Generated-functions) 给出另一条路线。生成器看到参数类型，返回表达式供编译器形成特定方法的实现。实参的运行时值留给生成的代码。生成过程不能依赖可变全局状态，也不能假定执行次数。若同为 int 的两个半径只在运行时有不同数值，仅靠参数类型不能按半径分别展开循环。它与 AnyDSL 的差异在于生成器可见什么，以及谁负责构造剩余程序。

### 类型检查本身能否由库提供？

Chang、Knauth 与 Greenman，[Type Systems as Macros](https://www.ccs.neu.edu/home/stchang/pubs/ckg-popl2017.pdf)，POPL 2017。Turnstile 在 Racket 宏展开中组合类型判断与向目标语言的翻译。它允许库作者描述一条领域规则怎样检查输入、得到结果类型、产生下层程序。结合[专题 01](syntax.md)，两个语法模块即使已能无歧义解析，也还需要约定各自接受什么类型、产生什么语义。局部规则可以复用，任意两套规则能否安全组合仍需单独论证。

### 对 Elite 的候选判据与下一步实验

建议沿用同一个 Event 编码器，对照三种函数生成路径。以下是实验设计，未取得实测结果。

| 路径 | 库交出的结果 | 应观察什么 |
|---|---|---|
| 普通高阶函数 | 捕获类型或配置的可调用值 | 不申请全局符号，能否编译期直接验证 Reset 的编码 |
| 显式代码生成 | 带绑定的函数体或声明 | 另一库能否插入日志，能否拒绝逃逸的形参引用并定位生成位置 |
| 部分求值 | 通用算法及已知参数 | 与前两种实现的结果是否一致，生成了多少专用版本，构建时间与目标体积怎样变化 |

由此给 02.5 增加一个评审问题。对每种一等对象分别说明它如何构造、能被谁观察、在哪一步取得语言效力、何时失效。例如构造函数语法、注册函数声明、立即调用一个闭包是三个可独立发生的动作。是否把这些动作统一成一种表面写法，仍是开放问题。

<a id="model"></a>

## 02.7　用 Elite 建立 Elite 的语言模型

设库作者要给任意记录生成一个读取指定字段的函数。他希望同一份生成器既能处理用户的 `Point.x`，又能处理编译器自己的 `CallSyntax.args`。进一步，他要查出哪些函数使用了这个生成器，把其中一个调用替换为新实现，并知道哪些检查必须重做。如果编译器只能输出一棵供浏览的树，这三件事中只能完成一部分。

本节到 02.12 给出一套候选模型。这里以四种可检验的能力界定自建模的范围。

1. **描述结构。** 在 Elite 中定义表示文法、程序、类型与编译环境的数据类型。定义这些类型的源码也进入模型。
2. **描述行为。** 在 Elite 中编写解释、检查和变换这些对象的函数。它们的签名、函数体和依赖同样可以查询。
3. **使用结果。** 计算出的类型可占据类型位置，生成的函数能参与调用，构造的规则能加入选定文法。每个入口说明检查条件。
4. **重建与核对。** 用已有执行器运行上述定义，再让所得实现重新读取这些定义。对成功和失败样例比较两次结果。这个要求比“能打印自己的源码”更强，也有别于要求第一条机器指令由自身产生。

以下伪代码采用记录、带标签联合、模式匹配和参数化类型来缩短描述。`Ref<T>` 是带身份的引用，`List<T>` 是有序序列，`?` 在类型后表示可缺省，在调用后表示传播失败。它们可以由前层库提供。字段列表给出本次推演需要的最低信息，打印格式、内存排布及最终 Elite 语法仍待讨论。

### 02.7.1　同一段程序需要哪些视图？

以 `let z = f(x)` 为例。每一行都给程序添加一种新的关系。保留这些关系才能从编译结果回到原程序。

| 所回答的问题 | 对象或关系 | 不能丢掉的信息 |
|---|---|---|
| 用户写了什么 | Source、Token、Syntax | 文件版本、原文区间、注释、错误节点 |
| 为什么读成调用 | Grammar、Rule、Category | 根语言、选中的规则、扩展作用域 |
| f 指向谁 | Scope、Decl、Binding | 名字出现位置、候选集、选中的声明 |
| 这次调用是否合法 | Signature、Type、Constraint | 实参对应关系、推导替换、转换和未满足的条件 |
| 执行会发生什么 | Term、Place、Effect | 值与存储位置、读写、移动、失败和退出 |
| 何时、在哪里执行 | Invocation、Target | 可用输入、执行环境、目标布局及权限 |
| 谁生成了这次调用 | Origin、Dependency | 生成器、原调用点、所读事实及其版本 |
| 最终留下了什么 | IR、Artifact、Export | 实现、符号、ABI、保留的反射信息 |

一个源节点可以展开为多个调用，多个源节点也可以合成一个操作。因此来源是多对多关系。不能用一个源码偏移同时充当绑定身份、生成来源和机器码位置。

### 02.7.2　描述模型本身的记录

```elite
struct Module {
    id: ModuleId
    imports: List<Import>
    roots: List<Ref<Decl>>
    exports: List<Export>
}

struct Decl {
    owner: ModuleId
    name: Name
    visibility: Access
    form: DeclForm
    origin: Origin
}

type DeclForm =
    Record(List<Ref<Field>>) | Function(Ref<FunctionDef>)
  | Alias(TypeExpr) | Constant(Syntax) | GrammarRule(Ref<Rule>)
  | Extension(SchemaId, Payload)

struct Field {
    name: Name
    annotation: TypeExpr
    access: Access
}

struct CallSyntax {
    callee: Syntax
    args: List<Syntax>
    origin: Origin
}
```

设模型模块名为 `Model`。读入上面这段源码后，取其中几条记录，省略可见性和来源。编号只在本次快照内有效。

| 编号 | 声明名 | form 中的内容 |
|---|---|---|
| d1 | Model.Decl | Record([owner, name, visibility, form, origin] 对应的五个字段引用) |
| d2 | Model.Field | Record([name, annotation, access] 对应的三个字段引用) |
| d3 | Model.CallSyntax | Record([callee, args, origin] 对应的三个字段引用) |
| d4 | Model.DeclForm | 联合类型的描述，由该类型构造器的扩展提供 |

沿 d1 的 form 字段找到其类型表达式，解析到 d4。沿 d4 的 Record 分支找到 Field 的声明 d2。d2 本身也由 Decl 记录描述。有限个节点就能形成循环。以下三条查询检验这种自描述是否真实可用。

```elite
let d = declarationOf(Model.Decl)
assert typeOf(read(d)) == Model.Decl
assert fieldType(d, "form") == Model.DeclForm
assert declarationOf(typeOf(read(d))) == d
```

第一条询问描述对象的类型，第二条询问它所描述的字段，第三条回到起始声明。它们没有假定 `Type : Type`。同理，`declarationOf(Model.CallSyntax)` 返回记录声明，`parse("f(x)")` 产生该记录描述的实例，两者不能互换。

### 02.7.3　语法可以描述自己的读取规则

```elite
struct Rule {
    result: Category
    pattern: Pattern
    build: Fn(Match, Origin) -> Syntax
}

type Pattern =
    Token(Text) | RefCategory(Category) | Seq(List<Pattern>)
  | Choice(List<Pattern>) | Repeat(Pattern) | Optional(Pattern)
```

以调用的后缀部分为例，先在已有基础上定义非空参数表，再允许整个参数表缺省。`build` 将前面已读出的被调用者与后缀合并。这里沿用 [01 的根语法与结构协议](syntax.md)，Call 说明结构，具体的 Expr 类别仍由根语言拥有。

```elite
syntax Args       = Expr ("," Expr)*
syntax CallSuffix = "(" Args? ")"
syntax SyntaxDecl = "syntax" Name "=" PatternExpr
```

第三行只描述声明的骨架。为使它能够读回前两行，PatternExpr 至少要有名称引用、字符串字面量、分组、连接、重复和可选形式的规则。第一版用 02.3 的构造函数建立这些规则。随后用声明写出等价规则，解析所得的 SyntaxDecl 经名称解析和检查产生 Rule。用新规则重新读取三行，比较类别引用、模式结构与空参数行为。若只比较打印文本，无法发现同名 Expr 已转向另一根语言。

一个 Rule 可以在局部列表中构造、排序、组合和分析。只有把规则集交给某个作用域的文法构建函数，后续读取才会改变。候选约定让构建中的文法无法追溯性地改变已经读过的自身定义。要求全文件生效的扩展可以通过预扫描导入区另建快照，代价是必须限制导入区的语法依赖。

<a id="computation"></a>

## 02.8　一等对象的表示与计算规则

### 02.8.1　值、类型、函数与代码怎样共用一个求值器？

```elite
struct TypeDesc {
    identity: Identity
    shape: Shape
    constraints: List<Constraint>
}

type Shape =
    Scalar(ScalarKind) | Pointer(Type, Access) | Array(Type, Length)
  | Record(List<FieldDesc>) | Enum(List<Case>) | Union(List<Variant>)
  | Callable(Signature) | Opaque(Interface) | Extended(SchemaId, Payload)

struct Signature {
    parameters: List<Parameter>
    result: TypeExpr
    effects: EffectSet
    requires: List<Constraint>
}

struct FunctionDef {
    signature: Signature
    body: SourceBody | CheckedBody | ExternalSymbol | PrimitiveId
}

struct Closure {
    implementation: Ref<FunctionDef>
    captures: List<BindingValue>
}

type Value =
    ScalarValue(Bits, Type) | Aggregate(Type, List<Value>)
  | Address(Place) | CallableValue(Closure)
  | TypeValue(Type) | SyntaxValue(Syntax) | RuleValue(Ref<Rule>)
  | ModelRef(SchemaId, EntityId)
```

Value 是描述求值结果的语义模型。目标程序可以直接用机器整数和静态调用。只有需要通用解释、反射或动态传递时才需要相应的标签和元数据。把 TypeValue 加入解释器的值域，不能据此要求裸机程序携带编译器。

`TypeExpr` 是写在类型位置的待求值程序，例如 `wireType(E)`。`TypeDesc` 是一种可以检查和编辑的描述。`Type` 是在指定环境中可被类型检查器接受的类型身份。三者之间有方向明确的操作。

```elite
resolveType(TypeExpr, Env)                 -> Result<Type>
describe(Type, View)                       -> Result<TypeDesc>
construct(TypeDesc, Context)               -> Result<Type>
layoutOf(Type, Target, Parameters)         -> Result<Layout>
```

查询已公开的字段时，View 可以隐藏私有字段。用这个不完整的视图重新构造的记录不能冒充原类型。即使两个记录字段完全相同，名义类型策略仍可要求声明身份一致。若采用结构类型策略，就必须决定可见性、可变性、方法与约束是否参与等价比较。候选做法保留既有声明的身份，为修改后新建的记录分配新身份。匿名结构的规范化待 D13 讨论。

布局另行求取。同一指针类型在两个目标上可以有不同大小。对于由实例字段决定长度的记录，布局结果还可包含待实例化的偏移公式。详见[类型与物理布局](layout.md)。

### 02.8.2　同一对象可以走哪些计算路径？

表的行是主要输入，列是主要输出。每个格子给出一个可能的普通函数。函数还可接收上下文和权限，失败时返回诊断。

| 输入＼输出 | 普通数据 | 类型 | 语法 | 可调用函数 |
|---|---|---|---|---|
| 普通数据 | 求编号上界 | 按位宽选择整数 | 构造字面量 | 固定配置参数 |
| 类型 | 查询字段列表 | 构造 Pair | 生成字段声明 | 生成编码器 |
| 语法 | 统计节点或求常量 | 推断表达式类型 | 卫生展开 | 绑定、检查并形成函数 |
| 函数 | 查询效果摘要 | 取得签名类型 | 读取可见函数体 | 包装调用、组合或特化 |

这张表不承诺任意两格之间存在无损逆变换。外部符号可以调用，却未必保留源码。优化后的函数有可执行体，也未必能还原原始循环。查询接口应区分权限不足、材料未提供和语义上不存在，例如匿名闭包没有导出名。

### 02.8.3　模板、闭包和代码片段

以 `makeAdder(3)` 为例。以下结果都能参与后续计算，但可用的操作不同。

| 表示 | 已确定的信息 | 仍待满足的条件 |
|---|---|---|
| 闭包 `x => x + n` | 实现和捕获的 n | 调用时提供 x，捕获必须有效 |
| 开放片段 `x + 3` | 加法结构与常量 | 为自由绑定 x 提供合法来源 |
| 函数语法 `func(x: int) { x + 3 }` | 形参与函数体结构 | 完成名称解析、类型与效果检查 |
| 专用实现 | 参数 3 已代入算法 | 确定目标 ABI、符号与链接方式 |

模板可描述为先接收部分参数、返回下一步可用结果的函数。返回闭包即能调用，返回代码还能继续改写。是否为某组参数生成一份机器码属于实现策略。仅凭返回类型为函数，无法决定应采用字典传递、共享实现还是复制并优化。见[运行时特化](runtime.md)。

对开放片段建议显式记录 `Code<Γ, T, ε>`。Γ 是需要的绑定及其类型与权限，T 是正常返回值类型，ε 是可能发生的效果。若含 return、break 或失败传播，还要记录可到达的退出目标。将片段移到另一处时逐项验证。一个同名的 x 不足以满足绑定要求，复制含移动操作的片段也可能使资源被消费两次。这个记号描述检查信息，是否暴露为用户泛型仍待定。

<a id="semantics"></a>

## 02.9　用 Elite 函数描述 Elite 的行为

仅从 CallSyntax 的字段无法推出参数求值顺序。模型还要给出读取这些字段时执行的规则。以下选取函数调用作纵向推演，暂定普通实参从左到右严格求值，短路条件使用独立的分支节点。此顺序属于候选语义。

### 02.9.1　从名字到确定的调用

```elite
struct Context {
    snapshot: Snapshot
    scope: Scope
    expected: Type?
    target: Target
    capabilities: Set<Capability>
}

struct CheckedCall {
    callee: Term
    signature: Signature
    arguments: List<Term>
    result: Type
    effects: EffectSet
    origin: Origin
}

func checkCall(c: CallSyntax, ctx: Context) -> Result<CheckedCall> {
    let candidates = resolve(c.callee, ctx)?
    let plan = solve(candidates, c.args, ctx.expected, ctx)?
    let args = checkArguments(c.args, plan, ctx)?
    let result = resolveType(plan.signature.result, plan.bindings)?
    let effects = combine(plan.callee.effects, effectsOf(args),
                          plan.signature.effects)
    checkPermissions(effects, ctx)?
    return CheckedCall(plan.callee, plan.signature, args,
                       result, effects, c.origin)
}
```

resolve 查词法作用域和导入，保留同名候选。solve 对每个候选建立形参与实参的对应关系，求解类型、阶段和约束，保留失败原因。候选不唯一时报告冲突，不能让导入顺序悄悄决定结果。若被调用者是变量中的函数，可能只知道签名，到执行时才能取得闭包。试探候选时不能执行有外部影响的实参。

例见 02.5。检查 `encoder(Event)` 时，E 绑定为 Event，返回类型中的 `wireType(E)` 可算得 uint16，因而得到 `Fn(Event, uint16)`。检查 `encode(nextEvent())` 时，只需知道 nextEvent 返回 Event。为了推断结果而实际读取设备会改变程序行为。若类型表达式本身依赖未取得的设备值，要求静态布局的位置应报告依赖路径。

### 02.9.2　从确定的调用到执行

```elite
func evalCall(c: CheckedCall, env: Env, machine: Machine) -> Outcome {
    let f = eval(c.callee, env, machine)?
    let values = []
    for arg in c.arguments {
        values.push(eval(arg, env, machine)?)
    }
    return invoke(f, values, machine)
}

func invoke(f: Closure, values: List<Value>, m: Machine) -> Outcome {
    let frame = bind(f.captures, f.implementation.signature, values)?
    match executableBody(f.implementation, m)? {
        CheckedBody(t)  => runFrame(t, frame, m)
        PrimitiveId(p)  => m.applyPrimitive(p, values)
        ExternalSymbol(s) => m.callExternal(s, values)
    }
}
```

Machine 描述当前可访问的存储、平台和外部接口。Outcome 区分正常完成、控制转移与执行失败。上例的 `?` 表示提前传播，穿过区域时仍执行该区域应有的清理。runFrame 在本函数边界接收 return，将其转为调用结果。未经许可的跳转不能跨越函数边界。源函数体须先检查成可执行表示。原语和外部符号分别由已有执行器与获准的外部接口承担。

| 其他核心构造 | 必须描述的行为 |
|---|---|
| 绑定、引用 | 建立词法环境，按身份读值或取得位置 |
| 顺序、条件 | 前项正常完成后才执行下一项，只执行选中的分支 |
| 位置、读取、写入 | 校验生命周期、访问权限、初始化状态及目标布局 |
| 移动 | 处理目标旧资源，使来源失去使用权，阻止重复析构 |
| 区域、循环、退出 | 记录离开的区域，沿退出路径执行清理，再把控制交给合法目标 |
| 引用代码、插入片段 | 保留定义处的绑定，验证插入环境，给生成的局部名分配新身份 |

这是参考求值器的职责划分。[核心与多阶段计算](core.md)的 defer 例子和[资源专题](resources.md)给出控制流与权限的反例。后端可把调用内联，但须维持可观察的求值次数、顺序和清理行为。

### 02.9.3　检查器如何检查自身？

取上面 checkCall 函数体里的 `resolve(c.callee, ctx)`。它也是一个 CallSyntax。查询其被调用者应得到 resolve 的声明，查询它所在的函数应得到 checkCall。用同一份 checkCall 规则也能检查 evalCall 函数体里的调用。

引导时令已有检查器 C₀ 检查这批源码，生成 C₁。用 C₁ 重读这些源码，生成 C₂。运行 C₁ 检查 checkCall 的函数体时，看到其中的 resolve 调用只会检查其签名和参数。它无需为每个调用重新检查 resolve 的完整实现，更无需递归启动另一个编译器。相互递归的函数可先登记签名，再检查函数体。若签名计算就要求执行尚未建成的自身实现，报告构建依赖环。纯粹的记录引用环仍然合法。

<a id="integration"></a>

## 02.10　计算结果怎样进入正在编译的程序？

### 阶段属于调用，环境决定可用操作

同一个函数定义可以被编译器执行，也可以随目标程序发布。一次调用必须知道它现在拥有什么输入、执行时可以接触哪些资源，以及结果要交给谁。

| 情境 | 例子 | 失败时的行为 |
|---|---|---|
| 必须在此时得到结果 | 数组静态长度、类型位置、将要启用的文法 | 指明尚缺的依赖、目标信息或权限 |
| 允许延迟 | 为普通算法尝试常量折叠 | 保留合法的原调用，不重复已发生的效果 |
| 生成稍后执行的程序 | 在宿主生成访问设备寄存器的代码 | 检查目标接口，生成时不接触设备 |
| 运行时重新调用编译库 | 根据脚本生成新函数 | 依赖显式装载的编译能力和目标执行权限 |

目标代码中引用编译期结果时，至少有四种传递方式。整数按目标表示嵌入，函数可引用已发布的目标符号，类型可仅保留布局或按需发布元数据，开放代码要在合法环境重新绑定。宿主临时地址没有自然的跨阶段含义。闭包捕获的每个对象都必须单独检查。编译器能构造一个值，并不意味着链接器必须把它放进每一个产物。

### 查询、变换与提交

允许扩展边遍历边直接修改同一张图，实现简单，但后读者可能混用旧签名和新函数体。另一种方案让每次变换基于稳定快照产生一份修改建议。下面采用后者推演，是否要求所有内部实现采用不可变数据结构仍待评审。

```elite
struct ChangeSet {
    base: Revision
    reads: List<Dependency>
    edits: List<Edit>
    origin: Origin
}

type Edit =
    Declare(ModuleId, Decl) | Define(DeclId, Body)
  | Replace(NodeId, Syntax) | Install(ScopeId, Rule)
  | Attach(DeclId, Method) | Publish(ModuleId, Export)
```

1. 查询时记录实际读取的版本和条件。查找失败也可构成依赖，例如“不存在同名 getter”。
2. 在候选环境检查写入权限、名称冲突和引用。先声明后定义的函数可在同一批中彼此引用。
3. 重新检查受影响的绑定、类型、效果和布局。新增重载可能影响原本未引用这个新声明的调用，所以依赖要包含候选集合。
4. 通过后发布下一快照，失败时丢弃本批编辑，报告原始位置、生成器及失败的约束。文件写入等外部效果无法靠丢弃快照撤销，必须另行隔离或显式约定。
5. 修改生成器本身时，本轮继续运行旧实现。后续批次使用新实现。自动重复执行须检测无变化、依赖环和资源上限，不能假定任意元程序最终会收敛。

例如，库 A 从旧快照读出字段 args，库 B 同时把它改名为 arguments。若先提交 B，A 的读取条件已失效，必须重算或报告冲突。仅比较两者写入的函数名会遗漏这次冲突。

### 向其他专题开放的对象

| 模型入口 | 可由库计算的内容 | 使用者仍需检查 |
|---|---|---|
| Module、Import、Export | 按公开接口筛选、重组或导出模块 | 依赖闭合、私有访问、符号与 ABI 一致 |
| Method、Receiver、Dispatch | 批量附加方法或构造分派候选 | 接收者授权、重名、重叠和封闭时机，见[对象专题](objects.md) |
| Constraint、Fact、Diagnostic | 将要求组合为检查函数，返回证据或诊断 | 证据针对的对象、程序点、版本与失效条件 |
| Rule、Scope、Binding | 激活文法，建立名字与声明关系 | 根语言、作用域、冲突和捕获 |
| IR、Pass、Analysis | 变换领域操作，查询控制流，生成目标操作 | 验证输入输出，废弃已失效的分析 |
| Artifact、Metadata、Origin | 形成库、生成接口索引及可追踪的工具视图 | 可移植性、反射保留范围、版本与卸载，见[包专题](packages.md) |

上述对象可以先由普通记录和函数组合。是否公开为稳定 API、是否允许用户构造、是否允许修改当前环境，是三个独立的选择。例如诊断可以自由构造，而“此指针仍有效”的事实若直接用来消除检查，就要说明由谁验证。引入一等对象不应自动增加可信代码的范围。

<a id="self-example"></a>

## 02.11　贯穿示例　让生成器读取描述它自身的语法

假设工具需要从大量记录中选出一个字段，用于投影、映射和索引。希望编写一次生成器，既可生成 `Point → int32`，也可生成 `CallSyntax → List<Syntax>`。约定示例中两个字段均可公开读取并按值复制，List 是可复制的只读序列句柄。对于移动专属的字段，应拒绝这个版本或另行生成带生命周期的借用接口。

### 第一步　让类型和字段共同决定签名

```elite
func fieldResult(T: Type, key: Name, view: View) -> Type {
    let field = lookupField(T, key, view)?
    require field.readable && copyable(field.type)
    return field.type
}

func getterBody(T: Type, key: Name, view: View) -> FunctionSyntax {
    let field = lookupField(T, key, view)?
    let R = fieldResult(T, key, view)?
    let p = freshParameter("item", T)
    let read = Select(ref(p), field.identity)
    return FunctionSyntax([p], R, Return(read))
}
```

示例略去签名中的诊断通道。fieldResult 返回实际类型，getterBody 只返回语法。生成器通过字段身份选择成员，通过新建的参数身份引用接收者。调用方也有一个名为 item 的变量时，生成的读取仍指向自己的形参。

### 第二步　把语法变成函数，再把函数交给另一段普通程序

```elite
let pointBody = getterBody(Point, "x", publicView)
let callBody  = getterBody(Model.CallSyntax, "args", publicView)

let getX    = checkAndBuild(pointBody, ctx)?
let getArgs = checkAndBuild(callBody, ctx)?

assert getX(Point(3, 5)) == 3
let calls = directCalls(bodyOf(getterBody, sourceView))
let argumentLists = map(calls, getArgs)
```

checkAndBuild 在临时作用域完成绑定、类型和效果检查，返回可调用对象。给它一个模块级名字是另一项可选操作。directCalls 在展开前的函数体中按源码顺序收集调用节点，含嵌套调用，不含被调用函数的实现。测试时以 lookupField 与 fieldResult 这两个调用为观察点。

| 取出的节点 | getArgs 应返回的语法序列 | 不应发生的行为 |
|---|---|---|
| `lookupField(T, key, view)` | [T, key, view] 三个引用节点 | 重新查询字段 |
| `fieldResult(T, key, view)` | [T, key, view] 三个引用节点 | 再次执行 fieldResult |
| `ref(p)` | [p] 一个引用节点 | 读取生成器执行时的局部值 |

至此，getterBody 产生了一个函数，这个函数又读取了 getterBody 自己的函数体。整个过程不需要为编译器的记录写另一套生成器。这里假定工具保留该函数的源码视图且调用者获准读取。只有二进制实现时应返回“缺失源码视图”，不能用空调用列表代替。

### 第三步　修改自身并验证下一轮

假设将模型中的 args 改为 arguments。只改字段声明时，重新生成 `getArgs` 必须失败，诊断应同时指向字符串 "args" 的使用点和被改动的字段。绑定身份可以追踪已经解析过的选择表达式，不能证明源码中所有同内容字符串都是字段引用。工具可提出候选修改，但不应全局替换文本。

若同批提交字段改名、生成器参数改名和受影响的读取规则，下一轮应重新生成读取器。对相同的测试源码，两版仍应得到上表的三个观察结果。旧快照中的 getArgs 可以服务旧记录，若要读取新记录则必须验证兼容性或重建。这个反例同时检验结构反射、依赖追踪、版本边界与诊断质量。

<a id="validation"></a>

## 02.12　模型的验证边界

下表是拟议验收条件。本文没有运行 Elite 实现，也没有给出完备的形式语义证明。

| 实验 | 预期观察 | 若失败，应重新审视 |
|---|---|---|
| 自描述 | 对 Decl 做反射后能沿引用回到原声明，遍历终止 | 身份与递归引用 |
| 自读文法 | 两代读取器对空参数、单参数、尾逗号和错误输入给出一致的分组或诊断类别 | 引导文法和扩展激活时间 |
| 自检函数 | 两代检查器均接受合法的 checkCall，均拒绝故意交换的参数类型 | 调用规则与签名依赖 |
| 跨库组合 | A 生成 getter，B 在不知道 A 实现的情况下查询签名并包装调用 | 公共表示与权限是否足够 |
| 非法捕获 | 将读取形参的片段移出函数后被拒绝，同名局部变量不能掩盖错误 | 绑定与开放片段 |
| 阶段隔离 | 在 64 位宿主为 32 位目标生成类型，布局服从目标，设备读取不提前发生 | 宿主、目标与效果模型 |
| 自身变更 | args 改名使旧生成结果失效，失败批次不污染上一版本 | 依赖、原子提交与诊断 |
| 最小交付 | 仅使用 getX 的目标程序无需携带语法模型和编译器，明确发布反射能力时才保留相应依赖 | 链接根与元数据策略 |

比较重建结果时，可对局部编号做一致重命名，并忽略构建时间等无关差异。必须保持引用关系、可见性、签名、布局、效果与错误来源。两代编译器可能共享同一个错误，所以还要有人工标注结果的反例和独立检查。

**仍待取舍。** 第一版核心需要直接理解哪些构造，哪些只需由前层库实现？类型身份按声明还是按结构判定？函数生成默认交付闭包、可改写语法还是经检查的函数体？哪些修改可在本轮生效？这些问题可分别用上表验证。自描述模型覆盖了它们所需的对象和关系，具体选择仍由 D01、D02 及各专题评审。

<a id="domain-objects"></a>

## 02.13　独立根语言能否引入自己的一等对象？

**问题与候选结论**　02.5 的四类对象描述了 Elite 希望首先支持的计算。若 Verilog 只能返回语法树，每个分析库就必须重新推导实例、连线和驱动关系。建议让领域库用 Elite 定义新的可计算对象，并提供消费这些对象的检查器、解释器和生成器。此处讨论 Elite 中的 Verilog 前端可以提供什么。以下接口均为提案，不能据此认为标准 Verilog 已经允许把任意网线、进程或模块当作函数返回值。

### 一条线，四个不同的问题

```verilog
module choose(input wire a, b, sel, output wire y);
    assign y = sel ? a : b;
endmodule
```

假设顶层分别实例化为 u0 与 u1，输出连接到两条独立的线。用户询问 y 时，答案取决于问题所在的阶段。

| 问题 | 可返回的对象 | 可继续进行的计算 |
|---|---|---|
| y 写在哪里 | 端口声明、标识符语法 | 跳转到定义、改名 |
| 是哪一个实例的 y | 展开后的端口或网络引用 | 遍历层次、追踪连接、找扇出 |
| 谁在驱动它 | 连续赋值形成的驱动关系及其表达式 | 求依赖锥、发现潜在多驱动、重写组合逻辑 |
| 这一次观察到什么 | 指定仿真运行、时刻与调度位置的四态值 | 比较波形、生成断言报告、输出数据 |

u0 与 u1 可以共用一份模块声明，却有各自的实例端口。若修改模块声明，两个实例都可能变化。若只想给 u0 增加探针，应操作该实例对应的对象。连接经过端口合并后，两个不同名称也可能落在同一个网络上。因此比较声明、比较端点和比较网络连通性需要三个不同操作。

### 让库在编译时接受和返回电路

```elite
struct NetRef {
    design: DesignId
    revision: Revision
    net: NetId
}

struct Fragment {
    inputs: List<Port>
    outputs: List<Port>
    nodes: List<HardwareNode>
    drivers: List<Driver>
}

func chooseBit() -> Fragment {
    let a, b, sel = inputBits("a", "b", "sel")
    let y = outputWire("y", 1)
    return fragment([a, b, sel], [y],
                    [continuous(y, conditional(sel, a, b))])
}

let cells = tabulate(8, i => chooseBit())
let byteMux = parallel(cells, share = ["sel"], pack = ["a", "b", "y"])
let checked = verify(byteMux, verilogProfile)?
let source = emitVerilog(checked)
let graph = connectivity(checked)
```

约定 parallel 为每一位创建独立实例，令第 i 个元件连接到各总线第 i 位，所有实例共享同一个选择输入。结果有两个 8 位数据输入、一个 1 位选择输入和一个 8 位输出。tabulate 在生成时执行八次，目标电路中的八位并行工作。这里没有读取任何未来的输入，也没有暗示硬件需要八个周期。

电路片段能够存入列表、传给另一个库、被复制和重新连接，最后由多个后端消费。复制片段须为内部节点分配新身份并保留端口对应关系。复制 NetRef 只增加一个对同一网络的引用。若两者都用无区别的深拷贝，原本共享的时钟或选择线就可能被意外断开。

### 行为也可以是领域对象

例如把 `posedge clk` 描述为事件条件，把 `always @(posedge clk) q <= d;` 描述为事件触发的进程。生成函数可以接收事件条件和数据端口，返回一个寄存器片段。另一个函数可以收集哪些进程由同一事件触发。事件条件可以在生成时操作，哪一次边沿真的发生则依赖具体仿真轨迹。

这种模型不能把连续赋值当作一次普通写入，也不能把非阻塞赋值当作立即更新。模拟后端要保留事件调度，综合后端则应说明接受的硬件子集。多个驱动对普通 wire 可以有合法的解析语义，对某个综合目标仍可能不可接受。把“任何多驱动都错误”写进 Elite 核心会错误地排除合法模型。

### 怎样扩展而不让核心枚举所有领域？

1. **普通记录和函数。** Fragment 可以直接是一个 Elite 库类型，供 map、filter、索引和用户函数处理。只在库内使用时无需修改编译器。
2. **有身份的领域对象。** 对大型共享图，可以通过 02.8 的 ModelRef 携带模式身份和对象身份，领域库检查所属设计、版本与操作权限。通用工具可使用库公开的遍历和来源接口。查到对象不代表有权更改设计。
3. **参与编译的领域规则。** 若希望在类型位置使用位宽、让某段语法产生电路、让优化器重排逻辑，需额外提供对应的精化规则、约束、效果和目标转换。没有已知语义的操作应保留为不透明节点，或在需要转换时报告缺少实现。

前两种描述对象如何存在，第三种决定语言怎样使用计算结果。仅为了让库函数返回 Fragment 就增加一种内建 Value 分支，会迫使每引入一个 DSL 都升级求值器。反过来，若任何对象都只剩一个不透明编号，独立工具又无法分析它。适合共享的接口包括身份、来源、版本、引用遍历与所支持的操作。时钟、驱动解析和四态运算仍归领域库解释。

### 不同根语言怎样消费彼此的对象？

| 根语言 | 候选一等对象 | 原生组合操作 | 对外可提供的结果 |
|---|---|---|---|
| Verilog | 网络、驱动、事件、进程、带端口的电路片段 | 实例化、连接、并联、取依赖锥 | 连通图、采样记录、目标电路 |
| SQL | 关系、行模式、谓词、查询计划 | 投影、连接、过滤、分组 | 带列类型的关系或参数化查询 |
| CSS | 选择器、规则、声明块 | 匹配、组合选择器、按层叠规则求值 | 指定文档与环境中的计算样式 |
| JSON | 文档值、路径、补丁 | 定位、替换、验证 | 结构化值或变更集 |

沿用 [01.6](syntax.md) 的前提，SQL 编写时不知道 Verilog。用户希望查询信号时，可以让仿真工具先把波形投影成具名列的关系 `Samples(path, time, phase, value4)`，SQL 库只需接受关系接口。查询设计拓扑则用 `Connections(source, sink)`，无需启动仿真。若在 SQL 标量位置直接插入 NetRef，既没有指定采样上下文，也没有确定要取名称、位宽还是信号值，通用推导应报告歧义。四态 X、Z 与 SQL NULL 的转换需要显式约定。

**验证建议**　同一模块实例化两次，分别检验声明共享与连线独立。令 sel 为 X，验证两个相同的候选位可以保留共同值，两个不同的已知候选位产生 X。再把旧设计的 NetRef 传入新版设计，确认系统拒绝过期引用。最后让一个只懂关系接口的查询库读取两类表，确认不依赖任何 Verilog 名称或规则。

**后续阅读，未在本轮核验实现**　[Chisel](https://www.chisel-lang.org/) 的硬件构造与宿主计算、[Amaranth](https://amaranth-lang.org/docs/amaranth/latest/) 的值与信号、[CIRCT](https://circt.llvm.org/docs/) 的 HW、Comb、Seq、SV 方言。可分别考察怎样构造硬件对象、如何保留时间语义、何时降低到具体目标。
