import lib;
namespace other {
    func build(n: Int) -> Int { return n + 1; }
}
func main() -> Int {
    let tmp = 2;
    namespace {
        let tmp = @tools.next(tools.values.initial);
        @public let box: lib.tools.values.Box = tools.build(tmp);
    }
    if (tools.values.Flag.On == tools.values.Flag.Off) { return 0; }
    return other.build(box.n) + tmp - 1;
}
