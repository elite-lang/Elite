func greet(name: string) -> string {
    return "Hello, " + name + "!";
}

func main() -> Int {
    let message: string = greet("Elite");
    if (message == "Hello, Elite!" && len(message) == 13) {
        return Int(message[7]);
    }
    return 0;
}
