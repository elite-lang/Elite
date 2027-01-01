func reject() -> Syntax { return syntaxError("unsupported shape"); }
func main() -> Int { return @reject(); }
