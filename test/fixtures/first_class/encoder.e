func wireType(E: Type) -> Type { return Int64; }
func encoder(E: Type) -> Fn(E, wireType(E)) {
    let U = wireType(E);
    return (x: E) => cast(U, x);
}
let T = wireType(Int);
let encode = encoder(Int);
func wrap(s: Syntax) -> Syntax { return quote { encode($(s)) }; }
func main() -> T {
    let body = wrap(quote { 300 });
    return $(body);
}
