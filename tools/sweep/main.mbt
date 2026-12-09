// Reads every binary property list named in a file of paths and reports how
// many decode.
//
// This is how the reader is checked against the real world rather than against
// fixtures we wrote ourselves. macOS ships around fourteen thousand binary
// plists in `/System/Library` and `/Library` alone - launchd services, asset
// catalogs, language data, glyph name tables - and every one of them is a file
// this library claims to read.
//
// Two of the bugs found this way are worth naming, because no fixture would
// have caught either:
//
//   * A dictionary with more reference slots than the object table has entries
//     was rejected. `read_ref` was checking the *slot index* against the table
//     length, which are different numbers: a ten-pair dictionary has twenty
//     slots. 278 files failed on that alone.
//
//   * Sixteen-byte integers were refused as too wide. Some writers use that
//     width for values that do not fit in `Int64`, and
//     `AGXMetalPerfCountersExternal.plist` contains one: 0x8000_0010_0000_0000,
//     which is a positive number that a signed read turns negative.
//
// Usage:
//
//   $ find /System/Library -name '*.plist' > /tmp/paths.txt
//   $ moon run tools/sweep -- /tmp/paths.txt
//
// The path list is built outside the program because a directory walk is not
// something the standard library offers portably, and because a caller may want
// to sweep a directory this program cannot see.

///|
/// Entry point.
fn main raise {
  let args = @env.args()
  if args.length() < 2 {
    println("usage: moon run tools/sweep -- <file-of-paths>")
    return
  }
  let text = @fs.read_file_to_string(args[1])
  let paths = text.split("\n")
  let mut ok = 0
  let mut skipped = 0
  let mut failed = 0
  // Only the first few failures are worth printing; a systematic mistake shows
  // up in the first handful, and a caller sweeping a whole tree does not want
  // hundreds of lines.
  let failure_examples : Array[(String, String)] = []
  for view in paths {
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
    // A text plist is not this program's input, so it is counted separately
    // rather than as a failure.
    if bytes.length() < 8 || bytes.at(0).to_int() != 0x62 {
      skipped = skipped + 1
      continue
    }
    try {
      let _ = @lib.parse_bplist(bytes)
      ok = ok + 1
    } catch {
      e => {
        if failure_examples.length() < 10 {
          failure_examples.push((p, e.to_string()))
        }
        failed = failed + 1
      }
    }
  }
  println("read \{ok}, failed \{failed}, not a binary plist \{skipped}")
  for pair in failure_examples {
    println("  \{pair.0}")
    println("    \{pair.1}")
  }
}
