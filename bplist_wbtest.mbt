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
