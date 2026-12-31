func increment(p: *Int) -> Int {
    *p = *p + 1;
    return *p;
}

func load(p: *const Int) -> Int {
    return *p;
}
