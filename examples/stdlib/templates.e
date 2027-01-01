import std.hash;
import stack;

specialize Stacks = std.HashMap(String, Stack(Int));

func main() -> Int {
    let stacks = makeStacks();
    let values = stack.Stack(Int)();
    values.push(42);
    stacks.put("answer", values);
    let result = stacks.getOr("answer", Stack(Int)());
    return result.topOr(0);
}
