# Test fixtures

Every archive here is written by Foundation's own `NSKeyedArchiver`, from
`make_archives.swift` in this directory. None of them came from anywhere else.

That matters for two reasons. The first is licensing: an archive inside an app
bundle is that app's data, and a package declaring `Apache-2.0` cannot
redistribute it. The second is that an archive we wrote by hand would be an
archive we already understood, so a decoder that misread the format would
misread our fixture the same way and the tests would agree with each other
while both being wrong.

`expected.txt` is what `NSKeyedUnarchiver` decoded from these same files, via
`unarchive.swift`. The differential test compares the library's output against
it line for line, so the thing being checked against is Apple's reader rather
than our idea of what Apple's reader does.

## Regenerating

```console
$ ./make_fixtures.sh
```

Requires macOS with the command line tools. The script builds every archive
twice in separate directories and refuses to install a set that differs
between the two runs. That check is not ceremony: a `Dictionary` literal
iterates in hash order, and two runs of the same Swift program can emit
`$objects` in different orders, so an archive built that way looks fine and is
not reproducible. Every collection in `make_archives.swift` is therefore an
`NSMutableDictionary` or an explicitly ordered array.

## What each fixture is for

| File | Covers |
|---|---|
| `sample.plist` | a mixed document: strings, integers, a real, a boolean, a nested dictionary, an array, opaque data |
| `strings.plist` | the string length boundary — 14, 15 and 16 characters — where the count moves out of the tag nibble and into a separate integer; plus the empty string, non-BMP scalars, and a string whose UTF-16 length differs from its UTF-8 length |
| `numbers.plist` | every stored integer width, at both signs, plus the two ends of `Int64`; and integers written at eight bytes where a shorter width would also have held them |
| `collections.plist` | empty containers, containers three deep, and one object referenced from two places |
| `classes.plist` | the value classes with a payload of their own: `NSDate`, `NSNull`, `NSUUID`, `NSURL`, `NSSet`, empty `NSData` |
| `root_array.plist` | a root that is an array rather than a dictionary |
| `root_string.plist` | a root that is a bare string |

Three of these exist because of a specific mistake:

`strings.plist` covers the fourteen/fifteen boundary because a count below
fifteen lives in the tag's low nibble and a count of fifteen or more does not.
A fixture whose longest string is ten characters never takes the second path,
so getting it wrong changes nothing.

`numbers.plist` covers the widths because a writer only uses two's complement
at eight bytes: it emits a negative value there and everything else in the
fewest bytes that hold it unsigned. A decoder that sign-extends from the stored
width reads `0x10 0xff` as -1 instead of 255. With only small positive numbers
in the fixtures that is invisible.

`classes.plist` covers `NSUUID` because the sixteen bytes are stored in the
order the canonical text prints them, which is the reverse of what a
little-endian struct dump would give. Both readings produce a well-formed UUID;
only one is the archived one.