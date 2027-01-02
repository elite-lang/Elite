// Bounded Int channel. Copies share the same queue.
struct Channel { let state: const *Void; }
struct RecvResult { let ok: Bool; let value: Int; }

@private func elite_channel_create(capacity: Int) -> *Void;
@private func elite_channel_retain(state: *Void) -> Void;
@private func elite_channel_release(state: *Void) -> Void;
@private func elite_channel_send(state: *Void, value: Int) -> Int;
@private func elite_channel_recv(state: *Void, value: *Int) -> Int;
@private func elite_channel_close(state: *Void) -> Void;

func channel(capacity: Int) -> Channel {
    return Channel(elite_channel_create(capacity));
}

lifecycle @shareChannel = onBindingCopied(exclusive, 0);
lifecycle @dropChannel = onScopeExit(exclusive, 0);

@shareChannel func retainChannel(c: Channel) -> Void { elite_channel_retain(c.state); }
@dropChannel func releaseChannel(c: Channel) -> Void { elite_channel_release(c.state); }

func send(c: Channel, value: Int) -> Bool {
    return elite_channel_send(c.state, value) != 0;
}

func recv(c: Channel) -> RecvResult {
    let value = 0;
    let ok = elite_channel_recv(c.state, &value) != 0;
    return RecvResult(ok, value);
}

func close(c: Channel) -> Void { elite_channel_close(c.state); }
