# Changelog

## 0.4.0

### Added

- `Archive::to_json()`, `Archive::header_json()` and `Archive::render()` — the
  documents the command line prints, as library calls. They were assembled in
  `cmd/main`, so a program using the library had to rebuild the same JSON by
  hand and the two could drift apart. `cmd/main` calls them now.

## 0.3.0

Pointing the reader at every keyed archive on this machine — not only the
`.plist` ones, which is where the previous count of 1588 came from — reached
20979 files and found two bugs that the fixtures could not.

### Breaking

- `Node` gains `Opaque(oid, className, fields)`. An object whose class this
  version does not model now carries the fields the archive stored for it rather
  than being reduced to its class name. `Other(className)` remains for an object
  whose fields could not be read at all. Code matching on `Node` needs the new
  arm.
- `Node` gains `Cycle` and `Shared(oid)`. An archive is a graph, not a tree, and
  the two cases a walk of it has to name are a reference back into the path
  being walked and a reference to an object already written out.

### Fixed

- **A URL whose base is another URL was reported as unmodelled.** `NS.base` was
  only accepted as a string, but a reference archived against another reference
  stores an `NSURL` there. Every one of GarageBand's 3579 loop-index files is
  shaped this way, and each one lost its URL entirely.
- **Relative URL resolution did not follow RFC 3986.** A plain relative path was
  appended to the whole base path instead of replacing its last segment, so `d`
  against `https://h.example/a/b` gave `https://h.example/a/b/d` rather than
  `https://h.example/a/d`; `.` and `..` were not handled at all; and an absolute
  reference was only recognised for four hard-coded schemes, so `s3://bucket/key`
  was mangled. The resolution now follows section 5.3, and the tests compare
  against the values `URL(string:relativeTo:)` produces.
- **An unmodelled class discarded everything the object held.** 16597 of 20979
  archives have one at the root — `LCFileData`, `NSIBObjectData`,
  `NSManagedObjectModel` — and the reader reported a single line for each. The
  object's fields are in the file whether or not their meaning is known; they
  are now decoded and kept.
- **A cyclic archive was rejected.** Once unmodelled classes were expanded, 2179
  files hit the depth limit: a Core Data model's entity holds its attributes and
  an attribute points back at the entity. A reference into the path being walked
  is now reported as `Cycle` rather than walked until it fails.
- **A shared object was expanded once per reference.** One `.nib` names the same
  button from twelve hundred places; inlining it each time produced 200000 lines
  of output from a 12 KB file, and the whole-machine sweep ran out of memory.
  Objects are expanded once and later references are reported as `Shared(oid)`.
- **A `$top` entry holding anything but a number or a string was rejected.**
  GarageBand's impulse-response files put raw sample data in `$top`; 15 real
  files were refused for carrying metadata the reader did not expect.

### Added

- `urls.plist` fixture: six URLs stored as references against another URL, so
  the base-is-an-URL path and the resolution rules are covered by a file
  Foundation wrote rather than by a hand-built one.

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
