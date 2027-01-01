# 自举依赖扫描明细

[范围、取舍与验收](bootstrap.md) · [生成脚本](../../tools/bootstrap_usage.py)

以下为迁移前的历史扫描，已移除的实现链接到迁移前版本。按文件归属计数，每个文件只计一次。物理行含空行和注释。

| 模块 | cpp | 头文件及 def | 物理行 | std 名称数 | std 出现次数 |
|---|---:|---:|---:|---:|---:|
| 前端 | 19 | 29 | 8330 | 96 | 1619 |
| Model | 9 | 10 | 878 | 2 | 20 |
| 后端 | 4 | 3 | 1664 | 35 | 170 |
| 运行库 | 3 | 0 | 310 | 20 | 28 |
| 测试 | 14 | 3 | 3376 | 38 | 287 |
| 合计 | 49 | 45 | 14558 | 123 | 2124 |

## 前端需求分组

| 需求 | 名称数 | 出现次数 | 实际引用的 std 名称 |
|---|---:|---:|---|
| 整数与边界 | 8 | 72 | `int32_t`、`int64_t`、`uint8_t`、`uint16_t`、`uint32_t`、`uint64_t`、`size_t`、`numeric_limits` |
| 字符串与字符 | 6 | 375 | `string`、`string_view`、`isalnum`、`isalpha`、`isdigit`、`isspace` |
| 数值转换与数学 | 9 | 45 | `from_chars`、`to_chars`、`to_string`、`errc`、`min`、`max`、`isfinite`、`ldexp`、`trunc` |
| 序列和视图 | 4 | 144 | `vector`、`deque`、`span`、`bitset` |
| 映射和集合 | 5 | 107 | `map`、`multimap`、`set`、`unordered_map`、`unordered_set` |
| 可选值、联合与积类型 | 9 | 101 | `optional`、`variant`、`monostate`、`get`、`get_if`、`holds_alternative`、`pair`、`tuple`、`tie` |
| 生命周期与转移 | 8 | 265 | `unique_ptr`、`shared_ptr`、`make_unique`、`make_shared`、`move`、`forward`、`exchange`、`make_move_iterator` |
| 回调与类型约束 | 5 | 15 | `function`、`enable_if`、`is_base_of`、`is_convertible`、`remove_const_t` |
| 失败与诊断 | 4 | 391 | `invalid_argument`、`logic_error`、`runtime_error`、`exception` |
| 路径和目录 | 6 | 35 | `filesystem`、`filesystem::canonical`、`filesystem::directory_iterator`、`filesystem::is_directory`、`filesystem::is_regular_file`、`filesystem::path` |
| 输入输出与格式化 | 8 | 22 | `cout`、`cerr`、`ifstream`、`getline`、`ios`、`istreambuf_iterator`、`istringstream`、`ostringstream` |
| 算法 | 20 | 43 | `any_of`、`equal`、`erase`、`erase_if`、`find`、`find_if`、`is_sorted`、`replace`、`reverse`、`sort`、`upper_bound`、`ranges::all_of`、`ranges::any_of`、`ranges::count`、`ranges::count_if`、`ranges::find`、`ranges::min_element`、`ranges::none_of`、`ranges::reverse`、`ranges::sort` |
| 一次性初始化 | 2 | 2 | `call_once`、`once_flag` |
| 包名校验 | 2 | 2 | `regex`、`regex_match` |
## 前端高频成员调用

按调用拼写计，含项目自己的方法，未解析接收者类型。不可与 std 名称相加。

| 成员 | 次数 |
|---|---:|
| `size` | 199 |
| `name` | 158 |
| `push_back` | 140 |
| `contains` | 124 |
| `empty` | 108 |
| `end` | 103 |
| `at` | 75 |
| `check` | 75 |
| `insert` | 67 |
| `value` | 64 |
| `front` | 61 |
| `type` | 54 |
| `emplace` | 51 |
| `begin` | 51 |
| `find` | 45 |
| `node` | 33 |
| `op` | 29 |
| `expression` | 29 |
| `source` | 25 |
| `body` | 24 |
| `integer` | 23 |
| `substr` | 21 |
| `result` | 20 |
| `object` | 20 |
| `load` | 19 |
| `parameters` | 17 |
| `statements` | 17 |
| `arguments` | 17 |
| `back` | 17 |
| `emplace_back` | 16 |

## 语言和外部依赖标记

| 名称 | 前端 | Model | 后端 | 运行库 | 测试 | 总计 | 首个示例 |
|---|---:|---:|---:|---:|---:|---:|---|
| `throw` | 389 | 2 | 16 | 0 | 13 | 420 | [Expand.cpp](https://github.com/elite-lang/Elite/blob/049e25e/library/oo/src/Expand.cpp) |
| `catch` | 9 | 0 | 1 | 0 | 7 | 17 | [Imploder.cpp](../../src/Parser/Imploder.cpp) |
| `dynamic_cast` | 194 | 0 | 102 | 0 | 233 | 529 | [Aggregates.cpp](../../src/IR/Aggregates.cpp) |
| `static_cast` | 37 | 0 | 2 | 1 | 3 | 43 | [Print.cpp](../../src/AST/Print.cpp) |
| `template` | 33 | 0 | 5 | 0 | 1 | 39 | [EliteNodes.h](../../src/AST/EliteNodes.h) |
| `if constexpr` | 0 | 0 | 8 | 0 | 0 | 8 | [JIT.h](../../include/Elite/JIT/JIT.h) |
| `virtual` | 1 | 32 | 0 | 0 | 0 | 33 | [IRContext.h](../../src/IR/IRContext.h) |
| `override` | 0 | 0 | 0 | 0 | 0 | 0 | — |
| `range-for` | 208 | 0 | 27 | 0 | 16 | 251 | [Expand.cpp](https://github.com/elite-lang/Elite/blob/049e25e/library/oo/src/Expand.cpp) |
| `structured binding` | 61 | 0 | 0 | 0 | 2 | 63 | [Expand.cpp](https://github.com/elite-lang/Elite/blob/049e25e/library/oo/src/Expand.cpp) |
| `llvm::` | 0 | 0 | 164 | 0 | 12 | 176 | [CodeGen.h](../../include/Elite/CodeGen/CodeGen.h) |
| `#define` | 22 | 9 | 0 | 0 | 0 | 31 | [EliteNodes.h](../../src/AST/EliteNodes.h) |

## 标准库名称

| 名称 | 前端 | Model | 后端 | 运行库 | 测试 | 总计 | 首个示例 |
|---|---:|---:|---:|---:|---:|---:|---|
| `std::string` | 341 | 17 | 35 | 5 | 172 | 570 | [Expand.cpp](https://github.com/elite-lang/Elite/blob/049e25e/library/oo/src/Expand.cpp) |
| `std::invalid_argument` | 379 | 0 | 11 | 0 | 5 | 395 | [Expand.cpp](https://github.com/elite-lang/Elite/blob/049e25e/library/oo/src/Expand.cpp) |
| `std::move` | 229 | 0 | 21 | 3 | 4 | 257 | [Expand.cpp](https://github.com/elite-lang/Elite/blob/049e25e/library/oo/src/Expand.cpp) |
| `std::vector` | 135 | 0 | 13 | 1 | 13 | 162 | [Expand.cpp](https://github.com/elite-lang/Elite/blob/049e25e/library/oo/src/Expand.cpp) |
| `std::map` | 63 | 0 | 0 | 0 | 4 | 67 | [Expand.cpp](https://github.com/elite-lang/Elite/blob/049e25e/library/oo/src/Expand.cpp) |
| `std::string_view` | 28 | 0 | 8 | 0 | 14 | 50 | [Imploder.cpp](../../src/Parser/Imploder.cpp) |
| `std::set` | 38 | 0 | 4 | 0 | 2 | 44 | [Expand.cpp](https://github.com/elite-lang/Elite/blob/049e25e/library/oo/src/Expand.cpp) |
| `std::to_string` | 26 | 0 | 3 | 1 | 10 | 40 | [Print.cpp](../../src/AST/Print.cpp) |
| `std::uint64_t` | 28 | 0 | 6 | 0 | 2 | 36 | [Node.h](../../src/AST/Node.h) |
| `std::get_if` | 32 | 0 | 0 | 0 | 0 | 32 | [Comptime.cpp](../../src/Translater/Comptime.cpp) |
| `std::int64_t` | 22 | 0 | 0 | 1 | 2 | 25 | [EliteNodes.def](../../src/AST/EliteNodes.def) |
| `std::get` | 24 | 0 | 0 | 0 | 0 | 24 | [Comptime.cpp](../../src/Translater/Comptime.cpp) |
| `std::filesystem::path` | 17 | 0 | 0 | 0 | 6 | 23 | [EliteGrammar.h](../../src/Parser/EliteGrammar.h) |
| `std::optional` | 19 | 0 | 0 | 0 | 2 | 21 | [Linear.h](../../src/IR/Linear.h) |
| `std::runtime_error` | 6 | 0 | 4 | 0 | 10 | 20 | [Sdf.cpp](../../src/Parser/Sdf.cpp) |
| `std::shared_ptr` | 18 | 0 | 0 | 0 | 0 | 18 | [Node.h](../../src/AST/Node.h) |
| `std::size_t` | 13 | 0 | 2 | 0 | 1 | 16 | [Node.h](../../src/AST/Node.h) |
| `std::span` | 7 | 0 | 9 | 0 | 0 | 16 | [Imploder.cpp](../../src/Parser/Imploder.cpp) |
| `std::unique_ptr` | 3 | 0 | 11 | 0 | 1 | 15 | [IRContext.h](../../src/IR/IRContext.h) |
| `std::function` | 11 | 0 | 0 | 0 | 0 | 11 | [Comptime.h](../../src/Translater/Comptime.h) |
| `std::unordered_map` | 2 | 0 | 8 | 1 | 0 | 11 | [Registry.h](../../src/AST/Registry.h) |
| `std::holds_alternative` | 10 | 0 | 0 | 0 | 0 | 10 | [Comptime.cpp](../../src/Translater/Comptime.cpp) |
| `std::cerr` | 3 | 0 | 2 | 0 | 3 | 8 | [main.cpp](../../src/main.cpp) |
| `std::cout` | 3 | 0 | 0 | 0 | 5 | 8 | [main.cpp](../../src/main.cpp) |
| `std::pair` | 8 | 0 | 0 | 0 | 0 | 8 | [Sdf.cpp](../../src/Parser/Sdf.cpp) |
| `std::ranges::any_of` | 8 | 0 | 0 | 0 | 0 | 8 | [Sdf.cpp](../../src/Parser/Sdf.cpp) |
| `std::exception` | 2 | 3 | 1 | 0 | 1 | 7 | [SourcePackages.cpp](../../src/Translater/SourcePackages.cpp) |
| `std::ifstream` | 3 | 0 | 1 | 0 | 3 | 7 | [Sdf.cpp](../../src/Parser/Sdf.cpp) |
| `std::logic_error` | 4 | 0 | 1 | 0 | 2 | 7 | [Schema.cpp](../../src/AST/Schema.cpp) |
| `std::make_shared` | 7 | 0 | 0 | 0 | 0 | 7 | [Schema.cpp](../../src/AST/Schema.cpp) |
| `std::make_unique` | 2 | 0 | 5 | 0 | 0 | 7 | [IRContext.h](../../src/IR/IRContext.h) |
| `std::errc` | 6 | 0 | 0 | 0 | 0 | 6 | [Imploder.cpp](../../src/Parser/Imploder.cpp) |
| `std::filesystem::canonical` | 6 | 0 | 0 | 0 | 0 | 6 | [SyntaxImports.cpp](../../src/Parser/SyntaxImports.cpp) |
| `std::getline` | 3 | 0 | 0 | 0 | 3 | 6 | [Sdf.cpp](../../src/Parser/Sdf.cpp) |
| `std::ios` | 3 | 0 | 1 | 0 | 2 | 6 | [Sdf.cpp](../../src/Parser/Sdf.cpp) |
| `std::istringstream` | 4 | 0 | 0 | 0 | 2 | 6 | [Sdf.cpp](../../src/Parser/Sdf.cpp) |
| `std::ranges::find` | 6 | 0 | 0 | 0 | 0 | 6 | [Imploder.cpp](../../src/Parser/Imploder.cpp) |
| `std::find` | 4 | 0 | 1 | 0 | 0 | 5 | [Schema.cpp](../../src/AST/Schema.cpp) |
| `std::from_chars` | 5 | 0 | 0 | 0 | 0 | 5 | [Imploder.cpp](../../src/Parser/Imploder.cpp) |
| `std::is_same_v` | 0 | 0 | 4 | 0 | 1 | 5 | [JIT.h](../../include/Elite/JIT/JIT.h) |
| `std::unordered_set` | 3 | 0 | 1 | 1 | 0 | 5 | [Registry.h](../../src/AST/Registry.h) |
| `std::FILE` | 0 | 0 | 2 | 2 | 0 | 4 | [JIT.cpp](../../src/JIT/JIT.cpp) |
| `std::filesystem` | 3 | 0 | 0 | 0 | 1 | 4 | [SyntaxImports.cpp](../../src/Parser/SyntaxImports.cpp) |
| `std::filesystem::is_directory` | 4 | 0 | 0 | 0 | 0 | 4 | [SourcePackages.cpp](../../src/Translater/SourcePackages.cpp) |
| `std::filesystem::is_regular_file` | 4 | 0 | 0 | 0 | 0 | 4 | [SyntaxImports.cpp](../../src/Parser/SyntaxImports.cpp) |
| `std::int32_t` | 1 | 0 | 1 | 1 | 1 | 4 | [Reflection.cpp](../../src/IR/Reflection.cpp) |
| `std::istreambuf_iterator` | 2 | 0 | 1 | 0 | 1 | 4 | [SyntaxImports.cpp](../../src/Parser/SyntaxImports.cpp) |
| `std::make_move_iterator` | 4 | 0 | 0 | 0 | 0 | 4 | [Imploder.cpp](../../src/Parser/Imploder.cpp) |
| `std::max` | 2 | 0 | 2 | 0 | 0 | 4 | [Reflection.cpp](../../src/IR/Reflection.cpp) |
| `std::numeric_limits` | 2 | 0 | 1 | 1 | 0 | 4 | [Aggregates.cpp](../../src/IR/Aggregates.cpp) |
| `std::ostringstream` | 1 | 0 | 2 | 0 | 0 | 3 | [Sdf.cpp](../../src/Parser/Sdf.cpp) |
| `std::ranges::none_of` | 3 | 0 | 0 | 0 | 0 | 3 | [Sglr.cpp](../../src/Parser/Sglr.cpp) |
| `std::tuple` | 3 | 0 | 0 | 0 | 0 | 3 | [Sglr.cpp](../../src/Parser/Sglr.cpp) |
| `std::uint32_t` | 3 | 0 | 0 | 0 | 0 | 3 | [Expr.h](../../src/IR/Expr.h) |
| `std::variant` | 3 | 0 | 0 | 0 | 0 | 3 | [Comptime.cpp](../../src/Translater/Comptime.cpp) |
| `std::ws` | 0 | 0 | 0 | 0 | 3 | 3 | [Golden.cpp](../../test/Golden.cpp) |
| `std::any_of` | 2 | 0 | 0 | 0 | 0 | 2 | [IRTranslate.cpp](../../src/Translater/IRTranslate.cpp) |
| `std::equal` | 2 | 0 | 0 | 0 | 0 | 2 | [Sglr.cpp](../../src/Parser/Sglr.cpp) |
| `std::erase_if` | 2 | 0 | 0 | 0 | 0 | 2 | [Expand.cpp](https://github.com/elite-lang/Elite/blob/049e25e/library/oo/src/Expand.cpp) |
| `std::filesystem::remove_all` | 0 | 0 | 0 | 0 | 2 | 2 | [GoldenCommand.cpp](../../test/GoldenCommand.cpp) |
| `std::find_if` | 1 | 0 | 0 | 0 | 1 | 2 | [IRTranslate.cpp](../../src/Translater/IRTranslate.cpp) |
| `std::is_convertible` | 1 | 0 | 0 | 0 | 1 | 2 | [IRContext.h](../../src/IR/IRContext.h) |
| `std::is_integral_v` | 0 | 0 | 2 | 0 | 0 | 2 | [JIT.h](../../include/Elite/JIT/JIT.h) |
| `std::isalnum` | 2 | 0 | 0 | 0 | 0 | 2 | [Sdf.cpp](../../src/Parser/Sdf.cpp) |
| `std::isfinite` | 2 | 0 | 0 | 0 | 0 | 2 | [Comptime.cpp](../../src/Translater/Comptime.cpp) |
| `std::isspace` | 2 | 0 | 0 | 0 | 0 | 2 | [Sdf.cpp](../../src/Parser/Sdf.cpp) |
| `std::min` | 1 | 0 | 1 | 0 | 0 | 2 | [Sglr.cpp](../../src/Parser/Sglr.cpp) |
| `std::ranges::all_of` | 2 | 0 | 0 | 0 | 0 | 2 | [Sglr.cpp](../../src/Parser/Sglr.cpp) |
| `std::replace` | 2 | 0 | 0 | 0 | 0 | 2 | [SyntaxImports.cpp](../../src/Parser/SyntaxImports.cpp) |
| `std::reverse` | 2 | 0 | 0 | 0 | 0 | 2 | [IRTranslate.cpp](../../src/Translater/IRTranslate.cpp) |
| `std::strlen` | 0 | 0 | 0 | 2 | 0 | 2 | [strings.cpp](../../runtime/src/strings.cpp) |
| `std::uint8_t` | 2 | 0 | 0 | 0 | 0 | 2 | [Reflection.cpp](../../src/IR/Reflection.cpp) |
| `std::uintptr_t` | 0 | 0 | 2 | 0 | 0 | 2 | [JIT.h](../../include/Elite/JIT/JIT.h) |
| `std::abort` | 0 | 0 | 0 | 1 | 0 | 1 | [strings.cpp](../../runtime/src/strings.cpp) |
| `std::atomic` | 0 | 0 | 0 | 1 | 0 | 1 | [slots.cpp](https://github.com/elite-lang/Elite/blob/049e25e/library/oo/src/slots.cpp) |
| `std::bitset` | 1 | 0 | 0 | 0 | 0 | 1 | [Table.h](../../src/Parser/Table.h) |
| `std::call_once` | 1 | 0 | 0 | 0 | 0 | 1 | [Recovery.cpp](../../src/Parser/Recovery.cpp) |
| `std::deque` | 1 | 0 | 0 | 0 | 0 | 1 | [Sglr.cpp](../../src/Parser/Sglr.cpp) |
| `std::enable_if` | 1 | 0 | 0 | 0 | 0 | 1 | [IRContext.h](../../src/IR/IRContext.h) |
| `std::erase` | 1 | 0 | 0 | 0 | 0 | 1 | [IRTranslate.cpp](../../src/Translater/IRTranslate.cpp) |
| `std::error_code` | 0 | 0 | 0 | 0 | 1 | 1 | [GoldenCommand.cpp](../../test/GoldenCommand.cpp) |
| `std::exchange` | 1 | 0 | 0 | 0 | 0 | 1 | [IRBuilder.h](../../src/IR/IRBuilder.h) |
| `std::ferror` | 0 | 0 | 0 | 1 | 0 | 1 | [strings.cpp](../../runtime/src/strings.cpp) |
| `std::fflush` | 0 | 0 | 0 | 1 | 0 | 1 | [strings.cpp](../../runtime/src/strings.cpp) |
| `std::fgetc` | 0 | 0 | 0 | 1 | 0 | 1 | [strings.cpp](../../runtime/src/strings.cpp) |
| `std::filesystem::createUniqueDirectory` | 0 | 0 | 0 | 0 | 1 | 1 | [GoldenCommand.cpp](../../test/GoldenCommand.cpp) |
| `std::filesystem::directory_iterator` | 1 | 0 | 0 | 0 | 0 | 1 | [SourcePackages.cpp](../../src/Translater/SourcePackages.cpp) |
| `std::forward` | 1 | 0 | 0 | 0 | 0 | 1 | [IRContext.h](../../src/IR/IRContext.h) |
| `std::fputc` | 0 | 0 | 0 | 1 | 0 | 1 | [strings.cpp](../../runtime/src/strings.cpp) |
| `std::fputs` | 0 | 0 | 0 | 1 | 0 | 1 | [strings.cpp](../../runtime/src/strings.cpp) |
| `std::initializer_list` | 0 | 0 | 1 | 0 | 0 | 1 | [CFunction.h](../../include/Elite/CodeGen/CFunction.h) |
| `std::is_base_of` | 1 | 0 | 0 | 0 | 0 | 1 | [IRContext.h](../../src/IR/IRContext.h) |
| `std::is_pointer_v` | 0 | 0 | 1 | 0 | 0 | 1 | [JIT.h](../../include/Elite/JIT/JIT.h) |
| `std::is_sorted` | 1 | 0 | 0 | 0 | 0 | 1 | [IRTranslate.cpp](../../src/Translater/IRTranslate.cpp) |
| `std::is_void_v` | 0 | 0 | 1 | 0 | 0 | 1 | [JIT.h](../../include/Elite/JIT/JIT.h) |
| `std::isalpha` | 1 | 0 | 0 | 0 | 0 | 1 | [SyntaxImports.cpp](../../src/Parser/SyntaxImports.cpp) |
| `std::isdigit` | 1 | 0 | 0 | 0 | 0 | 1 | [SyntaxImports.cpp](../../src/Parser/SyntaxImports.cpp) |
| `std::istream` | 0 | 0 | 0 | 0 | 1 | 1 | [Golden.cpp](../../test/Golden.cpp) |
| `std::ldexp` | 1 | 0 | 0 | 0 | 0 | 1 | [Comptime.cpp](../../src/Translater/Comptime.cpp) |
| `std::lock_guard` | 0 | 0 | 0 | 1 | 0 | 1 | [strings.cpp](../../runtime/src/strings.cpp) |
| `std::monostate` | 1 | 0 | 0 | 0 | 0 | 1 | [Comptime.cpp](../../src/Translater/Comptime.cpp) |
| `std::multimap` | 1 | 0 | 0 | 0 | 0 | 1 | [Ownership.cpp](../../src/Translater/Ownership.cpp) |
| `std::mutex` | 0 | 0 | 0 | 1 | 0 | 1 | [strings.cpp](../../runtime/src/strings.cpp) |
| `std::next` | 0 | 0 | 1 | 0 | 0 | 1 | [CodeGen.cpp](../../src/CodeGen/CodeGen.cpp) |
| `std::nullopt` | 0 | 0 | 0 | 0 | 1 | 1 | [GoldenCommand.cpp](../../test/GoldenCommand.cpp) |
| `std::ofstream` | 0 | 0 | 0 | 0 | 1 | 1 | [GoldenCommand.cpp](../../test/GoldenCommand.cpp) |
| `std::once_flag` | 1 | 0 | 0 | 0 | 0 | 1 | [Table.h](../../src/Parser/Table.h) |
| `std::quoted` | 0 | 0 | 0 | 0 | 1 | 1 | [GoldenCommand.cpp](../../test/GoldenCommand.cpp) |
| `std::ranges::count` | 1 | 0 | 0 | 0 | 0 | 1 | [Imploder.cpp](../../src/Parser/Imploder.cpp) |
| `std::ranges::count_if` | 1 | 0 | 0 | 0 | 0 | 1 | [Sglr.cpp](../../src/Parser/Sglr.cpp) |
| `std::ranges::min_element` | 1 | 0 | 0 | 0 | 0 | 1 | [Sglr.cpp](../../src/Parser/Sglr.cpp) |
| `std::ranges::reverse` | 1 | 0 | 0 | 0 | 0 | 1 | [Sglr.cpp](../../src/Parser/Sglr.cpp) |
| `std::ranges::sort` | 1 | 0 | 0 | 0 | 0 | 1 | [Imploder.cpp](../../src/Parser/Imploder.cpp) |
| `std::regex` | 1 | 0 | 0 | 0 | 0 | 1 | [SourcePackages.cpp](../../src/Translater/SourcePackages.cpp) |
| `std::regex_match` | 1 | 0 | 0 | 0 | 0 | 1 | [SourcePackages.cpp](../../src/Translater/SourcePackages.cpp) |
| `std::remove_const_t` | 1 | 0 | 0 | 0 | 0 | 1 | [IRTranslate.cpp](../../src/Translater/IRTranslate.cpp) |
| `std::sort` | 1 | 0 | 0 | 0 | 0 | 1 | [SourcePackages.cpp](../../src/Translater/SourcePackages.cpp) |
| `std::system_error` | 0 | 0 | 0 | 0 | 1 | 1 | [GoldenCommand.cpp](../../test/GoldenCommand.cpp) |
| `std::tie` | 1 | 0 | 0 | 0 | 0 | 1 | [IRTranslate.cpp](../../src/Translater/IRTranslate.cpp) |
| `std::to_chars` | 1 | 0 | 0 | 0 | 0 | 1 | [IRTranslate.cpp](../../src/Translater/IRTranslate.cpp) |
| `std::trunc` | 1 | 0 | 0 | 0 | 0 | 1 | [Comptime.cpp](../../src/Translater/Comptime.cpp) |
| `std::uint16_t` | 1 | 0 | 0 | 0 | 0 | 1 | [Reflection.cpp](../../src/IR/Reflection.cpp) |
| `std::upper_bound` | 1 | 0 | 0 | 0 | 0 | 1 | [Imploder.cpp](../../src/Parser/Imploder.cpp) |
