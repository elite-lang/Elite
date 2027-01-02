@comptime func makeKeep(S: Type, bits: Int) -> Function {
    func keep(x: T) -> T where T in S && bitWidth(T) >= bits {
        return x;
    }
    return keep;
}

let keepSmall = makeKeep(Integer, 8);
let keepWide = makeKeep(Integer, 32);

func main() -> Int {
    let bits = 100;
    let x: Int8 = 2;
    return keepWide(40) + Int(keepSmall(x));
}
