import flow;

func runFlow(input: FlowInput) -> Int {
    return evaluateFlow(input);
}

func main() -> Int {
    return runFlow(FlowInput(0, 3)) + runFlow(FlowInput(1, 3));
}
