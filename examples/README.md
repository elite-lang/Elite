# Elite 示例

从仓库根目录运行单个示例。程序的 `main` 返回值就是进程退出码。例如下面的求和程序返回 42。

```sh
build/bin/elite --run examples/basics/sum.e
echo $?
```

| 主题 | 入口 | 预期结果 |
| --- | --- | --- |
| 类型计算 | [从字段类型生成矩阵](comptime/types/main.e) · [生成结构体](comptime/projection/main.e) · [循环筛选并重命名字段](comptime/columns/main.e) | 返回 42 |
| 编译期计算 | [构造和读取定长数组](comptime/main.e) · [生成结构体和数组](comptime/records/main.e) | 各返回 42 |
| 编译期求值 | [选择 match 分支并执行 defer](compiler/fold_match.e) | 返回 42 |
| 编译期求值 | [用 Elite 求值器执行 eval](compiler/eval.e) | 返回 42 |
| 编译期求值 | [用 eval 构造含数组的记录](compiler/eval_aggregate.e) | 返回 42 |
| 编译期求值 | [复制记录并修改嵌套数组](compiler/fold_aggregate.e) | 返回 42 |
| 编译期求值 | [逐项初始化记录中的数组](compiler/fold_partial.e) | 返回 42 |
| 编译期求值 | [折叠字符串、窄整数和浮点转换](compiler/fold_scalar.e) | 返回 42 |
| 编译期求值 | [用 Elite 递归折叠整数 IR](compiler/fold.e) | 返回 42 |
| 编译期求值 | [用 Elite 求值带局部变量和分支的调用](compiler/fold_call.e) | 返回 42 |
| 编译期求值 | [用独立调用帧执行循环和嵌套调用](compiler/fold_loop.e) | 返回 42 |
| 已绑定代码 | [核对调用目标并替换副本中的实参](compiler/typed.e) | 返回 42 |
| 代码描述 | [检查函数、表达式和字段](compiler/inspect.e) | 返回 42 |
| 代码描述 | [读取语法和 IR 模式目录](compiler/schema.e) | 返回 42 |
| 基础语法 | [循环求和](basics/sum.e) · [切片](basics/slices.e) · [变体](basics/variant.e) | 各返回 42 |
| 字符串 | [拼接与字节访问](basics/strings.e) | 返回 69 |
| 声明与模块生成 | [调用方](syntax/declarations.e) · [记录包](syntax/records) | 生成结构体、工厂函数和字段读取函数，运行返回 42 |
| 编译期语法转换 | [调用方](syntax/rewrite.e) · [文法与生成器](syntax/transform) | 编译期删除嵌套调用的多余参数，运行返回 42 |
| 运行时泛型 | [调用方](generics/main.e) · [独立库](generics/operations.e) | 运行 main.e 返回 42 |
| 多库链接 | [共享依赖](elp/diamond/main.e) · [跨库宏与编译期函数](elp/macros/main.e) · [构建步骤](elp/README.md) | 分别输出 `result = 42` 和 `results = 41, 43` |
| 标准库 | [模块与容器](stdlib/stdlib.e) · [集合快照](stdlib/snapshots.e) · [线程](stdlib/threads.e) · [同步](stdlib/sync.e) | 前者输出 `sum = 42`，其余返回 42 |
| 文件系统 | [枚举模块](stdlib/sources.e) | 按名称列出 [modules](../library/std/modules) 中的源码 |
| C 互操作 | [标量](interop/interop.e) · [结构体与回调](interop/c_abi.e) | 需要 C 宿主，运行 `ctest --test-dir build -R CInterop --output-on-failure` |
| 对象 | [接口与继承](oo/interfaces.e) · [生命周期](oo/objects.e) | 返回 42，后者需加载 OO 动态库 |

OO 示例通过仓库根目录的 `.elite-root` 找到 `library.oo`。Linux 下运行对象示例的命令如下。

```sh
build/bin/elite --run --load build/lib/libelite_oo.so examples/oo/objects.e
```

## 独立包示例

以下示例依赖 [library](../library/README.md) 中的 [inference](../library/inference) 或 [ownership](../library/ownership) 包。运行时将对应的 `main.e` 传给 `--run`。

- [类型推断](inference/basic/main.e)、[重载](inference/overloads/main.e)、[泛型推断](inference/generics/main.e)
- [所有权](ownership/basic/main.e)、[跨包借用](ownership/interop/main.e)
- [受管记录](packages/managed_example/main.e) 依赖 ownership，运行输出 `MCMABA` 并返回 42

[分支赋值](packages/dataflow_example/main.e) 与旁边的 [数据流策略](packages/dataflow/rules.e) 一起使用。检查用 `build/bin/elite --check examples/packages/dataflow_example`，运行返回 42。

更多用法见[编译器指南](../doc/compiler-guide.md)和[标准库说明](../doc/standard-library.md)。
