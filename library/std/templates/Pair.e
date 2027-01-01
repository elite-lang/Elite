template Pair(T: Type, U: Type) {
    import std.records;
    specialize Self = ValuePair(T, U);
}
