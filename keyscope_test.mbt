// Reading, rejecting, and the constants the format is defined by.
//
// The fixtures prove the decoder agrees with Apple's writer on real files. What
// they cannot isolate is the individual decision behind that agreement, so the
// tests here build bytes themselves: one tag, one bound, one wrong value at a
// time. A fixture that decodes correctly still decodes correctly if two
// branches are swapped and both happen to be reachable from it; a test that
// asserts which branch a specific byte takes does not.

///|
/// Builds a byte string from integers, so a test can spell out a file.
fn bytes_of(values : Array[Int32]) -> Bytes {
  let out = Buffer()
  for v in values {
    out.write_byte(v.to_int64().to_byte())
  }
  out.to_bytes()
}

///|
/// Formats an integer as hex, lower case, no prefix.
test "hex: digits are hexadecimal, not code points" {
  assert_eq(@keyscope.hex(0L), "0")
  assert_eq(@keyscope.hex(1L), "1")
  assert_eq(@keyscope.hex(15L), "f")
  assert_eq(@keyscope.hex(16L), "10")
  // 212 is 0xd4. A version that indexed a digit string with `String::at` and
  // interpolated the result printed "10052" here, because `at` yields a UTF-16
  // code unit and the code unit for '1' is 49.
  assert_eq(@keyscope.hex(212L), "d4")
  assert_eq(@keyscope.hex(0xDEAD_BEEFL), "deadbeef")
  assert_eq(@keyscope.hex(9_223_372_036_854_775_807L), "7fffffffffffffff")
  assert_eq(@keyscope.hex(-1L), "-1")
}

///|
/// The magic is eight bytes, and a file beginning with the letter `b` does not
/// have it.
///
/// The first version of the sweep's check tested `bytes[0] == 0x62`, which is
/// `'b'`. Every file in an application bundle beginning with the word
/// "bundle" passed it and was counted as a plist failure.
test "magic: all eight bytes, not the first" {
  assert_true(@keyscope.has_bplist_magic(b"bplist00"))
  assert_true(@keyscope.has_bplist_magic(b"bplist00 and then the objects"))
  assert_false(@keyscope.has_bplist_magic(b"bundleVersion=1.0"))
  assert_false(@keyscope.has_bplist_magic(b"bplist0"))
  assert_false(@keyscope.has_bplist_magic(b"bplist01"))
  assert_false(@keyscope.has_bplist_magic(b"bpli"))
  assert_false(@keyscope.has_bplist_magic(b""))
}

///|
/// A file that does not start with the magic is refused, not misread.
test "reject: a file without the bplist magic" {
  let zip = bytes_of([
    0x50, 0x4B, 0x03, 0x04, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  ])
  assert_true(
    try {
      let _ = @keyscope.parse_bplist(zip)
      false
    } catch {
      @keyscope.BadMagic(_) => true
      _ => false
    },
  )
}
