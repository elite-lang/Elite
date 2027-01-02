"""Cross-check the bootstrap container and dependency reader against Stage 0."""
from pathlib import Path
from struct import pack
from subprocess import run
from sys import argv
from tempfile import TemporaryDirectory

host, driver = argv[1:]
examples = Path(__file__).resolve().parents[2] / "examples/elp"


def command(*args, code=0):
    result = run(args, capture_output=True, timeout=30)
    if result.returncode != code:
        raise AssertionError((args, result.returncode, result.stdout, result.stderr))
    if code == 1:
        assert not result.stdout and result.stderr, args
        return result.stderr
    return result.stdout


def record(key, payload=b"", version=1, flags=1):
    return pack("<I", len(key)) + key + pack("<III", version, flags, len(payload)) + payload


def archive(*records, version=2):
    return b"ELP\x1a" + pack("<II", version, len(records)) + b"".join(records)


def roundtrip(path, output):
    listing = command(host, "--inspect", path)
    assert command(driver, "--inspect", path) == listing
    command(driver, "--repack", path, output)
    assert command(host, "--inspect", output) == listing.replace(b"ELP v1\n", b"ELP v2\n", 1)


def check_program(root, example, first, expected, code):
    src = examples / example
    producer, app = root / "producer", root / "app"
    producer.mkdir()
    app.mkdir()
    for name in (first, "scale", "answer"):
        # Only archives are visible for earlier dependencies.
        source = producer / ("build-" + name) / (name + ".e")
        source.parent.mkdir()
        source.write_bytes((src / source.name).read_bytes())
        package = producer / (name + ".elp")
        command(host, "--lib", source, "-o", package)
        output = app / package.name
        roundtrip(package, output)
        assert package.read_bytes() == output.read_bytes()
    main = app / "main.e"
    main.write_bytes((src / "main.e").read_bytes())
    order = command(driver, "--deps", main).decode().splitlines()
    assert order == [f"app/{name}.elp/{name}.e" for name in (first, "scale", "answer")] + ["app/main.e"], order
    command(host, "--build", main, "-o", root / "program")
    assert command(root / "program", code=code) == expected


def check_writer(root):
    path = root / "independent.elp"
    command(host, "--run", Path(__file__).parent.parent / "fixtures/bootstrap/ElpWriter.e", "--", path)
    assert path.read_bytes() == archive(record(b"import/util.math"),
                                        record(b"vendor/data", b"A\0\xff", 7, 0))
    assert command(host, "--inspect", path) == command(driver, "--inspect", path)


def check_limits(root):
    path = root / "limits.elp"
    # Exercise both inclusive limits, unsigned record versions and byte ordering.
    rows = [record(f"key{i:05d}".encode(), version=0xffffffff, flags=0)
            for i in reversed(range(65535))]
    rows.append(record(b"A" * 1024, flags=0))
    path.write_bytes(archive(*rows))
    assert command(driver, "--inspect", path) == command(host, "--inspect", path)


def check_wire(root):
    path, output = root / "raw.elp", root / "copy.elp"
    optional = record(b"vendor/z", bytes(range(256)), 0xffffffff, 0)
    ast = record(b"ast/name.e", b"opaque")
    ir = record(b"ir/name.e", b"\0\xff")
    path.write_bytes(archive(optional, ir, ast, version=1))
    roundtrip(path, output)
    original = archive(ast, ir, optional)
    assert output.read_bytes() == original
    assert command(driver, "--deps", output) == b"copy.elp/name.e\n"
    stage = root / "copy.elp.tmp"
    stage.write_bytes(b"occupied")
    command(driver, "--repack", path, output, code=1)
    assert output.read_bytes() == original and stage.read_bytes() == b"occupied"
    stage.unlink()
    command(driver, "--repack", output, output)
    assert output.read_bytes() == original
    with path.open("wb") as stream:
        stream.truncate(134217729)
    command(driver, "--inspect", path, code=1)
    path.write_bytes(archive(record(b"unknown")))
    assert command(host, "--inspect", path) == command(driver, "--inspect", path)
    assert b"unsupported record" in command(driver, "--deps", path, code=1)
    for bad in [b"bad", archive(version=3), archive(ast, ast), archive(ir)[:-1],
                archive() + b"x", archive(record(b"a\0b")), archive(record(b"x" * 1025)),
                archive(record(b"bad", flags=2)), archive(pack("<I", 0xffffffff)),
                archive()[:8] + pack("<I", 65537)]:
        path.write_bytes(bad)
        command(host, "--inspect", path, code=1)
        command(driver, "--inspect", path, code=1)
        command(driver, "--repack", path, output, code=1)
        assert output.read_bytes() == original
    for key in (b"ir/../bad.e", b"import/../bad", b"import/bad.", b"import/a..b"):
        path.write_bytes(archive(ast, record(key, b"x")))
        command(driver, "--deps", path, code=1)
    path.write_bytes(archive(ir, ast, record(b"ast/alpha.e"), record(b"import/pkg.util")))
    (root / "pkg").mkdir()
    (root / "pkg/util.e").write_text("func value() -> Int { return 1; }")
    assert command(driver, "--deps", path) == b"pkg/util.e\nraw.elp/alpha.e\nraw.elp/name.e\n"
    path.write_bytes(archive(ast, record(b"import/missing")))
    assert b"not found: missing" in command(driver, "--deps", path, code=1)
    path.write_bytes(archive(ast, record(b"import/other")))
    (root / "other.elp").write_bytes(archive(ir, record(b"import/raw")))
    assert b"Import cycle:" in command(driver, "--deps", path, code=1)


with TemporaryDirectory(prefix="ELP bootstrap ") as temp:
    root = Path(temp)
    (root / ".elite-root").touch()
    check_writer(root)
    check_limits(root)
    check_wire(root)
    for name, first, expected, code in [("diamond", "operations", b"result = 42\n", 42),
                                        ("macros", "base", b"results = 41, 43\n", 0)]:
        project = root / name
        project.mkdir()
        (project / ".elite-root").touch()
        check_program(project, name, first, expected, code)
