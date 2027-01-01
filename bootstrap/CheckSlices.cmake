cmake_minimum_required(VERSION 3.20)
set(suite "bootstrap slices")
include("${CMAKE_CURRENT_LIST_DIR}/SourceSSAChecks.cmake")

# Fixed local slices retain the underlying array slots, including after re-slicing.
file(READ "${root}/examples/basics/slices.e" slices)
compare("${slices}" 42)
compare([=[
func main() -> Int {
    let a = [1, 2, 3, 4];
    let v = a[1:3];
    let w = v[1:];
    w[0] += 17;
    a[1] = 20;
    return a[2] + v[0] + len(v) + len(a[1:1]);
}
]=] 42)
compare("func main()->Int{let a=[false,true];let v=a[1:];v[0]=false;if(a[1]){return 0;}return 42;}" 42)
# Dynamic bounds are evaluated once at binding. Subsequent indices are
# relative to the view and must alias the original array.
compare([=[
func main() -> Int {
    let a = [0, 20, 21, 8];
    let lo = 1;
    let hi = 3;
    let v = a[lo++:hi++];
    let j = 0;
    v[j++]++;
    return a[1] + v[j] + lo + hi - 6;
}
]=] 42 "ArrayCheck")
compare("func main()->Int{let a=[1,2,3,4];let n=1;let v=a[n:];let w=v[n:];let i=0;w[i]+=37;return a[2]+len(w);}" 42)
compare("func main()->Int{let a=[1,2];let i=0;let v=a[len([i++]):];return i+len(v)+40;}" 42)
compare("func main()->Int{let a=[1,2];let n=2;let v=a[n:n];return 42+len(v[:]);}" 42)
compare("func main()->Int{let n=1;let a=[1,2,42];return a[n:][n];}" 42)
compare("func main()->Int{let n=4;let a=new Int[n];defer delete[] a;let v=a[1:n];let i=1;v[i]=40;let w=v[i:];return a[2]+len(w);}" 42 "ArrayFree")
compare("func main()->Int{let n=4;let a=new Bool[n];let v=a[1:n];let i=1;v[i]=true;let x=0;if(a[2]){x=42;}delete[] a;return x;}" 42)
compare("func main()->Int{let n=0;let a=new Int[n];defer delete[] a;return 42+len(a[n:]);}" 42)
reject("func main()->Int{let a=[1,2];let v=a[:1];return v[1];}" "Slice index out of bounds")
reject("func main()->Int{let a=[1,2];let v=a[:1];v=a[1:];return v[0];}" "Cannot rebind or escape an array slice")
reject("func main()->Int{let a=[1,2];let v=a[:1];return len(v[:2]);}" "Slice bound out of range")
reject("func main()->Int{let a=new Int[2];let v=a[:];delete[] a;return v[0];}" "Unsafe use of borrowed array")
reject("func main()->Int{let a=new Int[2];let b=a;let v=a[:];delete[] b;return len(v);}" "Unsafe use of borrowed array")
reject("func main()->Int{let a=new Int[2];let v=a[:];a=new Int[3];return len(v);}" "Unsafe use of borrowed array")
reject("func main()->Int{let a=new Int[2];defer delete[] a;let v=a[:];delete[] a;return 0;}" "Repeated release of borrowed array")
