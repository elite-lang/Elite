cmake_minimum_required(VERSION 3.20)
set(suite "bootstrap enum union")
include("${CMAKE_CURRENT_LIST_DIR}/SourceSSAChecks.cmake")

compare([=[
enum Code: Int8 { Error = -2, Retry, Ok = 41, Done, }
union Value { first: Int; second: Int; }
func read(c: Code) -> Int {
    return match c { Code.Error => 0, Code.Retry => Int(c), Code.Ok => 3, Code.Done => Int(c), };
}
func main() -> Int {
    let x: Value;
    x.first = read(Code.Done);
    let y = x;
    x.second = 0;
    return y.second;
}
]=] 42)

compare([=[
enum Kind: UInt8 { A = 200, B = 255 }
union Payload { let first: Int; let second: Int; }
struct Packet { let kind: Kind; let data: Payload; }
func read(p: Packet) -> Int {
    match p.kind {
        Kind.A => { return 0; },
        Kind.B => { return p.data.second; }
    }
}
func main() -> Int {
    if (isEnum(Kind) && isUnion(Payload) && !isStruct(Payload) && isStruct(Packet)) {
        return read(Packet(Kind.B, Payload(first: 42)));
    }
    return 0;
}
]=] 42)

compare([=[
enum Flag { Off, On = 42 }
union Word { flag: Flag; raw: Int; }
func main() -> Int {
    let v = Word(flag: Flag.On);
    if (v.flag == Flag.On) { return v.raw; }
    return 0;
}
]=] 42)


# Check aligned nested fields, same-word byte aliases, and complete row copies.
compare([=[
struct Flags { let left: Bool; let right: Bool; }
struct Row { let header: Flags; let n: Int; }
struct Wrapper { let first: Bool; let row: Row; }
union U { row: Wrapper; words: [Int; 3]; bytes: [UInt8; 12]; }
func main() -> Int {
    let x = U(row: Wrapper(true, Row(Flags(false, true), 40)));
    if (x.words[2] != 40 || Int(x.bytes[4]) != 0 || Int(x.bytes[5]) != 1) { return 1; }
    let saved = x.row;
    x.bytes[6] = 7;
    x.row.row.header.left = true;
    x.row.row.header.right = false;
    if (Int(x.bytes[4]) != 1 || Int(x.bytes[5]) != 0 || Int(x.bytes[6]) != 7 || !x.row.first) { return 2; }
    x.words[2] = 20;
    if (x.row.row.n != 20 || saved.row.n != 40) { return 3; }
    x.row = saved;
    x.row.row.n += 2;
    if (!x.row.row.header.right || x.row.row.header.left) { return 4; }
    return x.words[2];
}
]=] 42)

# Union payloads cannot turn a borrowed pointer into freely copied raw bytes.
reject([=[
struct Pointer { let value: *Int; }
union U { row: Pointer; raw: Int; }
func main() -> Int { let n = 42; let x = U(row: Pointer(&n)); return x.raw; }
]=] "Unsupported union record field")

# Run the same programs as the Stage 0 JIT suite, including layout reflection.
file(READ "${root}/test/golden/jit/unions.golden" unions)
foreach(case IN ITEMS overlap storage sparse packet named wide)
    string(FIND "${unions}" "<<< ${case}\n" start)
    if(start LESS 0)
        message(FATAL_ERROR "Missing union golden case ${case}")
    endif()
    string(LENGTH "<<< ${case}\n" header)
    math(EXPR start "${start} + ${header}")
    string(SUBSTRING "${unions}" ${start} -1 rest)
    string(FIND "${rest}" ">>> --run" end)
    string(SUBSTRING "${rest}" 0 ${end} source)
    compare("${source}" 42)
endforeach()

compare("enum E { A, B } func main()->Int {let x:Int; match E.B {E.A=>{x=1;}, E.B=>{x=42;}} return x;}" 42 "phi")
compare("enum E { A=42 } const x = E.A; func main()->Int{return Int(x);}" 42)
compare([=[
enum E: UInt64 { A=1, B=4294967297 }
func pass(x:E)->E{return x;}
func main()->Int {
    let e=pass(E.B);
    if (e==E.A){return 1;}
    return match e {E.A=>0,E.B=>42};
}
]=] 42)
compare([=[
union U { raw:Int; b:[UInt8;4]; }
func main()->Int {
    let u=U(raw:256);
    u.b[0]=41;
    return Int(u.b[0])+Int(u.b[1]);
}
]=] 42)

compare([=[
enum Small: UInt8 { Answer = 42 }
union U { raw:Int; flag:Bool; small:Small; signedByte:Int8; }
func main()->Int {
    let u=U(raw:256);
    u.flag=true;
    if (!u.flag || u.raw!=257) { return 1; }
    u.signedByte=-1;
    if (u.raw != 511) { return 2; }
    u.small=Small.Answer;
    return Int(u.small);
}
]=] 42)
compare("union U {x:Int; b:Float32;} func main()->Int{let u=U(b:-1.0);if(u.x<0){return 42;}return 0;}" 42)
reject("union U { a:[UInt8;4]; } func main()->Int{let u:U;u.a[4]=1;return 0;}" "Array index out of bounds")
reject("union U { x:Int; } func main()->Int{let x:U;return x.x;}" "possibly uninitialized")
compare("union U {raw:Int; b:Int8;} func main()->Int{let u=U(raw:256);u.b=-1;return Int(u.b)+43;}" 42)

# The Stage 0 --run path disagrees with its own native code for this
# combined signed-byte and alias check. Compare both native compilers.
file(WRITE "${path}" [=[
enum Small: UInt8 { Answer = 42 }
union U { raw:Int; flag:Bool; small:Small; signedByte:Int8; }
func main()->Int {
    let u=U(raw:256);
    u.flag=true;
    if (!u.flag || u.raw!=257) { return 1; }
    u.signedByte=-1;
    if (Int(u.signedByte) != -1 || u.raw!=511) { return 2; }
    u.small=Small.Answer;
    return Int(u.small);
}
]=])
execute_process(COMMAND "${ELITE}" --build "${path}" -o "${work}/native-reference"
    COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${work}/native-reference" RESULT_VARIABLE nativeReference TIMEOUT 5)
if(NOT nativeReference STREQUAL "42")
    message(FATAL_ERROR "Stage 0 native union check returned ${nativeReference}")
endif()
check_llvm("${path}" 42)
compare([=[
union Buffer { bytes: [UInt8; 13]; word: Int; }
func get(buf:Buffer, i:Int)->Int { return Int(buf.bytes[i]); }
func main()->Int {
    let buf = Buffer(word:256);
    for (let i=2; i<13; i++) { buf.bytes[i]=20; }
    let j=3;
    buf.bytes[j++]=21;
    if (j!=4 || get(buf,1)!=1) { return 1; }
    return get(buf,j-1)+get(buf,12)+get(buf,1);
}
]=] 42 "trap" "phi")
compare([=[
union U { raw:Int; halves:[Int16;5]; flags:[Bool;10]; words:[Int;3]; }
func main()->Int {
    let u=U(raw:42);
    let i=1;
    u.halves[i]=-2;
    let x=Int(u.halves[i]);
    u.words[i]=44;
    u.flags[2*i]=true;
    if (u.flags[i+1]) {return x+u.words[i];}
    return 0;
}
]=] 42 "trap" "phi")

# Bounds are taken from the array, not the padded size of the union.
# Compare signals with Stage 0 on the same target.
function(check_bounds index operation)
    file(WRITE "${path}" "union U { raw:Int; a:[UInt8;3]; }
        func access(i:Int)->Int { let u=U(raw:42); ${operation} }
        func main()->Int { return access(${index}); }")
    execute_process(COMMAND "${ELITE}" --build "${path}" -o "${work}/bounds-ref" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${DRIVER}" --build "${grammar}" "${path}" -o "${work}/bounds" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${work}/bounds-ref" RESULT_VARIABLE reference TIMEOUT 5)
    execute_process(COMMAND "${work}/bounds" RESULT_VARIABLE actual TIMEOUT 5)
    if(reference MATCHES "^[0-9]+$|timeout" OR NOT actual STREQUAL reference)
        message(FATAL_ERROR "Expected same bounds trap, Stage 0 ${reference}, bootstrap ${actual}")
    endif()
endfunction()
check_bounds(3 "return Int(u.a[i]);")
check_bounds(-1 "u.a[i]=1;return u.raw;")
compare([=[
enum Tag:UInt8 { No, Yes=42 }
union Payload { tags:[Tag;5]; raw:Int; }
struct Packet { let body:Payload; }
func main()->Int {
    let p=Packet(Payload(raw:0));
    let i=4;
    p.body.tags[i]=Tag.Yes;
    return Int(p.body.tags[i]);
}
]=] 42)
compare([=[
union Payload { values:[Int;5]; raw:Int; }
func main()->Int {
    let p=new Payload(raw:42);
    let i=4;
    p.values[i]=p.raw;
    let n=p.values[i];
    delete p;
    return n;
}
]=] 42)
compare([=[
enum Tag:UInt64 { No=1, Yes=4294967297 }
union Payload { tags:[Tag;5]; raw:Int; }
func main()->Int {
    let p=Payload(raw:0);
    let i=4;
    p.tags[i]=Tag.Yes;
    return match p.tags[i] {Tag.No=>0,Tag.Yes=>42};
}
]=] 42)
compare([=[
union U { raw:Int; bytes:[UInt8;5]; }
func main()->Int {
    let u=U(bytes:[1,2,3,4,40]);
    let i=4;
    return Int(u.bytes[i])+Int(u.bytes[1]);
}
]=] 42)
compare([=[
union U { a:[Float32;3]; w:[Int;3]; }
func main()->Int {
    let u=U(a:[1.0, -1.0, 2.0]);
    let i=1;
    if (u.w[i]<0 && u.w[i-1]==1065353216) {return 42;}
    return 1;
}
]=] 42)
compare([=[
union U { a:[Float;3]; w:[Int;6]; }
func main()->Int {
    let u=U(a:[1.0, -1.0, 2.0]);
    let i=1;
    u.a[i]=u.a[0];
    if (u.w[i+2]==1072693248 && u.w[i]==1072693248) {return 42;}
    return 1;
}
]=] 42)
compare([=[
enum Tag:UInt64 { No=1, Yes=4294967297 }
union Payload { tags:[Tag;3]; raw:Int; }
func main()->Int {
    let p=Payload(tags:[Tag.No,Tag.Yes,Tag.No]);
    let i=1;
    return match p.tags[i++] {Tag.No=>0,Tag.Yes=>i+40};
}
]=] 42)

# Record fields inside a union alias consecutive words. A copied row is independent.
compare([=[
struct Row { let x: Int; let y: Int; }
union Cell { pair: Row; other: Int; }
func main() -> Int {
    let c = Cell(pair: Row(7, 9));
    let copy = c.pair;
    c.pair.y += 10;
    c.other = 14;
    return copy.y + c.pair.x + c.pair.y;
}
]=] 42)
