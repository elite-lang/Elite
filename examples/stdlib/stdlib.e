import std.io;
import std.math;
import std.strings;
import std.vector;
import std.map;

func main() -> Int {
    let numbers = vector();
    let parsed = parseInt(trim(" 22 "));
    if (!parsed.ok) { return 1; }
    numbers.push(parsed.value);
    numbers.push(clamp(20, 0, 100));
    numbers.sort();

    let totals = stringMap();
    totals.put("sum", 0);
    for (let i = 0; i < numbers.size(); i++) {
        let item = numbers.at(i);
        let total = totals.get("sum");
        totals.put("sum", total.value + item.value);
    }
    let result = totals.get("sum");
    if (!println("sum = " + toString(result.value))) { return 2; }
    return 0;
}
