// Reads every binary property list named in a file of paths and reports what
// each one contains.
//
// This is how the reader is checked against the real world rather than against
// fixtures we wrote ourselves. macOS ships around fourteen thousand binary
// plists under `/System/Library` and `/Library`, and about sixteen hundred of
// them are keyed archives.
//
// Usage:
//
//   $ find /System/Library -name '*.plist' > /tmp/paths.txt
//   $ moon run tools/sweep -- /tmp/paths.txt              # summary
//   $ moon run tools/sweep -- /tmp/paths.txt --json       # one line per file
//
// The path list is built outside the program because a directory walk is not
// something the standard library offers portably.

///|
/// Entry point.
fn main raise {
  let args = @env.args()
  let mut path_file = ""
  let mut as_json = false
  for i in 1..<args.length() {
    if args[i] == "--json" {
      as_json = true
    } else if path_file == "" {
      path_file = args[i]
    }
  }
  if path_file == "" {
    println("usage: moon run tools/sweep -- <file-of-paths> [--json]")
    return
  }
  let text = @fs.read_file_to_string(path_file)
  let mut ok = 0
  let mut skipped = 0
  let mut failed = 0
  let mut archives = 0
  let failure_examples : Array[(String, String)] = []
  for view in text.split("\n") {
    let p = view.to_owned()
    if p == "" {
      continue
    }
    let bytes = @fs.read_file_to_bytes(p) catch {
      _ => {
        skipped = skipped + 1
        continue
      }
    }
    if bytes.length() < 8 || bytes.at(0).to_int() != 0x62 {
      skipped = skipped + 1
      continue
    }
    try {
      let bp = @lib.parse_bplist(bytes)
      ok = ok + 1
      if as_json {
        // A caller comparing against another implementation wants the whole
        // tree; a caller reading a summary does not.
        let a = @lib.parse_archive(bytes)
        archives = archives + 1
        let out = StringBuilder()
        out.write_string("{\"file\":")
        out.write_string(@lib.Node::Str(p).to_json())
        out.write_string(",\"roots\":{")
        for i in 0..<a.roots.length() {
          if i > 0 {
            out.write_string(",")
          }
          out.write_string(@lib.Node::Str(a.roots[i].0).to_json())
          out.write_string(":")
          out.write_string(a.roots[i].1.to_json())
        }
        out.write_string("}}")
        println(out.to_string())
      } else {
        ignore(bp)
      }
    } catch {
      e => {
        failed = failed + 1
        if failure_examples.length() < 10 {
          failure_examples.push((p, e.to_string()))
        }
      }
    }
  }
  if as_json {
    return
  }
  println("read \{ok}, failed \{failed}, not a binary plist \{skipped}")
  for pair in failure_examples {
    println("  \{pair.0}")
    println("    \{pair.1}")
  }
}
