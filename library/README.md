# Elite 库与语言扩展

| 库 | 入口 | 示例 |
| --- | --- | --- |
| [单元测试](test/README.md) | `import library.test;` | [循环与断言](../test/unit/pass/main.e) |
| [已绑定代码](compiler/README.md#compilerir) | `import compiler.ir;` | [检查与改写函数副本](../examples/compiler/typed.e) |
| [代码描述](compiler/README.md) | `import compiler.model;` | [读取函数和类型](../examples/compiler/inspect.e) |
| [标准库](std/README.md) | `import std;`，也可按模块导入 | [容器与 IO](../examples/stdlib/stdlib.e) |
| [对象系统](oo) | `import library.oo;`，声明语法见 [oo.e](oo.e) | [对象](../examples/oo/objects.e)、[接口](../examples/oo/interfaces.e) |
| [多线程](thread/src/rules.e) | `import library.thread;` 和 `import std.thread;` | [线程](../examples/stdlib/threads.e)、[同步](../examples/stdlib/sync.e) |
| [变体](variant) | `import library.variant;`，见 [variant.e](variant.e) | [匹配](../examples/basics/variant.e) |
| [所有权](ownership) | `import ownership;` | [借用](../examples/ownership/basic/main.e) |
| [类型推断](inference) | `import inference;` | [推断](../examples/inference/basic/main.e)、[重载](../examples/inference/overloads/main.e) |

项目根目录的 `.elite-root` 让不同层级的示例共享这里的包。只有显式导入的扩展才会启用。详见[项目根目录与库查找](../doc/design/packages.md#项目根目录与库查找)。

[Variant](variant/src/rules.e)、[OO](oo/src/rules.e)、[Result](result/src/rules.e) 和 [Thread](thread/src/rules.e) 共用 Elite 入口 `expand(program: Syntax) -> Syntax`，按此顺序处理已启用的扩展。原生构建嵌入预先解析的语法树，交叉编译嵌入源码。修改后重新构建即可生效。OO 的继承检查、对象布局、构造函数和方法闭包均由规则生成。Elite 规则通过[编译期声明查询](../doc/compiler-guide.md#look-up-declarations-at-compile-time)选择分支与方法实现并生成调用。

[声明模板规则](template/src/rules.e) 由编译器自动调用，无需导入扩展。它们共用内置生成器的求值器，可分别接收多个 Syntax 参数并返回单个语法节点。以 [Stack](../examples/stdlib/stack.e) 的[调用示例](../examples/stdlib/templates.e) 为例，`application` 把内层调用解释为类型应用，`expand` 在需要实例化时生成声明块，`construct` 将外层调用指向实例的构造工厂。
