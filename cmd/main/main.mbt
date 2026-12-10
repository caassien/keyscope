// The command-line front end.
//
// Reading an archive is a library job, and the option parser is in the library
// too (`cli.mbt`), so this file only wires them to the process: read a file,
// print the result, turn a failure into an exit code. The exit codes are the
// contract with a shell script — 0 decoded, 1 not decodable, 2 bad arguments.

///|
/// Reads a file and prints its object graph.
fn run(o : @lib.Options) -> Unit raise @lib.CliError {
  if o.path == "" {
    raise @lib.CliError("no input file given")
  }
  let bytes = @fs.read_file_to_bytes(o.path) catch {
    @fs.IOError(msg) => raise @lib.CliError("cannot read \{o.path}: \{msg}")
  }
  let archive = @lib.parse_archive(bytes) catch {
    e => raise @lib.CliError("\{o.path}: \{e.to_string()}")
  }
  if o.json {
    // The header fields and the tree are one object, because a caller piping
    // this somewhere wants one document rather than a banner and a value.
    let out = StringBuilder()
    out.write_string("{\"version\":")
    out.write_string(archive.version.to_string())
    out.write_string(",\"archiver\":")
    out.write_string(@lib.Node::Str(archive.archiver).to_json())
    out.write_string(",\"rootKey\":")
    out.write_string(@lib.Node::Str(archive.root_key).to_json())
    out.write_string(",\"objectCount\":")
    out.write_string(archive.object_count.to_string())
    if !o.header_only {
      // `root` is the first root and `roots` is all of them. Both are written:
      // a caller that only wants the document archived with a single root reads
      // `root`, and one that wants everything reads `roots`.
      out.write_string(",\"root\":")
      out.write_string(archive.root.to_json())
      out.write_string(",\"roots\":{")
      for i in 0..<archive.roots.length() {
        if i > 0 {
          out.write_string(",")
        }
        out.write_string(@lib.Node::Str(archive.roots[i].0).to_json())
        out.write_string(":")
        out.write_string(archive.roots[i].1.to_json())
      }
      out.write_string("}")
      if archive.top.length() > 0 {
        out.write_string(",\"topScalars\":{")
        for i in 0..<archive.top.length() {
          if i > 0 {
            out.write_string(",")
          }
          out.write_string(@lib.Node::Str(archive.top[i].0).to_json())
          out.write_string(":")
          out.write_string(@lib.Node::Str(archive.top[i].1).to_json())
        }
        out.write_string("}")
      }
    }
    out.write_string("}")
    println(out.to_string())
  } else if o.header_only {
    println(archive.header())
  } else {
    println(archive.header())
    if archive.roots.length() == 1 {
      println(archive.root.render(""))
    } else {
      // More than one root: name each so the reader can tell them apart. A
      // single root is printed bare, because a heading would be noise on the
      // ordinary case.
      for pair in archive.roots {
        println("root \{pair.0}")
        println(pair.1.render(""))
      }
    }
    if archive.top.length() > 0 {
      for pair in archive.top {
        println("top \{pair.0} \{pair.1}")
      }
    }
  }
}

///|
/// Runs and turns any failure into an exit code.
fn main {
  let args = @env.args()
  // MoonBit passes the program name as element zero on the native target but
  // not on every backend, so it is checked rather than assumed.
  let mut rest : Array[String] = []
  if args.length() > 0 && args[0].contains("keyscope") {
    for i in 1..<args.length() {
      rest.push(args[i])
    }
  } else {
    rest = args
  }
  let opts = @lib.parse_args(rest) catch {
    e => {
      println("keyscope: \{e.to_string()}")
      println(@lib.usage())
      @env.exit(2)
      return
    }
  }
  if opts.help {
    println(@lib.usage())
    return
  }
  run(opts) catch {
    e => {
      println("keyscope: \{e.to_string()}")
      @env.exit(1)
    }
  }
}
