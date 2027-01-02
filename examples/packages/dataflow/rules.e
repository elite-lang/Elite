// File-level opt-in policy. Access kinds are 1 declaration, 2 definition,
// 3 read, 4 address or borrow, and 5 partial write.
// Reject unused whole-variable definitions unless the name starts with "_".
func checkAccess(name: string, kind: Int, assigned: Bool, liveAfter: Bool,
                 definitions: Int, uses: Int) -> Bool {
    if (kind == 2 && !liveAfter && uses == 0) {
        return len(name) > 0 && name[:1] == "_";
    }
    return true;
}
