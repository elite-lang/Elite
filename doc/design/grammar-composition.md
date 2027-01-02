# 01.3　两个独立的库如何扩展同一套文法？

[回到语法专题](syntax.md#grammar-modules) · [总稿第 8 章](../Elite-design.md#elite-8) · [复现实验](grammar-cases/README.md) · D10、D11，研究记录

## 先区分三种成功

假设一家公司发布了一个查询语言。参数绑定库增加变量表达式，统计库增加包裹表达式的聚合函数。分别可以写变量和聚合还不够，用户还需要把变量放进聚合函数。更严格的条件是两个库各自只依赖原始语言，使用者不必把统计库的源码复制进参数库的子类。

为了排除 SQL 类型、词法和优化器的干扰，实验把文法缩小到三个记号。Base 只认 `x`。库 A（Ref）让 `r` 表示引用，库 B（Wrap）把任意表达式 `e` 包成 `(e)`，保留一个 Wrap 节点。第三个库 C（Red）也认识 `r`，但解释成红色。这里括号故意具有语义。

- **可并用**。两个库同时存在时，`r` 和 `(x)` 分别有效。
- **可嵌套**。`(r)` 得到 `Wrap(Ref)`。这要求 B 的内部引用仍能到达 A 的规则。
- **可独立组合**。A、B 各只依赖 Base，组合方不必复制或修改任一库的内部规则。交换两个无依赖的库时，结果不应无声变化。

还要做两种负测试。第一种让 A、C 对同一文本给出不同含义。第二种让 Base 接受 `x`，库增加 `xx`，要求消费完整输入。前者测同形冲突，后者测局部分支成功能否阻止更长的合法输入。

| 体系 | 复用单位 | 两个独立库如何接合 | 冲突发生在哪一层 |
|---|---|---|---|
| OMeta | 文法对象的方法 | 单继承下重建继承链，或显式调用外部文法 | 有序选择、接收者、动作 |
| Ohm 17 | 单父文法与规则体 | 集成方重用规则片段构造派生链 | 声明误用时报错，合法的重叠选择按顺序 |
| SDF3 | 模块贡献的产生式 | 汇总模块导入两库，共同贡献同一语法类别 | 组合后可能有多棵推导树，应用消歧约束 |
| Lean 4 | 类别、语法节点种类、宏与细化器 | 两库注册到同一类别，以作用域决定可见性 | 局部匹配、优先级、细化和宏处理各有规则 |
| Racket | 读取器、词法绑定与展开器 | 宏按绑定共存，读取器在更早阶段另行组合 | 标识符导入冲突与字符分派覆盖不同 |

以下 OMetaJS、Ohm、Lean 4、Racket 有本地运行记录。SDF3 的推导依据官方文档，未生成解析表。各实验刻意使用各语言自然的扩展单位，Racket 部分不声称接受完全相同的表面文本。

## 一　OMeta：继承后，谁来解释内部调用？

Warth 与 Piumarta 的原始 OMeta 论文把产生式看作可继承和覆盖的行为。第 3 节用扩展 Java 语句和外部产生式调用展示两条路径。原论文使用 `<super stmt>` 等记法。下面采用第三方 Node 实现 **ometajs 4.0.0** 的 `^value`，两种记法不能混用。

```text
ometa Base {
  value = 'x' -> 'x',
  top = value:v end -> v
}
ometa Ref <: Base {
  value = 'r' -> 'ref' | ^value
}
ometa Wrap <: Base {
  value = '(' value:v ')' -> ('wrap:' + v) | ^value
}
```

`top` 从 Base 继承。调用 Ref.top 时，普通的 value 调用会到达 Ref.value。后者若不匹配 r，才显式回到父规则。Wrap 的内部调用同样依赖当前接收者。独立运行 Ref 和 Wrap 都不能识别 `(r)`。

```text
ometa Both <: Ref {
  value = '(' value:v ')' -> ('wrap:' + v) | ^value
}
```

实测 Both.top 得到 `wrap:ref`。外层 Both 接受左括号，内层再次进入 Both.value，左括号失败，父类 Ref 接受 r，返回外层处理右括号。**这个成功有代价，Both 重新写了 Wrap 的规则。** 它证明了动态调用可以贯穿继承链，却没有证明能直接合并两个既成子类。

原论文 `3.4 的 foreign 可以把一段输入交给一个指定文法处理，适合“进入另一个完整语言”。若把括号内部固定交给原始 Base，它仍然看不到后来的 Ref。要让原始 Wrap 采用调用者的完整环境，需要参数化委托或约定扩展入口。把两个外部解析器轮流试一遍只解决最外层选择。

```text
ometa RedFirst <: Ref { value = 'r' -> 'red' | ^value }
ometa RefFirst <: Ref { value = ^value | 'r' -> 'red' }
```

两者都接受 r，结果分别为 red 和 ref。选择本身已经决定了语义，后续工具很难知道作者是有意覆盖还是意外遮蔽。对 Elite 有价值的是普通递归调用与显式调用旧规则的区分。

资料：[原始论文 `3，尤其 `3.4](https://www.vpri.org/pdf/tr2007003_ometa.pdf) · [OMetaJS 项目](https://github.com/veged/ometa-js) · [实测源码](grammar-cases/compare.cjs)

## 二　Ohm：把新增、扩展和替换写成三种不同的操作

```ohm
Base { value = "x" }
Ref <: Base {
  value += ref
  ref = "r"
}
Wrap <: Base {
  value += wrap
  wrap = "(" value ")"
}
```

`=` 要求规则原来不存在。`:=` 要求父文法中存在同名规则并替换规则体。`+=` 要求父文法已有规则，并将新分支放在旧分支前面。`:= ... | newCase` 可以把旧规则放在前面。`...` 是父规则体的插入点。这里用单独的 wrap 规则，还让 value 的每个候选都只有一个子节点，避免 Ohm 的分支元数不一致。

Ohm 17 的一个文法声明指定一个父文法。不能将已经派生好的 Ref 和 Wrap 直接写成两个父类。实验让两个作者各交付一段规则声明，由集成方指定父文法。下列插值由 JavaScript 在构造文法时完成。

```js
const ref = 'value += ref\n ref = "r"'
const wrap = 'value += wrap\n wrap = "(" value ")"'
const gs = ohm.grammars(`
  Base { value = "x" }
  Ref <: Base { ${ref} }
  Wrap <: Base { ${wrap} }
  Both <: Ref { ${wrap} }
  Reverse <: Wrap { ${ref} }
`)
```

Both 和 Reverse 都接受 `(r)`。这是因为两个分支开头不同，且 wrap 内部的 value 继续使用最终文法。语义操作通过 `createSemantics`、`addOperation` 另行提供。两个语言片段都能解析，并不保证原有的求值器知道如何处理新增节点。发布时还须说明各个操作如何扩展。

### 两个经常混淆的错误

```ohm
Bad <: Base { value = "r" }
ShortFirst <: Base { value := ... | "xx" }
LongFirst <: Base { value += "xx" }
```

Bad 在构造文法时就因重复定义失败。后两套文法均合法。完整匹配 xx 时，ShortFirst 的旧规则先吃掉 x，局部选择结束，入口要求输入结束才发现余下一个 x，此时不会返回已成功的内部选择。LongFirst 则接受 xx。若把结束条件分别放进每个候选，失败的位置会改变，因此不能简单归纳成“PEG 从不回溯”。

同形实验为 ref 和 red 分别定义只接受 r 的规则。只调用 succeeded 无法发现差异，因此实验读取所选子节点的 ctorName。后扩展 red 时选择 red，后扩展 ref 时选择 ref。**测试扩展组合必须比较语法树或语义输出。**

资料：[Ohm 语法参考](https://ohmjs.org/docs/syntax-reference) · [语义 API](https://ohmjs.org/docs/api-reference) · [双顺序测试](grammar-cases/compare.cjs)

## 三　SDF3：让两个模块共同定义 Expr

以下每一段 module 声明属于独立文件，对应的 [Elite 语法模块](grammar-cases/sdf3) 由编译器测试验证。这里省略布局规则。

```text
module Base
context-free sorts Expr
context-free syntax
  Expr.X = "x"

module Ref
imports Base
context-free syntax
  Expr.Ref = "r"

module Wrap
imports Base
context-free syntax
  Expr.Wrap = "(" Expr ")"

module Both
imports Ref Wrap
context-free start-symbols Expr
```

Ref 和 Wrap 都向 Expr 添加产生式。Both 只导入模块并选定起始符号，未重写 Wrap。组合文法中有 `Expr ⇒ "(" Expr ")" ⇒ "(" "r" ")"`，因而预期得到 `Wrap(Ref())`。这最接近原始问题中两个库彼此不知情且只依赖基础文法的要求。SDF3 模块参考明确区分了模块导入和非终结符扩展，并说明不支持参数化模块。

### 当两条路径同时成立

为避免把完全相同的产生式是否被合并与真正的推导歧义混在一起，冲突例采用另一条推导路径。

```text
module Conflict
imports Ref Wrap
context-free start-symbols Expr
context-free sorts Color
context-free syntax
  Color.Red = "r"
  Expr.Paint = Color
```

此时 r 既可直接归约为 Expr.Ref，也可经 Color.Red 归约为 Expr.Paint。这里描述的是文法允许的两条推导，未断言某个 IDE 一定显示哪条报错。广义解析可以保留多棵树共享的解析森林。导入顺序本身不替作者选择含义。

SDF3 中不同约束解决不同问题。

- 词法上，若标识符也覆盖保留字，可用 `ID = "if" {reject}` 排除特例。跟随限制可阻止标识符提前结束。
- 表达式上，分别给 Plus 与 Times 指定左结合，再由集成模块声明相对优先级。该关系约束递归嵌套，不能当作任意两条规则的全局胜负表。
- 语义上，若同一个 r 在同一位置确实可能指两个概念，建议把颜色写成 `color(r)`，或让调用者选择只导入一个扩展。官方文档已弃用 `prefer` 和 `avoid`，不宜把它们当作长期冲突协议。

```text
context-free syntax
  Expr.Plus  = Expr "+" Expr {left}
  Expr.Times = Expr "*" Expr {left}
context-free priorities
  {Expr.Times} > {Expr.Plus}
```

集成模块可以声明两种运算的关系。该办法适用于一次性整合。对于 Elite 的多库场景，[讨论 01.4](syntax.md#inference) 改为优先研究通过公共约束自动推导。

资料：[Modules](https://spoofax.dev/references/sdf3/modules/) · [Context-free Syntax](https://spoofax.dev/references/sdf3/context-free-syntax/) · [Disambiguation](https://spoofax.dev/references/sdf3/disambiguation/)

## 四　Lean 4：把语法类别作为独立注册点

基础模块定义 ev 类别，以及把 ev 嵌入 Lean 项的入口。下面的代码来自 [Base.lean](grammar-cases/Base.lean)、[Ref.lean](grammar-cases/Ref.lean) 和 [Wrap.lean](grammar-cases/Wrap.lean)。各文件分别编译，后两个只导入 Base。

```lean
-- Base.lean
declare_syntax_cat ev
syntax "x" : ev
syntax "evalE[" ev "]" : term
macro_rules
  | `(evalE[x]) => `("x")
```

```lean
-- Ref.lean
import Base
namespace Ref
scoped syntax (name := refRule) "r" : ev
macro_rules
  | `(evalE[r]) => `("ref")
end Ref
```

```lean
-- Wrap.lean
import Base
namespace Wrap
scoped syntax "(" ev ")" : ev
macro_rules
  | `(evalE[($v:ev)]) => `("wrap:" ++ evalE[$v:ev])
end Wrap
```

使用方还导入了同样定义 r 的 Red。但只打开两个作用域。

```lean
import Ref
import Wrap
import Red
open scoped Ref Wrap
#eval evalE[(r)]  -- "wrap:ref"
#eval evalE[(x)]  -- "wrap:x"
```

这里存在两个递归过程。解析时 Wrap 的内部 ev 可以使用 Ref 的产生式。展开时 Wrap 把内部语法重新放进 evalE，让 Ref 的宏负责解释。若只做好第一个过程，就会出现“语法合法却无法生成项”的错误。

普通 syntax 默认可随传递导入生效。scoped syntax 让启用取决于命名空间，local syntax 则限制在当前节等局部范围。`open scoped` 不要求把整个命名空间的普通名称都打开。这个机制对讨论 01.1 特别有意义，提供库和选择记法可以是两个动作。

### 冲突实验一：直接在 term 上竞争

[Terms.lean](grammar-cases/Terms.lean) 定义两个不同种类的节点，拼写完全一致。

```lean
namespace First
scoped syntax (name := first) "probe!" : term
macro_rules | `(probe!) => `("ref")
end First
namespace Second
scoped syntax (name := second) "probe!" : term
macro_rules | `(probe!) => `("red")
end Second
open scoped First Second
#eval probe!
```

Lean 4.19.0 报告 `ambiguous, possible interpretations`，列出两个 String。把第二条语法改成下面一行，[Priority.lean](grammar-cases/Priority.lean) 得到 `"red"`。

```lean
scoped syntax (name := second) (priority := high) "probe!" : term
```

按参考手册，多个规则竞争时先比较局部消费长度，长度相同再比较声明优先级，仍同分则保存备选。进入能处理这些候选的细化上下文后，如果只有一个可成功细化，就可能选定它。`syntax:prec` 约束在何种优先级上下文中允许解析，与 `priority` 处理同长竞争是两件事。

### 冲突实验二：把竞争放进自定义类别

[Conflict.lean](grammar-cases/Conflict.lean) 同时 `open scoped Ref Red`，执行 `#eval evalE[r]`。本次实际报告为：

```text
elaboration function for '«termEvalE[_]»' has not been implemented
```

这和上面的顶层歧义不同。这里外层只有一个 evalE 入口，竞争发生在它的 ev 子节点。不能指望外层的两个精确宏模式自然把内部所有候选交给项细化器。该现象只证明这组程序在该版本的结果。正式实现应检查原始语法树中的 choice 节点并提供领域诊断，不宜把所有类似报错笼统归因于文法冲突。

还应区分多条语法与同一个节点种类的多个宏处理器。后者走宏分派，处理器可用 unsupportedSyntax 让其他已注册处理器接手。这与解析时的优先级各自独立。

资料：[Defining New Syntax](https://lean-lang.org/doc/reference/latest/Notations-and-Macros/Defining-New-Syntax/) · [Macros](https://lean-lang.org/doc/reference/latest/Notations-and-Macros/Macros/) · [语言实验入口](grammar-cases/Both.lean)

## 五　Racket：先问冲突发生在读取时还是展开时

### 保持现有括号语法，组合独立宏

[Racket 示例](grammar-cases/both.rkt) 把四个独立模块放在同一文件里。为便于观察，引用写作 `(r)`，外层写作 `(wrap e)`。示例的 evalE 是透明的宿主表达式入口，并不限制任意 Racket 表达式，不能据此推断已经定义了封闭的 ev 文法。

```racket
#lang racket/base
(module base racket/base
  (provide evalE x)
  (define x "x")
  (define-syntax-rule (evalE e) e))
(module ref racket/base
  (provide r)
  (define-syntax-rule (r) "ref"))
(module red racket/base
  (provide r)
  (define-syntax-rule (r) "red"))
(module wrap racket/base
  (provide wrap)
  (define-syntax-rule (wrap e) (string-append "wrap:" e)))
(require 'base 'ref 'wrap (prefix-in color: 'red))
(displayln (evalE (wrap (r))))
(displayln (evalE (wrap (color:r))))
```

结果为 `wrap:ref` 和 `wrap:red`。wrap 不需要枚举其他宏，它保留传进来的语法及绑定。若把 require 改为 `(require 'base 'ref 'wrap 'red)`，两个不同绑定试图占据同一导入名，实测在模块导入时报告 `identifier already required`。将 red 的 r 改名也可以用 `(rename-in 'red [r color:r])`。同一原始绑定的重复导入与不同绑定同名不是同一种冲突。

### 改变字符的读法

宏运行之前，读取器已经把文本变成语法对象。要让单个 @ 字符具有自定义读法，可以使用读取表。以下片段来自 [reader.rkt](grammar-cases/reader.rkt)。

```racket
(define (extend parent result)
  (make-readtable parent #\@ 'terminating-macro
    (case-lambda
      [(ch port) result]
      [(ch port src line col pos)
       (datum->syntax #f result (list src line col pos 1))])))
(define (test a b)
  (parameterize ([current-readtable (extend (extend #f a) b)])
    (displayln (read (open-input-string "@")))))
(test 'ref 'red)
(test 'red 'ref)
```

输出依次为 red、ref。新表在父表上重新指定同一个字符的处理器。此时还没有一个可由 prefix-in 改名的宏标识符。若两个库都希望独占 @，集成方必须协调读取协议，例如由同一个处理器再看后续标签。普通 require 并不会自行把两个文件读取器合为一体。

对于完全不同的文件语法，Racket 还可以通过 `#lang` 选择读取器与模块语言。这里要分别评估读取器能否嵌套、宏绑定能否共存、外部工具能否理解新语法，不能从其中一项推出另外两项。

资料：[Module Languages](https://docs.racket-lang.org/guide/module-languages.html) · [Importing Bindings](https://docs.racket-lang.org/guide/module-require.html) · [Readtables](https://docs.racket-lang.org/reference/readtables.html) · [Reader Extensions](https://docs.racket-lang.org/guide/reader-extension.html)

## 六　回到 Elite 的两个独立库

把 Ref 换成上一节的变量绑定，Wrap 换成数组元素展开。希望使用者能够同时引入 Binding 和 SpreadElement，得到 `[...$xs]`。综合上述实验，至少要回答下面四个问题。

1. **谁拥有扩展位置？** 建议由 Data 公开 Value 与 Element 两个声明身份。扩展引用包中导出的具体声明，避免仅凭名字把两个 DSL 的 Value 合并。若新增操作改变了结果种类，应考虑单独开放 Element。
2. **谁选择组合？** 建议让调用者选择可见的扩展集合。普通导入可提供构造 API 和安全检查。是否激活新语法另作显式选择。规则体对公开类别的递归引用使用当前组合环境，对私有辅助规则保持定义处绑定。
3. **谁有权消歧？** 为有意覆盖提供单独操作。若两个无依赖的扩展对同一输入给出不同解释，默认报告来源和最小冲突片段。先使用公共规则消歧，证据不足时可局部限定或禁用一个扩展。不要让包下载顺序、线程执行顺序或谁写了更大的数字决定含义。
4. **谁解释新节点？** 要求扩展同时提供到既有表示的转换或相应语义操作。若原有格式化器、检查器对新节点不完备，应准确说明缺失哪项能力。无法解释的语法不能被静默当成安全程序。

一种待评审的使用方式如下。这里只定义组合时的可观察行为，暂不决定后端采用何种算法。

```elite
grammar Template = Data with Binding, SpreadElement
grammar Plain = Data
```

`Template` 应能读入 `[...$xs]`，`Plain` 仍拒绝。若第三个库 Env 也用 `$xs` 表示环境变量，单靠把库命名空间改成 env 不能改变这段原始文本的含义。可以要求显式选择一个解释，也可以让 Env 另用 `${env:xs}`。优先级适合表达运算符嵌套，来源限定适合解决名字冲突，两者都无法替作者决定究竟要读哪一份数据。

### 仍需决定的取舍

| 方案 | 收益 | 需要付出的代价 |
|---|---|---|
| 只允许受限形式的扩展 | 可在组合阶段检查更多冲突 | 有些有意义的领域文法会被保守拒绝 |
| 保留多种推导并在使用处消歧 | 可以组合更多独立规则 | 诊断时机较晚，解析森林与后续检查有成本 |
| 按顺序选择 | 行为便于局部实现，有意覆盖容易 | 独立扩展可能遮蔽旧输入，必须明确谁决定顺序 |

建议先保留 D10 开放，以四项测试筛选方案。① 未引入扩展的旧文件解析树不变。② 两种无依赖导入顺序都能得到相同的组合树。③ 同形竞争给出两条规则的来源，或指出哪条显式选择生效。④ 扩展块结束后恢复原有文法。对一般上下文无关文法，不能承诺在导入时精确检出所有歧义。若要提供更强承诺，需要同时规定受限的文法子集。
