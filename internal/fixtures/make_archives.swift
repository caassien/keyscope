// Builds every archive fixture in this directory.
//
// Run through `make_fixtures.sh`, which compiles and executes this. Each
// archive is written by Foundation's own `NSKeyedArchiver`, so the fixtures
// are ground truth by construction: the library under test is being asked to
// read exactly what Apple's writer produced, not what we think it produces.
//
// Two things here are deliberate and easy to undo by accident:
//
//   * Every dictionary is an `NSMutableDictionary` and every collection is
//     built in a fixed order. A `Dictionary` literal iterates in hash order,
//     which differs between runs, so `$objects` would come out permuted and
//     the committed bytes would not be reproducible.
//
//   * Nothing captures a path, a date, or the host name. An archive that
//     embedded any of those would differ per machine and per day.

import Foundation

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."

func write(_ name: String, _ root: Any) {
    let data = NSKeyedArchiver.archivedData(withRootObject: root)
    let url = URL(fileURLWithPath: outDir).appendingPathComponent(name)
    try! data.write(to: url)
    print("\(name)\t\(data.count) bytes")
}

// A mixed bag: strings, integers, a real, a boolean, nested dictionary, array
// and opaque data. This is the fixture a reader looks at first.
do {
    let d = NSMutableDictionary()
    d["name"] = "keyscope"
    d["count"] = 42
    d["flag"] = NSNumber(value: true)
    d["ratio"] = 1.5
    let nested = NSMutableDictionary()
    nested["a"] = 1
    nested["b"] = "two"
    d["nested"] = nested
    d["list"] = NSArray(array: [1, 2, 3])
    d["data"] = Data([0xDE, 0xAD, 0xBE, 0xEF])
    write("sample.plist", d)
}

// Strings chosen around the length at which the tag nibble runs out. A count
// that fits in the nibble is stored in the tag; fifteen and above is stored as
// a separate integer object past the tag. Both are here, plus the empty
// string, a non-BMP scalar that needs a surrogate pair, and a string whose
// length in UTF-16 units differs from its length in UTF-8 bytes.
do {
    let a = NSMutableArray()
    a.add("")
    a.add("a")
    a.add(String(repeating: "x", count: 14))
    a.add(String(repeating: "y", count: 15))
    a.add(String(repeating: "z", count: 16))
    a.add(String(repeating: "w", count: 300))
    a.add("café")
    a.add("日本語テキスト")
    a.add("🎛️🔬")
    a.add("ascii then 🎛️ then ascii")
    write("strings.plist", a)
}

// Integers spanning every stored width the format allows, so sign extension is
// exercised at each one, plus the two ends of Int64.
do {
    let a = NSMutableArray()
    for v: Int64 in [0, 1, -1, 127, -128, 255, 256, -256, 65535, -65536,
                     4294967295, -4294967296, Int64.max, Int64.min] {
        a.add(NSNumber(value: v))
    }
    for v in [1.5, -2.25, 0.25, -0.0, 100.0] {
        a.add(NSNumber(value: v))
    }
    a.add(NSNumber(value: Float(1.5)))
    a.add(NSNumber(value: false))
    a.add(NSNumber(value: true))
    write("numbers.plist", a)
}

// Collection shape: empty containers, containers inside containers, and the
// same object referenced from two places. The last one is why resolution has
// to follow references rather than inline objects: one entry in `$objects` is
// reached by two UIDs.
do {
    let shared = NSMutableArray()
    shared.add("shared")
    let inner = NSMutableDictionary()
    inner["x"] = 1
    inner["y"] = NSArray(array: [])
    let outer = NSMutableDictionary()
    outer["emptyArray"] = NSArray(array: [])
    outer["emptyDict"] = NSDictionary()
    outer["first"] = shared
    outer["second"] = shared
    outer["deep"] = NSArray(array: [NSArray(array: [NSArray(array: [inner])])])
    write("collections.plist", outer)
}

// The Foundation value classes the decoder models beyond the basics. Each one
// stores its payload under a different key, so getting any of them wrong shows
// up as a wrong value rather than a parse failure.
do {
    let d = NSMutableDictionary()
    d["date"] = Date(timeIntervalSinceReferenceDate: 0)
    d["later"] = Date(timeIntervalSinceReferenceDate: 7200.5)
    d["null"] = NSNull()
    d["empty"] = Data()
    d["uuid"] = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
    d["url"] = URL(string: "https://example.invalid/a?b=c")!
    d["set"] = NSSet(array: ["only"])
    write("classes.plist", d)
}

// A top-level array and a top-level string rather than a dictionary, since the
// root of an archive need not be a container.
do {
    write("root_array.plist", NSArray(array: [1, "two", NSNumber(value: 3.5)]))
}
do {
    write("root_string.plist", NSString(string: "just a string"))
}

// URLs written as references against another URL rather than as one absolute
// string. This is the shape GarageBand's loop index uses for every entry: the
// `NS.base` of the outer URL is an `NSURL` object, not a string. A reader that
// insists on a string base reports the whole URL as an unmodelled class and
// loses the value.
//
// The pairs are chosen so that resolution has to do real work: replace the
// base's last segment, keep a trailing slash, climb out with "..", and stay
// inside the authority when the path is root-relative.
do {
    let pairs: [(String, String)] = [
        ("file:///base/dir/", "leaf.caf"),
        ("file:///base/dir/leaf", "sibling.caf"),
        ("file:///base/dir/", "../up.caf"),
        ("https://h.example/a/b/", "c/d"),
        ("https://h.example/a/b", "/root/x"),
        ("https://h.example/a/b?x=1", "d?y=2"),
    ]
    // The relative NSURL itself is encoded, not its resolution: an archived
    // absolute URL has a null base and a fully resolved relative part, which is
    // the shape the other fixtures already cover.
    let a = NSMutableArray()
    for (base, rel) in pairs {
        let b = URL(string: base)!
        a.add(NSURL(string: rel, relativeTo: b)!)
    }
    let arch = NSKeyedArchiver()
    arch.requiresSecureCoding = false
    arch.encode(a, forKey: "root")
    try! arch.encodedData.write(to: URL(fileURLWithPath: outDir)
        .appendingPathComponent("urls.plist"))
    print("urls.plist\t\(arch.encodedData.count) bytes")
}
// A binary plist that is not a keyed archive.
//
// `PropertyListSerialization` writes the same `bplist00` container without any
// of `$version`, `$archiver`, `$top` or `$objects`. The sweep has to tell the
// two apart: a file it declines is one thing, and an archive that would not
// decode is another. Without a sample of the first kind, a sweep that counted
// every declined plist as a broken archive would look correct.
// It also carries a `$objects` key holding a plain array, because that is the
// near miss: a check keyed on `$objects` rather than on `$archiver` would call
// this file an archive. A sample without that key cannot tell the two checks
// apart, and a test that cannot fail is not a test.
do {
    let d = NSMutableDictionary()
    d["name"] = "keyscope"
    d["list"] = NSArray(array: [1, 2, 3])
    d["$objects"] = NSArray(array: ["not", "a", "keyed", "archive"])
    let data = try! PropertyListSerialization.data(
        fromPropertyList: d, format: .binary, options: 0)
    let url = URL(fileURLWithPath: outDir).appendingPathComponent("plain.plist")
    try! data.write(to: url)
    print("plain.plist\t\(data.count) bytes")
}
