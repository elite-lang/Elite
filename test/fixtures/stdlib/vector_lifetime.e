struct Counted { let copies: *Int; let drops: *Int; }
lifecycle @acquire = onBindingCopied(exclusive, 0);
lifecycle @release = onScopeExit(exclusive, 0);
@acquire func retain(x: Counted) -> Void { *x.copies = *x.copies + 1; }
@release func destroy(x: Counted) -> Void { *x.drops = *x.drops + 1; }
specialize Tracked = std.Vector(Counted);

func track() -> Bool {
    let copies = 0;
    let drops = 0;
    {
        let source = Counted(&copies, &drops);
        let v = makeTracked();
        for (let i = 0; i < 12; i++) { v.insert(0, source); }
        v.reverse();
        v.reserve(64);
        if (copies != 12 || drops != 0) { return false; }
        let duplicate = v;
        if (copies != 24 || drops != 0) { return false; }

        duplicate.removeAt(0);
        duplicate.set(1, source);
        if (copies != 25 || drops != 2) { return false; }
    }
    return drops == 26;
}

func main() -> Int {
    if (!track()) { return 1; }
    return 42;
}
