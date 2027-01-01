func expect_true(condition: Bool) -> Int {
    if (condition) { return 0; }
    return 1;
}

func expect_eq(actual: Int, expected: Int) -> Int {
    return expect_true(actual == expected);
}

func test_exit_code(failures: Int) -> Int {
    if (failures == 0) { return 0; }
    return 1;
}
