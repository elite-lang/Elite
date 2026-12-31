# Elite 库与语言扩展

| 库 | 入口 | 示例 |
| --- | --- | --- |
| [标准库](std/README.md) | `import std;`，也可按模块导入 | [容器与 IO](../examples/stdlib/stdlib.e) |
| [对象系统](oo) | `import library.oo;`，声明语法见 [oo.sdf3](oo.sdf3) | [对象](../examples/oo/objects.e)、[接口](../examples/oo/interfaces.e) |
| [变体](variant) | `import syntax library.variant;`，见 [variant.sdf3](variant.sdf3) | [匹配](../examples/basics/variant.e) |
| [所有权](ownership) | `import ownership;` | [借用](../examples/ownership/basic/main.e) |
| [类型推断](inference) | `import inference;` | [推断](../examples/inference/basic/main.e)、[重载](../examples/inference/overloads/main.e) |

项目根目录的 `.elite-root` 让不同层级的示例共享这里的包。只有显式导入的扩展才会启用。详见[项目根目录与库查找](../doc/design/packages.md#项目根目录与库查找)。

[Variant 生成规则](variant/src/rules.e)与 [OO 视图规则](oo/src/rules.e)用 Elite 编写，构建时嵌入编译器。修改后重新构建即可生效。两处 `Expand.cpp` 共用[语法遍历器](../src/AST/Rewrite.h)，负责识别变体类型和检查继承关系。Elite 规则通过[编译期声明查询](../doc/compiler-guide.md#look-up-declarations-at-compile-time)选择分支与方法实现并生成调用。
