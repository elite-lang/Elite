"""Compare the Elite AST codec to the C++ registry, printer and binary writer."""
from pathlib import Path
import re
from struct import pack
from subprocess import run
from sys import argv
from tempfile import TemporaryDirectory

host, driver, reference = argv[1:]
here = Path(__file__).resolve().parent


def command(*args, code=0):
    result = run(args, capture_output=True, timeout=90)
    if result.returncode != code:
        raise AssertionError((args, result.returncode, result.stdout, result.stderr))
    if code == 1:
        assert not result.stdout and result.stderr
    return result.stdout


def blob(data):
    return pack("<I", len(data)) + data


def unit(tree):
    return b"ELP\x1a" + pack("<II", 2, 1) + blob(b"ast/test.e") + pack("<II", 1, 1) + blob(tree)


def field(name, tag, *values):
    return blob(name.encode()) + pack("<II", tag, len(values)) + b"".join(values)


def node(kind, *fields, begin=1, end=4):
    return (blob(("Elite." + kind).encode()) +
            pack("<QQIII", begin, end, 7, 9, len(fields)) + b"".join(fields))


def check_schema(root):
    # Build a minimal valid tree for each generated kind. The independent C++
    # registry must accept it and agree about every field, including empty slots.
    schema = (here.parent.parent / "compiler/ast/Schema.e").read_text()
    rules = dict(re.findall(r'kind == "(\w+)".*?return "([^"]+)"', schema))
    assert rules
    leaves = {"Syntax": "Identifier", "Expr": "Identifier", "TypeExpr": "NamedType",
              "Stmt": "Block", "Decl": "StructDecl"}

    def sample(kind):
        fields = []
        for name, target, count in re.findall(r'(\w+):(\w+)([!?+*])', rules[kind]):
            tag = {"Text": 0, "Integer": 1, "Reference": 3}.get(target, 2)
            values = []
            if count in "!+":
                if tag == 0:
                    values.append(blob(b"x"))
                elif tag == 1:
                    values.append(pack("<q", -7))
                elif tag == 3:
                    values.append(blob(b"Elite.Symbol") + pack("<Q", 17))
                else:
                    values.append(sample(leaves.get(target, target)))
            fields.append(field(name, tag, *values))
        return node(kind, *fields)

    source = root / "schema.elp"
    expected = root / "host.elp"
    actual = root / "elite.elp"
    for kind in rules:
        source.write_bytes(unit(sample(kind)))
        printed = command(reference, source, "test.e", expected)
        assert command(driver, "--elp-ast", source, "test.e") == printed, kind
        command(driver, "--repack-ast", source, actual)
        assert actual.read_bytes() == expected.read_bytes(), kind


def check_codec(root):
    source, actual, expected = [root / (s + ".elp") for s in ("source", "actual", "expected")]
    identifier = node("Identifier", field("name", 0, blob(b"x")))
    ty = node("NamedType", field("name", 0, blob(b"Int")))
    integer = node("IntLiteral", field("value", 1, pack("<q", -(2**63))),
                   begin=2**40, end=2**64 - 1)
    symbol = node("SymbolRef", field("symbol", 3, blob(b"Elite.Symbol") + pack("<Q", 2**64 - 1)))
    binary = node("StringLiteral", field("value", 0, blob(b"a\0b\\0\xff\n")))
    call = node("CallExpr", field("callee", 2, identifier),
                field("arguments", 2, integer, symbol, binary))
    old_param = node("Parameter", field("name", 2, identifier), field("type", 2, ty),
                     field("defaultValue", 2))
    old_enum = node("EnumDecl", field("name", 2, identifier), field("variants", 2, identifier))
    deep = ty
    for _ in range(256):
        deep = node("PointerType", field("base", 2, deep))
    for valid in (call, old_param, old_enum, deep, node("Program", field("statements", 2))):
        source.write_bytes(unit(valid))
        printed = command(reference, source, "test.e", expected)
        assert command(driver, "--elp-ast", source, "test.e") == printed
        command(driver, "--repack-ast", source, actual)
        assert actual.read_bytes() == expected.read_bytes()

    before = actual.read_bytes()
    for invalid in (call[:-1], call + b"x", node("Unknown"), node("NullLiteral", begin=8),
                    node("Identifier", field("name", 0)),
                    node("Identifier", field("wrong", 0, blob(b"x"))),
                    node("Identifier", field("name", 1, pack("<Q", 0))),
                    node("Identifier", field("name", 0, blob(b"x"), blob(b"y"))),
                    node("PointerType", field("base", 2, identifier)),
                    node("PointerType", field("base", 2, deep)),
                    node("SymbolRef", field("symbol", 3, blob(b"other") + pack("<Q", 0))),
                    node("Program", blob(b"statements") + pack("<II", 2, 1000001))):
        source.write_bytes(unit(invalid))
        command(reference, source, "test.e", expected, code=1)
        command(driver, "--elp-ast", source, "test.e", code=1)
        command(driver, "--repack-ast", source, actual, code=1)
        assert actual.read_bytes() == before


def check_programs(root):
    # A fresh Elite tree has no source or IR fallback in the consumer.
    package = root / "sample.elp"
    command(host, "--run", here.parent / "fixtures/bootstrap/ElpAstWriter.e", "--", package)
    main = root / "main.e"
    main.write_text("import sample; func main() -> Int { return answer(); }")
    command(host, "--run", main, code=42)
    # Rebuild residual macro syntax and preserve the host's typed IR verbatim.
    source, mixed = root / "original.elp", root / "mixed.elp"
    command(host, "--lib", here.parent.parent / "test/fixtures/elp/mixed.e", "-o", source)
    printed = command(reference, source, "mixed.e", root / "syntax.elp")
    assert command(driver, "--elp-ast", source, "mixed.e") == printed
    command(driver, "--elp-ast", source, "missing.e", code=1)
    command(driver, "--repack-ast", source, mixed)
    assert mixed.read_bytes() == source.read_bytes()
    main.write_text("import mixed; func main() -> Int { return @twiceMacro(10) + compileValue(10) + plus(1); }")
    command(host, "--run", main, code=42)

    # Reinstantiate a published template after a full AST round trip.
    examples = here.parent.parent / "examples/stdlib"
    stack = root / "stack.elp"
    command(host, "--lib", examples / "stack.e", "-o", source)
    printed = command(reference, source, "stack.e", root / "syntax.elp")
    assert command(driver, "--elp-ast", source, "stack.e") == printed
    command(driver, "--repack-ast", source, stack)
    assert stack.read_bytes() == source.read_bytes()
    main.write_bytes((examples / "templates.e").read_bytes())
    command(host, "--run", main, code=42)


with TemporaryDirectory(prefix="ELP AST ") as temp:
    root = Path(temp)
    (root / ".elite-root").touch()
    check_schema(root)
    check_codec(root)
    check_programs(root)
