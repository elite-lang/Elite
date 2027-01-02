template Wrap(T: Type) { struct Self { let value: T; } }
func read(x: Wrap(Wrap(Int))) -> Int { return x.value.value; }
func main() -> Int {
    let a = Wrap(Int32)(42);
    return read(Wrap(Wrap(Int32))(a));
}

// Re-enter the pending instance through a builtin alias before its body
// finishes. The recursive pointer must resolve to the same declaration.
template Link(T: Type) { struct Self { let value: T; let next: *Link(Int32); } }
func nextValue(n: Link(Int)) -> Int { return n.next.value; }
