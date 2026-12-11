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
  let mut archive_failed = 0
  let mut not_archive = 0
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
    if !@lib.has_bplist_magic(bytes) {
      skipped = skipped + 1
      continue
    }
    // The two decodes are counted separately, because they are separate
    // claims. Counting `ok` after `parse_bplist` alone reported "read 20979,
    // failed 0" while 2194 archives were being rejected by the object layer:
    // the plist had parsed, so the file looked fine, and `--json` silently
    // wrote nothing for it. A summary that cannot go down is not a check.
    //
    // Both decodes therefore run every time. An earlier version only ran
    // `parse_archive` under `--json`, which made the summary line report
    // "archives decoded 0, archive failures 0" - not because every archive
    // decoded, but because the summary never tried. The counter that exists to
    // catch object-layer regressions was silent in the mode the README quotes.
    let bp = @lib.parse_bplist(bytes) catch {
      e => {
        failed = failed + 1
        if failure_examples.length() < 10 {
          failure_examples.push((p, "plist: \{e.to_string()}"))
        }
        continue
      }
    }
    ok = ok + 1
    // Most binary plists are not keyed archives. Treating "the object layer
    // refused it" as a failure counted every ordinary plist on the machine as
    // a broken archive - 110360 of them here - which is a number that says
    // nothing about whether the object layer works. A file that does not
    // declare `$archiver` is not an archive, and that is a different outcome
    // from an archive that would not decode.
    if !@lib.is_keyed_archive(bp) {
      not_archive = not_archive + 1
      continue
    }
    let a = @lib.parse_archive(bytes) catch {
      e => {
        archive_failed = archive_failed + 1
        if failure_examples.length() < 10 {
          failure_examples.push((p, "archive: \{e.to_string()}"))
        }
        continue
      }
    }
    archives = archives + 1
    if !as_json {
      continue
    }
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
  }
  if as_json {
    return
  }
  println(
    "plists read \{ok}, plist failures \{failed}, of which archives \{archives + archive_failed}, archives decoded \{archives}, archive failures \{archive_failed}, not an archive \{not_archive}, not a binary plist \{skipped}",
  )
  for pair in failure_examples {
    println("  \{pair.0}")
    println("    \{pair.1}")
  }
}
