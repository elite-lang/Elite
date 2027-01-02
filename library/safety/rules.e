// Compile-time rules. Traversal and handle protection use the first formal.
@comptime func forbidDuring(active: Function, forbidden: Function) -> CallConstraint {
    return nestedCallConstraint(active, forbidden);
}
@comptime func separateBuffers(target: Function) -> CallConstraint {
    return disjointConstraint(target);
}

// Protect the first argument until the last use of the returned handle.
@comptime func forbidWhileLive(create: Function, forbidden: Function) -> Constraint {
    return liveConstraint(create, forbidden);
}

// Opt in by function set. These obligations are discharged during translation.
@comptime func checkOwnership(target: Function) -> Constraint {
    return ownershipConstraint(target);
}
@comptime func checkReads(target: Function) -> Constraint {
    return readConstraint(target);
}
