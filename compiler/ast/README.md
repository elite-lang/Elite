# 自举编译器的 AST

`import compiler.ast;` 让 Elite 程序在运行时构造和改写树。与编译期的 [compiler.model](../../library/compiler/README.md) 分工不同，本模块无需取得宿主的 `Syntax` 对象。可手工提供节点和字段，也可用 [Implode.e](../implode/Implode.e) 将唯一解析结果转换为内建节点。驱动的 `--ast` 入口保留原始字节区间，并使用 [Bindings.e](../implode/Bindings.e) 应用 Elite 运算符和字面量绑定。

## 构造与查询

```elite
import compiler.ast;
import std.io;

func main() -> Int {
    let tree = astTree();
    let fields = makeAstValues();
    fields.push(astText("name", "x"));
    let result = astMake(tree, "Identifier", AstSpan(1, 0, 1), fields);
    if (result.id == 0) { eprintln(result.error); return 1; }
    println(astPrint(tree, result.id));
    return 0;
}
```

输出为 `Elite.Identifier(name="x")`。构造时使用不带 `Elite.` 的节点名。按 Schema 声明顺序提交字段，缺省的可选字段和空列表不提交，同一列表的值连续提交。字段构造器有 `astText`、`astInteger`、`astChild` 和 `astReference`。例如 `SymbolRef` 的引用域为 `Elite.Symbol`。

- `AstSpan(file, begin, end)` 使用非负文件编号和左闭右开字节区间。调用方负责文件归属和文件长度检查。
- `astMake` 校验成功后将字段复制到树中，可清空并复用输入向量。子节点必须已存在。节点 ID 从 1 开始，仅在本树内有效。不同树的同号节点无法自动区分。调用方不要直接修改树的底层向量。
- `astNode` 读取节点，`astGet(tree, id, field, occurrence)` 按字段名查询，出现序号从 0 开始。`astAt(tree, id, index)` 按展开后的字段值下标查询。缺失时返回空的 `kind` 或 `tag`。
- `astWalk` 按先序遍历每次出现的子节点，回调返回 false 即停止。符号引用和改写历史不参与遍历。
- `astReplace` 接收由 `makeAstIds()` 构建的下标路径和同名字段值。例如 `f(f, f)` 的路径 `[2, 0]` 选中最后一个实参的名字。仅复制变化路径上的节点及其字段，未改动的子树沿用原 ID。每个新节点的 `previous` 指向直接前身，保留原区间。整棵树的所有版本一起释放。
- `astPrint` 对照 C++ 的 `AST::print`。根无效或嵌套超过 512 条边时返回空串。遍历和改写使用显式栈，不受该打印限制。

## 同步与验证

[Schema.e](Schema.e) 由 [EliteNodes.def](../../src/AST/EliteNodes.def) 生成。字段后缀 `!`、`?`、`*`、`+` 分别表示一个、可选、任意数量、至少一个。修改定义后运行 `python3 tools/bootstrap_ast.py`。生成物随源码提交，编译和运行 AST 模块不需要 Python。

在启用 LLVM 23 与 llc 的 Linux 构建中运行 `ctest --test-dir build -R '^BootstrapAst' --output-on-failure`。查看[完整测试](../../test/fixtures/bootstrap/ast.e)和[自举计划](../../doc/design/bootstrap.md#bootstrap-ast)。
