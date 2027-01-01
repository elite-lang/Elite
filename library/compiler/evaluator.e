import library.compiler.ir;

// Explicitly import this module to interpret scalar and aggregate eval calls in Elite.
func evaluateBoundIR(input: IRNode) -> IRNode {
    return foldIRValue(input);
}
