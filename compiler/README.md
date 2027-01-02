# Elite 自举编译器

[自举驱动](../doc/design/bootstrap.md#roadmap)能枚举源码文件、定位字节区间、解析源码依赖，链接多模块 Elite 文法并解析单个输入文件。B6 已接入部分类型推导和语义检查。标量程序可经 B8 SSA 和 LLVM C API 编译为原生程序。构建驱动本身仍需 Stage 0。

[B5 AST 模块](ast/README.md)已支持内建节点构造、校验、遍历和局部改写，已通过 `--ast` 接入驱动，覆盖部分内建构造器。编译期可用与 Stage 0 相同的 `syntaxKindCount`、`syntaxField*`、`irKindCount` 和 `irFieldName` 读取模式目录；语法节点也可查询 `fieldCard`、`fieldTarget` 和 `fieldMatch`。`irOf` 仍待接入。

## 模块边界

- `parser/grammar` 读取和链接文法，`parser/sglr` 构建解析森林，`parser/implode` 根据绑定生成 `ast` 节点。
- `typesystem` 提供类型、推导和约束操作。`translater` 负责声明可见性、表达式和语句检查，将绑定和类型保存在 [Analysis](ir/typed/Model.e) 中。当前仍用 AST 编号索引这些信息。
- [源码翻译](translater/Source.e) 和 [编译期反射](translater/Reflection.e) 分别提供 SSA 构造输入。`ir/flow` 定义控制流图和指令，`analysis/dataflow` 负责验证和支配关系，`ir/ssa` 负责构造 SSA。
- `codegen/llvm` 提供文本输出和原生构建，`api` 子包只声明 LLVM 接口。命令行选项和输出调度归 `driver`。

用 `cmake -P test/bootstrap/CheckCompilerModules.cmake` 检查核心模块之间的直接导入。

### Result 语法扩展

`import library.result;` 启用 `=` 右侧的 `?` 传播。[规则](../library/result/src/rules.e)把成功载荷写入局部变量，失败时用当前函数的 Result 类型提前返回。`specialize Size = std.Result(Int, Int);` 从 [标准模板](../library/std/templates/Result.e) 展开 Result。载荷与标签放在同一条记录里，复制内联的 `Int` 结果不经过堆引用计数。驱动内嵌[文法](../library/result.e)和展开规则；修改后运行 `python3 tools/bootstrap_grammar.py`。

```elite
import library.result;
specialize Size = std.Result(Int, Int);
func half(n: Int) -> Size {
    if (n < 0) { return errSize(1); }
    return okSize(n);
}
func twice(n: Int) -> Size {
    let x = half(n)?;
    return okSize(x + x);
}
func main() -> Int {
    let value = twice(21);
    if (value.isOk()) { return value.valueOr(0); }
    return 1;
}
```

`elite-bootstrap --run` 对该程序返回 42。运行 `ctest --test-dir build -R '^Bootstrap(Lifecycle|Result)$' --output-on-failure` 对照生命周期钩子和 Result 传播。

### 生命周期钩子

源码可以声明 `lifecycle` 注解，并在 SSA 降低时插入复制和释放调用。`onBindingCopied` 在局部绑定复制时运行，`onScopeExit` 在拥有该值的局部离开作用域时运行。参数按借用处理，由调用方负责释放。返回局部变量会把所有权交给调用方。

### Variant 语法扩展

`import library.variant;` 从分号后到当前块末尾启用变体文法。[示例](../examples/basics/variant.e)可以用 `elite-bootstrap --run examples/basics/variant.e` 运行，退出码为 42。驱动内嵌[文法](../library/variant.e)和[展开规则](../library/variant/src/rules.e)，按文件调用规则入口 `expand(Syntax)`。修改两份源文件后运行 `python3 tools/bootstrap_grammar.py` 更新嵌入文本。

原生后端支持空分支、多层记录和嵌套变体。载荷可以包含 `Bool`、不超过 32 位的整数及相应枚举。生成的标签和联合体按值传递。记录字段按原生字节对齐，联合体的各分支共享存储。构造时清零未使用的存储槽，读写窄字段时保留相邻字节。载荷中的指针、字符串、数组及 64 位字段暂不支持。

[变体对照测试](../test/bootstrap/CheckVariant.cmake)覆盖构造、模式绑定、嵌套变体、跨越 32 位边界的布尔字段、重复标签和导入作用域。[联合体对照测试](../test/bootstrap/CheckEnumUnion.cmake)同时检查记录的按值复制，并验证写入一个字段后其他字段读取的值。

### 通过 ELP 导入语法扩展

自举驱动支持在客户端写 `import choices;`。将含有 `syntax choices { ... }` 的文法文件和 `rules.e` 放在提供方目录，运行 `elite --lib provider -o consumer/choices.elp`。在 `consumer/app/main.e` 中导入即可，客户端无需提供方源码。参见[将 Variant 改名后独立交付的测试](../test/bootstrap/CheckSyntaxPackage.cmake)。

[扩展加载器](translater/Extensions.e)按项目路径查找归档，读取文法、构造器绑定和 `ast/rules.e`，校验规则入口 `expand(program: Syntax) -> Syntax`。同一文件重复导入只执行一次。文法遵守块级作用域，转换入口接收整个文件的程序树。先执行内嵌的转换，再按首次导入顺序执行外部转换。只导入可信的扩展，规则可以改写整份程序。

规则包可以从其他 ELP 导入辅助函数。将依赖归档和扩展一起交付。[归档读取器](package/SyntaxArchive.e)按包隔离函数，递归解析直接依赖，同一依赖只注册一次。只有顶层包的 `expand` 自动运行。缺少依赖、循环、版本不兼容或意外的必需记录都会中止加载。辅助包仅提供语法函数，不能借此链接目标代码。普通 `import` 的二进制模块加载与这条路径独立。

外部文法可通过 `bind node` 生成类型系统已知的对象声明。[测试](../test/bootstrap/CheckSyntaxPackage.cmake)将声明关键字改为 `entity` 和 `protocol`，在没有导入标准 OO 的客户端验证接口、继承和虚方法。自举驱动使用 [compiler.dispatch](../library/compiler/dispatch.e) 解析最近的覆盖并生成 LLVM 分派代码。对象布局、名称绑定和视图生命周期仍由自举编译器负责。

### 枚举与联合体

枚举默认以 `Int` 为底层类型，支持显式整数值、递增和穷尽的 `match`。联合体构造时指定一个字段，写入一个字段后可通过同一存储读取其他字段。[布局计算](translater/declarations/Layout.e) 支持 x86-64 上的 `sizeOf`、`alignOf` 和 `fields(T)[i].offset`，所有联合体字段偏移均为零。通过 [BootstrapEnumUnion](../test/bootstrap/CheckEnumUnion.cmake) 对照 Stage 0、SSA 解释器和 LLVM 后端。

源码 SSA 使用一个 32 位槽保存窄枚举，用低位在前的两个槽保存 64 位枚举。按值传参、返回、相等比较和 `match` 均保留完整标签。被匹配表达式只求值一次。支持引用以枚举成员直接初始化的全局常量。

联合体按 32 位分块，同一实例的字段共享存储，按值复制会复制所有分块。当前最多支持 4096 字节，字段可以是上述变体载荷支持的记录、`Bool`、不超过 32 位的整数、枚举、浮点数或这些标量类型的一维定长数组。窄字段写入保留相邻字节。浮点支持字面量和存储位重解释，暂不支持通用浮点运算。局部 `new U(field: value)` 仅支持不逃逸的字段访问及 `delete`，编译器将这类分配消除为局部槽。通用堆指针和外部 C ABI 仍未覆盖。

联合体数组字段支持用数组字面量构造，支持通过 `Int` 表达式读取和写入单个元素。下标只求值一次。整数直接量越界时编译失败，动态下标越界时触发 `llvm.trap`。边界取数组声明长度，不计入联合体的对齐填充。动态访问按存储块二分选择，生成的代码量随数组长度线性增长。

下例返回 42。

```elite
enum Flag { Off, On = 42 }
union Word { flag: Flag; raw: Int; }
func main() -> Int {
    let word = Word(flag: Flag.On);
    return match word.flag { Flag.Off => 0, Flag.On => word.raw };
}
```

### 检查 Typed IR

```sh
build/bin/elite-bootstrap --typed-ir src/Parser/Elite.e examples/bootstrap/records/main.e
ctest --test-dir build -R '^BootstrapRecordIR$' --output-on-failure
```

[TypedModule](ir/typed/Module.e) 使用模块内的类型编号 `t`、存储位置编号 `p` 和值编号 `%`。声明编号 `@` 指向语义检查选定的声明。构造器、字段访问和调用保留声明身份。复合赋值的读取和写入共享同一存储位置，下标表达式只构造一次。

[类型表](translater/typed/Types.e) 先为结构体分配编号，再解析字段，允许通过指针递归。[表达式构造器](translater/typed/Build.e) 为 `--typed-ir` 和 [SSA 生成](translater/Source.e) 构造相同的类型、存储位置和表达式。转换节点显式记录目标类型。短路分支和 `defer` 的操作数按控制流求值，复合赋值复用已计算的目标地址。闭包和间接调用可由 SSA 解释器执行，LLVM 后端暂不支持闭包。

[构造器与反射](translater/typed/Builders.e)按已绑定的声明检查函数草稿。使用 `functionOf` 后，[构造阶段](translater/typed/Build.e)把生成定义加入同一个 TypedModule。用 `elite-bootstrap --typed-ir src/Parser/Elite.e examples/compiler/compose.e` 可查看 `inline` 和普通 `call`，用 `--ssa` 检查内联后的调用数量。[内联区域](ir/ssa/Scalar.e)隔离局部绑定和返回边。[作用域清理](translater/Source.e)按登记顺序统一记录延迟表达式和托管局部变量，在每条退出边逆序执行。

自举端支持具体函数的直接调用和内联、标量常量替换、分支和循环构造。[IRFrame](translater/typed/Frame.e) 在函数体绑定完成后执行显式求值的普通函数调用，支持整型与布尔运算、分支、循环、记录和固定数组，以及按值捕获的闭包。字段循环按具体类型展开，随后分别检查重载和构造器操作。每次迭代保留自己的作用域，`continue` 跳过当前字段，`break` 跳过所有后续字段。嵌套的普通循环独立处理跳转。

`builder.convert(value, Target)` 要求操作数来自同一个构造器。构造出的 TypedIR 使用普通 `convert` 指令，SSA 和 LLVM 根据目标位宽实现截断、符号扩展、零扩展以及整数和浮点之间的转换。

类型谓词、元数据函数与常量表达式同样通过 IRFrame 执行。[RuleEval.e](translater/declarations/RuleEval.e) 在目标布局尚未确定时构造带类型标签的元数据操作。类型查询、约束实参、字段布局和未求值的 `typeOf` 操作数使用声明上下文。元数据句柄仅在本次调用中有效。

## 构建与运行

在仓库根目录按[构建说明](../README.zh-CN.md#启用-llvm-和-jit)配置启用 LLVM 23、`llc` 和测试的 Linux 原生构建。默认构建会生成 `build/bin/elite-bootstrap`。也可以只构建这个目标。

```sh
cmake --build build --target elite_bootstrap
build/bin/elite-bootstrap --help
build/bin/elite-bootstrap --sources compiler/source
build/bin/elite-bootstrap --deps compiler
build/bin/elite-bootstrap --syntax src/Parser/Elite.e
build/bin/elite-bootstrap --check src/Parser/Elite.e compiler/typesystem/types/Types.e
build/bin/elite-bootstrap --locate compiler/main.e 0
build/bin/elite-bootstrap --span compiler/main.e 0 6
cmake --build build --target sdf_reference lr_reference
ctest --test-dir build -L bootstrap --output-on-failure --no-tests=error
```

CMake 用种子编译器的 `--emit-llvm` 生成驱动 IR，再用 llc 编译并链接 LLVM 和运行库。要验证外部种子，在单独的 CMake 构建目录配置时追加 `-DELITE_BOOTSTRAP_SEED=/absolute/path/to/elite`，再构建 `elite_bootstrap`。该编译器须能访问配套运行库、LLVM 工具和系统链接器。

## B9 从源码生成 LLVM IR

已有 `elite-bootstrap` 时，可以只用该驱动、文法文件和系统工具链构建[标量子集](#从源码生成-ssa)的程序。以下命令使用 LLVM 23。

```sh
printf '%s\n' 'func main() -> Int { let n = 0; while (n < 6) { n++; } return n * 7; }' > answer.e
build/bin/elite-bootstrap --run answer.e
echo "$?"  # 42

build/bin/elite-bootstrap --build src/Parser/Elite.e answer.e -o answer-native
./answer-native
echo "$?"  # 42

build/bin/elite-bootstrap --emit-llvm src/Parser/Elite.e answer.e > answer.ll
opt -passes=verify -disable-output answer.ll
llc -filetype=obj -relocation-model=pic answer.ll -o answer.o
cc answer.o -o answer
./answer
echo "$?"  # 42
```

`--run [--load library] <input> [-- args...]` 使用内置文法，和 C++ 驱动一样通过 LLVM ORC 在当前进程执行程序，返回 main 的退出码。只运行可信输入。可选的动态库和程序参数按 C++ 驱动的方式传入，当前标量子集可以用无函数体的声明调用外部 C 函数，尚不支持源码读取程序参数。

`--run`、`--build` 和 `--emit-llvm` 支持 `-O0` 至 `-O3`，例如 `elite-bootstrap -O2 --run answer.e`。`-O` 等同于 `-O1`，重复指定时以最后一次为准。省略选项时保留原行为。`-O0` 跳过 LLVM IR 优化，`-O1` 至 `-O3` 通过 LLVM C API 运行相应级别的默认优化流程。`--build` 还会将显式级别传给 llc。

`--run`、`--build`、`--emit-llvm` 和 `--ssa` 共享 B6 分析及 B8 验证。未启用优化时，`--emit-llvm` 使用[文本后端](codegen/llvm/Scalar.e)输出 IR。`--build` 使用[LLVM C API 后端](codegen/llvm/Native.e)构建并验证模块，再通过运行库调用 llc 和链接器。两条路径都无需 Stage 0 分析输入程序。入口文件或入口目录必须提供唯一的 `func main() -> Int`。其他有函数体的函数以声明编号获得模块内部名称，包括依赖包中的同名函数。Int、Int64 和 Bool 分别使用 i32、i64 和 i1，整数比较使用有符号语义。失败时请检查退出状态和标准错误。

含 String、Int64、字符串数组、CFn 或外部声明的程序通过 LLVM C API 解析文本后端生成的 IR，验证后交给 JIT 执行或构建原生程序。

#### C 函数指针

`CFn(参数类型..., 返回类型)` 表示一个 C 函数地址。可以传入签名匹配的具名函数或无捕获 lambda，保存、返回并间接调用。使用 `--run --load ./callback.so main.e` 可将回调传给动态库中的 C 函数。

```swift
func visit(f: CFn(Int, Int), n: Int) -> Int;
func main() -> Int {
    return visit((x: Int) => x + 2, 40);
}
```

这里的 C 声明为 `int visit(int (*f)(int), int n);`。在 Linux 上，当前自举驱动支持由 `Int`、`Int64`、`String` 和指针组成的回调签名，返回值还可以是 `Void`。外部 C 函数也可以接收和返回这样的函数指针。回调不能捕获局部变量，普通 `Fn` 闭包不能作为 C 指针传递。声明的签名须与真实 C 函数一致。

直接调用外部变参函数时，固定参数后可以传入上述标量、C 函数指针和十进制浮点字面量（按 double 传递）。尚不支持变参回调、结构体按值传递或任意浮点表达式。运行 `ctest --test-dir build -R 'Bootstrap(Golden)?CFunction' --output-on-failure` 检查双向回调及共享的 [printf 用例](../test/golden/jit/run.golden)。

#### 字符串和整数

`string` 是 `String` 的别名。`typeName(T)` 和 `typeName(typeOf(expr))` 在编译期产生类型名称，不执行被查询的表达式。整数和浮点名称包含位宽，例如 `Int32` 和 `Float64`。

String 使用以零结尾的字节串。`Int(s[i])` 检查下标并将单个无符号字节扩展为整数。模块按内容复用字面量，`==` 和 `!=` 按内容比较，`len` 和切片按字节计数。切片采用左闭右开区间，越界时触发陷阱。使用拼接（`+`、`+=`）或切片时需要链接运行库，例如 `c++ answer.o build/lib/libruntime.a -o answer`。

定长 String 数组支持 1 到 1024 个元素，可在函数内构造、复制、整体赋值、用 `len` 取长度或按 Int 下标读取。LLVM 使用定长指针向量，读取前检查下标，越界时触发陷阱。尚不支持数组元素写入、数组参数或数组返回值。

[源码对照测试](../test/bootstrap/CheckSourceSSA.cmake)编译完整的 [Types.e](typesystem/types/Types.e)，验证 `commonType` 的候选遍历和 `fitsLiteral` 在 UInt32 上限两侧的判断。Int 转为 Int64 时做符号扩展，Int64 支持加减乘和有符号比较。

## 类、接口和单继承

写入 `import library.oo.views;` 后，可以声明类和接口。把同一继承体系的声明放在一起，声明顺序不限。其他文件可以导入并使用这些类型。以下示例通过接口修改状态，再通过基类调用派生实现，预期退出码为 42。

```sh
build/bin/elite-bootstrap --check examples/oo/interfaces.e
build/bin/elite-bootstrap --build src/Parser/Elite.e examples/oo/interfaces.e -o interfaces
./interfaces
echo $?
ctest --test-dir build -R '^Bootstrap(OOValidation|Interfaces)$' --output-on-failure
```

[语义检查](translater/declarations/Objects.e)解析继承关系，按方法名、参数的类型和顺序、返回类型检查接口和显式 `@override`。构造器从基类到派生类按声明顺序接收字段，支持默认值和命名实参。只有声明的接口和基类可用于隐式向上转换。泛型约束支持 `Implements(I)`、`Method(get, Fn(Int))` 及简单的 `hasMethod` 反射谓词。

[源码转换器](translater/ObjectSource.e)把同一对象的各个视图表示成共享的存储偏移。方法调用按运行时类标记分派，`super` 则从方法定义所在类的父类查找。复制视图时增加引用计数，替换绑定或离开作用域时释放引用。最后一个引用释放时递归释放对象字段，并将槽位归还给该类的空闲链表。底层存储在程序退出时统一归还。仅支持单线程，引用计数无法回收环。

[LLVM 后端](codegen/Objects.e)直接生成构造器、字段访问、分派和引用计数函数。`--build` 对 `--emit-llvm` 使用的同一份 IR 做解析和校验。当前原生路径支持 Int、Bool、类和接口类型的字段、参数和返回值，方法还可返回 Void。驱动要求标准的 `library/oo/views.e`，更新它后需运行 `python3 tools/bootstrap_grammar.py` 并核对生成的生命周期操作。含 OO 声明的程序通过专用路径生成 SSA，尚未接入通用 `--typed-ir` 和 Variant、Result 的组合展开。

## B9 基于 Stage 0 类型化 IR 的代码生成实验

在启用测试和 LLVM 23 的 Linux 本机构建中，[Elite 翻译器](codegen/llvm/Lower.e)通过[只读适配器](../test/bootstrap/TypedIR.cpp)读取 Stage 0 的类型化 IR，使用 [LLVM C API](codegen/llvm/api/Core.e) 生成代码。独立入口接受一个源文件，入口函数为 `func main() -> Int`。其他公开函数的参数和返回值支持 Int、Bool、裸指针、`CFn` 函数指针以及由它们组成的非空嵌套结构体。支持结构体构造、按值复制、字段读写、局部变量、赋值、整数后缀自增自减、加减乘、整数比较、布尔取反和短路求值、直接调用、递归及条件表达式。语句支持 if、for、while、do-while、do-until、break、continue、return 和 defer。清理动作只能使用已支持的语句和表达式。失败时向标准错误报告原因，不输出部分 IR。

支持取地址、解引用、通过指针读写结构体字段和空指针比较。已支持编译期 `const` 标量与结构体值、只读局部变量及 `*T` 到 `*const T` 的隐式转换；可写性仍由 Stage 0 类型检查。`CFn` 可保存匹配 C 调用约定的函数引用。间接调用先求值一次被调表达式，再按声明的 C 签名传参。解引用空指针或调用空回调会触发 `llvm.trap`。带环境的 `Fn` 和闭包尚未接入。

B9 类型化 IR 后端支持按元素进行裸指针偏移。偏移量可以是 Int 或 Int64，支持 `p + n`、`n + p`、`p - n`。同类型指针相减返回 Int64 元素数。后缀 `++`、`--` 返回旧地址，`+=`、`-=` 返回更新后的地址，目标只求值一次。空指针参与算术时触发 `llvm.trap`。裸指针不携带边界，调用方须保证解引用有效，求差时两个指针须指向同一数组内或尾后一位。标量和普通结构体的 `new T(...)`、`new T()` 与 `delete p` 已接入堆分配；一维动态数组支持 `new T[n]`、索引读写和 `delete[]`，长度表达式只求值一次。分配失败、无效长度和索引越界触发 `llvm.trap`，分配的内存初始清零。多维数组与嵌套资源析构仍由 Stage 0 路径处理。

普通 Elite 函数直接按值传递结构体。在 x86-64 Linux 上，`@c` 函数按 SysV ABI 传递上述结构体。大小不超过 16 字节时最多使用两个整数寄存器，寄存器不足时整体转入栈上。更大的参数使用 `byval`，更大的返回值使用 `sret`。联合体和浮点字段暂不支持。

```sh
cmake --build build --target bootstrap_codegen elite-jit
printf '%s\n' 'func main() -> Int { return 6 * 7; }' > answer.e
build/bin/bootstrap_codegen answer.e > answer.ll
build/bin/elite-jit answer.ll
echo "$?"  # 42
ctest --test-dir build -R '^Bootstrap(LLVM|TypedIR)$' --output-on-failure
```

## 模块和约定

- [main.e](main.e) 只调用 [driver](driver/Driver.e)。驱动解析命令行、输出结果和诊断。成功返回 0，文件、位置或输出错误返回 1，参数错误返回 2。
- [package](package/Sources.e) 提供 `collectSources`。`--sources DIR` 按名称排序，每行输出一个直接位于该目录的普通 `.e` 文件名，保留扩展名，跳过符号链接和子目录。查看传递依赖请用 `--deps`。
- [source](source/SourceFile.e) 提供 `loadSource` 和 `locate`。[诊断格式化](source/Diagnostic.e) 输出 `路径:行:列`。`--locate FILE OFFSET` 使用从 0 开始的字节偏移，允许指向文件末尾。行和字节列从 1 开始，在 LF 后换行。UTF-8 多字节字符按字节计数。文件读取沿用标准库对嵌入 NUL 的限制。

## 源码区间

`--span FILE START END` 接受从零开始的半开字节区间 `[START, END)`，输出 `路径:起始行:列-结束行:列`，下一行输出原始片段并追加换行。结束位置允许等于文件长度，空区间可用于插入点诊断。调用方需要自行选择 UTF-8 字符边界。

使用 `makeSourceFiles()` 建立一组文件快照。通过 `addSource(files, loadSource(path))` 追加文件，或用 `indexSource(path, text)` 接收内存文本。编号从 1 开始，0 表示失败。编号仅在同一集合内有效，保留快照期间不要删除或重排元素。每个快照记录字节长度和各行起点，定位时二分查找行号。CRLF 中的 CR 仍计入前一行。

`resolveSpan(files, SourceSpan(id, start, end))` 返回路径、起止位置和片段。检查 `ok` 后再调用 `formatSpan`。参见[跨文件测试](../test/fixtures/bootstrap/SourceTest.e)。

## 交叉编译与归档模板

`ELITE_TARGET_TRIPLE=aarch64-unknown-linux-gnu build/bin/elite-bootstrap --build src/Parser/Elite.e main.e -o main.o` 生成 AArch64 Linux 目标文件。链接目标程序时用 `ELITE_TARGET_LINKER` 指定目标链接器或包装脚本。参见[交叉编译与运行库](../doc/design/template-control.md#交叉编译)。

模板可以从一个 ELP 包导入，再绑定另一个包的具名函数。自举端使用[归档语法加载器](package/SyntaxArchive.e)重建模板节点，并由[标量 IR 读取器](package/Archive.e)恢复可执行表达式。仅有签名的函数可参与类型检查。如果程序需要执行无法恢复的函数体，驱动会报告该函数所属的 ELP 单元和名称。

## ELP 容器

```sh
build/bin/elite --lib examples/elp/diamond/operations.e -o operations.elp
build/bin/elite-bootstrap --inspect operations.elp
build/bin/elite-bootstrap --repack operations.elp copy.elp
build/bin/elite-bootstrap --deps copy.elp
build/bin/elite --inspect copy.elp
ctest --test-dir build -R '^BootstrapELP$' --output-on-failure
```

[容器实现](elp/Package.e)读取 ELP v1 和 v2，按键的字节序列排序，写出 v2。大小上限为 128 MiB，记录数上限为 65,536，键长为 1 到 1,024 字节。包整体读入内存，记录使用起始偏移和长度引用[二进制缓冲区](elp/Binary.e)。`readElp(path)` 的返回值有非空 `error` 时不可消费。`writeElp(path, data, directory)` 也可从独立的字节数组和记录表创建包，见[写入示例](../test/fixtures/bootstrap/ElpWriter.e)。

`--inspect` 只检查容器结构并输出目录。`--repack` 保留未知记录和原始载荷，支持原地重写。输出路径须以 `.elp` 结尾。先独占创建同目录的 `<output>.tmp`，写入并关闭成功后替换目标。临时文件已存在时操作失败，已有文件保持不变。构建自举驱动需要含 `std.io.openExclusive` 的种子。

## ELP 中的 AST

```sh
build/bin/elite --lib test/fixtures/elp/mixed.e -o mixed.elp
build/bin/elite-bootstrap --elp-ast mixed.elp mixed.e
build/bin/elite-bootstrap --repack-ast mixed.elp restored.elp
cmp mixed.elp restored.elp
ctest --test-dir build -R '^BootstrapElpAst$' --output-on-failure
```

`--elp-ast` 按包内文件名选取 `ast/<文件名>`，输出 [Elite AST](ast/README.md) 的结构。混合单元通常只保留宏等剩余声明。仅含 IR 的单元没有对应的 AST，查询会报错。

`--repack-ast` 对每条 AST 记录先构树再编码，其余记录保留原始载荷。旧版参数和枚举按当前字段布局输出。遇到未知节点、损坏字段或不支持的 AST 记录版本时，驱动拒绝写入，保留原有目标。仅转存未知语法扩展时可用 `--repack`。这两个命令均不执行包内代码。

## 包依赖

`--deps ENTRY` 接受目录、单个 `.e` 文件或 `.elp` 归档，每行输出一个项目相对路径或内置模块名（如 `@std.io`）。目录按文件名排序，同一模块只输出一次，依赖先于使用它的文件。遇到错误时仅向标准错误输出诊断。

[加载器](package/Loader.e) 从入口向上寻找最近的 `.elite-root`，未找到时以入口目录的父目录为根。它依次搜索导入文件所在目录、入口目录的父目录、项目根和带标记项目的 `library/`，最后尝试内置标准库。每处按同名源码文件、包目录、ELP 归档的顺序查找。规范化后越出根目录的导入会失败。

调用 `loadPackage(entry, files, graph, order)` 时分别传入新建的 `makeSourceFiles()`、`makePackageGraph()`、`makeSourceNames()`。空串表示成功，此时可按 `order` 消费依赖。图节点保留直接导入、导入位置及对应的文件编号，内置模块编号为 0，二进制模块编号为 -1。失败时丢弃这三组输出。

[扫描器](package/Imports.e) 只提取顶层源码导入，跳过字符串、行注释和花括号内的内容。`import library.variant;` 指定语法扩展，`--deps` 不会将其列为源码包。`import syntax;` 仍按普通包处理。扫描器不执行宏和模板，也不负责完整语法检查。[ELP 清单](elp/Manifest.e)按规范路径缓存，合并同名 `ir/` 和 `ast/` 记录，输出如 `lib.elp/util.e` 的虚拟模块名。包级 `import/` 记录对所有成员可见，从归档所在目录开始解析。未知必需记录和不支持的核心版本在此阶段拒绝。对可解码的归档还会提取 IR 和残留语法中的逐文件导入，无法解码时仅使用清单。增改标准库后执行 `python3 tools/bootstrap_stdlib.py` 更新模块依赖、嵌入声明和标准模板目录。运行[对照测试](../test/bootstrap/CheckPackages.cmake)可检查自举工程和样例的模块集合、遍历顺序及诊断。

## B6 语义检查

```sh
build/bin/elite-bootstrap --check path/to/main.e
build/bin/elite-bootstrap --check path/to/main.e --types
ctest --test-dir build -R 'Bootstrap(LrSema|GrammarSource)' --output-on-failure
```

[检查器](translater/Project.e)按依赖顺序解析源码，先收集声明和签名，再检查函数体。默认按严格类型检查，导入仓库的 `inference` 后可使用数值拓宽和部分类型推断。每个重载候选独立求解泛型参数和约束。`--types` 输出节点位置、名称、类型和已解析的声明位置，便于核对重载选择。泛型实例使用独立的类型和绑定表。

目前不支持内置标准库模块、二进制包和自定义推断策略。跨语句推断和复杂控制流仍有差异。修改 `src/Parser/Elite.e` 或 `library/inference/rules.e` 后运行 `python3 tools/bootstrap_grammar.py` 更新内置文法和策略文本。策略文本仅用于识别标准版本，检查器不执行策略脚本。

[差分测试](../test/bootstrap/LrCheckSema.cmake)对同一份源码分别运行 Stage 0 和自举驱动，检查退出状态及关键诊断，并通过声明位置验证跨包重载选择。

可在 `TypeInference` 测试结束后运行 `python3 test/bootstrap/CompareInference.py build`，检查生成的源码快照。脚本逐文件比较两个驱动的退出状态，任何差异、超时或异常退出都会使检查失败。它只使用测试结束时的推断策略，不复现测试过程中切换的策略或参数。请勿与 `TypeInference` 并行运行。

### 指定文法的语义检查

`--check <grammar> <entry>` 从源码文件或包目录开始，按依赖顺序加载源码，使用指定文法构造 AST，再检查声明和函数体。成功输出 `checked`，失败返回 1 并报告首个诊断。`--types` 使用相同流程，成功时按节点编号输出声明的路径、行、字节列、名称与类型。函数行显示返回类型，直接调用还显示选中声明的位置。两个入口都在原生自举驱动中执行，不调用 Stage 0。

```sh
build/bin/elite-bootstrap --types src/Parser/Elite.e compiler/typesystem/types/Types.e
ctest --test-dir build -R '^BootstrapSema$' --output-on-failure
```

- [Project.e](translater/Project.e) 复用源码包图与文件快照。多个文件共用 AST 节点池，节点保存各自的文件编号。函数查找允许同文件声明和直接导入的公开声明。
- [Model.e](ir/typed/Model.e) 保存声明编号、使用处绑定和推导类型。[Types.e](typesystem/types/Types.e) 定义标量转换和公共数值类型。严格模式默认要求同类型，整数字面量按目标范围检查。`import inference;` 在所在作用域开启数值拓宽和局部 `_` 推导。当前按标准策略执行，要求导入的 `inference/rules.e` 与构建驱动时嵌入的 `library/inference/rules.e` 内容一致。
- [Expressions.e](translater/expressions/Expressions.e) 检查运算符、调用、结构体字段和定长数组。重载按转换、默认参数和泛型约束排序。支持函数值调用、部分标注的函数引用和表达式 Lambda。嵌套调用可以从外层返回类型和其他实参获得类型信息。具名实参按候选函数的参数名匹配，暂不支持跳过中间的默认参数。
- [Shapes.e](typesystem/inference/Shapes.e) 在泛型结构体、定长数组、指针和 `Fn` 签名中推导多个类型参数，按整组实参区分泛型实例。[Constraints.e](typesystem/constraints/Constraints.e) 检查数值、字段和二元运算符约束，复用标准推导包的运算符映射和默认返回类型。支持 `AllOf`、`AnyOf` 和 `Not` 组合。
- [Reflection.e](translater/declarations/Reflection.e) 按声明文件的直接导入解析公开谓词。支持单条返回语句包装的 `hasField`、`sameType`，以及旧式 `(Int, Int, String) -> Bool` 谓词对类型类别、位宽和名称的字面量比较。[RuleEval.e](translater/declarations/RuleEval.e) 支持类型实参、字段反射、约束传递、列表遍历和条件短路。
- 元编程函数的 `Type` 形参按值传递。普通泛型函数继续按类型参数推导。[RuleEval.e](translater/declarations/RuleEval.e) 将顶层 `let`、生成类型的调用和需要提前求值的 `eval` 降为 TypedIR，调用 IRFrame 后将结果用于类型标注、数组长度、字段绑定和 Typed IR 常量。[MetaLayout.e](translater/declarations/MetaLayout.e) 计算原生布局并按有序字段列表复用生成的记录。
- 矩形数组 `[Int;2,3]` 支持 `a[1,2]` 和线性下标 `a[5]`。嵌套数组 `[[Int;3];2]` 的 `a[1]` 返回一行。检查初始化列表各维长度、下标数量和常量边界。动态数组支持 `[Int;]`、`new Int[n,m]`、独立行 `new Int[n][m]` 和 `delete[]`。`--types` 用空维度表示运行期长度，例如 `[Int;,]` 表示二维动态数组。
- 一维固定长度支持 Int 范围内的整数四则运算、取余、位运算、移位和负号。局部标注和函数签名可引用已绑定的整数常量和常量数组的 `len`。矩形数组各维长度须为整数字面量。未整体初始化的定长数组按常量下标跟踪写入，分支汇合时保留所有可达路径都已写入的位置。此分析限于至多 1024 个元素的非嵌套数组。
- 仅含类型参数的结构体支持推导构造、具名字段、嵌套字段访问和部分类型标注。显式构造支持 `Pair(Int, Bool)(42, true)` 这类使用简单类型名的调用。
- [Statements.e](translater/statements/Statements.e) 从返回类型、带标注的别名和调用实参反推局部变量与 Lambda 参数类型，并反复传播直到稳定。`if` 和布尔 `match` 分支共享类型约束，各自记录确定赋值的变量。合流只保留每条可继续执行路径都已写入的变量。循环体可能执行零次。
- [BootstrapSema](../test/bootstrap/CheckSema.cmake) 用相同输入对照 Stage 0 的接受与拒绝、错误类别、部分位置以及类型化 IR 中的局部引用类型。

标准库模块注册嵌入的声明，供调用方检查参数和返回类型，不检查标准库内部函数体及原生实现。当前语义检查范围不含用户自定义推导策略和通用编译期函数求值。闭包、指针和控制流检查仍只覆盖部分形式。语义表尚未降低为可执行 IR。`--check` 适合验证上述子集，不能替代发布前的完整检查。

### 编译期求值

```elite
struct Packet { let tag: UInt8; let sequence: UInt32; }
func sequenceType(T: Type) -> Type { return fields(T)[1].type; }
let Sequence = sequenceType(Packet);
let bytes = sizeOf(Packet);
func read(p: Packet) -> Sequence { return p.sequence; }
func main() -> Int {
    let buffer: [Byte; bytes];
    return sizeOf(typeOf(buffer));
}
```

此例的 `Sequence` 为 `UInt32`，`bytes` 包括字段对齐产生的填充，结果为 8。`typeOf` 只查询静态类型。编译期取值不能读取运行时变量。可用 `--check <entry> --types` 查看展开后的签名，用 `--run <entry>` 执行。

求值器支持 Int、Bool、String、定长数组、记录和反射描述符，可执行条件分支、循环、局部赋值和递归调用。复制聚合值后更新其中一条字段或下标路径，不会改写原值。每次求值最多执行 100000 次表达式求值，调用深度上限为 32。尚不支持任意外部调用、堆操作和浮点数运算。运行时后端仍受标量类型和数组访问方式限制。

[BootstrapComptime](../test/bootstrap/CheckComptime.cmake) 对照 Stage 0 和自举驱动运行反射样例与 `examples/comptime` 中的程序。

### 泛型函数与泛型结构体

自举检查器按 Stage 0 的规则区分运行时泛型和静态特化。只有一个前导、无约束的 `T: Type` 形参时，函数体按共享的运行时泛型检查：类型参数先按自身身份参与检查，遇到 `T == Int` 这类具体比较后再细化。未细化的 `T` 不能直接做数值运算。`f(Int)` 这类部分绑定得到 `Fn`。带 `@comptime`、约束或多个类型参数的泛型，以及泛型重载，仍按具体实参静态特化。约束写成 `T: Type(Numeric)`；`T: Number` 会按未知类型拒绝。

支持显式命名特化，例如 `struct Box(T: Type) { let value: T; }` 和 `specialize IntBox = Box(Int);`。构造和字段读取共用特化声明的类型参数。即使类型实参相同，不同名称的特化也保留各自的类型身份。模板可来自当前文件或直接导入的包，支持 `lib.Box(Int)` 形式的限定名。按值形成的循环布局会报错，指针允许递归。

匿名构造 `Box(1)` 会从实参推导出 `Box(Int)`。可使用具名实参和嵌套构造，重复出现的类型参数必须一致。目标类型不会改变普通构造的推导结果。匿名实例与通过 `specialize` 声明的同参数类型不可互换。匿名构造目前使用未限定的模板名，尚未覆盖包含编译期值参数的记录工厂。标准库模板如 `std.Vector(Int)` 会在检查前展开，并加载模板体引入的 `std.records` 等模块。

### 所有权检查

导入 `ownership` 后，检查器按 AST 跟踪声明、借用、移动、删除和 `defer`，再调用 `library/ownership` 中的 Elite 规则。`ref` 只能传给 `*const T`，`mut ref` 可以传给 `*T`。普通调用方仍可把值隐式借给 `ref` / `mut ref` 参数。独占 `onScopeExit` 且没有 `onBindingCopied` 的受管值不能复制。`replace(slot, value)` 在导入所有权且没有同名用户函数时可用，目标必须是受管存储。`--check` 覆盖这些规则；受管对象的生命周期钩子尚未在 `--run` 路径上降低，因此托管示例的退出码可以对上，标准输出仍可能为空。

### ELP 导入

`--check` 和 `--types` 支持只含常见标量函数的 EIR1 模块。[Archive.e](package/Archive.e) 按序读取节点图，核对绑定的本地定义、公开标志及参数类型，再把公开签名生成为无函数体的声明。诊断中的归档行号对应这些声明。支持整数、浮点数、Bool、String 和 Void 返回值。读取器不会执行归档代码，也不验证函数体的全部 IR 语义。

包含未支持节点、残留 AST、编译期函数、捕获、借用参数或默认参数的包会整体报错。`--deps` 仍只读取依赖。运行 `ctest --test-dir build -R BootstrapArchiveSema --output-on-failure` 可用 Stage 0 生成双文件包并对照调用结果。

### Syntax 编译期操作

[展开器](translater/declarations/Syntax.e)在收集当前文件的运行时声明前处理 `quote`、`$(...)` 和本文件或直接导入的 Syntax 生成器。引用的片段可以含有未解析的名称，只有插入运行时代码的部分才进入后续检查。每次插入使用独立的节点编号，引用局部变量时保留原声明的绑定。

```elite
func last(parts: [Syntax; 2]) -> Syntax {
    return parts[parts.length - 1];
}

func main() -> Int {
    let parts: [Syntax; 2] = [quote { unused() }, quote { 40 + 2 }];
    return $(last(parts));
}
```

- `kind`、`line`、`column`、`childCount`、`fieldCount` 和下标访问可用于检查片段。`fieldName`、`fieldSize`、`fieldType` 和 `hasField` 按节点模式查询字段，包括空列表和缺省字段。
- `text`、`integer`、`child` 和 `children` 读取字段。`children` 返回 Sequence 片段，和使用 `length` 的定长语法数组分开处理。`symbolCount` 和 `symbol` 只查找直接子节点。`sameTree` 比较不含位置的树结构。
- `withChild`、`appendChild`、`withoutChild` 和 `sortedByName` 返回新树。`instantiate` 同时替换多个占位符。`rewrite` 自底向上访问匹配的节点，回调可读取 `parentKind` 和 `parentField`。回调产生的新片段不会再次进入本轮访问。

生成器可以使用默认参数、局部绑定、赋值、条件返回、`for` 和 `while`。定长语法数组可以和类型、整数一起保存在记录中。写入嵌套字段或数组元素时，展开器沿路径生成新值，保留先前的快照。递归深度上限为 64，每个循环最多检查 10000 次条件。当前解释器只计算所支持的常量表达式，不能运行任意 Elite 函数。

导入带有 Elite 语法声明的源码包时，编译器为使用扩展的文件单独构建解析表。`bind ir` 的 `macro` 绑定传递未求值参数，`declarations` 先生成声明，再由 `module` 读取展开后的单元。引用的私有辅助函数在生成器定义文件中解析。

标量后端可直接调用局部 Lambda、消除不逃逸的单值分配，并对局部定长数组进行有界下标读写。它仍不支持通用闭包逃逸和任意指针运算。

运行 `ctest --test-dir build -R BootstrapSyntax --output-on-failure` 检查操作和错误位置。安装 Python 3 时，`BootstrapSyntaxGoldens` 还会读取 Stage 0 的全部 `syntax_values` 及其余五组中的 Syntax 用例，分别运行 Stage 0、由自举驱动生成的 LLVM IR 和原生程序，并与 Golden 中的预期退出码比较。

## Elite 文法读取

`--syntax FILE` 读取单个模块，先输出模块名、去重排序的导入、按声明顺序排列的起始符号和按名称排序的非重复文法符号（sort），再按原文顺序输出声明。例如 `lex` 表示词法产生式，`syntax` 表示上下文无关产生式，`restrictions` 和 `priorities` 分别表示后继限制和优先级。每条声明以半开字节区间开头，随后是节名和逐个带字节长度的词元，保留引号、字符类和转义。

[读取器](parser/grammar/Reader.e) 的 `readSdf(file)` 返回 `SdfModule`。每条 `SdfLine` 持有源码范围 `[start, end)` 和模块词元池中的范围 `[first, limit)`。调用 [validateSdf](parser/grammar/Validate.e) 检查读取错误、产生式结构、属性、分隔列表、优先级链和字符范围。返回空串才可继续处理。[链接器](parser/grammar/Link.e) 从入口文法所在目录按 `模块名.e` 加载传递依赖。共享依赖只加载一次。导入环、缺失模块、模块名不符、重复构造器和优先级环均会导致链接失败。不同模块声明同名符号时用 `模块名.符号` 限定。

[BootstrapGrammar](../test/bootstrap/CheckGrammar.cmake) 从仓库外启动原生驱动，与直接调用 Stage 0 读取器的 `sdf_reference` 对比输出和诊断。该对照程序只用于测试，独立驱动运行时无需加载它。

[BootstrapGoldenAst](../test/bootstrap/CheckGoldenAst.cmake) 复用 `golden_test` 读取每个 AST 用例，包括显式指定 Power 的输入。先比较 Stage 0 的打印结果和黄金文件，再用相同的输入逐字比较自举驱动的 `--ast` 输出。失败时保留输入和预期结果，文件名中的数字为黄金文件中预期输出的行号。运行 `ctest --test-dir build -R '^BootstrapGoldenAst$' -V` 可查看对照数量。

### 对照 Stage 0 的 JIT 黄金文件

在启用 LLVM 和测试的 Linux 原生构建中，从仓库根目录执行：

```sh
cmake --build build --target golden_test elite_bootstrap elite-jit
python3 test/bootstrap/CheckGoldenJit.py build/bin --report build/bootstrap-jit.jsonl
```

[对照脚本](../test/bootstrap/CheckGoldenJit.py) 通过 `golden_test FILE --json` 读取
[test/golden/jit](../test/golden/jit) 的原始输入、命令和预期结果。
脚本直接调用 `elite-bootstrap --run`，由自举驱动通过 LLVM ORC 执行。
其他命令也保留原始选项，仅为 `--ast` 和 `--emit-llvm` 补充文法路径。
只有黄金文件显式要求 `elite-jit {stdout}` 时才运行外部 JIT。
每项比较退出码、标准输出和标准错误，按黄金文件约定替换路径前缀。
每个用例的所有输出均匹配才算通过。报告每行一个 JSON 对象，包含原文件名、
预期输出行号、预期与实际结果。存在差异时脚本返回 1。可用 `--jobs 2` 调整并发数。

## Elite 语法声明链接

`--link-syntax ROOT [MODULE...] [--start SORT]` 以第一个文件为根，按声明的模块名解析导入。调用方显式列出依赖文件，顺序不限。省略 `--start` 时根模块必须声明唯一的起始符号。重名符号可用模块名限定，例如 `Elite.Program`。输出按顺序列出普通规则、恢复规则、拒绝词、后继限制和优先级传递闭包。规则保留来源模块和半开字节区间，字符集合用十进制字节表示，`!` 标记可插入的标点。

`--syntax-imports FILE` 检查局部语法扩展并输出排序去重的直接依赖。局部扩展可使用现有优先级组，不能定义影响整个文法的优先级、后继限制或拒绝词。

在 Elite 中用 `makeScope()` 创建模块表，逐个调用 [registerSdf](parser/grammar/Link.e) 注册读取结果。将根模块、起始符号（空串表示默认值）和新的 `makeSdfTable()` 传入 [compileSdf(scope, root, start, table)](parser/grammar/Compile.e)。检查每次返回的错误串，失败时丢弃结果。链接器只处理根模块可达的声明，先[展开产生式](parser/grammar/Lower.e)，再解析构造器引用和优先级，检查未定义符号和零宽递归。生成的 `SdfTable` 是 B4 建立 LR 状态前的输入。

[BootstrapLrGrammar](../test/bootstrap/LrCheckGrammar.cmake) 从仓库外启动原生驱动，与直接调用 Stage 0 读取器的 `lr_reference` 对比输出和诊断。该对照程序只用于测试，独立驱动运行时无需加载它。

## SGLR

`--parse ROOT FILE [MODULE...] [--start SORT] [--recover N] [--tree | --ast] [--scope MODULE BEGIN END]...` 使用与 `--link-syntax` 相同的模块加载和校验流程。上下文无关符号需要在 `sorts` 中声明。零宽递归会在建表前报错。

在仓库根目录运行以下示例，可检查完整 Elite 文法、查看自举入口的语法树，或以表达式为起点组合 Power 扩展。

```sh
build/bin/elite-bootstrap --lr src/Parser/Elite.e
build/bin/elite-bootstrap --parse src/Parser/Elite.e compiler/main.e --tree
build/bin/elite-bootstrap --parse src/Parser/Elite.e compiler/main.e --ast
printf '2 ** 3 ** 4 + 1' > build/expr.txt
build/bin/elite-bootstrap --parse test/fixtures/Power.e build/expr.txt src/Parser/Elite.e --start Expr --tree
```

- 严格解析成功输出 `accepted`。指定 `--tree` 时输出构造器和词法文本，省略布局和透明产生式。歧义或拒绝返回 1，诊断给出文件名、行和字节列。参数错误返回 2。
- `--scope` 限定某个模块的产生式可归约的半开字节区间。同一模块可以重复指定多个区间，整个归约必须落在其中一个区间内。未指定的模块全局生效。调用方负责预先用 `--syntax-imports` 检查局部扩展的全局约束。
- 默认修复预算为 0。严格解析失败且预算大于 0 时，[恢复器](parser/sglr/Recovery.e) 单独建表，允许插入指定标点、在布局处跳过字节、使用显式 `recover` 规则。先最小化修复数，再最小化非空修复数。修复成功返回 0，首行 `recovered OFFSET` 保留原始失败偏移，随后按源码顺序输出一条最优路径的 `BEGIN-END EXPECTED`。此时即使指定 `--tree` 也输出修复记录。超出预算保留严格模式的错误。
- `--lr ROOT [MODULE...] [--start SORT]` 输出完整 LR(0) 表。每行以状态号开头，`s字节:状态` 表示移入，`g产生式:状态` 表示归约后的跳转，`r产生式` 表示可归约项，`accept` 表示可接受。编号从 0 开始。

### 解析接口

[buildLR](parser/sglr/Table.e) 接受已链接的 `SdfTable` 和标记恢复规则的位集，严格表使用 `bitSet(0)`。构表时预先记录每个 LR 项的目标，同一非终结符按最小产生式编号计算跳转，再将目标写回每条产生式。同一张表可多次传入 `parseBytes(lr, text, budget)` 或 `parseScoped(lr, text, budget, ranges)`。解析器对每个输入偏移共享相同状态的栈顶，先归约至不再增加前驱边，再移入一个字节。[边界分析](parser/sglr/Context.e) 处理间接递归、结合性、优先级及悬空前后缀。

[ParseResult](parser/sglr/Forest.e) 的 `roots` 为空表示失败，`offset` 是失败偏移。成功时从根索引调用 `nodeAt(result.forest, id)` 读取产生式编号、半开区间和各候选的子节点索引。根节点的 `cost` 大于 0 表示经过修复。严格结果调用 `ambiguityOffset(result)`，返回 -1 时可调用 `printTree(result, text)`。输出为语法构造器树。选用 `--ast` 时，驱动调用 [implode](parser/implode/Implode.e)，按 Schema 构造 AST。该选项与 `--tree` 和正数恢复预算互斥。

[BootstrapParser](../test/bootstrap/CheckParser.cmake) 对照 Stage 0 的完整状态表、语法树、拒绝与歧义位置、局部扩展和修复区间。运行 `ctest --test-dir build -R BootstrapParser --output-on-failure` 可单独验证。

### 最小文法示例

用 `--parse <grammar> <file>` 单独验证文法和输入。下面的示例在仓库根目录运行。

```sh
cat > build/sum.e <<'SDF'
syntax Sum {
sorts Expr
start Expr
tokens
  LAYOUT = [\ \t\r\n]
  Number = [0-9]+
rules
  Expr.Add = Expr "+" Expr
  Expr = Number
}
SDF
printf '12 + 3\n' > build/sum.txt
build/bin/elite-bootstrap --parse build/sum.e build/sum.txt
```

唯一解析输出 `accepted`，退出码为 0。把输入换成 `1+2+3` 时，两种结合顺序都成立，驱动报告歧义节点的起点。输入 `1+` 时报告文件末尾的错误位置。歧义、语法错误和不支持的文法均返回 1。

### 独立命令与文法导入

`--tree`、`--ast`、`--recover` 和 `--parse` 使用同一个[解析器](parser/sglr/Sglr.e)和解析森林。前三个命令在根文法目录中按模块名加载依赖，`--parse` 接受显式提供的依赖文件。`--ast` 允许自定义文法按 Schema 中的节点名直接绑定构造器，模块内的显式绑定优先。`--parse … --ast` 对无绑定的扩展保留完整构造器名。

语义检查与 `--ssa` 也使用同一条解析路径。[loadSyntax](parser/implode/Syntax.e) 加载文法和构造器绑定，驱动为整个包创建一张 LR 表。[analyzeProject](translater/Project.e) 为各文件构造 AST 并生成共享的语义模型，SSA 直接使用其中的声明编号与重载绑定。

在仓库根目录用完整文法解析自举入口，或用菱形导入样例检查构造器树。

```sh
build/bin/elite-bootstrap --ast src/Parser/Elite.e compiler/main.e
printf '(r)' > build/sample.txt
build/bin/elite-bootstrap --tree doc/design/grammar-cases/sdf3/Both.e build/sample.txt
```

`--recover` 先严格解析。失败后从同一张表派生恢复表，启用标点插入、布局处逐字节跳过和显式恢复规则。最多修复两处，优先选择修复数少、跳过次数少的路径。每行输出原始字节区间 `begin-end`、空格和期望内容。严格通过时输出 `accepted`，超过预算时返回原始错误。恢复只报告一条路径，不生成 AST。

`--ast` 和 `--parse … --ast` 可在末尾用 `--` 追加一个或多个源文件。同一批输入共用文法、LR 表和构造器绑定，每个文件独立解析，按参数顺序每行打印一棵 AST。遇到错误时保留之前的输出并停止。批量模式不接受 `--scope`，因为作用域偏移量只对应单个源文件。

## 控制流图与分析

[compiler.ir.flow](ir/flow/Graph.e) 定义独立的函数体模型。槽位和基本块从 0 编号，入口为块 0。每块可先写入一个布尔或整数字面量，然后跳转、按布尔槽分支或返回槽值。此包与编译期反射库 `compiler.ir` 分开使用。

```elite
import compiler.ir.flow;
import compiler.analysis.dataflow;

func main() -> Int {
    let slots = makeSlotTypes();
    slots.push("Int");
    let blocks = makeFlowBlocks();
    blocks.push(returnSlot(storeInt(0, 42), 0));
    let check = verifyFlow(blocks, slots, "Int");
    if (check.ok && check.reachable == 1) { return 0; }
    return 1;
}
```

[verifyFlow](analysis/dataflow/Flow.e) 成功时返回可达块数。失败时查看 `message` 和 `block`，初始化错误另有 `slot`，无对应编号时为 -1。所有块都要通过结构检查，只有可达的读取需要证明已经初始化。两条分支均参与检查，不做常量传播。

运行 `ctest --test-dir build -R '^BootstrapFlow$' --output-on-failure`，通过 JIT 和原生可执行文件运行[同一组用例](../test/fixtures/bootstrap/Flow.e)。当前由测试直接构造图，驱动尚未从源码生成该表示。

### SSA 值和汇合

[指令表](ir/flow/Values.e) 的下标就是值编号，每条指令产生一个值。同一块内按表中顺序执行，最后执行终结指令。下面的函数体返回两数之和。

```elite
import compiler.ir.flow;
import compiler.analysis.dataflow;

func main() -> Int {
    let blocks = makeFlowBlocks();
    blocks.push(returnValueId(2));
    let code = makeInstructions();
    code.push(intValue(0, 40));
    code.push(intValue(0, 2));
    code.push(addValue(0, 0, 1));
    if (verifySSA(blocks, code, "Int").ok) { return 0; }
    return 1;
}
```

`lessValue` 比较两个整数并产生 Bool，`branchValue` 读取该值。汇合块开头可写 `phiValue(3, "Int", 1, 3, 2, 4)`，表示从块 1 进入块 3 时取值 3，从块 2 进入时取值 4。更多前驱使用 `phiInputsValue(block, kind, inputs)`，其中 `inputs` 由 `makePhiInputs()` 创建，每个不同前驱恰好对应一个 `PhiInput(predecessor, value)`。循环回边可以引用表中靠后的定义。

`verifySSA` 要求所有块可达，不允许混入槽写入。失败时 `FlowCheck.slot` 表示出错的指令编号或终结指令读取的值编号。该接口也可验证手工构造的 SSA。

### 自动构造 SSA

对通过验证的槽图，使用两个空容器接收结果。输入保持不变。只有返回的 `ok` 为真时才使用输出，失败时丢弃两个容器。

```elite
import compiler.ir.ssa.Build;

let output = makeFlowBlocks();
let code = makeInstructions();
let check = buildSSA(blocks, slots, "Int", output, code);
```

`dominatorTree(blocks, parent)` 要求已验证、全部可达的图和空的 `makeFlowQueue()`。成功后按块编号读取直接支配者，入口对应 -1。`inFrontier(blocks, parent, d, target)` 判断 target 是否位于 d 的支配边界。仅在槽值仍活跃时插入 phi，汇合后立即覆盖的槽无需合并。转换保留块编号，允许三个及以上前驱汇合。

### B8 源码 SSA 的局部地址

源码前端预先标记被取址的局部变量，每次调用在入口分配独立的栈空间。未取址的变量继续使用 SSA 值。直接调用可返回从参数借用的指针，包括字段地址。验证器沿地址偏移和 phi 回溯来源，按被调用方的返回来源映射实参，对循环和递归迭代到稳定。若返回值可能指向当前栈帧，则拒绝生成代码。暂不支持把指针保存在结构体或闭包中。

`Alloca` 分配连续单元，`FieldGEP` 定位嵌套字段，`Load` 和 `Store` 读写对应单元。内部布局按声明顺序展开，每个 Int 或 Bool 叶子占四字节，Bool 用 i1 读写。该布局仅在自举程序内部使用。按值复制时先读取全部字段，再写入目标。

支持 `&local`、`&local.field`、`*p`、`p.field`、Int 偏移和显式转换为 Int 的指针差值 `Int(end - start)`。偏移量以元素为单位。调用方应确保地址有效且求差的指针来自同一对象。参见[源码差分测试](../test/bootstrap/CheckSourceSSA.cmake)。

### 结构体的标量拆分

普通非空结构体可以用作带初值的局部变量、按值参数和返回值。字段可以是 Int、Int64、Bool、String 或同样满足条件的结构体。可执行程序的入口仍须是 `func main() -> Int`。

```elite
struct Point { let x: Int; let y: Int; }
func point(n: Int) -> Point { return Point(n, n * 3); }
func total(p: Point) -> Int { return p.x + p.y; }
func main() -> Int {
    let p = point(10);
    let copy = p;
    p.x += 2;
    return total(copy) + p.x - copy.x;
}
```

构造实参从左到右各求值一次。编译器按声明顺序把叶字段拆成独立的标量参数，赋值时先算完右侧，再按逆序从栈中取值写入。两个副本独立更新，控制流汇合时各字段分别生成 phi。临时值和参数可读，写字段要求基对象是已初始化的可变局部变量。

该表示仅供程序内部调用，不定义 C ABI。当前要求记录类型名称在已加载项目内唯一。检查和 `--run` 已支持泛型记录、堆上的 `new` / `delete`、指针字段，以及记录数组的运行期下标。为限制展开开销，单个值最多嵌套 64 层、包含 1024 个标量字段。

返回结构体时，`Pack` 将各字段按声明顺序合成一个值。调用方只执行一次 `DirectCall`，再用 `Extract` 按从零开始的下标取字段。Int64 字段的标记为 `L`，字符串字段的标记为 `S`，对应 LLVM 的 `ptr`。例如 `Tuple:IIB` 表示两个 Int 和一个 Bool，LLVM 类型是 `{ i32, i32, i1 }`。B6 检查源码类型，SSA 验证器检查字段类型、数量、下标及操作数可用性。

### 从源码生成 SSA

```sh
printf 'func main() -> Int { let n = 0; while (n < 6) { n++; } return n * 7; }\n' > answer.e
build/bin/elite-bootstrap --ssa src/Parser/Elite.e answer.e
```

[源码转换器](translater/Source.e)读取 B6 的类型和声明绑定，按求值顺序生成事件，交给 B8 构造控制流图并验证 SSA。Stage 0 只需预先构建驱动。处理输入时无需 Stage 0 的 IR 反射或外部编译器。输出中的 `@N` 是本次分析的函数声明编号，`bN` 和 `%N` 分别是函数内的基本块和值编号。phi 的每一对编号给出前驱块和对应的值。整个程序验证通过后才输出。

当前支持 Int、Int64、Bool、Float、String、带初值的局部变量、整数和浮点运算、取余、取负、位运算、移位、布尔取反、比较、短路逻辑、赋值、前缀和后缀自增自减、整数和 Bool 的 match 表达式、if、while、for、do-while、do-until、break、continue、空指针、默认实参、命名实参和直接调用。支持重载、运算符重载、跨文件调用、递归、运行时泛型实例和堆记录。所有加载的函数都必须属于该子集。通用对象析构和生命周期钩子仍未降低。[对照测试](../test/bootstrap/CheckSourceSSA.cmake)比较 Stage 0 和 SSA 测试解释器的执行结果。可生成 LLVM IR 的程序还对照 LLVM JIT 和原生程序。

#### 函数值、捕获与作用域退出

源码路径也支持由 Int、Bool 和嵌套函数类型构成的 `Fn`。语义检查按首次使用顺序记录外层声明编号，去重并穿过嵌套 Lambda 转发。Lambda 的参数可遮蔽同名声明。每个 Lambda 生成独立函数，捕获槽排在显式参数前面。`Closure @目标 %捕获值…` 按值保存快照，具名函数使用空环境。`IndirectCall %函数值 %实参…` 先求值被调函数，再从左到右求值实参。验证器检查签名和支配关系。

LLVM 后端将 `Fn` 表示为入口地址和捕获快照指针。入口取出捕获值并调用提升后的函数，`CFn` 仍使用 C 函数指针。字符串字面量和运行库驻留的不可变字符串具有稳定地址。无捕获时环境指针为空。

指针捕获保存地址，调用闭包时可观察到指向对象的后续修改。验证器沿返回值、phi、嵌套环境和函数调用追踪地址来源。闭包可借用调用方传入的指针，但不能把当前栈帧内的地址带出函数。

定长数组和普通记录按值捕获。堆数组捕获共享原存储，原持有者依旧负责 `delete[]`。运行库在数组头之前保存引用计数，闭包创建时增加引用，销毁时释放引用。原持有者和最后一个闭包都释放后才回收数组。借用切片不能被捕获。[捕获测试](../test/bootstrap/CheckCaptures.cmake)覆盖地址逃逸、数组别名和循环替换。

LLVM 根据 SSA 活跃范围管理环境引用。参数借用调用方的引用，返回函数值、捕获其他闭包以及向 phi 传值时保留引用。分支只处理实际执行的边，所有 phi 输入都保留后再释放离开活跃范围的环境。因而循环反复替换闭包时，旧快照可在循环内回收，仍被其他闭包捕获的快照则保留到最后一个引用释放。释放时迭代遍历已失去引用的嵌套环境，避免递归销毁占用调用栈。

[测试解释器](../test/fixtures/bootstrap/flowtest/Execute.e)让一次执行拥有所有环境。返回、赋值、传参和 phi 复制环境编号，环境不借用调用帧。调用返回标量时回收该帧新建的环境。返回闭包时保留到该快照为止的前缀，包含它引用的所有较早环境。长循环中的旧环境可能保留到所在帧返回。该策略只适用于入口返回标量的测试。

`defer` 的表达式在注册位置绑定，不能让后续语句提前读到尚未初始化的变量。源码 SSA 支持延迟赋值和 `defer delete[]`。块正常结束和跳转时逆序执行离开作用域的动作，循环跳转保留外层动作，返回先保存结果。Void 函数可以没有返回语句；调用 Void 函数不向栈上推入结果。命名实参按源码顺序求值，再按声明顺序传入。取过地址的指针局部变量占用一个指针单元。

#### 数组与下标

[数组切片](../examples/basics/slices.e)按左闭右开区间借用原数组。省略的起点和终点分别取 0 和当前视图长度。再次切片时沿用原存储的读写权限。语义检查会拒绝借用临时数组、负边界和已知越界或反向的区间。

原生编译支持 `Int` 和 `Bool` 数组的切片。矩形数组按行优先顺序使用线性下标。边界和下标可以是运行期 `Int` 表达式。创建切片时从左到右各计算一次边界，然后保存起点和长度。`let v = a[1:3]` 使 `len(v)` 为 2，写入 `v[0]` 会更新 `a[1]`。再次切片或访问元素时先检查当前视图的范围，再换算为原数组下标。运行期越界会触发陷阱。

跨函数使用时传入数组，在被调用函数内建立视图。定长数组形参的切片只读，堆数组形参的切片可写。编译器沿直接调用检查堆数组的来源，要求它来自局部 `new` 分配。借用方不能释放它，创建方可以在函数最外层用 `delete[]` 或 `defer delete[]` 释放。原生编译还会拒绝复制或重绑定该堆数组、释放后使用，以及通过函数指针传递此类借用。

视图可以绑定到另一个局部变量。与 Stage 0 一致，视图不能代替拥有型数组作为参数或返回值，不能重绑定、被闭包捕获、保存到数组或用于取得裸指针。参见[切片对照测试](../test/bootstrap/CheckSlices.cmake)。

定长数组沿用记录的值传递方式，展开后至多包含 1024 个标量。常量下标直接选择对应位置，运行期下标用分支选择。矩形数组按行优先计算偏移，每个坐标单独检查。动态 Int 和 Bool 数组通过指针传递，复制后共享存储。`new Int[n,m]` 分配一块内存，`new Int[n][m]` 分别分配每一行，调用方应先逐行执行 `delete[]`，再释放外层数组。涉及堆分配或下标检查时，原生构建和 JIT 使用同一份文本 IR 和[数组运行时](codegen/Arrays.e)，负长度、长度乘积溢出和越界访问触发 `llvm.trap`。

### 从已绑定的函数生成 SSA

[TypedFlow.e](../test/fixtures/bootstrap/TypedFlow.e) 演示如何在 Stage 0 反射函数体，再交给 Elite 实现的 CFG 和 SSA 构造器。

```elite
let projected = projectFlow(irOf(score));
let f = scalarFlow();
let check = lowerScalar(projected.text, f);
```

[projectFlow](translater/Reflection.e) 只在编译期运行。每个函数独立投影为一串事件，每行包含操作、整数参数、行、列。第一行声明返回类型和函数绑定编号，随后按顺序声明形参。绑定编号仅在同一编译上下文内有效，不能持久化或用于跨编译比较。这是临时的编译期到运行时传递格式，避免将宿主节点和指针带入自举程序。

[lowerScalar](ir/ssa/Scalar.e) 接收空的输出容器。每个基本块可有多条指令。按值编号读取 `f.code` 和 `f.locations`，按块编号读取 `f.blocks`。分支合并仍可达的定义，循环先保留头部 phi，再填回边。只有通过 SSA 验证的输出才能使用。失败时丢弃该容器。

当前支持已初始化的 Int、Bool 局部和参数、整数四则运算、取余、取负、位运算、移位、布尔取反、整数比较和布尔相等性比较、短路逻辑、条件表达式、分支、`for`、`while`、`do while`、`do until`、标量赋值清理和返回。循环通过绑定编号核对 `break` 和 `continue` 的目标。清理完成后，继续路径在步进或后测之前合并，退出路径在循环之后合并。当所有路径都退出时，循环头的 phi 只有入口操作数。间接调用、指针和资源析构尚未接入这个转换器。该路径独立于原生驱动，仍由 Stage 0 负责绑定和类型检查。

`TypedFlowCheck` 验证投影与类型检查。启用 LLVM 后，`BootstrapTypedFlow`、`BootstrapLoopJumps`、`BootstrapLoopPost` 和 `BootstrapLoopNested` 分别用 JIT 和原生构建运行差分测试，对照 SSA 解释结果和原函数。

### 直接调用和递归

[FlowClosure.e](../test/fixtures/bootstrap/FlowClosure.e) 从一个入口自动收集直接调用的函数，包含嵌套实参、跨模块调用和私有依赖。入口始终位于下标 0。每个绑定只投影一次，递归和相互递归无需指定依赖顺序。

```elite
let projected = projectProgram(irOf(entry));
let program = scalarProgram();
let check = lowerProjected(projected.text, program);
```

`projected.count` 包含入口本身。编译期按结构遍历所有分支，即使某个调用在运行时未执行，也必须能解析到受支持的函数体。单个函数仍使用原有的逐行事件格式，函数之间以空行分隔。只有在 `check.ok` 为真时才能使用结果。

如需显式控制输入，[FlowCalls.e](../test/fixtures/bootstrap/FlowCalls.e) 将入口和所有被调函数的投影显式放入同一组。函数可以按任意顺序提供。缺少目标或重复定义会导致验证失败。

```elite
let entry = projectFlow(irOf(caller));
let helper = projectFlow(irOf(increment));
let sources = makeProjections();
sources.push(entry.text);
sources.push(helper.text);
let program = scalarProgram();
let check = lowerProgram(sources, program);
```

`lowerProgram` 先收集签名，再生成并验证各函数体。`program.bodies` 和 `program.signatures` 的下标与输入顺序一致。仅在 `check.ok` 时使用结果。调用目标按函数绑定编号解析，允许前向引用、自递归和相互递归。单函数的 `lowerScalar` 也可以解析自身。

`DirectCall` 指令的 `left` 保存目标绑定编号，`arguments` 按从左到右的求值顺序保存实参值编号。反射入口的参数和返回值限于 Int 和 Bool。源码入口还支持 Int64、String 以及上文的结构体拆分和元组返回。验证器检查每个实参在调用点是否可用、参数数量与类型以及结果类型。[FlowRecursion.e](../test/fixtures/bootstrap/FlowRecursion.e) 和调用测试分别通过 JIT 和原生执行，对照源函数和独立 SSA 解释器的结果。

### 语义检查注册

[上下文查询与 IR 构造](../library/semantic/README.md)说明了 `@comptime func inspect(n: Int) -> Bool` 与 `bind semantic rewrite change` 的接口、可访问字段和限制。[完整用例](../examples/semantic/guard/rules.e)检查局部绑定并构造整数表达式。

[检查器目录](translater/Semantics.e)把能力名关联到检查函数、直接启用该能力的源文件和提供规则的源文件。导入的源码包在 syntax 块中用单独一行 `bind semantic ownership` 声明能力。规则包可以更名，普通用户函数不能代替缺失的规则。未知能力会在加载时被拒绝。Stage 0 和自举检查器都支持源码包在 syntax 块中用 `bind semantic check acceptNode` 注册普通 Elite 函数，无需更改检查器目录。示例如下。

```elite
func acceptNode(kind: String, ty: String) -> Bool {
    return kind != "IntLiteral" || ty != "Int";
}
```

两端只对文件级直接导入启用规则，传递依赖不启用。块内导入不参与注册，自举端仍限制可在块内导入的包。按提供包和谓词名去重，同包内按谓词名字典序执行。一个谓词按先序遍历客户端的函数体，拒绝时停止。例如上面的规则会拒绝 `return 42;` 中的 `IntLiteral`。检查器把 AST 节点种类和已知类型名传给谓词，缺少类型信息时传空字符串。返回 false 会在该节点报告错误。规则必须由提供方公开，重名、缺失、签名不符或求值失败都会报错。[测试](../test/BootstrapPolicies.cmake)覆盖导入隔离与错误诊断。两端共用这组源码包测试。需要跨节点状态的完整分析仍由检查器目录注册。

[compiler.flow](../library/compiler/README.md#compilerflow) 提供可复用的数据流算法。
