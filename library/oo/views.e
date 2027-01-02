syntax library.oo.views {
use Elite
sorts Parent Contracts
tokens
  LAYOUT = [\ \t\r\n]
rules
  Parent = "extends" Name
  Contracts = "implements" {Name ","}+
  Stmt.OOClassDecl = "class" Name Parent? Contracts? Body
  Stmt.OOInterfaceDecl = "interface" Name Body
bind node Elite.Stmt.OOClassDecl Elite.OOClassDecl
bind node Elite.Stmt.OOInterfaceDecl Elite.OOInterfaceDecl
}

// Every projection owns one reference to the same concrete state.
// The finalizer captures its typed pointer, so no erased cast is needed.
struct OOOwner {
    let count: *Int;
    let destroy: Fn(Void);
}

func ooOwner(destroy: Fn(Void)) -> OOOwner {
    return OOOwner(new Int(1), destroy);
}

lifecycle @shareView = onBindingCopied(exclusive, 0);
lifecycle @releaseView = onScopeExit(exclusive, 0);

@shareView func shareView(owner: OOOwner) -> Void {
    *owner.count = *owner.count + 1;
}

@releaseView func releaseView(owner: OOOwner) -> Void {
    *owner.count = *owner.count - 1;
    if (*owner.count == 0) {
        let destroy = owner.destroy;
        destroy();
        delete owner.count;
    }
}
