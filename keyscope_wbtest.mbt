// Whitebox tests run within the package scope.
// Use them to validate internal helpers or invariants.
// Keep them focused; public behavior belongs in `_test.mbt`.

///|
/// The URL resolution cases below are the answers Foundation gives for the same
/// pairs, taken from `URL(string:relativeTo:)` on macOS. That is the definition
/// the values in an archive were produced against, so agreeing with it is the
/// test.
///
/// Each pair is a real distinction RFC 3986 draws, and each one is a place an
/// approximation could quietly differ: replacing the last segment rather than
/// appending, root-relative against path-relative, a query-only reference, and
/// a fragment.
test "url: reference resolution matches Foundation" {
  let cases : Array[(String, String, String)] = [
    // A plain relative path replaces the base's last segment.
    ("https://h.example/a/b", "d", "https://h.example/a/d"),
    ("https://h.example/a/b/", "c/d", "https://h.example/a/b/c/d"),
    // A base with an authority and no path still needs the separator.
    ("https://h.example", "d", "https://h.example/d"),
    ("https://h.example/", "a", "https://h.example/a"),
    // Root-relative keeps the scheme and authority and drops the path.
    ("https://h.example/a/b", "/r", "https://h.example/r"),
    ("file:///a/b/", "/x/y", "file:///x/y"),
    // A reference with its own scheme wins outright.
    (
      "https://h.example/a/b", "http://other.invalid/z", "http://other.invalid/z",
    ),
    // A query-only reference keeps the path and replaces the query.
    ("https://h.example/a/b?x=1", "?y=2", "https://h.example/a/b?y=2"),
    // A fragment-only reference keeps everything.
    ("https://h.example/a/b?x=1", "#f", "https://h.example/a/b?x=1#f"),
    // Dot segments.
    ("https://h.example/a/b", "./d", "https://h.example/a/d"),
    ("https://h.example/a/b", "../d", "https://h.example/d"),
    // A base that is a bare path, which is what a file-relative URL has.
    ("relative/dir/f", "g", "relative/dir/g"),
    ("file:///base/dir/", "leaf.caf", "file:///base/dir/leaf.caf"),
    // Ordinary dot-segment removal, including climbing past the root, which
    // stops there rather than escaping it.
    ("https://h.example/a/b", "../../../d", "https://h.example/d"),
    ("file:///a/b/", "/x/./y", "file:///x/y"),
    ("file:///a/b/", "/x/../y", "file:///y"),
    // A trailing slash on the reference survives.
    ("https://h.example/a/b/", "d/", "https://h.example/a/b/d/"),
    // A query carried by the reference replaces the base's path and query
    // together, and a fragment is appended after both.
    ("https://h.example/a/b?x=1", "d", "https://h.example/a/d"),
    ("https://h.example/a/b", "d?y=1", "https://h.example/a/d?y=1"),
    ("https://h.example/a/b", "d#g", "https://h.example/a/d#g"),
  ]
  for c in cases {
    assert_eq(join_url(c.0, c.1), c.2, msg="joining \"\{c.1}\" onto \"\{c.0}\"")
  }
}

///|
/// An absolute reference is returned unchanged, including the scheme list that
/// used to be hard-coded.
///
/// The previous version recognised four schemes by name and passed the
/// reference through for those alone, so `s3://bucket/key` relative to anything
/// went through path merging and came back mangled.
test "url: any scheme an absolute reference carries is kept" {
  for
    u in [
      "http://h.example/a", "https://h.example/a", "file:///a", "ftp://h.example/a",
      "s3://bucket/key", "mailto:someone@example.invalid", "x-custom://h/a",
    ] {
    assert_eq(join_url("https://base.invalid/x/y", u), u, msg=u)
  }
}

///|
/// Dot-segment removal, including the cases where the segment is the whole
/// reference.
///
/// These come from the same source as the table above: `URL(string:relativeTo:)`
/// on this machine. A merge that forgets to treat a trailing "." as a directory
/// marker, or that lets ".." climb past the root, gives a URL that still parses
/// and points somewhere else.
test "url: dot segments at the end and past the root" {
  let cases : Array[(String, String, String)] = [
    // A trailing "." marks a directory: the last segment is dropped, and the
    // separator stays.
    ("https://h/a/b/c", ".", "https://h/a/b/"),
    ("https://h/a/b/", ".", "https://h/a/b/"),
    // A trailing ".." climbs one segment and keeps the separator.
    ("https://h/a/b/c", "..", "https://h/a/"),
    ("https://h/a/b/", "..", "https://h/a/"),
    ("https://h/a/b/c", "x/..", "https://h/a/b/"),
    // "./" and "../" as whole references.
    ("https://h/a/b", "./", "https://h/a/"),
    ("https://h/a/b", "../", "https://h/"),
    // Interior dot segments, which are dropped rather than resolved.
    ("https://h/a/b/c", "./d/./e", "https://h/a/b/d/e"),
    ("https://h/a/b/c", "x/../y", "https://h/a/b/y"),
    // Climbing past the root stops at it.
    ("https://h/a/b/c", "../../../../g", "https://h/g"),
    // A network-path reference takes the base's scheme and its own authority.
    ("file:///a/b", "//other/p", "file://other/p"),
  ]
  for c in cases {
    assert_eq(join_url(c.0, c.1), c.2, msg="joining \"\{c.1}\" onto \"\{c.0}\"")
  }
}

///|
/// Dot segments that appear before any real segment, which is where the
/// algorithm's first two steps apply.
///
/// The RFC treats a *leading* "../" and "./" differently from one after a
/// slash: at the start they are dropped rather than resolved, because there is
/// nothing above the root to climb to. Merging always puts the base's directory
/// first, so a merge alone never produces a path that begins with one - these
/// have to be asked for directly.
test "url: a path beginning with a dot segment" {
  let cases : Array[(String, String, String)] = [
    // A leading "../" is dropped, not resolved: climbing above the authority
    // would invent a URL.
    ("https://h/a/", "../../../x", "https://h/x"),
    ("https://h/a/", "././x", "https://h/a/x"),
    // "/./" and "/../" keep the separator and drop what precedes it.
    ("https://h/a/b/", "/./x", "https://h/x"),
    ("https://h/a/b/", "/../x", "https://h/x"),
    // A reference that is nothing but dots removes the last segment and keeps
    // the slash, so the result names a directory rather than a file.
    ("https://h/a/b", ".", "https://h/a/"),
    ("https://h/a/b", "..", "https://h/"),
  ]
  for c in cases {
    assert_eq(join_url(c.0, c.1), c.2, msg="\"\{c.1}\" onto \"\{c.0}\"")
  }
}
