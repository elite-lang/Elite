# 语义上下文与 IR 构造

在提供包的 syntax 块中注册规则，在规则源码中 `import semantic;`。这些函数由编译期解释器提供，只能在上下文规则及其编译期辅助函数中调用。运行时没有这些符号。客户端只需直接导入提供包。

```elite
syntax Guard {
use Elite
bind semantic check inspect
bind semantic rewrite change
}
```

```elite
import semantic;

@comptime func inspect(n: Int) -> Bool {
    if (semanticText(n, "kind") != "CallExpr") { return true; }
    let target = semanticInt(n, "binding", 0);
    return target == 0 || semanticText(target, "name") != "forbidden";
}

@comptime func change(n: Int) -> Int {
    if (semanticText(n, "kind") == "BinaryExpr" &&
        semanticText(n, "type") == "Int" && semanticText(n, "op") == "+") {
        return semanticBuild("*", semanticInt(n, "left", 0), semanticInt(n, "right", 0));
    }
    return n;
}
```

上面的规则只用于演示。它拒绝已绑定到 `forbidden` 的调用，并把普通整数加法换成乘法。使用方式见[示例提供包](../../examples/semantic/guard/rules.e)和[直接导入的客户端](../../examples/semantic/app/main.e)。从仓库根目录运行以下命令，两个进程均应以 42 退出。

```sh
elite --run examples/semantic/app/main.e
elite-bootstrap --run examples/semantic/app/main.e
```

## 查询

检查和改写按先序访问客户端函数体，先执行检查，再收集改写。规则接收正整数节点句柄。只在本次访问中使用句柄，不依赖它的具体编号。查询缺失的关系返回 0，使用 0 作查询对象会报错。文本缺失时返回空串。

| 调用 | 含义 |
| --- | --- |
| `semanticText(n, "kind")` | 节点种类，例如 `Identifier`、`ReturnStmt` |
| `semanticText(n, "type")` | 已知类型名。没有类型信息的节点返回空串 |
| `semanticText(n, "name")` | 标识符拼写或声明名 |
| `semanticText(n, "file")` | 当前实现的源文件标识，不作为跨编译器稳定路径 |
| `semanticText(n, key)` | 读取文本字段，例如 `op` |
| `semanticInt(n, "binding", 0)` | 已解析的变量、参数或直接调用目标的声明 |
| `semanticInt(n, "typeDecl", 0)` | 可定位的具名结构体声明 |
| `semanticInt(n, key, 0)` | `root`、`parent`、`scope`、`function` 分别返回根、父节点、所在块和所在函数 |
| `semanticInt(n, "count", 0)`、`semanticInt(n, "child", i)` | 结构子节点数和第 i 个子节点，从 0 开始 |
| `semanticInt(n, "importCount", 0)`、`semanticInt(n, "import", i)` | 所在文件直接导入的单元数量与可用源码根。枚举顺序因实现而异 |
| `semanticInt(n, "begin", 0)`、`semanticInt(n, "end", 0)` | 源码字节区间，右端不包含在内 |
| `semanticInt(n, key, i)` | 具名字段的第 i 项，返回子节点或整数值，如 `parameters`、`left`、`value` |

## 改写

`check` 返回 Bool。返回 false 时报告规则名与拒绝的节点。旧的 `(String, String) -> Bool` 检查继续可用。`rewrite` 返回原句柄表示保留，返回 `semanticBuild` 产生的负句柄表示提交。所有规则读取原语义信息，父节点构建时使用已经改写的子节点。多个规则提交同一目标会报错。

- `semanticBuild("Int", k, 0)` 和 `semanticBuild("Bool", b, 0)` 构造同类型常量，布尔值只接受 0 和 1。
- `semanticBuild(op, x, y)` 支持 Int 的 `+`、`-`、`*`、`&`、`|`、`^`。可使用当前值和同次构造的结果，也可以按原顺序传入普通整数二元运算的左右子节点。对象专用后端对标量运算另有限制。
- 除字面量可直接替换外，改写须保留输入的一次求值。每次访问最多构造 64 个操作，展开成本上限为 256。检查阶段禁止调用构造器。

目前两端共用的是带类型的源码节点视图。可通过根、导入和绑定访问上下文，无法直接修改符号表、控制流、所有权状态或读取所有泛型实例和数据流分析缓存。合成节点、只含二进制 IR 的依赖和编译期折叠结果可能缺少可定位的源码或运行时值。不要将类型显示名视作跨模块的类型身份。

## 生成类型、函数与控制流

在提供包的普通 `.e` 文件中声明生成入口。客户端通过文件级 `import` 启用它。

```elite
syntax Flow {
use Elite
bind semantic generate buildFlow
}
```

同一包的规则文件提供一个公开的 `(Syntax) -> Syntax` 函数。参数是客户端的模块语法，返回值是包含声明的代码块。

```elite
@public func buildFlow(unit: Syntax) -> Syntax {
    return quote {
        struct Counter { let limit: Int; }
        func sumBelow(c: Counter) -> Int {
            let i = 0;
            let total = 0;
            while (i < c.limit) {
                total += i;
                i += 1;
            }
            return total;
        }
    };
}
```

生成阶段在解析客户端函数签名前完成。客户端能在形参、返回类型和函数体中使用生成的名称。编译器检查生成的声明和控制流，随后构造类型化 IR。生成函数体也会经过客户端启用的检查和改写。生成器无法读取尚未建立的绑定，依赖绑定的操作放到后续 `check` 和 `rewrite` 中。

[完整生成器](../../examples/semantic/flow/rules.e)用块编号和分派循环表达带两个入口的环。通过改变块内的跳转目标可以表示任意有限控制流图。这里生成的是 Elite 代码结构，后端负责建立基本块和 SSA，接口不暴露可写的后端指令指针。

```sh
elite --run examples/semantic/generated/main.e
elite-bootstrap --run examples/semantic/generated/main.e
```

[客户端](../../examples/semantic/generated/main.e)从两个入口执行生成的函数，两个进程都应以 42 退出。
