// Compile-time only. Both operations bind the first formal as their resource.
@comptime func forbidDuring(active: Function, forbidden: Function) -> CallConstraint {
    return nestedCallConstraint(active, forbidden);
}
@comptime func separateBuffers(target: Function) -> CallConstraint {
    return disjointConstraint(target);
}
