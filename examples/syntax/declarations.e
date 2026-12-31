import records;

// The generated symbols are visible even before the requests.
func readAnswer(box: Answer) -> Int { return unwrap(box); }
func main() -> Int { return readAnswer(answer(42)); }

// The module pass sees Answer even when the getter request comes first.
getter Answer.value as unwrap;
record Answer(Int) via answer;
