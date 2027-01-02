# 单元测试

## 自动发现与定位

在独立的 `.e` 文件中导入测试库，定义以 `test_` 开头的顶层无参函数。
使用 Python 3 运行器时无需写 `main`，也无需手动累加断言。

```swift
import library.test;

func test_add() {
    expect_eq(1 + 2, 3);
    expect_true(2 > 1);
}
```

从仓库根目录运行同一目录的测试。下面的样例包含一个故意失败的断言。

```sh
python3 library/test/run.py test/unit/auto --compiler build/bin/elite
python3 library/test/run.py test/unit/auto --compiler build/bin/elite-bootstrap --bootstrap
```

也可传入单个文件，或追加 `--filter "^test_loop$"` 按函数名正则过滤。
目录按文件名排序，只扫描当前层的 `.e` 文件，每个文件独立编译。运行器在源文件旁
创建临时目录，为每个测试生成入口并单独编译运行，原文件保持不变。

无返回类型的测试中，断言须写成独立语句。运行器把首次失败的断言编号通过进程退出码
传回，报告原文件的行列（从 1 开始），然后继续下一项。每个函数最多 255 个断言位置。
显式返回 `Int` 的旧测试继续按返回值判定，失败位置指向函数声明。
全部通过返回 0，有失败返回 1，无匹配、编译错误或运行器错误返回 2。

两个编译器共用[输入目录](../../test/unit/auto)和[预期报告](../../test/unit/auto.golden)。
追加 `--golden test/unit/auto.golden` 时，报告与基线完全一致返回 0（包括预期失败），
不一致时打印差异并返回 2。只需维护一份基线。

## 手动入口与整数返回值

每个测试函数返回失败的断言数。用加法汇总所有结果，最后由 `main` 调用
`test_exit_code`。全部通过时退出码为 0，有失败时为 1。

```swift
import library.test;

func test_add() -> Int {
    return expect_eq(1 + 2, 3) + expect_true(1 + 2 > 0);
}

func main() -> Int {
    return test_exit_code(test_add());
}
```

- `expect_true(condition: Bool)` 检查条件是否成立。
- `expect_eq(actual: Int, expected: Int)` 检查两个整数是否相等。

断言通过返回 0，失败返回 1。断言不会中止程序，单独调用并丢弃返回值会漏报失败。
新增测试函数时，在 `main` 中显式调用并累加结果。

## 同时验证两个编译器

在启用 LLVM、llc 和测试的 Linux 原生构建中，从项目根目录运行以下命令。

```sh
cmake --build build --target elite_cli elite_bootstrap
ctest --test-dir build -L '^unit$' --output-on-failure --no-tests=error
```

Stage 0 和自举编译器分别编译运行[通过用例](../../test/unit/pass/main.e)和
[故意失败的用例](../../test/unit/fail/main.e)。后者用两个失败的断言验证退出码仍为 1。
新增套件时，在 `test/unit/<名称>/main.e` 编写入口，并在
[test/CMakeLists.txt](../../test/CMakeLists.txt) 中添加 `add_elite_unit_suite(<名称> 0)`。
