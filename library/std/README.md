# Elite 标准库源码

| 目录 | 用法 | 内容 |
| --- | --- | --- |
| [modules](modules) | `import std.math;` 或 `import std;` | [数学](modules/math.e)、[字符串](modules/strings.e)、[UTF-8](modules/utf8.e)、[字节](modules/bytes.e)、[向量](modules/vector.e)、[映射](modules/map.e)、[输入输出](modules/io.e)、[文件系统](modules/fs.e)、[错误](modules/errors.e)、[进程](modules/process.e)、[时间](modules/time.e)、[线程](modules/thread.e)、[同步](modules/sync.e)、[原子量](modules/atomic.e)、[通道](modules/channel.e)。字节模块支持与字符串和十六进制互转；文件系统支持递归删除和临时目录；进程模块可捕获子进程输出 |
| [templates](templates) | `specialize Names = std.Set(String);` | [Vector](templates/Vector.e)、[Map](templates/Map.e)、[Set](templates/Set.e)、[HashMap](templates/HashMap.e)、[HashSet](templates/HashSet.e)、[Deque](templates/Deque.e)、[PriorityQueue](templates/PriorityQueue.e)、[Pair](templates/Pair.e)、[Option](templates/Option.e)、[Result](templates/Result.e) |

[CMake](../../CMakeLists.txt) 在构建时分别读取两个目录下的 `.e` 文件。模块文件名对应 `std.<模块名>`，模板文件名对应特化时使用的类型名。修改源码后需重新构建编译器。宿主函数位于 [runtime/src](../../runtime/src)。

从仓库根目录验证修改，假设已配置启用 LLVM 的构建目录。

```sh
cmake --build build
ctest --test-dir build -R StandardLibrary --output-on-failure
build/bin/elite --run examples/stdlib/stdlib.e
```

参阅 [API 文档](../../doc/standard-library.md) 和 [示例索引](../../examples/README.md)。
