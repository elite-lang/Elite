@comptime func restrictTo(S: Type, allowed: Type) -> Type { return S & allowed; }
let SmallInteger = restrictTo(Integer, Int8 | Int16);
func pick(x: T) -> Int where T in SmallInteger { return 40; }
func pick(x: T) -> Int where T in Any { return 2; }
func main() -> Int {
    let a: Int8 = 1;
    if (isEmptyType(Integer & Floating) && isSubsetType(SmallInteger, Integer) &&
        !isSubsetType(Integer, SmallInteger) && !isEmptyType(~Numeric)) {
        return pick(a) + pick(true);
    }
    return 1;
}
