func main() -> Int {
    let text = "Hello, Elite!";
    let numbers = [10, 20, 22, 30];
    let middle = numbers[1:3];
    defer delete[] middle;
    if (text[7:12] == "Elite" && len(middle) == 2) {
        return middle[0] + middle[1];
    }
    return 0;
}
