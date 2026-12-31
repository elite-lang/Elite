# Elite 示例

从仓库根目录运行单个示例。程序的 `main` 返回值就是进程退出码。例如下面的求和程序返回 42。

```sh
build/bin/elite --run examples/basics/sum.e
echo $?
```

| 主题 | 入口 | 预期结果 |
| --- | --- | --- |
| 基础语法 | [循环求和](basics/sum.e) · [切片](basics/slices.e) · [变体](basics/variant.e) | 各返回 42 |
| 字符串 | [拼接与字节访问](basics/strings.e) | 返回 69 |
| 运行时泛型 | [调用方](generics/main.e) · [独立库](generics/operations.e) | 运行 main.e 返回 42 |
| 多库链接 | [共享依赖](elp/diamond/main.e) · [跨库宏与编译期函数](elp/macros/main.e) · [构建步骤](elp/README.md) | 分别输出 `result = 42` 和 `results = 41, 43` |
| 标准库 | [模块与容器](stdlib/stdlib.e) · [集合快照](stdlib/snapshots.e) | 前者输出 `sum = 42`，后者返回 42 |
| 文件系统 | [枚举模块](stdlib/sources.e) | 按名称列出 [modules](../library/std/modules) 中的源码 |
| C 互操作 | [标量](interop/interop.e) · [结构体与回调](interop/c_abi.e) | 需要 C 宿主，运行 `ctest --test-dir build -R CInterop --output-on-failure` |
| 对象 | [接口与继承](interfaces.e) · [生命周期](objects.e) | 返回 42，后者需加载 OO 动态库 |

OO 示例从项目根目录解析 `library.oo`，因此入口保留在本目录。Linux 下运行对象示例的命令如下。

```sh
build/bin/elite --run --load build/lib/libelite_oo.so examples/objects.e
```

## 独立包示例

以下示例依赖同级的 [inference](../packages/inference) 或 [ownership](../packages/ownership) 包。运行时将对应的 `main.e` 传给 `--run`。

- [类型推断](../packages/inference_example/main.e)、[重载](../packages/overload_example/main.e)、[泛型推断](../packages/generic_example/main.e)
- [所有权](../packages/ownership_example/main.e)、[跨包借用](../packages/ownership_interop/main.e)

更多用法见[编译器指南](../doc/compiler-guide.md)和[标准库说明](../doc/standard-library.md)。
