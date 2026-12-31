import scale;
import base;

@private func finish(x: Int, bias: Int) -> Int {
    return base.combine(Int, scale.twice(x), bias);
}

macro calculate(x, seed) { return finish(x, scale.makeBias(seed)); }
