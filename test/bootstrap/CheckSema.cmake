cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_LIST_DIR}/../..")
set(grammar "${root}/src/Parser/Elite.e")
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap semantic checks${INFERENCE_ONLY}${STANDARD_ONLY}${ARCHIVE_ONLY}${RECORD_ONLY}${RULE_ONLY}")
file(MAKE_DIRECTORY "${work}/app" "${work}/lib" "${work}/inference")
configure_file("${root}/library/inference/rules.e" "${work}/inference/rules.e" COPYONLY)
file(WRITE "${work}/lib/math.e" "func inc(x: Int) -> Int {return x+1;} @private func hidden() -> Int {return 1;}")
file(WRITE "${work}/lib/other.e" "func twice(x: Int) -> Int {return x*2;}")
set(path "${work}/app/main.e")

# Check success and failure independently, so two crashes or two rejections
# cannot count as a match. Match the Stage 0 error category where applicable.
function(compare source expected)
    file(WRITE "${path}" "${source}\n")
    execute_process(COMMAND "${ELITE}" --check "${path}" WORKING_DIRECTORY "/"
        RESULT_VARIABLE refStatus ERROR_VARIABLE refError OUTPUT_QUIET)
    execute_process(COMMAND "${DRIVER}" --types "${grammar}" "${path}" WORKING_DIRECTORY "/"
        RESULT_VARIABLE status ERROR_VARIABLE error OUTPUT_VARIABLE types)
    if(expected STREQUAL "ok")
        if(NOT status STREQUAL "0" OR NOT refStatus STREQUAL "0" OR NOT error STREQUAL ""
           OR (ARGC GREATER 2 AND NOT types MATCHES "${ARGV2}"))
            message(FATAL_ERROR "${source}: Stage 0 ${refStatus} ${refError} driver ${status} ${error} [${types}] expected ${ARGV2}")
        endif()
    else()
        set(reason "${expected}")
        set(location "main[.]e")
        if(ARGC GREATER 3)
            set(location "${ARGV3}")
        endif()
        if(ARGC GREATER 2)
            set(reason "${ARGV2}")
        endif()
        if(NOT refStatus STREQUAL "1" OR NOT status STREQUAL "1" OR NOT types STREQUAL ""
           OR NOT refError MATCHES "${expected}" OR NOT error MATCHES "${reason}" OR NOT error MATCHES "${location}:[0-9]+:[0-9]+:")
            message(FATAL_ERROR "${source}: Stage 0 ${refStatus} ${refError} driver ${status} ${error} expected ${expected} / ${reason}")
        endif()
    endif()
endfunction()

# Compare inferred local types directly against the references emitted
# by Stage 0, including a branch join and a generic instantiation.
function(compare_type source name bootstrapType irType)
    compare("${source}" ok "${name}: ${bootstrapType}\n")
    execute_process(COMMAND "${ELITE}" --emit-ir "${path}" WORKING_DIRECTORY "/"
        OUTPUT_VARIABLE ir COMMAND_ERROR_IS_FATAL ANY)
    if(NOT ir MATCHES "LocalRefExpr : ${irType} @${name}#[0-9]+ ")
        message(FATAL_ERROR "No Stage 0 local ${name} of type ${irType} in ${ir}")
    endif()
endfunction()

include("${CMAKE_CURRENT_LIST_DIR}/Golden.cmake")
function(run_case id source expected)
    if(expected STREQUAL "local" AND ARGC EQUAL 6)
        compare_type("${source}" "${ARGV3}" "${ARGV4}" "${ARGV5}")
    elseif(ARGC EQUAL 5)
        compare("${source}" "${expected}" "${ARGV3}" "${ARGV4}")
    elseif(ARGC EQUAL 4)
        string(REPLACE [=[\n]=] "\n" pattern "${ARGV3}")
        compare("${source}" "${expected}" "${pattern}")
    elseif(ARGC EQUAL 3)
        compare("${source}" "${expected}")
    else()
        message(FATAL_ERROR "Invalid semantic expectation for ${id}")
    endif()
endfunction()

if(RULE_ONLY)
    set(use "import inference;")
    include("${CMAKE_CURRENT_LIST_DIR}/CheckRuleEval.cmake")
    return()
endif()

if(INFERENCE_ONLY)
    file(COPY "${CMAKE_CURRENT_LIST_DIR}/../fixtures/bootstrap/sema/" DESTINATION "${work}")
    run_goldens(inference)
    return()
endif()

if(RECORD_ONLY)
    compare("struct Box(T:Type){let value:T;} struct B(T:Type){let value:Box(Box(Box(Int)));} struct Root{let member:Box(B(Int));}" ok)
    compare("struct Link(T:Type){let next:Link(T);} specialize Bad=Link(Int);" "Recursive value field")
    set(box "struct Box(T: Type) {let value:T;}")
    set(named "${box} specialize I=Box(Int);")
    # Anonymous applications infer arguments independently of the destination.
    compare("${box} func f()->Int{let x=Box(1);return x.value;}" ok "x: Box[(]Int[)]")
    compare("${box} func f(x:Box(Bool))->Bool{return x.value;}" ok)
    compare("${box} func f()->Box(Int){return Box(value:1);}" ok)
    compare("${box} func f()->Int{return Box(Box(1)).value.value;}" ok)
    compare("${box} struct Wrap(U:Type){let b:Box(U);} func f()->Int{return Wrap(Box(1)).b.value;}" ok)
    compare("struct Pair(A:Type,B:Type){let x:A;let y:B;} func f()->Bool{return Pair(y:true,x:1).y;}" ok)
    compare("${box} func f()->Int{let x:Box(Int64)=Box(1);return 0;}" "Initializer mismatch")
    compare("${box} func f()->Int{return Box().value;}" "Cannot infer type argument")
    compare("${box} func f()->Int{return Box(null).value;}" "Cannot infer type argument")
    compare("${box} func f()->Int{return Box(1,2).value;}" "Too many arguments")
    compare("${box} func f()->Int{return Box(bad:1).value;}" "Unknown field")
    compare("${box} func f()->Int{return Box(value:1,value:2).value;}" "Duplicate argument")
    compare("struct Both(T:Type){let a:T;let b:T;} func f()->Int{return Both(1,true).a;}" "Conflicting types")
    compare("${named} func f()->I{return Box(1);}" "Return type mismatch")
    compare("struct X(T:Type){let v:T;let v:T;} func f()->Int{return X(1,2).v;}" "Duplicate field")
    compare("struct X(T:Type){let v:T;let b:Missing;} func f()->Int{return X(1,2).v;}" "Unknown type")
    compare("struct X(T:Type){let v:T;let b:T;} func f()->Int{return X(v:1,2).v;}" "Positional argument after named argument")
    compare("struct X(T:Type){let v:T;let b:T;} func f()->Int{return X(1).v;}" "Missing argument")
    compare("${named} specialize J=Box(I); func f()->Int{return J(I(1)).value.value;}" ok)
    compare("${box} specialize A=Box(B); specialize B=Box(A);" "Recursive value field")
    compare("import std.strings; func f()->Int{return parseInt(\"1\").value;}" ok)
    compare("${named} specialize B=Box(Bool); func f()->Bool{let x=I(1);let y=B(true);return y.value;}" ok "y: B")
    compare("struct Pair(A:Type,B:Type){let x:A;let y:B;} specialize P=Pair(Int,Bool); func f()->Bool{return P(1,true).y;}" ok)
    compare("struct Buf(T:Type){let data:[T;2];} specialize BI=Buf(Int); func f(x:BI)->Int{return x.data[0];}" ok)
    compare("struct Ptr(T:Type){let p:*T;} specialize Node=Ptr(Node);" ok)
    compare("${named} func f()->Int{return I(true).value;}" "Argument type mismatch")
    compare("${named} func f()->I{return I();}" "Missing argument")
    compare("${named} func f()->I{return I(1,2);}" "Too many arguments")
    compare("${named} specialize J=Box(Int); func f()->I{return J(1);}" "Return type mismatch")
    compare("${box} specialize X=Box(X);" "Recursive value field")
    compare("${box} specialize X=Box(Bool,Int);" "Wrong type argument count")
    compare("${box} specialize X=Box(Void);" "Void field")
    compare("${box} specialize X=Box(Missing);" "Unknown type")
    compare("specialize X=Missing(Int);" "Unknown record template")
    compare("struct Bad(T:Type,T:Type){let value:T;}" "Duplicate type parameter")
    file(WRITE "${work}/lib/box.e" "${box}")
    compare("import lib; func f()->Int{return Box(42).value;}" ok)
    compare("import lib; specialize X=lib.Box(Int); func f()->Int{return X(2).value;}" ok)
    compare("import lib; specialize X=Box(Int); func f()->Int{return X(2).value;}" ok)
    compare("import lib; specialize X=other.Box(Int);" "Unknown record template")
    return()
endif()

if(ARCHIVE_ONLY)
    file(MAKE_DIRECTORY "${work}/publish")
    file(WRITE "${work}/publish/a.e" [=[
func twice(x: Int) -> Int {return x+x;}
@private func hidden()->Bool{return true;}
func select(flag: Bool, x: Int64) -> Int64 {if(flag){return x;} return Int64(0);}
func label()->String{return "ok";}
func wide(x: UInt64)->UInt64{return x;}
func fraction(x: Float32)->Float32{return x;}
]=])
    file(WRITE "${work}/publish/b.e" "import a; func four(x: Int)->Int{return twice(twice(x));}")
    execute_process(COMMAND "${ELITE}" --lib "${work}/publish" -o "${work}/tools.elp"
        COMMAND_ERROR_IS_FATAL ANY)
    compare("import tools; func f()->Int{return four(1);}" ok)
    compare("import tools; func f(x:Int64)->Int64{return select(true,x);}" ok)
    compare("import tools; func f()->String{return label();}" ok)
    compare("import tools; func f(x:UInt64)->UInt64{return wide(x);}" ok "wide: UInt64")
    compare("import tools; func f(x:Float32)->Float32{return fraction(x);}" ok "fraction: Float32")
    compare("import tools; func f()->Int{return twice(true);}" "Argument type mismatch")
    compare("import tools; func f()->Bool{return hidden();}" "Unknown function: hidden")
    # The consumer only sees archives. No sibling source may satisfy either import.
    file(WRITE "${work}/template-provider/transform.e" [=[
template Apply(f: Fn(Int, Int)) { func Self(n: Int) -> Int { return f(n); } }
]=])
    execute_process(COMMAND "${ELITE}" --lib "${work}/template-provider/transform.e" -o "${work}/transform.elp"
        COMMAND_ERROR_IS_FATAL ANY)
    file(WRITE "${path}" [=[
import tools;
import transform;
func twice(n: Int) -> Int { return 0; }
specialize Double = transform.Apply(tools.twice);
specialize Quad = transform.Apply(tools.four);
func main() -> Int {
    if (tools.label() == "ok") { return Double(1) + Quad(10); }
    return 0;
}
]=])
    foreach(tool IN ITEMS ELITE DRIVER)
        execute_process(COMMAND "${${tool}}" --run "${path}" WORKING_DIRECTORY "/"
            RESULT_VARIABLE result ERROR_VARIABLE error)
        if(NOT result STREQUAL "42" OR NOT error STREQUAL "")
            message(FATAL_ERROR "${tool} ELP function binding returned ${result}: ${error}")
        endif()
    endforeach()
    file(APPEND "${work}/tools.elp" "trailing")
    execute_process(COMMAND "${DRIVER}" --types "${grammar}" "${path}"
        RESULT_VARIABLE status ERROR_VARIABLE error OUTPUT_VARIABLE types)
    if(NOT status STREQUAL "1" OR NOT types STREQUAL "" OR NOT error MATCHES "invalid or unsupported binary package")
        message(FATAL_ERROR "Expected atomic archive rejection: ${status} ${error} [${types}]")
    endif()
    return()
endif()

if(STANDARD_ONLY)
    compare("@private struct IRFrame {let n:Int;} func read(f:IRFrame)->Int{return f.n;} func caller(n:Int)->Int{let f=IRFrame(n);return read(f);}" ok)
    compare("func f()->Int{return irOf(3).line;}" "irOf expects a named function")
    compare("func f()->Int{return 2;} func main()->Int{return irOf(f).unknown;}"
        "Unavailable IR property" "Unknown IRNode property")
    compare("func f()->Int{return 2;} func main()->Int{return irOf(f).parameterName(true);}"
        "IR parameter index" "Argument type mismatch")
    set(pair "struct P {let data:[Int;2]; let n:Int;}")
    compare("${pair} func f()->Int{let p:P; p.data[0]=1; p.n=2; return p.data[1];}" "possibly uninitialized")
    compare("${pair} func f()->P{let p:P; p.data[0]=1; p.n=2; return p;}" "possibly uninitialized")
    compare("${pair} func f()->Int{let p:P; p.data[0]+=1; return p.data[0];}" "possibly uninitialized")
    # Embedded declarations should work without a stdlib source directory in cwd.
    compare("import std.math; func f()->Int {return min(1,2);}" ok)
    compare("import std.math; func f()->Int {return min(true,2);}" "No matching overload" "No matching overload")
    compare("import std.io; func f()->Bool{return println(\"ok\");}" ok)
    compare("import std.io; func f()->Int{return fclose(null);}" "Unknown function: fclose")
    compare("import std.strings; func f()->Bool{return startsWith(\"abc\",\"a\");}" ok)
    compare("import std.strings; func read(v: Slice(UInt8))->Int{return v.byteAt(0)+v.size()+parseInt(v[1:]).value;} func main()->Int{return read(view(\"12\"));}" ok)
    compare("func f(v: Slice(Void))->Int{return 0;}" "Invalid slice element")
    compare("func f(v: Slice(Int))->Int;" "Expected a borrowed Slice")
    compare("import std.strings; func text()->String{let out=std.Vector(UInt8)();out.appendByte(65);out.append(\"B\");return out.toString();}" ok)
    compare("import std.strings; func wrong()->Bool{let out=std.Vector(Int)();return out.appendByte(65);}" "Receiver type mismatch" "Argument type mismatch")
    compare("import std; func f()->Int{return clamp(1,2,3);}" ok)
    return()
endif()

set(self "${root}/compiler/typesystem/types/Types.e")
execute_process(COMMAND "${ELITE}" --check "${self}" WORKING_DIRECTORY "/"
    OUTPUT_QUIET COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${DRIVER}" --check "${grammar}" "${self}" WORKING_DIRECTORY "/"
    OUTPUT_VARIABLE result COMMAND_ERROR_IS_FATAL ANY)
if(NOT result STREQUAL "checked\n")
    message(FATAL_ERROR "Self-check returned [${result}]")
endif()

file(READ "${root}/examples/basics/slices.e" sample)
compare("${sample}" ok)
run_goldens(sema)
compare("func main()->Int{let a=irNewFunction(Int);let b=irNewFunction(Int);let x=a.parameter(Int);b.ret(x);return 0;}"
    "binding outside its scope" "expression from this FunctionBuilder")
compare("func main()->Int{let a=irNewFunction(Int);a.branch(a.constant(true));a.ret(a.constant(1));return 0;}"
    "Unclosed FunctionBuilder region")
compare("func main()->Int{let a=irNewFunction(Int);a.ret(a.constant(false));return 0;}"
    "Return type mismatch" "IR return type mismatch")
compare("func f(n:Int)->Int{return n;}func main()->Int{let b=irNewFunction(Int);b.ret(b.inline(f));return 0;}"
    "Wrong argument count" "Wrong IR argument count")
compare("func main()->Int{let b=irNewFunction(Int);let f=b.build();return 0;}"
    "requires a return" "Incomplete FunctionBuilder")
compare("func main()->Int{let b=irNewFunction(Int);b.ret(b.constant(1));let x=b.parameter(Int);return 0;}"
    "already completed" "FunctionBuilder is closed")
compare("func main()->Int{let b=irNewFunction(Int);b.end();return 0;}" "No open FunctionBuilder region")
compare("func main()->Int{let b=irNewFunction(Int);b.ret();return 0;}"
    "Wrong argument count" "IR return type mismatch")
compare("func main()->Int{let b=irNewFunction(Void);b.ret(b.constant(1));return 0;}"
    "Wrong argument count" "IR return type mismatch")
compare("func main()->Int{return eval(inc(41));} func inc(n:Int)->Int{return n+1;}" ok)
compare("func inc(n:Int)->Int{return n+1;} func main()->Int{return $(inc(41));}" ok)
compare("@runtime func inc(n:Int)->Int{return n+1;} func main()->Int{return eval(inc(41));}" "Cannot execute @runtime")
compare("@runtime @comptime func bad(n:Int)->Int{return n;}" "Conflicting stages")
compare("func main()->Int{let b=irNewFunction(Int);let x=b.parameter(Int);b.ret(b.convert(x,Bool));return 0;}"
    "Expected numeric conversion")
compare("func main()->Int{let a=irNewFunction(Int);let b=irNewFunction(Int);let x=a.parameter(Int);b.ret(b.convert(x,Int));return 0;}"
    "binding outside its scope" "expression from this FunctionBuilder")
