// Preserve the original error code when adding human-readable context.
struct Error { let code: Int; let message: String; }

func withContext(error: Error, context: String) -> Error {
    return Error(error.code, context + "\ncaused by: " + error.message);
}
