// The command line, exercised through the same library calls it makes.
//
// Testing `main` itself would mean spawning a process, which the test harness
// does not do portably. What can be tested is the part that decides what to
// print: the option parser and the two renderings. Those are where a wrong
// answer would come from; `main` only wires them to `@env`.

///|
/// The options the CLI would parse from these arguments.
fn opts(args : Array[String]) -> @lib.Options raise @lib.CliError {
  @lib.parse_args(args)
}

///|
/// A path is taken as the input file, and the flags are recognised.
test "cli: flags and a path are separated" {
  let a = opts(["--json", "x.plist"])
  assert_true(a.json, msg="--json was not recognised")
  assert_eq(a.path, "x.plist")
  assert_false(a.header_only)
  let b = opts(["-j", "--header", "x.plist"])
  assert_true(b.json, msg="-j was not recognised")
  assert_true(b.header_only, msg="--header was not recognised")
  assert_eq(b.path, "x.plist")
  let c = opts(["--help"])
  assert_true(c.help, msg="--help was not recognised")
}

///|
/// An unknown flag is refused rather than treated as a file name.
///
/// Without this, `keyscope --jsn file` would try to open a file called
/// `--jsn`, and the error would be about a missing file rather than about the
/// typo.
test "cli: an unknown option is refused" {
  assert_true(
    try {
      let _ = opts(["--jsn", "x.plist"])
      false
    } catch {
      _ => true
    },
  )
}

///|
/// A second file name is refused rather than silently ignored.
test "cli: two file names are refused" {
  assert_true(
    try {
      let _ = opts(["a.plist", "b.plist"])
      false
    } catch {
      _ => true
    },
  )
}

///|
/// The JSON rendering is valid JSON in shape and carries the archive's header.
test "cli: the JSON output names the archive it came from" {
  let a = @lib.parse_archive(fixture("sample.plist"))
  let json = a.root.to_json()
  assert_true(json.has_prefix("{"), msg="not an object: \{json}")
  assert_true(json.has_suffix("}"), msg="not an object: \{json}")
  assert_true(json.contains("\"name\":\"keyscope\""), msg=json)
  assert_true(json.contains("\"count\":42"), msg=json)
  assert_true(json.contains("\"flag\":true"), msg=json)
  // A real must stay distinguishable from an integer.
  assert_true(json.contains("\"ratio\":1.5"), msg=json)
  // Data is tagged rather than flattened, because JSON has no byte string.
  assert_true(json.contains("\"data\":\"deadbeef\""), msg=json)
}

///|
/// JSON strings are escaped, so a value containing a quote does not end the
/// string early.
test "cli: JSON escaping" {
  let n : @lib.Node = @lib.Str("a\"b\\c\nd\te")
  assert_eq(n.to_json(), "\"a\\\"b\\\\c\\nd\\te\"")
  // A control character has no literal form and must become \u00XX.
  let ctl : @lib.Node = @lib.Str("x\u{01}y")
  assert_eq(ctl.to_json(), "\"x\\u0001y\"")
}

///|
/// A non-finite real becomes null, which is the only thing JSON can hold.
test "cli: a non-finite real is null in JSON" {
  let inf : @lib.Node = @lib.Real(1.0 / 0.0)
  assert_eq(inf.to_json(), "null")
  let nan : @lib.Node = @lib.Real(0.0 / 0.0)
  assert_eq(nan.to_json(), "null")
}

///|
/// The header rendering reports what the archive declared.
test "cli: the header names the version and the archiver" {
  let a = @lib.parse_archive(fixture("sample.plist"))
  let h = a.header()
  assert_true(h.contains("version 100000"), msg=h)
  assert_true(h.contains("archiver NSKeyedArchiver"), msg=h)
  assert_true(h.contains("root-key root"), msg=h)
}

///|
/// Builds a byte string from integers.
fn local_bytes(values : Array[Int32]) -> Bytes {
  let out = Buffer()
  for v in values {
    out.write_byte(v.to_int64().to_byte())
  }
  out.to_bytes()
}

///|
/// A `CliError` renders as the message it carries, not as its type name.
///
/// This is the mistake that shipped: `run` was declared with a bare `raise`, so
/// the value caught in `main` was an `Error` and `to_string` resolved to the
/// generated one. Every failure printed the fully qualified type name, and the
/// tests passed because none of them looked at the text.
test "cli: an error renders as its message" {
  let e = @lib.CliError("unknown option: --jsn")
  assert_eq(e.to_string(), "unknown option: --jsn")
  assert_false(
    e.to_string().contains("CliError"),
    msg="the type name leaked into the message",
  )
}

///|
/// Every rejection `parse_args` makes carries a message a reader can act on.
test "cli: parse_args messages name the problem" {
  let unknown = try {
    let _ = @lib.parse_args(["--nope"])
    ""
  } catch {
    e => e.to_string()
  }
  assert_true(
    unknown.contains("unknown option") && unknown.contains("--nope"),
    msg=unknown,
  )
  let two_files = try {
    let _ = @lib.parse_args(["a.plist", "b.plist"])
    ""
  } catch {
    e => e.to_string()
  }
  assert_true(
    two_files.contains("a second") && two_files.contains("b.plist"),
    msg=two_files,
  )
}

///|
/// Every node type has a text form and a JSON form, and each is asserted
/// individually.
///
/// The fixtures exercise all of these, but through the differential test, which
/// only says the whole rendering matched. A branch that renders one type as a
/// plausible-looking wrong thing would still pass there if the fixture happened
/// not to contain that type; these assert each one directly.
test "render: every node type has a text form" {
  let cases : Array[(@lib.Node, String)] = [
    (@lib.Null, "null\n"),
    (@lib.Bool(true), "bool true\n"),
    (@lib.Bool(false), "bool false\n"),
    (@lib.Int(-7L), "int -7\n"),
    // An unsigned value stays distinguishable from a signed one, because the
    // whole reason `Uint` exists is that a sixteen-byte integer can exceed what
    // an `Int64` holds.
    (@lib.Uint(9223372105574252544UL), "uint 9223372105574252544\n"),
    (@lib.Real(2.5), "real 2.5\n"),
    // An integral real keeps its point, so it stays distinguishable from int.
    (@lib.Real(3.0), "real 3.0\n"),
    (@lib.Str("hi"), "str hi\n"),
    (@lib.Data(local_bytes([0xDE, 0xAD])), "data dead\n"),
    (@lib.Date(0.0), "date 0.0\n"),
    (
      @lib.Uuid("6f9619ff-8b86-d011-b42d-00c04fc964ff"),
      "uuid 6f9619ff-8b86-d011-b42d-00c04fc964ff\n",
    ),
    (@lib.Url("https://example.invalid/a"), "url https://example.invalid/a\n"),
    (@lib.Other(className="MyClass"), "other MyClass\n"),
    // An unmodelled class keeps its fields, sorted the same way a dictionary's
    // keys are, so that two archives differing only in stored order render the
    // same.
    (
      @lib.Opaque(oid=7, className="LCFileData", fields=[
        (@lib.Str("bpm"), @lib.Real(120.0)),
        (@lib.Str("fileURL"), @lib.Url("file:///a.caf")),
      ]),
      "other LCFileData\n  field bpm\n    real 120.0\n  field fileURL\n    url file:///a.caf\nend\n",
    ),
    (@lib.Array([@lib.Int(1L)]), "array 1\n  int 1\nend\n"),
    (
      @lib.Set([@lib.Str("b"), @lib.Str("a")]),
      "set 2\n  element str a\n  element str b\nend\n",
    ),
    (
      @lib.Dict([(@lib.Str("b"), @lib.Int(2L)), (@lib.Str("a"), @lib.Int(1L))]),
      "dict\n  key a\n    int 1\n  key b\n    int 2\nend\n",
    ),
  ]
  for c in cases {
    assert_eq(c.0.render(""), c.1)
  }
}

///|
/// The same for JSON, where the shapes differ: a date and a byte string cannot
/// be plain values.
test "render: every node type has a JSON form" {
  let cases : Array[(@lib.Node, String)] = [
    (@lib.Null, "null"),
    (@lib.Bool(true), "true"),
    (@lib.Int(-7L), "-7"),
    // JSON has one number type, but the digits still have to be the unsigned
    // value rather than a signed reinterpretation of its bits.
    (@lib.Uint(9223372105574252544UL), "9223372105574252544"),
    (@lib.Real(2.5), "2.5"),
    (@lib.Str("hi"), "\"hi\""),
    (@lib.Data(local_bytes([0xDE, 0xAD])), "{\"data\":\"dead\"}"),
    (@lib.Date(0.0), "{\"date\":0.0}"),
    (@lib.Uuid("u"), "{\"uuid\":\"u\"}"),
    (@lib.Url("v"), "{\"url\":\"v\"}"),
    (@lib.Other(className="MyClass"), "{\"unmodelledClass\":\"MyClass\"}"),
    (
      @lib.Opaque(oid=7, className="LCFileData", fields=[
        (@lib.Str("bpm"), @lib.Real(120.0)),
      ]),
      "{\"unmodelledClass\":\"LCFileData\",\"fields\":{\"bpm\":120.0}}",
    ),
    (@lib.Array([@lib.Int(1L)]), "[1]"),
    (@lib.Set([@lib.Str("only")]), "{\"set\":[\"only\"]}"),
    (@lib.Dict([(@lib.Str("a"), @lib.Int(1L))]), "{\"a\":1}"),
  ]
  for c in cases {
    assert_eq(c.0.to_json(), c.1)
  }
}

///|
/// A single-root archive's header is what it always was.
///
/// The extra lines that describe multiple roots and `$top` scalars must not
/// appear when there is one root and no scalars, or every ordinary archive's
/// header would grow noise.
test "cli: an ordinary header has no multi-root lines" {
  let a = @lib.parse_archive(fixture("sample.plist"))
  let h = a.header()
  assert_false(h.contains("roots "), msg=h)
  assert_false(h.contains("top "), msg=h)
  // Exactly the four lines.
  assert_eq(h.split("\n").count(), 5)
}
