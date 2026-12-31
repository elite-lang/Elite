# Elite 历次助手回复原文

按本次整理请求之前的时间顺序收录。R 为正式回复，P 为进度消息。保留当时的措辞、链接、待核信息和示例。后续修订见[合并稿](Elite-design.md)。

---

<a id="P1"></a>

## P1　进度

我先看看仓库里留下的设计和实现，再对照嵌入式 DSL 的相关研究，找出 Elite 最值得继续验证的问题。会用云环境运行时技能检查工作区。

---

<a id="R1"></a>

## R1　语言定位与相关研究

我觉得 Elite 当年的设计目标，即使放到今天，依然是一个非常值得研究的方向。尤其是随着 AI 编程的兴起，其中一些设计可能比当年更有价值。

我初步阅读了你留下的编译器代码和设计文档。我认为，需要先重新提炼 Elite 的核心思想，然后再决定如何延续这个项目。

# 一、重新定义 Elite

如果让我用一句话描述这门语言，我会这样定义：

> **Elite 是一种将编程语言特性本身作为可编程、可组合、可分发的库进行管理的系统编程语言。**

英文可以描述为：

> A systems programming language where language features are programmable, composable, and distributable as libraries.

这里有几个不同层次的目标：

| 层次 | 用户能够定义的内容 |
|---|---|
| 普通编程 | 函数、数据结构、算法 |
| 泛型编程 | 类型参数、类型运算、参数化实现 |
| 元编程 | 代码生成、编译时计算 |
| 语法编程 | 新的语法结构、表达式、声明形式 |
| 语义编程 | 类型规则、调用约束、资源生命周期 |
| 编译器编程 | 编译阶段、分析、优化、代码生成 |
| 工具编程 | 代码展示、重构、语义查询、AI 接口 |

Elite 最有潜力的地方，在于尝试将这些层次统一起来。

**让编译器成为一种可编程的基础设施，让语言本身成为一种可以持续演化的软件。**

# 二、有哪些人做过类似的工作？

Embedded Domain-Specific Language（EDSL）确实是一个重要的研究方向，但你想解决的问题实际上横跨了多个编程语言研究领域。

我建议重点关注以下工作。

## 1. Racket —— Language-Oriented Programming

这是我认为与你的思想最接近、最值得优先研究的语言之一。

Racket 允许用户通过语言模块定义新的语言。

```racket
#lang racket
```

也可以使用自己定义的语言。

```racket
#lang my-language
```

它提供了：

- 自定义 Reader
- 卫生宏（Hygienic Macro）
- 编译阶段区分
- 语法对象
- 模块化语言定义
- 语言相关的开发工具支持

它非常重要的思想是 **Language-Oriented Programming（面向语言编程）**。

开发一个复杂系统时，可以为其中不同的问题设计不同的语言，再通过这些语言实现系统。

推荐阅读：

- [The Racket Manifesto](https://felleisen.org/matthias/manifesto/)
- [The Racket Guide — Creating Languages](https://docs.racket-lang.org/guide/languages.html)
- [Beautiful Racket](https://beautifulracket.com/)

Elite 可以学习它如何组织语言扩展，同时探索静态类型、原生编译、内存布局和系统编程方面的能力。

## 2. SugarJ —— 直接将语法扩展做成库

这个项目与你最初提出的目标高度吻合。

其代表论文的标题就是：

**SugarJ: Library-based Syntactic Language Extensibility**，2011。

核心思想是通过导入库来扩展当前文件的语法。

例如，假设 Elite 支持以下代码：

```elite
import syntax sql
import syntax regex
import syntax matrix
```

那么当前模块就能够使用这些库提供的语法。

```elite
let users = sql {
    SELECT name, age
    FROM users
    WHERE age > $min_age
}
```

这里涉及一个非常棘手的问题。

当两个独立开发的库都扩展了语法时，如何保证它们能够组合？

相关研究关键词：

- Library-based Language Extensibility
- Grammar Composition
- Modular Parsing
- Incremental Parsing
- Syntactic Abstraction

参考项目：[SugarJ](https://github.com/sugar-lang/sugarj)

## 3. Lean 4 —— 用语言自身实现编译器扩展

Lean 4 非常值得深入研究，即使你完全不打算引入定理证明功能。

它提供了一套相当完整的扩展机制。

```lean
syntax "myIf " term " then " term " else " term : term

macro_rules
  | `(myIf $c then $a else $b) =>
    `(if $c then $a else $b)
```

更重要的是，它还允许直接编写 Elaborator，即负责将表面语法转换为具有明确语义和类型的核心表达式的程序。

这使用户能够在扩展中访问：

- 当前局部变量
- 类型信息
- 名称解析结果
- 类型推断过程
- 编译器环境
- 错误诊断系统

这与你提出的「用自己描写编译时动作」非常接近。

推荐阅读：

- [Lean 4 Metaprogramming Book](https://leanprover-community.github.io/lean4-metaprogramming-book/)
- [Lean Language Reference](https://lean-lang.org/doc/reference/latest/)

我尤其建议研究 Lean 4 对 **Parser、Macro、Elaborator** 三者的职责划分。

## 4. Xtext、Spoofax、JetBrains MPS —— Language Workbench

这一类工具主要研究如何开发语言，以及如何为语言提供完整的开发环境。

尤其是 JetBrains MPS 的 Projectional Editing（投影式编辑）。

它允许将同一个程序结构，以不同方式展示和编辑。

例如，同一个状态机可以表现为：

- 文本代码
- 状态转换图
- 表格
- 可视化节点
- 结构化语义数据

这与你提出的第七点「多个维度展示同样的代码」直接相关。

参考：

- [JetBrains MPS](https://www.jetbrains.com/mps/)
- [Spoofax](https://spoofax.dev/)
- [Eclipse Xtext](https://eclipse.dev/Xtext/)

不过，我倾向于让 Elite 保留普通文本源代码作为主要存储形式，同时提供可逆的结构化视图，以兼容 Git、命令行和现有开发工具。

## 5. Zig、D、Nim —— 系统编程中的编译时计算

这三门语言分别提供了非常值得参考的设计。

| 语言 | 值得研究的特性 |
|---|---|
| Zig | comptime、类型作为值、显式内存管理 |
| D | CTFE、Mixin、编译时反射 |
| Nim | AST 宏、编译时执行、原生代码生成 |
| Rust | 过程宏、所有权、Trait、生命周期 |
| C++ | constexpr、consteval、Concepts、模板实例化 |

尤其是 Zig 的类型计算。

```zig
fn Vector(comptime T: type, comptime N: usize) type {
    return struct {
        data: [N]T,
    };
}
```

类型构造可以使用普通函数的方式表达。

这一点非常契合你对 C++ Template 的思考。

## 6. Terra —— 多阶段系统编程

[Terra](https://terralang.org/) 可能是另一个会让你感兴趣的项目。

它将 Lua 作为元编程环境，用于生成和控制底层静态类型的 Terra 代码。

代表论文：

**Terra: A Multi-Stage Language for High-Performance Computing**，2013。

它特别适合研究：

- 编译时与运行时的边界
- 高性能代码生成
- 领域专用语言
- 类型计算
- 原生代码与动态语言交互
- LLVM 后端

这与你提到的 EDA、3D 引擎、高性能计算等应用高度相关。

## 7. MLIR —— 可扩展的编译器中间表示

[MLIR](https://mlir.llvm.org/) 是我认为今天重新设计 Elite 时必须认真研究的基础设施。

它允许不同领域定义自己的 Dialect（方言），每个方言可以拥有自己的：

- Operation
- Type
- Attribute
- Verification
- Transformation
- Lowering

例如一个矩阵计算的 DSL，可以先保留矩阵乘法的语义，再逐步转换为循环、向量指令或 GPU 操作。

```text
Matrix DSL
    ↓
Matrix Operation
    ↓
Linear Algebra
    ↓
Loops / Vector / GPU
    ↓
LLVM IR
    ↓
Machine Code
```

这样，领域知识就能够一直保留到合适的优化阶段。

这对 Elite 很重要，因为如果 DSL 在宏展开阶段就全部退化成普通函数调用，后续编译器可能已经失去了进行领域优化所需要的信息。

推荐阅读：

- [MLIR Language Reference](https://mlir.llvm.org/docs/LangRef/)
- [MLIR Toy Tutorial](https://mlir.llvm.org/docs/Tutorials/Toy/)
- [Defining Dialects](https://mlir.llvm.org/docs/DefiningDialects/)

---

# 三、我认为 Elite 应该重点突破的五个问题

以下是我基于你的目标提出的设计建议。示例均为设想中的 Elite 语法，并非当前编译器已经支持的功能。

## 1. 语法可以像库一样导入

```elite
import std.memory
import syntax std.match
import syntax database.sql
import syntax graphics.shader
```

然后便可以使用相应的语法。

```elite
func findUser(db: Database, id: i32) -> User? {
    return sql {
        SELECT *
        FROM users
        WHERE user_id = $id
    }
}
```

SQL 库可以在编译时完成：

1. SQL 语法分析。
2. 查询数据库 Schema。
3. 检查字段是否存在。
4. 检查参数类型。
5. 推导查询结果类型。
6. 生成参数化查询代码。
7. 将错误定位到 SQL 原始代码。

进一步考虑，一个语法库自身可能由以下内容组成。

```text
database.sql/
├── syntax.el
├── semantics.el
├── types.el
├── checks.el
├── lowering.el
├── formatter.el
└── tooling.el
```

一个完整的 DSL 可以作为普通软件包进行发布。

这是 Elite 最核心的产品形态之一。

## 2. 允许库定义自己的调用安全规则

你提到的「调用 A 之前必须初始化 B」是一个非常有研究价值的问题。

相关的研究术语包括：

- Typestate
- Effect System
- Refinement Types
- Design by Contract
- Abstract Interpretation
- Pluggable Type Systems

例如，一个图形库可能具有这样的要求：

```elite
let device = Device.create()

device.draw()       // 编译错误，尚未初始化

device.initialize()
device.draw()       // 正确

device.destroy()
device.draw()       // 编译错误，资源已经释放
```

库作者可以定义自己的状态转换规则。

```elite
protocol Device {
    state Created
    state Ready
    state Destroyed

    initialize: Created -> Ready
    draw:       Ready -> Ready
    destroy:    Ready -> Destroyed
}
```

更复杂的情况：

```elite
let device = Device.create()

if condition {
    device.initialize()
}

device.draw()
```

此时编译器知道，调用 `draw` 时设备可能处于两种状态。

```text
Device state = Created | Ready
```

编译器可以根据库定义的安全策略给出诊断，并指出缺少初始化的控制流路径。

真正有价值的地方是，**这些规则可以由普通库作者提供，编译器提供通用的数据流分析能力。**

这将使得大量原本只能写在 API 文档里的约定成为可执行、可检查的规则。

值得参考：

- [Checker Framework](https://checkerframework.org/)
- [Liquid Haskell](https://ucsd-progsys.github.io/liquidhaskell/)
- Strom & Yemini，*Typestate: A Programming Language Concept for Enhancing Software Reliability*，1986。

## 3. 统一类型计算和编译时编程

我非常认同你希望摆脱复杂模板元编程的出发点。

一种值得探索的设计是将类型作为编译时的一等值。

```elite
comptime func Vector(T: Type, N: usize) -> Type {
    return struct {
        data: [T; N]

        func length() -> usize {
            return N
        }
    }
}
```

使用时：

```elite
type Vec3 = Vector(f32, 3)
type Vec4 = Vector(f32, 4)
```

甚至能够直接计算类型。

```elite
comptime func CommonType(A: Type, B: Type) -> Type {
    if A == B {
        return A
    }

    if A.isInteger() && B.isFloat() {
        return B
    }

    error("No common type")
}
```

这里尤其需要区分三个概念：

| 概念 | 解决的问题 |
|---|---|
| 泛型约束 | 一个实现适用于哪些类型 |
| 类型计算 | 如何根据输入构造或推导类型 |
| 代码实例化 | 是否为特定类型生成独立机器码 |

这三个问题可以独立设计。

例如允许用户选择：

```elite
@specialize
func sort<T: Comparable>(data: Slice<T>)
```

或者：

```elite
@shared
func sort<T: Comparable>(data: Slice<T>)
```

前者可以针对具体类型实例化，后者可以通过共享实现、类型描述符或函数表降低代码体积。

具体采用哪种方式，还取决于类型布局和调用约定。

我认为 Elite 应该有一条重要的设计原则：

**抽象的成本应当可以被查询、被理解，并且在必要时由开发者控制。**

## 4. 解决抽象带来的耦合问题

这是你提出的所有问题中，我觉得最值得深入研究的问题之一。

抽象通常会隐藏实现细节，同时也会隐藏一些使用者需要的信息。

例如：

```elite
render(scene)
```

调用者可能并不知道：

- 是否会分配内存？
- 是否会访问 GPU？
- 是否可能阻塞？
- 是否要求运行在主线程？
- 是否有全局状态？
- 是否能够在实时线程中调用？
- 是否会抛出异常？
- 是否会执行磁盘 IO？

如果这些信息只能依靠阅读实现获取，那么抽象层越多，理解成本就越高。

Elite 可以考虑将这些信息纳入语义系统。

```elite
func render(scene: Scene)
    requires GPU.Ready
    requires Thread.Main
    effects [GPU.Write, Memory.Allocate]
```

于是可以进一步约束：

```elite
@noalloc
func realtimeUpdate() {
    render(scene)   // 编译错误，可能分配内存
}
```

甚至可以进行跨函数的影响分析。

```text
realtimeUpdate
  └── render
       └── prepareMesh
            └── allocate
```

编译器能够解释为什么某个调用违反约束。

这里值得研究 Effect System，尤其是 [Koka](https://koka-lang.github.io/koka/doc/index.html)。

我认为，Elite 可以通过这种方式减少抽象层之间隐藏的信息耦合，让重要的依赖关系显式化、可查询化。

## 5. 将 AI 视为编译器的一类正式使用者

这是相比你最初开发 Elite 的年代，今天最大的变化之一。

现在的 AI 编程助手获取代码信息，主要依赖：

- 源代码文本
- 文件搜索
- LSP
- 编译错误
- 测试结果
- 自身推理

编译器实际上掌握了大量更准确的信息，却很少以统一、方便消费的形式提供给 AI。

Elite 可以将整个编译器的语义模型作为公共 API。

```elite
let fn = compiler.resolve("Renderer.draw")

fn.parameters()
fn.returnType()
fn.effects()
fn.preconditions()
fn.references()
fn.dependencies()
fn.callers()
fn.generatedCode()
```

例如，AI 查询一个方法时，可以直接得到：

```json
{
  "symbol": "Renderer.draw",
  "return_type": "Result<void, RenderError>",
  "requires": [
    "Device.Ready",
    "Thread.Main"
  ],
  "effects": [
    "GPU.Write"
  ],
  "allocates": false
}
```

更进一步，允许 AI 对尚未提交的代码片段进行语义验证。

```elite
compiler.analyzeFragment(
    scope,
    proposedCode
)
```

甚至提供结构化修改：

```elite
compiler.refactor.rename(symbol, "newName")
compiler.refactor.extractFunction(selection)
compiler.refactor.changeSignature(fn, signature)
```

这会同时改善：

- AI 编程
- IDE
- 静态分析
- 代码审查
- 自动化重构
- 文档生成
- 架构可视化

AI 和人类开发者可以共享同一套语义事实。对于编译器无法证明的属性，也应该明确返回未知状态，避免给工具提供错误的确定性。

# 四、重新审视 Elite 现有的编译器架构

我查看了现在仓库中的几个核心模块。

```text
Elite/
├── src/
│   ├── Parser/
│   ├── Model/
│   ├── MetaModel/
│   ├── Macro/
│   ├── Translater/
│   ├── CodeGen/
│   └── LLCG/
└── runtime/
```

可以看到，你当年已经开始尝试将编译器拆分为多个独立层次。

| 现有模块 | 已经体现的设计意图 |
|---|---|
| [Parser](/workspace/Elite/src/Parser/parser.y) | 语法分析与宏调用 |
| [Model](/workspace/Elite/src/Model) | 通用语法节点 |
| [MetaModel](/workspace/Elite/src/MetaModel) | 函数、结构体等语义模型 |
| [MacroTranslate](/workspace/Elite/src/Translater/MacroTranslate.cpp) | 基于语法树的宏替换 |
| [PassManager](/workspace/Elite/src/Translater/PassManager.cpp) | 可配置的编译阶段 |
| [Prescan](/workspace/Elite/src/Macro/Prescan.cpp) | 提前收集函数等声明信息 |

尤其值得关注的是 `PassManager` 和 `MetaModel`，它们已经体现出将编译过程分层、将语义对象独立建模的意图。

不过，从初步阅读来看，当前实现仍然处在比较早期的阶段。

例如：

- Parser 使用 Flex/Bison 定义固定的基础语法。
- 宏展开主要通过复制和替换节点实现。
- 部分编译动作由 C++ 函数直接实现。
- 现有测试覆盖非常有限。
- `GrammarParser::ParseFile` 仍为空实现。

我还没有构建和运行旧编译器，因此这里是静态源码层面的判断。

如果今天重新设计，我会建议考虑以下架构。

```text
                   Source Code
                        │
                        ▼
              Extensible Parser
                        │
                        ▼
                 Syntax Tree
                        │
                Macro Expansion
                        │
                        ▼
                  Elaboration
                        │
                        ▼
              Typed Semantic IR
                        │
           ┌────────────┼────────────┐
           ▼            ▼            ▼
      Type Checks   Data Flow    Library Rules
           └────────────┼────────────┘
                        ▼
               Domain-Specific IR
                        │
                 Optimization
                        │
                        ▼
                  Core IR
                        │
                        ▼
                   LLVM IR
                        │
                        ▼
                  Native Code
```

整个过程中还需要有两个贯穿各个阶段的基础设施。

### 编译时执行环境

负责执行 Elite 自身编写的编译时程序。

### 语义数据库

负责保存和查询编译器掌握的语义信息，为增量编译、IDE、AI、重构工具提供支持。

在这个方向上还可以研究 [rust-analyzer](https://rust-analyzer.github.io/) 和 [Salsa](https://salsa-rs.github.io/salsa/) 的增量查询架构。

# 五、Elite 最难解决的几个矛盾

我认为需要在项目早期就认真面对这些问题。

### 1. 自由扩展语法与代码可读性

如果每个库都创造自己的语法，最终可能导致每个项目都成为一门陌生的语言。

建议提供分级扩展：

- 普通函数和运算符。
- 带有显式名称的宏。
- 具有明确边界的 DSL 代码块。
- 模块范围的语法扩展。
- 完整语言定义。

越是可能影响已有代码含义的扩展，越需要显式导入，并能够追溯其定义来源。

### 2. 任意编译时计算与编译可靠性

允许库在编译时执行任意程序，会带来：

- 供应链安全问题
- 编译不可复现
- 死循环
- 增量编译失效
- IDE 响应迟缓
- 环境依赖

建议为编译时执行设计独立的能力权限和资源限制，并将文件、环境变量等外部依赖纳入编译依赖图。

### 3. 扩展能力与类型安全

如果一个扩展可以随意声明某段代码是安全的，那么整个安全系统就可能失去意义。

因此需要明确哪些操作属于可信内核，哪些操作属于普通扩展。

普通扩展生成的代码，应当重新经过核心类型系统和安全规则的验证。

### 4. 任意可组合性与编译器复杂度

两个分别正确的语言扩展，组合后未必正确。

可能出现：

- 语法冲突
- 名称冲突
- 类型推导冲突
- 编译阶段依赖循环
- 优化规则冲突
- 安全规则冲突

我认为这甚至有可能成为 Elite 最有研究价值的核心课题。

**如何为语言扩展本身设计接口、依赖关系、作用域和组合规则？**

# 六、我建议 Elite 的第一阶段研究目标

暂时不必将替代 C++、完整自举、支持所有编程范式作为第一阶段的交付目标。

可以先完成一个足以验证核心思想的实验性编译器。

| 阶段 | 目标 | 验证的问题 |
|---|---|---|
| 1 | 最小静态类型语言 | 核心语义是否足够简洁 |
| 2 | 编译时执行 | 能否用 Elite 编写编译动作 |
| 3 | 语法扩展库 | 能否通过 import 添加语法 |
| 4 | 自定义语义检查 | 能否定义 API 调用约束 |
| 5 | 多个 DSL 组合 | 独立扩展能否共同工作 |
| 6 | 语义查询接口 | IDE 和 AI 能否准确理解代码 |
| 7 | 原生代码优化 | 抽象的性能成本是否可控 |

我会选择三个具体的 DSL 作为实验对象：

| DSL | 主要验证能力 |
|---|---|
| SQL | 外部语法、类型推导、Schema 检查 |
| 状态机 | 状态转换、控制流分析、调用安全 |
| 矩阵与向量计算 | 类型计算、代码生成、领域优化 |

如果这三个 DSL 都能够由独立的 Elite 库实现，并且可以在同一份程序中组合使用，无须修改编译器源码，那么这门语言就已经证明了相当重要的价值。

---

# 七、建议建立的研究方向

最后，我会将后续文献调研整理为以下几个专题。

| 优先级 | 研究领域 | 代表项目或关键词 |
|---|---|---|
| P0 | 面向语言编程 | Racket、LOP |
| P0 | 模块化语法扩展 | SugarJ、Silver、AbleC |
| P0 | 可编程语义分析 | Lean 4、Elaboration |
| P0 | 多阶段编程 | Terra、MetaOCaml、LMS |
| P0 | 可扩展类型系统 | Typestate、Checker Framework |
| P1 | 可扩展中间表示 | MLIR |
| P1 | 效应系统 | Koka、Effect Handlers |
| P1 | 编译时计算 | Zig、D、Nim |
| P1 | 增量语义分析 | Salsa、rust-analyzer |
| P1 | 语言工作台 | Spoofax、MPS |
| P2 | 精化类型 | Liquid Haskell、F* |
| P2 | 结构化编程工具 | Projectional Editing、Semantic Graph |

以上是基于已有研究的初步梳理，尚未逐篇核验论文和最新项目进展。

---

**我个人最看好 Elite 的三个方向，是语言特性库化、库作者可编程的安全检查，以及向 AI 开放的统一语义模型。**

这三个方向之间还有很强的协同关系。一个库在定义自己的语法时，同时定义了它的语义、安全约束和工具接口。编译器、IDE、AI 都能够利用同一份定义理解这个库。

如果能够实现这一点，Elite 的长期价值就会超出一门通用系统编程语言的范畴。它可以成为一个**用于构建、组合、分析和执行编程语言的系统编程平台**。

---

<a id="R2"></a>

## R2　核心设计

这份设计让我对 Elite 的理解更加完整了。尤其是你对**类型的物理布局、编译时计算、可扩展语法，以及运行时特化**的思考，让我意识到 Elite 的目标比一般意义上的可扩展编程语言更加深入。

我也需要修正上一轮对 Elite 的定位。根据你给出的优先级，Elite 首先应该是一门完整、实用、高效的系统编程语言。在此基础上，再将语言本身的构建能力开放给开发者。

我认为可以沿着你原有的设计继续深入，同时利用这些年编译器和编程语言领域的新成果，解决当时尚未解决的问题。

# 一、重新确定 Elite 的设计原则

按照你的优先级，我建议确立以下八条设计原则。

| 优先级 | 设计原则 | 对实现的约束 |
|---|---|---|
| P0 | 通用系统编程 | 能独立开发操作系统、编译器、数据库、图形引擎 |
| P1 | 语言特性库化 | 大多数语言特性可以独立实现、导入和组合 |
| P2 | 统一元编程 | 类型、代码、语法、语义均可由程序操作 |
| P3 | 裸机兼容 | 无强制运行时、无强制堆分配、无强制 GC |
| P4 | DSL 适应性 | 支持局部语法、语义及领域优化 |
| P5 | 可扩展安全性 | 库作者可以声明并检查使用约束 |
| P6 | 动态代码生成 | 支持运行时特化、动态编译和代码替换 |
| P7 | 并行编程 | 支持数据并行、任务并行和并发安全检查 |

其中有一条贯穿整个语言的原则，我认为应该单独提出来：

> **任何高级抽象，都应当能够追溯到其底层的表示、执行方式和资源开销。**

例如，使用一个对象时，开发者应该能够查询它的实际内存布局、分配方式、复制行为、析构行为。使用一个泛型时，应该能够知道它生成了多少份代码。

这对一门系统编程语言尤其重要。

---

# 二、类型系统：将类型、存储和所有权分离

你现在的类型设计中，实际上涉及五个不同维度。

| 维度 | 回答的问题 |
|---|---|
| Type | 它是什么 |
| Layout | 它在内存中如何排列 |
| Storage | 它存储在哪里 |
| Ownership | 谁负责它的生命周期 |
| Permission | 谁可以访问和修改它 |

我建议让这五个维度尽量正交。

例如：

```elite
struct Image {
    uint32 width;
    uint32 height;
    uint8[] pixels;
}
```

`Image` 描述的是逻辑结构。

而它可以有不同的使用方式。

```elite
Image image;
Image* owned_image;
borrow Image view;
Rc<Image> shared_image;
Gc<Image> managed_image;
```

这里的语法仅为设计示意。

这个分离可以避免未来每引入一种内存管理方法，就需要重新构建一套类型系统。

## 2.1 强类型与弱类型

你提出的弱类型实现方式，在术语上更接近 **动态类型值（Dynamic Value）**。

强类型与静态类型实际上是两个不同的维度。Elite 完全可以拥有严格的静态类型系统，同时提供动态类型能力。

例如：

```elite
dynamic x = 123;
dynamic y = "hello";

x = [1, 2, 3];

dynamic obj = {
    name: "Elite",
    version: 1
};
```

可以通过标准库中的 `Dynamic` 类型实现。

```elite
enum Dynamic {
    Null,
    Bool(bool),
    Integer(int64),
    Float(double),
    String(string),
    Array(Array<Dynamic>),
    Object(Map<string, Dynamic>),
    External(Any)
}
```

动态对象系统提供：

- 动态字段访问
- 动态方法调用
- 运行时类型检查
- 自动装箱和拆箱
- JSON 等数据结构映射
- 脚本语言接口

但从动态值回到静态值时，需要存在明确的检查过程。

```elite
dynamic value = getConfig();

int32 count = value.as<int32>()?;
```

可以把动态类型相关的运行时支持完全放入可选库中。

这样，编写配置文件或脚本 DSL 时拥有接近 JavaScript、Python 的便利性，编写裸机程序时则不需要承担这部分成本。

---

# 三、`entry` 是一个值得保留并深入发展的设计

我很喜欢你提出的 `entry` 概念。

它实际上涉及一个比较底层的问题：

**对象的逻辑起始地址与物理分配起始地址是否必须相同？**

例如，一个带有长度信息的数组：

```text
物理内存

┌──────────┬──────────┬─────────────────────────┐
│ Capacity │ Length   │ Data                    │
└──────────┴──────────┴─────────────────────────┘
↑                     ↑
Allocation Base       Entry
```

传统语言一般由库手动完成这种地址转换。

Elite 可以直接在类型系统中描述它。

```elite
struct Buffer {
    const usize capacity;
    usize length;

    entry:
    uint8[capacity] data;
}
```

从而允许：

```elite
Buffer buffer = allocateBuffer(1024);

c_write(fd, buffer.entry, buffer.length);
```

这类设计非常适合：

- 网络数据包
- 变长结构体
- 图像缓冲区
- 数组
- 字符串
- 文件格式
- 内存分配器
- C 语言兼容接口

它与 Linux 内核的 `container_of`、C 的 Flexible Array Member、某些字符串和对象头布局都有关系。

我建议将 `entry` 进一步定义为一种正式的**布局投影（Layout Projection）**能力。

```elite
comptime {
    Type.sizeOf(Buffer);
    Type.alignOf(Buffer);
    Type.entryType(Buffer);
    Type.offsetOf(Buffer, .data);
}
```

但需要处理几个重要问题：

1. 如何从入口地址恢复原始分配地址？
2. 如果入口偏移量是动态计算的，如何恢复？
3. 外部 C 函数返回一个内部指针后，是否仍然携带所有权？
4. 是否允许一个结构体具有多个不同用途的入口？
5. 暴露入口地址以后，对象是否还能够移动？

尤其是动态偏移的情况下，仅凭一个裸指针通常无法恢复原始对象。因此，建议保留完整对象的身份和所有权信息，将入口指针作为一种可受约束的借用。

## 3.1 字符串设计

你提出的字符串实际上已经采用了 Small String Optimization（SSO）的思路。

在典型的 64 位系统中，可以利用 16 字节表示两种字符串。

```text
Short String

┌──────────┬──────────────────────────────┐
│ Tag+Len  │ Inline Data                  │
│ 1 byte   │ 15 bytes                     │
└──────────┴──────────────────────────────┘

Long String

┌───────────────────┬────────────────────┐
│ Length + Tag      │ Pointer            │
│ 8 bytes           │ 8 bytes            │
└───────────────────┴────────────────────┘
```

这里需要修正原设计中的几个细节。

- 两种布局必须在共同位置保存可靠的模式标志。
- C/C++ 位域的物理排列不能直接作为跨平台 ABI 保证。
- 如果要求末尾有 `\0`，15 字节内联区域最多存储 14 字节有效内容。
- 长字符串的数据指针和短字符串的内联数据需要不同的入口计算方式。
- 内联字符串移动后，原来的数据地址可能失效。

特别是最后一点，直接影响 `entry`、移动语义以及 C 接口之间的组合。

我建议区分几种字符串类型：

| 类型 | 语义 |
|---|---|
| `string` | 默认不可变字符串 |
| `String` | 拥有存储的字符串 |
| `StringView` | 借用的字符串视图 |
| `CString` | 保证以零结尾的兼容字符串 |
| `StringBuilder` | 可增长的字符串构造器 |

具体如何命名可以后续讨论。

---

# 四、变长结构体可能成为 Elite 非常有特色的能力

你提出的这个例子尤其有意思：

```elite
struct Data {
    const int size, k;

    int[size] data;
    float[max(k, 10)] sec2;
}
```

传统 C 只允许有限形式的尾部变长数组，而这里允许多个字段根据对象自身的不可变字段决定大小。

这可以理解为一种有限的 **Dependent Layout（依值布局）**。

例如：

```elite
struct Image {
    const uint32 width;
    const uint32 height;
    const uint8 channels;

    uint8[width * height * channels] pixels;
}
```

或者直接描述网络数据包：

```elite
struct Packet {
    uint16 type;
    const uint16 payload_size;

    uint8[payload_size] payload;
    uint32 checksum;
}
```

编译器可以自动计算字段地址。

```text
offset(payload)  = 4

offset(checksum) =
    alignUp(4 + payload_size, 4)
```

这对于数据库、文件格式、EDA 中的紧凑数据结构、序列化系统都非常有价值。

但这里应区分两类类型：

```elite
sizeof(Image)
```

以及：

```elite
sizeof(image)
```

前者可能没有固定结果，后者可以根据具体对象计算。

建议在类型系统中明确区分：

- `Sized`：编译时具有固定大小。
- `DynamicSized`：大小由实例决定。
- `Layout`：计算大小、对齐和字段偏移的规则。

并且施加一些基础约束：

1. 布局依赖的字段初始化后不可修改。
2. 布局表达式必须具有明确且受限的副作用。
3. 所有大小计算必须检查整数溢出。
4. 字段依赖必须无环。
5. 从外部字节流构造对象时必须验证长度和对齐。
6. 允许显式选择自然对齐、紧凑布局及字节序。

这里甚至可以发展出专门的二进制数据描述库，直接在 Elite 中实现类似 Kaitai Struct 的能力。

---

# 五、数组系统

你对连续多维数组和数组的数组进行区分，我认为非常合理。

```elite
float[] matrix = new float[15, 10];
```

连续存储：

```text
┌───────────────────────────┐
│ Shape = [15, 10]          │
│ Stride = [10, 1]          │
├───────────────────────────┤
│ 0  1  2  3  ...  9       │
│ 10 11 12 13 ... 19       │
│ ...                       │
│ 140 ...           149     │
└───────────────────────────┘
```

而：

```elite
float[][] rows = new float[15][10];
```

可以拥有独立的行对象。

```text
rows
 ├── Row 0  → [10 elements]
 ├── Row 1  → [10 elements]
 ├── Row 2  → [10 elements]
 ...
 └── Row 14 → [10 elements]
```

我建议进一步引入 Shape 和 Stride 的概念。

```elite
matrix.shape;     // [15, 10]
matrix.stride;    // [10, 1]
matrix.length;    // 150
matrix.rank;      // 2
```

这样可以自然支持：

```elite
matrix[3, 2];
matrix[32];

matrix[2:5, 3:8];
matrix.transpose();
matrix.reshape(10, 15);
```

其中切片和转置在适当情况下只需要创建一个新的视图，无须复制底层数据。

这对数值计算、图形引擎、机器学习、EDA 都很实用。

同时，维度也可以成为编译时类型信息：

```elite
Matrix<float, 4, 4> transform;
Vector<float, 4> position;

let result = transform * position;
```

由编译器检查维度是否满足矩阵乘法规则。

这同时验证了类型计算、泛型、运算符扩展和 DSL 语义检查能力。

---

# 六、指针、所有权和移动语义

这一部分我认为是整个语言设计中最需要谨慎推敲的地方。

## 6.1 默认值的物理表示

你提出：

```elite
struct DataSet {
    int k;
    *string data;
}
```

其中前置 `*` 强制内联存储，而：

```elite
struct DataSet {
    int k;
    string data;
}
```

允许编译器自行决定内联还是间接存储。

这个思路很适合优化，但存在一个需要解决的矛盾。

系统编程要求开发者能够预测：

- `sizeof`
- `alignof`
- 字段偏移
- 是否发生堆分配
- 地址稳定性
- ABI 兼容性

如果物理表示依赖整个程序的使用方式，那么修改一个函数就可能改变另一个模块的数据布局。

我建议引入三种布局策略。

```elite
@layout(C)
struct DataSet {
    int k;
    string data;
}
```

```elite
@layout(auto)
struct DataSet {
    int k;
    string data;
}
```

```elite
@layout(packed)
struct DataSet {
    int k;
    string data;
}
```

其中：

| 策略 | 行为 |
|---|---|
| C | 遵守目标平台的 C ABI 布局规则，字段类型也须兼容 |
| auto | 允许编译器在语义和接口约束内优化布局 |
| packed | 显式控制紧凑布局 |

对于导出接口、裸机、硬件寄存器、共享内存等场景，布局应当稳定。

对于模块内部对象，可以允许更多优化，包括逃逸分析、标量替换、栈分配和分配消除。

## 6.2 `=` 与 `:=`

你设计的两种赋值方式值得保留。

```elite
a = b;    // 复制或普通赋值
a := b;   // 所有权转移
```

显式移动有一个非常大的优点，就是在阅读代码时能够看到资源生命周期发生了变化。

例如：

```elite
File a = open("a.txt");
File b = open("b.txt");

a := b;
```

其语义可以定义为：

```text
1. 准备获取 b 的资源
2. 释放 a 当前拥有的资源
3. 将资源转移给 a
4. 将 b 标记为已移动
```

此后：

```elite
b.write("hello");   // 编译错误
```

重新初始化后可以恢复使用：

```elite
b = open("c.txt");
```

我建议进一步明确：

| 类型 | `=` | `:=` |
|---|---|---|
| 基本值 | 复制 | 复制，可警告 |
| 可复制结构体 | 复制 | 移动 |
| 独占资源 | 禁止隐式复制 | 移动 |
| 引用计数对象 | 增加引用计数 | 转移引用 |
| 借用对象 | 复制借用，遵守权限 | 根据借用类别处理 |
| GC 对象 | 复制托管引用 | 可定义为消费当前绑定 |

除了移动以外，还需要解决借用问题。

```elite
let file = open("data.txt");

read(file);
write(file);
close(file);
```

如果每次传递参数都转移所有权，那么普通函数调用将非常繁琐。

因此最好让函数签名描述参数的使用方式。

```elite
func read(borrow File file);
func write(mut File file);
func close(move File file);
```

这部分可以参考 Rust、Swift 的 ownership、C++ 的值类别，以及线性类型和仿射类型研究。

## 6.3 RTTI 和 RAII

你提到的类似 RTTI 的资源管理，我理解你更可能指的是 RAII。

- RTTI 是运行时类型信息。
- RAII 是通过对象生命周期管理资源。

Elite 可以同时提供这两种能力，但应彼此独立。

RAII 可以作为默认资源管理模型，RTTI 则按需生成，从而避免裸机程序承担不必要的运行时成本。

---

# 七、GC 和引用计数作为外部库

我赞同这个方向。

理想情况下，Elite 可以支持不同的内存管理后端。

```elite
let a = new(heap) Object();
let b = new(arena) Object();
let c = new(gc) Object();
let d = new(pool) Object();
```

甚至：

```elite
let image = new(gpu.memory) Image();
```

不过，GC 的实现比维护一个托管指针表更加复杂。

如果所有引用关系都使用弱引用，就很难正确判断哪些对象仍然存活。

建议区分：

```elite
Gc<T>
GcRoot<T>
GcWeak<T>
```

- `GcRoot` 表示从托管堆外部进入的存活根。
- `Gc` 表示对象之间可追踪的强引用。
- `GcWeak` 表示不保持对象存活的弱引用。

这里有几种可以选择的实现方式：

| 方法 | 优点 | 代价 |
|---|---|---|
| 显式 Root 注册 | 容易实现为库 | 注册和注销成本 |
| Shadow Stack | 不必扫描任意栈内存 | 需要维护额外结构 |
| Stack Map | 精确识别活跃引用 | 需要编译器合作 |
| Handle Table | 容易支持对象移动 | 增加间接访问 |
| 保守式 GC | 接入相对简单 | 可能错误保留对象 |

我的建议是，允许 GC 作为库实现，同时让编译器开放必要的底层能力，例如对象追踪描述、活跃引用信息、写屏障插入和安全点生成。

这本身就是「语言特性库化」非常重要的验证案例。

---

# 八、编译期系统：Elite 真正的核心

你提出的两阶段语法分析模型，是我认为整个设计中最值得继续研究的部分之一。

实际上，它与 Rust Token Tree、Lisp Reader、Racket Syntax Object 和 Lean 的可扩展解析器存在一些共同思路。

## 8.1 第一阶段：结构化 Token Tree

例如：

```elite
func calculate(int a, int b) -> int {
    return a + b * 2;
}
```

第一阶段先生成：

```text
Sequence
├── func
├── calculate
├── Group ()
│   ├── int a
│   ├── ,
│   └── int b
├── ->
├── int
└── Group {}
    ├── return
    ├── a
    ├── +
    ├── b
    ├── *
    ├── 2
    └── ;
```

此时无需确定 `func` 究竟是关键字、宏还是用户自定义语法。

但保留：

- Token 类型
- 原始文本
- 文件位置
- 空白与注释
- 嵌套关系
- 来源信息

这使得后续 DSL 解析、格式化、错误定位和 IDE 支持成为可能。

## 8.2 第二阶段：动态注册语法规则

例如：

```elite
syntax function_decl {
    "func"
    $name:Identifier
    ($args:ParameterList)
    "->"
    $return:Type
    {$body:Statements}
}
```

控制流同样可以定义：

```elite
syntax if_statement {
    "if"
    $condition:Expression
    {$then:Statements}
    optional {
        "else"
        {$otherwise:Statements}
    }
}
```

进一步定义其行为：

```elite
expand if_statement(node, context) {
    let condition = context.check(node.condition, bool);

    return ir.branch(
        condition,
        context.expand(node.then),
        context.expand(node.otherwise)
    );
}
```

这种方式可以构建一个真正由库实现的控制流系统。

## 8.3 你提出的前缀树匹配

你设想的方式可以发展成一种动态语法分派机制。

```text
Root
 ├── func
 │    └── Identifier
 │         └── Group()
 │              ├── ->
 │              └── Group{}
 │
 ├── if
 │    └── Expression
 │         └── Group{}
 │
 └── struct
      └── Identifier
           └── Group{}
```

它非常适合用于快速选择候选语法规则。

但对于以下问题，仅凭前缀树还不够：

- 中缀运算符优先级
- 递归表达式
- 左递归
- 可选语法
- 上下文相关的歧义
- 不同库定义的同名运算符
- 错误恢复

我建议采用混合方案。

| 语法部分 | 建议算法 |
|---|---|
| 界符分组 | Token Tree |
| 语句与声明分派 | Trie / Decision Tree |
| 表达式 | Pratt Parser |
| 复杂局部语法 | Parser Combinator / PEG |
| 特殊 DSL | 自定义 Parser |
| 名称与类型歧义 | Elaboration |

这样既能保留动态增加规则的便利，又不必让单一算法处理所有语法问题。

还有一个关键点。你提到第二阶段已经构建好符号表和类型系统，这对于前向声明和语法扩展本身可能产生循环依赖。

可以进一步拆成：

```text
Token Tree
    ↓
模块与 import 扫描
    ↓
加载语法扩展
    ↓
声明头解析
    ↓
建立符号索引
    ↓
函数体与表达式解析
    ↓
名称解析与类型推导
    ↓
语义展开
```

对于互相依赖的部分，通过延迟查询、依赖图和循环检测来处理。

---

# 九、让编译时编程拥有完整的结构化能力

我认为 Elite 可以将以下对象全部暴露给编译时程序。

```elite
Token
TokenTree
Syntax
Expression
Statement
Declaration
Symbol
Scope
Type
Layout
Function
Module
ControlFlowGraph
IR
```

于是，普通函数就可以在编译时操作它们。

```elite
comptime func generateGetter(T: Type) -> Syntax {
    let result = Syntax.block();

    for field in T.fields {
        result.append(quote {
            func get_$(field.name)() -> $(field.type) {
                return self.$(field.name);
            }
        });
    }

    return result;
}
```

使用时：

```elite
@derive(Getter)
struct Person {
    string name;
    int age;
}
```

更深入一些，可以直接进行调用检查。

```elite
@check_call
comptime func checkDraw(call: Call, ctx: Analysis) {
    let device = call.receiver;

    if !ctx.proven(device, Ready) {
        ctx.error(
            call.location,
            "Device must be initialized before drawing."
        );
    }
}
```

但我建议不要将所有编译时动作都混合成一种宏。

需要区分不同阶段允许访问的信息。

| 阶段 | 输入 | 输出 |
|---|---|---|
| Reader | 原始字符 | Token Tree |
| Parser | Token Tree | Syntax |
| Macro | Syntax | Syntax |
| Elaborator | Syntax、环境 | Typed IR |
| Checker | Typed IR | 诊断、分析事实 |
| Transformer | IR | IR |
| Backend | Low-level IR | 目标代码 |

这些阶段可以使用同一种 Elite 语言进行编写，但具有不同的接口和权限。

这可以让用户编写的编译器扩展具有明确的组合顺序。

---

# 十、代码自修改与动态 Template

这部分非常有意思，而且我认为它可以和你的编译时元编程系统统一设计。

你想实现的能力，在研究领域中涉及：

- Multi-stage Programming
- Partial Evaluation
- Runtime Specialization
- Dynamic Code Generation
- JIT Compilation
- Adaptive Optimization
- Staged Computation

## 10.1 一个实际例子

假设我们编写一个图像处理函数。

```elite
func process(
    Image image,
    bool gamma,
    bool blend,
    bool clamp
) {
    for pixel in image {
        if gamma {
            applyGamma(pixel);
        }

        if blend {
            applyBlend(pixel);
        }

        if clamp {
            applyClamp(pixel);
        }
    }
}
```

三个布尔参数存在八种组合。

如果全部使用静态模板实例化，可能产生八份不同实现。

当配置增加到十个时，理论组合数量就已经达到 1024 种。

但是一个程序运行过程中，可能只会使用其中三四种。

因此可以支持：

```elite
let renderer = specialize(
    process,
    gamma = true,
    blend = false,
    clamp = true
);
```

运行时生成等价于：

```elite
func specialized_process(Image image) {
    for pixel in image {
        applyGamma(pixel);
        applyClamp(pixel);
    }
}
```

之后可以缓存生成结果。

这种设计特别适合：

- 软件渲染器
- 数据库查询执行
- 正则表达式
- 图像处理
- 模拟器
- 数值计算
- EDA 仿真
- 序列化与反序列化

## 10.2 统一不同阶段的特化

我认为 Elite 可以允许同一个函数具备多种实例化策略。

```elite
@specialize(compiletime)
```

```elite
@specialize(runtime)
```

```elite
@specialize(adaptive)
```

```elite
@specialize(never)
```

| 策略 | 行为 |
|---|---|
| compiletime | 编译阶段生成特化代码 |
| runtime | 首次使用时生成 |
| adaptive | 根据实际调用频率决定 |
| never | 始终使用通用实现 |

这样可以把类型特化和值特化统一起来。

```elite
specialize(sort, T = int32);
specialize(renderer, quality = High);
specialize(matrixMultiply, N = 4);
```

## 10.3 如何处理 Basic Block 和寄存器问题

你当年已经意识到了直接复制机器码的困难。

一个基本块通常依赖：

- 入口的活跃寄存器
- 出口的活跃寄存器
- 栈帧布局
- 跳转目标
- 重定位信息
- 调用约定
- 异常展开信息
- 编译器优化假设

所以我建议 Elite 将动态代码构造的主要操作对象放在具有明确语义的 IR 层。

```text
                 Elite Source
                      │
                      ▼
                  Typed IR
                      │
              ┌───────┴────────┐
              ▼                ▼
       Static Specialize   Runtime Specialize
              │                │
              ▼                ▼
         Optimization       Optimization
              │                │
              ▼                ▼
          Native Code        JIT Code
```

通过重新生成和验证代码，可以重新计算控制流、数据流和寄存器分配。

对于需要极低编译延迟的场景，还可以研究预编译代码片段技术。

非常值得关注的一项研究是：

**Copy-and-Patch Compilation: A Fast Compilation Algorithm for High-Level Languages and Bytecode**，2021。

它与你提出的二进制 Template 思路相当接近。预先生成许多带有待填充位置的机器码模板，在运行时进行选择、复制和补全。

CPython 3.13 引入的实验性 JIT 也采用了这类技术。

这个方向值得单独开一个研究专题。

## 10.4 裸机与动态编译的兼容

动态代码生成应当成为可选能力。

```elite
import runtime.jit
```

如果目标平台是微控制器、禁止动态执行代码的系统，或者对实时性有严格要求的设备，可以选择：

- 完全静态特化
- 预生成有限的实现
- 通用函数回退
- 编译期禁止动态特化

从而避免第七项目标影响第四项目标。

---

# 十一、一个可能统一整个 Elite 的理论模型

随着你补充这些设计，我越来越觉得，Elite 可以围绕三个一等概念展开。

## Type —— 类型

描述数据以及数据必须满足的性质。

```elite
Type<int32>
Type<Image>
Type<Vector<float, 4>>
```

## Code —— 代码

描述一段尚未执行的计算。

```elite
Code<int32>
Code<func(int32) -> int32>
```

## Value —— 值

描述已经存在的数据。

```elite
int32
Image
Vector<float, 4>
```

然后定义它们之间的转换关系。

```text
                  Type
                    │
              构造 / 推导
                    │
                    ▼
                   Code
                    │
              编译 / 求值
                    │
                    ▼
                  Value
```

同时允许在满足阶段和类型限制的情况下反向构造。

```elite
typeOf(value)
quote { expression }
evaluate(code)
compile(code)
specialize(code, parameters)
reflect(type)
```

比如：

```elite
func makeAdder(n: int) -> Code<func(int) -> int> {
    return quote {
        func(x: int) -> int {
            return x + $(n);
        }
    };
}
```

编译时使用：

```elite
comptime let add5 = compile(makeAdder(5));
```

运行时使用：

```elite
let addN = jit.compile(makeAdder(input()));
```

这两个场景可以共用同一套代码构造机制。

这里还需要解决代码的作用域、变量捕获、阶段安全、类型验证等问题，可以参考 [MetaOCaml](https://okmij.org/ftp/ML/MetaOCaml.html) 的 Typed Staging 研究。

---

# 十二、Elite 与其他语言的关系

如果从技术路线来看，我会将 Elite 的不同部分与以下语言和项目进行比较。

| 项目 | Elite 可以吸收的思想 |
|---|---|
| C | 内存布局、ABI、底层可控性 |
| C++ | RAII、零开销抽象、值语义 |
| Rust | 所有权、借用、资源安全 |
| Zig | 类型计算、显式分配器、裸机编程 |
| D | 编译时执行、反射、Mixin |
| Nim | AST 元编程 |
| Racket | 语言模块、卫生宏 |
| Lean 4 | 可扩展语法和语义展开 |
| SugarJ | 语法库化 |
| Terra | 多阶段系统编程 |
| MetaOCaml | 类型安全的代码生成 |
| Julia | 基于类型的特化、生成函数 |
| MLIR | 多层次、领域相关的 IR |
| Koka | 副作用描述 |
| MPS | 多维度代码展示 |
| LLVM ORC | 动态编译基础设施 |

但我不建议将这些语言的特性逐个搬进 Elite。更重要的是找到能够实现这些特性的少数基础机制。

---

# 十三、如果今天重新启动 Elite 项目

我建议首先区分哪些能力必须由编译器核心提供，哪些可以由语言库构建。

| 功能 | Core | Library |
|---|:---:|:---:|
| 基础 Token Tree | ✓ | |
| 语法规则注册 | ✓ | |
| 基础类型系统 | ✓ | |
| 物理内存布局 | ✓ | |
| 生命周期基础规则 | ✓ | |
| 编译时执行 | ✓ | |
| 代码与类型反射 | ✓ | |
| 基础 IR 及验证 | ✓ | |
| Native ABI | ✓ | |
| 标准控制流语法 | | ✓ |
| 类与继承 | | ✓ |
| 泛型便利语法 | | ✓ |
| 字符串与容器 | | ✓ |
| 动态对象系统 | | ✓ |
| 引用计数 | | ✓ |
| GC | 核心提供必要接口 | ✓ |
| 协程 | 核心提供必要接口 | ✓ |
| 状态机 | | ✓ |
| SQL DSL | | ✓ |
| 运行时特化 | 核心提供必要接口 | ✓ |
| AOP | | ✓ |

这张表可以作为后续架构讨论的起点。

我认为，Elite 最漂亮的成果之一，将是它自己的标准语言也通过库来构建。

例如：

```elite
import elite.core
import elite.syntax.standard
import elite.types.standard
import elite.controlflow
import elite.generics
import elite.ownership
```

而开发某个领域的语言时：

```elite
import elite.core
import elite.types.standard
import elite.controlflow
import hardware.verilog
import hardware.timing
import hardware.simulation
```

就可以构建一种拥有硬件描述、时序检查、仿真能力，同时可以使用普通系统编程设施的语言。

---

# 十四、我认为最值得坚持的设计

回看你这些年前的设计，我认为其中有五个非常值得保留的原创探索方向。

1. **结构体入口 `entry` 与依值布局。** 让数据的逻辑结构和物理表示拥有更丰富的描述能力。
2. **显式转移赋值 `:=`。** 使资源所有权的变化在源代码中清晰可见。
3. **基于嵌套结构和动态规则的二阶段解析。** 为语法库化提供基础。
4. **编译时与运行时共享元编程系统。** 统一静态代码生成和动态特化。
5. **编译器特性自身可以被普通程序实现。** 使编程语言能够通过库进行长期演化。

其中，第四点尤其值得重新思考。它可以将你当年看似独立的宏、模板、DSL、JIT、自修改代码、AOP、代码生成器等需求统一到同一套多阶段编程模型下。

**Elite 最终可以拥有一个很小、稳定、能够直接面向硬件的核心，以及一个完全由 Elite 自身编写、可以不断扩展的语言生态。**

我认为这是一个值得作为长期目标继续推进的架构方向。

---

<a id="R3"></a>

## R3　运行时模板

我认为这部分设计可以成为 Elite 在泛型编程和运行时系统方面最有价值的探索之一。尤其是结合你此前提出的类型计算、动态布局、编译时计算和代码自修改，可以构建出一套相当统一的类型与代码生成模型。

你实际上提出了一个非常值得研究的问题：

> **泛型函数的类型参数，究竟需要在什么时候确定？类型信息能否像普通函数参数一样，在编译期、链接期、加载期和运行期之间自由传递？**

传统的泛型实现往往由语言设计者提前决定采用哪种策略，而 Elite 可以考虑将这种选择权开放出来。

# 一、为什么 C/C++ 编译后不能保留类型元数据？

实际上完全可以，只是 C/C++ 没有提供一套统一、完整、可供程序直接操作的运行时元数据系统。

现有编译系统中已经存在大量类似机制。

| 机制 | 保存的信息 | 局限性 |
|---|---|---|
| C++ RTTI | 类型身份、部分继承关系 | 缺少完整字段和方法描述 |
| DWARF | 类型、变量、位置、调用栈 | 面向调试，运行时使用不便 |
| PDB | Windows 调试符号和类型信息 | 依赖额外工具和文件 |
| ELF Symbol Table | 符号、地址、大小 | 缺少完整语言语义 |
| BTF | 紧凑的类型和函数信息 | 主要面向 Linux 内核生态 |
| Objective-C Runtime | 类、方法、成员、协议 | 依赖其对象模型 |
| Swift Runtime Metadata | 类型布局、泛型、协议实现 | 与 Swift ABI 和运行时绑定 |
| .NET Metadata | 类型、方法、泛型、程序集 | 依赖 CLR 体系 |

其中，我尤其建议研究 **Swift ABI 和 Linux BTF**。前者与你的动态泛型设想高度相关，后者则展示了如何以比较紧凑的形式保存原生程序的类型信息。

- [Swift ABI — Type Metadata](https://github.com/swiftlang/swift/blob/main/docs/ABI/TypeMetadata.rst)
- [Swift ABI — Generic Signatures](https://github.com/swiftlang/swift/tree/main/docs/ABI)
- [Linux BPF Type Format](https://docs.kernel.org/bpf/btf.html)

Elite 完全可以将运行时类型信息设计成编译器的一项基础输出能力。

## 1.1 将元数据作为可裁剪的独立内容

以 ELF 为例，可以考虑生成以下逻辑分区。

```text
Executable
├── .text
├── .rodata
├── .data
├── .bss
│
├── .elite.types
├── .elite.fields
├── .elite.methods
├── .elite.generics
├── .elite.attributes
├── .elite.layout
├── .elite.ir
└── .elite.source
```

其中不同分区可以根据实际需求保留。

| Section | 内容 | 使用场景 |
|---|---|---|
| `.elite.types` | 类型身份、大小、对齐 | 动态类型 |
| `.elite.fields` | 字段名称、类型、偏移 | 反射、序列化 |
| `.elite.methods` | 方法签名和调用入口 | 脚本绑定 |
| `.elite.generics` | 泛型参数及约束 | 动态模板 |
| `.elite.attributes` | 用户定义属性 | 框架、AOP |
| `.elite.layout` | 布局计算规则 | 动态类型构造 |
| `.elite.ir` | 可再编译的中间表示 | 运行时特化 |
| `.elite.source` | 源码关联信息 | 调试、分析、AI |

这里最重要的是支持**细粒度裁剪**。

例如：

```elite
struct Position {
    float x;
    float y;
    float z;
}
```

如果程序只使用：

```elite
sizeof(Position)
```

那么结果可以直接折叠为编译时常量，最终程序不需要保留 `Position` 的运行时描述。

如果使用：

```elite
let t = runtime.typeOf(position);

for field in t.fields {
    print(field.name);
}
```

编译器才需要保留对应的信息。

还可以显式要求：

```elite
@reflect(fields, methods)
struct Position {
    float x;
    float y;
    float z;
}
```

对于跨模块动态发现的类型，则显式声明：

```elite
@export_type
struct Position {
    // ...
}
```

实现时需要将元数据拆分到可以独立回收的链接单元，并建立引用依赖关系，利用 linker garbage collection 对无用部分进行删除。

仅仅把所有元数据放入一个独立 section，还不足以实现逐类型裁剪。同时，通过字符串查找、插件注册等方式访问的类型，需要明确声明保留范围。

这样可以让 Elite 的反射能力适应从裸机程序到大型应用的不同需求。

---

# 二、动态模板：将泛型实例化推迟到运行时

回到你提出的例子。

```elite
template<class T, class K>
struct A {
    K index;
    T data;
}
```

传统 C++ 在实例化时确定完整布局。

```elite
A<double, int32>
A<float, int64>
A<int8, int16>
```

每一个实例都会得到自己的具体类型布局。

但是泛型函数的实现，未必需要为每个实例复制一遍。

## 2.1 动态计算字段偏移

你提出：

```elite
this + K.size
```

这里还需要考虑内存对齐。

例如：

```elite
A<double, int32>
```

在常见的 64 位 ABI 下：

```text
Offset    Size
0         4       index
4         4       padding
8         8       data

Total             16
```

通用情况下可以计算：

```elite
index_offset = 0;

data_offset = alignUp(
    K.size,
    T.alignment
);

alignment = max(
    K.alignment,
    T.alignment
);

size = alignUp(
    data_offset + T.size,
    alignment
);
```

这实际上意味着，泛型类型可以被理解为一个布局计算函数。

```elite
func A(T: Type, K: Type) -> Type {
    let result = StructBuilder();

    result.addField("index", K);
    result.addField("data", T);

    return result.build();
}
```

如果传入的是编译时类型，那么可以在编译时完成计算。

如果传入的是运行时类型，那么可以在运行时完成计算。

这与此前讨论的类型作为一等值，可以自然地统一起来。

## 2.2 一个很重要的优化：每个类型实例只计算一次布局

对于你担心的运行时计算开销，我认为可以首先引入类型实例缓存。

```elite
let A1 = A(int32, float);
let A2 = A(int32, float);
```

在类型身份及构造环境相同的条件下：

```elite
A1 == A2
```

两个变量可以引用同一个类型描述对象。

```text
Generic Type A<T, K>
          │
          ▼
    Type Instance Cache
          │
          ├── A<int32, float>
          │     ├── size
          │     ├── alignment
          │     ├── index_offset
          │     ├── data_offset
          │     └── operations
          │
          └── A<double, int32>
                ├── size
                ├── alignment
                ├── index_offset
                ├── data_offset
                └── operations
```

泛型函数可以简化成：

```elite
func memberFunction(
    this: RawPointer,
    type: TypeMetadata
) {
    let data = this + type.dataOffset;

    // ...
}
```

此时每次访问只需要读取已经计算好的偏移量。

甚至可以将偏移提前到循环之外。

```elite
let offset = type.dataOffset;
let stride = type.size;

for i in 0..count {
    let data = base + i * stride + offset;
}
```

这种方法已经能够解决相当一部分运行时泛型的性能问题，并不需要引入 JIT。

---

# 三、值得重点研究的现有泛型实现

你提出的方案与一些现代语言已经使用的泛型实现技术存在非常有价值的联系。

## 3.1 Swift：运行时类型元数据和 Witness Table

Swift 可能是最值得参考的项目。

例如：

```swift
func identity<T>(_ value: T) -> T {
    return value
}
```

Swift 可以生成共享的泛型函数实现，通过额外传入类型元数据获取类型的实际信息。

其中一个关键机制是 **Value Witness Table**。

它可以描述一个类型的：

- 大小
- 对齐
- 步长
- 初始化
- 复制
- 移动
- 销毁

例如，一个泛型函数想复制一个未知类型的对象，可以通过对应的类型操作表完成。

```elite
T.operations.copy(destination, source);
```

如果泛型还要求某种接口能力，则可以传入对应的协议实现表。

这种方式允许泛型函数拥有共享实现，同时编译器仍然可以为热点类型生成特化版本。

这与你的设想非常接近。

## 3.2 Go：GC Shape 和 Dictionary

Go 1.18 引入泛型时采用了一种混合实现策略。

相关设计：

[Go Generics Implementation — Dictionaries and GC Shape Stenciling](https://go.googlesource.com/proposal/+/master/design/generics-implementation-dictionaries-go1.18.md)

核心思想之一是，让具有相同 GC Shape 的部分类型共享代码，并通过 Dictionary 传入额外的类型相关信息。

这对于 Elite 很有启发。

例如：

```elite
Vector<User*>
Vector<Image*>
Vector<Window*>
```

三个类型在语言语义上不同，但其中不少底层操作具有相同的机器表示。

如果这些操作所依赖的 ABI、资源管理方式和其他语义也兼容，就可以共享实现。

## 3.3 .NET：Shared Generics

.NET 泛型也采用了共享代码和独立特化相结合的策略。

很多引用类型的泛型实例可以共享实现，而值类型通常需要更多独立的代码生成。

结合 JIT 和运行时类型信息，可以在运行时完成泛型实例化。

## 3.4 各种方案的比较

| 方案 | 代码体积 | 编译成本 | 运行成本 | 动态类型支持 |
|---|---|---|---|---|
| C++ 模板实例化 | 可能较大 | 较高 | 通常低 | 弱 |
| Rust 单态化 | 可能较大 | 较高 | 通常低 | 有限 |
| Java 类型擦除 | 较小 | 较低 | 可能有装箱等成本 | 部分支持 |
| Swift 共享泛型 | 可控 | 中等 | 可能有间接访问 | 较强 |
| Go Shape 共享 | 可控 | 中等 | 视操作而定 | 泛型运行时实例化有限 |
| .NET 泛型 | 视实例而定 | 分摊至运行时 | 视特化而定 | 强 |
| Elite 混合方案（设想） | 可调节 | 可调节 | 可调节 | 强 |

这些比较是架构层面的定性判断，具体性能需要通过基准测试验证。

---

# 四、我建议 Elite 提供五个层级的泛型实现

你提出的几种模板实现方式完全可以同时存在。

而且它们可以共享同一份泛型定义。

## Level 0：完全静态实例化

与 C++ 类似。

```elite
@specialize(static)
func sort<T>(Array<T> data) {
    // ...
}
```

优点：

- 静态字段偏移
- 可以内联具体类型操作
- 可以充分优化
- 不需要运行时元数据

适用于数学运算、裸机程序、高性能计算。

## Level 1：基于机器表示的共享实现

```elite
@specialize(shape)
func sort<T>(Array<T> data) {
    // ...
}
```

按照操作所需的机器表示进行分类。

例如：

```text
Pointer
Integer32
Integer64
Float32
Float64
Struct16
Struct32
DynamicSized
```

同一类别中语义兼容的操作共享代码，对类型特有的行为通过额外参数进行补充。

需要注意，具有相同大小的两种类型并不一定能够共享全部机器码。浮点寄存器、整数寄存器、析构行为、别名规则和调用约定都可能不同。

## Level 2：完全共享的动态泛型

```elite
@specialize(shared)
func sort<T>(Array<T> data) {
    // ...
}
```

通过运行时元数据描述类型。

```elite
func sort(
    data: RawPointer,
    length: usize,
    T: TypeMetadata,
    compare: Comparator
) {
    // ...
}
```

这种方式可以只有一份机器码。

适合：

- 容器管理
- 插件系统
- 序列化
- 通用对象操作
- 动态脚本接口
- 非热点函数

## Level 3：预编译模板的快速特化

这就是你提出的二进制 Template 思想。

编译器预先生成可特化的代码片段和必要的信息，在运行时根据具体类型完成有限的实例化。

从语言层面看：

```elite
@specialize(stencil)
func process<T>(T value) {
    // ...
}
```

这一方向对应的研究包括：

- Template-based Code Generation
- Copy-and-Patch Compilation
- Runtime Specialization
- Stencil-based JIT

值得重点阅读：

**Copy-and-Patch Compilation: A Fast Compilation Algorithm for High-Level Languages and Bytecode**，2021。

这种机制的目标是获得很低的运行时编译延迟，同时避免携带完整优化编译器。

它的主要限制是平台相关性、可进行的优化范围，以及代码片段之间的组合约束。

## Level 4：完整的运行时特化

```elite
@specialize(jit)
func process<T>(T value) {
    // ...
}
```

保留足够的 IR 信息，在运行时进行类型特化、常量传播、内联、控制流优化以及原生代码生成。

适合：

- 数据库查询
- 数值计算
- 渲染管线
- 模拟器
- EDA 算法
- 长期运行的服务程序

## 五种方法的关系

```text
                    Generic Function
                           │
          ┌────────────────┼────────────────┐
          │                │                │
     Static Type      Known Shape      Runtime Type
          │                │                │
          ▼                ▼                ▼
    Monomorphize      Shared Shape     Metadata-based
                                            │
                                 ┌──────────┴──────────┐
                                 ▼                     ▼
                           Fast Specialize       Optimizing JIT
```

我建议允许库作者给出默认策略，程序开发者和编译器根据构建目标进一步选择。

例如：

```elite
@specialize(auto)
func process<T>(T value) {
    // ...
}
```

编译配置可以选择：

```ini
[generics]
strategy = auto
prefer = size
runtime_specialization = false
```

或者：

```ini
[generics]
strategy = auto
prefer = performance
runtime_specialization = true
```

这些策略应当具有一致的语言语义。切换策略不应该改变程序可观察到的正确行为。

---

# 五、动态模板真正困难的部分是类型操作

字段地址计算实际上只是第一步。

假设有如下泛型函数：

```elite
func swap<T>(T* a, T* b) {
    T temp := *a;
    *a := *b;
    *b := temp;
}
```

如果运行时才知道 `T`，需要解决：

1. `temp` 应该分配多大的内存？
2. `temp` 需要怎样的对齐？
3. 如何移动一个 `T`？
4. 是否允许直接复制其字节？
5. 是否需要调用析构函数？
6. 是否需要更新 GC 的引用关系？
7. 是否包含不可移动的资源？

因此，类型元数据至少需要包含两类内容。

### 数据布局

```elite
struct TypeLayout {
    usize size;
    usize alignment;
    usize stride;

    bool fixedSize;
    bool trivialCopy;
    bool trivialMove;
    bool trivialDestroy;
}
```

### 类型操作

```elite
struct TypeOperations {
    InitFunction init;
    CopyFunction copy;
    MoveFunction move;
    DestroyFunction destroy;
}
```

然后组合成：

```elite
struct TypeMetadata {
    TypeId id;
    TypeLayout layout;
    TypeOperations operations;

    FieldInfo[] fields;
    MethodInfo[] methods;

    Type[] parameters;
}
```

这里是概念结构，实际实现可以将不同部分拆成按需存在的数据表。

泛型约束也可以进一步转换为具体的操作集合。

```elite
func max<T: Comparable>(T a, T b) -> T {
    return a > b ? a : b;
}
```

共享实现除了接收 `T` 的类型元数据，还接收 `Comparable<T>` 的实现信息。

```elite
struct ComparableWitness {
    CompareFunction compare;
}
```

这样，泛型函数就能够在不知道具体类型的情况下，正确操作对象。

这与前面讨论的所有权和资源管理系统可以直接结合。

---

# 六、动态类型的创建与销毁

你提到类型本身可以在运行时创建和销毁，我认为这里可以真正将 Elite 的类型计算系统推广到运行时。

例如：

```elite
func createRecord(schema: Schema) -> Type {
    let builder = StructBuilder();

    for field in schema.fields {
        builder.addField(
            field.name,
            field.type
        );
    }

    return builder.build();
}
```

然后：

```elite
let Employee = createRecord(schema);

let employee = Employee.create();

employee.set("name", "Alice");
employee.set("age", 30);
```

这里创建的对象完全可以具有连续、紧凑的原生内存布局。

```text
Employee Metadata
    name        offset 0
    age         offset 16
    salary      offset 24

Employee Instance
┌───────────────────┬──────────┬─────┬────────────┐
│ name              │ age      │ pad │ salary     │
└───────────────────┴──────────┴─────┴────────────┘
```

每个实例只需要按照具体类型的布局存储数据。

这与基于 Hash Table 的动态对象系统可以形成两种互补的动态能力。

| 类型 | 字段集合 | 内存布局 | 访问方式 |
|---|---|---|---|
| 静态结构体 | 编译时固定 | 编译时确定 | 静态偏移 |
| 动态构造类型 | 类型创建后固定 | 运行时确定 | 缓存偏移 |
| 动态对象 | 可随时改变 | 灵活 | 字典等机制 |

我认为中间这一类非常值得 Elite 重点支持。

它尤其适合具有大量相同结构实例的动态系统。

例如：

- 用户自定义数据库表
- 运行时加载的文件格式
- 游戏引擎组件
- EDA 元件模型
- 脚本定义的数据结构
- 网络协议 Schema
- 插件定义的对象

## 6.1 将动态字段访问提前解析

如果每次都通过字符串查找字段，性能依然有限。

可以允许：

```elite
let age = Employee.field<int32>("age");

for employee in employees {
    age.set(employee, 30);
}
```

字段解析只发生一次，并检查字段的实际类型。

后续访问可以利用缓存的偏移量，同时保留对所属类型的必要验证。

这在大量处理动态结构对象时，会比逐次 Hash 查找更有优势。

## 6.2 类型的生命周期

类型可以销毁意味着必须解决一个非常重要的问题。

```elite
let T = createType();

let obj = T.create();

destroy(T);

obj.doSomething();
```

此时 `obj` 的析构行为、字段布局、方法入口都可能已经失效。

因此，类型本身必须进入资源依赖系统。

```text
Module
  │
  ├── Type Metadata
  │      ├── Instances
  │      ├── Field Handles
  │      ├── Derived Types
  │      └── Generic Instances
  │
  └── Method Implementations
         └── Specialized Functions
```

一个运行时类型只有在其依赖者全部离开生命周期之后才可以安全回收。

我建议优先采用三种管理方式：

- 永久类型，跟随整个程序生命周期。
- 类型域，跟随插件或脚本环境统一释放。
- 引用管理类型，在没有使用者时回收。

对于相互引用的类型，可以通过类型域管理避免简单引用计数产生循环。

另外，运行时类型一旦完成构造，建议将其布局冻结。后续增加成员时生成新的类型版本，通过显式迁移处理旧对象。

这对于反射缓存、插件卸载、热更新和特化代码的正确性都很重要。

---

# 七、动态类型与 ECS、游戏引擎的结合

你之前提到 Elite 应当适合开发 3D 图形引擎。动态类型系统恰好与 ECS（Entity Component System）有非常强的关联。

例如：

```elite
struct Position {
    float x, y, z;
}

struct Velocity {
    float x, y, z;
}

struct Health {
    int value;
}
```

可以在运行时组合类型。

```elite
let Character = compose(
    Position,
    Velocity,
    Health
);
```

甚至：

```elite
let Character = compose(
    Position,
    Velocity,
    script.loadType("Combat")
);
```

组合后的类型可以选择不同的布局策略。

```elite
let entities = Array<Character>();
```

或者：

```elite
let entities = SoA<Character>();
```

对应：

```text
Array of Structures

[P V H] [P V H] [P V H] [P V H]


Structure of Arrays

[P P P P]
[V V V V]
[H H H H]
```

然后对特定操作进行运行时特化。

```elite
func update<T: Has<Position, Velocity>>(
    Array<T> objects,
    float dt
) {
    for obj in objects {
        obj.position += obj.velocity * dt;
    }
}
```

这可以让脚本系统定义数据结构，同时让性能敏感的部分继续使用紧凑布局和原生代码。

当然，SoA 下的对象引用、字段地址和借用语义需要相应地定义，不能直接假设每个逻辑对象都有连续地址。

这种能力对于 Elite 可能比传统的动态继承系统更有实际价值。

---

# 八、将编译时类型和运行时类型统一起来

我认为这里可以提出一个非常重要的语言设计原则：

> **类型构造应当具有统一的语义，而类型构造发生的阶段可以不同。**

例如下面的代码：

```elite
func Pair(T: Type, K: Type) -> Type {
    return struct {
        T first;
        K second;
    };
}
```

编译时：

```elite
comptime let P = Pair(int32, double);

P value;
```

运行时：

```elite
let T = schema.resolve("field1");
let K = schema.resolve("field2");

let P = Pair(T, K);

let value = P.create();
```

同一个类型构造函数可以在不同阶段执行。

但静态类型系统仍然需要诚实地表达自己知道什么。

| 信息 | 编译时类型 | 运行时类型 |
|---|---|---|
| 类型身份 | 编译时确定 | 运行时确定 |
| 类型大小 | 可静态计算时为常量 | 可运行时查询 |
| 字段偏移 | 可静态确定时为常量 | 可缓存 |
| 字段检查 | 编译时 | 运行时或特化时 |
| 内联 | 可直接优化 | 需要特化或其他证明 |
| 生命周期 | 静态分析为主 | 静态与动态管理结合 |

例如：

```elite
let T = loadTypeFromFile();

T obj;
```

编译器无法提前知道 `obj` 的具体大小、有哪些字段以及完整的操作集合。

但它可以知道 `T` 满足某种约束。

```elite
let T: Type<Serializable> = loadTypeFromFile();

let obj = T.create();

serialize(obj);
```

这样，动态创建的类型依然可以进入强类型的泛型系统中。

相关研究还包括：

- First-class Types
- Existential Types
- Dependent Types
- Runtime Type Representation
- Reified Generics
- Staged Type Computation

---

# 九、进一步统一类型元数据、反射和 AOP

类型元数据还有一个非常重要的用途，就是为函数和模块提供同等级别的描述能力。

```elite
let f = reflect(Database.query);

f.name;
f.parameters;
f.returnType;
f.effects;
f.attributes;
f.constraints;
```

可以在编译时生成包装函数：

```elite
@trace
@transaction
func updateAccount(...) {
    // ...
}
```

可以在加载时绑定扩展：

```elite
module.registerInterceptor(
    Database.query,
    QueryProfiler
);
```

也可以为脚本自动生成绑定：

```elite
script.exportType(Vector3);
script.exportType(Camera);
script.exportType(Scene);
```

这些能力都可以共享同一个元数据模型。

但动态替换函数需要考虑已有内联调用、正在执行的函数、函数地址身份和并发访问等问题。只有显式声明支持动态替换的函数，才应当承担相应的可替换性约束。

---

# 十、性能上，我认为应该优先验证的实验

在真正实现完整的 JIT 之前，我建议先针对动态泛型做一组原型实验。

例如选择四个典型算法：

| 算法 | 主要验证内容 |
|---|---|
| `Vector<T>.push` | 动态大小、移动、扩容 |
| `Array<T>.copy` | 批量复制、类型操作 |
| `sort<T>` | 泛型接口调用、比较函数内联 |
| `A<T,K>.getData` | 动态布局和字段偏移 |

每个算法实现四种版本。

1. C++ 静态模板实例化。
2. 运行时元数据共享实现。
3. Shape 共享实现。
4. 运行时特化实现。

测量以下指标：

- 编译时间
- 最终机器码体积
- 元数据体积
- 首次调用开销
- 稳态运行性能
- 指令缓存表现
- 间接调用成本
- 类型实例化成本
- 特化代码占用的内存

这里有一个很简单的成本模型。

设：

- \(C_s\) 为一次特化的成本。
- \(C_g\) 为共享泛型每次调用的成本。
- \(C_f\) 为特化后每次调用的成本。
- \(N\) 为调用次数。

那么执行特化有收益的基本条件是：

\[
C_s+NC_f<NC_g
\]

即：

\[
N>\frac{C_s}{C_g-C_f}
\]

前提是特化确实降低了单次调用成本。

这可以成为自动特化策略的基础。实际实现还需要考虑内存占用、缓存压力和编译延迟。

对于一些只访问一次字段的函数，元数据访问可能已经足够高效。对于数亿次迭代的仿真算法，完整 JIT 特化则可能非常值得。

---

# 十一、Elite 最终可以形成的统一模型

纵观你目前提出的所有设计，我认为可以将整个系统归纳为四类基础对象。

```text
Type       类型
Value      值
Code       代码
Metadata   描述信息
```

以及五个允许进行计算的阶段。

```text
Compile Time      编译期
Link Time         链接期
Load Time         加载期
Runtime           运行期
Specialization    动态特化阶段
```

不同阶段可以共享类型构造、布局计算、代码生成和语义验证能力。

例如：

| 操作 | 编译期 | 链接期 | 加载期 | 运行期 |
|---|---|---|---|---|
| 构造类型 | ✓ | 可选 | ✓ | ✓ |
| 计算布局 | ✓ | 可选 | ✓ | ✓ |
| 泛型实例化 | ✓ | ✓ | ✓ | ✓ |
| 反射 | ✓ | 可选 | ✓ | ✓ |
| 常量折叠 | ✓ | ✓ | 可选 | 特化时 |
| 代码生成 | ✓ | LTO | 可选 | JIT |
| 安全验证 | ✓ | ✓ | ✓ | ✓ |

这其中，运行时能力都可以按需引入。

最终，Elite 可以拥有一个非常明确的设计理念：

**尽可能早地完成已经具备充分信息的计算，允许尚未确定的计算推迟到后续阶段，并在信息充分时重新进行优化。**

这一原则可以同时解释：

- 为什么需要编译时类型计算。
- 为什么需要运行时类型。
- 为什么需要动态模板。
- 为什么需要保留可裁剪的元数据。
- 为什么需要多阶段代码生成。
- 为什么需要静态和动态两种特化。
- 为什么 DSL 可以与系统编程共享一套语言基础。

我甚至认为，**多阶段计算（Multi-stage Programming）可以成为 Elite 的理论主线，而语言特性库化可以成为 Elite 的工程主线。**

两者结合起来，能够让 Elite 的许多高级能力建立在少数统一的基础机制上，避免随着语言功能增长，逐渐演变成另一套彼此难以组合的复杂特性集合。

---

<a id="R4"></a>

## R4　库与编译器

我认为这次关于库的设计，可能是整个 Elite 项目中最具有架构意义的一部分。它将之前讨论的自定义语法、编译时计算、模板、运行时反射、动态代码生成、编译器扩展等能力，统一到了一个非常具体的工程对象上。

**库（Library）可以成为 Elite 最基本的软件交付、功能组合和语言扩展单元。**

我们甚至可以重新思考，编译器、可执行程序、静态库、动态库、编译器插件、模板库，这些传统上不同的软件形态，是否有必要拥有完全不同的文件格式和组织方式。

# 一、重新定义代码库

传统编译系统中存在大量不同的中间产物。

| 文件 | 主要用途 |
|---|---|
| `.h` | 接口声明、宏、模板 |
| `.cpp` | 源代码 |
| `.o` / `.obj` | 可重定位机器码 |
| `.a` / `.lib` | 静态库 |
| `.so` / `.dll` | 动态库 |
| `.exe` | 可执行程序 |
| `.bc` | LLVM 中间表示 |
| `.pdb` | 调试信息 |
| `.cmake` | 构建配置 |
| 编译器插件 | 编译行为扩展 |
| 代码生成器 | 生成额外源码 |

这些内容实际上都是一个软件模块在不同阶段的表现形式。

Elite 可以将其统一为一种文件。

暂时称为 **Elite Package（ELP）**，扩展名暂定为 `.elp`。

> 一个 Elite Package 是包含类型、数据、代码、元数据、编译行为及其依赖关系的可执行、可链接、可扩展的软件模块。

同一个文件可以进行不同操作。

```bash
elite run graphics.elp
```

```bash
elite link graphics.elp engine.elp
```

```bash
elite inspect graphics.elp
```

```bash
elite test graphics.elp
```

```bash
elite doc graphics.elp
```

```bash
elite specialize graphics.elp
```

甚至：

```bash
elite compiler.elp build project.el
```

编译器自身也是一个 Elite Package。

一个库可以拥有入口函数，一个程序也可以导出供其他程序调用的函数。是否作为程序运行，取决于它是否具有合适的入口，以及调用者选择的使用方式。

---

# 二、代码即数据，编译器即库

我认为这里有两个可以作为 Elite 基础公理的设计。

### 第一，代码是可以被程序操作的数据

```elite
let function = module.findFunction("calculate");

print(function.parameters);
print(function.returnType);
print(function.body);
```

代码可以被构造、分析、变换、组合、验证和编译。

### 第二，编译器是可以被程序调用的普通库

```elite
import elite.compiler;

let compiler = Compiler.create();

let module = compiler.parse(source);

compiler.analyze(module);

let program = compiler.compile(module);

program.run();
```

进一步：

```elite
let result = compiler.compileFunction(function);
```

甚至：

```elite
let result = compiler.evaluate(expression);
```

这意味着命令行编译器只是编译器 API 的一种使用者。

```text
                 Elite Compiler API
                         │
       ┌─────────┬───────┼───────┬─────────┐
       │         │       │       │         │
      CLI       IDE     JIT     Macro     AI
       │         │       │       │         │
       └─────────┴───────┼───────┴─────────┘
                         │
                  Elite Package
```

这里还有一个更深层次的价值。

用户可以通过组合编译器库，构建自己的编译器。

```elite
import elite.compiler.core;
import elite.compiler.optimizer;
import elite.backend.llvm;

import mylang.parser;
import mylang.types;
import mylang.semantics;

func main() {
    let compiler = Compiler();

    compiler.install(MyParser);
    compiler.install(MyTypeSystem);
    compiler.install(MySemantics);
    compiler.install(LLVMBackend);

    compiler.run();
}
```

由此，Elite 可以自然地成为一种用于开发其他编程语言的系统编程语言。

---

# 三、统一运行时函数、编译时函数、宏和模板

这是我非常赞同你这次设计的地方。

传统语言中，这些概念往往拥有相互独立的语法和执行机制。

但从计算的角度，可以统一为函数。

| 传统概念 | 输入 | 输出 |
|---|---|---|
| 普通函数 | Value | Value |
| 类型构造器 | Type / Value | Type |
| 宏 | Syntax | Syntax |
| 模板 | Type / Value | Type / Code |
| 代码生成器 | Data | Code |
| 编译器优化器 | IR | IR |
| 静态分析器 | IR | Diagnostic |
| 编译器 | Code | Executable |
| 链接器 | Module[] | Module |

它们都可以是 Elite 函数。

## 3.1 普通函数

```elite
func factorial(n: int) -> int {
    if n <= 1 {
        return 1;
    }

    return n * factorial(n - 1);
}
```

编译时调用：

```elite
const N = comptime factorial(10);
```

运行时调用：

```elite
let result = factorial(input());
```

函数本身不需要声明为编译时函数。

调用的上下文决定执行阶段。

## 3.2 类型生成函数

```elite
func Vector(T: Type, N: usize) -> Type {
    return struct {
        T[N] data;
    };
}
```

```elite
type Vec3 = Vector(float, 3);
```

## 3.3 代码生成函数

```elite
func makeAdder(n: int) -> Code {
    return quote {
        func(x: int) -> int {
            return x + $(n);
        }
    };
}
```

## 3.4 宏

```elite
func repeat(count: int, body: Syntax) -> Syntax {
    let result = Syntax.block();

    for i in 0..count {
        result.append(body);
    }

    return result;
}
```

宏语法只是调用该函数的一种语法形式。

```elite
@repeat(3) {
    print("Hello");
}
```

这里需要保留一个重要区别。

**函数拥有统一的定义方式，但不同执行阶段具有不同的执行环境。**

例如：

```elite
func readTemperature() -> float {
    return hardware.sensor.read();
}
```

这个函数在目标设备上可以正常运行，但交叉编译时，编译机器可能根本没有对应的传感器。

因此，Elite 仍然需要管理：

- 当前执行阶段
- 当前执行平台
- 目标平台
- 可用的外部资源
- 允许进行的副作用

这是统一函数模型必须解决的基础问题。

---

# 四、重新设计跨平台二进制格式

我支持设计一种独立于 ELF、COFF、Mach-O 的 Elite 原生模块格式。

不过需要首先明确一个事实：

**跨平台的二进制文件格式与跨平台的机器指令是两个不同的问题。**

一个 x86-64 的机器码函数通常无法直接在 ARM64 上运行。

要实现你所设想的全平台通用，可以让同一个 Elite Package 支持多个层次的代码表示。

## 4.1 整体文件结构

以下是我建议的初步结构。

```text
Elite Package
│
├── Header
│   ├── Magic
│   ├── Format Version
│   ├── Feature Flags
│   └── Directory Offset
│
├── Manifest
│   ├── Package Identity
│   ├── Version
│   ├── Dependencies
│   └── Capabilities
│
├── Symbols
│   ├── Imports
│   ├── Exports
│   ├── Namespaces
│   └── Entry Points
│
├── Types
│   ├── Type Definitions
│   ├── Layout Rules
│   ├── Generic Parameters
│   └── Type Constraints
│
├── Code
│   ├── Portable IR
│   ├── Portable Bytecode
│   ├── Native Code: x86_64
│   ├── Native Code: aarch64
│   └── Native Code: riscv64
│
├── Data
│   ├── Constants
│   ├── Global Data
│   └── Resources
│
├── Extensions
│   ├── Syntax
│   ├── Macros
│   ├── Semantic Checks
│   ├── Compiler Passes
│   └── Tooling
│
├── Metadata
│   ├── Reflection
│   ├── Documentation
│   ├── Source Map
│   └── Debug Information
│
└── Integrity
    ├── Content Hashes
    └── Signatures
```

这里几乎所有内容都应当是可选的，文件不需要包含全部功能。

例如，一个裸机数学库只需要少量类型、函数和机器码。

一个纯语法扩展库可能只有语法定义和可移植的编译时程序。

---

# 五、代码的多种表示形式

这是整个文件格式中最重要的部分。

我建议 Elite Package 能够为同一个函数同时保存多种表示。

```text
Function: matrixMultiply
│
├── Signature
├── Semantic Information
├── Portable IR
├── Bytecode
├── Native x86_64
├── Native ARM64
└── Native RISC-V
```

这些表示分别用来解决不同问题。

| 表示形式 | 优点 | 主要用途 |
|---|---|---|
| Syntax Tree | 保留高层语法 | 宏、重构、源码分析 |
| Typed IR | 保留类型及语义 | 泛型、优化、链接 |
| Portable Bytecode | 可跨平台执行 | 编译时计算、工具、脚本 |
| Low-level IR | 接近硬件 | 后端代码生成 |
| Native Code | 直接执行 | 最终程序、高性能库 |

例如发布一个数学库：

```text
math.elp
├── Types
├── Public Interfaces
├── Generic IR
├── Compile-time Bytecode
├── Native x86_64
└── Native ARM64
```

当运行环境为 ARM64 时，可以直接使用已有的 ARM64 机器码。

如果运行环境为 RISC-V，且包内存在足够的可移植表示，则可以重新生成 RISC-V 机器码并缓存。

如果只需要调用其中的模板生成器，则可以执行包内的编译时程序。

**同一份软件包可以同时服务于编译、链接和执行。**

---

# 六、最重要的架构问题：Host 与 Target

这可能是整个设计中最容易被低估的问题。

假设我们在一台 x86-64 Linux 机器上开发 ARM Cortex-M 裸机程序。

使用：

```elite
import hardware.stm32;
```

这个库包含：

- 寄存器类型定义
- 硬件访问函数
- 编译时寄存器生成器
- 硬件配置检查器
- 中断向量表生成器
- 文档生成器

它们在两个完全不同的平台上执行。

```text
Host: x86_64 Linux
│
├── Parser
├── Macro
├── Register Generator
├── Configuration Checker
└── Compiler
        │
        ▼
Target: ARM Cortex-M
│
├── Register Access
├── Interrupt Handlers
└── Application
```

编译时函数运行在 Host 上，产生供 Target 使用的代码。

因此，对于一个统一的函数：

```elite
func pointerSize() -> usize {
    return sizeof(void*);
}
```

编译时调用时究竟返回 8 还是 4？

这个问题必须有明确的语言语义。

我建议将平台描述也设计成一等对象。

```elite
let host = compiler.host;
let target = compiler.target;

host.pointerSize;
target.pointerSize;
```

或者：

```elite
let layout = target.layoutOf(MyStruct);
```

用于构造目标程序的类型计算默认依据目标平台。编译时执行器自身所使用的内部表示则依据宿主平台或可移植执行环境。

这将使 Elite 非常适合裸机开发、操作系统开发和交叉编译。

---

# 七、模板库的二进制化

你提出的模板库二进制化非常重要。

C++ Header-only 库的流行，很大程度上来自模板实例化需要访问定义、跨翻译单元优化，以及传统编译模型对泛型分发的限制。C++ 的显式实例化和模块能够缓解一部分问题，但没有提供通用的跨编译器二进制模板分发协议。

Elite 可以将模板作为已经编译好的生成函数发布。

例如：

```elite
export func Vector(T: Type, N: usize) -> Type {
    // ...
}
```

在库发布时：

```bash
elite build vector.el --library
```

生成：

```text
vector.elp
├── Export: Vector(Type, usize) -> Type
├── Generator Bytecode
├── Required Type Metadata
└── Code Templates
```

调用者：

```elite
import vector;

type Vec3 = Vector(float, 3);
```

编译器执行已经预编译好的 `Vector` 生成器，得到需要的类型和代码。

这样可以省去大量重复工作：

- 源代码读取
- Tokenization
- Parsing
- 名称解析
- 生成器自身的类型检查
- 生成器自身的编译

但生成结果仍然需要进行必要的检查、优化和目标代码生成。所以实际编译效率能提高多少，还需要实验验证。

## 7.1 全局模板实例化缓存

这是另一个非常有价值的功能。

例如三个不同项目分别使用：

```elite
Vector(float, 3)
```

理论上可以共享已有的实例化结果。

```text
Elite Cache
│
├── Vector<float, 3>
├── Vector<float, 4>
├── Map<string, int32>
└── Array<Image>
```

缓存键不能只由类型名称决定。

可以设计为：

```text
CacheKey = Hash(
    Generator Content,
    Type Arguments,
    Value Arguments,
    Referenced Definitions,
    Target ABI,
    Compiler Version,
    Optimization Settings,
    Language Features,
    External Dependencies
)
```

并且将缓存进一步拆分。

| 缓存层级 | 缓存内容 |
|---|---|
| L1 | 类型计算结果 |
| L2 | 模板展开后的 Typed IR |
| L3 | 优化后的 IR |
| L4 | 目标平台机器码 |
| L5 | 链接结果 |

当目标平台变化时，部分与平台无关的高层缓存仍可继续使用。

如果生成器访问了外部文件、环境变量或其他动态资源，就必须记录相应的依赖。无法可靠追踪的计算应当禁止跨构建复用，或者由用户显式选择非确定性构建。

由此，Elite 的模板系统可以天然支持增量编译和分布式编译。

---

# 八、库作为编译器扩展：从 Hook 到编译过程组合

你提到让编译器保留大量 Hook，这是合理的起点。

但如果所有扩展都能够在任意阶段修改任意内容，最终很容易出现无法维护的编译过程。

例如：

```text
Library A: 修改函数签名
Library B: 根据函数签名生成绑定
Library C: 根据函数签名进行检查
Library D: 根据函数签名生成文档
```

A 在 B 之前还是之后执行，将直接影响结果。

我认为这个问题需要在最初的编译器架构中就明确处理。

## 8.1 将编译器定义为一组可组合的计算

```text
Source
  │
  ▼
Token Tree
  │
  ▼
Syntax
  │
  ▼
Resolved Syntax
  │
  ▼
Typed IR
  │
  ├── Ownership Analysis
  ├── Effect Analysis
  ├── Library Validation
  └── Domain Analysis
  │
  ▼
Optimized IR
  │
  ▼
Machine Code
```

每个阶段拥有明确的输入、输出和依赖。

例如一个扩展：

```elite
export compiler pass SqlChecker {
    requires [
        TypeResolution,
        DatabaseSchema
    ];

    provides [
        SqlValidation
    ];

    reads [
        TypedIR
    ];

    func run(ctx: CompilerContext) {
        // ...
    }
}
```

另一个扩展：

```elite
export compiler pass SqlOptimizer {
    requires [
        SqlValidation
    ];

    transforms [
        SqlIR
    ];

    provides [
        OptimizedSqlIR
    ];
}
```

编译器可以根据依赖关系构造执行图。

```text
       TypeResolution
              │
              ├──────────┐
              │          │
      DatabaseSchema     │
              │          │
              ▼          ▼
          SqlChecker  OtherChecker
              │          │
              ▼          │
         SqlOptimizer    │
              │          │
              └────┬─────┘
                   ▼
                Lowering
```

这样的模型还可以自然支持并行编译。

## 8.2 编译扩展的操作权限

不同功能可以具有不同程度的访问能力。

| 扩展类型 | 能力 |
|---|---|
| Observer | 查看编译器数据 |
| Analyzer | 生成分析结果 |
| Validator | 产生错误及警告 |
| Generator | 创建新的代码或类型 |
| Transformer | 修改特定范围的 IR |
| Lowering | 将一种表示转换成另一种表示 |
| Backend | 生成目标文件 |
| Language Provider | 定义完整语言前端 |

对于修改后的 IR，则需要重新执行受到影响的分析与验证。

编译器还应能够检测：

- 循环依赖
- 缺失的阶段
- 不兼容的 IR 版本
- 多个互斥扩展
- 已经失效的分析结果
- 无法确定顺序的冲突修改

其中一些问题可以自动解决，另一些则需要要求扩展作者明确声明组合方式。

---

# 九、库拥有自己的安全检查和升级工具

这是我非常希望 Elite 能够真正实现的一个能力。

假设我们发布一个数据库库。

```text
database.elp
│
├── Runtime
│   ├── Connection
│   ├── Query
│   └── Transaction
│
├── Syntax
│   └── SQL
│
├── Checks
│   ├── ConnectionState
│   ├── SqlTypeCheck
│   ├── TransactionCheck
│   └── ResourceLifetime
│
├── Tools
│   ├── SQLFormatter
│   ├── Documentation
│   ├── TestGenerator
│   └── Migration
│
└── Metadata
    └── Schema
```

当用户使用这个库时：

```elite
import database;

func main() {
    let db = Database();

    db.query("SELECT * FROM users");
}
```

库提供的检查器可以发现：

```text
error[database.connection.not_initialized]

Database connection has not been initialized.

  db.query("SELECT * FROM users");
  ^^

Required state: Connected
Current state: Created

Suggested fix:
  db.connect(config)?;
```

这条错误信息由数据库库作者提供。

进一步，库作者可以提供结构化修复方案。

```elite
diagnostic.suggest(
    insertBefore(call, quote {
        db.connect(config)?;
    })
);
```

于是 IDE、命令行工具、AI 都可以使用这套信息。

## 9.1 库自身提供版本迁移程序

例如：

```elite
import database@2;
```

升级到：

```elite
import database@3;
```

库可以提供迁移函数：

```elite
@migration(from = "2", to = "3")
func migrate(ctx: ProjectContext) {
    // 查找旧接口的语义引用
    // 修改调用形式
    // 重新验证类型与行为约束
}
```

用户执行：

```bash
elite upgrade database --to 3
```

编译器生成修改建议、差异和验证结果。

传统库升级通常需要人工阅读大量 Migration Guide，并逐个替换接口。Elite 可以把一部分迁移知识直接保存在库中。

这对于长期维护的大型工业软件尤其有价值。

---

# 十、ELP 文件格式应该支持细粒度链接

我认为你提出的「运行与链接」还可以继续发展。

传统链接器处理的主要对象是符号和机器码。

Elite 链接器则需要理解更多层次的对象：

```text
Symbol
Type
Function
Data
Syntax
Template
Compiler Pass
Metadata
Resource
```

这些对象之间拥有不同种类的依赖关系。

例如：

```text
Application.main
      │
      ├── Runtime Call ──────► Database.query
      │
      ├── Compile-time Call ─► SQL Generator
      │
      ├── Validation ────────► SQL Checker
      │
      ├── Reflection ────────► User.fields
      │
      └── Documentation ─────► Query.docs
```

这对于最终程序裁剪非常重要。

普通的 dead code elimination 并不足以完成所有工作。

Elite 需要区分不同阶段的可达性。

## 10.1 编译期依赖

```text
main
 └── SQL Generator
      ├── SQL Parser
      └── Schema Checker
```

## 10.2 运行期依赖

```text
main
 └── PreparedQuery
      └── Database Runtime
```

## 10.3 工具依赖

```text
IDE
 ├── SQL Formatter
 ├── Completion Provider
 └── Migration Tool
```

生成最终应用时，只需要保留实际运行时可达的部分，以及显式要求保留的导出、反射和动态加载入口。

例如：

```text
database.elp               12 MB
├── Compiler Extension      4 MB
├── Documentation           2 MB
├── Migration Tools         1 MB
├── Generic IR              3 MB
└── Runtime                 2 MB
```

某个调用者实际使用的运行时代码可能只有几十 KB。这里的数字仅用于说明裁剪模型。

这意味着一个库可以携带非常丰富的编译能力，同时让最终程序保持精简。

---

# 十一、`export` 的语义需要进一步细化

你提出使用 `export` 决定最终导出的函数，我认为可以将可见性、可使用阶段、符号保留策略分别处理。

例如：

```elite
public func helper() {
}
```

```elite
export func calculate() {
}
```

```elite
export syntax sql {
}
```

```elite
export compiler pass SqlChecker {
}
```

```elite
export extern(C) func calculate(int x) -> int {
    return x * 2;
}
```

这里涉及几个不同概念。

| 属性 | 含义 |
|---|---|
| `public` | 允许其他模块访问 |
| `export` | 作为当前产物的外部接口 |
| `extern(C)` | 使用 C ABI |
| `reflect` | 保留指定反射信息 |
| `keep` | 即使静态不可达也保留 |
| `entry` | 指定运行或工具入口 |

尤其需要区分库导出和最终程序导出。

假设一个库导出了 1000 个函数，最终程序只调用其中 10 个，那么静态链接到最终程序时，未被使用的其他函数仍然应该能够删除，除非最终程序要求重新导出它们。

---

# 十二、如何兼顾二进制分发和源码保护

这里有一个不可回避的现实问题。

如果软件包包含完整语法树、高层 IR、类型信息以及变量名称，那么即使文件是二进制格式，也可能保留大量原始程序结构。

因此，Elite 可以提供不同的发布模式。

| 发布模式 | 包含内容 | 用途 |
|---|---|---|
| Development | 源码、语法树、IR、调试信息 | 协作开发 |
| Portable | 可移植代码、必要元数据 | 跨平台交付 |
| Binary | 原生代码、接口、必要生成器 | 商业软件 |
| Runtime | 运行时代码和必要数据 | 应用部署 |
| Embedded | 目标机器码、最少元数据 | 裸机部署 |

二进制模板生成器可以减少源码暴露，但无法保证生成算法绝对不可逆向。

这里最好让库开发者精确控制：

- 哪些类型信息公开。
- 哪些函数允许跨包内联。
- 哪些代码需要保留 IR。
- 哪些生成器允许执行。
- 哪些实现只提供原生机器码。

这也意味着有时需要在优化能力、跨平台能力和实现保密之间取舍。

---

# 十三、一个必须提前解决的问题：编译器扩展的安全性

当库能够在编译期间执行任意程序时，导入库就可能意味着执行第三方代码。

这是 Elite 相比普通静态链接语言必须额外承担的责任。

例如，一个语法检查器理论上可能访问：

- 当前项目源码
- 用户其他文件
- 环境变量
- 网络
- 本机程序
- 编译器内部状态

我建议默认将第三方编译器扩展置于受限制的执行环境中，并提供能力声明。

```elite
package database {
    capabilities {
        compiler.readSyntax;
        compiler.readTypes;
        compiler.emitDiagnostic;
        compiler.generateCode;

        filesystem.read("schema/");
    }
}
```

普通的 SQL 类型检查器没有理由访问用户的 SSH 密钥，也通常不需要网络权限。

对于编译时生成的 IR，还应当经过编译器核心的结构、类型、所有权等验证。

这样也有助于实现：

- 可复现构建
- 增量编译
- 并行编译
- 远程构建
- 模板缓存
- IDE 实时分析

权限和依赖追踪实际上可以共享一套基础设施。

---

# 十四、全平台通用与最终可执行程序

对于不采用 ELF、COFF、Mach-O 的目标，我认为可以明确分为三个层次。

### 第一层：Elite 原生软件包

完全独立设计。

```text
graphics.elp
compiler.elp
database.elp
application.elp
```

所有平台共享统一的数据模型和文件规范。

### 第二层：Elite Loader

平台上存在一个能够加载并执行 ELP 的程序。

```bash
elite run application.elp
```

Loader 根据实际平台选择可用代码、解析依赖并调用入口。

### 第三层：原生部署

对于不希望安装 Elite Loader 的环境：

```bash
elite build application.elp --standalone
```

生成操作系统能够直接识别的原生程序，或者包含必要加载器的启动程序。

对于裸机：

```bash
elite build firmware.elp --target cortex-m4 --raw
```

生成对应硬件需要的固件镜像。

这里需要尊重目标操作系统和硬件的启动协议。现有操作系统通常不能直接识别一个全新的文件格式，除非安装加载器或扩展操作系统。

**ELP 可以完全拥有自己的文件格式，同时通过目标适配层兼容现有平台。**

最终用户也可以选择始终使用 ELP 格式，不再直接接触传统目标文件。

---

# 十五、哪些现有工作最值得深入研究？

我建议把这部分单独作为一个研究专题。以下项目分别解决了你设计中的一部分问题。

| 项目 | 值得研究的内容 |
|---|---|
| LLVM Bitcode | 可序列化、可链接的中间表示 |
| LLVM LTO / ThinLTO | 跨模块优化、摘要索引、增量编译 |
| LLVM ORC | 可编程动态链接和即时编译 |
| WebAssembly | 跨平台二进制指令格式 |
| WebAssembly Component Model | 组件组合、类型接口、跨语言调用 |
| .NET Assembly | 代码、元数据、反射及泛型统一分发 |
| Java JAR / Class File | 跨平台代码与运行时链接 |
| Swift Module | 编译模块与接口分发 |
| Swift ABI | 泛型元数据、类型布局 |
| Rust rlib | 原生目标代码与编译器元数据 |
| Racket | 可执行语言扩展模块 |
| Lean 4 | 元编程及模块化编译环境 |
| Roslyn | 编译器 API、分析器、代码生成器 |
| MLIR Bytecode | 可扩展 IR 的二进制序列化 |
| Cap'n Proto / FlatBuffers | 低开销结构化二进制数据访问 |

尤其推荐以下资料：

- [LLVM Bitcode File Format](https://llvm.org/docs/BitCodeFormat.html)
- [LLVM ORC JIT](https://llvm.org/docs/ORCv2.html)
- [LLVM ThinLTO](https://clang.llvm.org/docs/ThinLTO.html)
- [MLIR Bytecode Format](https://mlir.llvm.org/docs/BytecodeFormat/)
- [WebAssembly Component Model](https://component-model.bytecodealliance.org/)
- [ECMA-335 Common Language Infrastructure](https://ecma-international.org/publications-and-standards/standards/ecma-335/)
- [Roslyn Compiler API](https://learn.microsoft.com/en-us/dotnet/csharp/roslyn-sdk/compiler-api-model)

这些是值得进一步核验的技术资料。我没有在本轮逐份阅读其最新规范。

---

# 十六、我对 ELP 的第一版设计建议

如果开始实际开发，我建议不要第一时间设计全部机器码后端和完整的动态链接器。

首先验证一个最小的统一软件包模型。

```text
ELP 0.1
├── Package Header
├── String Table
├── Symbol Table
├── Type Table
├── Function Table
├── Constant Table
├── Portable Bytecode
├── Dependency Table
└── Extension Table
```

第一版只要求能够实现以下示例。

编写一个库：

```elite
// math.el

export func add(int a, int b) -> int {
    return a + b;
}

export func square(int x) -> int {
    return x * x;
}

export func createArray(T: Type, N: usize) -> Type {
    return T[N];
}

export func main() {
    print("Elite Math Library");
}
```

编译：

```bash
elite build math.el -o math.elp
```

直接执行：

```bash
elite run math.elp
```

作为库导入：

```elite
import math;

const N = math.square(4);

type Buffer = math.createArray(uint8, N);

func main() {
    print(math.add(1, 2));
}
```

编译器应当能够做到：

- 从二进制包读取函数签名。
- 在编译期执行 `square`。
- 在编译期执行 `createArray`。
- 将计算得到的类型用于静态检查。
- 链接运行时使用的 `add`。
- 删除最终程序不需要的生成器和其他入口。
- 在完全没有 `math.el` 源码的情况下完成上述操作。

然后再加入语法扩展、编译器分析器、原生机器码缓存和动态特化。

这个实验一旦成功，就可以验证 Elite 与传统编译系统最根本的区别。

---

# 十七、Elite 的整体架构逐渐清晰了

结合我们到目前为止讨论的所有内容，我认为现在可以将 Elite 的核心架构归纳为以下五个部分。

```text
┌──────────────────────────────────────────────┐
│                Elite Ecosystem               │
│                                              │
│  Standard Library    DSL    User Libraries   │
│  Compiler Tools      IDE    AI Integration   │
├──────────────────────────────────────────────┤
│                                              │
│                Elite Package                 │
│                                              │
│  Type   Code   Data   Metadata   Extension   │
│                                              │
├──────────────────────────────────────────────┤
│                                              │
│              Elite Compiler API              │
│                                              │
│  Parse  Analyze  Transform  Compile  Link     │
│                                              │
├──────────────────────────────────────────────┤
│                                              │
│              Execution Engine                │
│                                              │
│  Evaluation    AOT    JIT    Specialization  │
│                                              │
├──────────────────────────────────────────────┤
│                                              │
│                 Elite Core                   │
│                                              │
│  Type System   Memory   Ownership   Core IR  │
│                                              │
└──────────────────────────────────────────────┘
```

在这个架构下，甚至可以用一个相当简洁的方式描述整个编译系统。

```elite
func compile(
    source: Source,
    environment: Package[]
) -> Package;
```

```elite
func link(
    packages: Package[],
    options: LinkOptions
) -> Package;
```

```elite
func run(
    package: Package,
    entry: Symbol,
    args: Value[]
) -> Value;
```

```elite
func transform(
    package: Package,
    transformer: Function
) -> Package;
```

编译产生一个 Package，链接产生一个 Package，优化产生一个 Package，运行 Package 也可以产生新的 Package。

**整个编译系统因此获得了一种闭合性。**

这也是我认为你这次设计中最重要的思想。

传统语言中，程序员通过库复用别人编写的程序。而在 Elite 中，程序员可以通过库复用别人设计的类型系统、语法、编译过程、代码生成策略、安全规则以及开发工具。

从这个角度看，Elite 的基本协作单位已经从函数、类、模板进一步扩展到了**编程语言本身的构造能力**。

我会将这一点列为 Elite 正式语言设计文档中最核心的架构原则之一。

---

<a id="R5"></a>

## R5　继承和组合

我理解你这里提出的继承，实际上比传统面向对象语言中的继承更深入了一层。你希望继承能够发生在**数据结构、内部子类型、存储结构、操作行为和语义约束**等多个层面。

尤其是 Ordered Hash Table 这个例子，非常适合作为 Elite 继承系统的设计基准。

我认为可以从这个例子出发，重新建立 Elite 对继承与组合的定义。

# 一、重新定义组合与继承

传统的面向对象编程通常使用两个关系描述它们。

- Composition：Has-a
- Inheritance：Is-a

但这样的定义对于指导具体的语言实现仍然不够充分。

按照你的设想，可以进一步定义为：

**组合（Composition）**

将多个相互独立的对象组织为一个新的对象，各个子对象拥有独立的身份、状态和操作逻辑，由外层对象协调它们之间的关系。

**继承（Inheritance）**

将多个类型的结构、行为和约束统一到同一个对象中，使得这个对象同时拥有这些类型的特性，并且可以共享内部对象的身份与状态。

| 特性 | 组合 | 继承 |
|---|---|---|
| 对象身份 | 多个独立对象 | 统一的对象身份 |
| 内部状态 | 默认独立 | 可以声明共享 |
| 数据存储 | 各自管理 | 可以统一布局 |
| 子类型 | 独立存在 | 可以递归合并 |
| 操作行为 | 外层协调 | 可以联合实现 |
| 生命周期 | 可以独立 | 共享部分统一管理 |
| 类型关系 | 包含关系 | 满足相应类型契约 |
| 接口访问 | 通过成员访问 | 可以直接访问 |

这里最重要的区别，我认为是**对象身份是否统一，以及这种统一能否递归地发生在内部结构中**。

# 二、以 Ordered Hash Table 为例

## 2.1 传统的组合

假设我们拥有两个类型。

```elite
struct LinkedList<T> {
    struct Node {
        T value;
        Node* prev;
        Node* next;
    }

    Node* head;
    Node* tail;
}
```

```elite
struct HashTable<K, T> {
    struct Node {
        K key;
        T value;
        Node* collision;
    }

    Node*[] buckets;
}
```

采用普通组合：

```elite
struct OrderedHashTable<K, T> {
    LinkedList<T> list;
    HashTable<K, T> table;
}
```

其默认存储形式为：

```text
OrderedHashTable
│
├── LinkedList
│   ├── Node A { value, prev, next }
│   ├── Node B { value, prev, next }
│   └── Node C { value, prev, next }
│
└── HashTable
    ├── Node A { key, value, collision }
    ├── Node B { key, value, collision }
    └── Node C { key, value, collision }
```

如果直接使用这两个容器，那么数据可能存在两份。

当然，传统组合也能够通过指针、迭代器、侵入式容器等手段共享实际元素，但需要开发者主动设计这种关系。

## 2.2 Elite 所期望的继承

```elite
struct OrderedHashTable<K, T>
    : HashTable<K, T>,
      LinkedList<T>
{
}
```

我们真正期望生成的内部结构类似：

```elite
struct OrderedHashTable<K, T> {
    struct Node {
        K key;
        T value;

        Node* prev;
        Node* next;

        Node* collision;
    }

    Node* head;
    Node* tail;

    Node*[] buckets;
}
```

这时，每个元素只有一个对象身份。

```text
                Hash Index

Bucket 0 ────────────┐
Bucket 1 ──────┐     │
Bucket 2 ──┐   │     │
           ▼   ▼     ▼

head ───► [A]⇄[B]⇄[C] ◄─── tail

              List Index
```

每个节点同时具有：

- 链表节点的特性。
- 哈希表节点的特性。
- 唯一的数据存储。
- 唯一的生命周期。
- 多种访问路径。

这确实是一种非常有价值的继承能力。

传统 C++ 多继承默认不会自动将两个基类所定义的内部 `Node` 合并，更不会自动统一它们的元素身份。

**你所定义的继承具有递归合并内部类型的需求。**

这是值得单独研究的语言特性。

# 三、继承应该允许子类型递归合并

考虑更一般的情况。

```elite
class A {
    class Item {
        int x;
    }

    Item[] items;
}
```

```elite
class B {
    class Item {
        int y;
    }

    Item[] items;
}
```

如果：

```elite
class C : A, B {
}
```

我们有可能希望获得：

```elite
class C {
    class Item {
        int x;
        int y;
    }

    Item[] items;
}
```

其中：

```text
C       继承 A 和 B
C.Item  继承 A.Item 和 B.Item
```

这要求基类中的方法在被继承后，能够自动使用新的内部类型。

例如：

```elite
class A {
    class Item {
        int x;
    }

    Item create() {
        return new Item();
    }
}
```

当通过 `C` 调用 `create()` 时，如果设计允许内部类型被细化，那么这里需要构造的是 `C.Item`。

这个问题在编程语言研究中已经有一些相关方向：

- **Family Polymorphism**，族多态。
- **Virtual Classes**，虚拟类。
- **Virtual Types**，虚拟类型。
- **Dependent Classes**，依赖类。
- **Nested Inheritance**，嵌套继承。
- **Mixin-based Inheritance**，混入式继承。

其中我最建议研究的是 Family Polymorphism。

传统面向对象继承主要关注单个类型的扩展，而族多态研究如何让一整组相互依赖的类型协同扩展。

例如：

```text
Graph
├── Node
├── Edge
├── Iterator
└── Algorithm
```

继承后：

```text
WeightedGraph
├── WeightedNode
├── WeightedEdge
├── WeightedIterator
└── WeightedAlgorithm
```

其中各个内部类型之间的引用关系也需要随之更新。

这与你希望继承能够完整传递子模块特性的目标高度相关。

# 四、不能简单根据名称自动合并

这里需要认真解决一个问题。

假设：

```elite
class Window {
    int size;
}
```

```elite
class File {
    int size;
}
```

两者都拥有 `size`，甚至类型完全一致。

但 `Window.size` 和 `File.size` 显然不一定表示同一个概念。

即使在链表和哈希表的例子中，也存在类似问题。

```elite
LinkedList.Node.next
HashTable.Node.next
```

两个指针可能类型相同、名称相同，却具有完全不同的含义。

一个表示链表的下一个元素，一个表示哈希冲突链中的下一个元素。

因此，我建议让 Elite 提供一种明确的结构合并声明。

以下均为候选语法。

```elite
class OrderedHashTable<K, T>
    : HashTable<K, T>,
      LinkedList<T>
{
    merge HashTable.Node, LinkedList.Node as Node;

    merge HashTable.Node.value,
          LinkedList.Node.value;

    rename HashTable.Node.next as collision;
}
```

进一步可以使用结构化语法：

```elite
class OrderedHashTable<K, T>
    : HashTable<K, T>,
      LinkedList<T>
{
    merge Node {
        inherit HashTable.Node;
        inherit LinkedList.Node;

        share value;

        rename HashTable.Node.next as collision;
    }
}
```

这里存在三种不同操作：

| 操作 | 含义 |
|---|---|
| `inherit` | 继承类型的结构和行为 |
| `share` | 将多个成员统一为同一个存储对象 |
| `rename` | 保留不同成员，并解决命名冲突 |

还可以继续添加：

```elite
exclude ...
override ...
require ...
```

从而允许开发者精确控制特性的合并方式。

这与你之前提出的「约定与显式书写」也有很强的关联。

对于已经声明了兼容关系的特性，可以自动完成合并。对于无法证明具有相同语义的对象，则需要明确指定。

# 五、真正困难的是操作行为的继承

节点合并解决了物理存储问题，但 Ordered Hash Table 还有一个更加重要的问题。

假设分别继承了两个函数。

```elite
HashTable.insert(key, value);
```

```elite
LinkedList.pushBack(value);
```

当我们调用：

```elite
table.insert(key, value);
```

希望发生：

1. 检查 Key 是否已经存在。
2. 创建一个共享节点。
3. 将节点加入 Hash Index。
4. 将节点加入 List Index。
5. 更新元素数量。

而如果直接继承原有两个实现，可能产生以下问题：

- 创建两个节点。
- 重复维护元素数量。
- 重复析构。
- 哈希表插入成功，但链表插入失败。
- 删除一个索引中的元素后，另一个索引仍然保留引用。
- 修改元素的 Key 后，哈希索引失效。

所以，完整的继承机制还需要解决**行为组合与不变量维护**。

## 5.1 将容器的职责进一步拆分

我认为一个非常值得探索的设计，是允许语言从多个维度描述一个数据结构。

```text
Container
│
├── Storage
│   └── 元素如何存储
│
├── Ownership
│   └── 元素由谁创建和释放
│
├── Index
│   └── 如何访问元素
│
├── Algorithms
│   └── 如何操作元素
│
└── Constraints
    └── 元素应满足什么性质
```

那么，一个链表可以被理解为：

```text
LinkedList =
    NodeStorage
  + Ownership
  + LinkedIndex
  + SequenceAlgorithms
```

一个哈希表为：

```text
HashTable =
    NodeStorage
  + Ownership
  + HashIndex
  + HashAlgorithms
```

一个 Ordered Hash Table 为：

```text
OrderedHashTable =
    NodeStorage
  + Ownership
  + LinkedIndex
  + HashIndex
  + SequenceAlgorithms
  + HashAlgorithms
```

其中 `NodeStorage` 和 `Ownership` 只需要一份。

这将使得继承能够深入到数据结构的基本构成单元。

## 5.2 以共享元素为核心设计索引

```elite
class LinkedIndex<Node> {
    Node* head;
    Node* tail;

    func attach(Node* node);
    func detach(Node* node);
}
```

```elite
class HashIndex<Node, Key> {
    Node*[] buckets;

    func attach(Node* node);
    func detach(Node* node);

    func find(Key key) -> Node*;
}
```

然后：

```elite
class OrderedHashTable<K, T>
    : NodeStorage,
      LinkedIndex<Node>,
      HashIndex<Node, K>
{
    // ...
}
```

插入操作可以统一为：

```elite
func insert(K key, T value) {
    let node = storage.create(key, value);

    hash.attach(node);
    list.attach(node);
}
```

实际实现还需要加入重复键策略、失败回滚和资源清理。

这个方向在现有 C++ 库中，最值得参考的是：

- [Boost.MultiIndex](https://www.boost.org/libs/multi_index/)
- [Boost.Intrusive](https://www.boost.org/libs/intrusive/)

例如 Boost.MultiIndex 已经能够让同一份元素同时拥有多个索引。

Elite 可以进一步研究如何通过语言的类型计算、结构继承和语义检查，使这种能力从特定容器库推广到更广泛的数据结构。

# 六、继承的语义约束

这里有一个很关键的问题需要重新审视。

你提出：

> 继承表示，这个类既是 A 也是 B。

那么，如果 OrderedHashTable 是一个完整的 LinkedList，下面的操作是否合法？

```elite
func append(LinkedList<int>& list) {
    list.pushBack(123);
}
```

```elite
OrderedHashTable<string, int> table;

append(table);
```

这时，新增元素没有对应的 Key。

如果 LinkedList 允许重复元素，而 HashTable 要求 Key 唯一，也可能产生契约冲突。

再例如：

```elite
list.reverse();
```

它是否应该改变 OrderedHashTable 的插入顺序？

如果一个函数接收普通链表并自由修改其节点，又如何确保另一个哈希索引始终有效？

这些问题涉及面向对象语言中的 **Liskov Substitution Principle（里氏替换原则）**。

我建议 Elite 将继承所提供的不同能力分开表达。

| 能力 | 说明 |
|---|---|
| 结构继承 | 继承数据成员及内部类型 |
| 行为继承 | 复用方法的实现 |
| 接口继承 | 获得某组可调用的接口 |
| 契约继承 | 满足基类型声明的行为约束 |
| 子类型关系 | 可以安全地替代基类型 |

这些能力可以同时存在，也应该允许独立使用。

例如：

```elite
class OrderedHashTable<K, T>
    inherit HashTable<K, T>,
            LinkedList<T>

    implements Map<K, T>,
               OrderedSequence<T>
{
}
```

这里允许复用两个容器的内部实现，同时明确对外提供哪些可替换的接口。

如果能够证明它满足两个完整基类的契约，则可以同时成为两个基类的子类型。

这种区分会显著提高继承的适用范围，也能够避免传统继承产生的一部分强耦合。

# 七、重新讨论迭代器的继承与组合

你的迭代器例子实际上包含了几种不同层次的能力，我建议分别建模。

## 7.1 迭代器组合

例如容器套容器：

```elite
Array<Array<int>>
```

我们可以构建一个扁平化迭代器。

```elite
class FlattenIterator<A, B> {
    A outer;
    B inner;

    func next() -> Value? {
        // 先遍历 inner
        // inner 结束后推进 outer
    }
}
```

```text
Outer Iterator
    │
    ├── [1, 2, 3]
    ├── [4, 5]
    └── [6, 7, 8]

Result:

1 → 2 → 3 → 4 → 5 → 6 → 7 → 8
```

这是典型的组合，两个迭代器分别维护状态。

类似的还有：

```elite
ZipIterator<A, B>
MergeIterator<A, B>
FilterIterator<A>
TransformIterator<A, F>
```

它们通过协调已有迭代器构建新的遍历行为。

## 7.2 迭代能力的继承

假设一个迭代器能够遍历数组：

```elite
class ArrayIterator<T> {
    func next() -> T?;
    func previous() -> T?;
    func at(usize index) -> T;
}
```

另一个迭代器能够遍历树：

```elite
class TreeIterator<T> {
    func next() -> T?;
    func parent();
    func left();
    func right();
}
```

我们希望构建：

```elite
class HybridIterator<T>
    : ArrayIterator<T>,
      TreeIterator<T>
{
}
```

它可以具备两者的操作能力。

但是这里需要明确一个问题。当两个父类型都定义了 `next()` 时，应当采取什么行为？

可能是：

- 根据当前目标类型进行静态选择。
- 根据运行时目标类型进行动态选择。
- 先遍历数组，再遍历树。
- 按照用户自定义顺序交叉遍历。
- 根据统一数据结构的逻辑顺序进行遍历。

因此，继承可以提供操作的实现，但遍历顺序仍然是一项需要定义的语义。

## 7.3 对同时具有两种特性的目标进行遍历

例如你所说的前半部分是数组、后半部分是树的数据结构。

```text
HybridContainer

┌──────────────────────────┐
│ Array                    │
│ [A] [B] [C] [D]          │
└──────────────────────────┘
             │
             ▼
            [E]
           /   \
         [F]   [G]
         / \
       [H] [I]
```

可以构造一个统一的游标：

```elite
class HybridIterator<T>
    : ArrayIterator<T>,
      TreeIterator<T>
{
    enum Position {
        ArrayPart(usize),
        TreePart(Node*),
        End
    }

    Position current;

    override func next() -> T? {
        // 根据当前位置选择推进规则
    }
}
```

它可以复用已有的数组和树遍历算法，并且增加从数组区域切换到树区域的规则。

这里我认为还可以引出一个更加通用的概念。

**将遍历算法与数据的拓扑结构分离。**

```elite
protocol Traversable {
    type Position;
    type Value;

    func begin() -> Position;
    func next(Position p) -> Position;
    func read(Position p) -> Value;
    func ended(Position p) -> bool;
}
```

不同容器可以提供自己的位置类型与推进规则。

通用迭代器可以根据目标具备的能力生成具体实现。

```elite
func Iterator(T: Type) -> Type {
    // 根据 T 的遍历能力生成迭代器
}
```

这就再次与 Elite 的类型计算系统结合起来了。

# 八、继承与组合可以形成一套类型运算

结合此前讨论的类型作为一等对象，我认为 Elite 可以直接将继承和组合定义为类型运算。

例如：

```elite
type C = Compose(A, B);
```

产生：

```elite
struct C {
    A a;
    B b;
}
```

而：

```elite
type D = Inherit(A, B);
```

产生具有两个类型特性的统一结构。

进一步，类型系统可以提供以下基础操作。

| 类型运算 | 含义 |
|---|---|
| `Compose(A, B)` | 包含两个独立对象 |
| `Inherit(A, B)` | 继承两者的特性 |
| `Merge(A, B, rules)` | 根据规则合并类型结构 |
| `Extend(A, fields)` | 为类型增加成员 |
| `Select(A, members)` | 选择部分成员或能力 |
| `Exclude(A, members)` | 移除指定成员并检查依赖 |
| `Rename(A, mapping)` | 重命名成员 |
| `Implement(A, protocol)` | 实现指定契约 |
| `Intersect(A, B)` | 表达同时满足两个类型约束 |
| `Union(A, B)` | 表达两种可能类型之一 |

这里需要特别区分 `Intersect` 和 `Merge`。

前者描述一个类型需要满足哪些条件，后者负责构造一个具体的新类型。

这种设计可以使继承本身成为普通的编译时函数。

```elite
func OrderedHashTable(K: Type, T: Type) -> Type {
    let hash = HashTable(K, T);
    let list = LinkedList(T);

    let result = Type.merge(hash, list);

    result.mergeNestedType(
        hash.Node,
        list.Node
    );

    result.share(
        hash.Node.value,
        list.Node.value
    );

    return result.build();
}
```

而：

```elite
class OrderedHashTable<K, T>
    : HashTable<K, T>,
      LinkedList<T>
{
}
```

可以作为这种类型运算的高级语法。

**如此一来，继承规则本身也可以由库进行定义。**

这非常符合 Elite 最初的设计目标。

# 九、继承能够发展为特性的自由切分与组合

你在最初的设计目标中提到：

> 对于复杂项目，希望能够从任意维度拿出某些代码，并和其他库的某些功能组合在一起。

我认为现在的继承设计，已经开始接近这个目标。

例如，我们定义一个图形对象：

```elite
class GameObject
    : Transform,
      Renderable,
      Physical,
      Serializable,
      NetworkSync
{
}
```

其中多个特性都需要访问：

```elite
position
rotation
scale
```

如果这些特性使用组合，往往需要管理大量相互引用。

如果允许特性声明自己需要的状态：

```elite
trait Renderable {
    requires Transform transform;
    requires Mesh mesh;

    func render() {
        draw(mesh, transform);
    }
}
```

```elite
trait Physical {
    requires Transform transform;
    requires float mass;

    func simulate(float dt) {
        // 修改 transform
    }
}
```

最终类型统一提供：

```elite
class GameObject : Renderable, Physical {
    Transform transform;
    Mesh mesh;
    float mass;
}
```

那么多个功能可以共享同一个 Transform。

编译器可以检查：

- 是否满足所有特性的字段需求。
- 哪些字段可以共享。
- 哪些特性存在冲突。
- 哪些操作可能并发修改同一个对象。
- 哪些特性可以被独立移除。
- 哪些功能形成循环依赖。

甚至能够根据构建目标生成不同版本。

```elite
type ServerObject = GameObject
    without Renderable;

type ClientObject = GameObject
    without ServerSimulation;
```

当然，只有剩余功能的依赖仍然完整时，切分才能成功。

这种设计与以下研究领域有直接联系：

- Traits
- Mixins
- Feature-Oriented Programming
- Software Product Lines
- Role-Oriented Programming
- Aspect-Oriented Programming

其中，**Feature-Oriented Programming（面向特性编程）**尤其值得你关注，它所解决的问题与你最初提出的按功能维度切分大型系统非常接近。

# 十、对继承的成本也需要进行建模

继承的复杂性，很大程度上来源于它所引入的隐式依赖。

例如，一个类型：

```elite
class C : A, B {
}
```

它可能隐式继承：

- 数十个字段。
- 数百个函数。
- 多个内部类型。
- 多个构造过程。
- 多个析构过程。
- 多组前置条件和后置条件。
- 多组资源管理规则。

Elite 可以利用此前设计的编译器反射能力，向开发者展示完整的继承结果。

例如：

```elite
let info = reflect(OrderedHashTable);

info.fields;
info.inheritedMethods;
info.sharedStorage;
info.constraints;
info.initializationOrder;
info.memoryLayout;
```

命令行工具：

```bash
elite inspect OrderedHashTable --inheritance
```

可能得到：

```text
OrderedHashTable<string, int>

Inherited:
  HashTable<string, int>
  LinkedList<int>

Merged Types:
  HashTable.Node + LinkedList.Node → Node

Shared Fields:
  Node.value
  size

Independent Fields:
  Node.prev
  Node.next
  Node.collision
  buckets

Overridden Operations:
  insert
  remove
  clear

Required Invariants:
  HashIndex.elements == LinkedIndex.elements
  Every element has exactly one owner
  Every key is unique
```

甚至允许开发者直接查看合并后的等价结构。

这一点非常重要。既然 Elite 希望提供强大的抽象能力，就应当同时提供足够强大的**抽象展开与解释能力**。

# 十一、值得重点研究的论文和项目

围绕本次继承设计，我建议加入以下研究专题。

| 研究方向 | 代表工作 | 对 Elite 的意义 |
|---|---|---|
| Family Polymorphism | Erik Ernst，2001 | 一组内部类型协同继承 |
| Nested Inheritance | Nystrom、Chong、Myers，2004 | 嵌套类的继承与扩展 |
| Mixin-based Inheritance | Bracha、Cook，1990 | 可组合的继承单元 |
| Traits | Schärli 等，2003 | 细粒度行为复用 |
| Feature-Oriented Programming | AHEAD、FeatureHouse | 按功能维度组合软件 |
| Virtual Classes | BETA、gbeta | 可被扩展的内部类型 |
| CLOS | Common Lisp Object System | 多继承、方法组合 |
| Eiffel | 多继承、重命名、契约 | 继承冲突管理 |
| Boost.MultiIndex | 多索引容器 | 共享元素、多种索引 |
| Boost.Intrusive | 侵入式数据结构 | 共享对象的内部链接 |
| Scala Traits | Trait Linearization | 多个特性的组合顺序 |
| Rust Traits | Associated Types | 关联类型和泛型约束 |

其中有四篇论文我认为值得优先阅读：

1. **Family Polymorphism** — Erik Ernst，2001。
2. **Nested Inheritance** — Nathaniel Nystrom、Stephen Chong、Andrew C. Myers，2004。
3. **Mixin-based Inheritance** — Gilad Bracha、William Cook，1990。
4. **Traits: Composable Units of Behaviour** — Nathanael Schärli 等，2003。

这些是基于已有研究知识整理的阅读方向，本轮尚未逐篇查阅原文。

---

# 十二、我对 Elite 继承系统的最终建议

我建议 Elite 将面向对象系统建立在以下六个基本概念之上。

| 概念 | 职责 |
|---|---|
| Struct | 定义物理数据结构 |
| Trait | 定义可以复用的功能特性及其需求 |
| Protocol | 定义对外的接口与行为契约 |
| Composition | 组织独立的对象与状态 |
| Inheritance | 继承并统一结构、行为及关联类型 |
| Type Function | 定义上述能力的构造及组合规则 |

其中，`Class` 可以是这些基本能力组合出来的一种高级类型。

```text
                    Class
                      │
       ┌──────────────┼──────────────┐
       ▼              ▼              ▼
    Structure      Behavior       Contract
       │              │              │
       ▼              ▼              ▼
     Struct         Trait         Protocol
       │              │              │
       └──────────────┼──────────────┘
                      ▼
              Type Computation
```

这样设计还有一个非常重要的好处。

编译器核心只需要提供必要的类型构造、成员身份、布局计算、行为绑定和约束验证机制。具体怎样构造类、怎样实现继承、怎样合并多个特性，可以进一步开放给标准库甚至用户库。

我认为你这次提出的 Ordered Hash Table 例子，可以直接成为 Elite 继承系统的一项验收标准：

> 两个独立开发的数据结构库，在双方遵守适当的扩展契约的前提下，能否通过类型继承与结构合并，构造出一个共享元素身份、共享存储、共享生命周期、同时拥有两套完整索引能力的新数据结构，并且无需修改原有库的源代码？

如果能够很好地解决这一问题，那么 Elite 的继承机制就有机会真正超越传统的类成员复用，发展成为一种**面向数据结构和功能特性的组合机制**。

而且这一机制能够直接服务于你最开始提出的目标——让大型复杂软件可以按照不同的功能维度被切分、理解、扩展和重新组合。

---

<a id="R6"></a>

## R6　OO 与泛型

我认为这一次的思考触及了 OO 与泛型之间一个非常本质的问题：**谁有权为一个类型定义新的操作，以及这种操作如何获得与原生成员函数相同的语义能力。**

结合之前讨论的继承、类型计算和库的设计，我觉得 Elite 可以尝试建立一个统一的数据结构与操作模型，将成员函数、普通函数、泛型函数、接口实现、扩展方法和多态调用放在同一个体系下。

# 一、将程序理解为数据结构与操作构成的图

你提出的数据结构作为实体，函数作为边的理解，我认为非常有价值。

例如：

```elite
struct Image;
struct Texture;
struct File;
struct Device;
```

它们之间可以发生各种操作。

```elite
func load(File file) -> Image;

func upload(Device device, Image image) -> Texture;

func save(Image image, File file);

func resize(Image image, int width, int height) -> Image;
```

从整体上看：

```text
             load
     File ──────────► Image
       ▲                │
       │                │ resize
       │                └──────┐
       │                       │
       │ save                  ▼
       └──────────────────── Image
                               │
                    Device ────┤ upload
                               ▼
                            Texture
```

实际上，一个函数可能同时连接多个输入类型和多个输出类型，因此将其理解为一个有向超图（Directed Hypergraph）更加准确。

而传统 OO 通常要求我们将某个操作归属到一个特定的类型。

例如：

```elite
image.upload(device);
```

或者：

```elite
device.upload(image);
```

两个写法在不同的业务语境下都有合理性。

但从数据关系上看，这个操作同时依赖 `Image` 和 `Device`，并产生 `Texture`。

因此，我建议 Elite 在底层语义上将函数独立建模。

**函数的定义位置、调用方式、访问权限和分派方式，分别作为独立的属性。**

这将为后续的 OO 和泛型统一提供基础。

# 二、统一普通函数与成员函数

假设我们定义一个简单的数据结构。

```elite
struct Vector3 {
    float x;
    float y;
    float z;
}
```

普通函数：

```elite
func length(const Vector3& v) -> float {
    return sqrt(v.x * v.x + v.y * v.y + v.z * v.z);
}
```

可以支持两种调用形式：

```elite
length(v);

v.length();
```

进一步允许将方法声明在类型外部。

```elite
func Vector3.length() -> float {
    return sqrt(x * x + y * y + z * z);
}
```

或者：

```elite
extend Vector3 {
    func length() -> float {
        return sqrt(x * x + y * y + z * z);
    }

    func normalize() {
        let len = length();

        x /= len;
        y /= len;
        z /= len;
    }
}
```

这里与已有语言中的以下机制有相似之处：

| 语言 | 相关机制 |
|---|---|
| D | Uniform Function Call Syntax |
| Nim | Method Call Syntax |
| C# | Extension Methods |
| Kotlin | Extension Functions |
| Swift | Extensions |
| Rust | impl 与 Trait |
| Julia | Multiple Dispatch |
| Go | Method Receiver |

但 Elite 可以继续深入，使外部定义的方法拥有以下能力：

- 点运算符调用。
- 泛型匹配。
- 类型内部名称解析。
- 经授权的私有成员访问。
- 运算符实现。
- 接口实现。
- 静态及动态多态。
- 编译时生成。
- 方法级别的访问约束。

这些能力应该可以独立选择。

# 三、泛型成员函数与批量扩展

这是你提出的核心需求。

假设我们有以下结构：

```elite
struct User {
    string name;
    int age;
}

struct Product {
    int id;
    string name;
    double price;
}

struct Message {
    string sender;
    string content;
}
```

现在希望所有这些类型都拥有以下方法：

```elite
user.toJson();
product.toJson();
message.toJson();
```

传统实现通常有几种选择。

- 逐个添加成员函数。
- 使用外部模板函数。
- 通过继承统一基类。
- 使用反射。
- 使用宏自动生成。
- 实现一个公共接口。

Elite 可以允许直接对一组类型声明扩展。

以下使用候选语法。

```elite
extend<T: Struct> T {
    func toJson() -> string {
        let json = JsonObject();

        comptime for field in T.fields {
            json[field.name] = self.$(field.name);
        }

        return json.stringify();
    }
}
```

引入相应的库之后：

```elite
import serialization.json;

user.toJson();
product.toJson();
message.toJson();
```

编译器根据调用对象的类型，判断扩展是否适用，并生成或选择对应的实现。

还可以对类型进行更精确的筛选。

```elite
extend<T: Numeric> T {
    func squared() -> T {
        return self * self;
    }
}
```

```elite
extend<T: Iterable> T {
    func count() -> usize {
        // ...
    }
}
```

```elite
extend<T: HasFields<x, y, z>> T {
    func length() -> float {
        return sqrt(x*x + y*y + z*z);
    }
}
```

这种设计意味着，一个库可以向整个类型集合添加新能力。

**泛型可以用于生成一组新的成员关系。**

# 四、泛型扩展需要支持多态

传统扩展方法有一个常见限制，即只能根据调用点的静态类型选择实现。

例如：

```elite
class Shape {
}

class Circle : Shape {
    float radius;
}

class Rectangle : Shape {
    float width;
    float height;
}
```

我们希望在一个外部库中添加面积计算。

```elite
extend Circle {
    func area() -> float {
        return PI * radius * radius;
    }
}

extend Rectangle {
    func area() -> float {
        return width * height;
    }
}
```

然后：

```elite
Shape& shape = new Circle();

shape.area();
```

希望能够根据真实的运行时类型调用 `Circle.area()`。

这就涉及了一种非常重要的机制：

**Open Methods（开放方法）**，以及与之相关的 **Open Multimethods（开放多方法）**。

传统 OO 的虚函数通常要求基类提前声明某个可动态调用的方法。开放方法则允许在类型定义完成之后继续增加多态操作。

## 4.1 外部定义的多态函数

例如：

```elite
open func area(Shape& shape) -> float;
```

针对不同类型提供实现：

```elite
impl area(Circle& shape) -> float {
    return PI * shape.radius * shape.radius;
}
```

```elite
impl area(Rectangle& shape) -> float {
    return shape.width * shape.height;
}
```

调用：

```elite
Shape& shape = getShape();

shape.area();
```

编译器或者运行时可以根据实际类型完成分派。

这使得一个数学库、渲染库、序列化库能够独立地为已有类型添加多态操作。

## 4.2 多参数多态

进一步考虑碰撞检测。

```elite
collide(Circle, Circle);
collide(Circle, Rectangle);
collide(Rectangle, Rectangle);
```

传统 OO 通常需要使用 Visitor 或 Double Dispatch。

Elite 可以直接声明：

```elite
open func collide(Shape& a, Shape& b) -> bool;
```

```elite
impl collide(Circle& a, Circle& b) -> bool {
    // ...
}
```

```elite
impl collide(Circle& a, Rectangle& b) -> bool {
    // ...
}
```

```elite
impl collide(Rectangle& a, Rectangle& b) -> bool {
    // ...
}
```

使用时：

```elite
Shape& a = getShape();
Shape& b = getShape();

a.collide(b);
```

编译器可以根据两个对象的实际类型选择实现。

这个模型与你提出的「函数作为连接多个数据实体的边」高度一致。

一个操作可以对多个参与者同时进行多态分派。

# 五、这里涉及一个经典的编程语言研究问题

这个问题被称为 **Expression Problem（表达式问题）**。

1998 年，Philip Wadler 对这一问题进行了经典表述。

假设我们拥有一些表达式类型：

```text
Expr
├── Number
├── Add
└── Multiply
```

以及一些操作：

```text
evaluate
print
optimize
serialize
```

传统面向对象的组织方式，通常按类型划分代码。

```text
Number
 ├── evaluate
 ├── print
 └── optimize

Add
 ├── evaluate
 ├── print
 └── optimize
```

添加新的类型容易，添加新的操作则可能需要修改已有类型。

传统代数数据类型与模式匹配的组织方式，往往按操作划分。

```text
evaluate
 ├── Number
 ├── Add
 └── Multiply

print
 ├── Number
 ├── Add
 └── Multiply
```

添加新的操作容易，添加新的数据类型则可能需要修改已有操作。

可以将这一问题表示为一个矩阵。

| 类型 / 操作 | evaluate | print | optimize | serialize |
|---|---|---|---|---|
| Number | ✓ | ✓ | ✓ | ✓ |
| Add | ✓ | ✓ | ✓ | ✓ |
| Multiply | ✓ | ✓ | ✓ | ✓ |
| Divide | ✓ | ✓ | ✓ | ✓ |

OO 倾向于按行扩展。

函数式编程中的传统封闭代数数据类型倾向于按列扩展。

而你的设想是：

**允许开发者从行、列以及任意局部区域扩展这个矩阵，同时保持静态类型安全、独立编译和已有代码的可用性。**

这也和你之前提出的代码自由切分与组合目标形成了直接联系。

参考资料：

- [The Expression Problem — Philip Wadler](https://homepages.inf.ed.ac.uk/wadler/papers/expression/expression.txt)
- [Julia — Methods](https://docs.julialang.org/en/v1/manual/methods/)
- [CLOS — Generic Functions and Methods](https://www.lispworks.com/documentation/HyperSpec/Body/07_f.htm)
- [YOMM2 — Open Multimethods for C++](https://github.com/jll63/yomm2)

还有一篇非常值得研究的论文：

**MultiJava: Modular Open Classes and Symmetric Multiple Dispatch for Java**，2000。

它研究的就是如何在保留模块化和静态类型检查的前提下，实现开放类与多参数动态分派。

# 六、最重要的问题：外部函数如何获得内部访问权限

这是你提出的需求中，我认为最需要精心设计的部分。

假设：

```elite
class Account {
    private int balance;

    public func deposit(int amount) {
        assert(amount > 0);

        balance += amount;
    }
}
```

现在一个外部库写道：

```elite
extend Account {
    func setBalance(int value) {
        balance = value;
    }
}
```

如果外部扩展自动拥有所有私有成员的访问权，那么任何库都可以破坏 `Account` 的内部约束。

这样访问控制就失去了意义。

但如果所有外部扩展永远只能访问 public 成员，那么你希望的批量泛型成员函数又很难实现。

我建议引入一种更加精细的机制。

## 6.1 将访问权限作为可授予的能力

```elite
class Account {
    private int balance;
    private string owner;
    private string credential;

    grant serialization.read(balance, owner);
}
```

序列化库提供：

```elite
extend<T: Serializable> T {
    func toJson() -> string {
        // 访问已授权字段
    }
}
```

这里可以读取 `balance` 和 `owner`，但不能读取 `credential`，也不能修改任何字段。

还可以声明：

```elite
grant database.read;
grant database.write;
grant debugger.inspect;
```

具体权限应该绑定到可验证的声明身份和操作范围，避免其他包仅通过使用相同名称就能获得权限。

## 6.2 泛型友元

C++ 中已有 `friend`，但 Elite 可以将其推广。

```elite
class User {
    private string name;
    private int age;

    friend Serializer<User>;
    friend DatabaseMapper<User>;
}
```

或者对一类生成行为授权：

```elite
@derive(Serialize, Deserialize, Debug)
class User {
    private string name;
    private int age;
}
```

这种授权可以允许指定的代码生成器为当前类型生成内部方法。

编译器在生成后仍然检查其访问边界。

## 6.3 由类型提供受控的数据视图

还有一种我更推荐用于通用库的方法。

```elite
class Account {
    private int balance;
    private string owner;
    private string credential;

    view Serializable {
        owner;
        balance;
    }

    view Debuggable {
        owner;
        balance;
    }

    view Persistent {
        owner;
        balance;
        credential;
    }
}
```

不同的泛型函数可以根据不同的数据视图进行操作。

```elite
extend<T: Serializable> T {
    func toJson() -> string {
        comptime for field in T.view(Serializable) {
            // ...
        }
    }
}
```

这样，类型作者可以将内部表示划分为不同层次的外部接口。

这也可以和你之前提出的「多个维度展示同样的代码」统一起来。

同一个对象可以拥有：

- 运行时视图。
- 序列化视图。
- 数据库视图。
- 脚本视图。
- 调试视图。
- 网络传输视图。
- AI 分析视图。

这些视图可以在编译期生成，很多情况下不需要额外的运行时对象。

# 七、基于所有权的访问控制

你最后提出的这部分，我认为比传统 `public`、`private`、`protected` 的设计更接近真正的资源安全问题。

传统访问控制主要回答：

> 哪段代码可以访问某个成员？

所有权访问控制还要回答：

> 当前操作有权影响哪些对象的状态？

这两者是不同的维度。

考虑：

```elite
class Scene {
    Camera camera;
    Array<Object> objects;
    weak Renderer& renderer;
}
```

这里：

```text
Scene
│
├── owns Camera
│
├── owns Array<Object>
│   ├── owns Object A
│   ├── owns Object B
│   └── owns Object C
│
└── weak reference ──────► Renderer
```

按照你的设想：

```elite
func Scene.update() {
    camera.move();          // 允许

    objects[0].update();    // 允许，假设独占拥有

    renderer.reset();       // 默认禁止
}
```

因为 `Renderer` 属于当前对象之外的状态。

我们可以将 `Scene` 直接或间接独占拥有的数据集合，定义为它的**所有权区域（Ownership Region）**。

```text
Owned(Scene) = {
    Scene,
    Camera,
    Array<Object>,
    Object A,
    Object B,
    Object C
}
```

那么，一个普通成员函数的默认写权限可以定义为：

\[
Writes(f) \subseteq Owned(self)
\]

也就是说，函数能够修改的已有对象默认局限于 `self` 的所有权区域。

局部变量以及新创建且尚未逃逸的对象可以另外允许修改。

这种语义非常适合进行静态副作用分析。

# 八、重新定义 pure、const 和 mut

这里我希望对术语做一些区分，因为你提出的 `pure` 和 `const` 与现有语言中的常见定义有一些差异。

你希望：

- 普通函数默认不影响外部状态。
- 成员函数可以修改自己拥有的数据。
- `const` 函数连自己拥有的数据也不能修改。

这种设计很有价值。

不过，在经典函数式编程的语义中，修改调用者可观察到的 `self` 状态通常已经属于副作用。

因此我建议 Elite 建立一个更细致的效果系统。

## 8.1 普通成员函数

```elite
func Player.move(Vector3 delta) {
    position += delta;
}
```

默认允许修改自身拥有的数据。

```text
Reads:  self, arguments
Writes: owned(self)
```

## 8.2 const 成员函数

```elite
const func Player.getPosition() -> Vector3 {
    return position;
}
```

不允许修改自身以及通过所有权关系拥有的内部对象。

```elite
const func Scene.inspect() {
    camera.move();          // 错误
    objects.clear();        // 错误
}
```

这是一种深层只读约束（Deep Const）。

## 8.3 pure 函数

```elite
pure func add(int a, int b) -> int {
    return a + b;
}
```

要求没有可观察的外部副作用，也不依赖未显式提供的可变环境状态。

例如：

```elite
pure func calculate() -> int {
    return globalCounter;   // 错误
}
```

```elite
pure func calculate() -> int {
    return random();        // 默认错误
}
```

但允许使用局部可变状态完成计算：

```elite
pure func sum(Array<int> values) -> int {
    int result = 0;

    for value in values {
        result += value;
    }

    return result;
}
```

局部变量的变化不会影响函数外部，因此仍然可以视为纯计算。

## 8.4 显式外部副作用

当函数确实需要修改其他对象时，要求显式声明。

```elite
func transfer(
    mut Account& source,
    mut Account& target,
    int amount
) {
    source.withdraw(amount);
    target.deposit(amount);
}
```

或者：

```elite
func Scene.render(mut Renderer& renderer) {
    renderer.draw(objects);
}
```

通过函数签名，调用者就能够知道哪些数据会被改变。

## 8.5 建议的访问矩阵

| 操作 | 普通成员函数 | const 成员函数 | pure 函数 |
|---|---|---|---|
| 修改局部变量 | 允许 | 允许 | 允许 |
| 修改新建私有临时对象 | 允许 | 允许 | 允许 |
| 修改 self | 允许 | 禁止 | 禁止可观察修改 |
| 修改 self 独占拥有的对象 | 允许 | 禁止 | 禁止可观察修改 |
| 修改普通借用参数 | 禁止 | 禁止 | 禁止 |
| 修改显式 mut 参数 | 允许 | 需显式授权 | 禁止可观察修改 |
| 修改全局变量 | 需声明 | 需声明 | 禁止 |
| 文件 IO | 需声明 | 需声明 | 禁止 |
| 读取外部可变状态 | 受权限约束 | 受权限约束 | 禁止隐式读取 |

如果希望完全保留你原来的命名，也可以将普通成员函数的默认约束称为对象内部纯度，并为真正的无外部副作用函数提供更严格的标记。

# 九、weak 指针不应该自动获得写权限

你的这个观点非常重要。

通常一个指针或者引用包含的概念太多了：

- 是否拥有对象。
- 是否保证对象存活。
- 是否允许修改。
- 是否允许共享。
- 是否允许跨线程。
- 是否允许转移。

建议将这些能力分开表达。

| 引用类型 | 生命周期保障 | 默认写权限 |
|---|---|---|
| `Owned<T>` | 独占拥有 | 允许 |
| `Borrow<T>` | 借用期内有效 | 禁止 |
| `MutBorrow<T>` | 独占借用期内有效 | 允许 |
| `Shared<T>` | 共享拥有 | 默认禁止 |
| `Weak<T>` | 不保持对象存活 | 禁止 |
| `RawPtr<T>` | 无自动保证 | 受 unsafe 规则约束 |

例如：

```elite
class Child {
    weak Parent& parent;

    func update() {
        value++;

        parent.value++;   // 错误
    }
}
```

如果确实需要修改 Parent，需要通过显式授权。

```elite
func Child.updateParent(mut Parent& parent) {
    parent.value++;
}
```

或者通过消息机制：

```elite
parent.send(ValueChanged(self.id));
```

后者属于显式的外部效果，也需要相应权限。

这个设计可以减少复杂对象图中的隐式状态传播。

尤其是在图形引擎、UI 系统、EDA、编译器内部的树和图结构中，上级对象拥有下级对象，而下级对象通过弱引用访问上级，是一种非常常见的模式。

# 十、所有权系统可以进一步支持并行编程

你最初设定的第八个目标是具有一定的并行编程优势。

如果精确描述了成员函数能够访问和修改哪些数据，那么编译器就具备了判断部分操作能否并行执行的基础。

例如：

```elite
class World {
    Physics physics;
    Animation animation;
    Audio audio;
}
```

```elite
func updatePhysics() {
    physics.update();
}
```

```elite
func updateAnimation() {
    animation.update();
}
```

```elite
func updateAudio() {
    audio.update();
}
```

如果编译器可以证明三个模块拥有互不重叠的可变状态，并且不存在其他冲突副作用，则可以安全地允许：

```elite
parallel {
    updatePhysics();
    updateAnimation();
    updateAudio();
}
```

更一般地，对于两个操作 \(A\) 和 \(B\)，设：

- \(R_A\) 为 A 的读取集合。
- \(W_A\) 为 A 的写入集合。
- \(R_B\) 为 B 的读取集合。
- \(W_B\) 为 B 的写入集合。

在没有额外同步机制的情况下，可以用以下条件检查访问冲突：

\[
W_A \cap W_B = \varnothing
\]

\[
W_A \cap R_B = \varnothing
\]

\[
R_A \cap W_B = \varnothing
\]

如果这些集合互不冲突，同时满足生命周期、线程安全及其他外部效果约束，就具备无数据竞争并行执行的条件。

进一步，函数可以声明更精细的访问范围。

```elite
func updatePhysics()
    reads(self.transform)
    writes(self.velocity)
{
    // ...
}
```

```elite
func updateAnimation()
    reads(self.transform)
    writes(self.skeleton)
{
    // ...
}
```

这与游戏引擎 ECS 的任务调度系统有直接联系。

也就是说，你提出的基于所有权的访问控制，可以同时服务于：

- 内存安全。
- 封装。
- 副作用控制。
- 并发安全。
- 编译器优化。
- 自动化代码分析。
- AI 对函数行为的理解。

# 十一、开放方法与泛型如何实现高效分派

回到系统编程语言对性能的要求，Elite 可以将多态实现划分为几个层级。

| 分派方式 | 决定实现的时机 | 运行时成本 |
|---|---|---|
| 静态函数 | 编译期 | 直接调用，可内联 |
| 泛型特化 | 编译期或特化期 | 可接近静态调用 |
| Witness Table | 类型或接口绑定时 | 间接调用 |
| Virtual Table | 对象类型确定后 | 间接调用 |
| Open Method | 链接期或加载期构建分派关系 | 取决于实现 |
| Multiple Dispatch | 一个或多个参数类型确定后 | 查表或分派逻辑 |
| JIT Specialization | 运行时 | 特化后可降低调用成本 |

这一部分可以充分利用之前提出的 Elite Package。

例如：

```text
geometry.elp
├── Shape
├── Circle
└── Rectangle

render.elp
├── render(Shape)
├── render(Circle)
└── render(Rectangle)

physics.elp
├── collide(Shape, Shape)
├── collide(Circle, Circle)
└── collide(Circle, Rectangle)
```

链接器能够看到这些跨包的类型和操作关系，并构建分派表。

如果最终程序的类型集合完全确定，还可以通过全程序分析消除部分动态分派。

对于运行时加载的新插件，则可以建立可更新的分派结构。

这又一次说明，之前讨论的二进制库格式、元数据和链接器设计，对于 Elite 的语言功能至关重要。

# 十二、必须解决扩展方法之间的冲突

开放扩展会带来一个重要的问题。

假设两个独立的库都为 `Image` 添加了方法。

```elite
import graphics;
import vision;

image.resize(100, 100);
```

两个库都定义了：

```elite
func Image.resize(int width, int height);
```

应该使用哪个？

我建议将冲突处理纳入语言规范，避免依赖导入顺序。

例如允许显式限定：

```elite
graphics.resize(image, 100, 100);

vision.resize(image, 100, 100);
```

或者：

```elite
image.graphics::resize(100, 100);
```

对于泛型扩展，可以采用约束包含关系决定优先级。

```elite
extend<T> T {
    func serialize();
}
```

```elite
extend<T: Numeric> T {
    func serialize();
}
```

```elite
extend int32 {
    func serialize();
}
```

当约束构成明确的包含关系时，可以选择更具体的实现。两个候选无法比较时，就要求显式消歧。

对于动态多态还要进一步处理：

- 不同包重复实现同一个分派项。
- 新增类型后缺少必要的实现。
- 新加载插件改变已有分派结果。
- 私有扩展意外影响其他模块。
- 多参数分派存在多个同等具体的候选。

这里涉及的研究关键词包括 **Coherence、Orphan Rules、Modular Type Checking**。

我倾向于让普通扩展具有模块作用域，让开放多态拥有显式声明的分派范围，只有被纳入该范围的实现才参与动态选择。

---

# 十三、值得进一步研究的理论与论文

结合你的思考，我建议为 Elite 新增以下研究专题。

| 研究方向 | 对 Elite 的意义 |
|---|---|
| Expression Problem | 数据类型和操作的双向扩展 |
| Open Classes | 在类型定义之外增加成员 |
| Open Multimethods | 外部多态与多参数分派 |
| Type Classes | 批量实现泛型行为 |
| Retroactive Modeling | 为已有类型补充接口实现 |
| Ownership Types | 基于所有权的数据访问 |
| Universe Types | 对象所有权与封装 |
| Region and Effect Systems | 描述函数影响的内存范围 |
| Capability-based Security | 精细化访问授权 |
| Deep Immutability | 深层常量约束 |
| Separation Logic | 分离资源与可修改区域 |
| Deterministic Parallelism | 根据访问区域验证并行行为 |

几篇特别值得关注的论文：

1. **MultiJava: Modular Open Classes and Symmetric Multiple Dispatch for Java**，2000。
2. **Ownership Types for Flexible Alias Protection**，1998。
3. **Universes: Lightweight Ownership for JML**，2005。
4. **Deterministic Parallel Java** 相关研究，尤其是 2009 年的 *A Type and Effect System for Deterministic Parallel Java*。
5. **Modular Typechecking for Hierarchically Extensible Datatypes and Functions**，1999。

以上是建议进一步查阅的研究线索，本轮没有逐篇核验原文。

# 十四、我建议 Elite 最终形成的统一函数模型

经过这几轮讨论，我认为 Elite 的函数可以拥有以下几个相互独立的维度。

| 维度 | 可选能力 |
|---|---|
| 定义位置 | 全局、类型内部、外部扩展、其他库 |
| 接收者 | 无、单个、多个 |
| 类型参数 | 具体类型、泛型、运行时类型 |
| 调用语法 | 普通调用、点调用、运算符、自定义语法 |
| 访问权限 | 公共、私有、授权视图、能力授权 |
| 所有权 | 借用、修改、移动、共享 |
| 副作用 | 纯计算、自身修改、外部修改、IO |
| 分派 | 静态、单分派、多分派 |
| 执行阶段 | 编译期、链接期、运行期 |
| 特化方式 | 单态化、共享实现、动态特化 |

这些维度共同描述一个函数。

例如：

```elite
extend<T: Serializable> T {
    public const func toJson() -> string {
        // ...
    }
}
```

编译器可以将其理解为：

```text
Function: toJson

Receiver: T
Constraint: Serializable
Dispatch: Static Generic
Access: Serializable View
Reads: self
Writes: None on existing objects
Result: string
```

这个模型同样适用于普通函数、成员函数和泛型扩展。

---

我认为，你这次提出的思想可以进一步提炼成 Elite 的三条基本设计原则：

**第一，数据结构与操作可以独立扩展。** 类型作者不需要提前知道未来所有可能作用于这个类型的操作。

**第二，操作的定义权和数据的访问权彼此独立。** 任何库都可以提出新的操作，但访问内部状态必须获得相应授权。

**第三，函数的影响范围应当能够被类型系统和编译器理解。** 默认将可修改状态限制在自身拥有的资源范围内，外部影响需要明确表达。

其中第三条尤其重要。它能够将 OO 的封装、泛型的复用、函数式编程的副作用控制、系统编程的所有权，以及并行编程的安全性建立在同一套语义基础之上。

这可能是 Elite 实现多范式融合时最值得坚持的一条技术路线。

---

<a id="P2"></a>

## P2　进度

我会把草案写进仓库的 `doc` 目录，按便于逐条评审的方式编号，区分你明确提出的目标、讨论中的候选方案和仍需验证的判断。先核对现有文档和仓库状态，再起草正文。

---

<a id="P3"></a>

## P3　进度

旧稿里有两处值得保留的细节：同包声明互见，但语法导入只在局部生效；二进制库原先计划直接采用 LLVM IR。新稿会保留前一条，并说明后来提出的独立包格式如何与 LLVM 后端共存。旧稿会原样保留。

---

<a id="P4"></a>

## P4　进度

草案已经写到类型与布局部分。我用变长结构体和二维数组算出了具体偏移，方便以后直接转成测试。接下来会把继承、泛型和访问控制放在同一个双索引容器示例里，检验这些规则能否一起成立。

---

<a id="P5"></a>

## P5　进度

双索引容器暴露了一个关键取舍：共享节点能解决重复存储，却无法给链表的 `pushBack(value)` 补出哈希键。我已把它列为继承设计的反例。接下来会写编译阶段、包格式和运行时特化，并用一次 SQL 查询说明它们如何配合。

---

<a id="P6"></a>

## P6　进度

主体已覆盖从源码解析到链接部署的全过程。我会补上评审议题、验证方法和参考文献，再检查章节引用、链接与示例格式。每个议题都会有固定编号，后续可以直接按编号讨论和修订。

---

<a id="R7"></a>

## R7　初稿交付

已整理完成 **[《Elite 语言与编译体系设计草案 v0.1》](/workspace/Elite/doc/Elite-design.md)**。

全文约 2 万字符，采用 Markdown 编写，共 14 章，包含设计原理、候选语法、编译器架构、技术取舍、反例分析、验证计划及参考文献。

## 草案目录

| 章节 | 主题 |
|---|---|
| 01 | 设计目标、优先级与历史基础 |
| 02 | 统一计算模型与编译器边界 |
| 03 | 类型系统、内存布局与 C 互操作 |
| 04 | 所有权、可变性与资源管理 |
| 05 | 函数契约、副作用、并行与错误处理 |
| 06 | 面向对象、泛型与开放方法 |
| 07 | 组合、继承与内部类型合并 |
| 08 | 自定义语法与多阶段编译前端 |
| 09 | 可组合的编译过程与扩展机制 |
| 10 | 动态类型、泛型与运行时特化 |
| 11 | 统一二进制软件包、链接与部署 |
| 12 | 端到端案例、开发工具与 AI |
| 13 | 实验设计与验证计划 |
| 14 | 待决问题与修订记录 |

## 草案的组织原则

我特意区分了四类内容，方便我们后续逐步定稿。

- **设计目标**：保留你提出的原始目标及其优先级。
- **原始设计**：保留 `entry`、`:=`、动态模板、递归继承等构想。
- **候选方案**：记录讨论中提出的实现机制及其适用条件。
- **开放问题**：列出尚未决定的设计取舍、反例及验证方法。

目前整理了 **16 个具有固定编号的待决设计问题**，后续可以逐项讨论、修改和记录决议。

我也保留了[原始设计文档](/workspace/Elite/doc/设计文档.md)，并在 [README](/workspace/Elite/README.md) 中增加了新草案入口。未修改编译器实现。

文档的章节编号、代码块及本地引用已检查。参考文献尚未逐篇核验，性能与安全性方面的预期也保留为待验证的研究假设。

## 建议的下一步

我建议从 **D01：语言核心与可扩展机制的边界** 开始讨论。

这是整个 Elite 设计中具有基础性影响的问题：

> 为了让绝大多数编程语言特性都能够通过库实现，Elite 编译器必须内建的最小能力集合究竟是什么？

这个问题的答案将直接影响类型系统、语法扩展、元编程、二进制格式、编译器自举以及整个语言生态的组织方式。

我们可以将这份草案作为持续演进的设计基线，每次集中讨论一个问题，充分比较方案，形成决议后再更新正文，直至完成正式设计。

---

<a id="P7"></a>

## P7　进度

上一版压缩掉了不少推导过程和阅读线索。我会保留草案正文，补写配套的设计讨论与阅读笔记，把每个方向的原始问题、候选方案、反例、延伸设想和对应资料串起来。

---

<a id="P8"></a>

## P8　进度

我把早期对 C、C++、托管语言和函数式语言的看法整理成了可比较的设计问题，也补回了 `entry` 最初的两种含义。短串入口是对象内偏移，长串入口要读取指针，这个差异会直接影响移动、借用和 C 接口。

---

<a id="P9"></a>

## P9　进度

我补回了表达式问题、类族继承、类型运算和语法冲突的推导，也写了几个能区分候选方案的反例。接下来会补全动态模板、二进制库和 AI 工具部分，并把阅读资料按研究问题归类，注明每项值得追查的机制。

---

<a id="P10"></a>

## P10　进度

阅读索引已按六组研究问题整理。我还用 Crossref 核对了此前提到的模块化类型检查论文，确认发表于 2002 年，纠正了早先写的 1999 年。现在会把扩写内容并入正文，检查章节、表格和目录跳转。

---

<a id="R8"></a>

## R8　扩写交付

已经重新扩写了 **[《Elite 语言与编译体系设计草案 v0.2》](/workspace/Elite/doc/Elite-design.md)**。

从上一版约 2 万字符扩充到 **4.5 万字符、14 章、77 个小节、两个附录**。

这次重点补充了之前被压缩掉的内容：

- **设计思想的演变**：为什么提出这些设计，传统语言遇到了什么问题。
- **设计推导过程**：从具体案例到一般机制，再到可能的语言实现。
- **扩展性思考**：包括族多态、开放多方法、类型运算、动态特化、ECS、效果系统等。
- **反例与设计矛盾**：记录每种方案可能失效的条件，以及替代方案的代价。
- **已有编译器的演进路线**：现有实现与新架构之间的衔接。
- **实验与验证方法**：如何判断一个设计是否真正具有优势。

另外专门增加了 **附录 B：阅读路线与研究问题**，分为六个专题：

| 专题 | 重点研究对象 |
|---|---|
| 语言库化与语法扩展 | Racket、SugarJ、Lean 4、Silver、AbleC、MPS |
| 类型计算与多阶段编程 | Zig、D、Nim、Terra、MetaOCaml、LMS |
| 所有权与安全检查 | Typestate、Koka、Liquid Haskell、Ownership Types |
| OO、泛型与继承 | Family Polymorphism、MultiJava、Traits、CLOS、Julia |
| 二进制格式与链接 | Swift ABI、BTF、LLVM、WebAssembly、MLIR |
| 动态代码生成与工具 | Copy-and-Patch、ORC JIT、Roslyn、Salsa |

每组资料都记录了**为什么要读、应该关注什么机制、希望解决 Elite 的哪个问题，以及可以设计什么实验**。尚未逐篇精读的文献也明确保留为待研究项。

今后我们可以把这份文档同时作为设计草案、研究笔记和设计决策记录。即使某个方案最终被否决，也保留它的设计动机、曾经考虑过的优势以及否决理由，避免多年以后重新思考同一个问题。

---

<a id="P11"></a>

## P11　进度

前两版按技术主题整理了材料，却把对话里最有帮助的部分拆散了：你想写出什么程序，现有做法卡在哪里，Elite 又让哪些事变得可行。我会重写开篇，用一套完整的程序把这些问题串起来，再让后面的章节承接具体设计。
