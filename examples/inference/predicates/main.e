import inference;
import ops;

struct Box(T: Type) { let value: T; }

func main() -> Int {
    let unsigned: UInt32 = 1;
    if (score(1) != 1 || score(Box(Int)(2)) != 1 || score(unsigned) != 0) { return 0; }
    return twice(unbox(Box(Int)(21)));
}
