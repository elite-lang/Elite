@private func elite_arg_count() -> Int;
@private func elite_arg(index: Int) -> String;

struct Argument { let ok: Bool; let text: String; }

// Zero-based user arguments, excluding the executable and compiler options.
func argCount() -> Int { return elite_arg_count(); }
func argument(index: Int) -> Argument {
    if (index < 0 || index >= argCount()) { return Argument(false, ""); }
    return Argument(true, elite_arg(index));
}
