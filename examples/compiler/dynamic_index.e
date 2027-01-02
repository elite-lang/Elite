@comptime func offsets(n: Int) -> [Int; 3] {
    return [n, n + 1, n + 2];
}

func adjust(index: Int) -> Int {
    let data = $(offsets(38));
    let i = index;
    data[i++] += 1;
    return data[index] + i;
}

func main() -> Int { return adjust(1); }
