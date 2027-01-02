// Build a container without a host-produced archive. Exercise binary payload
// offsets, canonical ordering, and rejection before replacing a valid file.
import compiler.elp.Package;
import std.process;

func main() -> Int {
    let path = argument(0).text;
    let records = makeElpRecords();
    let raw = new UInt8[4];
    raw[0] = UInt8(99);
    raw[1] = UInt8(65);
    raw[2] = UInt8(0);
    raw[3] = UInt8(255);
    let optional = ElpRecord("vendor/data", Int64(7), false, 1, 3);
    records.push(optional);
    records.push(ElpRecord("import/util.math", Int64(1), true, 0, 0));
    let result = writeElp(path, raw, records);
    records.push(optional);
    let duplicate = writeElp(path, raw, records);
    records.set(2, ElpRecord("bad", Int64(1), true, 3, 2));
    let invalid = writeElp(path, raw, records);
    delete[] raw;
    if (result != "" || duplicate == "" || invalid == "") { return 1; }
    return 0;
}
