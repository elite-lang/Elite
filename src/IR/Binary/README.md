# Typed IR binary images

[Binary.h](../../../include/Elite/IR/Binary.h) exposes the codec independently
of ELP, the parser and LLVM. Call `encode(image, dependencies)` to publish a
module. Use `imports(bytes)` to read the list of direct imports, then
`decode(bytes, context, destination, dependencies)` to reconstruct a module.
Dependency keys are the logical import name followed by a slash and the
unit filename. All modules must belong to the destination context.

EIR1 begins with the four ASCII bytes `EIR1`. The payload consists of the list
of import strings, a runtime module reference, a list of host-only function
declarations, a list of callable bindings and the next generated name index. Each binding gives the source
name, symbol reference, visibility, compile-time flag and parameter list.
Parameter entries carry a name, borrow mode, type and optional default value.

Lengths, indices, flags and operation codes are little-endian u32. Strings
are length-prefixed bytes and lists start with an element count. Integer and
floating literals use 64-bit payloads. A zero reference denotes null. The
next sequential ID introduces a node, recording its line, column, string tag
and constructor fields. Previously completed IDs reuse the same object.
Forward and cyclic references are rejected. Recursive calls reference a
function symbol whose identity is established before the body.

Structural tags and field order follow [Nodes.def](../Nodes.def). The
reader interns scalar and compound types in the destination context and
rebinds imported symbols. Node kind ordinals, memory addresses, executable
callbacks and build directory names are never serialized. Changes to wire
tags, field order or operation encodings require a new image version.
The compiler verifies the restored IR before use. Only load trusted libraries.
