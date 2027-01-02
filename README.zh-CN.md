<p align="center">
  <img src="doc/misc/elite.png" width="360" alt="Elite">
</p>
<p align="center">
  <img alt="实验阶段" src="https://img.shields.io/badge/status-experimental-d97706">
  <img alt="C++20" src="https://img.shields.io/badge/C%2B%2B-20-00599C">
  <img alt="LLVM 23.1" src="https://img.shields.io/badge/LLVM-23.1-475569">
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-16835b"></a>
</p>

<p align="center"><a href="README.md">English</a> · <strong>简体中文</strong></p>

# Elite

Elite 是一门实验性编程语言。它想让程序员用写函数、写库的方式，定义语言本身的能力。

## 为什么要写 Elite？

假设你想给一门语言加上 `defer`，让文件在离开作用域时自动关闭。写一个关闭文件的函数很容易。难的是让编译器理解，正常执行到末尾、提前 `return`、从循环中 `break`，哪些路径应该关闭文件，又该按什么顺序关闭。

如果这些信息只有编译器内部能用，库作者就得等语言本身支持这种写法。Elite 想探索另一条路。**编译器能否把作用域、类型、控制流等信息开放给库，让库作者也能实现语言特性？**

## Elite 有什么不同？

- **函数可以处理程序本身。** 普通函数接收值。Elite 还在探索让函数接收类型和语法，生成新的类型、函数或代码。下面用同一个平方运算展示这三种写法。
- **计算发生的时间可以不同。** 例如，编译时已知记录结构，就能提前确定字段位置。如果结构来自用户上传的表格，理想情况下，同一套类型构造逻辑也能在运行时使用。
- **语言特性可以随库交付。** 设计目标是让包既能提供运行时函数，也能提供编译时使用的语法和转换规则。编译器负责检查生成结果，库作者负责定义特性的行为。

目前可以用 Elite 编写函数、宏、结构体、数组和枚举，用 LLVM JIT 运行程序，也可以生成 C 头文件。开放编译器内部机制和运行时构造类型仍在探索中。

## 可以运行的例子

按主题查看[示例索引](examples/README.md)和[库与语言扩展](library/README.md)。

以下每段都是独立的 `.e` 文件。完成下方的 [LLVM 构建](#编译与测试)后，将任一段保存为 `demo.e`，运行 `build/bin/elite --run demo.e`。在 Bash 中紧接着执行 `echo $?` 查看返回值。

`--build`、`--emit-llvm` 和 `--run` 支持 `-O0` 到 `-O3`，例如 `build/bin/elite -O2 --run demo.e`。`-O` 等同于 `-O1`。省略选项时沿用原有的 LLVM 默认设置。

### 写一个函数

```elite
func square(x: Int) -> Int {
    return x * x;
}

func main() -> Int {
    return square(6);
}
```

返回 `36`。这里的 `Int` 是 32 位有符号整数。

写成 `return eval(square(6));` 可以要求[编译期求值](doc/compiler-guide.md#compile-time-evaluation)。也可以用 `const n = square(6);` 将结果绑定为常量。

### 用宏生成一次函数调用

```elite
func twice(x: Int) -> Int { return x + x; }

macro doubleIt(x) { return twice(x); }

func main() -> Int {
    return @doubleIt(21);
}
```

`@doubleIt(21)` 展开为 `twice(21)`，程序返回 `42`。如果想看宏如何跨包使用，可以从[示例包入口](test/fixtures/packages/app/main.e)跟到[宏定义](test/fixtures/packages/tools/macros.e)。

### 用枚举表达状态

```elite
enum Signal { Stop, Go, }

func speed(signal: Signal) -> Int {
    return match signal {
        Signal.Stop => 0,
        Signal.Go => 60,
    };
}

func main() -> Int {
    return speed(Signal.Go);
}
```

返回 `60`。试着给 `Signal` 增加一个成员 `Wait`，再执行 `build/bin/elite --check demo.e`。编译器会指出缺少的分支，报出 `Non-exhaustive match, missing Wait`。

### 标准库

通过 `import std;` 或按需导入 `std.math`、`std.strings`、`std.vector`、`std.map`、`std.io`、`std.fs` 使用[标准库](doc/standard-library.md)。运行 `build/bin/elite --run examples/stdlib/stdlib.e` 输出 `sum = 42`。

### 动态加载对象库

[接口与单继承示例](examples/oo/interfaces.e) 支持多接口实现、共享状态和方法重写。运行 `build/bin/elite --run examples/oo/interfaces.e`，预期退出码为 42。详见[对象设计](doc/design/objects.md)。

在带有 LLVM 23 和 `llc` 的 Linux 原生构建中，[对象示例](examples/oo/objects.e)通过 `import library.oo;` 引入接口。运行 `build/bin/elite --run --load build/lib/libelite_oo.so examples/oo/objects.e`，返回值为 42。对象离开作用域时由[生命周期钩子](doc/design/resources.md#lifetime-hooks)自动释放，普通调用无需手写 `defer`。详见[构建与生命周期说明](doc/compiler-guide.md#load-an-object-library)。

## 概念示例

下面是[多阶段计算设计](doc/design/stages.md)中的伪代码，当前编译器还不能直接运行。

**传入类型，得到函数。** 假设类型 `T` 支持乘法，且结果仍为 `T`。

```elite
func squareFor(T: Type) -> Fn(T) -> T {
    return (x: T) => x * x
}

let squareInt = squareFor(int32)
let result = squareInt(6)
```

第一次调用确定要用哪种类型做乘法。第二次调用才拿到实际的数值。生成的 `squareInt` 可以反复使用。

**传入语法，得到语法。** 如果输入是 `next()`，直接把表达式复制两遍就会取走两个值。生成代码时可以先把结果存下来。

```elite
func squareExpr(e: Syntax) -> Syntax {
    return quote {
        let t = $(e)
        t * t
    }
}
```

展开时，`$(e)` 把表达式插入代码。执行生成的代码时，`next()` 只调用一次。这个例子也说明了为什么库作者需要了解生成代码的求值顺序。

## 开发者从哪里读起？

| 想了解什么 | 推荐入口 |
| --- | --- |
| 语言的目标、取舍和待决问题 | [设计总稿](doc/Elite-design.md)，重点看第 2 章和第 14 章 |
| 编译期与运行期怎样协作 | [计算阶段](doc/design/stages.md) · [运行时类型与特化](doc/design/runtime.md) |
| 怎样用库扩展语言 | [编译器核心与 defer](doc/design/core.md) · [开放编译器机制](doc/design/features.md) · [全部设计专题](doc/design/README.md) |
| 编译器目前实际支持什么 | [命令行回归用例](test/golden/) · [JIT 测试](test/JIT.cpp) |
| 怎样嵌入 JIT、调用 C 或添加测试 | [编译器与 JIT 开发指南（英文）](doc/compiler-guide.md) |

跟读一次编译过程，可以从 [命令行入口](src/main.cpp) 开始，依次看 [语法解析](src/Parser/)、[语义转换](src/Translater/IRTranslate.cpp)、[LLVM 代码生成](src/CodeGen/CodeGen.cpp) 和 [JIT 执行](src/JIT/JIT.cpp)。

## 编译与测试

准备 CMake 3.20 或更新版本、支持 C++20 的编译器和 Git。默认启用测试，首次配置会通过 Git 下载指定版本的 ZeroErr。只编译项目时可以加 `-DBUILD_TESTING=OFF` 跳过测试和下载。

### 只构建前端

在仓库根目录执行以下命令，即可检查源文件或包，无需安装 LLVM。

```sh
cmake -S . -B build-front -DCMAKE_BUILD_TYPE=Release
cmake --build build-front --config Release
ctest --test-dir build-front -C Release --output-on-failure
build-front/bin/elite --check examples/basics/sum.e
```

### 启用 LLVM 和 JIT

需要 LLVM 23.1 开发包和 C 编译器。以下命令适用于 Linux 和单配置生成器。如果系统使用带版本号的命令名，将 `llvm-config` 换成 `llvm-config-23`。

```sh
mkdir -p build
printf 'enable_language(C)\n' > build/enable-c.cmake
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release \
  -DELITE_BUILD_CODEGEN=ON \
  -DLLVM_DIR="$(llvm-config --cmakedir)" \
  -DCMAKE_PROJECT_Elite_INCLUDE="$PWD/build/enable-c.cmake"
cmake --build build --config Release
ctest --test-dir build -C Release --output-on-failure
build/bin/elite --run examples/basics/sum.e
echo $?  # 42
```

`enable-c.cmake` 用于让 LLVM 的 FFI 检测能编译 C 代码。JIT 会在当前进程中执行程序，请只运行可信源码。使用 Visual Studio 等多配置生成器时，可执行文件通常位于 `bin/Release/`。

## 许可证

Elite 采用 [MIT 许可证](LICENSE)。Copyright © 2018 Xiaofan Sun.
