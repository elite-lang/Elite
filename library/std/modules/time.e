@private func elite_unix_seconds() -> Int64;
@private func elite_unix_millis() -> Int64;
@private func elite_monotonic_millis() -> Int64;

// Seconds since the Unix epoch, from the host realtime clock.
func unixSeconds() -> Int64 { return elite_unix_seconds(); }

// Milliseconds since the Unix epoch, from the host realtime clock.
func unixMillis() -> Int64 { return elite_unix_millis(); }

// Milliseconds from an unspecified monotonic origin. Suitable for intervals.
func monotonicMillis() -> Int64 { return elite_monotonic_millis(); }
