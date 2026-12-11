# keyscope

Reads the binary property list an `NSKeyedArchiver` writes and rebuilds the
object graph inside it, in pure MoonBit, with no Apple framework.

```console
$ keyscope archive.plist
version 100000
archiver NSKeyedArchiver
root-key root
objects 24

dict
  key count
    int 42
  key data
    data deadbeef
  key flag
    bool true
  key list
    array 3
      int 1
      int 2
      int 3
    end
  ...
```

## What this decodes

A keyed archive is a `bplist00` file whose root object has a fixed shape:

| Key | Holds |
|---|---|
| `$version` | an integer, 100000 today |
| `$archiver` | the string `NSKeyedArchiver` |
| `$top` | a dictionary naming the root object |
| `$objects` | a flat array of every object, referenced by index |

The flatness is the point. A Foundation collection is not nested in the file;
it is an entry in `$objects` holding `CF$UID` back-references to other entries.
Decoding the plist therefore yields a table, and the work here is turning that
table into the tree the archive was made from — following references, reading
each entry's `$class` chain, and modelling the classes Foundation actually
writes.

Nothing in the format carries a type wider than "this is a string". An
`NSNumber` and a `__NSCFNumber` have the same tag; the concrete class lives
only in the `$classes` array, which is why the class chain is read for every
object rather than inferred from its tag.

## Not another plist reader

`Han-Wentao/moonplist` already reads and writes binary and XML property lists,
and it is a better tool than this one for that job: it has an encoder, an XML
side, RFC 6901 pointers and structural editing, none of which are here.

What it does not do is interpret the object graph. A `CF$UID` in its model is an
opaque `Uid(UInt64)` value; following one to the object it names, reading that
object's `$class` chain, and turning the flat `$objects` table into the tree the
archive was made from is the entire job of this library. If all you need is a
plist as data, use `moonplist`. If you need to know that entry 12 is the
dictionary whose `name` key holds the string "keyscope", that is what this does.

## What this is for

This is the encoding behind:

- `.nib` files — every Interface Builder file is one of these
- `NSUserDefaults` values that hold an archived object
- any `NSKeyedArchiver.archivedData(withRootObject:)` blob, including the ones
  inside `.app` bundles, Xcode build artefacts and crash reports

Reading them normally means calling `NSKeyedUnarchiver`, which means running on
Apple's platforms. This library reads them anywhere MoonBit runs, including
WASM, so an archive can be inspected on a Linux CI machine or in a browser.

## Install

```
moon add caassien/keyscope
```

```moonbit nocheck
///|
fn main {
  let bytes = @fs.read_file_to_bytes("archive.plist")
  let archive = @keyscope.parse_archive(bytes)
  println(archive.root.to_json())
}
```

## API

Reading:

- `parse_archive(Bytes) -> Archive` — decode a file
- `parse_bplist(Bytes) -> Bplist` — decode the plist alone, without interpreting
  the archive structure; useful when the file is a plain plist and not an
  archive
- `has_bplist_magic(Bytes) -> Bool` and `is_keyed_archive(Bplist) -> Bool` —
  for a caller walking a directory. The first skips files that are not plists
  without paying an exception per file; the second separates "not an archive"
  from "an archive that would not decode", which are different answers and only
  the second is a bug

Rendering, at two levels:

- `Archive::render()` — the header and every root, as the command line prints it
- `Archive::to_json()` — the same document as JSON, with both `root` (the first)
  and `roots` (all of them)
- `Archive::header()` / `Archive::header_json()` — only what the archive
  declares about itself
- `Node::render(indent)` — one node as indented text
- `Node::to_json()` — one node as JSON

The archive-level renderings are what the command line writes. They live in the
library rather than in `cmd/main` so that a program using the library gets the
same document without assembling it by hand.

`Node` carries `Null`, `Bool`, `Int`, `Uint`, `Real`, `Str`, `Data`, `Date`,
`Uuid`, `Url`, `Set`, `Array` and `Dict`, plus `Opaque(oid, className, fields)`
for a class this version does not model. The class name is kept so that an
unmodelled object is visibly unmodelled rather than passing as a dictionary, and
its fields are kept so that its contents are not thrown away. `Other(className)`
is the degenerate case where even the fields could not be read. `Uint` exists
because a writer may store an integer at sixteen bytes whose value does not fit
in `Int64`.

Two more arms exist because an archive is a graph rather than a tree, and a
tree-shaped answer cannot be produced from a graph without saying what happened
at each junction. `Shared(oid)` is an object already written out elsewhere — one
Interface Builder button is named from twelve hundred places, and repeating it
each time turned a 12 KB file into 200000 lines. `Cycle` is a reference back into
the path being walked, which a Core Data model does on purpose.

## Command line

```
keyscope [options] <file>

  -j, --json     print as JSON instead of indented text
      --header   print only the archive header, not its objects
  -h, --help     print the banner
```

Exit codes: `0` decoded, `1` not decodable, `2` bad arguments.

## Limitations, stated rather than hidden

- **A set's member order is not meaningful.** `Node::Set` keeps a set distinct
  from an array, and its members are printed sorted: the file stores them in
  hash order, which differs between runs, so presenting that order as if it
  carried information would be wrong.
- **`NSNumber` loses its declared type.** The archive records whether the value
  was stored as an integer or a real, and that is what comes out; it does not
  record whether the original was a `CGFloat`, an `Int32` or a `Double`.
- **Custom `NSCoding` classes come out as `Opaque(className, fields)`.** A class
  that implements its own `encode(with:)` stores arbitrary keys under its own
  name; interpreting those needs the class's definition, which the archive does
  not carry. They are decoded anyway, as a tree under the class name, because
  the fields are in the file and most of what a reader wants is inside them: a
  GarageBand loop is `LCFileData`, and its URL is three fields down. Nothing in
  the output claims to know what a field means.
- **Which occurrence of a shared object is the expanded one depends on
  traversal order.** `Shared(oid)` names the second and later appearances, and
  the first is expanded in place. That is a rendering decision made for size, not
  a fact in the file: `oid` is the object's index in `$objects`, so a caller that
  wants the graph rather than the tree can follow it back.
- **This reads; it does not verify.** There is no integrity check in the format
  and none is attempted.

## Testing

The fixtures in `internal/fixtures/` are written by Foundation's own
`NSKeyedArchiver` from source in that directory, so what the tests compare
against is Apple's writer rather than our idea of it. `expected.txt` is the
output of `NSKeyedUnarchiver` reading those same files, and the differential
test compares the two line for line.

`make_fixtures.sh` regenerates everything and checks that two consecutive runs
produce identical bytes before installing them.

The fixtures prove the decoder agrees with Apple's writer on real files; they
do not show which decision produced that agreement. `bplist_wbtest.mbt` builds
malformed files instead — a count that is not an integer, an integer wider than
sixteen bytes, a reference past the end of the table — so each rejection is
exercised rather than assumed.

`plain.plist` is the one fixture that is not an archive: `PropertyListSerialization`
writes a binary plist with none of `$version`, `$archiver`, `$top` or
`$objects`, and Foundation's unarchiver returns nil for it. It is there because
the sweep has to distinguish that from a failure, and it carries a `$objects`
key holding a plain array — the near miss. Without that key a check keyed on
`$objects` instead of `$archiver` passes the test by absence, which is how the
first version of the test failed to catch exactly that mutation.

CI runs on Linux only, and that is the point rather than a simplification. The
library claims to read an Apple format with no Apple framework; the machine
that shows the claim holds is the one with no CoreFoundation on it. The suite
runs twice there, once natively and once on the wasm backend the package asks
for - a native-only run would leave the WASM claim untested, and WASM is the
target this exists for. The macOS
job is defined behind `workflow_dispatch` instead, because hosted macOS arm64
runners are capacity-constrained and the job here once sat in a queue until it
was cancelled — a check that never starts is not a check, and an always-red
build hides the real failure next time. That job also regenerates the fixtures
and fails if the committed bytes moved, which is the one check that genuinely
needs Foundation.

Seventeen mutations were applied to the decoder to check that the tests are not
decorative, and each one broke at least one test:

| Mutation | Caught by |
|---|---|
| ASCII string length doubled | the differential test |
| sign extension applied at every integer width | `numbers.plist` |
| a UID's width taken from its low nibble as a value | the UID width test |
| `$class` recorded as the instance's index | the shared-class test |
| dictionary keys read as text instead of followed | the key-resolution test |
| UUID bytes reversed | `classes.plist` |
| the `-0.0` sign dropped | `numbers.plist` |
| keys sorted with `String::compare` instead of byte order | `sample.plist` |
| dot-segment removal disabled | the URL resolution test |
| a relative path appended instead of replacing the last segment | the URL resolution test |
| a scheme recognised only by `://` | the URL scheme test |
| an unmodelled class's fields dropped | the unmodelled-class test |
| `$class` kept among an unmodelled object's fields | the unmodelled-class test |
| a data value in `$top` refused | the `$top` metadata test |
| an `NSURL` base that is a string treated as unmodelled | the NSURL shapes test |
| the magic checked on one byte instead of eight | the magic test |
| `is_keyed_archive` keyed on `$objects` rather than `$archiver` | `plain.plist` |

## Against the real world

Nine fixtures are a small sample. macOS itself is the larger one, so
`tools/sweep` reads every binary property list it can be pointed at:

```console
$ find /System/Library /Library /Applications -type f > /tmp/paths.txt
$ moon run tools/sweep --target native --release -- /tmp/paths.txt
plists read 130551, plist failures 0, of which archives 20191,
  archives decoded 20191, archive failures 0, not an archive 110360,
  not a binary plist 527978
```

20191 keyed archives, no failures, out of 130551 binary plists on this machine.
The count is larger than the 1588 an earlier sweep reported because that one
only looked at files named `.plist`; the archives that matter most — Interface
Builder `.nib` files, Core Data `.mom` models, GarageBand's `.loopdata` — have
other names.

Two numbers in that line exist because the sweep got them wrong twice. It once
reported `archives decoded 0, archive failures 0` in summary mode: the object
layer only ran under `--json`, so the summary was quiet because it had not
looked, not because nothing had failed — a counter that cannot go down is not a
check. And it treated every ordinary binary plist the object layer declined as
a broken archive, which counted 110360 files that were never archives at all.
A file is an archive if it names an `$archiver`; anything else is `not an
archive`, which is a different outcome from an archive that would not decode.

Running the object layer over all of them found eight bugs that no fixture could
reach, and every one of them was a file the reader had been quietly getting
wrong:

- **`$top` is not always one entry, and its scalars are not roots.** An
  Interface Builder file stores `IB.systemFontUpdateVersion` beside
  `IB.objectdata`; the version is a plain integer. Reading a plain integer as a
  root index made 122 `.nib` files report the version's name as their root key
  while rendering the object data, so the header and the tree disagreed about
  what the archive was.
- **`$top` can hold several references.** `com.apple.networkextension.plist`
  puts four there. Reporting only the first reported a quarter of the file;
  `Archive::roots` now holds all of them.
- **`$top` can hold any value at all.** GarageBand's impulse-response files put
  raw sample data there. A reader that listed the types it expected rejected 15
  files for carrying metadata it had not anticipated.
- **Dictionary keys are not always strings.** That same network configuration
  file keys a dictionary by `NSUUID`. `Node::Dict` held `(String, Node)` pairs
  and rejected the file — and Apple's own `plutil` refuses to convert it to JSON
  for the same reason. Keys are nodes now, with `dict_get` and `dict_keys` for
  the common case.
- **`$objects[0]` is the nil sentinel.** A reference to it means nothing; the
  code returned the four-character string `"$null"`. A `"$null"` at any other
  index is a string the file really contains, and one archive here has two.
- **An unmodelled class is not an empty answer.** 16597 of the 20191 archives
  are a GarageBand `LCFileData` at the root, and 19393 root entries across the
  whole machine name a class this library does not model — `LCFileData`,
  `NSIBObjectData`, `NSManagedObjectModel` — and the reader reported one line
  for each, discarding everything inside.
  The fields are in the file whether or not their meaning is known; they are
  decoded now.
- **An archive is a graph, and it has cycles.** Once unmodelled classes were
  expanded, 2179 files hit the depth limit: a Core Data model's entity holds its
  attributes and an attribute points back at the entity. A reference back into
  the path being walked is reported as `Cycle`.
- **An archive is a graph, and it shares objects.** One `.nib` names the same
  button from twelve hundred places. Inlining it each time produced 200000 lines
  of output from a 12 KB file, and the whole-machine sweep ran out of memory.
  Objects are expanded once, and a later reference is reported as `Shared(oid)`.

The URL handling was wrong in two ways the fixtures could not see, because
Foundation resolves a relative URL before archiving it. `NS.base` is an `NSURL`
object rather than a string whenever one reference was archived against another
— every one of GarageBand's 3579 loop-index files is shaped that way, and each
lost its URL — and the resolution itself did not follow RFC 3986, so a plain
relative path was appended to the whole base path instead of replacing its last
segment. Both are fixed, and `urls.plist` now covers the shape.

### A second implementation

`internal/fixtures/reference/` is a reader written independently from the
format description, and `scripts/crosscheck.py` compares the two field by
field:

```console
$ python3 scripts/crosscheck.py
  ✓ sample.plist
  ...
ALL MATCH

$ python3 scripts/crosscheck.py /tmp/archives.txt
...
317 of 20199 differ only in which occurrence of a shared object was expanded
ALL MATCH
```

It decodes the whole list with one `tools/sweep` process rather than one
`moon run cmd/main` per file. The per-file version is the obvious way to write
it and takes about a second a file, because each invocation rebuilds and starts
the CLI: 20191 files is six hours of process startup rather than of comparison.
The sweep writes one JSON document per line, which is the same output from one
process, and the whole comparison takes 36 seconds.

The second line is the honest limit of the comparison. Which occurrence of a
shared object gets expanded and which get named depends on the order the tree is
walked, and the two readers walk it with different dictionaries. That is a
difference in presentation, so it is counted rather than failed; an archive with
no shared object is compared in full, and a genuine disagreement about a value
shows up there.

Writing it paid for itself several times over. It reproduced the UID width rule
(`0x80 0x01` is a one-byte UID whose value is 1, so the nibble is a width minus
one) and the integer width rule (the nibble is a width *exponent*, so `0x13` is
eight bytes) as bugs in itself — both of which `keyscope` already had right. And
pointing it at real files found two more: a `$null` at an index other than 0 was
being read as the sentinel, and a dictionary keyed by an object was compared by
its repr rather than by its contents.

## License

Apache-2.0. See `LICENSE`.