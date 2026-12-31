// Exactly one side owns a payload. Nested Option hooks handle copies and drops.
struct Self { let __value: __Value; let __error: __Error; }

func okSelf(value: T) -> Self { return Self(__someValue(value), __noneError()); }
func errSelf(error: U) -> Self { return Self(__noneValue(), __someError(error)); }
func isOk(x: Self) -> Bool { return isSome(x.__value); }
func valueOr(x: Self, fallback: T) -> T { return getOr(x.__value, fallback); }
func errorOr(x: Self, fallback: U) -> U { return getOr(x.__error, fallback); }
