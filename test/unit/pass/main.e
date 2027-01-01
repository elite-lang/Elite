import library.test;

func test_loop() -> Int {
    let n = 0;
    while (n < 6) { n++; }
    return expect_eq(n * 7, 42);
}

func test_assertions() -> Int {
    if (expect_true(false) != 1) { return 1; }
    if (expect_eq(3, 4) != 1) { return 1; }
    if (test_exit_code(1) != 1) { return 1; }
    return expect_true(2 < 3);
}

func main() -> Int {
    return test_exit_code(test_loop() + test_assertions());
}
