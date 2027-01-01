import compiler.model;

func checkedPlan(project: Syntax) -> Syntax {
    let plan = packageOrder(project, "app");
    if (plan.childCount != 4 || packageName(plan[0]) != "shared.core" ||
        packageName(plan[1]) != "left" || packageName(plan[2]) != "right" ||
        packageName(plan[3]) != "app") { return syntaxError("Unexpected package order"); }
    return plan;
}

func main() -> Int {
    let manifest = quote {
        func packages() -> Void {
            { "app"; import left; import right; import left; }
            { "left"; import shared.core; }
            { "right"; import shared.core; }
            { "shared.core"; }
            { "unused"; }
        }
    };
    let project = bodyOf(describeFunction(manifest[0]));
    let plan = checkedPlan(project);
    return plan.childCount;
}
