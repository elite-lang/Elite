import ownership;

func main() -> Int {
    let file = new Int(42);
    let view = ref file;
    let next := file;
    return *view;
}
