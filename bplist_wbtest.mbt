// A builder for binary property lists, and the error paths it reaches.
//
// Every rejection in the reader needs a malformed file to reject, and the
// fixtures cannot provide one: they are all well formed, which is the point of
// them. Writing malformed files as literal hex would mean a test whose content
// nobody can read, so this file builds them instead.
//
// The builder deliberately allows producing files no writer would emit — a
// length past the end, a UID pointing outside the table, a trailer that
// disagrees with the table. That is what makes the error paths testable.

///|
/// Byte helpers for building a file.
fn be(v : Int32, width : Int32) -> Array[Int32] {
  // The arithmetic is done in `Int64`. `Int` is 32 bits on this target, and a
  // shift of 32 or more is not a shift of zero: `12 >> 32` returns 12 rather
  // than 0, so an eight-byte big-endian number built with `Int` came out as its
  // low four bytes twice.
  let wide : Int64 = v.to_int64()
  let out : Array[Int32] = []
  let mut i : Int32 = width - 1
  while i >= 0 {
    let shifted : Int64 = wide >> (i * 8)
    out.push((shifted & 0xFFL).to_int())
    i = i - 1
  }
  out
}

///|
/// Concatenates byte arrays.
fn concat(parts : Array[Array[Int32]]) -> Array[Int32] {
  let out : Array[Int32] = []
  for p in parts {
    for b in p {
      out.push(b)
    }
  }
  out
}

///|
/// Turns an integer array into `Bytes`.
fn to_bytes(values : Array[Int32]) -> Bytes {
  let out = Buffer()
  for v in values {
    out.write_byte(v.to_int64().to_byte())
  }
  out.to_bytes()
}

///|
/// A tagged ASCII string object.
fn ascii(s : String) -> Array[Int32] {
  let body : Array[Int32] = []
  let b = @utf8.encode(s)
  for i in 0..<b.length() {
    body.push(b.at(i).to_int())
  }
  let n = s.length()
  if n < 15 {
    concat([[0x50 | n], body])
  } else {
    let count = if n < 256 { [0x10, n] } else { concat([[0x11], be(n, 2)]) }
    concat([[0x5F], count, body])
  }
}

///|
/// A tagged integer object, unsigned, in the fewest bytes that hold it.
fn int_obj(v : Int32) -> Array[Int32] {
  if v == 0 {
    return [0x10, 0x00]
  }
  if v < 256 {
    return [0x10, v]
  }
  if v < 65536 {
    return concat([[0x11], be(v, 2)])
  }
  concat([[0x12], be(v, 4)])
}

///|
/// An array object holding references to the given indices.
fn array_obj(refs : Array[Int32], ref_width : Int32) -> Array[Int32] {
  let n = refs.length()
  let head = if n < 15 {
    [0xA0 | n]
  } else {
    let count = if n < 256 { [0x10, n] } else { concat([[0x11], be(n, 2)]) }
    concat([[0xAF], count])
  }
  let body : Array[Array[Int32]] = []
  for r in refs {
    body.push(be(r, ref_width))
  }
  concat([head, concat(body)])
}

///|
/// A dictionary object with parallel key and value reference lists.
fn dict_obj(
  keys : Array[Int32],
  vals : Array[Int32],
  ref_width : Int32,
) -> Array[Int32] {
  let n = keys.length()
  let head = if n < 15 {
    [0xD0 | n]
  } else {
    let count = if n < 256 { [0x10, n] } else { concat([[0x11], be(n, 2)]) }
    concat([[0xDF], count])
  }
  let body : Array[Array[Int32]] = []
  for r in keys {
    body.push(be(r, ref_width))
  }
  for r in vals {
    body.push(be(r, ref_width))
  }
  concat([head, concat(body)])
}

///|
/// A `CF$UID` object of one byte of payload.
fn uid_obj(v : Int32) -> Array[Int32] {
  [0x80, v]
}

///|
/// Assembles objects into a file.
///
/// Returns the bytes and, for tests that want to corrupt one field, the offset
/// at which the trailer starts.
fn build(
  objects : Array[Array[Int32]],
  root : Int32,
  ref_width : Int32,
) -> (Array[Int32], Int32) {
  let header : Array[Int32] = [0x62, 0x70, 0x6C, 0x69, 0x73, 0x74, 0x30, 0x30]
  // Lay the objects out, recording where each starts.
  let body : Array[Int32] = []
  let offsets : Array[Int32] = []
  for obj in objects {
    offsets.push(8 + body.length())
    for b in obj {
      body.push(b)
    }
  }
  let table_at = 8 + body.length()
  // The offset table entry width has to hold the largest offset.
  let max_offset = if offsets.length() > 0 {
    offsets[offsets.length() - 1]
  } else {
    0
  }
  let off_width = if max_offset < 256 {
    1
  } else if max_offset < 65536 {
    2
  } else {
    4
  }
  let table : Array[Int32] = []
  for o in offsets {
    for b in be(o, off_width) {
      table.push(b)
    }
  }
  let trailer = concat([
    [0, 0, 0, 0, 0, 0], // unused
    [off_width, ref_width],
    be(objects.length(), 8),
    be(root, 8),
    be(table_at, 8),
  ])
  (concat([header, body, table, trailer]), 8 + body.length() + table.length())
}

///|
/// A minimal well-formed archive: `$version`, `$archiver`, `$top`, `$objects`.
///
/// The object references are fixed at width 1 and the table is small, so the
/// numbers below are also the indices.
fn minimal_archive() -> Array[Int32] {
  // 0 root dict, 1 "$version", 2 "$archiver", 3 "$top", 4 "$objects",
  // 5 100000, 6 "NSKeyedArchiver", 7 top dict, 8 "root", 9 uid 1, 10 $objects array
  let objects : Array[Array[Int32]] = [
    dict_obj([1, 2, 3, 4], [5, 6, 7, 10], 1), // 0
    ascii("$version"), // 1
    ascii("$archiver"), // 2
    ascii("$top"), // 3
    ascii("$objects"), // 4
    int_obj(100000), // 5
    ascii("NSKeyedArchiver"), // 6
    dict_obj([8], [9], 1), // 7   $top = {root: uid 0}
    ascii("root"), // 8
    // A CF$UID names a position in the `$objects` array, not a position in the
    // object table. UID 0 is therefore the array's first entry, which is object
    // 11 - the string - and not object 0, which is the archive's own header
    // dictionary.
    uid_obj(0), // 9
    array_obj([11], 1), // 10   $objects
    ascii("hello"), // 11
  ]
  let (bytes, _) = build(objects, 0, 1)
  bytes
}

///|
/// The builder produces a file the reader accepts, so every rejection below is
/// a rejection of a mutation rather than of a broken builder.
test "generator: the minimal archive decodes" {
  let raw = to_bytes(minimal_archive())
  let a = parse_archive(raw)
  assert_eq(a.version, 100000L, msg="version")
  assert_eq(a.archiver, "NSKeyedArchiver", msg="archiver")
  assert_eq(a.root_key, "root", msg="root key")
  // `object_count` is the number of entries in the archive's `$objects`
  // array, not the number of objects in the plist table beneath it. The
  // fixture's array holds one entry, so that is 1.
  assert_eq(a.object_count, 1, msg="object count")
  assert_eq(a.root.render(""), "str hello\n")
}

///|
/// A version word other than `st00` is refused as unsupported, not decoded.
test "reject: an unknown plist version" {
  let bytes = minimal_archive()
  // Bytes 6 and 7 are "00"; make them "01".
  let mutated = mutate(bytes, [6, 7], [0x30, 0x31])
  assert_true(
    try {
      let _ = parse_archive(to_bytes(mutated))
      false
    } catch {
      Unsupported(what~) => what.contains("version")
      _ => false
    },
  )
}

///|
/// Replaces bytes at the given positions.
fn mutate(
  bytes : Array[Int32],
  at : Array[Int32],
  values : Array[Int32],
) -> Array[Int32] {
  let out = bytes.copy()
  for i in 0..<at.length() {
    out[at[i]] = values[i]
  }
  out
}

///|
/// A trailer claiming a root index outside the object table is refused.
test "reject: a root index past the end of the object table" {
  let (_, trailer_at) = build(minimal_archive_objects(), 0, 1)
  let bytes = minimal_archive()
  // The root index sits 16 bytes into the trailer, as an 8-byte big-endian
  // number.
  let at : Array[Int32] = []
  let values : Array[Int32] = []
  for i in 0..<8 {
    at.push(trailer_at + 16 + i)
    // 999, which is past the 12 objects the file has.
    values.push(be(999, 8)[i])
  }
  assert_true(
    try {
      let _ = parse_archive(to_bytes(mutate(bytes, at, values)))
      false
    } catch {
      BadValue(field~, ..) => field.contains("root object index")
      _ => false
    },
  )
}

///|
/// The object list the minimal archive is built from.
fn minimal_archive_objects() -> Array[Array[Int32]] {
  [
    dict_obj([1, 2, 3, 4], [5, 6, 7, 10], 1),
    ascii("$version"),
    ascii("$archiver"),
    ascii("$top"),
    ascii("$objects"),
    int_obj(100000),
    ascii("NSKeyedArchiver"),
    dict_obj([8], [9], 1),
    ascii("root"),
    uid_obj(0),
    array_obj([11], 1),
    ascii("hello"),
  ]
}

///|
/// An offset-table entry pointing before the object area is refused rather than
/// read.
test "reject: an object offset inside the header" {
  let objects = minimal_archive_objects()
  let (bytes, _) = build(objects, 0, 1)
  // The offset table's first entry is 8; point it at 4 instead, which is inside
  // the magic. Finding it means computing where the table starts, so the
  // mutation is done through the trailer rather than by guessing.
  let table_at = read_be(bytes, bytes.length() - 8)
  let mutated = mutate(bytes, [table_at], [4])
  assert_true(
    try {
      let _ = parse_archive(to_bytes(mutated))
      false
    } catch {
      Inconsistent(what~, ..) => what == "object offset"
      _ => false
    },
  )
}

///|
/// Reads a big-endian 8-byte integer from a byte array.
fn read_be(bytes : Array[Int32], at : Int32) -> Int32 {
  let mut v = 0
  for i in 0..<8 {
    v = (v << 8) | bytes[at + i]
  }
  v
}

///|
/// A reference index past the end of the table is refused.
test "reject: a reference to an object that is not in the table" {
  let objects : Array[Array[Int32]] = minimal_archive_objects()
  // Make `$objects` hold one entry that points at index 200, which does not
  // exist.
  objects[10] = array_obj([200], 1)
  let (bytes, _) = build(objects, 0, 1)
  assert_true(
    try {
      let _ = parse_archive(to_bytes(bytes))
      false
    } catch {
      BadValue(field~, ..) => field == "object reference"
      _ => false
    },
  )
}

///|
/// An archive with no `$objects` key is refused, and the message names the key.
///
/// This was written with `detail.contains("$objects") || what == "archive"`,
/// and the second half made it unable to fail: `what == "archive"` is true of
/// several rejections that have nothing to do with `$objects`, so the test
/// passed even when the wrong key was reported. Asserting the field name and
/// the message separately is what pins it down.
test "reject: an archive missing $objects" {
  // Drop the `$objects` pair from the root dictionary, leaving three keys.
  let objects : Array[Array[Int32]] = minimal_archive_objects()
  objects[0] = dict_obj([1, 2, 3], [5, 6, 7], 1)
  let (bytes, _) = build(objects, 0, 1)
  let message = try {
    let _ = parse_archive(to_bytes(bytes))
    ""
  } catch {
    Inconsistent(what~, detail~) => "\{what}: \{detail}"
    e => "wrong error: \{e.to_string()}"
  }
  assert_eq(message, "archive: $objects is missing")
}

///|
/// The sibling check: a `$objects` that is present but not an array is
/// reported against `$objects`, not against the archive.
///
/// The two rejections share a word, so a test that accepted either would not
/// distinguish a reader that looks for the key from one that only checks its
/// type.
test "reject: $objects that is not an array" {
  let objects : Array[Array[Int32]] = minimal_archive_objects()
  // Replace the `$objects` value (object 10, the array) with a string.
  objects[10] = ascii("not an array")
  let (bytes, _) = build(objects, 0, 1)
  let message = try {
    let _ = parse_archive(to_bytes(bytes))
    ""
  } catch {
    Inconsistent(what~, detail~) => "\{what}: \{detail}"
    e => "wrong error: \{e.to_string()}"
  }
  assert_eq(message, "$objects: not an array")
}

///|
/// An extended count whose tag is not an integer is refused.
///
/// A container with fifteen or more entries stores its count as a separate
/// object just past the tag. That object must be an integer; a file whose
/// count is, say, a string is describing a container it cannot describe, and
/// the reader says so rather than reading a string as a number.
test "reject: an extended count that is not an integer" {
  let objects = minimal_archive_objects()
  // Object 10 is `$objects`, an array holding one reference. Rewrite it as an
  // array whose extended count is a string tag rather than an integer tag.
  objects[10] = [0xAF, 0x50, 0x01, 0x00]
  let (bytes, _) = build(objects, 0, 1)
  assert_true(
    try {
      let _ = parse_archive(to_bytes(bytes))
      false
    } catch {
      Inconsistent(what~, ..) => what == "extended count"
      _ => false
    },
  )
}

///|
/// An integer wider than sixteen bytes is refused.
///
/// The width is stored as a power of two in the tag's low nibble. Sixteen bytes
/// is real - a writer uses it for a value that will not fit in `Int64`, and
/// `/System/Library/Extensions` contains such files - while wider than that is
/// not a width any writer emits.
test "reject: an integer wider than sixteen bytes" {
  // Nibble 5 asks for thirty-two bytes.
  let objects : Array[Array[Int32]] = [
    [
      0x15, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0,
    ],
  ]
  let (bytes, _) = build(objects, 0, 1)
  assert_true(
    try {
      let _ = parse_bplist(to_bytes(bytes))
      false
    } catch {
      BadValue(field~, ..) => field.contains("integer width")
      _ => false
    },
  )
}

///|
/// A sixteen-byte integer is read, and a value past `Int64` comes out as an
/// unsigned node rather than being truncated or refused.
///
/// The value is 0x8000_0010_0000_0000, which is what
/// `AGXMetalPerfCountersExternal.plist` holds at its `Select` key and which does
/// not fit in a signed 64-bit integer.
test "integer: sixteen bytes is read, high values as unsigned" {
  let objects : Array[Array[Int32]] = [
    [
      // tag, then exactly sixteen bytes holding 0x8000_0010_0000_0000.
      0x14, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x10,
      0x00, 0x00, 0x00, 0x00,
    ],
  ]
  let (bytes, _) = build(objects, 0, 1)
  match parse_bplist(to_bytes(bytes)).objects[0] {
    Uint(u) => assert_eq(u.to_string(), "9223372105574252544")
    Int(i) => fail("read as a signed integer: \{i}")
    _ => fail("read as something other than an integer")
  }
}

///|
/// A UID wider than eight bytes is refused.
test "reject: a UID wider than eight bytes" {
  let objects : Array[Array[Int32]] = [
    [0x8F, 0x10, 0x09, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  ]
  let (bytes, _) = build(objects, 0, 1)
  assert_true(
    try {
      let _ = parse_bplist(to_bytes(bytes))
      false
    } catch {
      BadValue(field~, ..) => field.contains("UID width")
      _ => false
    },
  )
}

///|
/// A real number stored at a width other than 4 or 8 bytes is refused.
test "reject: a real of unusual width" {
  let objects : Array[Array[Int32]] = [[0x21, 0x00, 0x00]]
  let (bytes, _) = build(objects, 0, 1)
  assert_true(
    try {
      let _ = parse_bplist(to_bytes(bytes))
      false
    } catch {
      Unsupported(what~) => what.contains("real width")
      _ => false
    },
  )
}

///|
/// A date stored at a width other than eight bytes is refused.
test "reject: a date that is not an eight-byte real" {
  let objects : Array[Array[Int32]] = [[0x31, 0x00, 0x00, 0x00, 0x00]]
  let (bytes, _) = build(objects, 0, 1)
  assert_true(
    try {
      let _ = parse_bplist(to_bytes(bytes))
      false
    } catch {
      Unsupported(what~) => what.contains("date object")
      _ => false
    },
  )
}

///|
/// An unpaired surrogate in a UTF-16BE string is refused rather than decoded
/// into a character that cannot exist.
test "reject: an unpaired UTF-16 surrogate" {
  // A UTF-16 string of one code unit holding 0xD800, which is the start of a
  // pair with nothing following it.
  let objects : Array[Array[Int32]] = [[0x61, 0xD8, 0x00]]
  let (bytes, _) = build(objects, 0, 1)
  assert_true(
    try {
      let _ = parse_bplist(to_bytes(bytes))
      false
    } catch {
      BadValue(field~, ..) => field.contains("surrogate")
      _ => false
    },
  )
}

///|
/// An offset-table entry that points past the table is refused.
test "reject: an object offset past the object area" {
  let objects = minimal_archive_objects()
  let (bytes, _) = build(objects, 0, 1)
  let table_at = read_be(bytes, bytes.length() - 8)
  // Point the first entry at the table's own first byte, which is not an
  // object.
  let mutated = mutate(bytes, [table_at], [table_at & 0xFF])
  assert_true(
    try {
      let _ = parse_bplist(to_bytes(mutated))
      false
    } catch {
      Inconsistent(what~, ..) => what == "object offset"
      _ => false
    },
  )
}

///|
/// A trailer claiming more objects than the offset table can hold is refused.
test "reject: an object count the table cannot hold" {
  let bytes = minimal_archive()
  // The object count sits 24 bytes into the trailer. Claim 200 objects where
  // there are 12, so the offset table runs past the trailer.
  let trailer_at = bytes.length() - 32
  let at : Array[Int32] = []
  let values : Array[Int32] = []
  for i in 0..<8 {
    at.push(trailer_at + 8 + i)
    values.push(be(200, 8)[i])
  }
  assert_true(
    try {
      let _ = parse_bplist(to_bytes(mutate(bytes, at, values)))
      false
    } catch {
      OutOfBounds(what~, ..) => what == "offset table"
      Inconsistent(what~, ..) => what == "offset table"
      _ => false
    },
  )
}

///|
/// A `$top` holding a scalar beside a reference reports the reference's key as
/// the root, and keeps the scalar as metadata.
///
/// This is the Interface Builder layout: `IB.systemFontUpdateVersion` is a
/// plain integer sitting next to `IB.objectdata`. A reader that took the first
/// entry accepted that integer as a root index and reported the version's name
/// as the root key while rendering the object data, so the header and the tree
/// described different things.
test "graph: a scalar in $top is metadata, not a root" {
  // 0 header, 1 "$version", 2 "$archiver", 3 "$top", 4 "$objects",
  // 5 100000, 6 "NSKeyedArchiver", 7 $top dict, 8 "IB.version", 9 7,
  // 10 "IB.objectdata", 11 uid 0, 12 $objects, 13 "payload"
  let objects : Array[Array[Int32]] = [
    dict_obj([1, 2, 3, 4], [5, 6, 7, 12], 1),
    ascii("$version"),
    ascii("$archiver"),
    ascii("$top"),
    ascii("$objects"),
    int_obj(100000),
    ascii("NSKeyedArchiver"),
    // $top = { "IB.version": 7, "IB.objectdata": uid 0 }. The 7 is a bare
    // integer, not a reference. If the reader treated it as an index it would
    // have to be within the table, so the assertion below ("root is
    // IB.objectdata") is what catches that, not the value itself.
    dict_obj([8, 10], [9, 11], 1),
    ascii("IB.version"),
    int_obj(7),
    ascii("IB.objectdata"),
    uid_obj(0),
    array_obj([13], 1),
    ascii("payload"),
  ]
  let (bytes, _) = build(objects, 0, 1)
  let a = parse_archive(to_bytes(bytes))
  assert_eq(a.root_key, "IB.objectdata")
  assert_eq(a.root.render(""), "str payload\n")
  assert_eq(a.roots.length(), 1)
  assert_eq(a.top.length(), 1)
  assert_eq(a.top[0].0, "IB.version")
  assert_eq(a.top[0].1, "7")
}

///|
/// A `$top` holding several references keeps all of them.
///
/// `com.apple.networkextension.plist` puts four there. Reporting only the first
/// would report a quarter of the file.
test "graph: every reference in $top is a root" {
  // $top = { "a": uid 0, "b": uid 1 }, $objects = ["first", "second"]
  let objects : Array[Array[Int32]] = [
    dict_obj([1, 2, 3, 4], [5, 6, 7, 12], 1), // 0
    ascii("$version"), // 1
    ascii("$archiver"), // 2
    ascii("$top"), // 3
    ascii("$objects"), // 4
    int_obj(100000), // 5
    ascii("NSKeyedArchiver"), // 6
    dict_obj([8, 9], [10, 11], 1), // 7  $top = {a: uid 0, b: uid 1}
    ascii("a"), // 8
    ascii("b"), // 9
    uid_obj(0), // 10
    uid_obj(1), // 11
    array_obj([12, 13], 1), // 12  $objects
    ascii("first"), // 13
    ascii("second"), // 14
  ]
  // The array has to point at 13 and 14, so rebuild it with both.
  let fixed : Array[Array[Int32]] = objects.copy()
  fixed[12] = array_obj([13, 14], 1)
  let (bytes, _) = build(fixed, 0, 1)
  let a = parse_archive(to_bytes(bytes))
  assert_eq(a.roots.length(), 2, msg="both roots should be kept")
  assert_eq(a.roots[0].0, "a")
  assert_eq(a.roots[0].1.render(""), "str first\n")
  assert_eq(a.roots[1].0, "b")
  assert_eq(a.roots[1].1.render(""), "str second\n")
}

///|
/// The `$null` sentinel at `$objects[0]` decodes to null.
test "graph: the nil sentinel decodes to null" {
  // $top = { root: uid 0 }; $objects = ["$null"]
  let objects : Array[Array[Int32]] = [
    dict_obj([1, 2, 3, 4], [5, 6, 7, 10], 1), // 0
    ascii("$version"), // 1
    ascii("$archiver"), // 2
    ascii("$top"), // 3
    ascii("$objects"), // 4
    int_obj(100000), // 5
    ascii("NSKeyedArchiver"), // 6
    dict_obj([8], [9], 1), // 7
    ascii("root"), // 8
    uid_obj(0), // 9
    array_obj([11], 1), // 10
    ascii("$null"), // 11
  ]
  let (bytes, _) = build(objects, 0, 1)
  let a = parse_archive(to_bytes(bytes))
  assert_eq(a.root.render(""), "null\n")
}

///|
/// A class the decoder does not model keeps the fields the archive stored.
///
/// Dropping them would be easy to reintroduce, because the class name alone
/// looks like a complete answer, so the field is asserted by value. `$class` is
/// the decoder's own bookkeeping and must not appear among the fields.
test "graph: an unmodelled class keeps its fields" {
  // `$objects` holds five entries, and a `CF$UID` names one of *those*, not one
  // of the plist objects that make them up:
  //
  //   $objects[0]  object 11, the instance
  //   $objects[1]  object 12, its $class entry
  //   $objects[2]  object 21, the value 120.0
  //   $objects[3]  object 19, "MyClass"
  //   $objects[4]  object 20, "NSObject"
  let objects : Array[Array[Int32]] = [
    //  0  the archive dictionary
    dict_obj([1, 2, 3, 4], [5, 6, 7, 8], 2),
    //  1  "$version"
    ascii("$version"),
    //  2  "$archiver"
    ascii("$archiver"),
    //  3  "$top"
    ascii("$top"),
    //  4  "$objects"
    ascii("$objects"),
    //  5  100000
    int_obj(100000),
    //  6  "NSKeyedArchiver"
    ascii("NSKeyedArchiver"),
    //  7  $top = { root: uid 0 }
    dict_obj([9], [10], 2),
    //  8  $objects = [ 11, 12, 21, 19, 20 ]
    array_obj([11, 12, 21, 19, 20], 2),
    //  9  "root"
    ascii("root"),
    // 10  the UID naming $objects[0]
    uid_obj(0),
    // 11  the instance: { $class: uid 1, bpm: uid 2 }
    dict_obj([13, 14], [15, 16], 2),
    // 12  the $class entry: { $classes: [ uid 3, uid 4 ] }
    dict_obj([17], [18], 2),
    // 13  "$class"
    ascii("$class"),
    // 14  "bpm"
    ascii("bpm"),
    // 15  uid 1, the $class entry
    uid_obj(1),
    // 16  uid 2, the value
    uid_obj(2),
    // 17  "$classes"
    ascii("$classes"),
    // 18  the chain, most specific first. Its entries are *object* indices,
    // and they happen to be the same numbers as the $objects positions here,
    // which makes a mistake in either direction invisible: entries 3 and 4
    // hold "MyClass" and "NSObject".
    array_obj([19, 20], 2),
    // 19  "MyClass"
    ascii("MyClass"),
    // 20  "NSObject"
    ascii("NSObject"),
    // 21  120.0 as a four-byte real
    concat([[0x22], be(0x42F00000, 4)]),
  ]
  // References are two bytes wide: the table has 22 entries and a one-byte
  // reference holds only 0..255, which it would wrap at 21 without complaint.
  let (bytes, _) = build(objects, 0, 2)
  let a = parse_archive(to_bytes(bytes))
  let text = a.root.render("")
  assert_true(text.contains("other MyClass"), msg=text)
  assert_true(text.contains("field bpm"), msg=text)
  assert_true(text.contains("real 120.0"), msg=text)
  assert_false(
    text.contains("$class"),
    msg="bookkeeping leaked into fields: \{text}",
  )
}

///|
/// A `$top` entry may hold any value, not just a number or a string.
///
/// GarageBand's impulse-response files put raw sample data in `$top` under keys
/// like `Channel0`, and refusing it rejected 15 real files. The rule a reader
/// should apply is "a reference is a root, anything else is metadata" rather
/// than "these five types are the ones I expected".
test "graph: a data value in $top is metadata" {
  // $top = { root: uid 0, blob: <data 01 02> }; $objects = [ "hello" ]
  let objects : Array[Array[Int32]] = [
    dict_obj([1, 2, 3, 4], [5, 6, 7, 8], 1), // 0
    ascii("$version"), // 1
    ascii("$archiver"), // 2
    ascii("$top"), // 3
    ascii("$objects"), // 4
    int_obj(100000), // 5
    ascii("NSKeyedArchiver"), // 6
    // $top holds a reference and a data value.
    dict_obj([9, 10], [11, 12], 1), // 7
    array_obj([13], 1), // 8
    ascii("root"), // 9
    ascii("blob"), // 10
    uid_obj(0), // 11
    [0x42, 0x01, 0x02], // 12  a two-byte data object
    ascii("hello"), // 13
  ]
  let (bytes, _) = build(objects, 0, 1)
  let a = parse_archive(to_bytes(bytes))
  assert_eq(a.root_key, "root")
  assert_eq(a.root.render(""), "str hello\n")
  assert_eq(a.top.length(), 1)
  assert_eq(a.top[0].0, "blob")
  assert_eq(a.top[0].1, "data 0102")
}

///|
/// The archive dictionary's own fields are each checked, and each rejection
/// names the field it is about.
///
/// These were uncovered by the fixtures for the obvious reason: Foundation does
/// not write a malformed archive, so no fixture can reach them. A test that
/// only asserts "an error was raised" would pass on the wrong error, so each
/// expected message is written out.
fn refusal(objects : Array[Array[Int32]]) -> String {
  let (bytes, _) = build(objects, 0, 1)
  try {
    let a = parse_archive(to_bytes(bytes))
    "no error; root is \{a.root.render("")}"
  } catch {
    Inconsistent(what~, detail~) => "\{what}: \{detail}"
    BadValue(field~, value~) => "\{field}: \{value}"
    e => "wrong error kind: \{e.to_string()}"
  }
}

///|
/// The root object must be a dictionary.
test "reject: an archive root that is not a dictionary" {
  let objects = minimal_archive_objects()
  // The root object becomes a string instead of the archive dictionary.
  objects[0] = ascii("not a dictionary")
  assert_eq(refusal(objects), "archive: the root object is not a dictionary")
}

///|
/// `$version` must be present and must be an integer.
test "reject: $version is missing or not an integer" {
  let missing = minimal_archive_objects()
  // Keep $archiver, $top and $objects; drop $version.
  missing[0] = dict_obj([2, 3, 4], [6, 7, 10], 1)
  assert_eq(refusal(missing), "archive: $version is missing")
  let wrong = minimal_archive_objects()
  // $version now names the string "hello" instead of the integer 100000.
  wrong[0] = dict_obj([1, 2, 3, 4], [11, 6, 7, 10], 1)
  assert_eq(refusal(wrong), "$version: not an integer")
}

///|
/// `$archiver` must be present and must be a string.
test "reject: $archiver is missing or not a string" {
  let missing = minimal_archive_objects()
  missing[0] = dict_obj([1, 3, 4], [5, 7, 10], 1)
  assert_eq(refusal(missing), "archive: $archiver is missing")
  let wrong = minimal_archive_objects()
  // $archiver now names the integer 100000.
  wrong[0] = dict_obj([1, 2, 3, 4], [5, 5, 7, 10], 1)
  assert_eq(refusal(wrong), "$archiver: not a string")
}

///|
/// `$top` must be present, must be a dictionary, and must not be empty.
test "reject: $top is missing, is not a dictionary, or is empty" {
  let missing = minimal_archive_objects()
  missing[0] = dict_obj([1, 2, 4], [5, 6, 10], 1)
  assert_eq(refusal(missing), "archive: $top is missing")
  let wrong = minimal_archive_objects()
  // $top now names the string "hello".
  wrong[0] = dict_obj([1, 2, 3, 4], [5, 6, 11, 10], 1)
  assert_eq(refusal(wrong), "$top: not a dictionary")
  let empty = minimal_archive_objects()
  // $top becomes an empty dictionary.
  empty[7] = dict_obj([], [], 1)
  assert_eq(refusal(empty), "$top: is empty")
}

///|
/// A `$top` entry whose reference is past the end of the table is refused, and
/// the value it named is reported.
test "reject: a $top reference past the end of the table" {
  let objects = minimal_archive_objects()
  // The UID that names $objects[0] becomes one naming $objects[200].
  objects[9] = [0x81, 0x00, 200]
  assert_eq(refusal(objects), "root object index: 200")
}

///|
/// A `$top` that names no reference at all has nothing to decode.
///
/// This is distinct from an empty `$top`: the entries are there, but every one
/// of them is metadata. Reporting the archive as empty would be wrong about
/// which of the two mistakes the file made.
test "reject: a $top naming no object" {
  let objects = minimal_archive_objects()
  // $top = { version: 5 }, with no reference in it.
  objects[7] = dict_obj([8], [5], 1)
  objects[8] = ascii("version")
  assert_eq(refusal(objects), "$top: names no object to decode")
}

///|
/// A `$class` that points outside the table is refused.
test "reject: a $class reference past the end of the table" {
  let objects : Array[Array[Int32]] = []
  for o in minimal_archive_objects() {
    objects.push(o)
  }
  // Give $objects[0] a $class that names $objects[200].
  objects.push(ascii("$class")) // 12
  objects.push([0x81, 0x00, 200]) // 13  a UID naming entry 200
  objects[11] = dict_obj([12], [13], 1)
  // The string at 11 was the root; make the root a classed object instead.
  objects[10] = array_obj([14], 1) // 14, built below
  objects.push(dict_obj([12], [13], 1)) // 14
  assert_eq(refusal(objects), "$class reference: 200")
}

///|
/// A `$class` entry with no `$classes` array, or a `$classes` array holding a
/// non-string, is refused.
test "reject: a malformed $class entry" {
  // $objects = [ the instance, the $class entry ]
  // The instance names entry 1 as its $class; entry 1 is a dictionary with no
  // `$classes` key, which is the shape a truncated writer would leave.
  let objects : Array[Array[Int32]] = [
    dict_obj([1, 2, 3, 4], [5, 6, 7, 8], 1), // 0
    ascii("$version"), // 1
    ascii("$archiver"), // 2
    ascii("$top"), // 3
    ascii("$objects"), // 4
    int_obj(100000), // 5
    ascii("NSKeyedArchiver"), // 6
    dict_obj([9], [10], 1), // 7  $top = { root: uid 0 }
    array_obj([12, 13], 1), // 8  $objects
    ascii("root"), // 9
    uid_obj(0), // 10
    ascii("$class"), // 11
    dict_obj([11], [14], 1), // 12 the instance: $class = uid 1
    dict_obj([], [], 1), // 13 the $class entry, with no $classes
    uid_obj(1), // 14
  ]
  assert_eq(refusal(objects), "$class: has no $classes array")
}

///|
/// A `$classes` array holding something that is not a string is refused.
test "reject: a $classes entry that is not a string" {
  let objects : Array[Array[Int32]] = [
    dict_obj([1, 2, 3, 4], [5, 6, 7, 8], 1), // 0
    ascii("$version"), // 1
    ascii("$archiver"), // 2
    ascii("$top"), // 3
    ascii("$objects"), // 4
    int_obj(100000), // 5
    ascii("NSKeyedArchiver"), // 6
    dict_obj([9], [10], 1), // 7
    array_obj([12, 13], 1), // 8
    ascii("root"), // 9
    uid_obj(0), // 10
    ascii("$class"), // 11
    dict_obj([11], [14], 1), // 12 the instance
    dict_obj([15], [16], 1), // 13 the $class entry
    uid_obj(1), // 14
    ascii("$classes"), // 15
    array_obj([5], 1), // 16 $classes = [ the integer 100000 ]
  ]
  assert_eq(refusal(objects), "$classes: an entry is not a string")
}

///|
/// A `$class` reference pointing at something that is not a dictionary is
/// refused.
test "reject: a $class pointing at a non-dictionary" {
  let objects : Array[Array[Int32]] = [
    dict_obj([1, 2, 3, 4], [5, 6, 7, 8], 1), // 0
    ascii("$version"), // 1
    ascii("$archiver"), // 2
    ascii("$top"), // 3
    ascii("$objects"), // 4
    int_obj(100000), // 5
    ascii("NSKeyedArchiver"), // 6
    dict_obj([9], [10], 1), // 7
    array_obj([12, 13], 1), // 8
    ascii("root"), // 9
    uid_obj(0), // 10
    ascii("$class"), // 11
    dict_obj([11], [14], 1), // 12 the instance
    ascii("not a dictionary"), // 13 the $class target
    uid_obj(1), // 14
  ]
  assert_eq(
    refusal(objects),
    "$class reference: points at an object that is not a dictionary",
  )
}

///|
/// An archive whose root is one object of the named class, holding one field.
///
/// The field's key is part of the call because each modelled class reads a
/// different one (`NS.number`, `NS.string`, `NS.time`, ...), and a test that
/// wants to see a value come out has to store it where the class looks.
///
/// `$objects` layout, which the indices below refer to:
///
///   0  the instance
///   1  its `$class` entry
///   2  the field's value
///   3  the class name
///   4  "NSObject"
///
/// Everything else is the archive's own structure and comes before or after
/// that block.
fn object_with(
  class_name : String,
  field_key : String,
  value : Array[Int32],
) -> Array[Array[Int32]] {
  [
    //  0  the archive dictionary
    dict_obj([1, 2, 3, 4], [5, 6, 7, 8], 1),
    //  1..4  its four keys
    ascii("$version"),
    ascii("$archiver"),
    ascii("$top"),
    ascii("$objects"),
    //  5  the version
    int_obj(100000),
    //  6  the archiver name
    ascii("NSKeyedArchiver"),
    //  7  $top = { root: uid 0 }
    dict_obj([9], [10], 1),
    //  8  $objects = [ 11, 12, 13, 16, 17 ]: the instance, its class
    //     entry, the value, and the two class names.
    array_obj([11, 12, 13, 16, 17], 1),
    //  9  "root"
    ascii("root"),
    // 10  uid 0
    uid_obj(0),
    // 11  the instance: { $class: uid 1, <field_key>: uid 2 }
    dict_obj([14, 15], [20, 13], 1),
    // 12  the $class entry: { $classes: [ uid 3, uid 4 ] }
    dict_obj([18], [19], 1),
    // 13  the field's value, supplied by the caller
    value,
    // 14  "$class"
    ascii("$class"),
    // 15  the field's key
    ascii(field_key),
    // 16  the class name
    ascii(class_name),
    // 17  "NSObject"
    ascii("NSObject"),
    // 18  "$classes"
    ascii("$classes"),
    // 19  the chain: objects 16 and 17, the two class names
    array_obj([16, 17], 1),
    // 20  uid 1, which names $objects[1] - the $class entry
    uid_obj(1),
  ]
}

///|
/// Renders the single object an `object_with` archive holds.
fn root_text(
  class_name : String,
  field_key : String,
  value : Array[Int32],
) -> String raise {
  let (bytes, _) = build(object_with(class_name, field_key, value), 0, 1)
  parse_archive(to_bytes(bytes)).root.render("")
}

///|
/// An eight-byte real object.
///
/// Eight bytes rather than four because a four-byte float is a different value:
/// 1.5 round-trips, but the width in the file is what decides how the reader
/// reads it, and a test that used the narrow one would not exercise the wide
/// path the fixtures use.
fn real_obj(d : Double) -> Array[Int32] {
  let bits = d.reinterpret_as_uint64().reinterpret_as_int64()
  concat([
    [0x23],
    be((bits >> 32).to_int(), 4),
    be((bits & 0xFFFF_FFFFL).to_int(), 4),
  ])
}

///|
/// Each modelled class reads its own payload key, and the node type it
/// produces is asserted individually.
///
/// The fixtures exercise all of these, but through the differential test, which
/// only says the whole rendering matched. A branch that produced a plausible
/// wrong answer would pass there if no fixture happened to contain that class;
/// these pin each one down.
test "class: each modelled class produces its node" {
  // Numbers: the boolean flag and the two numeric widths.
  assert_eq(root_text("__NSCFBoolean", "NS.number", int_obj(1)), "bool true\n")
  assert_eq(root_text("__NSCFBoolean", "NS.number", int_obj(0)), "bool false\n")
  assert_eq(root_text("NSNumber", "NS.number", int_obj(42)), "int 42\n")
  assert_eq(root_text("__NSCFNumber", "NS.number", real_obj(1.5)), "real 1.5\n")
  // A string.
  assert_eq(root_text("NSString", "NS.string", ascii("hi")), "str hi\n")
  assert_eq(root_text("NSMutableString", "NS.string", ascii("hi")), "str hi\n")
  // A date stored as a real, and one stored as an integer. Foundation writes
  // the first; the second is legal and a reader that only accepted a real
  // would reject it.
  assert_eq(root_text("NSDate", "NS.time", real_obj(0.0)), "date 0.0\n")
  assert_eq(root_text("__NSDate", "NS.time", int_obj(7200)), "date 7200.0\n")
  // A byte string, including the empty one.
  assert_eq(root_text("NSData", "NS.data", [0x42, 0xDE, 0xAD]), "data dead\n")
  assert_eq(root_text("NSMutableData", "NS.data", [0x40]), "data \n")
  // A UUID.
  assert_eq(
    root_text(
      "NSUUID",
      "NS.uuidbytes",
      concat([
        // 0x4F means "data, count stored separately"; the count is sixteen,
        // which is an integer object of its own.
        [0x4F],
        int_obj(16),
        [
          0x6F, 0x96, 0x19, 0xFF, 0x8B, 0x86, 0xD0, 0x11, 0xB4, 0x2D, 0x00, 0xC0,
          0x4F, 0xC9, 0x64, 0xFF,
        ],
      ]),
    ),
    "uuid 6f9619ff-8b86-d011-b42d-00c04fc964ff\n",
  )
  // NSNull is a class with no payload at all.
  assert_eq(root_text("NSNull", "unused", int_obj(0)), "null\n")
}

///|
/// A modelled class whose payload key is missing is reported as unmodelled
/// rather than as a wrong value.
///
/// This is the difference between "the file says this is a string and it is
/// not there" and "the value is empty": a reader that fell back to a default
/// would report a string that the archive does not contain.
test "class: a modelled class with no payload is unmodelled" {
  // The key is deliberately not the one the class looks for.
  assert_eq(
    root_text("NSString", "NS.wrong", ascii("ignored")),
    "other NSString\n",
  )
  assert_eq(root_text("NSData", "NS.wrong", ascii("ignored")), "other NSData\n")
}

///|
/// An archive built from a flat object list.
///
/// `objects[i]` is what `uid i` names, because a `CF$UID` holds an index into
/// `$objects` and nothing else. The four archive keys, the version, the
/// archiver name, `$top` and its key sit at the front of the plist's object
/// table, which is why the plist indices below start at 0 and the `$objects`
/// entries are appended after them.
///
/// The caller refers to its own objects by their `$objects` index, counting
/// from zero.
fn flat_archive(objects : Array[Array[Int32]]) -> Array[Array[Int32]] {
  let refs : Array[Int32] = []
  let header_count = 11
  for i in 0..<objects.length() {
    refs.push(header_count + i)
  }
  let table : Array[Array[Int32]] = [
    dict_obj([1, 2, 3, 4], [5, 6, 7, 8], 2), // 0
    ascii("$version"), // 1
    ascii("$archiver"), // 2
    ascii("$top"), // 3
    ascii("$objects"), // 4
    int_obj(100000), // 5
    ascii("NSKeyedArchiver"), // 6
    dict_obj([9], [10], 2), // 7  $top = { root: uid 0 }
    array_obj(refs, 2), // 8  $objects
    ascii("root"), // 9
    uid_obj(0), // 10
  ]
  for o in objects {
    table.push(o)
  }
  table
}

///|
/// A dictionary with no `$class` is decoded as a plain value.
///
/// Foundation does not write one, but the format allows it and the decoder has
/// a branch for it. It is also the only route to the array and nested-dictionary
/// arms of `value_node`: a container named through `NS.objects` goes through
/// `reference_node` instead, so no fixture can reach them.
///
/// Every UID below is an index into `$objects`, whose entries are the ten plist
/// objects from 11 onwards:
///
///   0 the dictionary   4 "flag"    8 uid 2
///   1 true             5 "list"    9 uid 3
///   2 the array        6 "nested" 10 uid 3
///   3 the inner dict   7 "inner"  11 uid 5
///                                 12 uid 5
test "graph: a plain dictionary decodes plist values" {
  let header = 11
  let (bytes, _) = build(
    flat_archive([
      // $objects[0]: { flag: uid 1, list: uid 2, nested: uid 3 }
      dict_obj(
        [header + 4, header + 5, header + 6],
        [header + 8, header + 9, header + 10],
        2,
      ),
      // $objects[1]: true
      [0x09],
      // $objects[2]: [ uid 3, uid 5 ]
      array_obj([header + 11, header + 12], 2),
      // $objects[3]: { inner: uid 5 }
      dict_obj([header + 7], [header + 12], 2),
      ascii("flag"), // $objects[4]
      ascii("list"), // $objects[5]
      ascii("nested"), // $objects[6]
      ascii("inner"), // $objects[7]
      uid_obj(1), // $objects[8]
      uid_obj(2), // $objects[9]
      uid_obj(3), // $objects[10]
      uid_obj(3), // $objects[11]
      uid_obj(13), // $objects[12]: the integer
      int_obj(7), // $objects[13]
    ]),
    0,
    2,
  )
  let text = parse_archive(to_bytes(bytes)).root.render("")
  assert_true(text.contains("key flag"), msg=text)
  assert_true(text.contains("bool true"), msg=text)
  assert_true(text.contains("key list"), msg=text)
  assert_true(text.contains("array 2"), msg=text)
  assert_true(text.contains("key inner"), msg=text)
  // The integer, reached through the array rather than through the dictionary.
  assert_true(text.contains("int 7"), msg=text)
}

///|
/// A set and an array of references differ only in their class name, and must
/// stay distinguishable: rendering a set as an ordered list claims an order the
/// file does not have.
test "class: a set and an array of references" {
  assert_eq(
    classed_collection("NSSet"),
    "set 2\n  element str a\n  element str b\nend\n",
  )
  assert_eq(
    classed_collection("__NSArrayI"),
    "array 2\n  str b\n  str a\nend\n",
  )
}

///|
/// Renders an object of `class_name` holding `NS.objects = [ "b", "a" ]`.
///
///   $objects[0] the instance  4 "b"       8 "NS.objects"
///   $objects[1] its $class    5 "a"       9 "$classes"
///   $objects[2] the members   6 class     10 uid 1
///   $objects[3] "NSObject"    7 "$class"
fn classed_collection(class_name : String) -> String raise {
  let header = 11
  let (bytes, _) = build(
    flat_archive([
      // $objects[0]: { $class: uid 1, NS.objects: uid 2 }
      dict_obj([header + 7, header + 8], [header + 10, header + 2], 2),
      // $objects[1]: { $classes: <the chain array> }. The chain is a direct
      // reference to an array, not a UID: `read_class_chain` reads it from the
      // same object table entry rather than following anything.
      dict_obj([header + 9], [header + 11], 2),
      // $objects[2]: the members
      array_obj([header + 4, header + 5], 2),
      ascii("NSObject"), // $objects[3]
      ascii("b"), // $objects[4]
      ascii("a"), // $objects[5]
      ascii(class_name), // $objects[6]
      ascii("$class"), // $objects[7]
      ascii("NS.objects"), // $objects[8]
      ascii("$classes"), // $objects[9]
      uid_obj(1), // $objects[10]
      array_obj([header + 6, header + 3], 2), // $objects[11]: the chain
    ]),
    0,
    2,
  )
  parse_archive(to_bytes(bytes)).root.render("")
}

///|
/// Every scalar type a `$top` entry can hold is accepted as metadata.
///
/// The rule is "a reference is a root, anything else is metadata". Each type
/// below was rejected at some point by a reader that listed the ones it
/// expected, so each is asserted rather than assumed.
test "graph: $top accepts every scalar type as metadata" {
  let cases : Array[(Array[Int32], String)] = [
    (int_obj(7), "7"),
    (ascii("text"), "text"),
    (real_obj(1.5), "1.5"),
    ([0x09], "true"),
    ([0x42, 0xAA, 0xBB], "data aabb"),
    ([0x00], "null"),
    ([0x33, 0, 0, 0, 0, 0, 0, 0, 0], "date 0"),
  ]
  for c in cases {
    // $top = { root: uid 0, extra: <the value> }. `extra` is a direct plist
    // value rather than a UID, which is what makes it metadata.
    let objects = flat_archive([ascii("payload")])
    // The four objects appended below start at index 12, which is where
    // `flat_archive`'s eleven-object header ends.
    objects[7] = dict_obj([12, 13], [14, 15], 2)
    objects.push(ascii("root")) // 12
    objects.push(ascii("extra")) // 13
    objects.push(uid_obj(0)) // 14
    objects.push(c.0) // 15: the metadata value itself
    let (bytes, _) = build(objects, 0, 2)
    let a = parse_archive(to_bytes(bytes))
    assert_eq(a.root_key, "root")
    assert_eq(a.top.length(), 1, msg=c.1)
    assert_true(a.top[0].1.contains(c.1), msg="\{c.1}: got \{a.top[0].1}")
  }
}

///|
/// A file truncated inside its trailer is reported as truncated, not as a field
/// with an impossible value.
///
/// The trailer's fields are read before the lengths they describe can be
/// checked, so cutting a file short leaves whatever bytes happen to sit where
/// the trailer should be. Those decode to widths like 99 or 113, and
/// "offset table entry width: 99" is true and useless: nothing about the file
/// says its width is 99, the bytes there are a fragment of an object.
test "reject: a file cut short in its trailer says so" {
  let whole = minimal_archive()
  // Every length from the smallest a header needs up to one short of the whole
  // file, so this cannot pass by covering only lengths that happen to work.
  for n in 8..<whole.length() {
    let cut : Array[Int32] = []
    for i in 0..<n {
      cut.push(whole[i])
    }
    let message = try {
      let _ = parse_bplist(to_bytes(cut))
      "decoded"
    } catch {
      e => e.to_string()
    }
    // Two shapes are acceptable and both name a length problem: the file is
    // too short for a trailer at all, or the trailer it has describes a table
    // that is not there. What is not acceptable is a field value, which is what
    // the reader used to report.
    assert_true(
      message.contains("truncated") ||
      message.contains("outside the file") ||
      message.contains("outside the readable range"),
      msg="\{n} bytes: \{message}",
    )
  }
}

///|
/// An archive with two roots and a `$top` scalar, rendered both ways.
///
/// The single-root fixtures cannot reach the branches that name a root or write
/// a `$top` line: there is nothing to name and nothing to write. This builds
/// the shape an Interface Builder or network-configuration file has.
test "graph: several roots render with headings, and the scalars follow" {
  //   $top = { a: uid 0, b: uid 1, version: 7 }
  //   $objects = [ "first", "second" ]
  let header = 11
  // Replace `$top` with three entries: two references and one integer.
  let objects = flat_archive([ascii("first"), ascii("second")])
  objects[7] = dict_obj(
    [header + 2, header + 3, header + 4],
    [header + 5, header + 6, header + 7],
    2,
  )
  objects.push(ascii("a")) // 13
  objects.push(ascii("b")) // 14
  objects.push(ascii("version")) // 15
  objects.push(uid_obj(0)) // 16
  objects.push(uid_obj(1)) // 17
  objects.push(int_obj(7)) // 18
  let (built, _) = build(objects, 0, 2)
  let a = parse_archive(to_bytes(built))
  assert_eq(a.roots.length(), 2, msg="both references should be roots")
  assert_eq(a.top.length(), 1, msg="the integer should be a scalar")
  let text = a.render()
  assert_true(text.contains("roots 2"), msg=text)
  assert_true(text.contains("root a"), msg=text)
  assert_true(text.contains("root b"), msg=text)
  assert_true(text.contains("top version 7"), msg=text)
  // The JSON document names the same things.
  let json = a.to_json()
  assert_true(json.contains("\"topScalars\":{\"version\":\"7\"}"), msg=json)
  assert_true(json.contains("\"roots\":{"), msg=json)
  let head = a.header_json()
  assert_false(head.contains("roots"), msg=head)
  assert_false(head.contains("topScalars"), msg=head)
}

///|
/// Every plist scalar decodes through `value_node`, which is what a plain
/// dictionary's values go through.
///
/// The mapping looks trivial and is written out per type because it is: the
/// risk is an arm that was never added, and a `_` that silently maps one type
/// to another. A table with one entry per type is the only way to know.
test "graph: a plain dictionary decodes each plist type" {
  let header = 11
  // 11 entries: the dictionary, seven keys, seven values.
  let (bytes, _) = build(
    flat_archive([
      // $objects[0]: { a: uid 1, ... g: uid 7 }
      dict_obj(
        [
          header + 8,
          header + 9,
          header + 10,
          header + 11,
          header + 12,
          header + 13,
          header + 14,
        ],
        [
          header + 1,
          header + 2,
          header + 3,
          header + 4,
          header + 5,
          header + 6,
          header + 7,
        ],
        2,
      ),
      [0x09], // 1  a boolean
      int_obj(42), // 2  an integer
      real_obj(2.5), // 3  a real
      concat([[0x33], be(0, 4), be(0, 4)]), // 4  a date
      ascii("text"), // 5  a string
      [0x42, 0xAB, 0xCD], // 6  data
      [0x00], // 7  null
      ascii("a"), // 8
      ascii("b"), // 9
      ascii("c"), // 10
      ascii("d"), // 11
      ascii("e"), // 12
      ascii("f"), // 13
      ascii("g"), // 14
    ]),
    0,
    2,
  )
  let text = parse_archive(to_bytes(bytes)).root.render("")
  assert_true(text.contains("bool true"), msg=text)
  assert_true(text.contains("int 42"), msg=text)
  assert_true(text.contains("real 2.5"), msg=text)
  assert_true(text.contains("date 0.0"), msg=text)
  assert_true(text.contains("str text"), msg=text)
  assert_true(text.contains("data abcd"), msg=text)
  assert_true(text.contains("null"), msg=text)
}

///|
/// An `NSURL` object with the given `NS.base` and `NS.relative`, rendered.
///
/// `base`/`rel` are plist objects. `None` leaves the key out entirely, which is
/// a different case from a key holding the null sentinel - the decoder
/// distinguishes them and a test that only produced one would not notice.
///
/// `$objects` is built in one pass and every index is assigned by position, so
/// there is no arithmetic to get wrong:
///
///   0 the instance        1 its $class entry
///   2 base (if given)     3 relative (if given)
///   then the class name, NSObject, `$classes`, the chain, and the key objects.
fn url_object(base : Array[Int32]?, rel : Array[Int32]?) -> String raise {
  let header = 11
  // The `$objects` list, built in the order the comment above describes. A
  // placeholder goes in slot 0 because the instance's contents are only known
  // once the indices below it are fixed.
  let body : Array[Array[Int32]] = [ascii("placeholder"), ascii("placeholder")]
  let mut base_at = -1
  let mut rel_at = -1
  if base is Some(b) {
    base_at = body.length()
    body.push(b)
  }
  if rel is Some(r) {
    rel_at = body.length()
    body.push(r)
  }
  let class_name_at = body.length()
  body.push(ascii("NSURL"))
  let nsobject_at = body.length()
  body.push(ascii("NSObject"))
  let classes_at = body.length()
  body.push(ascii("$classes"))
  let chain_at = body.length()
  body.push(array_obj([header + class_name_at, header + nsobject_at], 2))
  let key_base = body.length()
  body.push(ascii("NS.base"))
  let key_rel = body.length()
  body.push(ascii("NS.relative"))
  let key_class = body.length()
  body.push(ascii("$class"))
  let uid_class = body.length()
  body.push(uid_obj(1))
  // Slot 1 is the $class entry, which names $classes and the chain.
  body[1] = dict_obj([header + classes_at], [header + chain_at], 2)
  // Slot 0 is the instance: its $class UID, then whichever payload keys the
  // caller supplied.
  let keys : Array[Int32] = [header + key_class]
  let vals : Array[Int32] = [header + uid_class]
  if base_at >= 0 {
    keys.push(header + key_base)
    vals.push(header + base_at)
  }
  if rel_at >= 0 {
    keys.push(header + key_rel)
    vals.push(header + rel_at)
  }
  body[0] = dict_obj(keys, vals, 2)
  let (bytes, _) = build(flat_archive(body), 0, 2)
  parse_archive(to_bytes(bytes)).root.render("")
}

///|
/// The shapes an `NSURL` object can take, including the ones Foundation does
/// not write.
///
/// Foundation resolves a relative reference before archiving it, so the
/// fixtures only ever hold the absolute form: `NS.base` is the null sentinel
/// and `NS.relative` is the whole URL. The others are legal encodings this
/// reader has a branch for, and a branch nothing has ever executed is a guess.
test "class: the shapes an NSURL object can take" {
  // No NS.base at all: absolute by omission.
  assert_eq(
    url_object(None, Some(ascii("file:///a.caf"))),
    "url file:///a.caf\n",
  )
  // A string base: the relative part is resolved against it.
  assert_eq(
    url_object(Some(ascii("https://h.example/a/b")), Some(ascii("d"))),
    "url https://h.example/a/d\n",
  )
  // A base that is not a string and not a URL: the object is reported as
  // unmodelled rather than given a URL it does not have.
  assert_eq(url_object(Some(int_obj(3)), Some(ascii("d"))), "other NSURL\n")
  // No relative part at all.
  assert_eq(url_object(None, None), "other NSURL\n")
}
