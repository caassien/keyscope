// Prints what Foundation decodes, for every archive in a directory.
//
// This is the oracle. `expected.txt` is its output, and the differential tests
// compare the library against it line for line. Anything the library reports
// that this does not, or the other way round, is a disagreement worth
// explaining.
//
// The output is deliberately a flat, stable text format rather than Swift's
// own `description`: NSDictionary's description is in hash order, so it would
// differ between runs and could not be committed.

import Foundation

let dir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let fm = FileManager.default
let names = try! fm.contentsOfDirectory(atPath: dir.path)
    .filter { $0.hasSuffix(".plist") }
    .sorted()

func hex(_ d: Data) -> String {
    d.map { String(format: "%02x", $0) }.joined()
}

func describe(_ v: Any, _ ind: String, _ out: inout [String]) {
    if let d = v as? [AnyHashable: Any] {
        out.append("\(ind)dict")
        // Sorted by the key's description so the order comes from the data
        // rather than from the hash table.
        for k in d.keys.map({ "\($0)" }).sorted() {
            back: do {
                for (kk, vv) in d where "\(kk)" == k {
                    out.append("\(ind)  key \(k)")
                    describe(vv, ind + "    ", &out)
                    break back
                }
            }
        }
        out.append("\(ind)end")
    } else if let a = v as? [Any] {
        out.append("\(ind)array \(a.count)")
        for x in a { describe(x, ind + "  ", &out) }
        out.append("\(ind)end")
    } else if let s = v as? String {
        out.append("\(ind)str \(s)")
    } else if let dt = v as? Data {
        out.append("\(ind)data \(hex(dt))")
    } else if let dt = v as? Date {
        out.append("\(ind)date \(dt.timeIntervalSinceReferenceDate)")
    } else if let u = v as? URL {
        out.append("\(ind)url \(u.absoluteString)")
    } else if let u = v as? UUID {
        out.append("\(ind)uuid \(u.uuidString.lowercased())")
    } else if let s = v as? Set<AnyHashable> {
        out.append("\(ind)set \(s.count)")
        // Sorted so the order comes from the data, not from the hash table.
        for x in s.map({ "\($0)" }).sorted() {
            var sub: [String] = []
            describe(x, "", &sub)
            out.append("\(ind)  element \(sub.joined(separator: " "))")
        }
        out.append("\(ind)end")
    } else if v is NSNull {
        out.append("\(ind)null")
    } else if let n = v as? NSNumber {
        // `as? Int` and `as? Bool` both succeed on an NSNumber, and a boolean
        // bridges to Int as 1, so the order of these tests decides the answer.
        // The CF type is what actually distinguishes them in the file.
        let t = String(describing: type(of: n))
        if t.contains("Boolean") {
            out.append("\(ind)bool \(n.boolValue ? "true" : "false")")
        } else if CFNumberIsFloatType(n) {
            out.append("\(ind)real \(n.doubleValue)")
        } else {
            out.append("\(ind)int \(n.int64Value)")
        }
    } else {
        out.append("\(ind)other \(type(of: v))")
    }
}

for name in names {
    let data = try! Data(contentsOf: dir.appendingPathComponent(name))
    // `plain.plist` is a binary plist that is not an archive, and it is here on
    // purpose: the sweep has to tell "not an archive" from "would not decode".
    // Unarchiving it returns nil, and an oracle that crashed on it would make
    // the fixture unusable for the one thing it exists to test.
    guard let obj = try? NSKeyedUnarchiver.unarchiveTopLevelObjectWithData(data) else {
        print("== \(name)")
        print("not an archive")
        continue
    }
    print("== \(name)")
    var out: [String] = []
    describe(obj, "", &out)
    for line in out { print(line) }
}