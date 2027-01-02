# 模板实参与编译期控制流

## 参数与实例身份

`template` 接受类型和编译期可以确定的值。形参类型由前序参数决定，显式实参在调用方的作用域求值。省略的连续前缀可以从后面的参数类型推断。约束、重载和类型检查沿用普通调用的规则。实例化只执行编译期计算，生成的函数仍可使用运行时数据。

```elite
func twice(x: Int) -> Int { return x + x; }
template Apply(T: Type, f: Fn(T, T)) {
    func Self(x: T) -> T { return f(x); }
}
specialize Double = Apply(Int, twice);
```

绑定函数时由预期签名消解重载。普通函数可以作为符号传递，只有在编译期间执行函数时才要求其满足编译期求值条件。泛型函数在签名足够具体时特化。若无法唯一绑定，应报告歧义。闭包捕获的每个值也必须在编译期确定。

匿名实例按声明身份和规范化实参复用。类型使用类型身份，枚举使用枚举身份和变体，函数使用解析后的声明和特化参数，数组、元组和记录按类型及组成值递归构造键，闭包还包含捕获环境。运行时地址、可变引用和无法稳定表示的值不能进入键。具名实例保留独立身份。跨模块发布要保存可重绑定的符号和类型信息。

## 分支选择

```elite
enum Platform { Windows, MacOS, Linux }
template FileSystem(os: Platform) {
    @comptime if (os == Platform.Windows) {
        struct Handle { let value: UInt64; }
    } else {
        struct Handle { let fd: Int; }
    }
}
specialize FS = FileSystem(Platform.Linux);
```

`@comptime if` 要求条件为编译期 Bool。`@comptime match` 对编译期值依次匹配常量模式，允许末尾使用 `_`。未命中且没有兜底时诊断。声明位置将选中的声明放入所在作用域，语句位置保留块作用域。模板内的选择在绑定参数后、收集实例成员前完成。普通条件语句保留原语义。

所有分支都要通过语法解析。只有选中分支才参与依赖加载、名称绑定、类型检查、布局计算和代码生成。分支不能依赖自身才会引入的声明。不能确定的条件应报告错误，禁止退化为运行时判断。
## 编译期循环与元组

`@comptime for` 按数组或元组的元素顺序展开。声明位置把各次选出的声明放入同一作用域，重名仍然报错。语句位置每次迭代都保留独立块，可以读写外层运行时变量。展开时只需知道迭代值，循环体可以生成普通运行时代码。每个展开上下文累计最多执行 100000 次迭代，嵌套循环共享限额。

```elite
template Sum(values: [Int; 3]) {
    func Self() -> Int {
        let total = 0;
        @comptime for (x in values) { total += x; }
        return total;
    }
}
specialize Answer = Sum([10, 12, 20]);
```

异构配置可声明为 `config: Tuple(Int, Tuple(Bool, String))`，传入 `Tuple(42, Tuple(true, "enabled"))`。按槽位检查数量和类型，使用从零开始的常量下标，例如 `config[1][0]`。这套投影语法用于编译期元组，不引入运行时元组布局。

## 目标环境

`target.os`、`target.arch`、`target.abi`、`target.endian`、`target.pointerWidth` 描述代码生成目标。`host` 描述执行编译器的机器。原生构建两者通常一致，交叉编译必须使用目标配置。`build.mode`、`build.debug` 和 `build.features` 来自构建配置。影响展开结果的配置要纳入构建缓存依赖。

```elite
@comptime match target.os {
    Platform.Windows => { import win32; },
    _ => { import posix; }
}
```

可用环境变量覆盖源码选择。未覆盖时目标跟随宿主。原生编译器把这些设置加入构建缓存键。单独设置下表中的变量可在宿主上测试源码分支。生成异架构机器码请设置 `ELITE_TARGET_TRIPLE`，编译器会根据 LLVM 目标机器覆盖下表中的目标属性，保留宿主和构建属性。

| 环境变量 | 对应表达式 | 取值示例 |
| --- | --- | --- |
| `ELITE_TARGET_OS` | `target.os` | Windows、MacOS、Linux |
| `ELITE_TARGET_ARCH` | `target.arch` | X86、X86_64、ARM、ARM64、RV32、RV64 |
| `ELITE_TARGET_ABI` | `target.abi` | MSVC、Darwin、SysV、GNU、Musl、EABI |
| `ELITE_TARGET_ENDIAN` | `target.endian` | Little、Big |
| `ELITE_TARGET_POINTER_WIDTH` | `target.pointerWidth` | 32、64 |
| `ELITE_BUILD_MODE` | `build.mode`、`build.debug` | Debug 或默认值 Release |
| `ELITE_BUILD_FEATURES` | `build.features.contains("trace")` | 逗号分隔的名称，如 `trace,simd` |

## 示例与回归测试

- [平台示例](../../examples/stdlib/template_platform.e) 使用两个枚举实参生成同名、不同字段的记录。选中分支可以包含多个声明。[字段测试](../../test/fixtures/stdlib/template_fields.e) 在记录内部选择字段。
- [组合测试](../../test/fixtures/stdlib/template_control.e) 使用分支引入函数、从函数签名推断类型、传递记录常量并在函数内部选择语句。具名函数的参数和返回值都可以作为前序类型形参的推断依据。重载不唯一时应显式给出类型。
- [编译期模板测试](../../test/fixtures/comptime/templates) 覆盖嵌套循环、声明选择、元组投影、常量捕获和构建配置。捕获运行时局部变量会导致实例化失败。

## 交叉编译

原生和自举驱动都支持 LLVM 目标三元组。下例从 Linux 宿主生成 AArch64 Linux 可重定位目标文件。自举驱动需要额外指定语法文件。

```sh
export ELITE_TARGET_TRIPLE=aarch64-unknown-linux-gnu
elite --emit-llvm main.e > main.ll
elite --build main.e -o main.o
elite-bootstrap --build src/Parser/Elite.e main.e -o bootstrap.o
```

`--emit-llvm` 在优化前设置三元组和数据布局。`--build` 使用 llc 生成目标代码，输出路径以 `.o` 或 `.obj` 结束时保存目标文件。其他输出路径需要设置 `ELITE_TARGET_LINKER`，其值是可执行文件的绝对路径。驱动按 `linker program.o -o output` 传参。可用包装脚本指定交叉工具链、sysroot、启动文件和程序依赖的目标版 Elite 运行库。驱动不会将宿主静态库链接到目标程序。更换链接器或运行库后重新链接，仍可复用缓存的目标文件。

支持的架构族为 x86、x86-64、ARM、AArch64、RV32 和 RV64，系统为 Linux、Windows 和 macOS。具体组合取决于 LLVM 安装和目标工具链。按值传递 C 结构体的 ABI 适配目前限于 x86-64 Linux。设置三元组时禁用宿主 JIT，使用 `unset ELITE_TARGET_TRIPLE` 恢复本地执行。目标程序应在对应系统或模拟器上验证。

## 自举端导入 ELP

自举编译器从 `ast/<unit>.e` 解码模板，把节点重建到消费项目的语法树中。导入的模板按定义文件和名称登记，调用方可以传入其他包导出的函数。具名实参保留包限定符，调用方的同名函数不会遮蔽它。

```elite
import tools;
import transform;
specialize Double = Apply(tools.twice);
func main() -> Int { return Double(21); }
```

自举端对 EIR1 标量函数保留签名和可重建的返回表达式。这条路径支持参数和局部变量、整数与布尔常量、字符串、条件语句、算术和比较，以及可解析的直接调用。无法恢复的函数体保留签名供类型检查使用，执行路径引用它们时报告错误。见[归档回归测试](../../test/bootstrap/CheckSema.cmake)。
