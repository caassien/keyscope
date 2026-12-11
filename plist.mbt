// The binary property list container.
//
// A `bplist00` file is a header, a flat table of objects, an offset table that
// says where each object starts, and a trailer naming the root object. Objects
// are tagged: a nibble picks the type and holds a small count, and when the
// count does not fit it is stored as a separate integer object just past the
// tag.
//
// `NSKeyedArchiver` writes one of these with a specific handful of keys at the
// top, so this file is the layer beneath `archive.mbt`: it turns bytes into a
// generic plist value tree, and that file interprets the tree. Keeping them
// apart means the plist reader is testable against `plutil` on its own, which
// matters because the archiver's structure is not documented anywhere Apple
// publishes.

///|
/// `bplist00`: the only binary plist version in circulation.
pub const BPLIST_MAGIC : UInt32 = 0x6270_6C69 // 'bpli'

///|
/// The bytes after the magic, which carry the version.
pub const BPLIST_VERSION : UInt32 = 0x7374_3030 // 'st00'

///|
/// Whether a buffer begins with the eight bytes `bplist00`.
///
/// All eight, not the first. Checking `bytes[0] == 0x62` looks like a magic
/// check but only tests for a lowercase `b`, and every text file beginning
/// with the word "bundle" passes it. That is not a hypothetical: a sweep over
/// `/Applications` sent a `.css` and a `.h` to the parser and counted them as
/// plist failures.
///
/// The parser itself makes the same check; this exists so a caller walking a
/// directory can skip non-plists without paying for an exception per file.
pub fn has_bplist_magic(bytes : Bytes) -> Bool {
  if bytes.length() < 8 {
    return false
  }
  let magic : Array[Int32] = [0x62, 0x70, 0x6C, 0x69, 0x73, 0x74, 0x30, 0x30]
  let mut i = 0
  while i < 8 {
    if bytes.at(i).to_int() != magic[i] {
      return false
    }
    i = i + 1
  }
  true
}

///|
/// One value from a binary plist.
///
/// `Uid` is not a plist type: it is the `CF$UID` object a keyed archive uses for
/// its cross-references, and it is carried here because the archiver's whole
/// structure is built on it. A plain plist never contains one.
pub(all) enum Plist {
  /// A boolean.
  Bool(Bool)
  /// A signed integer, already widened from the widest stored byte.
  Int(Int64)
  /// An integer too large for `Int64`, which a writer stores at sixteen bytes.
  Uint(UInt64)
  /// A real number.
  Real(Double)
  /// A date, as seconds since 2001-01-01T00:00:00Z.
  Date(Double)
  /// A UTF-16BE string, re-encoded as UTF-8.
  Str(String)
  /// An opaque byte string.
  Data(Bytes)
  /// An array of objects.
  Array(Array[Plist])
  /// An ordered list of key/value pairs, in file order.
  Dict(Array[(String, Plist)])
  /// A `CF$UID` back-reference, which indexes the keyed archive's object table.
  Uid(UInt32)
  /// The null object `$null`.
  Null
}

///|
/// An object table entry: what its tag says and where its content starts.
///
/// The object's own offset is not kept: it is used once, to reject a table
/// entry that points outside the object area, and after that everything is
/// addressed through `body` and the offset table.
priv struct ObjRef {
  /// The high nibble of the tag: the type.
  kind : UInt32
  /// The low nibble, or the extended count read from a following integer.
  count : Int64
  /// Offset of the first content byte, past the tag and any extended count.
  body : Int64
}

///|
/// A parsed binary plist together with the trailer fields it declared.
pub(all) struct Bplist {
  /// Offset table entry width in bytes: 1, 2, 4 or 8.
  offset_size : UInt32
  /// Object reference width in bytes: 1, 2, 4 or 8.
  ref_size : UInt32
  /// Number of objects in the table.
  object_count : Int64
  /// Index of the root object.
  root : Int64
  /// The objects, in table order.
  objects : Array[Plist]
}

///|
/// Reads the extended count that follows a tag whose low nibble is 0xF.
///
/// The value is itself a tagged integer, so a forty-element array stores its
/// count as `0x10 0x28` rather than in the tag.
fn read_extended_count(
  b : Bounds,
  tag : UInt32,
  body : Int64,
  end : Int64,
) -> (Int64, Int64) raise KeyscopeError {
  if (tag & 0x0FU) != 0x0FU {
    return ((tag & 0x0F).to_int64(), body)
  }
  let c = Cursor::{ pos: body, }
  let (kind, c1) = b.read_u8(c)
  if (kind & 0xF0U) != 0x10U {
    raise Inconsistent(
      what="extended count",
      detail="expected an integer tag, found 0x\{hex(kind.to_int64())}",
    )
  }
  let nbytes = 1L << (kind & 0x0F).reinterpret_as_int()
  if nbytes > 8L {
    raise BadValue(field="extended count width", value=nbytes)
  }
  b.require(c1.pos, nbytes, "extended count")
  let mut v = 0L
  let mut i = 0L
  while i < nbytes {
    let byte = b.bytes.at((c1.pos + i).to_int()).to_int().to_int64()
    v = (v << 8) | byte
    i = i + 1L
  }
  let next = c1.pos + nbytes
  if next > end {
    raise OutOfBounds(
      what="extended count",
      offset=body,
      size=nbytes,
      limit=end,
    )
  }
  (v, next)
}

///|
/// Reads a tagged integer's value.
///
/// The width stored in the tag decides how to read it back, and the rule is not
/// "sign-extend from the stored width". A writer emits a negative value at
/// eight bytes and a non-negative value in the fewest bytes that hold it
/// unsigned, so `0x10 0xff` is 255 and never -1. Sign extension is therefore
/// only right at eight bytes, which is the only width where the stored top bit
/// is the top bit of the `Int64` the format is defined in.
///
/// Getting this wrong is quiet: reading `0x10 0xff` as -1 and `0x12
/// 0xffffffff` as -1 turns three of the numbers in `numbers.plist` into -1
/// while every other value still decodes, so only a fixture that spans the
/// widths shows it.
fn read_int_body(
  b : Bounds,
  kind : UInt32,
  body : Int64,
) -> Plist raise KeyscopeError {
  let nbytes = 1L << (kind & 0x0F).reinterpret_as_int()
  if nbytes > 16L {
    raise BadValue(field="integer width", value=nbytes)
  }
  b.require(body, nbytes, "integer")
  let mut raw = 0L
  let mut i = 0L
  // Anything past eight bytes is kept in its low eight. A sixteen-byte value
  // that fits in an `Int64` reads the same either way, and one that does not is
  // reported as unsigned below rather than silently truncated to its low half.
  let mut high_nonzero = false
  let skip = nbytes - 8L
  while i < nbytes {
    let byte = b.bytes.at((body + i).to_int()).to_int().to_int64()
    if i < skip && byte != 0L {
      high_nonzero = true
    }
    if i >= skip {
      raw = (raw << 8) | byte
    }
    i = i + 1L
  }
  // A value is signed only if it fits in the signed range. Eight bytes is the
  // widest a signed integer can be, and a sixteen-byte field whose low half has
  // its top bit set is a positive number that a signed read would turn
  // negative: 0x8000_0010_0000_0000 is 9223372105574252544, not
  // -9223371968135299072.
  if nbytes > 8L && (high_nonzero || raw < 0L) {
    return Plist::Uint(raw.reinterpret_as_uint64())
  }
  Plist::Int(raw)
}

///|
/// Decodes a UTF-16BE string object into UTF-8.
///
/// Binary plists store strings as big-endian UTF-16 regardless of the host, so
/// a string with any non-ASCII character is two bytes per code unit in the
/// file. Surrogate pairs are combined into one scalar.
fn read_utf16be(
  b : Bounds,
  body : Int64,
  units : Int64,
) -> (String, Int64) raise KeyscopeError {
  let nbytes = units * 2L
  b.require(body, nbytes, "string")
  let out = StringBuilder()
  let mut i = 0L
  while i < units {
    let hi_at = body + i * 2L
    let hi = (b.bytes.at(hi_at.to_int()).to_int() << 8) |
      b.bytes.at((hi_at + 1L).to_int()).to_int()
    let hi_u = hi.reinterpret_as_uint()
    if hi_u >= 0xD800U && hi_u <= 0xDBFFU && i + 1L < units {
      let lo_at = body + (i + 1L) * 2L
      let lo = (b.bytes.at(lo_at.to_int()).to_int() << 8) |
        b.bytes.at((lo_at + 1L).to_int()).to_int()
      let lo_u = lo.reinterpret_as_uint()
      if lo_u >= 0xDC00U && lo_u <= 0xDFFFU {
        let c = 0x10000U + ((hi_u - 0xD800U) << 10) + (lo_u - 0xDC00U)
        // A surrogate pair always combines to a scalar in U+10000..U+10FFFF,
        // which is a valid `Char`, so this conversion cannot fail.
        out.write_char(c.reinterpret_as_int().unsafe_to_char())
        i = i + 2L
        continue
      }
    }
    // A lone high or low surrogate is not a character; UTF-16 files written by
    // a broken encoder can contain one, and a scalar in D800..DFFF cannot be
    // represented here at all.
    if hi_u >= 0xD800U && hi_u <= 0xDFFFU {
      raise BadValue(
        field="string: unpaired surrogate",
        value=hi_u.reinterpret_as_int().to_int64(),
      )
    }
    out.write_char(hi.unsafe_to_char())
    i = i + 1L
  }
  (out.to_string(), body + nbytes)
}

///|
/// Parses a binary property list.
///
/// The offset table is read first so a corrupt one is reported before any
/// object is decoded; that keeps a bad table from producing a partially filled
/// tree that looks valid.
pub fn parse_bplist(bytes : Bytes) -> Bplist raise KeyscopeError {
  let b = Bounds::of_bytes(bytes)
  if b.length() < 8L {
    raise OutOfBounds(
      what="bplist header",
      offset=0L,
      size=8L,
      limit=b.length(),
    )
  }
  let head = Cursor::{ pos: 0L, }
  let (magic, c1) = b.read_u32(head)
  if magic != BPLIST_MAGIC {
    raise BadMagic(magic~)
  }
  let (version, _) = b.read_u32(c1)
  if version != BPLIST_VERSION {
    raise Unsupported(what="binary plist version other than 00")
  }
  // The trailer is the last 32 bytes: six unused, then offset width, ref width,
  // object count, root index and the offset-table offset. A file shorter than
  // the header plus the trailer cannot hold both, and saying so is more useful
  // than reporting a negative offset as though the arithmetic were meaningful.
  if b.length() < 40L {
    raise OutOfBounds(
      what="bplist trailer",
      offset=8L,
      size=32L,
      limit=b.length(),
    )
  }
  let trailer_at = b.length() - 32L
  let tc = Cursor::{ pos: trailer_at + 6L, }
  let (offset_size, tc) = b.read_u8(tc)
  let (ref_size, tc) = b.read_u8(tc)
  let (object_count, tc) = b.read_u64(tc)
  let (top, tc) = b.read_u64(tc)
  let (table_at, _) = b.read_u64(tc)
  // The trailer's own fields are read before the lengths they describe are
  // checked, so a truncated file yields whatever bytes happen to sit where the
  // trailer should be. Those produce implausible widths, and "the width is 101"
  // is not what went wrong: the file is too short to have a trailer there.
  //
  // The two are told apart by whether the region the trailer describes lies
  // inside the file. A genuine field error leaves the file self-consistent, so
  // this reports truncation only when the arithmetic cannot work at all.
  // A trailer whose own numbers are impossible was almost certainly read from
  // the middle of a truncated file rather than written by a writer with a bug.
  // `offset table entry width: 99` is true and useless; "the file is too short
  // to hold what its trailer describes" is what a caller needs to hear.
  if object_count <= 0L ||
    object_count > 10_000_000L ||
    table_at + object_count * offset_size.to_int64() > trailer_at ||
    table_at < 8L {
    raise Inconsistent(
      what="offset table",
      detail="lies outside the file, which a truncated one leaves behind",
    )
  }
  if offset_size == 0U || offset_size > 8U {
    raise BadValue(
      field="offset table entry width",
      value=offset_size.to_int64(),
    )
  }
  if ref_size == 0U || ref_size > 8U {
    raise BadValue(field="object reference width", value=ref_size.to_int64())
  }
  let count = object_count
  if count < 0L || count > 10_000_000L {
    raise BadValue(field="object count", value=count)
  }
  let table = table_at
  b.require(table, count * offset_size.to_int64(), "offset table")
  let root = top
  if root < 0L || root >= count {
    raise BadValue(field="root object index", value=root)
  }
  // Both the offset table and the objects must sit before the trailer.
  if table + count * offset_size.to_int64() > trailer_at {
    raise Inconsistent(
      what="offset table",
      detail="the table runs past the start of the trailer",
    )
  }
  // Read the offset table.
  let offsets : Array[Int64] = []
  let oc = Cursor::{ pos: table, }
  let mut cur = oc
  for _ in 0..<count.to_int() {
    let mut v = 0L
    for _ in 0..<offset_size.reinterpret_as_int() {
      let (byte, next) = b.read_u8(cur)
      v = (v << 8) | byte.to_int64()
      cur = next
    }
    offsets.push(v)
  }
  // Read the tags, so a cycle or a bad count is found before recursion.
  let refs : Array[ObjRef] = []
  for i in 0..<offsets.length() {
    let at = offsets[i]
    if at < 8L || at >= table {
      raise Inconsistent(
        what="object offset",
        detail="object \{i} starts at \{at}, outside the object area",
      )
    }
    let c = Cursor::{ pos: at, }
    let (tag, c1) = b.read_u8(c)
    let (count, body) = read_extended_count(b, tag, c1.pos, table)
    refs.push(ObjRef::{ kind: tag & 0xF0, count, body, })
  }
  // Decode the objects that hold no references first, then materialise the
  // containers. Containers have to be walked recursively rather than filled in
  // one flat pass, because a container is allowed to hold another container:
  // a keyed archive's `$top` is a dictionary whose only entry references
  // `$objects`, and `$objects` is an array of dictionaries. Filling one level
  // and leaving the rest as placeholders loses everything below it.
  let raw : Array[Plist] = []
  for i in 0..<refs.length() {
    raw.push(decode_scalar(b, refs[i]))
  }
  let objects : Array[Plist] = []
  for i in 0..<refs.length() {
    objects.push(materialize(b, refs, raw, ref_size, i, 0))
  }
  Bplist::{ offset_size, ref_size, object_count: count, root, objects, }
}

///|
/// Reads one object reference from `body + index * ref_size`.
fn read_ref(
  b : Bounds,
  body : Int64,
  index : Int64,
  ref_size : UInt32,
) -> Int64 raise KeyscopeError {
  if index < 0L {
    raise BadValue(field="object reference slot", value=index)
  }
  let at = body + index * ref_size.to_int64()
  b.require(at, ref_size.to_int64(), "object reference")
  let mut v = 0L
  for i in 0..<ref_size.reinterpret_as_int() {
    let byte = b.bytes.at((at + i.to_int64()).to_int()).to_int().to_int64()
    v = (v << 8) | byte
  }
  v
}

///|
/// Decodes the objects that hold no references.
///
/// A dictionary or array is left as an empty placeholder here and filled in by
/// `materialize`, because resolving references needs the whole table to exist.
fn decode_scalar(b : Bounds, r : ObjRef) -> Plist raise KeyscopeError {
  match r.kind {
    0x00U =>
      // 0x00 null, 0x08 false, 0x09 true, 0x0F fill.
      match r.count {
        0L => Plist::Null
        8L => Plist::Bool(false)
        9L => Plist::Bool(true)
        _ => raise Unsupported(what="plist fill byte")
      }
    0x10U =>
      read_int_body(b, r.kind | r.count.to_int().reinterpret_as_uint(), r.body)
    0x20U => {
      let nbytes = 1L << r.count.to_int()
      if nbytes != 4L && nbytes != 8L {
        raise Unsupported(what="real width other than 4 or 8 bytes")
      }
      b.require(r.body, nbytes, "real")
      // A 4-byte real is a single-precision float whose bits are not the low
      // half of the equivalent double; widening has to go through the float.
      let bits = if nbytes == 4L {
        let c = Cursor::{ pos: r.body, }
        let (v, _) = b.read_u32(c)
        single_to_double(v)
      } else {
        let c = Cursor::{ pos: r.body, }
        let (v, _) = b.read_u64(c)
        v.reinterpret_as_double()
      }
      Plist::Real(bits)
    }
    0x30U => {
      if r.count != 3L {
        raise Unsupported(what="date object not stored as an 8-byte real")
      }
      let c = Cursor::{ pos: r.body, }
      let (v, _) = b.read_u64(c)
      Plist::Date(v.reinterpret_as_double())
    }
    0x40U => {
      let (data, _) = b.read_bytes(Cursor::{ pos: r.body, }, r.count)
      Plist::Data(data)
    }
    0x50U => {

      // Type 5 is ASCII: one byte per character, and the count is that many
      // bytes.
      let (bytes, _) = b.read_bytes(Cursor::{ pos: r.body, }, r.count)
      Plist::Str(@utf8.decode_lossy(bytes))
    }
    0x60U => {
      // Type 6 is UTF-16BE: two bytes per code unit, and the count is code
      // units, not bytes.
      let (s, _) = read_utf16be(b, r.body, r.count)
      Plist::Str(s)
    }
    0x70U => {
      // Type 7 is UTF-8, which no Foundation writer emits but other bplist
      // writers do; the count is bytes.
      let (bytes, _) = b.read_bytes(Cursor::{ pos: r.body, }, r.count)
      Plist::Str(@utf8.decode_lossy(bytes))
    }
    0x80U => {
      // A UID's low nibble is the width minus one, not the value. Reading the
      // nibble as the value makes every UID in an archive come out as 0, which
      // is a silent wrong answer rather than a failure.
      let nbytes = r.count + 1L
      if nbytes > 8L {
        raise BadValue(field="UID width", value=nbytes)
      }
      let mut v = 0L
      let mut i = 0L
      while i < nbytes {
        let byte = b.bytes.at((r.body + i).to_int()).to_int().to_int64()
        v = (v << 8) | byte
        i = i + 1L
      }
      if v < 0L || v > 0xFFFF_FFFFL {
        raise BadValue(field="UID", value=v)
      }
      Plist::Uid(v.to_int().reinterpret_as_uint())
    }
    0xA0U | 0xC0U =>
      // Array and set: placeholders, filled by `resolve`.
      Plist::Array([])
    0xD0U => Plist::Dict([])
    _ => raise Unsupported(what="plist object tag 0x\{hex(r.kind.to_int64())}")
  }
}

///|
/// Validates a reference's target before it is followed.
///
/// `read_ref` checks that the reference sits inside the container that holds
/// it; this checks that what it points *at* exists. Both are needed. A file can
/// hold a reference whose own position is fine and whose value is past the end
/// of the table, and following that one indexes an array out of bounds instead
/// of reporting a bad file.
fn checked_ref(
  b : Bounds,
  body : Int64,
  index : Int64,
  ref_size : UInt32,
  count : Int64,
) -> Int64 raise KeyscopeError {
  let v = read_ref(b, body, index, ref_size)
  if v < 0L || v >= count {
    raise BadValue(field="object reference", value=v)
  }
  v
}

///|
/// Materialises one object, recursing into any container it holds.
///
/// `depth` bounds the recursion. A malformed file can make an array reference
/// itself, which would otherwise recurse until the stack ran out; the limit
/// turns it into a reportable error instead.
fn materialize(
  b : Bounds,
  refs : Array[ObjRef],
  raw : Array[Plist],
  ref_size : UInt32,
  index : Int32,
  depth : Int32,
) -> Plist raise KeyscopeError {
  if depth > 512 {
    raise LimitExceeded(what="plist nesting depth", limit=512L)
  }
  let r = refs[index]
  let n = refs.length().to_int64()
  match r.kind {
    0xA0U | 0xC0U => {
      let items : Array[Plist] = []
      let mut i = 0L
      while i < r.count {
        let idx = checked_ref(b, r.body, i, ref_size, n)
        items.push(materialize(b, refs, raw, ref_size, idx.to_int(), depth + 1))
        i = i + 1L
      }
      Plist::Array(items)
    }
    0xD0U => {
      let entries : Array[(String, Plist)] = []
      let mut i = 0L
      while i < r.count {
        let k = checked_ref(b, r.body, i, ref_size, n)
        let v = checked_ref(b, r.body, r.count + i, ref_size, n)
        // A key is always a string object and never a container, so it is
        // read straight from the scalar pass rather than materialised.
        let key = match raw[k.to_int()] {
          Plist::Str(s) => s
          _ =>
            raise Inconsistent(
              what="dictionary key",
              detail="key object \{k} is not a string",
            )
        }
        entries.push(
          (key, materialize(b, refs, raw, ref_size, v.to_int(), depth + 1)),
        )
        i = i + 1L
      }
      Plist::Dict(entries)
    }
    _ => raw[index]
  }
}

///|
/// Widens a 32-bit IEEE-754 bit pattern to a double.
///
/// The bits are not a double's low half, so the sign, exponent bias and
/// mantissa all have to be rebuilt; `Double::reinterpret_as_double` on the raw
/// value yields a denormal near zero, not the number stored.
fn single_to_double(bits : UInt32) -> Double {
  let sign = if (bits & 0x8000_0000U) != 0U { -1.0 } else { 1.0 }
  let exponent = ((bits >> 23) & 0xFFU).reinterpret_as_int()
  let mantissa = (bits & 0x007F_FFFFU).reinterpret_as_int().to_double()
  if exponent == 0 {
    // Zero or denormal.
    if mantissa == 0.0 {
      return sign * 0.0
    }
    return sign * mantissa * pow2(-149)
  }
  if exponent == 255 {
    if mantissa == 0.0 {
      return sign * (1.0 / 0.0)
    }
    return 0.0 / 0.0
  }
  sign * (1.0 + mantissa / 8_388_608.0) * pow2(exponent - 127)
}

///|
/// Computes 2^n exactly for the range a float exponent can take.
///
/// Every power of two in range is representable, so repeated multiplication is
/// exact here and avoids depending on a `pow` the core library does not expose
/// for this signature.
fn pow2(n : Int32) -> Double {
  let mut v = 1.0
  if n >= 0 {
    let mut i = 0
    while i < n {
      v = v * 2.0
      i = i + 1
    }
  } else {
    let mut i = 0
    while i < -n {
      v = v / 2.0
      i = i + 1
    }
  }
  v
}
