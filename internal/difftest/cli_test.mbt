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
