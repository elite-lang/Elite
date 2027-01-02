# Declaration binding is eager, but evaluation must skip unreachable rules.
file(MAKE_DIRECTORY "${work}/widths")
file(WRITE "${work}/widths/rules.e" [=[
@comptime func Word(family:Int, bits:Int, name:String)->Bool{return family<2 && bits==32;}
@comptime func Field(T: Type, key: String, expected: Type) -> Bool { return hasField(T, key, expected); }
@comptime func FirstInt(T: Type) -> Bool {
    if (typeArgumentCount(T) == 0) { return false; }
    return sameType(typeArgument(T, 0), Int);
}
@comptime func BadIndex(T: Type) -> Bool { return sameType(typeArgument(T, 2), Int); }
]=])
file(MAKE_DIRECTORY "${work}/logic")
file(WRITE "${work}/logic/rules.e" [=[
@comptime func keep(rule: Constraint) -> Constraint { return rule; }
@comptime func Either(T: Type, a: Constraint, b: Constraint) -> Bool {
    let first: Constraint = keep(a);
    if (first(T)) { return true; }
    return b(T);
}
@comptime func None(T: Type, rules: Constraint[]) -> Bool {
    let saved: Constraint[] = rules;
    for (item in saved) {
        if (item(T)) { return false; }
    }
    return true;
}
@comptime func FieldWhere(T: Type, key: String, rule: Constraint) -> Bool {
    if (!hasField(T, key)) { return false; }
    return rule(fields(T)[0].type);
}
]=])
compare("${use} import widths; struct Data { let x: Int; let y: Bool; }
    func g(T: Type(Not(AllOf(Integer, widths.BadIndex))), v: T) -> Int { return 42; }
    func f() -> Int { return g(Data(1, true)); }" ok)
compare("${use} import widths; struct Data { let x: Int; let y: Bool; }
    func g(T: Type(AnyOf(Member(x), widths.BadIndex)), v: T) -> Int { return 42; }
    func f() -> Int { return g(Data(1, true)); }" ok)
compare("${use} import widths; struct Data { let x: Int; let y: Bool; }
    func g(T: Type(Not(widths.BadIndex)), v: T) -> Int { return 42; }
    func f() -> Int { return g(Data(1, true)); }" "Type argument index out of bounds"
    "Type argument index out of bounds" "widths/rules[.]e")
compare("${use} import widths; struct Pair(A: Type, B: Type) { let x: A; let y: B; }
    func first(T: Type(widths.FirstInt), p: T) -> Int { return p.x; }
    func test() -> Int { return first(Pair(Int, Bool)(42, true)); }" ok)
compare("${use} import widths; struct Pair(A: Type, B: Type) { let x: A; let y: B; }
    func first(T: Type(widths.FirstInt), p: T) -> Int { return p.x; }
    func test() -> Int { return first(Pair(Bool, Int)(true, 42)); }" "No matching overload")
compare("${use} import widths; struct Pair(A: Type, B: Type) { let x: A; let y: B; }
    func first(T: Type(widths.FirstInt), p: T) -> Int { return p.x; }
    func bad(T: Type(widths.BadIndex), p: T) -> Int { return 0; }
    func test() -> Int { return bad(Pair(Int, Bool)(42, true)); }" "Type argument index out of bounds"
    "Type argument index out of bounds" "widths/rules[.]e")
compare("${use} import widths; import logic; struct Data { let x: Int; let y: Bool; }
    func g(T: Type(logic.Either(widths.Field(x, Int), widths.BadIndex)), v: T) -> T { return v; }
    func f() -> Data { return g(Data(1, true)); }" ok)
compare("${use} import widths; import logic; struct Data { let x: Int; let y: Bool; }
    func g(T: Type(logic.None(Integer, Floating, Member(x))), v: T) -> T { return v; }
    func f() -> Bool { return g(true); }" ok)
compare("${use} import widths; import logic; struct Data { let x: Int; let y: Bool; }
    func g(T: Type(logic.FieldWhere(x, AllOf(widths.Word, Signed))), v: T) -> T { return v; }
    func f() -> Data { return g(Data(1, true)); }" ok)
compare("${use} import widths; import logic; struct Data { let x: Int; let y: Bool; }
    func g(T: Type(logic.None(Integer, Member(x), widths.BadIndex)), v: T) -> T { return v; }
    func f() -> Data { return g(Data(1, true)); }" "No matching overload")
compare("${use} import widths; import logic; struct Data { let x: Int; let y: Bool; }
    func g(T: Type(logic.Either(Integer, Signed), logic.Either(Floating, Unsigned)), v: T) -> T { return v; }
    func f() -> Int { return g(1); }" "No matching overload")
compare("${use}
    func id(T: Type, x: T) -> T { return x; }
    func test() -> Int { return eval(id(42)); }" ok)
compare("${use}
    func id(T: Type, x: T) -> T { if (T == Int) { return x + 1; } return x; }
    func main() -> Int { return id(20) + id(Int, 20); }" ok)
compare("func only(T: Type(Integer), x: T) -> T { return x; }
    func f() -> Bool { return only(Bool, true); }" "Unsatisfied constraint")
compare("${use} func id(T:Type,x:T)->T{return x;}
    func f(x:Int)->Int{return eval(id(x));}" "cannot access runtime storage")
compare("${use} func f()->Int{return eval(1/0);}" "division by zero")
compare("${use} func f()->Int{return eval(42+1);}" ok)
compare("${use} func id(T:Type,x:T)->T{return x;}
    func f()->Int{return id(Int,true);}" "Generic argument type mismatch")
compare("${use} func id(T:Type,x:T)->T{if(T==Int){return x+1;}return x;}
    func f()->Bool{return id(Bool,true);}" ok)

# A named specialization carries the same type arguments and substituted fields.
compare("${use} import widths; struct Box(T: Type) { let x: T; } specialize I = Box(Int);
    func g(T: Type(widths.FirstInt, widths.Field(x, Int)), v: T) -> Int { return 42; }
    func f() -> Int { return g(I(1)); }" ok)
