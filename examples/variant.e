import syntax library.variant;

variant Shape {
    Point,
    Square(side: Int),
    Rectangle(width: Int, height: Int),
}

func area(shape: Shape) -> Int {
    return match shape {
        Shape.Point => 0,
        Shape.Square(s) => s * s,
        Shape.Rectangle(w, h) => w * h,
    };
}

func main() -> Int {
    return area(Shape.Rectangle(6, 7)) + area(Shape.Point);
}
