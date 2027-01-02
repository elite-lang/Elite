import library.test;

// func test_comment() {}
func twice(x: Int) -> Int { return x * 2; }

func test_loop() {
    let n = 0;
    while (n < 3) {
        expect_true(n < 3);
        n++;
    }
    expect_eq(twice(n), 6);
}

func test_location() {
    expect_true(true);
    expect_eq(
        twice(4), 7);
}

func test_after_failure() -> Int {
    return expect_eq(3, 3);
}
