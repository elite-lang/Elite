cmake_minimum_required(VERSION 3.20)
set(suite "bootstrap arrays")
include("${CMAKE_CURRENT_LIST_DIR}/SourceSSAChecks.cmake")

# Compare with Stage 0, the SSA interpreter, LLVM JIT and native execution.
compare("func main() -> Int {let a = new Int[2]; defer delete[] a; a[1] = 42; return a[1];}" 42 "ArrayFree")
compare([=[func main() -> Int {let a: [Int;2,3] = [[1,2,3],[4,5,6]]; let i = 1; a[i,2] = a[0,1]+40; return a[5];}]=] 42 "ArrayCheck")
compare([=[func main() -> Int {let n = 2; let a = new Int[n,3]; a[1,2] = 36; let x = a[5]+len(a); delete[] a; return x;}]=] 42 "ArrayCheck")
compare([=[func main() -> Int {let a = new Int[2][3]; a[0][1] = 40; delete[] a[1]; a[1] = new Int[4]; a[1][3] = 2; let x = a[0][1]+a[1][3]; delete[] a[0]; delete[] a[1]; delete[] a; return x;}]=] 42 "ArrayCheck")
compare([=[func make(n: Int) -> [Int;] {return new Int[n];} func read(a: [Int;]) -> Int {return a[1];} func main() -> Int {let a = make(3); a[1] = 42; let x = read(a); delete[] a; return x;}]=] 42 "ArrayCheck")
compare([=[func main() -> Int {const n = 2; let a: [Int;n*2-1] = [1,2,39]; return a[2]+len(a);}]=] 42 "ArrayCheck")
compare([=[func main() -> Int {let a = [[1,2],[3,4]]; let b = a; b[1][0] = 39; return b[1,0]+a[1][0];}]=] 42 "ArrayCheck")
compare([=[func main() -> Int {let a: [Int;2,2]; a[1,0] = 42; return a[2];}]=] 42 "ArrayCheck")
compare([=[func main() -> Int {let a: [Int;2,2]; let i = 1; if (i > 0) {a[1,0] = 42;} else {a[2] = 4;} return a[2];}]=] 42 "ArrayCheck")

compare([=[func main() -> Int {let n = 2; let a = new Int[n++,n++]; a[1,2] = 32; let x = a[5]+len(a)+n; delete[] a; return x;}]=] 42 "ArrayCheck")
compare([=[func main() -> Int {let a = [1,2,3]; let i = 0; a[i++] += 40; return a[0]+i;}]=] 42 "ArrayCheck")
compare([=[func main() -> Int {let a = new Int[2]; let b = a; b[1] = 42; let x = a[1]; delete[] a; return x;}]=] 42 "ArrayCheck")
compare([=[func main() -> Int {let a: [Int;2,2,2] = [[[1,2],[3,4]],[[5,6],[7,8]]]; a[5] = 42; return a[1,0,1];}]=] 42 "ArrayCheck")
compare([=[func main() -> Int {let a = new Int[2,2,2]; a[5] = 42; let r = a[1,0,1]; delete[] a; return r;}]=] 42 "ArrayCheck")
compare([=[func g(a: [Int;2]) -> [Int;2] {return a;} func main() -> Int {let a = [41,42]; let b = g(a); return b[1];}]=] 42 "ArrayCheck")
compare([=[func main() -> Int {let a=new Bool[2]; a[1]=true; if(a[1]) {delete[] a; return 42;} delete[] a; return 1;}]=] 42 "ArrayCheck")
compare([=[func main() -> Int {let a=[20,0]; let i=0; let x=a[i++]++; return x+a[0]+i;}]=] 42 "ArrayCheck")
compare("func main() -> Int {let a = new Int[0]; let x = len(a); delete[] a; return x;}" 0 "ArrayFree")

compare([=[const N = 2; func sum(a:[Int;N]) -> Int {return a[0]+a[1];} func main()->Int{return sum([20,22]);}]=] 42 "ArrayCheck")
compare([=[func main()->Int {const n=6/2; let a:[Int;n]=[1,2,39]; return a[2]+len(a);}]=] 42 "ArrayCheck")
compare([=[func main()->Int {let a:[Int;1<<1]=[2,42]; return a[1];}]=] 42 "ArrayCheck")
compare([=[const N = 2; func make() -> [Int;N] {return [1,42];} func main()->Int {let a = make(); return a[1];}]=] 42 "ArrayCheck")

# Compare traps from native binaries independently of the compiler exit status.
function(compare_array_trap source)
    file(WRITE "${path}" "${source}\n")
    execute_process(COMMAND "${ELITE}" --build "${path}" -o "${work}/reference"
        COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${DRIVER}" --build "${grammar}" "${path}" -o "${work}/checked"
        COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${work}/reference" RESULT_VARIABLE ref TIMEOUT 5)
    execute_process(COMMAND "${work}/checked" RESULT_VARIABLE actual TIMEOUT 5)
    if(NOT ref MATCHES "[Ii]llegal instruction|[Tt]race|[Tt]rap" OR NOT actual STREQUAL ref)
        message(FATAL_ERROR "Expected matching array traps, Stage 0 ${ref}, bootstrap ${actual}: ${source}")
    endif()
endfunction()
compare_array_trap("func main() -> Int {let a = [1,2]; let i = 2; return a[i];}")
compare_array_trap("func main() -> Int {let n = 3; let a = new Int[2,3]; return a[0,n];}")
compare_array_trap("func main() -> Int {let n = 0-1; let a = new Int[n]; return len(a);}")

# Bounds must trap even if the view is never read. A subview may not
# access an element that only exists in the original backing array.
compare_array_trap("func main()->Int{let a=[1,2];let n=0-1;let v=a[n:];return 0;}")
compare_array_trap("func main()->Int{let a=[1,2];let n=3;let v=a[:n];return 0;}")
compare_array_trap("func main()->Int{let a=[1,2];let n=2;let v=a[n:1];return 0;}")
compare_array_trap("func main()->Int{let a=[1,2,3];let v=a[:1];let i=1;return v[i];}")
compare_array_trap("func main()->Int{let a=[1,2,3];let v=a[1:];let i=0-1;v[i]=10;return 0;}")
compare_array_trap("func main()->Int{let a=new Int[3];defer delete[] a;let v=a[:1];let i=2;return len(v[:i]);}")
