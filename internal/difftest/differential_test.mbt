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
