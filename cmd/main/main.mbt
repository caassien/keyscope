// The command-line front end.
//
// Reading an archive is a library job; this file only decides what to print and
// how to fail. Exit codes are the contract with a shell script: 0 for a decoded
// archive, 1 for a file the library refused, 2 for a caller mistake.

///|
/// What the caller asked for.
struct Options {
  /// The file to read, or "" if none was given.
  path : String
  /// Print the archive as JSON instead of indented text.
  json : Bool
  /// Print only what the archive declares about itself, not its contents.
  header_only : Bool
  /// Print the usage banner and exit successfully.
  help : Bool
}

///|
/// Splits arguments into options and a path.
fn parse_args(args : Array[String]) -> Options raise {
  let mut o = Options::{
    path: "",
    json: false,
    header_only: false,
    help: false,
  }
  for a in args {
    if a == "--json" || a == "-j" {
      o = { ..o, json: true, }
    } else if a == "--header" {
      o = { ..o, header_only: true, }
    } else if a == "--help" || a == "-h" {
      o = { ..o, help: true, }
    } else if a.length() > 0 && a.at(0).to_int() == 0x2D {
      raise Failure("unknown option: \{a}")
    } else if o.path != "" {
      raise Failure("expected one file, got a second: \{a}")
    } else {
      o = { ..o, path: a, }
    }
  }
  o
}

///|
/// Prints the usage banner.
fn usage() -> Unit {
  println(
    (
      #|keyscope - read an NSKeyedArchiver object graph
      #|
      #|usage: keyscope [options] <file>
      #|
      #|  -j, --json     print as JSON instead of indented text
      #|      --header   print only the archive header, not its objects
      #|  -h, --help     print this banner
      #|
      #|Reads the binary property list an NSKeyedArchiver writes and rebuilds the
      #|object graph from it: the flat $objects table is followed through its
      #|CF$UID back-references and each entry's $class, so what comes out is the
      #|tree the archive was made from. This is the encoding behind .nib files,
      #|NSUserDefaults and archived Foundation collections.
      #|
      #|exit codes: 0 decoded, 1 not decodable, 2 bad arguments
      #|
    ),
  )
}

///|
/// Reads a file and prints its object graph.
fn run(o : Options) -> Unit raise {
  if o.path == "" {
    raise Failure("no input file given")
  }
  let bytes = @fs.read_file_to_bytes(o.path) catch {
    @fs.IOError(msg) => raise Failure("cannot read \{o.path}: \{msg}")
  }
  let archive = @lib.parse_archive(bytes) catch {
    e => raise Failure("\{o.path}: \{e.to_string()}")
  }
  if o.json {
    let out = StringBuilder()
    out.write_string("{\"version\":")
    out.write_string(archive.version.to_string())
    out.write_string(",\"archiver\":")
    out.write_string(quote_json(archive.archiver))
    out.write_string(",\"rootKey\":")
    out.write_string(quote_json(archive.root_key))
    out.write_string(",\"objectCount\":")
    out.write_string(archive.object_count.to_string())
    if !o.header_only {
      out.write_string(",\"root\":")
      out.write_string(archive.root.to_json())
    }
    out.write_string("}")
    println(out.to_string())
  } else if o.header_only {
    println(archive.header())
  } else {
    println(archive.header())
    println(archive.root.render(""))
  }
}

///|
/// Wraps a string in JSON quotes, escaping it.
///
/// This reuses the node renderer rather than duplicating the escape table: a
/// `Str` node's JSON form is exactly a quoted, escaped string.
fn quote_json(s : String) -> String {
  @lib.Node::Str(s).to_json()
}

///|
/// Runs and turns any failure into an exit code.
fn main {
  let args = @env.args()
  // Drop the program name. MoonBit passes it as element zero on the native
  // target but not on every backend, so it is checked rather than assumed.
  let mut rest : Array[String] = []
  if args.length() > 0 && args[0].contains("keyscope") {
    for i in 1..<args.length() {
      rest.push(args[i])
    }
  } else {
    rest = args
  }
  let opts = parse_args(rest) catch {
    e => {
      println("keyscope: \{e.to_string()}")
      usage()
      @env.exit(2)
      return
    }
  }
  if opts.help {
    usage()
    return
  }
  run(opts) catch {
    e => {
      println("keyscope: \{e.to_string()}")
      @env.exit(1)
    }
  }
}
