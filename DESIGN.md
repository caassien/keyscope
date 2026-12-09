# How this decodes a keyed archive

Notes for whoever changes this next. The format is not documented by Apple;
what follows was worked out from files Foundation wrote, and each statement is
something a test asserts.

## The three layers

```
bytes ──► Bounds ──► Bplist ──► Archive ──► Node
          reader.mbt  plist.mbt  archive.mbt  render.mbt
```

Each layer is a separate file because each is testable on its own, and because
they fail differently. `reader.mbt` reports offsets, `plist.mbt` reports
structure, `archive.mbt` reports the object graph.

## Layer 1: bounds

Every read goes through `Bounds::require`, including reads whose length came
from the file. A length taken from an untrusted file and used as an index is
the classic parser bug, and the only reliable defence is that no read is
written without the check in front of it.

## Layer 2: the binary plist

### Object tags

The high nibble of a tag is the type; the low nibble is either a count or, when
it is `0xF`, a marker that the count follows as a separate integer object.

| Tag | Type | Count means |
|---|---|---|
| `0x0` | null / false / true / fill | which of the four (0, 8, 9, 15) |
| `0x1` | integer | bytes = 2^nibble |
| `0x2` | real | bytes = 2^nibble, must be 4 or 8 |
| `0x3` | date | must be 3 (eight bytes) |
| `0x4` | data | byte count |
| `0x5` | **ASCII string** | byte count |
| `0x6` | **UTF-16BE string** | code-unit count |
| `0x7` | UTF-8 string | byte count |
| `0x8` | UID | **width minus one** |
| `0xA` | array | element count |
| `0xC` | set | element count |
| `0xD` | dict | pair count |

Three of these are easy to get wrong and each has a test:

**`0x5` is ASCII, not UTF-16.** Swapping them makes every short string come
out as CJK characters, and every long one decode at half its length.

**`0x8`'s nibble is a width, not a value.** `CF$UID` is written `0x80 <byte>` for
a one-byte index. Reading the nibble as the value makes every reference resolve
to 0, which decodes without error and returns the wrong object at the root.

**Integers are only two's complement at eight bytes.** A writer emits a negative
value at eight bytes and everything else in the fewest bytes that hold it
unsigned, so `0x10 0xFF` is 255. Sign-extending from the stored width reads it
as -1. A sixteen-byte integer whose value exceeds `Int64` becomes `Plist::Uint`.

### Two passes

The first pass decodes the objects that hold no references; the second fills in
the containers. Two passes are needed because a container may reference an
object that comes after it in the table, which a keyed archive does routinely:
`$top` references `$objects`, and `$objects` is the last thing in the header.

The second pass is recursive, not a flat loop over the table. A flat loop fills
in one level and leaves everything below it as an empty placeholder, which is
what an early version did: `$top` came back with `$objects` as an empty array,
and the archive decoded to nothing.

## Layer 3: the object graph

### `$objects` is the namespace

A `CF$UID` names a position in the `$objects` **array**, not a position in the
plist's object table. The two coincide only when the archive is laid out so that
`$objects` is the first thing in the table, which it is not: the header
dictionary comes first.

### `$class` is shared

Every object of one class points at the same `$class` entry, whose `$classes`
array names the chain from most specific to `NSObject`. Recording the
*instance's* index instead of the index it points at works when each class has
one instance and fails the moment two objects share a class — which the sample
fixture does, since its outer and nested dictionaries are both
`NSMutableDictionary`.

### Payload keys

| Class | Key | Shape |
|---|---|---|
| `NSNumber`, `__NSCFNumber`, `__NSCFBoolean` | `NS.number` | plist integer or real |
| `NSString`, `NSMutableString` | `NS.string` | plist string |
| `NSDate` | `NS.time` | plist real, seconds since 2001-01-01Z |
| `NSData`, `NSMutableData` | `NS.data` | plist data |
| `NSUUID` | `NS.uuidbytes` | 16 bytes, **already in print order** |
| `NSURL` | `NS.base`, `NS.relative` | references; base is `$null` when absolute |
| `NSArray`, `NSSet` | `NS.objects` | array of references |
| `NSDictionary` | `NS.keys`, `NS.objects` | two parallel reference arrays |

The UUID byte order is worth restating because the wrong answer still looks
like an answer: the sixteen bytes are in the order the canonical hyphenated text
prints them, so no field is reversed. Applying the little-endian reversal that
a `uuid_t` from `uuid_generate` would need produces a well-formed identifier
that is not the archived one.

## What is deliberately not modelled

A class that implements its own `encode(with:)` stores arbitrary keys under its
own name. Decoding those needs the class definition, which the archive does not
carry, so those objects come back as `Node::Other(className)` with the name
preserved. Dropping them silently would be worse.

## Failure modes this had

Written down because each was found by a test rather than by reading the code:

1. **Flat second pass**: nested containers came back empty.
2. **UID nibble read as a value**: every reference resolved to 0.
3. **Sign extension at every width**: three integers in `numbers.plist` became
   -1 while everything else decoded.
4. **`$class` recorded as the instance index**: worked per class until two
   objects shared one.
5. **Reference slot index checked against the table length**: two different
   numbers. 278 real files rejected.
6. **Sixteen-byte integers refused**: one real file holds one, and its value
   does not fit in `Int64`.
7. **`read_ref` validating a slot instead of a target**: a reference past the
   end of the table indexed out of bounds and crashed rather than reporting.