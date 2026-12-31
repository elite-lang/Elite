# 所有权、调用协议与并行效果

[专题目录](README.md) · [合并稿第 5 章](../Elite-design.md#elite-5) · D04、D05、D06、D15 · 生命周期钩子和自动检查已接入前端，完整资源协议仍属候选

## 借用与移动的写法

**前端实测。** 在使用扩展的文件中写 `import ownership;`。沿用[方法接收者](features.md)的写法，形参和实参上的标记一致。以下[完整示例](../../packages/ownership_example/main.e)可用 `build-front/bin/elite --check packages/ownership_example` 检查。读取 view 后，借用结束，允许独占访问 count。

```elite
import ownership;
func bump(n: mut ref Int) -> Int {
    n += 1;
    return n;
}
func read(n: ref Int) -> Int { return n; }
func main() -> Int {
    let count = 40;
    let view = ref count;
    let before = view;
    bump(mut ref count);
    let next := count;
    return read(ref next) + 1;
}
```

裸指针仍写作 `*T`。`ref p` 借用指针变量本身，不能证明所有指向相同内存的裸指针都有效。

| 写法 | 约定 |
|---|---|
| `let view = ref file.buffer;` | 可同时有多个读者，禁止通过 view 写入 |
| `let item = mut ref items[i];` | 独占该位置，不能证明索引不重叠时保守拒绝冲突访问 |
| `let next := file;` | 新建绑定并消费源 |
| `next := file;` | 检查两端借用并覆盖目标，旧资源须由调用者显式清理 |

只在签名标注借用可以少写几个字，却让调用处看不出修改权限。这里优先保留可见的写权限。与要求手动结束借用相比，按最后一次使用判断需要分析后续路径，但能让读者直接从代码顺序看出如何修复冲突。

[反例](../../packages/ownership_invalid/move.e)中，移动 file 后仍要读取 view。前端实测在移动处报告 `6:17: ownership: conflicting borrow for file, borrowed at 5:16`。先读取 view，移动后通过新绑定清理内存即可。

### 实现边界

- [包内文法](../../packages/ownership/Ownership.sdf3)在构建时嵌入编译器。源文件实际导入 ownership 后启用扩展。名字、字段和索引可作为借用目标，`ref(x)` 仍是函数调用。
- [前端](../../src/Translater/Ownership.cpp)按类型化 IR 中的变量身份收集访问，计算借用终点，将操作交给导入的 [Elite 函数](../../packages/ownership/check.e)在编译期求值。直接调用的临时借用覆盖同一次调用的全部实参。[集成测试](../../test/Ownership.cmake)在副本中分别替换 `moveOut` 和 `joinOwner`，验证访问和汇合策略都来自 Elite 包。
- 字段和索引按根变量保守冲突。按控制流边结束借用，当前库规则要求汇合处和循环回边上的资源状态一致。条件之间的逻辑关联仍可能引起保守拒绝。允许在调用期间再借用，暂不支持将再借用存入局部变量、返回引用或声明引用字段。
- `:=` 当前消费整个源绑定，包括标量。仍可给源重新赋值。普通 `=` 的裸指针复制不追踪别名。已检查提前退出路径上的显式清理，自动析构、跨函数逃逸和异常展开仍待验证。对独占资源禁止隐式复制的 D05 设计尚未全面实现。

### 以控制流决定借用终点

[工作列表求解器](../../src/IR/DataFlow.h)按方向传播事实，只在汇合结果变化时重新调度。所有权检查先按[语句控制流](../../src/IR/ControlFlow.cpp)连接访问事件，补充短路表达式和调用实参的执行顺序。分支返回后不会进入后续汇合点，退出时依次检查该边上的清理动作。

1. 反向传播仍可能被使用的借用，汇合取并集。创建借用处停止向前传播该借用。子切片和调用内再借用使父借用同时存活。无出口循环也从可达节点开始迭代。
2. 正向传播每个绑定的状态和借用编号。后继不再使用某个借用时，在进入该后继前调用 `endBorrow`。只合并实际到达同一位置的路径。循环上重复传播，直至事实稳定或规则报告冲突。

例如 `let v = ref x; while (v > 0) { x = 2; break; }` 可以通过检查。若把 `break` 换成 `continue`，下一轮条件仍要读取 v，写入 x 会与借用冲突。旧的线性事件序列很难区分这两条路径。代价是分析需要保留每个事件的事实，仍需评估大型函数的内存开销。

## 有无借用标记的代码互调

一个普通调用者只想给计数器加一。若必须为了调用库而修改自己的文法，库的每位使用者都要同步迁移。若把引用一律抹去为裸指针，同一变量又可能被同时交给两个独占参数。当前前端按被调函数的签名适配直接调用，借用规则只影响需要它的调用。

**实测源码示例**　[普通入口](../../packages/ownership_interop/main.e)只导入 counters。[中间模块](../../packages/ownership_interop/counters.e)标记借用并调用[原有指针函数](../../packages/ownership_interop/legacy.e)。运行 `build-front/bin/elite --check packages/ownership_interop/main.e` 可验证三者一起编译。

```elite
// main.e
import counters;

func main() -> Int {
    let count = 40;
    counters.bump(count);
    return counters.read(count) + 1;
}
```

```elite
// counters.e
import ownership;
import legacy;

func bump(n: mut ref Int) -> Int {
    return legacy.increment(mut ref n);
}

func read(n: ref Int) -> Int {
    return legacy.load(ref n);
}
```

| 调用方向 | 实参规则 | 拒绝示例 |
|---|---|---|
| 普通代码到 `ref T` | 直接传位置或值，临时值只活到调用结束 | 同一位置已作为独占参数传入 |
| 普通代码到 `mut ref T` | 必须有可写位置，修改作用于原变量 | `bump(42)` |
| 受检查代码到受检查代码 | 保留显式借用标记，与签名一致 | 只读借用传给独占形参 |
| 受检查代码到普通值参数 | 按值读取并检查源是否仍然有效 | 移动后传值 |
| 受检查代码到普通指针参数 | `ref x` 对应 `*const T`，`mut ref x` 对应 `*T` | 函数返回、复制、转交或释放借入的指针 |

普通调用者采用定义方导入的 Elite 规则检查本次调用。包括命名参数换序和嵌套调用在内，临时借用覆盖整个调用。普通文件不会获得 `:=` 语法或规则函数，也不会开启跨语句的所有权分析。代价是修改权限需要查看签名。需要调用处显式标记时，可在该文件导入 ownership。

反向适配要求能检查原函数体，且指针形参仅通过解引用访问。例如 `*p = *p + 1;` 可以接受，`return p;` 会让地址离开调用，必须拒绝。即使 `let q = p;` 只在函数内部使用也保守拒绝。没有函数体的外部声明不能接收这种借用。已有裸指针仍按原类型传递，不据此证明其别名安全。当前范围限于源码直接调用，函数值、跨二进制包的契约摘要和一般逃逸分析仍待验证。

## 用 Elite 包检查显式借用

以下是规则作者使用的底层测试接口。

[ownership 源码](../../packages/ownership/check.e)使用普通 Elite 函数实现规则。把 ownership 目录放到应用目录旁边即可导入。以下程序可用前端的 `--check` 检查。

```elite
import ownership;

func main() -> Int {
    const loan = eval(borrowMut(owned(), 0));
    const written = eval(pointerWrite(loan, 0));
    const released = eval(endBorrow(written, 0));
    @checkOwnership(moveOut(released));
    return 0;
}
```

每个资源从 `owned()` 开始，每次操作都要传递最新的返回值。共享借用用 `borrowShared`，允许多个读者。独占借用期间只有该借用可读写。借用编号为 0 至 29，同一资源上仍可能被引用的编号不能复用。用 `ownerRead`、`ownerWrite` 检查所有者访问，用 `pointerRead`、`pointerWrite` 检查借用访问。`moveOut` 只标记源失效，`dropOwner` 只记录释放。两者均要求无借用。`joinOwner` 保守地要求两条路径状态相同，即使之后只做两边都合法的读取也可能拒绝。

| 返回值 | 含义 |
|---|---|
| 非负 | 状态，可能已经移动或释放 |
| -1 / -2 | 访问已移动 / 已释放的资源 |
| -3 | 与现有借用冲突 |
| -4 / -5 / -6 | 编号越界 / 重复共享借用 / 借用不存在 |
| -7 / -8 | 写共享借用 / 分支状态不同 |

`eval` 只计算状态。错误沿后续操作传播，`checkedLength` 将成功映射为 1，保留负错误码。宏内部用固定数组长度使前端拒绝负值，目前诊断指向宏内的数组声明，仅提示长度非法。实测[正例与错误码断言](../../packages/ownership_tests/main.e)通过，[借用期间移动](../../packages/ownership_invalid/move.e)被拒绝。

显式状态序列只能验证提交给求值器的操作。调用者可通过忽略旧状态漏掉错误，因此业务代码应直接使用上面的语法。自动检查从 IR 提取事件，无需调用宏或构造数组。

## 一个方法能影响多远？

```elite
class Scene {
    owned camera: Camera
    weak renderer: Renderer
    func update() {
        camera.advance()
        renderer.reset()
    }
}
```

即使两个字段都是私有的，Scene 的方法能看见它们，也不代表两次调用需要的权限相同。前一条可沿独占边写入。后一条先要证明目标仍然存活，继而要取得写权限。把弱引用升级成强引用解决前一项，不能解决后一项。

候选对每次访问分别判断可见性、存活、读写权、并发冲突和调用协议。只有五项全部成立才允许执行。这样可以直接告诉用户是对象可能已释放、其他地方仍在借用，还是设备没有初始化。笼统的“引用非法”会掩盖真正的修复方向。

<a id="lifetime-hooks"></a>

## 已实现的记录生命周期钩子

**前置注解。** 注解统一写在 `func` 前，可与 `@private` 等可见性标记叠加。用户可写 `annotation @trace = onEnter(beginTrace);`，再用 `@trace func work() -> Void {}`。处理函数由本文件的 Elite 代码实现，签名为 `func beginTrace() -> Void`。进入时按书写顺序调用，`onExit` 按逆序在函数体内的清理完成后执行，覆盖提前返回和自然结束。注解名在文件内唯一，与生命周期注解共享命名空间。[完整示例](../compiler-guide.md#define-function-annotations)。

**当前实现。** Elite 源文件用 `lifecycle` 声明局部注解，将它关联到事件、冲突策略和非负整数优先级。处理函数的唯一形参指定适用记录，调用期间只借用该值，返回 Void。以下是[对象库接口](../../library/oo/api.e)的实际声明。

```elite
lifecycle @retain = onBindingCopied(exclusive, 0);
lifecycle @drop = onScopeExit(exclusive, 0);

@retain func retainObject(self: Object) -> Void { ooRetain(self.handle); }
@drop func releaseObject(self: Object) -> Void { ooRelease(self.handle); }
```

| 事件 | 触发点 |
|---|---|
| `onBindingCreated` | 局部变量取得初值，包含从其他绑定复制后的新变量 |
| `onBindingCopied` | 从已有存储取得一份独立持有的值，在新变量的创建事件之前执行 |
| `onBindingMoved` | 直接返回拥有资源的局部变量，把清理责任交给调用者 |
| `onScopeExit` | 销毁持有的值，包括离开作用域、替换旧值和释放临时值 |

**模块边界。** 注解声明只在当前源文件中生效。导入时随类型传递的是已解析的处理函数，注解名称不进入调用方的名字空间。两个包都可以定义 `@drop`，一个用于释放，另一个用于记录创建。只有定义记录的源文件能为它绑定处理函数；同一记录经多条导入路径到达时只登记一次。钩子不作为普通公开函数导出。`@public` 和 `@private` 保留给可见性控制。

**组合规则。** 对同一类型的同一事件，`exclusive` 不允许其他处理函数。全部使用 `compose` 时按优先级从小到大执行，相同优先级报错。优先级只决定同一个值上同一个事件的处理顺序；不同局部变量仍按作用域规则逆序清理。与全局固定注解相比，这种设计让库自行选择术语和协议，代价是使用注解的源文件需要显式声明映射。

**退出路径。** 初始化成功后才登记清理。自动清理和手写 `defer` 共用逆序退出列表。普通离开、提前返回、break 和 continue 只执行所离开作用域的动作。for 初始化变量跨迭代存活。直接返回拥有资源的局部变量时，仅在这条返回边上移除它的清理，其他分支保留原来的责任。

**借用与复制。** 普通传参只借用。将已有值绑定到另一变量、将字段复制出来或返回借用的形参时，若类型独占了退出事件，则必须提供 `onBindingCopied` 处理函数，否则拒绝复制。只注册组合式退出观察函数不会限制复制。固定数组与记录字段递归处理。替换局部变量先取得新值再释放旧值，使自赋值保持有效。传给函数的临时值在调用结束后释放。无接收者的临时结果在表达式语句结束时释放。

**库的选择。** [OO 实现](../../library/oo/src/objects.e)用 Elite 在最后一个所有者离开时调用 `ooDrop`。内层别名离开不会销毁外层对象。主动调用 `a.drop()` 则立即使所有别名失效，后续的自动释放无操作。编译器不依赖具体的计数策略。其他资源库可以给上述事件选择完全不同的注解名。

**边界。** 当前受管变量必须初始化，受管值的重新赋值仅支持整个局部变量。访问临时对象的字段前需先绑定局部变量。下节的显式转移赋值、跨路径借用检查、异常展开与循环引用回收仍属待解决问题。

## 移动与清理的交点

设 a、b 各拥有一个文件，v 借用了 b 的缓冲区。若最后一次使用 v 在 `a := b` 之前，按最后使用位置结束借用可接受此操作。若 v 之后仍被读取，保守规则拒绝。对于有稳定堆地址的类型，还可讨论允许连同所有者转移借用，但此时必须证明 a 的后续释放不早于 v 的最后使用。

转移提交前检查 a 与 b 是否重叠，a 是否仍有借用，以及旧资源是否允许无失败释放。成功后 a 的旧义务被履行，b 的义务转到 a，作用域退出不能再次释放 b。两个控制流分支仅有一条执行转移时，汇合后的 b 可能已移动。无条件读取不安全，按原条件区分路径或重新初始化后才可读取。

## 协议如何穿过函数边界

设备初始化操作的成功后态为 Ready。失败后态由库声明，可以是 Created，也可能需要先 reset。把所有失败都当成回到初始状态会允许重复操作已损坏设备。若业务函数 drawFrame(d) 间接调用 draw，包接口应携带对同一 d 的 Ready 要求。初始化另一设备不会满足它。

| 进入调用点的证据 | 候选处理 | 诊断必须包含 |
|---|---|---|
| 所有可达路径均 Ready | 允许 | 可按需查询证明来源 |
| 所有可达路径均不合法 | 拒绝 | 最后一次状态转换 |
| 部分合法 | 严格模式要求分支或守卫 | 反例路径 |
| 外部代码可能改变状态 | 标记未知 | 使证据失效的调用 |

状态查询和实际调用之间若有并发关闭，单次检查就会过期。需要受保护的临界区、独占借用或设备自身提供的原子协议，才可使用该证明。

## 三种承诺与并行

“只写自身”允许改变相机。“深层只读”禁止通过缓存或可写别名改变相机。“纯计算”还不能依赖隐式时钟。建议将接收者权限与外部效果分别记录。两个任务都读 transform，分别写 physics 和 animation 时，再检查传递调用是否更新同一个缓存。摘要未知应保留冲突，不能凭字段名不同就自动并行。

第一批试验让同一个动作分别通过普通成员、扩展方法及脚本回调调用。三条路径必须受到相同的对象权限约束。只有宿主能证明某回调不保留借用时才允许传递短期地址。参见[开放操作](objects.md)和[区域退出](core.md)。
