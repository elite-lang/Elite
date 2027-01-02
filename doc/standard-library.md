# Elite 标准库

[自举需求与尚缺能力](design/bootstrap.md) · [C++ 依赖统计](design/bootstrap-usage.md)

在仓库根目录执行 `build/bin/elite --run examples/stdlib/stdlib.e`，应输出 `sum = 42` 并返回 0。[完整示例](../examples/stdlib/stdlib.e) 展示了数学、字符串、容器和 I/O 模块。

```elite
import std.io;
import std.strings;

func main() -> Int {
    let line = readLine();
    if (line.eof) { return 0; }
    if (!line.ok) { return 1; }
    let number = parseInt(trim(line.text));
    if (!number.ok) { return 2; }
    if (!println(toString(number.value))) { return 3; }
    return 0;
}
```

可用 `import std;` 一次导入全部模块。命名冲突时可写 `std.math.min(a, b)` 等限定名。编译器先搜索源文件附近和项目根目录，随后查找内置模块。本地同名包优先，已有的 `std` 目录会整体接管 `import std;`。标准库的 [Elite 源码](../library/std) 在构建时嵌入编译器，修改后需重新构建。JIT 自动提供运行时函数。自行链接 LLVM 生成的目标文件时，使用 C++ 链接器并在目标文件后加上 `build/lib/libruntime.a`。

## 多线程原型

[可运行示例](../examples/stdlib/threads.e)使用两条导入语句。第一条启用语法，第二条提供启动记录和运行时封装。

```elite
import library.thread;
import std.thread;

func square(x: Int) -> Int { return x * x; }

func main() -> Int {
    parallel {
        let a = square(3);
        let b = square(4);
    }
    let worker = thread square(5) else { return 1; };
    let local = a + b;
    let remote = join worker;
    return local + remote;
}
```

这段程序成功时返回 50。仓库示例另有第三个分支，返回 42。用 `build/bin/elite --run examples/stdlib/threads.e` 验证。原生链接时加 `-pthread`。

- parallel 只接受带初始化的 let。父线程依次准备实参，最后一支由自己执行。其他分支启动失败时就地执行。所有输入准备完毕后依次等待，块后的代码能使用全部结果。
- thread 的实参在父线程求值一次。创建失败时目标函数未执行，else 必须只含一条 return。成功后可在同一块中用 `let value = join worker;` 或 `return join worker;` 等待一次。未等待的任务在退出作用域时自动等待，结果丢弃。
- [展开规则](../library/thread/src/rules.e)接受同文件唯一的具名 worker。`parallel` 仍只接受 Int 到 Int、函数体为一条 return 的算术函数。`thread` 还可传入 Mutex、AtomicInt、Channel、Cond，外加至多一个末尾 Int。这类 worker 可使用局部绑定、分支、循环，以及本页列出的同步操作。避免同名遮蔽。检查发生在名字解析前，尚无完整的并发效果和别名检查。
- [底层模块](../library/std/modules/thread.e)中的 ThreadJob 和辅助函数供展开使用。直接复制记录、手动改写指针或提前释放记录会破坏线程安全。不要把它们作为公开句柄使用。`sleep(millis)` 按毫秒休眠。

## 同步、原子量和通道

共享状态由父线程在函数内创建，再把句柄传给 `thread`。文件级 `let` 仍只接受编译期值。完整示例见 [sync.e](../examples/stdlib/sync.e)。

```elite
import library.thread;
import std.thread;
import std.sync;

func bump(counter: Mutex, x: Int) -> Int {
    let g = lock(counter);
    let n = get(g) + x;
    set(g, n);
    return n;
}

func main() -> Int {
    let counter = mutex(0);
    let worker = thread bump(counter, 2) else { return 1; };
    bump(counter, 40);
    let remote = join worker;
    let g = lock(counter);
    return get(g);
}
```

这段程序在两边都完成临界区后返回 42。

| 模块 | API | 约定 |
| --- | --- | --- |
| [std.sync](../library/std/modules/sync.e) | `mutex(n)`、`lock(m)`、`tryLock(m)`、`get(g)`、`set(g, n)` | Mutex 保护一个 Int。复制 Mutex 共享同一把锁。`lock` 返回不可复制的 Guard，离开作用域时解锁。同一线程再次锁定同一把锁会终止。`tryLock` 失败时 Guard 的 `.ok` 为假 |
| std.sync | `cond()`、`wait(c, g)`、`notify(c)`、`notifyAll(c)` | `wait` 必须持有 Guard，等待时释放并在返回前重新取得同一把锁。调用者循环复查谓词 |
| [std.atomic](../library/std/modules/atomic.e) | `atomic(n)`、`load(a)`、`store(a, n)`、`fetchAdd(a, n)` | 顺序一致。`fetchAdd` 返回加之前的值。溢出按 32 位 Int 回绕 |
| [std.channel](../library/std/modules/channel.e) | `channel(n)`、`send(c, x)`、`recv(c)`、`close(c)` | 容量必须为正。`send` 在通道关闭后返回 false。`recv` 在关闭且排空后 `.ok` 为假 |

持锁期间 `join` 或离开会隐式 join 的作用域会终止。普通 Int、Vector、文件和 OO 句柄仍不能作为共享状态传入 worker。

## 数字与字符串

| 模块 | API | 约定 |
| --- | --- | --- |
| [std.bits](../library/std/modules/bits.e) | `popcount`、`countLeadingZeros`、`countTrailingZeros`、`swapBytes`、`reverseBits`、`rotateLeft`、`rotateRight` | [整数位操作](design/intrinsics.md)保留输入类型。零的前导和尾随零计数均为位宽。旋转量与输入同类型 |
| [std.math](../library/std/modules/math.e) | `min(a, b)`、`max(a, b)`、`clamp(x, low, high)` | Int 与 Float 各有重载。调用者保证 low ≤ high。Float 比较遵循 IEEE：与 NaN 比较为假 |
| std.math | `abs(x)`、`gcd(a, b)` | Int 的 abs 与 gcd 返回非负 Int64，可表示最小 Int 的绝对值。gcd(0, 0) 为 0。Float 的 abs 返回 Float |
| std.math | `parseFloat(s)`、`toString(x)` | 解析十进制或科学计数 Float，拒绝空串、首尾空白和多余字符。读取前检查 `.ok`。`toString(Float)` 使用可往返的最短格式 |
| std.math | `isFinite(x)`、`isNaN(x)`、`isInf(x)` | 判断 Float 是否有限、是否为 NaN、是否为无穷 |
| [std.strings](../library/std/modules/strings.e) | `startsWith(s, prefix)`、`endsWith(s, suffix)`、`trim(s)` | 前后缀按字节比较，trim 去除两端 ASCII 空白 |
| std.strings | `parseInt(s)`、`parseIntDetail(s)`、`toString(n)` | 有符号十进制 Int。解析允许一个前导正负号，拒绝空串、空白、溢出和多余字符。`parseInt` 读取前检查 `.ok`。`parseIntDetail` 失败时 `.error` 为 1 空串、2 非法、3 溢出，`.position` 为字节位置 |
| std.strings | `format(pattern, values)` | 按顺序把 `{}` 换成 StringList 中的值。`{{` 与 `}}` 输出单个花括号。占位符数量不匹配时返回空串 |
| std.strings | `isDigit`、`isAlpha`、`isAlnum`、`isSpace`、`isHexDigit`、`isIdentStart`、`isIdentContinue`、`hexDigit` | 按 ASCII 字节分类。`hexDigit` 返回 0–15，非法字节返回 -1。标识符以字母或 `_` 开头，后续还可含数字 |
| std.strings | `contains`、`find`、`rfind`、`compare` | 按字节搜索和比较。`find`/`rfind` 找不到时返回 -1。空模式匹配起始位置。`compare` 按字典序返回负、零或正 |
| std.strings | `split(s, sep)`、`join(parts, sep)`、`replace(s, from, to)` | `split` 返回 `StringList`，用 `size()` 和 `getOr(i, fallback)` 读取。空分隔符得到原串。`replace` 替换全部匹配，空 `from` 保持原串 |
| std.strings | `escape(s)`、`unescape(s)` | 转义 `"`、`\`、换行、回车、制表符，其余控制字节写成 `\xHH`。`unescape` 失败时 `.ok` 为 false，`.position` 为出错字节位置。结果不能含 NUL |
| std.strings | `toString` 用于 Int64、UInt64、Bool；`parseInt64`、`parseUInt64`、`parseHex`；`appendInt64` | 宽整数解析允许前导 `+`。`parseHex` 还接受可选 `0x`/`0X`。失败时 `.error` 为 1 空串、2 非法、3 溢出，`.position` 为字节位置 |
| [std.utf8](../library/std/modules/utf8.e) | `validUtf8`、`utf8Count`、`decodeUtf8(text, offset)` | 偏移单位是字节。拒绝过长编码、代理项和超出 U+10FFFF 的序列。`utf8Count` 在非法输入时返回 -1。`decodeUtf8` 成功时 `.value` 为码点，`.next` 为下一字节偏移。不做 Unicode 规范化 |

## 不可变文本、切片与字节向量

导入 `std.strings`。下面的程序从源文本借用数字片段，直接解析，再拼成诊断信息，输出 `line 42`。

```elite
import std.strings;
import std.io;

func main() -> Int {
    let text = view("line:42;");
    let digits = text[text.find(":") + 1:text.find(";")];
    let number = parseInt(digits);
    if (!number.ok) { return 1; }
    let message = std.Vector(UInt8)();
    if (!message.append("line ") || !message.appendInt(number.value)) { return 2; }
    if (!println(message.toString())) { return 3; }
    return 0;
}
```

**只读借用**　`view(text)` 取得只读的 `Slice(UInt8)`，长度直接从 String 读取。`len(v)`、`v.size()` 和 `v[i:j]` 均为 O(1)。子切片不复制字节，也不增减引用计数。直到最后一次使用切片及其子切片之前，不能移动或覆盖源字符串。临时结果可直接借用，例如 `parseInt(view(a + b))`。普通 `String` 的 `text[i:j]` 仍返回不可变字符串。

- `func count(v: Slice(UInt8)) -> Int` 可以接收视图。局部变量由初始化表达式推断类型。借用不能存入记录或作为拥有值返回。外部 C 字符串必须在最后一次读取前保持有效且不可变。
- 区间左闭右开，允许空区间。旧的 `subview(i,j)` 和 `.ok` 已移除。先检查 `0 <= i`、`i <= j` 和 `j <= len(v)`，动态越界会触发运行时错误。`v.byteAt(i)` 越界返回 -1。偏移以字节计，调用者负责 UTF-8 边界。
- `find(text, start = 0)` 返回字节位置，找不到时为 -1。`startsWith`、`endsWith` 和 `parseInt` 直接读取切片。`trim()` 与 `toString()` 返回不可变 String。

**构建文本**　使用 `std.Vector(UInt8)()` 代替原先的专用构建器和可写字符串。普通赋值复制字节，函数参数借用同一个向量，启用 ownership 后可用 `:=` 移动。

- `append` 接受 String、只读字节切片或字节向量，支持自拼接。`appendByte(n)` 接受 1 至 255。`appendInt(n)` 直接追加十进制整数。这些操作返回 Bool，容量不足时按需增长。
- `reserve(n)` 预留容量，`clear()` 清空并保留容量。普通向量的 `push` 和 `set` 可以写入任意字节。
- `toString()` 复制当前内容生成不可变快照，后续修改向量不影响快照。String 使用以 NUL 结尾的 ABI，含 NUL 的向量转换时返回空串。二进制数据应保留在向量中。
- 快照是独立的不可变字符串。最后一个引用释放后即可回收。逐字节用 `+` 追加仍需累计复制 O(n²) 个字节，建议在循环内复用向量，最后再转换。

## 字节缓冲区

导入 [std.bytes](../library/std/modules/bytes.e)。`Bytes` 用共享的 `[UInt8;]` 保存原始字节，可以包含 NUL 和 255。赋值共享状态，`clone()` 与 `copy()` 复制当前内容并独立管理。最后一个持有者离开作用域时释放缓冲区。

```elite
import std.bytes;
import std.io;

func main() -> Int {
    let payload = bytes();
    if (!payload.append(0) || !payload.append(255)) { return 1; }
    let stored = writeFileBytes("payload", payload);
    if (!stored.ok) { return 2; }
    let loaded = readFileBytes("payload");
    let data = loaded.bytes;
    if (!loaded.ok || data.get(0) != 0 || data.get(1) != 255) { return 3; }
    return 0;
}
```

- `bytes()` 创建空缓冲区。`bytes(n)` 创建 n 个零字节，n ≤ 0 时得到空缓冲区。
- `size()`、`capacity()`、`reserve(n)`、`clear()` 与字节向量同类。`reserve` 拒绝负数。
- `get(i)` 返回 0 至 255，越界返回 -1。`set(i, byte)` 要求下标有效且字节在 0 至 255。
- `append(byte)` 允许 0。`append(other)` 追加另一段字节。失败返回 false。
- `copy()` 复制全部内容。`copy(start, end)` 与 `slice(start, end)` 复制左闭右开区间，非法区间得到空缓冲区。切片是独立副本，不借用可变存储。
- `fromString(text)` 按字节复制字符串。`toString(b)` 在缓冲区不含 NUL 时得到 TextBytes；含 NUL 时 `ok` 为 false。
- `toHex(b)` 输出小写十六进制。`parseHexBytes(text)` 要求偶数个十六进制数字，成功时 `value` 为 Bytes。奇数长度或非法字符时 `error` 为 2，并给出字节 `position`。
- 文件读写见 `std.io` 的 `readBytes`、`writeBytes`、`readFileBytes` 和 `writeFileBytes`。不要把可能含 NUL 的数据放进 String。

## 文件系统

导入 [std.fs](../library/std/modules/fs.e)。在仓库根目录运行 `build/bin/elite --run examples/stdlib/sources.e`。这个[可运行示例](../examples/stdlib/sources.e)按文件名顺序列出`library/std/modules` 目录中的 Elite 模块，排除子目录和符号链接。

| 接口 | 结果 |
|---|---|
| `joinPath(base, child)`、`normalizePath(path)` | 按平台规则拼接、按词法化简路径，无需目标存在。绝对子路径可能替换基路径 |
| `parentPath(path)`、`fileName(path)`、`stem(path)`、`extension(path)` | 分别取父目录、末段、去掉最后扩展名的末段和带点扩展名 |
| `currentDir()`、`absolutePath(path)`、`canonicalPath(path)` | 返回 PathResult，检查 ok 后取 path。canonicalPath 要求目标存在并解析符号链接 |
| `resolveWithin(root, child)` | 要求已有目录及相对子路径。解析链接后，只接受根目录自身或其后代，返回 PathResult |
| `exists(path)`、`isFile(path)`、`isDirectory(path)`、`isSymlink(path)` | 前三者跟随链接，最后一项也能识别失效链接。查询失败返回 false |
| `fileInfo(path, follow = true)`、`fileSize(path)` | 文件信息包含 regular、directory、symlink。大小以 Int64 字节数 bytes 表示 |
| `listDirectory(path)` | 只列一层，按文件名字节序排序。检查 ok 后用 size() 和 entryName(i) 读取，越界返回空串。快照包含链接与目录，创建后不随磁盘变化 |
| `walkDirectory(path)` | 递归列出相对路径，按字节序排序。不跟随目录符号链接。不可读的子目录会跳过。一层快照仍用 listDirectory |
| `modifiedTime(path)` | 返回 FileTime。成功时 `seconds` 为 Unix 纪元以来的修改时间秒数 |
| `createDirectories(path)`、`removePath(path)` | 递归创建目录，已有目录也成功。删除仅作用于单个文件、链接或空目录，目标不存在时失败 |
| `removeTree(path)` | 递归删除文件、链接或目录。目标不存在或路径为空时失败。删除符号链接时去掉链接本身 |
| `tempDir()`、`createTempDirectory(prefix)` | 返回宿主临时目录，或在其中创建唯一目录。空前缀使用 `elite-`。前缀不能包含路径分隔符 |
| `changeCurrentDir(path)` | 改变当前工作目录。失败时返回宿主错误码 |
| `copyFile(source, target)`、`renamePath(source, target)` | 复制不会覆盖已有目标。重命名遵循宿主规则，在部分平台会替换目标 |

文件操作的结果记录提供 `.ok` 与 `.code`。成功时 code 为 0，失败时为宿主错误码，不应假定不同平台的错误码一致。目录快照共享所有权并自动释放。路径使用通用分隔符 `/`。根目录检查只反映查询时的文件系统状态，不能防止检查后符号链接被替换。

## 跨模块泛型记录

[std.records](../library/std/modules/records.e) 提供 ValueResult(T) 和 ValuePair(A, B)。例如导入 `std.records` 后可以写 `let pair = ValuePair("name", 42);`，构造器从字段推导类型。直接构造的值使用泛型实例类型。需要区分用途时，使用具名特化并调用对应的构造器。

ParsedInt、MapResult 和 VectorResult 共用 ValueResult(Int) 的字段定义，仍是三个不同的具名类型，可分别重载。已有的 `specialize X = std.Pair(A, B);` 仍通过 X 构造。Vector 直接连续存储元素，Deque 仍使用 ElementBox 和 ElementSlot。启用 ownership 后，可用 `let dst := src;` 转移整个容器，原变量在重新初始化前不可使用。

## 按类型特化的容器和结果

在源文件顶层写 `specialize 名称 = std.模板(类型参数);`，无需额外导入。每个声明产生独立的具名类型，构造函数和方法随该文件一起导出。多个模块共用同一类型时，在一个文件声明后导入它。即使类型参数相同，在不同位置另起名字也会得到不同类型。

### 嵌套容器与自定义模板

```elite
import std.hash;
specialize Matrix = std.Vector(std.Vector(Int));

func main() -> Int {
    let rows = makeMatrix();
    let row = std.Vector(Int)();
    row.push(42);
    rows.push(row);
    let graph = std.HashMap(String, std.HashSet(String))();
    let names = std.HashSet(String)();
    names.add("Expr");
    graph.put("root", names);
    return row.getOr(0, 0);
}
```

匿名 `Vector`、`Deque`、`Pair`、`Option`、`Result`、`Map` 和 `Set` 在同一次编译的不同模块间可以共享实例。参数可以是内建基础类型、来自稳定导入路径的类型或这些容器的嵌套应用。例如，库函数可以接收 `std.Vector(Int)`，调用者可传入 `std.Vector(Int32)()`。两种拼写指向同一个整数类型。

例如两个模块都导入 `model`，可直接传递 `std.Vector(std.Vector(model.Item))`。前提是它们和项目根目录解析到同一个包。若某个模块就近加载了另一份 `model.e`，即使两个 Item 的字段一致，也不能互传。

如果 `Item` 只来自一个直接导入且没有本地同名声明，`std.Vector(Item)` 和 `std.Vector(model.Item)` 共享实例。局部包和无法唯一确定来源的类型仍按文件处理。

`HashMap` 和 `HashSet` 使用内置 `std.hash` 的 Int、Bool、String 键时可以跨模块共享。`Arena` 使用内置 `std.memory` 的 ArenaId 和分配函数时也可共享。所有类型实参仍须满足上述条件。例如两个文件均导入 `std.hash` 后可以传递 `std.HashMap(String, std.HashSet(Int))`。如果存在本地哈希函数、其他包提供同名函数或键为自定义记录，仍按文件展开。此时跨模块传递可导入同一份具名特化。

具名特化仍是独立类型。例如 `specialize Row = std.Vector(Int);` 产生的 Row 不能直接作为 Matrix 的元素。如果需要共享 Row，应声明 `specialize Rows = std.Vector(Row);`。

[依赖前序参数的 Buffer](../examples/stdlib/template_dependent.e) 声明 `template Buffer(T: Type, n: Int, initial: [T; n])`。写 `Buffer(Int, 1 + 2, [1, 2, 42])(2)` 时，编译器先确定 T 和 n，再按 `[Int; 3]` 检查最后一个模板实参。也可写 `Buffer([1, 2, 42])(2)`，由数组推导出 T 和 n。仅支持省略连续的前序参数，维度表达式如 `n + 1` 需要显式给出 n。

[Lookup 示例](../test/fixtures/stdlib/template_arrays.e) 使用 `template Lookup(table: [Int; 3])` 接收定长数组。可以写 `Lookup([1, 2, 40])(2)`，也可传入局部常量。数组在生成时确定，读取它的下标可以由运行时传入。

声明模板可接收有符号和无符号整数、浮点数、Bool 和 String 常量。[Sample](../test/fixtures/stdlib/template_scalars.e) 同时使用 Float、Float32、UInt8 和 UInt64。参数的类型会保留到生成的方法中。

[Buffer 示例](../examples/stdlib/template_values.e) 声明 `template Buffer(T: Type, n: Int, enabled: Bool, label: String)`。构造时可写 `Buffer(Int32, 2 + 2, true, "input")([0, 0, 0, 40])`。类型标注和 `specialize` 也可以直接写 `Buffer(Int, 2 + 2, true, "input")`。常量名和函数调用可直接写。匿名实例按求值结果复用，具名特化保持独立。

[平台选择](../examples/stdlib/template_platform.e) 用枚举参数决定实例的字段和实现。模板也可以接收具名函数，例如 `template Apply(T: Type, f: Fn(T, T))` 可以从 `Apply(twice)` 的函数签名推断 `T`。编译期选择分支的语义与实现范围见[模板实参与编译期控制流](design/template-control.md)。

[Geometry 示例](../examples/stdlib/template_namespace.e) 在同一个模板中定义了 `Point`、`Line` 和 `first`。写下 `specialize G = Geometry(Int);` 后，模板外通过 `G.Point`、`G.Line` 和 `G.first(line)` 访问它们。模板内可以直接用 `Point` 声明 `Line` 的字段。每次具名特化都有独立的类型身份，即使传入相同的类型参数，也不能混用不同实例的点。

用户模板声明普通具名结构体时，成员进入实例命名空间。[默认入口示例](../test/fixtures/stdlib/template_defaults.e) 展示了两种写法。声明 `struct Self` 后可用 `A(A.Iterator(42))` 构造默认类型。声明 `func Self` 后可以直接调用实例名，函数自己的 `where` 参数在调用时推断。没有 `Self` 时只通过成员名访问。只包含传统 `Self`、以 `Self` 结尾或含 `__` 的结构体的模板继续使用原有展开规则。

[自定义 Stack](../examples/stdlib/stack.e) 用 `template Stack(T: Type)` 把记录、方法和存储依赖放在一起。块内 Self 指代当前实例，makeSelf 是构造工厂，双下划线标记实例内部名称。普通泛型记录仍用 struct 声明，构造器可从 `Box(T)` 等嵌套记录字段推导参数。声明模板可以接收类型、常量和函数。详见[模板实参与编译期控制流](design/template-control.md)。同一文件内，同一模板的匿名实例会复用直接传入的内建类型别名，例如 `Stack(Int)` 与 `Stack(Int32)`。具名特化仍有独立身份。[调用示例](../examples/stdlib/templates.e)通过文件级 `import stack;` 导入模板，可写 `specialize Numbers = stack.Stack(Int);` 或 `let values = stack.Stack(Int)();`。源码和 ELP 都能提供尚未实例化的模板。文件内同名模板优先，多个导入提供同名模板时请用包名限定。

### 容器快照

运行 `build/bin/elite --run examples/stdlib/snapshots.e` 验证[解析器可达集合快照](../examples/stdlib/snapshots.e)，预期退出码为 42。

```elite
specialize Names = std.Set(String);
specialize Edges = std.Map(String, Names);

func copyNames(names: Names) -> Names { return names.clone(); }

func main() -> Int {
    let graph = makeEdges();
    let names = makeNames();
    names.add("Identifier");
    graph.put("Expr", names);
    let branch = graph.cloneWith(copyNames);
    let targets = branch.getOr("Expr", makeNames());
    targets.add("Call");
    if (names.contains("Call")) { return 1; }
    return 42;
}
```

| 声明右侧 | 假设左侧名为 X，如何构造 | 操作 |
|---|---|---|
| `std.SharedVector(T)` | `makeX()` | 共享底层向量，适合需要共享修改的对象图 |
| `std.Vector(T)` | `makeX()` | size、capacity、reserve、push、pop、insert、set、getOr、frontOr、backOr、removeAt、eraseIf、any、all、filter、clear、clone、cloneWith |
| `std.HashMap(K, V)` | `makeX()` | size、capacity、reserve、put、getOr、keyOr、valueOr、contains、erase、clear、clone、cloneWith |
| `std.HashSet(K)` | `makeX()` | size、capacity、reserve、add、getOr、contains、erase、unionWith、intersectWith、differenceWith、clear、clone、cloneWith |
| `std.Map(K, V)` | `makeX()` | size、put、getOr、keyOr、valueOr、contains、erase、clear、clone、cloneWith |
| `std.Set(K)` | `makeX()` | size、add、getOr、contains、erase、unionWith、intersectWith、differenceWith、clear、clone |
| `std.PriorityQueue(T)` | `makeX()` | push、pop、topOr、size、clear、clone |
| `std.Pair(T, U)` | `X(first, second)` | 读取字段 first 和 second |
| `std.Option(T)` | `someX(value)`、`noneX()` | isSome、getOr |
| `std.Result(T, U)` | `okX(value)`、`errX(error)` | isOk、isError、valueOr、errorOr |

- Option 和 Result 用标签加联合保存载荷。`none` 不要求 `T` 有默认值。`some(42)`、`ok(42)` 是内联值，复制它们不增加堆引用计数。载荷若本身是共享容器，复制 Option 或 Result 仍按该容器自己的共享语义处理。

- Vector 赋值复制连续存储，SharedVector 赋值共享存储。`clone()` 新建独立的容器，按元素自身的复制语义复制内容。记录内的共享对象仍然共享。Vector 和 Map 的 `cloneWith(fn)` 对元素或映射值应用复制函数，键仍按普通复制处理。函数签名分别为 `Fn(T, T)`、`Fn(V, V)`。原有的 IntVector 和 StringMap 也支持 `clone()`。
- Vector 下标从 0 开始，`push(x)`、`insert(i,x)`、`set(i,x)`、`removeAt(i)`、`pop()`、`reserve(n)` 返回是否成功，越界不会修改内容。`frontOr` 与 `backOr` 在空向量时返回备用值。`eraseIf(predicate)` 删除匹配元素并返回删除个数，谓词不得修改正在遍历的向量。每个元素有一个独立分配的存储单元，扩容与移动只搬运指针，删除时触发元素的清理操作。代价是额外分配和间接访问。与手写连续数组的差距见[讨论 10](design/zero-cost.md)。
- Map 和 Set 以严格弱序 `<` 进行二分查找。若两个键都不小于对方，则视为同一键。自定义键可定义 `operator <`，见[复合键和结果测试](../test/fixtures/stdlib/values.e)。键的排序依据在插入后必须保持稳定。查找为 O(log n)，插入和删除最坏 O(n)。Map 的 `put(key, value)` 新增和更新成功均返回 true；Set 的 `add(key)` 遇重复键返回 false。两者 `erase(key)` 返回是否删除成功。
- Vector 和 Set 用 `getOr(index, fallback)` 按下标读取，Map 用 `getOr(key, fallback)` 查值、`keyOr(index, fallback)` 按升序读取键、`valueOr(index, fallback)` 按同一升序下标读取值。找不到时返回备用值。Option 的 `getOr(fallback)` 和 Result 的 `valueOr(fallback)`、`errorOr(fallback)` 只接收备用值。所有备用参数都会在调用前求值。
- 模板实现在 [Elite 源码](../library/std/templates) 中。[编译器](../src/Parser/StdSpecialization.cpp) 解析模板和实参后，调用[内置 Elite 规则](../library/template/src/rules.e) 生成内部名字并替换类型节点。标准库提供上述模板。用户可声明 `struct Box(T: Type) { let value: T; }`，再用 `specialize IntBox = Box(Int);` 得到可导出的记录。导入模板后也可用 `Box(42)` 从字段推导类型。嵌套容器可以直接组合，跨文件共享时请导入具名特化。不要修改容器内部状态、手工释放内部指针或构造引用环。

## 首版容器与所有权

```elite
import std.vector;
import std.map;
import std.io;
import std.strings;

func main() -> Int {
    let v = vector();
    v.push(42);
    let m = stringMap();
    m.put("answer", v.pop().value);
    let result = m.get("answer");
    if (result.ok) { println(toString(result.value)); }
    return 0;
}
```

[std.vector](../library/std/modules/vector.e) 的 `vector()` 创建空 IntVector。下标从 0 开始。

- `size()`、`capacity()` 查询长度和容量。初始容量为 4，满时翻倍。`reserve(n)` 只扩容，负数返回 false。
- `push(x)` 在末尾追加，摊销 O(1)。`insert(i, x)` 允许在末尾插入。`set(i, x)` 修改已有元素。这三个操作返回 Bool，越界或扩容超出支持范围时返回 false。内存耗尽由运行时处理。
- `at(i)`、`removeAt(i)`、`pop()` 返回带有 `ok` 和 `value` 的结果。无效索引或空栈弹出时 `ok` 为 false。
- `sort()` 原地升序插入排序，最坏 O(n²)。`clear()` 保留容量。

[std.map](../library/std/modules/map.e) 的 `stringMap()` 创建 String 到 Int 的字典。使用单链表，适合小型映射，按键查找为 O(n)。

- `put(key, value)` 新增返回 true，更新已有键返回 false。
- `get(key)` 返回 `ok` 和 `value`，缺失键与值 0 可区分。`contains(key)` 判断键是否存在。
- `erase(key)` 返回是否删除成功。`count()` 查询条目数，`clearMap()` 释放所有节点。

旧版 IntVector、StringMap 和文件句柄的副本共享状态。修改任意副本会影响所有别名。最后一个持有者离开作用域时，生命周期钩子自动释放资源。请使用工厂函数创建对象，避免直接访问内部指针或修改引用计数。这些对象按单线程使用。

## 控制台与文件

[std.process](../library/std/modules/process.e) 提供 `argCount()` 和 `argument(i)`。用户参数从 0 开始，排除程序名。越界时返回的 Argument 的 `ok` 为 false，合法的空参数则为 true。运行 `build/bin/elite --run examples/stdlib/sources.e -- library/std/modules` 可指定扫描目录。原生程序直接接收参数，无须添加分隔符。

`getEnv(name)` 返回 EnvValue。缺失的名字 `ok` 为 false；已设置的空值 `ok` 为 true 且 `value` 为空串。

`run(program)` 按 PATH 查找并启动进程，等待结束后返回 ProcessStatus。`command(program)` 创建参数列表，`addArg` 追加 argv 项，再 `run(command)`。不经过 shell，参数按原样传递。成功启动并等到退出时 `ok` 为 true，`status` 为退出码；被信号终止时 `status` 为 128 加信号编号。启动失败时 `ok` 为 false，`code` 为宿主错误码。`run` 让子进程继承标准输入、输出和错误。Command 赋值共享状态。

`capture(command)` 或 `capture(program)` 同样等待子进程结束，并把标准输出和标准错误读入 CaptureResult 的 `stdout` 与 `stderr`（均为 `Bytes`，可含 NUL）。成功启动时 `ok` 为 true，即使退出码非零。启动或读取失败时 `ok` 为 false。

`setCwd(command, path)` 设置子进程工作目录。`setEnv(command, name, value)` 覆盖一个环境变量，`unsetEnv(command, name)` 从子进程环境中去掉该名字。`setInput(command, data)` 把 `Bytes` 写入子进程标准输入，写完后关闭该管道。未设置时，工作目录、环境和标准输入都继承父进程。

`eprint(text)` 和 `eprintln(text)` 写入并刷新标准错误流，后者追加换行。两者返回 Bool。

[std.io](../library/std/modules/io.e) 的 `print(text)` 和 `println(text)` 写入并刷新标准输出，返回 Bool。`readLine()` 读取一行标准输入。文本结果为 TextResult。成功时 `.code` 为 0。失败时 `.code` 为宿主错误码，`.position` 为相关字节位置。原有的 `.ok`、`.eof` 和 `.text` 保持不变。`readFile` 仍拒绝含 NUL 的文件。

| 情况 | ok | eof | text |
| --- | --- | --- | --- |
| 成功 | true | false | 读取到的内容，可以为空串 |
| 逐行读到末尾且没有新数据 | false | true | 空串 |
| 打开、读取失败或遇到 NUL | false | false | 空串 |

`f.readChunk(limit)` 读取最多 limit 个字节，保留换行，可能在 UTF-8 字符内部切分。最后一块即使不足 limit 字节也返回成功，读不到更多内容才返回 eof。非正长度、文件关闭、只写文件、I/O 错误或块内含 NUL 均返回错误。出错时流可能已前进。没有其他引用时，覆盖上一块就能释放它。

大文件或二进制数据可用 `f.readInto(buffer)`。在循环外用 `let buffer = new UInt8[8192];` 分配一次，循环内复用，结束后执行 `delete[] buffer;`。返回正数 n 时，只有前 n 个字节是本次读取的数据，可以包含 NUL。返回 0 表示已到末尾，返回 -1 表示缓冲区为空、文件关闭、只写或读取出错。出错时缓冲区可能已被部分覆盖。此接口不创建字符串。

`f.readBytes(limit)` 把最多 limit 个原始字节读入 `Bytes`，允许 NUL。规则与 `readChunk` 类似：短读成功，没有更多数据时 `.eof` 为 true。`f.writeBytes(data)` 写入全部字节。`readFileBytes(path)` 读取整个文件，空文件成功。`writeFileBytes(path, data)` 和 `appendFileBytes(path, data)` 返回 IoStatus，检查 `.ok` 后可读取 `.code`。

逐行读取去掉 LF 或 CRLF，保留最后一个未以换行结尾的非空行。`readFile(path)` 保留原始换行，空文件读取成功。`writeFile(path, text)` 覆盖文件，`appendFile(path, text)` 追加。两者返回 Bool，包含关闭时的错误。需要错误码时使用 `writeFileStatus` 和 `appendFileStatus`。

```elite
import std.io;

func main() -> Int {
    let input = openRead("input.txt");
    if (!input.isOpen()) { return 1; }
    while (true) {
        let row = input.nextLine();
        if (row.eof) { break; }
        if (!row.ok || !println(row.text)) { return 2; }
    }
    return 0;
}
```

- `openRead(path)`、`openWrite(path)`、`openAppend(path)` 分别以只读、覆盖写、追加写模式打开。`openExclusive(path)` 以独占创建模式写入，路径已存在时打开失败。用 `isOpen()` 检查结果。打开失败时 `code()` 为非零宿主错误码，`error()` 给出 `std.errors.Error`。
- `nextLine()` 读取一行。`readByte()` 返回 0 至 255，末尾返回 -1，错误返回 -2。
- `write(text)`、`writeByte(n)`、`flush()` 返回 Bool。字节值必须在 0 至 255 之间。
- `tell()` 返回当前字节偏移，失败返回 -1。`seek(offset, origin = 0)` 定位，origin 为 0、1、2 时分别相对文件开头、当前位置和末尾。`tellStatus` 与 `seekStatus` 返回 SeekResult。
- `close()` 关闭所有别名共享的流，重复关闭返回 false。需要检查写入是否落到操作系统时，显式检查 `flush()` 和 `close()` 的结果。失败后仍可通过 `code()` 查看宿主错误码。不要假定不同平台的错误码数值相同。

Elite 字符串以 NUL 结尾，二进制内容请使用字节 API。最多 14 字节的内容内联保存，长动态字符串按原子引用计数回收。长期保存小片段时，可用 `toString()` 复制片段，让原文本尽早释放。

## Result 错误传播

通过 `import library.result;` 启用局部声明的问号写法。[示例](../examples/stdlib/results.e)展示读取源码和错误转换。

```elite
import library.result;
specialize Text = std.Result(String, String);
specialize Size = std.Result(Int, String);

func measure(input: Text) -> Size {
    let text = input?;
    return okSize(len(text));
}
```

[Elite 规则](../library/result/src/rules.e)将操作数保存到临时变量中，只求值一次。成功时保留原声明的类型标注并取出值，失败时调用当前函数返回类型对应的 `errSize` 并提前返回，照常执行作用域清理。可通过重载 `errSize` 转换错误类型。问号只支持块内局部变量的完整初始化表达式。手动分支可用 `isOk()` 和 `isError()`。

`import std.errors;` 提供 `Error(code, message)`。调用 `error.withContext("loading source")` 生成新错误，保留原错误码，并把上下文和原消息合并为多行文本。该操作不输出日志。文件失败可用 `file.error()` 得到带宿主错误码的 `Error`，再附加上下文。

## 分区分配器 Arena

导入 [std.memory](../library/std/modules/memory.e)，用 [std.Arena(T)](../library/std/templates/Arena.e) 创建同类型节点池。[树节点示例](../examples/stdlib/arena.e)用 ArenaId 表示子节点，避免每个节点单独分配和释放。

```elite
import std.memory;
specialize Numbers = std.Arena(Int);

func main() -> Int {
    let numbers = makeNumbers();
    let id = numbers.create(42);
    let value = numbers.getOr(id, 0);
    numbers.reset();
    if (numbers.contains(id)) { return 1; }
    return value;
}
```

| 操作 | 语义 |
|---|---|
| `create(value)` | 追加一个值，返回 ArenaId。达到 Int 索引容量时返回无效 ID。底层内存不足沿用 new 的失败行为 |
| `size()` | 已分配的元素数 |
| `contains(id)` | 检查当前代次和索引范围 |
| `getOr(id, fallback)` | 按值读取，无效时返回备用值 |
| `set(id, value)` | 原地更新，无效时返回 false |
| `reset()` | 释放所有页，所有别名共用新的空池，旧 ID 全部失效 |
| `invalidArenaId()` | 空引用，可表示叶节点没有子节点 |

每页 256 个元素，页目录按倍数扩容。复制 Arena 共享状态，最后一个持有者退出作用域时释放全部页。无单元素释放。只支持无需生命周期钩子的元素，裸指针指向的资源仍由调用方管理。ID 仅供当前运行时实例内使用，不可持久化。代次检查在访问时执行，不提供编译期借用证明。请通过上述接口访问，避免直接改写底层状态。并发修改需要外部同步。

## 哈希表与哈希集合

导入 [std.hash](../library/std/modules/hash.e) 后使用具名特化。参见[名称计数示例](../examples/stdlib/hash.e)。

```elite
import std.hash;
specialize Counts = std.HashMap(String, Int);
specialize Names = std.HashSet(String);
```

默认支持 Int、Bool、String 键。对记录类型 K，定义 `hashKey(key: K) -> Int` 和 `keysEqual(a: K, b: K) -> Bool`。相等的键必须具有相同的哈希值，负哈希值有效。键存入后参与比较的内容必须保持不变。两个函数应无副作用，不能在查找中修改容器。

`put` 插入或替换，`add` 遇到重复键返回 false。索引从 0 开始，`keyOr`、`valueOr` 和集合的 `getOr` 按槽位读取。删除会将末尾元素移到空位，不能长期保存索引。需要按键排序时使用 Map 或 Set。`reserve(n)` 至少预留 n 个槽位，负数返回 false。`clear()` 释放元素并保留容量。赋值共享容器，`clone()` 复制表结构，嵌套值按自身复制规则处理。用 `cloneWith` 为值指定复制函数。

哈希分布均匀时，查找和删除平均为常数时间，插入摊销为常数时间，另计计算哈希和比较键的成本。所有键碰撞时查找退化为线性时间。

## 位集、双端队列与向量算法

[工作队列示例](../examples/stdlib/worklist.e)用位集记录已见字节，用双端队列保存待处理项，最后将去重后的编号排序。

### BitSet

导入 [std.bitset](../library/std/modules/bitset.e)，用 `let seen = bitSet(256);` 创建覆盖 0 到 255 的空集合。非正宽度得到零宽度集合。每 32 位共用一个 Int。

- `size()` 返回宽度，`count()` 返回已设置的位数。
- `contains(i)` 查询成员，`add(i)` 和 `erase(i)` 只在成员状态改变时返回 true。`toggle(i)` 翻转一位，越界返回 false。
- `unionWith(other)`、`intersectWith(other)` 和 `differenceWith(other)` 原地运算。宽度不同时返回 false 并保持原值。
- `clear()` 清空成员并保留宽度。赋值共享状态，`clone()` 复制位集。

### Deque

用 `specialize Pending = std.Deque(Int);` 声明类型，`makePending()` 创建空队列。[环形缓冲区](../library/std/templates/Deque.e)支持两端摊销常数时间插入，逻辑索引 0 始终指向队首。

- `pushFront(x)`、`pushBack(x)` 插入元素。`popFront()`、`popBack()` 删除元素并返回是否成功。读取后再删除可用 `frontOr(fallback)` 或 `backOr(fallback)`。
- `getOr(i, fallback)` 按逻辑位置读取，越界返回备用值。`set(i, x)` 替换已有元素，越界返回 false。还支持 size、capacity、reserve、clear、clone 和 `cloneWith(fn)`。赋值共享队列，clone 独立复制队列结构，嵌套元素遵循自身复制规则。

### Vector 算法

[具名 Vector](../library/std/templates/Vector.e) 提供以下算法。回调执行期间不得修改正在遍历的向量，包括通过别名修改。

| 方法 | 行为 |
|---|---|
| `sortBy(less)` | 原地堆排序，时间 O(n log n)，额外空间 O(1)，同键顺序可能改变 |
| `reverse()` | 原地反转 |
| `findIf(predicate)` | 首个匹配项的下标，未找到返回 -1 |
| `countIf(predicate)` | 匹配项数量 |
| `eraseIf(predicate)` | 删除匹配项并返回删除个数，保留其余元素的相对顺序 |
| `any(predicate)`、`all(predicate)` | 是否存在匹配项，或是否全部匹配。空向量的 `all` 为 true |
| `filter(predicate)` | 返回只含匹配项的新向量，原向量不变 |
| `lowerBound(key, less)`、`upperBound(key, less)` | 在按同一严格弱序排好的向量上二分查找，分别给出等价区间的起点和排他终点，结果可等于 size() |

比较器签名为 `Fn(T, T, Bool)`，谓词签名为 `Fn(T, Bool)`。

`Set` 与 `HashSet` 的 `unionWith`、`intersectWith`、`differenceWith` 返回新集合，不修改原集合。`PriorityQueue` 是按 `<` 排列的最小堆，`topOr` 读取堆顶，`pop` 删除堆顶。元素类型须支持 `<`。

## 时间

导入 [std.time](../library/std/modules/time.e)。`unixSeconds()` 和 `unixMillis()` 返回 Unix 纪元以来的秒和毫秒，来自宿主实时时钟，可能被系统调时影响。`monotonicMillis()` 返回单调时钟毫秒，原点未指定，适合测量间隔。
