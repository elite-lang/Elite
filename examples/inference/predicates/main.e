import inference;
import ops;

struct Box(T: Type) { let value: T; }

func main() -> Int {
    return twice(unbox(Box(Int)(21)));
}
