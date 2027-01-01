import projection;

struct Reading { let timestamp: Int64; let value: Int; }

let Result = projection.project(Reading, 1, "sample");

func read(result: Result) -> Int {
    if (result.valid) { return result.sample; }
    return 0;
}

func main() -> Int {
    let Same = projection.project(Reading, 1, "sample");
    let item = eval(Same(42, true));
    return read(item);
}
