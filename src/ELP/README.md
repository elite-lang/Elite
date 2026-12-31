# Elite Library Package v1

The [public C++ API](../../include/Elite/ELP/Package.h) is part of the Elite
target. The container has no LLVM dependency. The standard importer is in
[SourcePackages.cpp](../Translater/SourcePackages.cpp).

```cpp
auto package = Elite::ELP::Package::open("math.elp");
for (auto& name : package.dependencies()) std::cout << name << '\n';
package.checkCompatibility();
for (auto& name : package.units()) {
    auto tree = package.unit(name, parser.astRegistry());
    // Consume the immutable AST with the same front end as an imported .e file.
}
```

Opening reads the directory and payload bytes without parsing grammar,
decoding nodes, evaluating macros or executing code. Use `records()` and
`find(key)` to inspect raw records, `grammars()` for exported grammar names.
References into a package are borrowed. Decoded nodes own their data. Use
`addUnit` for syntax trees, `add` for other records, and `save` to publish.
The compiler validates declarations before publication via `compileSource`.
Only compile packages from trusted publishers.

## Wire format

All integers are unsigned little-endian u32 unless stated otherwise. A blob
is its length followed by exactly that many bytes. No native pointer, padding
or host path is needed to reconstruct a unit.

* Header — bytes `45 4c 50 1a`, version 1, record count.
* Each record — key blob, version, flags (1 required, 0 optional), payload blob.
  Writers sort by key. Duplicate keys and trailing bytes are invalid.
* `ast/<filename>.e` — one tree. Each node stores its kind blob, begin/end
  offsets (u64), line, column, field count and fields in schema order. Each
  field stores name blob, type tag, count and values. Tags 0–3 denote text
  blob, signed 64-bit integer bits, nested node and domain blob with u64 ID.
  The registry validates field names, kinds and cardinalities on import.
* `grammar/<file>.sdf3` — declarative grammar text including constructor
  bindings. `semantic/ownership` selects the host's loan analysis and the
  importing qualifier identifies the package providing Elite policy functions.
* `import/<name>` — external dependency observed while translating the
  published units. Actual imports retain lexical scope in the tree.
* Use a vendor prefix for new records. Standard import rejects unknown
  required features or unsupported versions of core records. Unknown optional
  records are preserved by open/save.

Limits are 128 MiB per archive, 65,536 records, 1,024 bytes per key, 256
nested levels and one million field values per tree. Trees expose implementation
details. This format offers neither confidentiality nor a stable native ABI.
The consumer rechecks the AST and generates code for its own target.
