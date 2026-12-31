# 用三个 ELP 构建可执行文件

两个示例的入口都只导入 `answer`。构建时，编译器从 ELP 的导入记录找到另外两个包。

- [共享依赖](diamond/main.e)中，[answer](diamond/answer.e) 和 [scale](diamond/scale.e) 都调用 [operations](diamond/operations.e) 的泛型函数 `combine`。程序输出 `result = 42`，退出码为 42。
- [跨库宏](macros/main.e)中，[answer](macros/answer.e) 的 `@calculate` 展开后调用私有函数 `finish`。[scale](macros/scale.e) 的 `makeBias` 在编译期调用 [base](macros/base.e) 的 `doubleSeed`，把两个偏移量算成 9 和 11。程序输出 `results = 41, 43`，退出码为 0。

## 手动构建

在 Linux 上启用 LLVM 和配套的 llc，从仓库根目录执行以下 Bash 命令。要运行共享依赖示例，把第一行改为 `example=diamond`。

```bash
example=macros
first=base
if [ "$example" = diamond ]; then first=operations; fi
src="examples/elp/$example"
work=$(mktemp -d)
mkdir -p "$work/app"
for lib in "$first" scale answer; do
    mkdir "$work/build-$lib"
    cp "$src/$lib.e" "$work/build-$lib/"
    build/bin/elite --lib "$work/build-$lib/$lib.e" -o "$work/$lib.elp"
done
cp "$src/main.e" "$work/app/"
build/bin/elite --inspect "$work/answer.elp"
build/bin/elite --build "$work/app/main.e" -o "$work/demo"
"$work/demo"
echo $?
```

每个库的源码都放在独立目录里。这样编译下一个库时，导入路径中只有前面生成的 ELP。输出的程序可以单独复制到兼容的 Linux 环境运行。

## 自动化测试

```sh
ctest --test-dir build -R '^ELP[.]link[.]' --output-on-failure
```

[测试脚本](../../test/LinkELP.cmake)检查包内记录、输出和退出码。有 llvm-nm 时还会检查 `combine` 只有一个定义，编译期函数没有进入最终程序。宏测试会在临时目录把 `seed * 2` 改成 `seed * 3`，只重新发布 `base.elp`，再构建同一个入口，预期输出变为 `results = 45, 48`。
