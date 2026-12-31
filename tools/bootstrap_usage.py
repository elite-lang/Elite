"""Inventory the C++ surface of Elite's configured targets. Python 3.10+."""
import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
# Strip literals before counting, including embedded Elite test programs.
LITERAL = re.compile(r'''//[^\n]*|/\*.*?\*/|R"([^\s()]{0,16})\(.*?\)\1"|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\\n])*' ''', re.S | re.X)
INCLUDE = re.compile(r'^\s*#\s*include\s*"([^"]+)"', re.M)
SYMBOL = re.compile(r'\bstd::((?:(?:ranges|filesystem|views)::)?\w+)')
FEATURES = {
    "throw": r"\bthrow\b", "catch": r"\bcatch\s*\(",
    "dynamic_cast": r"\bdynamic_cast\s*<", "static_cast": r"\bstatic_cast\s*<",
    "template": r"\btemplate\s*<", "if constexpr": r"\bif\s+constexpr\b",
    "virtual": r"\bvirtual\b", "override": r"\boverride\b",
    "range-for": r"\bfor\s*\([^;()]*?\s*:(?!:)(?<!::)",
    "structured binding": r"\bauto\s*&&?\s*\[|\bauto\s*\[",
    "llvm::": r"\bllvm::", "#define": r"^\s*#\s*define\b",
}
GROUPS = ["前端", "Model", "后端", "运行库", "测试"]


# Maintain a disjoint partition so a new dependency remains visible on rescans.
FAMILIES = {
    "整数与边界": "int32_t int64_t uint8_t uint16_t uint32_t uint64_t size_t numeric_limits",
    "字符串与字符": "string string_view isalnum isalpha isdigit isspace",
    "数值转换与数学": "from_chars to_chars to_string errc min max isfinite ldexp trunc",
    "序列和视图": "vector deque span bitset",
    "映射和集合": "map multimap set unordered_map unordered_set",
    "可选值、联合与积类型": "optional variant monostate get get_if holds_alternative pair tuple tie",
    "生命周期与转移": "unique_ptr shared_ptr make_unique make_shared move forward exchange make_move_iterator",
    "回调与类型约束": "function enable_if is_base_of is_convertible remove_const_t",
    "失败与诊断": "invalid_argument logic_error runtime_error exception",
    "路径和目录": "filesystem filesystem::canonical filesystem::directory_iterator filesystem::is_directory "
                    "filesystem::is_regular_file filesystem::path",
    "输入输出与格式化": "cout cerr ifstream getline ios istreambuf_iterator istringstream ostringstream",
    "算法": "any_of equal erase erase_if find find_if is_sorted replace reverse sort upper_bound "
            "ranges::all_of ranges::any_of ranges::count ranges::count_if ranges::find ranges::min_element "
            "ranges::none_of ranges::reverse ranges::sort",
    "一次性初始化": "call_once once_flag",
    "包名校验": "regex regex_match",
}


def group(path):
    if path.startswith("test/"):
        return "测试"
    if path.startswith(("src/Model/", "include/Elite/Model/")):
        return "Model"
    if path.startswith(("src/JIT/", "src/CodeGen/", "include/Elite/JIT/", "include/Elite/CodeGen/")):
        return "后端"
    if path.startswith("runtime/") or path.endswith("/slots.cpp"):
        return "运行库"
    return "前端"


def sources(db, root):
    pending = []
    for row in json.loads(db.read_text()):
        p = (Path(row["directory"]) / row["file"]).resolve()
        if p.is_relative_to(ROOT) and p.relative_to(ROOT).parts[0] in {"src", "runtime", "library", "test"}:
            pending.append(p.relative_to(ROOT))
    files = {}
    while pending:
        path = pending.pop()
        if path in files:
            continue
        text = (root / path).read_text()
        files[path] = text
        for include in INCLUDE.findall(text):
            for base in (path.parent, Path("include"), Path("src"), Path("src/Parser"), Path("runtime/src")):
                child = (root / base / include).resolve()
                if child.is_relative_to(root) and child.is_file():
                    pending.append(child.relative_to(root))
                    break
    return files


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("database", type=Path)
    cli.add_argument("--source-root", type=Path, default=ROOT, help="alternate snapshot with the same target list")
    args = cli.parse_args()
    files = sources(args.database, args.source_root.resolve())
    if not files:
        cli.error("No project sources. Use the compilation database of this checkout.")
    stats = defaultdict(Counter)
    tokens = defaultdict(Counter)
    evidence = {}
    members = Counter()
    for path, raw in sorted(files.items()):
        g = group(path.as_posix())
        stats[g]["cpp" if path.suffix == ".cpp" else "headers"] += 1
        stats[g]["lines"] += len(raw.splitlines())
        code = LITERAL.sub(lambda m: "\n" * m[0].count("\n"), raw)
        if re.search(r"namespace\s+fs\s*=\s*std::filesystem", code):
            code = re.sub(r"\bfs::", "std::filesystem::", code)
        if g == "前端":
            members.update(re.findall(r"(?:\.|->)\s*([a-zA-Z_]\w*)\s*\(", code))
        for m in SYMBOL.finditer(code):
            key = "std::" + m[1]
            tokens[key][g] += 1
            evidence.setdefault((key, g), path)
        for key, pattern in FEATURES.items():
            hits = len(re.findall(pattern, code, re.M))
            if hits:
                tokens[key][g] += hits
                evidence.setdefault((key, g), path)

    print("# 自举依赖扫描明细\n")
    print("[范围、取舍与验收](bootstrap.md) · [生成脚本](../../tools/bootstrap_usage.py)\n")
    print("按文件归属计数，每个文件只计一次。物理行含空行和注释。\n")
    print("| 模块 | cpp | 头文件及 def | 物理行 | std 名称数 | std 出现次数 |")
    print("|---|---:|---:|---:|---:|---:|")
    for g in GROUPS + ["合计"]:
        groups = GROUPS if g == "合计" else [g]
        c = sum((stats[x] for x in groups), Counter())
        std = [sum(v[x] for x in groups) for k, v in tokens.items() if k.startswith("std::")]
        print(f"| {g} | {c['cpp']} | {c['headers']} | {c['lines']} | {sum(n > 0 for n in std)} | {sum(std)} |")

    print("\n## 前端需求分组\n")
    print("| 需求 | 名称数 | 出现次数 | 实际引用的 std 名称 |")
    print("|---|---:|---:|---|")
    remaining = {k[5:]: c["前端"] for k, c in tokens.items() if k.startswith("std::") and c["前端"]}
    for family, names in [*FAMILIES.items(), ("待归类", None)]:
        keys = sorted(remaining) if names is None else [k for k in names.split() if k in remaining]
        if keys:
            total = sum(remaining.pop(k) for k in keys)
            print(f"| {family} | {len(keys)} | {total} | " + "、".join(f"`{k}`" for k in keys) + " |")

    print("## 前端高频成员调用\n")
    print("按调用拼写计，含项目自己的方法，未解析接收者类型。不可与 std 名称相加。\n")
    print("| 成员 | 次数 |")
    print("|---|---:|")
    for name, n in members.most_common(30):
        print(f"| `{name}` | {n} |")

    for heading, keys in [("语言和外部依赖标记", FEATURES),
                          ("标准库名称", sorted((k for k in tokens if k.startswith("std::")),
                                               key=lambda k: (-tokens[k].total(), k)))]:
        print(f"\n## {heading}\n")
        print("| 名称 | " + " | ".join(GROUPS) + " | 总计 | 首个示例 |")
        print("|---|" + "---:|" * (len(GROUPS) + 1) + "---|")
        for k in keys:
            counts = tokens[k]
            path = next((evidence[k, g] for g in GROUPS if counts[g]), None)
            example = f"[{path.name}](../../{path})" if path else "—"
            print(f"| `{k}` | " + " | ".join(str(counts[g]) for g in GROUPS)
                  + f" | {counts.total()} | {example} |")


if __name__ == "__main__":
    main()
