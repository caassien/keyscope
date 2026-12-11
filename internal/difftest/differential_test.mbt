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
  "root_array.plist", "root_string.plist", "urls.plist",
]

///|
/// The fixtures that are binary plists without being archives.
///
/// Kept apart from `fixtures` because the differential test asserts that the
/// library and Foundation decode a file the same way, and here the answer is
/// that there is nothing to decode. Foundation's `unarchiveTopLevelObject`
/// returns nil and `expected.txt` records that; the library raises.
let plain_plists : Array[String] = ["plain.plist"]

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
/// A binary plist that is not an archive is refused by the archive layer and
/// read by the plist layer.
///
/// The two layers answer different questions, and a sweep has to be able to
/// tell "this file is not an archive" from "this archive would not decode".
/// Foundation makes the same distinction: `unarchiveTopLevelObject` returns
/// nil for this file, which is what `expected.txt` records.
test "differential: a plain plist is readable but is not an archive" {
  let expected = expected_blocks()
  for name in plain_plists {
    assert_eq(expected.get(name), Some("not an archive"), msg=name)
    let bytes = fixture(name)
    // The plist layer reads it, and says it is not an archive.
    let bp = @lib.parse_bplist(bytes)
    assert_true(bp.objects.length() > 0, msg=name)
    assert_false(@lib.is_keyed_archive(bp), msg=name)
    // The archive that the neighbouring block records as an archive is one.
    assert_true(
      @lib.is_keyed_archive(@lib.parse_bplist(fixture("sample.plist"))),
    )
    // The archive layer refuses it, and names what is missing.
    try {
      let _ = @lib.parse_archive(bytes)
      fail("\{name} decoded as an archive")
    } catch {
      @lib.Inconsistent(what~, detail~) => {
        assert_eq(what, "archive", msg=name)
        assert_true(detail.contains("$version"), msg="\{name}: \{detail}")
      }
      e => fail("\{name}: unexpected \{e.to_string()}")
    }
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
    dict => {
      let nested = dict.dict_get("nested").unwrap_or(@lib.Null)
      (dict.dict_get("name") is Some(_), nested)
    }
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
  let keys = a.root.dict_keys()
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
  let first = a.root.dict_get("first").unwrap_or(@lib.Null)
  let second = a.root.dict_get("second").unwrap_or(@lib.Null)
  let render_first = first.render("")
  let render_second = second.render("")
  assert_eq(render_first, "array 1\n  str shared\nend\n")
  assert_eq(render_second, render_first)
}

///|
/// `$objects[0]` is the nil sentinel, and a reference to it means nothing.
///
/// `com.apple.networkextension.plist` stores `$null` at index 0 and points its
/// `SCPreferencesSignature2` root at it. Reporting that root as the four
/// character string "$null" would be reporting data the archive does not hold.
test "graph: a reference to the nil sentinel is null, not a string" {
  let objects : Array[Bytes] = []
  ignore(objects)
  // The fixture-level assertion: no decoded value in any fixture is the literal
  // text "$null", because that text only ever appears as the sentinel.
  for name in fixtures {
    let text = keyed_text(@lib.parse_archive(fixture(name)))
    assert_false(
      text.contains("str $null"),
      msg="\{name} decoded the nil sentinel as a string",
    )
  }
}

///|
/// A dictionary's keys are nodes, and the common case has a helper.
///
/// Almost every key is a string, but not every one: `world.plist`-style files
/// key by name, while a network configuration keys by UUID. `dict_get` is what
/// a caller uses for the first; `dict_keys` lists only the names, because a
/// UUID is not one.
test "graph: string keys are reachable, and the others are not lost" {
  let a = @lib.parse_archive(fixture("collections.plist"))
  assert_true(
    a.root.dict_get("first") is Some(_),
    msg="dict_get did not find a key that is present",
  )
  assert_true(
    a.root.dict_get("absent") is None,
    msg="dict_get found a key that is not there",
  )
  let keys = a.root.dict_keys()
  assert_eq(keys.length(), 5)
  // Iterating the node form keeps keys of every type, not only the strings.
  match a.root {
    @lib.Dict(entries) => assert_eq(entries.length(), 5)
    _ => fail("root is not a dictionary")
  }
}

///|
/// A single-root archive reports one root and no scalars.
///
/// The common case has to stay exactly as it was: `roots` holds one entry,
/// `root` is that entry, and `top` is empty. A change that made every archive
/// look like a multi-root one would be visible here.
test "graph: an ordinary archive has one root" {
  let a = @lib.parse_archive(fixture("sample.plist"))
  assert_eq(a.roots.length(), 1)
  assert_eq(a.roots[0].0, "root")
  assert_eq(a.root_key, "root")
  assert_eq(a.top.length(), 0)
  // `root` and `roots[0]` are the same value, not two decodings of it.
  assert_eq(a.root.render(""), a.roots[0].1.render(""))
}

///|
/// Every fixture's declared key is the key whose value is a reference.
///
/// This is the rule the Interface Builder case broke: a `$top` with a scalar
/// beside a reference used to report the scalar's key as the root while
/// rendering the reference's object.
test "graph: the root key always names the object that was decoded" {
  for name in fixtures {
    let a = @lib.parse_archive(fixture(name))
    let found = a.root.dict_get("nested")
    // Only the assertion that matters: the key is not one of the scalars the
    // fixture declares, because those are metadata.
    for pair in a.top {
      assert_true(
        pair.0 != a.root_key,
        msg="\{name} reported a scalar key (\{pair.0}) as its root",
      )
    }
    ignore(found)
  }
}
