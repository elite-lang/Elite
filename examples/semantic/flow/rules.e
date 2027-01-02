// Both the client signature and the generated function refer to the new type.
@public func buildFlow(unit: Syntax) -> Syntax {
    return quote {
        struct FlowInput {
            let entry: Int;
            let remaining: Int;
        }

        // A dispatcher can express an arbitrary graph, including a cycle
        // with two entry points. Block 2 is the exit.
        func evaluateFlow(input: FlowInput) -> Int {
            let block = input.entry;
            let left = input.remaining;
            let total = 0;
            while (block != 2) {
                if (left == 0) {
                    block = 2;
                } else {
                    if (block == 0) {
                        total += 5;
                        block = 1;
                    } else {
                        total += 9;
                        block = 0;
                    }
                    left -= 1;
                }
            }
            return total;
        }
    };
}
