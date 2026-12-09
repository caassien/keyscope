// The command-line surface, as data.
//
// The option parser lives here rather than in `cmd/main` so it can be tested:
// a parser compiled into an executable package is only reachable by spawning a
// process, and the mistakes worth catching in it — a flag silently treated as a
// file name, two files accepted, a typo ignored — are exactly the ones a shell
// script would hit first.

///|
/// What a caller asked for on the command line.
pub(all) struct Options {
  /// The file to read, or "" when none was given.
  path : String
  /// Print the archive as JSON instead of indented text.
  json : Bool
  /// Print only what the archive declares about itself, not its contents.
  header_only : Bool
  /// Print the usage banner and exit successfully.
  help : Bool
}

///|
/// Splits command-line arguments into options and a path.
///
/// Everything that starts with `-` is an option. An option this version does
/// not know is refused rather than treated as a file name: otherwise a typo
/// turns into a confusing "cannot read --jsn" instead of "unknown option".
pub fn parse_args(args : Array[String]) -> Options raise CliError {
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
      raise CliError("unknown option: \{a}")
    } else if o.path != "" {
      raise CliError("expected one file, got a second: \{a}")
    } else {
      o = { ..o, path: a, }
    }
  }
  o
}

///|
/// A mistake in how the program was called, as opposed to in the file it was
/// given.
pub(all) suberror CliError {
  /// The arguments could not be understood.
  CliError(String)
}

///|
/// Renders a usage error.
pub fn CliError::to_string(self : CliError) -> String {
  match self {
    CliError(msg) => msg
  }
}

///|
/// The usage banner.
pub fn usage() -> String {
  let text =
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
  text
}
