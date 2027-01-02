# 讨论 11　内建操作与内联汇编

[设计总稿 §9](../Elite-design.md#elite-9) · [D20](../Elite-design.md#elite-14) · [标准库声明](../../library/std/modules/bits.e)

## 接口选择

已确认的方向是用同一种函数声明封装通用操作和架构指令，内联汇编从 x86 和 ARM 扩展到 RISC-V。下面的拼写、首批操作和寄存器规则是 Stage 0 实验接口。Elite 用分号表示无函数体声明，类型形参放在参数表开头。名称由声明者选择，字符串标识编译器认识的操作。

```elite
@intrinsic("popcount") func ones(T: Type, x: T) -> T;
func main() -> Int { return ones(15); }
```

编译器检查操作名，对具体签名检查参数个数、整数宽度、符号及返回类型。泛型在特化时检查具体类型。例如用 Float 调用 ones 会失败。普通外部函数交给链接器，内建声明通过函数符号携带操作标识，LLVM 后端生成内部函数，优化器可以内联。直接暴露 LLVM IR 需要让库作者处理 SSA、poison 和版本差异，本轮不引入。

## 通用操作

`import std.bits;` 提供以下函数。所有参数和结果须为相同整数类型。

| 标识 | 标准库函数 | 约定 |
|---|---|---|
| popcount | popcount | 统计位模式中的 1 |
| clz、ctz | countLeadingZeros、countTrailingZeros | 零输入返回位宽 |
| bswap | swapBytes | 宽度须为 16 的倍数 |
| bitreverse | reverseBits | 反转全部位 |
| rotate_left、rotate_right | rotateLeft、rotateRight | 第二个参数按位宽取模 |

## 目标指令与汇编

驱动按宿主架构检查声明。x86 系列提供无参的 `x86.pause`（Void）、`x86.rdtsc`（UInt64），ARM 系列提供无参的 `arm.yield` 和 `arm.wfi`（Void）。平台权限、指令集扩展和时序由调用方确认。例如 rdtsc 本身不能保证测量区间的执行顺序，wfi 在部分环境会陷入异常。

以下示例分别放在对应平台的源码中。

```elite
@intrinsic("x86.pause") func relax() -> Void;
@asm("x86:mov $0, $1\nadd $0, $2") func sum(a: Int, b: Int) -> Int;
```

```elite
@intrinsic("arm.yield") func relax() -> Void;
@asm("arm:add $0, $1, $2") func sum(a: Int, b: Int) -> Int;
```

RISC-V 的 RV32 和 RV64 共用 `riscv:` 前缀。以下示例用于 RV64，在 RV32 上将返回类型改成 UInt32。

```elite
@intrinsic("riscv.rdcycle") func ticks() -> UInt64;
@intrinsic("riscv.fence") func barrier() -> Void;
@intrinsic("riscv.wfi") func waitForInterrupt() -> Void;
@asm("riscv:add $0, $1, $2") func sum(a: Int, b: Int) -> Int;
```

`rdcycle` 读取一次 cycle 寄存器，结果是 XLEN 位无符号整数。RV32 只得到低 32 位，声明为 UInt64 会被拒绝。读取要求 Zicntr 扩展和当前权限级的计数器访问许可。`wfi` 可能被当作提示或触发异常，不保证调用后一定休眠。`fence` 生成 `fence rw, rw`，约束普通内存读写顺序，不涵盖设备 I/O。RISC-V 没有独立条件码，汇编约束只列出内存和显式操作数。

x86 用 Intel 语法，ARM 和 RISC-V 用目标汇编器语法。最多四个整数输入，可返回一个整数或 Void。允许 32 位整数，64 位平台也允许 64 位整数。返回值占用独立的 $0 寄存器，输入从 $1 开始；Void 的输入从 $0 开始。$$ 表示普通美元符。汇编按有副作用处理，保守声明内存以及目标架构具有的条件码可能改变。

编译器检查占位符范围和输出占位符是否出现，指令合法性留到目标汇编器检查。调用者必须写入输出，保持输入和其他寄存器不变，保持栈平衡并正常顺序返回。例如直接写死 rbx 会破坏寄存器分配器的假设。当前没有独立的 unsafe 检查、固定寄存器或额外破坏列表。内存破坏声明也不产生硬件屏障。

## 待验证

D20 后续讨论显式目标、CPU 特性检测、组合返回值、SIMD 及汇编安全边界。新增后端需分别验证零输入、整数宽度、错误架构诊断和优化前后的寄存器分配。自举解析器同步识别声明，独立自举后端的指令生成仍待实现。

## 本轮验证范围

在 x86-64 宿主上，标准库位操作和汇编加法分别通过 JIT、优化 JIT 和本机可执行文件验证，汇编函数还通过 ELP 导入验证。自举测试比较两套解析器的 AST。ARMv7 和 AArch64 仅用 LLVM 23 对等价的内联汇编 IR 生成目标文件，反汇编检查 yield、wfi 和 32 位加法，尚未在 ARM 上运行 Elite。

RISC-V 验证使用 x86-64 上的临时测试构建，仅在内建操作检查与生成处模拟 RV32、RV64 的架构宏。将 Elite 输出的 LLVM IR 交给 LLVM 23 的 RISC-V 后端，链接最小入口后用 QEMU 用户模式执行。两种宽度在 `-O0` 和 `-O2` 下均执行了 fence、rdcycle 和汇编加法，返回 42。两种错误返回宽度均被拒绝。wfi 仅检查反汇编，未执行。尚未验证 RISC-V 实机上的编译器和 JIT。
