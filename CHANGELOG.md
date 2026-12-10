# Changelog

## 0.2.0

Pointing the object layer at the 1588 keyed archives macOS actually ships — the
0.1.0 sweep covered 14183 files but only exercised the plist layer — found four
bugs. Three of them change the public API.

### Breaking

- `Node::Dict` now holds `Array[(Node, Node)]` rather than
  `Array[(String, Node)]`. A keyed archive's keys are objects like any other,
  and `com.apple.networkextension.plist` keys a dictionary by `NSUUID`. The
  old type rejected the whole file. `Node::dict_get(key)` and
  `Node::dict_keys()` cover the common case.
- `Archive` gains `roots` (every entry in `$top` whose value is a reference)
  and `top` (the scalars `$top` declared). `root` and `root_key` are unchanged
  and still name the first root.

### Fixed

- A scalar in `$top` was read as a root index. An Interface Builder file puts
  `IB.systemFontUpdateVersion` beside `IB.objectdata`, so 122 `.nib` files
  reported the version's name as their root key while rendering the object
  data.
- Only the first reference in `$top` was decoded. A network configuration puts
  four there; three were silently dropped.
- `$objects[0]` is the nil sentinel, and a reference to it decoded to the
  four-character string `"$null"` instead of null.

### Added

- `internal/fixtures/reference/` — a second reader, written independently from
  the format description — and `scripts/crosscheck.py`, which compares the two
  field by field. All 1588 archives match.
- `tools/sweep --json` reports one line per file so the cross-check can run in
  one pass.

## 0.1.0

First release. Reads the binary property list an `NSKeyedArchiver` writes and
rebuilds the object graph: segments, symbols and entitlements are not involved;
`$objects`, `CF$UID` back-references and `$class` chains are.
