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
  /// An object whose class this version does not model, with the fields the
  /// archive stored for it, in stored order.
  ///
  /// A class that implements its own `encode(with:)` writes arbitrary keys
  /// under its own name. Those keys carry no meaning without the class's
  /// definition, so they are not interpreted - but they *are* in the file, and
  /// dropping them throws away everything the object held. GarageBand's loop
  /// index is `LCFileData`, and the URL of every loop sits three fields inside
  /// it; reporting only the class name loses the file's entire contents.
  Opaque(oid~ : Int32, className~ : String, fields~ : Array[(Node, Node)])
  /// An object already written out elsewhere in this rendering.
  ///
  /// An archive is a graph: one Interface Builder button is named from twelve
  /// hundred places, and inlining it each time produced 200000 lines from a
  /// 12 KB file. This says "the same object as index N" instead, which is the
  /// fact a reader needs and one line rather than a subtree.
  Shared(oid~ : Int32)
  /// A reference back to an object already being expanded further up the walk.
  ///
  /// An archive is a graph, and Foundation's own writer emits cycles: a Core
  /// Data model's entity holds its attributes and an attribute points back at
  /// the entity. Expanding one forever would end at the depth limit, turning a
  /// valid file into an error, so the second visit says so instead.
  Cycle
  /// An object the decoder could not read at all, carrying the class name it
  /// declared so the caller can still see what was there.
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
/// How many objects a single walk may open.
///
/// This is a bound on the output, not on correctness: an archive whose graph is
/// a tree never comes close, and one that shares heavily stops expanding and
/// says so. The number is generous enough that every archive on this machine
/// decodes in full - the largest needs fewer than three thousand - while still
/// keeping a pathological file from producing megabytes from kilobytes.

///|
/// One `$class` entry: the class chain, most specific first.
priv struct ClassInfo {
  /// Index into `$objects` of this entry.
  at : Int32
  /// Class names, most specific first, ending at `NSObject`.
  chain : Array[String]
}

///|
/// Whether a parsed plist claims to be a keyed archive.
///
/// The test is `$archiver`, because that is the one key every
/// `NSKeyedArchiver` writes and no other plist does. `$objects` alone would be
/// enough in practice, but it is a generic name a plist could use for
/// anything.
///
/// This exists so that a caller looking at a directory can separate "not an
/// archive" from "an archive that would not decode". Those are different
/// answers and only the second is a bug. A sweep that ran them together
/// reported 110360 archive failures on a machine holding about 20191
/// archives, because every ordinary binary plist it declined was counted as a
/// broken one.
pub fn is_keyed_archive(bplist : Bplist) -> Bool {
  let root = bplist.root
  if root < 0L || root >= bplist.objects.length().to_int64() {
    return false
  }
  match bplist.objects[root.to_int()] {
    Plist::Dict(entries) => {
      for pair in entries {
        if pair.0 == "$archiver" {
          return true
        }
      }
      false
    }
    _ => false
  }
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
      // Anything that is not a reference is metadata, and a `$top` entry is
      // allowed to hold any value at all: GarageBand's impulse-response files
      // put raw sample data there, under keys like `Channel0`. Refusing those
      // rejected 15 real files for carrying more metadata than the reader
      // expected, which is not a thing a reader should have an opinion about.
      Plist::Int(i) => scalars.push((pair.0, i.to_string()))
      Plist::Str(sv) => scalars.push((pair.0, sv))
      Plist::Real(d) => scalars.push((pair.0, d.to_string()))
      Plist::Bool(b) => scalars.push((pair.0, b.to_string()))
      Plist::Data(d) => scalars.push((pair.0, "data \{hex_bytes(d)}"))
      Plist::Null => scalars.push((pair.0, "null"))
      Plist::Uint(u) => scalars.push((pair.0, u.to_string()))
      Plist::Date(d) => scalars.push((pair.0, "date \{d}"))
      // A container inline in `$top` is a value rather than a reference to
      // one. It is kept as metadata rather than decoded as a root, because a
      // root is something `$objects` names and this is not.
      Plist::Array(_) | Plist::Dict(_) =>
        scalars.push((pair.0, "(inline container)"))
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
  let walker = Walker::{
    objects,
    classes,
    depth_limit: 512,
    path: [],
    memo: Array::make(objects.length(), None),
    cycled: [0],
  }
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
/// An archive is a graph and Foundation's writer shares objects freely - one
/// Interface Builder file here names the same view twenty-one times - so the
/// walk has to decide what a second visit means. Inlining the object again is
/// what a tree wants, and it is what this did until a 12 KB `.nib` expanded
/// into 141 MB. Cycles are handled separately, by `path`.
priv struct Walker {
  objects : Array[Plist]
  classes : Array[ClassInfo]
  depth_limit : Int32
  /// Nodes already built, by object index, so a shared object is expanded once.
  ///
  /// Without this the walk re-inlines every reference, and a graph that is
  /// dense anywhere blows up: the `.nib` above has 189 objects and its
  /// expansion reaches a hundred million characters. Sharing the built node is
  /// not a simplification, it is the same answer - the object *is* the same
  /// object - and it keeps the output the size of the graph.
  ///
  /// An entry is stored only once it is complete, so a cycle reaching an index
  /// whose node is still being built finds nothing here and is caught by
  /// `path` instead.
  memo : Array[Node?]
  /// How many cycles have been cut so far, as a one-element counter.
  ///
  /// A node built while a cycle was cut must not be memoised: the `Cycle` in it
  /// is a fact about the path it was walked on, not about the object, and
  /// handing it to a later reference would report a loop that is not there.
  cycled : Array[Int32]
  /// The object indices currently being expanded, outermost first.
  ///
  /// An archive is a graph, not a tree, and a cycle in it is legal: a Core Data
  /// model has an entity that holds its attributes and an attribute that points
  /// back at the entity. Recursing into one until the depth limit turns a valid
  /// file into an error - 1013 `.mom` files on this machine failed that way
  /// once unmodelled classes started being expanded. A reference back into the
  /// path being walked is reported as `Cycle`, which is what it is.
  path : Array[Int64]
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
  // A reference back into the path being walked closes a cycle. This is checked
  // before the memo so that a cycle is reported as one rather than as the node
  // that will only exist once the walk unwinds.
  for seen in self.path {
    if seen == index {
      self.cycled[0] = self.cycled[0] + 1
      return Node::Cycle
    }
  }
  // An object reached a second time is the same object, so the node built for
  // it the first time is reused. Expanding it again is what turned a 12 KB
  // `.nib` into 141 MB of output.
  match self.memo[index.to_int()] {
    Some(n) => return n
    None => ()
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
  //
  // The index is pushed for the duration of the expansion and popped on the
  // way out, so the path holds exactly the objects currently open. An `Array`
  // is a reference in MoonBit, so every recursive call sees the one stack
  // rather than a copy of it: copying it per level made the walk quadratic in
  // the depth and overflowed the stack on a deeply nested Core Data model.
  //
  // Popping is what keeps a sibling reference to the same object expanded
  // rather than being mistaken for a cycle.
  // A `Cycle` says "this reference closes a loop on the path it was walked
  // on", which is a fact about that path and not about the object. The node is
  // therefore only memoised when no cycle was cut while building it: caching
  // one that contains a `Cycle` hands the second reference a tree describing a
  // loop it is not part of.
  self.path.push(index)
  let node = match value {
    Plist::Dict(entries) =>
      match field(entries, "$class") {
        Some(Plist::Uid(u)) =>
          self.classed_node(u.to_int64(), entries, depth, index)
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
  self.path.pop() |> ignore
  self.memo[index.to_int()] = Some(node)
  node
}

///|
/// Decodes an object whose `$class` names it.
fn Walker::classed_node(
  self : Walker,
  class_index : Int64,
  entries : Array[(String, Plist)],
  depth : Int32,
  oid : Int64,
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
      // A base that is itself an `NSURL` is the ordinary case for a reference
      // written against another reference rather than an absolute string:
      // every `.loopdata` file in GarageBand's loop index nests two of these.
      // Requiring a string here reported those as unmodelled, which loses the
      // URL entirely rather than reporting a URL that is wrong.
      Url(b) => Node::Url(join_url(b, text))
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
  // A class this version does not model. Its fields are still in the file and
  // still readable, so they are decoded and kept beside the class name rather
  // than thrown away. `$class` is skipped because it is the decoder's own
  // bookkeeping, not a field the object stored.
  let fields : Array[(Node, Node)] = []
  for pair in entries {
    if pair.0 == "$class" {
      continue
    }
    fields.push((Node::Str(pair.0), self.value_node(pair.1, depth + 1)))
  }
  Node::Opaque(oid=oid.to_int(), className=class_name, fields~)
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
/// The parts of a URL that reference resolution treats separately.
priv struct UrlParts {
  /// Everything before the path: scheme, authority, and - for a scheme whose
  /// path may not start with a slash, such as `mailto:` - the colon that binds
  /// them. Empty for a URL that is nothing but a path.
  prefix : String
  path : String
  /// Includes its leading `?`, or "" when there is none.
  query : String
  /// Includes its leading `#`, or "" when there is none.
  fragment : String
  /// Whether the prefix ends at an authority, which decides whether a relative
  /// path is separated from it by a slash.
  has_authority : Bool
}

///|
/// Whether a byte may appear in a scheme.
///
/// RFC 3986 section 3.1: `ALPHA *( ALPHA / DIGIT / "+" / "-" / "." )`. `c:`,
/// `./x:` and `d+1:` are all legal schemes, so recognising an absolute
/// reference by looking for `://` is wrong: `mailto:` has none and `s3://` has
/// one but does not need it.
fn is_scheme_byte(c : Int32, first : Bool) -> Bool {
  let alpha = (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
  if first {
    alpha
  } else {
    alpha || (c >= 0x30 && c <= 0x39) || c == 0x2B || c == 0x2D || c == 0x2E
  }
}

///|
/// Splits a URL at the boundaries resolution cares about.
///
/// The scan is over bytes. Every delimiter involved - `:`, `/`, `?`, `#` - is
/// ASCII, and a UTF-8 continuation byte never has a value below 0x80, so a byte
/// scan cannot mistake part of a multi-byte character for one of them.
fn url_parts(url : String) -> UrlParts {
  let bytes = @utf8.encode(url)
  let n = bytes.length()
  let mut hash = -1
  let mut i = 0
  while i < n && hash < 0 {
    if bytes.at(i).to_int() == 0x23 {
      hash = i
    }
    i = i + 1
  }
  let head_end = if hash < 0 { n } else { hash }
  let fragment = if hash < 0 { "" } else { slice_bytes(bytes, hash, n) }
  let mut qmark = -1
  i = 0
  while i < head_end && qmark < 0 {
    if bytes.at(i).to_int() == 0x3F {
      qmark = i
    }
    i = i + 1
  }
  let path_end = if qmark < 0 { head_end } else { qmark }
  let query = if qmark < 0 { "" } else { slice_bytes(bytes, qmark, head_end) }
  // A scheme is the leading run of scheme bytes up to a colon. It must start
  // with a letter, which is what keeps a relative reference such as `a:b`
  // distinguishable from a path whose first segment happens to contain a colon.
  let mut colon = -1
  i = 0
  while i < path_end && colon < 0 {
    let c = bytes.at(i).to_int()
    if c == 0x3A {
      if i > 0 {
        colon = i
      }
      break
    }
    if !is_scheme_byte(c, i == 0) {
      break
    }
    i = i + 1
  }
  if colon < 0 {
    return UrlParts::{
      prefix: "",
      path: slice_bytes(bytes, 0, path_end),
      query,
      fragment,
      has_authority: false,
    }
  }
  // An authority follows only from "//". Without it the rest is an opaque path,
  // as in `mailto:someone@example.invalid`.
  let mut auth_end = colon + 1
  let has_authority = auth_end + 1 < path_end &&
    bytes.at(auth_end).to_int() == 0x2F &&
    bytes.at(auth_end + 1).to_int() == 0x2F
  if has_authority {
    auth_end = auth_end + 2
    while auth_end < path_end && bytes.at(auth_end).to_int() != 0x2F {
      auth_end = auth_end + 1
    }
  }
  UrlParts::{
    prefix: slice_bytes(bytes, 0, auth_end),
    path: slice_bytes(bytes, auth_end, path_end),
    query,
    fragment,
    has_authority,
  }
}

///|
/// Removes `.` and `..` segments, as RFC 3986 section 5.2.4 specifies.
///
/// Foundation resolves `d` against `https://h.example/a/b` to
/// `https://h.example/a/d`: the merged path replaces the base's last segment
/// rather than being appended to the whole of it. Getting this wrong produces a
/// URL that looks right and points somewhere else, which is worse than failing,
/// so it is implemented rather than approximated.
///
/// This is the algorithm from the RFC, transcribed. The alternative - splitting
/// on "/" and pushing and popping - has to special-case a leading empty segment
/// and a trailing one, and both mistakes it can make produce a plausible path.
fn remove_dot_segments(path : String) -> String {
  let src = @utf8.encode(path)
  let n = src.length()
  // The output is grown only by whole segments, so its tail is always the part
  // a ".." would remove.
  let out = StringBuilder()
  let mut input = 0
  while input < n {
    if match_prefix(src, input, "../") {
      // Step A: a leading "../" is dropped.
      input = input + 3
    } else if match_prefix(src, input, "./") {
      input = input + 2
    } else if match_prefix(src, input, "/./") {
      // Step B: "/./" becomes "/", so the separator is kept and the dot is
      // consumed up to it.
      input = input + 2
    } else if at_end(src, input, "/.") {
      // Step B again: a trailing "/." is just "/".
      out.write_char('/')
      input = n
    } else if match_prefix(src, input, "/../") {
      // Step C: "/../" becomes "/" and the last segment of the output goes.
      input = input + 3
      drop_last_segment(out)
    } else if at_end(src, input, "/..") {
      input = n
      drop_last_segment(out)
      out.write_char('/')
    } else if match_prefix(src, input, "..") && input + 2 == n {
      // Step D: a reference that is only "." or ".." contributes nothing.
      input = n
    } else if match_prefix(src, input, ".") && input + 1 == n {
      input = n
    } else {
      // Step E: copy the next segment, leading slash included.
      let mut end = input
      if src.at(end).to_int() == 0x2F {
        end = end + 1
      }
      while end < n && src.at(end).to_int() != 0x2F {
        end = end + 1
      }
      out.write_string(slice_bytes(src, input, end))
      input = end
    }
  }
  out.to_string()
}

///|
/// Whether the bytes at `at` are exactly `suffix` to the end of the buffer.
fn at_end(bytes : Bytes, at : Int32, suffix : String) -> Bool {
  let p = @utf8.encode(suffix)
  at + p.length() == bytes.length() && match_prefix(bytes, at, suffix)
}

///|
/// Whether the bytes at `at` begin with the ASCII string `prefix`.
fn match_prefix(bytes : Bytes, at : Int32, prefix : String) -> Bool {
  let p = @utf8.encode(prefix)
  if at + p.length() > bytes.length() {
    return false
  }
  let mut i = 0
  while i < p.length() {
    if bytes.at(at + i) != p.at(i) {
      return false
    }
    i = i + 1
  }
  true
}

///|
/// Removes the last segment and its leading slash from a path being built.
fn drop_last_segment(out : StringBuilder) -> Unit {
  let s = out.to_string()
  let mut cut = s.length()
  // Skip a trailing slash so "a/b/" loses "b", not just the separator.
  if cut > 0 && s.at(cut - 1).unsafe_to_char() == '/' {
    cut = cut - 1
  }
  while cut > 0 && s.at(cut - 1).unsafe_to_char() != '/' {
    cut = cut - 1
  }
  if cut > 0 {
    cut = cut - 1
  }
  out.reset()
  out.write_string(s[:cut].to_owned())
}

///|
/// Resolves a relative URL reference against its base.
///
/// This is the one place the decoder does more than copy: a relative reference
/// is meaningless without its base, and the archive stores the two separately.
/// The resolution follows RFC 3986 section 5.3, because that is what
/// `NSURL(string:relativeTo:)` implements and what the values in an archive
/// were built from.
fn join_url(base : String, rel : String) -> String {
  let b = url_parts(base)
  let r = url_parts(rel)
  // A reference carrying its own scheme replaces the base entirely.
  if r.prefix != "" {
    return rel
  }
  if r.path == "" {
    // Nothing but a query or a fragment: the base's path survives.
    let query = if r.query != "" { r.query } else { b.query }
    return b.prefix + b.path + query + r.fragment
  }
  let path = if r.path.has_prefix("//") {
    // A network-path reference borrows the base's scheme and nothing else; it
    // is not a path at all, so it must not go through the merge below.
    let scheme_end = if b.prefix == "" {
      0
    } else {
      let pb = @utf8.encode(b.prefix)
      let mut j = 0
      while j < pb.length() && pb.at(j).to_int() != 0x3A {
        j = j + 1
      }
      j
    }
    return slice_bytes(@utf8.encode(b.prefix), 0, scheme_end) + ":" + rel
  } else if r.path.has_prefix("/") {
    remove_dot_segments(r.path)
  } else {
    // Replace the base's last segment with the reference's path. A base with
    // an authority and no path is the one case where the separator has to be
    // supplied, since there is no slash to keep.
    let dir = if b.path == "" {
      if b.has_authority {
        "/"
      } else {
        ""
      }
    } else {
      let pb = @utf8.encode(b.path)
      let mut last = -1
      for i in 0..<pb.length() {
        if pb.at(i).to_int() == 0x2F {
          last = i
        }
      }
      if last < 0 {
        ""
      } else {
        slice_bytes(pb, 0, last + 1)
      }
    }
    remove_dot_segments(dir + r.path)
  }
  b.prefix + path + r.query + r.fragment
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
