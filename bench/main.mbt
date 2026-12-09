// Reader benchmarks.
//
// Run with `moon run bench`. Each line reports the mean time of one operation,
// so a regression in a hot path shows up as a number rather than as an
// impression.
//
// The operations are split along the layer boundaries, because that is where a
// regression would come from and because they scale differently: decoding the
// plist is linear in the number of objects, following the object graph is
// linear in the number of references, and rendering is linear in the size of
// the output.

///|
/// Reads a fixture by name.
fn load(name : String) -> Bytes raise {
  let dir = @env.current_dir().unwrap()
  @fs.read_file_to_bytes(dir + "/internal/fixtures/" + name)
}

///|
/// Entry point.
///
/// Fixtures are read once here rather than in a top-level `let`, which cannot
/// raise.
fn main raise {
  let sample = load("sample.plist")
  let numbers = load("numbers.plist")
  let strings = load("strings.plist")
  let collections = load("collections.plist")
  println("fixture              operation                mean")
  report("sample.plist", "parse_bplist", fn() raise {
    ignore(@lib.parse_bplist(sample))
  })
  report("sample.plist", "parse_archive", fn() raise {
    ignore(@lib.parse_archive(sample))
  })
  report("sample.plist", "render and walk", fn() raise {
    let a = @lib.parse_archive(sample)
    ignore(a.root.render(""))
  })
  report("sample.plist", "to_json", fn() raise {
    let a = @lib.parse_archive(sample)
    ignore(a.root.to_json())
  })
  report("numbers.plist", "parse_archive (22 values)", fn() raise {
    ignore(@lib.parse_archive(numbers))
  })
  report("strings.plist", "parse_archive (10 strings)", fn() raise {
    ignore(@lib.parse_archive(strings))
  })
  report("collections.plist", "parse_archive (shared refs)", fn() raise {
    ignore(@lib.parse_archive(collections))
  })
}

///|
/// Times `f` and prints one line.
///
/// `Summary` is abstract and exposes no accessor, so the numbers are read back
/// out of `dump_summaries`, which renders JSON. Timing a loop by hand does not
/// work here: `@env.now()` is a millisecond counter, so one iteration of any of
/// these operations rounds to zero and the mean is noise.
fn report(
  label : String,
  op : String,
  count~ : UInt32 = 20U,
  f : () -> Unit raise?,
) -> Unit {
  let b = @core_bench.Bench()
  b.bench(name="\{label}  \{op}", () => f() catch { _ => () }, count~)
  let text = b.dump_summaries()
  let parsed : Result[Json, Unit] = Ok(@json.parse(text)) catch { _ => Err(()) }
  match parsed {
    Ok(entries) =>
      match entries {
        Array(list) =>
          for entry in list {
            match entry {
              Object(m) => {
                let name = match m.get("name") {
                  Some(String(n)) => n
                  _ => ""
                }
                let mean = match m.get("mean") {
                  Some(Number(n, ..)) => n
                  _ => 0.0
                }
                println(pad(name, 50) + format_us(mean))
              }
              _ => ()
            }
          }
        _ => println(text)
      }
    Err(_) => println(text)
  }
}

///|
/// Right-pads a label so the columns line up.
fn pad(s : String, width : Int32) -> String {
  let buf = StringBuilder()
  buf.write_string(s)
  let mut i = s.length()
  while i < width {
    buf.write_char(' ')
    i = i + 1
  }
  buf.to_string()
}

///|
/// Formats a microsecond count with three decimal places.
fn format_us(us : Double) -> String {
  let thousandths = (us * 1000.0).to_int()
  let whole = thousandths / 1000
  let frac = thousandths % 1000
  let frac_text = if frac < 10 {
    "00\{frac}"
  } else if frac < 100 {
    "0\{frac}"
  } else {
    frac.to_string()
  }
  "\{whole}.\{frac_text} us"
}
