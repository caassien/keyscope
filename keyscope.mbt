// Errors, byte order, and the cursor every reader threads through.
//
// The library is a reader, not a verifier: it decodes structure and reports
// what is there. Every failure below names the field and the offset, because a
// caller looking at a crash on a malformed `.nib` needs to know which byte was
// wrong, not merely that something was.

///|
/// Everything `parse` and its callees can fail with.
pub suberror KeyscopeError {
  /// The file does not begin with a magic this library reads.
  BadMagic(magic~ : UInt32)
  /// A length or offset from the file does not fit inside the buffer.
  OutOfBounds(what~ : String, offset~ : Int64, size~ : Int64, limit~ : Int64)
  /// Two fields of the file disagree with each other.
  Inconsistent(what~ : String, detail~ : String)
  /// A structurally valid file uses a feature this version does not decode.
  Unsupported(what~ : String)
  /// A value is outside the range the format allows.
  BadValue(field~ : String, value~ : Int64)
  /// A back-reference chain did not terminate.
  LimitExceeded(what~ : String, limit~ : Int64)
}

///|
/// Renders an error for a human.
pub fn KeyscopeError::to_string(self : KeyscopeError) -> String {
  match self {
    BadMagic(magic~) => "not a property list: magic 0x\{hex(magic.to_int64())}"
    OutOfBounds(what~, offset~, size~, limit~) =>
      "\{what}: [\{offset}, \{offset} + \{size}) is outside the readable range ending at \{limit}"
    Inconsistent(what~, detail~) => "\{what}: \{detail}"
    Unsupported(what~) => "unsupported: \{what}"
    BadValue(field~, value~) => "\{field}: value \{value} is out of range"
    LimitExceeded(what~, limit~) => "\{what}: exceeded \{limit}"
  }
}

///|
/// Which way a multi-byte integer is stored.
pub(all) enum Endian {
  /// Least significant byte first.
  Little
  /// Most significant byte first. This is what a binary plist uses.
  Big
}

///|
/// Renders a byte order.
pub fn Endian::to_string(self : Endian) -> String {
  match self {
    Little => "little-endian"
    Big => "big-endian"
  }
}

///|
/// A position in a buffer together with the byte order to read it in.
///
/// Reads return the value and a new cursor, so a caller cannot accidentally
/// reuse a stale position; the type system makes the threading explicit.
pub(all) struct Cursor {
  /// Absolute offset of the next byte to read.
  pos : Int64
  /// Byte order for multi-byte reads.
  endian : Endian
  /// Whether this byte order was chosen from a byte-order mark.
  marked : Bool
}

///|
/// Reads a single byte.
pub fn Bounds::read_u8(
  self : Bounds,
  c : Cursor,
) -> (UInt32, Cursor) raise KeyscopeError {
  self.require(c.pos, 1L, "byte")
  let v = self.bytes.at(c.pos.to_int()).to_int()
  (v.reinterpret_as_uint(), Cursor::{ ..c, pos: c.pos + 1L, })
}

///|
/// Reads two bytes in the cursor's byte order.
pub fn Bounds::read_u16(
  self : Bounds,
  c : Cursor,
) -> (UInt32, Cursor) raise KeyscopeError {
  self.require(c.pos, 2L, "16-bit integer")
  let a = self.bytes.at(c.pos.to_int()).to_int()
  let b = self.bytes.at((c.pos + 1L).to_int()).to_int()
  let v = match c.endian {
    Little => (b << 8) | a
    Big => (a << 8) | b
  }
  (v.reinterpret_as_uint(), Cursor::{ ..c, pos: c.pos + 2L, })
}

///|
/// Reads four bytes in the cursor's byte order.
pub fn Bounds::read_u32(
  self : Bounds,
  c : Cursor,
) -> (UInt32, Cursor) raise KeyscopeError {
  self.require(c.pos, 4L, "32-bit integer")
  let mut v = 0
  match c.endian {
    Little =>
      for i in 0..<4 {
        let b = self.bytes.at((c.pos + i.to_int64()).to_int()).to_int()
        v = v | (b << (8 * i))
      }
    Big =>
      for i in 0..<4 {
        let b = self.bytes.at((c.pos + i.to_int64()).to_int()).to_int()
        v = (v << 8) | b
      }
  }
  (v.reinterpret_as_uint(), Cursor::{ ..c, pos: c.pos + 4L, })
}

///|
/// Reads eight bytes in the cursor's byte order.
///
/// The value is returned bit-for-bit in an `Int64`. A binary plist stores its
/// integer objects as unsigned, and the sign of any particular one is decided
/// by the caller from the width that was actually written.
pub fn Bounds::read_u64(
  self : Bounds,
  c : Cursor,
) -> (Int64, Cursor) raise KeyscopeError {
  self.require(c.pos, 8L, "64-bit integer")
  let mut v = 0L
  match c.endian {
    Little =>
      for i in 0..<8 {
        let b = self.bytes
          .at((c.pos + (7 - i).to_int64()).to_int())
          .to_int()
          .to_int64()
        v = (v << 8) | b
      }
    Big =>
      for i in 0..<8 {
        let b = self.bytes
          .at((c.pos + i.to_int64()).to_int())
          .to_int()
          .to_int64()
        v = (v << 8) | b
      }
  }
  (v, Cursor::{ ..c, pos: c.pos + 8L, })
}

///|
/// Reads `n` bytes as a fresh `Bytes`.
pub fn Bounds::read_bytes(
  self : Bounds,
  c : Cursor,
  n : Int64,
) -> (Bytes, Cursor) raise KeyscopeError {
  self.require(c.pos, n, "byte run")
  let out = Buffer()
  let mut i = 0L
  while i < n {
    out.write_byte(self.bytes.at((c.pos + i).to_int()))
    i = i + 1L
  }
  (out.to_bytes(), Cursor::{ ..c, pos: c.pos + n, })
}

///|
/// Formats an integer as lowercase hexadecimal without a prefix.
///
/// Addresses and offsets are quoted in hex throughout because that is how the
/// tools a caller compares against print them.
pub fn hex(v : Int64) -> String {
  if v == 0L {
    return "0"
  }
  // `String::at` yields a UTF-16 code unit, not a `Char`, so indexing a digit
  // string and interpolating the result prints its code point as a decimal
  // number: `hex(212)` came out as "10052", the code points of '1', '0', '0',
  // '5', '2' run together. Table lookup keeps the characters characters.
  let digits : Array[Char] = [
    '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
  ]
  let out = StringBuilder()
  let negative = v < 0L
  // Negating `Int64::min` overflows and yields itself, so that one value is
  // peeled to its leading digit first: the remainder is then representable and
  // the rest of the loop is the ordinary case.
  let mut n = if negative { -v } else { v }
  if v < 0L && n < 0L {
    n = n / 16L
    // -min has a lowest hex digit of 8, because min = 0x8000_0000_0000_0000.
    out.write_char(digits[8])
  }
  while n > 0L {
    let d = (n % 16L).to_int()
    out.write_char(digits[d])
    n = n / 16L
  }
  // The digits were produced least significant first.
  let reversed = StringBuilder()
  let s = out.to_string()
  let mut i = s.length() - 1
  while i >= 0 {
    reversed.write_char(s.at(i).unsafe_to_char())
    i = i - 1
  }
  let body = reversed.to_string()
  if negative {
    "-\{body}"
  } else {
    body
  }
}
