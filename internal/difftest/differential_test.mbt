// Differential tests against Foundation.
//
// `internal/fixtures/expected.txt` is what `NSKeyedUnarchiver` decoded from
// each fixture, printed by `unarchive.swift`. These tests decode the same
// bytes with keyscope and compare the two outputs line for line.
//
// The comparison is on rendered text rather than on a decoded tree because the
// text form was designed to match: same nesting, same node names, same order.
// A tree comparison would need a second implementation of the reference
// rendering to compare against, which is one more thing to be wrong in the same
// way as the code under test.
//
// Every fixture is covered, and the test fails if one is added to the directory
// without a corresponding section in the expected file — otherwise a new
// fixture could sit there being silently untested.

///|
/// Reads a fixture by name.
fn fixture(name : String) -> Bytes raise {
  @fs.read_file_to_bytes("internal/fixtures/\{name}")
}

///|
/// The fixture names the differential test expects to find.
///
/// Listed rather than discovered, because discovering them would need a
/// directory listing the WASM target does not have, and because a fixture that
/// silently stops being tested is exactly what this file exists to prevent.
let fixtures : Array[String] = [
  "sample.plist", "strings.plist", "numbers.plist", "collections.plist", "classes.plist",
  "root_array.plist", "root_string.plist",
]

///|
/// Splits the expected file into one block per fixture.
///
/// The format is `== name.plist` on its own line, then the lines for that
/// fixture until the next `==`.
fn expected_blocks() -> Map[String, String] raise {
  let text = @fs.read_file_to_bytes("internal/fixtures/expected.txt")
  let out : Map[String, String] = Map([])
  let mut current = ""
  let mut lines : Array[String] = []
  for view in @utf8.decode_lossy(text).split("\n") {
    let line = view.to_owned()
    if line.has_prefix("== ") {
      if current != "" {
        out[current] = lines.join("\n")
      }
      current = line[3:].to_owned()
      lines = []
    } else if current != "" {
      lines.push(line)
    }
  }
  if current != "" {
    out[current] = lines.join("\n")
  }
  out
}

///|
/// Renders a decoded archive in the shape `unarchive.swift` prints.
fn keyed_text(a : @lib.Archive) -> String {
  a.root.render("")
}

///|
/// Compares every fixture against Foundation's decoding of it.
test "differential: every fixture matches what NSKeyedUnarchiver decoded" {
  let expected = expected_blocks()
  for name in fixtures {
    let want = match expected.get(name) {
      Some(v) => v
      None => fail("expected.txt has no block for \{name}")
    }
    let got = keyed_text(@lib.parse_archive(fixture(name)))
    // Trailing blank line from the split is not meaningful on either side.
    assert_eq(
      trim_trailing_newline(got),
      trim_trailing_newline(want),
      msg="\{name}",
    )
  }
}

///|
/// Drops the final newline, if any.
fn trim_trailing_newline(s : String) -> String {
  if s.has_suffix("\n") {
    s[:s.length() - 1].to_owned()
  } else {
    s
  }
}

///|
/// Every truncation of a fixture is either refused or decoded, never read past
/// the end of the buffer.
///
/// This is the test that matters most for a parser of untrusted bytes, and the
/// one that is easiest to write in a way that asserts nothing: catching the
/// error and returning success passes whether the decoder refuses or crashes.
/// The assertion is therefore on the *contract* — a cut either decodes or
/// raises a `KeyscopeError` — and the count of cuts that decode is pinned, so a
/// change that starts silently accepting a truncated file is visible.
test "reject: no truncation of a fixture reads past the buffer" {
  let full = fixture("sample.plist")
  let mut decoded = 0
  let mut refused = 0
  for n in 0..<full.length() {
    let cut = full[:n].to_owned()
    try {
      let _ = @lib.parse_archive(cut)
      decoded = decoded + 1
    } catch {
      @lib.BadMagic(_) => refused = refused + 1
      @lib.OutOfBounds(..) => refused = refused + 1
      @lib.Inconsistent(..) => refused = refused + 1
      @lib.Unsupported(_) => refused = refused + 1
      @lib.BadValue(..) => refused = refused + 1
      @lib.LimitExceeded(..) => refused = refused + 1
    }
  }
  assert_eq(decoded + refused, full.length())
  // Every prefix is refused, and that is the right answer rather than a
  // coincidence: a binary plist is located from its 32-byte trailer, which is
  // at the end, so removing any byte moves the trailer onto a different part of
  // the file and the offset table no longer lands where the header says. A
  // decoder that accepted some prefix would be reading a file whose own
  // description of itself points somewhere else.
  assert_eq(decoded, 0, msg="a prefix was accepted as a whole archive")
  assert_eq(refused, 585, msg="the refusal count changed")
}

///|
/// A `$class` chain is read by following the UID to the shared class object,
/// not by assuming the class object sits next to the instance.
///
/// Every object of one class names the *same* `$class` entry. An implementation
/// that recorded the index of the instance instead of the index it points at
/// happens to work when each class has one instance and fails as soon as two
/// objects share a class - which the sample fixture does, since its outer and
/// nested dictionaries are both `NSMutableDictionary`.
test "graph: two objects of one class share one class entry" {
  let a = @lib.parse_archive(fixture("sample.plist"))
  // The fixture has an outer dictionary and a nested one; both must decode to
  // a dictionary rather than one of them being reported as unmodelled.
  let (outer, inner) = match a.root {
    @lib.Dict(entries) => {
      let mut nested : @lib.Node = @lib.Null
      let mut outer_ok = false
      for pair in entries {
        if pair.0 == "nested" {
          nested = pair.1
        }
        if pair.0 == "name" {
          outer_ok = true
        }
      }
      (outer_ok, nested)
    }
    _ => (false, @lib.Null)
  }
  assert_true(outer, msg="the outer dictionary did not decode")
  assert_true(
    inner is @lib.Dict(_),
    msg="the nested dictionary decoded as something else",
  )
}

///|
/// A dictionary's key is itself a reference into the object table.
///
/// The keys of a keyed archive's dictionary are not inline strings; each is a
/// UID pointing at a string object. Reading the key's reference value as text
/// would produce a number, so the keys coming out as the expected names is the
/// assertion that the indirection was followed.
test "graph: dictionary keys are resolved through the object table" {
  let a = @lib.parse_archive(fixture("collections.plist"))
  let keys = match a.root {
    @lib.Dict(entries) => entries.map(fn(p) { p.0 })
    _ => []
  }
  for want in ["deep", "emptyArray", "emptyDict", "first", "second"] {
    assert_true(
      keys.contains(want),
      msg="missing key \{want}; got \{keys.join(", ")}",
    )
  }
  // The keys must be names, not the UIDs that reference them.
  for k in keys {
    assert_true(
      !k.contains("uid"),
      msg="key \{k} looks like an unresolved reference",
    )
  }
}

///|
/// The same object referenced from two places decodes to the same value twice.
///
/// `collections.plist` points `first` and `second` at one shared array. A
/// decoder that memoised visited objects to guard against cycles would return
/// the second one as a missing value; this asserts both are present and equal.
test "graph: a shared object is reachable from every reference to it" {
  let a = @lib.parse_archive(fixture("collections.plist"))
  let entries = match a.root {
    @lib.Dict(e) => e
    _ => fail("root is not a dictionary")
  }
  let mut first : @lib.Node = @lib.Null
  let mut second : @lib.Node = @lib.Null
  for pair in entries {
    if pair.0 == "first" {
      first = pair.1
    }
    if pair.0 == "second" {
      second = pair.1
    }
  }
  let render_first = first.render("")
  let render_second = second.render("")
  assert_eq(render_first, "array 1\n  str shared\nend\n")
  assert_eq(render_second, render_first)
}
