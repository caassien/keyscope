// Turning a decoded archive into text and into JSON.
//
// Two renderings of the same tree. The text one is for reading and for tests,
// where a line-by-line diff against Foundation's own output is the whole
// point; the JSON one is for piping into something else, and has to escape.

///|
/// Renders a node as indented plain text.
///
/// The shape mirrors what `NSKeyedUnarchiver` prints when it is asked to
/// describe an archive: one node per line, nesting by two spaces, containers
/// closed by a bare `end`. Keeping that shape means the differential test can
/// compare the two outputs line for line instead of comparing trees.
pub fn Node::render(self : Node, indent : String) -> String {
  let out = StringBuilder()
  render_into(self, indent, out, [])
  out.to_string()
}

///|
/// Renders a scalar node as a single line, for places that quote one inline.
///
/// A container has no single-line form worth printing, so it falls back to its
/// kind and size.
fn trim_node(n : Node) -> String {
  match n {
    Null => "null"
    Bool(b) => "bool \{b}"
    Int(i) => "int \{i}"
    Uint(u) => "uint \{u}"
    Real(d) => "real \{real_text(d)}"
    Str(s) => "str \{s}"
    Data(b) => "data \{hex_bytes(b)}"
    Date(d) => "date \{real_text(d)}"
    Uuid(s) => "uuid \{s}"
    Url(s) => "url \{s}"
    Array(a) => "array \{a.length()}"
    Set(a) => "set \{a.length()}"
    Dict(d) => "dict \{d.length()}"
    Opaque(className~, ..) => "other \{className}"
    Shared(oid~) => "shared \{oid}"
    Cycle => "cycle"
    Other(className~) => "other \{className}"
  }
}

///|
/// Orders two strings lexicographically by their UTF-16 code units.
///
/// `String::compare` in this toolchain orders by length first and only then by
/// content, so `"zz" < "aaa"`. That is a usable total order but not the one a
/// dictionary listing should have, and it is not what the expected output uses.
/// Comparing here explicitly keeps the rendering independent of the standard
/// library's choice.
fn compare_keys(a : String, b : String) -> Int32 {
  let mut i = 0
  let an = a.length()
  let bn = b.length()
  while i < an && i < bn {
    let x = a.at(i).to_int()
    let y = b.at(i).to_int()
    if x < y {
      return -1
    }
    if x > y {
      return 1
    }
    i = i + 1
  }
  if an < bn {
    -1
  } else if an > bn {
    1
  } else {
    0
  }
}

///|
/// Copies a dictionary's entries into key order.
///
/// The file stores them in whatever order the writer emitted, which for a
/// Foundation dictionary is hash order and differs between runs. Sorting is
/// what makes the output comparable; it is done on a copy so the decoded tree
/// keeps the order the file actually had.
fn sorted_entries(entries : Array[(Node, Node)]) -> Array[(Node, Node)] {
  let copy = entries.copy()
  copy.sort_by(fn(a : (Node, Node), b : (Node, Node)) {
    compare_keys(trim_node(a.0), trim_node(b.0))
  })
  copy
}

///|
/// Writes a dictionary key as a JSON object member name.
///
/// JSON member names are strings, so a key of any other type has to be given a
/// string form. It is written in its JSON value form and then quoted, which
/// makes a UUID key come out as `"\"1c1cb35c-...\""`: a reader can see that the
/// name came from an object rather than from a string literal. Collapsing it to
/// the bare text would produce valid JSON that misrepresents what the file held.
fn json_key(n : Node, out : StringBuilder) -> Unit {
  match n {
    Str(s) => json_string(s, out)
    _ => {
      let inner = StringBuilder()
      json_into(n, inner, [])
      json_string(inner.to_string(), out)
    }
  }
}

///|
/// Renders a dictionary key for display.
///
/// Almost every key is a string, and a string key is printed exactly as itself
/// so that the output reads `key name` rather than `key str name`. A key of any
/// other type is printed in its one-line form, which keeps it visible as
/// something other than a plain name - `com.apple.networkextension.plist` keys a
/// dictionary by UUID, and calling that key `1c1cb35c-...` without saying what
/// it is would be reporting a string the archive does not contain.
fn key_text(n : Node) -> String {
  match n {
    Str(s) => s
    _ => trim_node(n)
  }
}

///|
/// Appends one node, recursing into containers.
///
/// `seen` holds the object indices already written out. An archive is a graph
/// and a node reached a second time is the same node; expanding it again is
/// what turned a 12 KB Interface Builder file into 200000 lines, because one
/// button is named from twelve hundred places. A second visit prints a marker
/// instead, which is the fact a reader needs, without the repetition.
fn render_into(
  n : Node,
  indent : String,
  out : StringBuilder,
  seen : Array[Int32],
) -> Unit {
  match n {
    Null => out.write_string("\{indent}null\n")
    Bool(b) => out.write_string("\{indent}bool \{b}\n")
    Int(i) => out.write_string("\{indent}int \{i}\n")
    Uint(u) => out.write_string("\{indent}uint \{u}\n")
    Real(d) => out.write_string("\{indent}real \{real_text(d)}\n")
    Str(s) => out.write_string("\{indent}str \{s}\n")
    Data(b) => out.write_string("\{indent}data \{hex_bytes(b)}\n")
    Date(d) => out.write_string("\{indent}date \{real_text(d)}\n")
    Uuid(s) => out.write_string("\{indent}uuid \{s}\n")
    Url(s) => out.write_string("\{indent}url \{s}\n")
    Array(items) => {
      out.write_string("\{indent}array \{items.length()}\n")
      for item in items {
        render_into(item, indent + "  ", out, seen)
      }
      out.write_string("\{indent}end\n")
    }
    Set(items) => {
      // A set has no order, so its members are rendered sorted. Printing them
      // in stored order would present the writer's hash order as if it were
      // meaningful, and it differs between runs.
      //
      // Each member is rendered in full rather than as its one-line summary.
      // The summary of a container is its kind and size, so a set of two
      // `NSEntityDescription` objects used to print as the same line twice -
      // which is not just unhelpful, it makes the order undefined, because
      // sorting equal strings leaves them wherever they were.
      let rendered : Array[(String, Bool)] = []
      for item in items {
        match item {
          // A scalar has a complete one-line form, so it keeps it.
          Null
          | Bool(_)
          | Int(_)
          | Uint(_)
          | Real(_)
          | Str(_)
          | Data(_)
          | Date(_)
          | Uuid(_)
          | Url(_) => rendered.push((trim_node(item), false))
          // A container's summary is its kind and size, which two different
          // members can share. It is rendered in full instead.
          _ => {
            let one = StringBuilder()
            render_into(item, indent + "  ", one, seen)
            rendered.push((one.to_string(), true))
          }
        }
      }
      let copy = rendered.copy()
      copy.sort_by(fn(a : (String, Bool), b : (String, Bool)) {
        compare_keys(a.0, b.0)
      })
      out.write_string("\{indent}set \{items.length()}\n")
      for one in copy {
        if one.1 {
          out.write_string("\{indent}  element\n")
          out.write_string(one.0)
        } else {
          out.write_string("\{indent}  element \{one.0}\n")
        }
      }
      out.write_string("\{indent}end\n")
    }
    Dict(entries) => {
      out.write_string("\{indent}dict\n")
      for pair in sorted_entries(entries) {
        out.write_string("\{indent}  key \{key_text(pair.0)}\n")
        render_into(pair.1, indent + "    ", out, seen)
      }
      out.write_string("\{indent}end\n")
    }
    Opaque(oid~, className~, fields~) => {
      // An object already written out is named rather than repeated. The class
      // name alone would say nothing about what the object held, and the fields
      // are in the file whether or not their meaning is known.
      if seen.contains(oid) {
        out.write_string("\{indent}shared \{oid}\n")
        return
      }
      seen.push(oid)
      out.write_string("\{indent}other \{className}\n")
      for pair in sorted_entries(fields) {
        out.write_string("\{indent}  field \{key_text(pair.0)}\n")
        render_into(pair.1, indent + "    ", out, seen)
      }
      out.write_string("\{indent}end\n")
    }
    Other(className~) => out.write_string("\{indent}other \{className}\n")
    Cycle => out.write_string("\{indent}cycle\n")
    Shared(oid~) => out.write_string("\{indent}shared \{oid}\n")
  }
}

///|
/// Formats a real number without losing the distinction between 1 and 1.0.
///
/// `Double::to_string` in the standard library prints an integral value as
/// `1`, which would make a real indistinguishable from an integer in the
/// text output. The trailing `.0` is added back so the two stay separable.
fn real_text(d : Double) -> String {
  // `Double::to_string` prints negative zero as "0", dropping the sign, so the
  // sign is taken from the bit pattern instead of from the text. This is not a
  // cosmetically important distinction in general, but it is a visible one: an
  // archive can hold -0.0, Foundation reports it as -0.0, and a decoder that
  // prints 0.0 is reporting a different number.
  let negative_zero = d == 0.0 &&
    d.reinterpret_as_uint64().reinterpret_as_int64() < 0L
  if negative_zero {
    return "-0.0"
  }
  let s = d.to_string()
  // Every character that would mean "this already carries a fraction, an
  // exponent, or is nan/inf" is ASCII, so the scan is over bytes. Note that
  // `String::at` yields a `UInt16`, not a `Char`: comparing it against a
  // character literal is a type error, and comparing it against a number is
  // the only form that works.
  let mut i = 0
  while i < s.length() {
    let c = s.at(i).to_int()
    if c == 0x2E || c == 0x65 || c == 0x45 || c == 0x6E || c == 0x4E {
      return s
    }
    i = i + 1
  }
  s + ".0"
}

///|
/// Renders bytes as lowercase hex with no separators.
pub fn hex_bytes(b : Bytes) -> String {
  let digits : Array[Char] = [
    '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
  ]
  let out = StringBuilder()
  for i in 0..<b.length() {
    let v = b.at(i).to_int()
    out.write_char(digits[v >> 4])
    out.write_char(digits[v & 0x0F])
  }
  out.to_string()
}

///|
/// Renders a node as JSON.
///
/// Types a JSON value cannot carry are tagged rather than flattened: a date is
/// an object with a `date` field holding seconds since the reference epoch, and
/// binary data is an object with a `data` field holding hex. Turning a date
/// into a bare number would make it indistinguishable from one, and there is no
/// byte string in JSON at all.
pub fn Node::to_json(self : Node) -> String {
  let out = StringBuilder()
  json_into(self, out, [])
  out.to_string()
}

///|
/// Appends a node as JSON, recursing into containers.
fn json_into(n : Node, out : StringBuilder, seen : Array[Int32]) -> Unit {
  match n {
    Null => out.write_string("null")
    Bool(b) => out.write_string(if b { "true" } else { "false" })
    Int(i) => out.write_string(i.to_string())
    Uint(u) => out.write_string(u.to_string())
    Real(d) => out.write_string(json_double(d))
    Str(s) => json_string(s, out)
    Data(b) => {
      out.write_string("{\"data\":")
      json_string(hex_bytes(b), out)
      out.write_string("}")
    }
    Date(d) => {
      out.write_string("{\"date\":")
      out.write_string(json_double(d))
      out.write_string("}")
    }
    Uuid(s) => {
      out.write_string("{\"uuid\":")
      json_string(s, out)
      out.write_string("}")
    }
    Url(s) => {
      out.write_string("{\"url\":")
      json_string(s, out)
      out.write_string("}")
    }
    Set(items) => {
      // A JSON array is the only shape available; the wrapping object says the
      // order was not meaningful. The members are sorted by their own JSON text
      // so that two archives holding the same set render identically - the file
      // stores them in hash order, which differs between runs.
      let rendered : Array[String] = []
      for item in items {
        let one = StringBuilder()
        json_into(item, one, seen)
        rendered.push(one.to_string())
      }
      let copy = rendered.copy()
      copy.sort_by(fn(a : String, b : String) { compare_keys(a, b) })
      out.write_string("{\"set\":[")
      for i in 0..<copy.length() {
        if i > 0 {
          out.write_string(",")
        }
        out.write_string(copy[i])
      }
      out.write_string("]}")
    }
    Array(items) => {
      out.write_string("[")
      for i in 0..<items.length() {
        if i > 0 {
          out.write_string(",")
        }
        json_into(items[i], out, seen)
      }
      out.write_string("]")
    }
    Dict(entries) => {
      out.write_string("{")
      let sorted = sorted_entries(entries)
      for i in 0..<sorted.length() {
        if i > 0 {
          out.write_string(",")
        }
        json_key(sorted[i].0, out)
        out.write_string(":")
        json_into(sorted[i].1, out, seen)
      }
      out.write_string("}")
    }
    Opaque(oid~, className~, fields~) => {
      if seen.contains(oid) {
        out.write_string("{\"shared\":")
        out.write_string(oid.to_string())
        out.write_string("}")
        return
      }
      seen.push(oid)
      out.write_string("{\"unmodelledClass\":")
      json_string(className, out)
      out.write_string(",\"fields\":{")
      let sorted = sorted_entries(fields)
      for i in 0..<sorted.length() {
        if i > 0 {
          out.write_string(",")
        }
        json_key(sorted[i].0, out)
        out.write_string(":")
        json_into(sorted[i].1, out, seen)
      }
      out.write_string("}}")
    }
    Other(className~) => {
      out.write_string("{\"unmodelledClass\":")
      json_string(className, out)
      out.write_string("}")
    }
    Cycle => out.write_string("{\"cycle\":true}")
    Shared(oid~) => {
      out.write_string("{\"shared\":")
      out.write_string(oid.to_string())
      out.write_string("}")
    }
  }
}

///|
/// Formats a double for JSON.
///
/// JSON has no way to write a non-finite number, so those become null, which is
/// the conventional mapping. An integral value keeps its `.0` so that a reader
/// can still tell a real from an integer.
fn json_double(d : Double) -> String {
  if d != d {
    return "null"
  }
  if d == 1.0 / 0.0 || d == -1.0 / 0.0 {
    return "null"
  }
  real_text(d)
}

///|
/// Writes a JSON string literal, escaping what RFC 8259 requires.
///
/// Control characters below 0x20 have no literal form in JSON and must be
/// written as `\u00XX`. A lone surrogate cannot appear in a MoonBit string, so
/// only the range and the two quote characters and the backslash need handling.
fn json_string(s : String, out : StringBuilder) -> Unit {
  let digits : Array[Char] = [
    '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
  ]
  out.write_char('"')
  for i in 0..<s.length() {
    // `String::at` yields the UTF-16 code unit, so the escapes below are the
    // code points themselves: they are all ASCII, where the two coincide.
    let c = s.at(i).to_int()
    if c == 0x22 {
      out.write_string("\\\"")
    } else if c == 0x5C {
      out.write_string("\\\\")
    } else if c == 0x0A {
      out.write_string("\\n")
    } else if c == 0x0D {
      out.write_string("\\r")
    } else if c == 0x09 {
      out.write_string("\\t")
    } else if c == 0x08 {
      out.write_string("\\b")
    } else if c == 0x0C {
      out.write_string("\\f")
    } else if c < 0x20 {
      out.write_string("\\u00")
      out.write_char(digits[c >> 4])
      out.write_char(digits[c & 0x0F])
    } else {
      out.write_char(c.unsafe_to_char())
    }
  }
  out.write_char('"')
}

///|
/// Renders the header an archive declares about itself.
pub fn Archive::header(self : Archive) -> String {
  let out = StringBuilder()
  out.write_string("version \{self.version}\n")
  out.write_string("archiver \{self.archiver}\n")
  out.write_string("root-key \{self.root_key}\n")
  // `root-key` names the first root. Say so when there are more, rather than
  // letting a reader assume the archive held one object.
  if self.roots.length() > 1 {
    out.write_string("roots \{self.roots.length()}\n")
    for pair in self.roots {
      out.write_string("root \{pair.0}\n")
    }
  }
  out.write_string("objects \{self.object_count}\n")
  // `$top`'s scalars are not objects; they are version numbers and counters.
  // Listing them keeps the header from looking smaller than the file is.
  for pair in self.top {
    out.write_string("top \{pair.0} \{pair.1}\n")
  }
  out.to_string()
}

///|
/// Renders the whole archive as one JSON document.
///
/// This is what the command line writes, and it lives here rather than in
/// `cmd/main` so that a program using the library gets the same document
/// without assembling it by hand. The shape is the command line's, field for
/// field: `version`, `archiver`, `rootKey`, `objectCount`, then `root` (the
/// first root), `roots` (all of them, when the archive names more than one),
/// and `topScalars` (the `$top` entries that hold a value rather than a
/// reference).
///
/// `root` and `roots` are both written because they answer different questions.
/// An archive authored with one root - almost all of them - is read from
/// `root`; an Interface Builder or network-configuration file that names
/// several is read from `roots`, and `root` is its first.
///
/// `header_only` drops everything after `objectCount`, which is what a caller
/// that wants to know what the file claims about itself but not what is in it
/// asks for.
pub fn Archive::to_json(self : Archive) -> String {
  self.json_document(false)
}

///|
/// Renders only what the archive declares about itself, as JSON.
///
/// The same document `to_json` produces with the objects left out. It is a
/// separate name rather than a flag on `to_json` because the two are different
/// requests, and a boolean at the call site reads worse than the two words do.
pub fn Archive::header_json(self : Archive) -> String {
  self.json_document(true)
}

///|
/// The one place the JSON document is assembled, so the two public forms cannot
/// drift apart.
fn Archive::json_document(self : Archive, header_only : Bool) -> String {
  let out = StringBuilder()
  out.write_string("{\"version\":")
  out.write_string(self.version.to_string())
  out.write_string(",\"archiver\":")
  json_string(self.archiver, out)
  out.write_string(",\"rootKey\":")
  json_string(self.root_key, out)
  out.write_string(",\"objectCount\":")
  out.write_string(self.object_count.to_string())
  if header_only {
    out.write_string("}")
    return out.to_string()
  }
  out.write_string(",\"root\":")
  out.write_string(self.root.to_json())
  out.write_string(",\"roots\":{")
  for i in 0..<self.roots.length() {
    if i > 0 {
      out.write_string(",")
    }
    json_string(self.roots[i].0, out)
    out.write_string(":")
    out.write_string(self.roots[i].1.to_json())
  }
  out.write_string("}")
  if self.top.length() > 0 {
    out.write_string(",\"topScalars\":{")
    for i in 0..<self.top.length() {
      if i > 0 {
        out.write_string(",")
      }
      json_string(self.top[i].0, out)
      out.write_string(":")
      json_string(self.top[i].1, out)
    }
    out.write_string("}")
  }
  out.write_string("}")
  out.to_string()
}

///|
/// Renders the whole archive as the indented text the command line prints.
///
/// The header, then every root. A single root is printed without a heading,
/// because a heading above the only object would be noise; several roots are
/// named, because otherwise there is no way to tell where one ends. The `$top`
/// scalars follow, since they are part of what the file declares and a reader
/// comparing two archives needs to see them.
pub fn Archive::render(self : Archive) -> String {
  let out = StringBuilder()
  out.write_string(self.header())
  for pair in self.roots {
    if self.roots.length() > 1 {
      out.write_string("root \{pair.0}\n")
    }
    out.write_string(pair.1.render(""))
  }
  for pair in self.top {
    out.write_string("top \{pair.0} \{pair.1}\n")
  }
  out.to_string()
}
