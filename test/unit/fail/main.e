import library.test;

func test_mismatch() -> Int {
    return expect_eq(1, 2) + expect_true(false);
}

func main() -> Int {
    return test_exit_code(test_mismatch());
}
