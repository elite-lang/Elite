func buildTable(seed: Int) -> [Int; 2, 2] {
    let table: [Int; 2, 2] = [[1, 2], [3, 0]];
    let i = 0;
    while (i < len(table)) {
        table[i] = table[i] + seed;
        i++;
    }
    return table;
}

func score(table: [Int; 2, 2]) -> Int {
    let copy = table;
    copy[1, 1]++;
    return copy[1, 1] + table[1, 1] + copy[1] - copy[0];
}
