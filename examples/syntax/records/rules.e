@public func makeRecord(name: Syntax, element: Syntax, factory: Syntax) -> Syntax {
    let pattern = quote {
        struct RecordType { let value: Element; }
        func makeValue(x: Element) -> RecordType { return RecordType(x); }
    };
    return pattern.instantiate("RecordType", name, "Element", element, "makeValue", factory);
}

// Module generators receive the declarations after record expansion.
@public func makeGetter(unit: Syntax, recordName: Syntax, fieldName: Syntax, getter: Syntax) -> Syntax {
    let name = recordName.text("name");
    let field = fieldName.text("name");
    if (unit.symbolCount("Elite.StructDecl", name) > 0) {
        let record = unit.symbol("Elite.StructDecl", name);
        if (record.fieldSize("body") > 0) {
            let fields = record.child("body");
            if (fields.symbolCount("Elite.VarDecl", field) > 0) {
                let member = fields.symbol("Elite.VarDecl", field);
                let pattern = quote {
                    func GetterName(x: Receiver) -> ResultType { return x.fieldSlot; }
                };
                return pattern.instantiate("GetterName", getter, "Receiver", recordName,
                    "ResultType", member.child("type"), "fieldSlot", fieldName);
            }
        }
    }
    return syntaxError("Unknown getter field: " + recordName.text("name") + "." + fieldName.text("name"));
}
