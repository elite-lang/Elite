// Integer bit operations. Counts have the same width and sign as the input.
@intrinsic("popcount") func popcount(T: Type, x: T) -> T;
@intrinsic("clz") func countLeadingZeros(T: Type, x: T) -> T;
@intrinsic("ctz") func countTrailingZeros(T: Type, x: T) -> T;
@intrinsic("bswap") func swapBytes(T: Type, x: T) -> T;
@intrinsic("bitreverse") func reverseBits(T: Type, x: T) -> T;
@intrinsic("rotate_left") func rotateLeft(T: Type, x: T, count: T) -> T;
@intrinsic("rotate_right") func rotateRight(T: Type, x: T, count: T) -> T;
