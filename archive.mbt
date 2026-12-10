// The `NSKeyedArchiver` object graph.
//
// A keyed archive is a binary plist with a fixed shape:
//
//   $version  an integer, currently 100000
//   $archiver "NSKeyedArchiver"
//   $top      a dictionary naming the object the archive was made from
//   $objects  a flat array of every object, referenced by index
//
// The flatness is the whole point. Foundation collections are not nested in the
// file; they are entries in `$objects` that hold `CF$UID` back-references to
// other entries. Decoding the plist therefore yields a table, not a tree, and
// this file is what turns one into the other.
//
// Nothing in the format carries a type wider than "this is a string", so the
// concrete class comes from a `$class` entry, whose `$classes` array names the
// chain from the most specific class up to `NSObject`. A `__NSCFNumber` is the
// same tag as an `NSNumber`; the distinction lives only in that array.

///|
/// A decoded object from the archive, with its class name resolved.
pub(all) enum Node {
  /// The `$null` placeholder that stands for a nil reference.
  Null
  /// A boolean, decoded from `__NSCFBoolean`.
  Bool(Bool)
  /// A signed integer.
  Int(Int64)
  /// An integer too large for `Int64`, which a writer stores at sixteen bytes.
  Uint(UInt64)
  /// A floating-point number.
  Real(Double)
  /// A string.
  Str(String)
  /// An opaque byte string.
  Data(Bytes)
  /// A date, as seconds since 2001-01-01T00:00:00Z.
  Date(Double)
  /// A universally unique identifier, in the canonical hyphenated form.
  Uuid(String)
  /// A URL, already resolved against the base it was archived with.
  Url(String)
  /// An array, in stored order.
  Array(Array[Node])
  /// A set, whose members have no meaningful order.
  Set(Array[Node])
  /// A dictionary, in file order.
  ///
  /// Keys are nodes rather than strings because a keyed archive's keys are
  /// objects like any other. Almost always they are strings, but
  /// `com.apple.networkextension.plist` keys a dictionary by `NSUUID`, and a
  /// model that could only hold string keys rejected the whole file. Use
  /// `dict_get` for the common case.
  Dict(Array[(Node, Node)])
  /// Anything the decoder does not model, carrying the class name it declared
  /// so the caller can still see what was there.
  Other(className~ : String)
}

///|
/// What a keyed archive declared about itself, plus its roots.
pub(all) struct Archive {
  /// `$version`, normally 100000.
  version : Int64
  /// `$archiver`, normally "NSKeyedArchiver".
  archiver : String
  /// The key of the first root, normally "root".
  root_key : String
  /// The first root object. Equal to `roots[0].1`.
  root : Node
  /// Every root, in the order `$top` listed them.
  ///
  /// `$top` holds one entry for a document archived with
  /// `archivedData(withRootObject:)`, but it is not limited to one. A
  /// `com.apple.networkextension` preferences file puts six entries there —
  /// `Version`, `Generation`, `SCPreferencesSignature2`, `Index` and two
  /// per-configuration UUIDs — and four of them are references to real objects.
  /// Reporting only the first would be reporting a quarter of the file, so they
  /// are all kept.
  ///
  /// A scalar value in `$top` is metadata rather than a root and is skipped; it
  /// appears in `top` instead.
  roots : Array[(String, Node)]
  /// Scalars `$top` declared, as key/value text.
  ///
  /// These are version numbers and generation counters, not objects. They are
  /// kept because a caller comparing two archives may care that they differ,
  /// and because dropping them silently would make `$top` look smaller than it
  /// is.
  top : Array[(String, String)]
  /// Number of entries in `$objects`.
  object_count : Int32
}

///|
/// Looks a key up in a dictionary, matching string keys by value.
///
/// This is the common case: almost every key in an archive is a string. It
/// returns `None` for a key that is not present and for a dictionary whose keys
/// are not strings.
pub fn Node::dict_get(self : Node, key : String) -> Node? {
  match self {
    Dict(entries) => {
      for pair in entries {
        match pair.0 {
          Str(k) => if k == key { return Some(pair.1) }
          _ => ()
        }
      }
      None
    }
    _ => None
  }
}

///|
/// The keys of a dictionary that are strings, in stored order.
///
/// A key of any other type is left out, because this returns names and a UUID
/// key is not one.
pub fn Node::dict_keys(self : Node) -> Array[String] {
  match self {
    Dict(entries) => {
      let out : Array[String] = []
      for pair in entries {
        match pair.0 {
          Str(k) => out.push(k)
          _ => ()
        }
      }
      out
    }
    _ => []
  }
}

///|
/// One `$class` entry: the class chain, most specific first.
priv struct ClassInfo {
  /// Index into `$objects` of this entry.
  at : Int32
  /// Class names, most specific first, ending at `NSObject`.
  chain : Array[String]
}

///|
/// Reads a keyed archive from already-parsed plist bytes.
///
/// The entry point a caller wants is `parse_archive`, which takes bytes; this
/// one exists so a caller that already has a `Bplist` does not decode it twice.
pub fn archive_of(bplist : Bplist) -> Archive raise KeyscopeError {
  let top = match bplist.objects[bplist.root.to_int()] {
    Plist::Dict(d) => d
    _ =>
      raise Inconsistent(
        what="archive",
        detail="the root object is not a dictionary",
      )
  }
  let version = match field(top, "$version") {
    Some(Plist::Int(v)) => v
    Some(_) => raise Inconsistent(what="$version", detail="not an integer")
    None => raise Inconsistent(what="archive", detail="$version is missing")
  }
  let archiver = match field(top, "$archiver") {
    Some(Plist::Str(s)) => s
    Some(_) => raise Inconsistent(what="$archiver", detail="not a string")
    None => raise Inconsistent(what="archive", detail="$archiver is missing")
  }
  let objects = match field(top, "$objects") {
    Some(Plist::Array(a)) => a
    Some(_) => raise Inconsistent(what="$objects", detail="not an array")
    None => raise Inconsistent(what="archive", detail="$objects is missing")
  }
  let top_map = match field(top, "$top") {
    Some(Plist::Dict(d)) => d
    None => raise Inconsistent(what="archive", detail="$top is missing")
    Some(_) => raise Inconsistent(what="$top", detail="not a dictionary")
  }
  // `$top` normally holds one entry, conventionally "root", and reading the
  // name rather than assuming it keeps an archive whose author chose another
  // key working.
  //
  // It is not limited to one entry, in either direction.
  //
  // It can hold a scalar beside a reference: an Interface Builder file stores
  // `IB.systemFontUpdateVersion` next to `IB.objectdata`, and the version is a
  // plain integer. Accepting a plain integer as a root index made that file
  // report the *version* as its root key while rendering the object data, so
  // the header and the tree disagreed about what the archive was.
  //
  // It can also hold several references. A `com.apple.networkextension`
  // preferences file puts four there. Those are all roots and all are kept.
  if top_map.length() == 0 {
    raise Inconsistent(what="$top", detail="is empty")
  }
  let root_entries : Array[(String, Int64)] = []
  let scalars : Array[(String, String)] = []
  for pair in top_map {
    match pair.1 {
      Plist::Uid(u) => {
        let at = u.to_int64()
        if at < 0L || at >= objects.length().to_int64() {
          raise BadValue(field="root object index", value=at)
        }
        root_entries.push((pair.0, at))
      }
      Plist::Int(i) => scalars.push((pair.0, i.to_string()))
      Plist::Str(sv) => scalars.push((pair.0, sv))
      Plist::Real(d) => scalars.push((pair.0, d.to_string()))
      Plist::Bool(b) => scalars.push((pair.0, b.to_string()))
      _ =>
        raise Inconsistent(
          what="$top",
          detail="entry \{pair.0} is neither a reference nor a scalar",
        )
    }
  }
  if root_entries.length() == 0 {
    raise Inconsistent(what="$top", detail="names no object to decode")
  }
  // Collect the class table once. Every object that has a `$class` names one,
  // and every class entry lists the chain, so both maps are built up front.
  let classes : Array[ClassInfo] = []
  for i in 0..<objects.length() {
    match objects[i] {
      Plist::Dict(entries) =>
        match field(entries, "$class") {
          Some(Plist::Uid(u)) => {
            // `at` is the index of the `$class` object the entry points at,
            // not the index of the entry doing the pointing: several objects
            // of the same class all name one shared `$class` object.
            let class_at = u.reinterpret_as_int()
            let chain = read_class_chain(objects, class_at.to_int64())
            classes.push(ClassInfo::{ at: class_at, chain, })
          }
          _ => ()
        }
      _ => ()
    }
  }
  let walker = Walker::{ objects, classes, depth_limit: 512, }
  let roots : Array[(String, Node)] = []
  for entry in root_entries {
    roots.push((entry.0, walker.node_at(entry.1, 0)))
  }
  let (first_key, first_root) = roots[0]
  Archive::{
    version,
    archiver,
    root_key: first_key,
    root: first_root,
    roots,
    top: scalars,
    object_count: objects.length(),
  }
}

///|
/// Decodes a whole archive from bytes.
pub fn parse_archive(bytes : Bytes) -> Archive raise KeyscopeError {
  archive_of(parse_bplist(bytes))
}

///|
/// Looks up a key in a dictionary, preserving the last value if it repeats.
fn field(entries : Array[(String, Plist)], key : String) -> Plist? {
  let mut found : Plist? = None
  for pair in entries {
    if pair.0 == key {
      found = Some(pair.1)
    }
  }
  found
}

///|
/// Reads the `$classes` array of a `$class` entry.
fn read_class_chain(
  objects : Array[Plist],
  at : Int64,
) -> Array[String] raise KeyscopeError {
  if at < 0L || at >= objects.length().to_int64() {
    raise BadValue(field="$class reference", value=at)
  }
  match objects[at.to_int()] {
    Plist::Dict(entries) =>
      match field(entries, "$classes") {
        Some(Plist::Array(items)) => {
          let out : Array[String] = []
          for item in items {
            match item {
              Plist::Str(s) => out.push(s)
              _ =>
                raise Inconsistent(
                  what="$classes",
                  detail="an entry is not a string",
                )
            }
          }
          out
        }
        _ => raise Inconsistent(what="$class", detail="has no $classes array")
      }
    _ =>
      raise Inconsistent(
        what="$class reference",
        detail="points at an object that is not a dictionary",
      )
  }
}

///|
/// State for one graph walk.
///
/// The walk is bounded by `depth_limit` rather than by a visited set: an
/// archive may legitimately reference the same object from several places, and
/// remembering every object seen would turn the second reference into a
/// missing value. A reference chain that returns to where it started recurses
/// until the limit instead, which is what the limit is for. Foundation's own
/// writer never produces such a cycle; a hand-edited or corrupt file can.
priv struct Walker {
  objects : Array[Plist]
  classes : Array[ClassInfo]
  depth_limit : Int32
}

///|
/// Walks the object table, turning references into nodes.
fn Walker::node_at(
  self : Walker,
  index : Int64,
  depth : Int32,
) -> Node raise KeyscopeError {
  if depth > self.depth_limit {
    raise LimitExceeded(
      what="archive nesting depth",
      limit=self.depth_limit.to_int64(),
    )
  }
  if index < 0L || index >= self.objects.length().to_int64() {
    raise BadValue(field="object reference", value=index)
  }
  let value = self.objects[index.to_int()]
  // `$objects[0]` is the nil sentinel. It is the string "$null", and a
  // reference to it means "nothing", not "the string $null" - the distinction
  // matters because an archived dictionary value that was nil comes back as
  // this reference, and reporting it as a four-character string would be
  // reporting data the archive does not hold.
  //
  // Only index 0 is treated this way. A "$null" string stored at any other
  // index is a string the archive really contains.
  if index == 0L {
    match value {
      Plist::Str(s) => if s == "$null" { return Node::Null }
      _ => ()
    }
  }
  // A dictionary carrying `$class` is a real object; one without is a plain
  // plist dictionary, which a keyed archive uses for dates and other wrappers.
  match value {
    Plist::Dict(entries) =>
      match field(entries, "$class") {
        Some(Plist::Uid(u)) => self.classed_node(u.to_int64(), entries, depth)
        _ => self.plain_dict(entries, depth)
      }
    Plist::Array(items) => {
      let out : Array[Node] = []
      for item in items {
        out.push(self.value_node(item, depth + 1))
      }
      Node::Array(out)
    }
    _ => scalar_node(value)
  }
}

///|
/// Decodes an object whose `$class` names it.
fn Walker::classed_node(
  self : Walker,
  class_index : Int64,
  entries : Array[(String, Plist)],
  depth : Int32,
) -> Node raise KeyscopeError {
  let chain = self.chain_for(class_index)
  let class_name = if chain.length() > 0 { chain[0] } else { "" }
  if class_name == "__NSCFBoolean" ||
    class_name == "NSNumber" ||
    class_name == "__NSCFNumber" {
    // A number stores its value under NS.number, which is a normal plist
    // integer or real; the boolean flag lives in NS.number too, as 0 or 1.
    let inner = match field(entries, "NS.number") {
      Some(v) => v
      None => Plist::Null
    }
    return if class_name == "__NSCFBoolean" {
      Node::Bool(as_bool(inner))
    } else {
      match inner {
        Plist::Real(d) => Node::Real(d)
        Plist::Int(i) => Node::Int(i)
        Plist::Uint(u) => Node::Uint(u)
        _ => Node::Other(className=class_name)
      }
    }
  }
  if class_name == "NSString" ||
    class_name == "__NSCFString" ||
    class_name == "NSMutableString" {
    return match field(entries, "NS.string") {
      Some(Plist::Str(s)) => Node::Str(s)
      _ => Node::Other(className=class_name)
    }
  }
  if class_name == "NSDate" || class_name == "__NSDate" {
    return match field(entries, "NS.time") {
      Some(Plist::Real(d)) => Node::Date(d)
      Some(Plist::Int(i)) => Node::Date(i.to_double())
      _ => Node::Other(className=class_name)
    }
  }
  if class_name == "NSData" ||
    class_name == "__NSData" ||
    class_name == "NSMutableData" {
    return match field(entries, "NS.data") {
      Some(Plist::Data(b)) => Node::Data(b)
      _ => Node::Other(className=class_name)
    }
  }
  if class_name == "NSNull" {
    return Node::Null
  }
  if class_name == "NSUUID" {
    return match field(entries, "NS.uuidbytes") {
      Some(Plist::Data(b)) =>
        if b.length() != 16 {
          Node::Other(className=class_name)
        } else {
          Node::Uuid(uuid_text(b))
        }
      _ => Node::Other(className=class_name)
    }
  }
  if class_name == "NSURL" {
    // `NS.base` is the URL this one is relative to, or `$null` when it is
    // absolute. The relative part is itself an object, usually a string.
    let base = match field(entries, "NS.base") {
      Some(v) => self.reference_node(v, depth + 1)
      None => Node::Null
    }
    let rel = match field(entries, "NS.relative") {
      Some(v) => self.reference_node(v, depth + 1)
      None => Node::Null
    }
    let text = match rel {
      Node::Str(s) => s
      _ => return Node::Other(className=class_name)
    }
    return match base {
      Null => Node::Url(text)
      Str(b) => Node::Url(join_url(b, text))
      _ => Node::Other(className=class_name)
    }
  }
  if class_name == "NSSet" ||
    class_name == "NSMutableSet" ||
    class_name == "__NSSetI" ||
    class_name == "__NSSetM" {
    // A set shares the `NS.objects` key with an array but has no order. The
    // node type keeps them apart rather than flattening both to `Array`: a
    // caller that renders a set as an ordered list is claiming an order the
    // file does not have.
    let items = match field(entries, "NS.objects") {
      Some(Plist::Array(a)) => a
      _ => []
    }
    let out : Array[Node] = []
    for item in items {
      out.push(self.reference_node(item, depth + 1))
    }
    return Node::Set(out)
  }
  if class_name == "NSArray" ||
    class_name == "NSMutableArray" ||
    class_name == "__NSArrayM" ||
    class_name == "__NSArrayI" ||
    class_name == "NSOrderedSet" ||
    class_name == "NSMutableOrderedSet" {
    // The members are UIDs into `$objects`, under NS.objects.
    let items = match field(entries, "NS.objects") {
      Some(Plist::Array(a)) => a
      _ => []
    }
    let out : Array[Node] = []
    for item in items {
      out.push(self.reference_node(item, depth + 1))
    }
    return Node::Array(out)
  }
  if class_name == "NSDictionary" ||
    class_name == "NSMutableDictionary" ||
    class_name == "__NSDictionaryM" ||
    class_name == "__NSDictionaryI" {
    // Keys and values are two parallel UID arrays.
    let keys = match field(entries, "NS.keys") {
      Some(Plist::Array(a)) => a
      _ => []
    }
    let vals = match field(entries, "NS.objects") {
      Some(Plist::Array(a)) => a
      _ => []
    }
    if keys.length() != vals.length() {
      raise Inconsistent(
        what="NSDictionary",
        detail="\{keys.length()} keys against \{vals.length()} values",
      )
    }
    let out : Array[(Node, Node)] = []
    for i in 0..<keys.length() {
      out.push(
        (
          self.reference_node(keys[i], depth + 1),
          self.reference_node(vals[i], depth + 1),
        ),
      )
    }
    return Node::Dict(out)
  }
  Node::Other(className=class_name)
}

///|
/// Decodes a dictionary that carries no `$class`: a plain value.
fn Walker::plain_dict(
  self : Walker,
  entries : Array[(String, Plist)],
  depth : Int32,
) -> Node raise KeyscopeError {
  let out : Array[(Node, Node)] = []
  for pair in entries {
    out.push((Node::Str(pair.0), self.value_node(pair.1, depth + 1)))
  }
  Node::Dict(out)
}

///|
/// Decodes a plist value that is not an object reference.
fn Walker::value_node(
  self : Walker,
  v : Plist,
  depth : Int32,
) -> Node raise KeyscopeError {
  match v {
    Plist::Bool(b) => Node::Bool(b)
    Plist::Int(i) => Node::Int(i)
    Plist::Uint(u) => Node::Uint(u)
    Plist::Real(d) => Node::Real(d)
    Plist::Date(d) => Node::Date(d)
    Plist::Str(s) => Node::Str(s)
    Plist::Data(b) => Node::Data(b)
    Plist::Null => Node::Null
    Plist::Uid(u) => self.node_at(u.to_int64(), depth)
    Plist::Array(items) => {
      let out : Array[Node] = []
      for item in items {
        out.push(self.value_node(item, depth + 1))
      }
      Node::Array(out)
    }
    Plist::Dict(entries) => self.plain_dict(entries, depth)
  }
}

///|
/// Decodes a member of a collection, which is a UID into `$objects`.
fn Walker::reference_node(
  self : Walker,
  v : Plist,
  depth : Int32,
) -> Node raise KeyscopeError {
  match v {
    Plist::Uid(u) => self.node_at(u.to_int64(), depth)
    _ => self.value_node(v, depth)
  }
}

///|
/// Formats sixteen UUID bytes in the canonical hyphenated form.
///
/// `NSKeyedArchiver` stores `NS.uuidbytes` in the same byte order the canonical
/// text prints, so no field needs reversing. That is worth stating because the
/// common convention elsewhere — a `uuid_t` written by `uuid_generate`, and
/// every little-endian struct dump — is the reverse, and applying that
/// reversal here produces a valid UUID that is simply not the archived one.
fn uuid_text(b : Bytes) -> String {
  let digits : Array[Char] = [
    '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
  ]
  let out = StringBuilder()
  for i in 0..<16 {
    if i == 4 || i == 6 || i == 8 || i == 10 {
      out.write_char('-')
    }
    let v = b.at(i).to_int()
    out.write_char(digits[v >> 4])
    out.write_char(digits[v & 0x0F])
  }
  out.to_string()
}

///|
/// Resolves a relative URL reference against its base.
///
/// This is the one place the decoder does more than copy: a relative reference
/// is meaningless without its base, and the archive stores the two separately.
/// Only the forms Foundation writes are handled — an absolute reference, an
/// absolute path, and a plain relative path — which covers everything an
/// `NSKeyedArchiver` emits for a URL value.
fn join_url(base : String, rel : String) -> String {
  if rel.has_prefix("http://") ||
    rel.has_prefix("https://") ||
    rel.has_prefix("file://") ||
    rel.has_prefix("ftp://") {
    return rel
  }
  // Indices here are byte offsets, so the base is scanned as bytes. Every
  // character that matters for splitting a URL is ASCII, and a UTF-8 multi-byte
  // sequence has no byte below 0x80, so a byte scan cannot land mid-character
  // on one of them.
  let bytes = @utf8.encode(base)
  if rel.has_prefix("/") {
    // Root-relative: keep the base's scheme and authority and drop its path.
    let mut j = -1
    let mut i = 0
    while i < bytes.length() {
      if bytes.at(i).to_int() == 0x2F {
        j = i
        break
      }
      i = i + 1
    }
    if j < 0 {
      // The base carries no scheme, so it is already a path.
      return rel
    }
    let mut k = j
    if k + 2 < bytes.length() &&
      bytes.at(k + 1).to_int() == 0x2F &&
      bytes.at(k + 2).to_int() == 0x2F {
      // Skip the "//" so the authority is kept, then stop at the next slash.
      k = k + 2
      while k < bytes.length() && bytes.at(k).to_int() != 0x2F {
        k = k + 1
      }
    }
    return slice_bytes(bytes, 0, k) + rel
  }
  // A plain relative path: everything up to and including the last slash.
  let mut last = -1
  for i in 0..<bytes.length() {
    if bytes.at(i).to_int() == 0x2F {
      last = i
    }
  }
  if last < 0 {
    return base + "/" + rel
  }
  slice_bytes(bytes, 0, last + 1) + rel
}

///|
/// Copies `[from, to)` of a byte string back out as a string.
fn slice_bytes(b : Bytes, from : Int32, to : Int32) -> String {
  let out = Buffer()
  let mut i = from
  while i < to {
    out.write_byte(b.at(i))
    i = i + 1
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
/// Reads a boolean from the value stored under `NS.number`.
fn as_bool(v : Plist) -> Bool {
  match v {
    Plist::Bool(b) => b
    Plist::Int(i) => i != 0L
    _ => false
  }
}

///|
/// The class chain for a `$class` object index.
fn Walker::chain_for(
  self : Walker,
  class_index : Int64,
) -> Array[String] raise KeyscopeError {
  for info in self.classes {
    if info.at.to_int64() == class_index {
      return info.chain
    }
  }
  // A `$class` that no object claims is a dangling reference.
  raise BadValue(field="$class reference", value=class_index)
}

///|
/// Decodes a scalar plist value into the matching node.
fn scalar_node(v : Plist) -> Node {
  match v {
    Plist::Bool(b) => Node::Bool(b)
    Plist::Int(i) => Node::Int(i)
    Plist::Uint(u) => Node::Uint(u)
    Plist::Real(d) => Node::Real(d)
    Plist::Date(d) => Node::Date(d)
    Plist::Str(s) => Node::Str(s)
    Plist::Data(b) => Node::Data(b)
    Plist::Null => Node::Null
    Plist::Uid(_) => Node::Other(className="$uid")
    Plist::Array(_) => Node::Array([])
    Plist::Dict(_) => Node::Dict([])
  }
}
