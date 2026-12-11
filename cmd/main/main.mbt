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
  // The document is the library's, not this file's. Assembling it here meant a
  // program using the library had to rebuild the same JSON by hand, and the two
  // would drift apart the first time either changed.
  if o.json {
    if o.header_only {
      println(archive.header_json())
    } else {
      println(archive.to_json())
    }
  } else if o.header_only {
    println(archive.header())
  } else {
    // `render` ends every line including the last, and `println` adds one of its
    // own. The trailing byte is dropped here rather than in the library, so that
    // a caller who wants the text as a value gets it with the same convention
    // `header` and `Node::render` use.
    let text = archive.render()
    if text.length() > 0 && text.at(text.length() - 1).to_int() == 0x0A {
      println(text[:text.length() - 1].to_owned())
    } else {
      println(text)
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
