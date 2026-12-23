// Scope file test (docs/design/connectors.md, 3.17). Plain swiftc; prints "ok" / "FAIL" rows.
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
var failed = 0
func check(_ name: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
    if cond { print("ok    \(name)") } else { failed += 1; print("FAIL  \(name) \(detail())") }
}
func text(_ d: Data) -> String { String(decoding: d, as: UTF8.self) }

let home = CommandLine.arguments[1]
let ch = "C024BE7LR"
let usr = "U012AB3CD"

// S1 golden bytes
let a = SlackScope(isOn: true, channels: [ch], people: [usr])
check("S1 golden bytes", text(a.encode()) == "{\"v\":1,\"on\":true,\"channels\":[\"C024BE7LR\"],\"people\":[\"U012AB3CD\"]}\n", text(a.encode()))
check("S1b off and empty", text(SlackScope(isOn: false, channels: [], people: []).encode()) == "{\"v\":1,\"on\":false,\"channels\":[],\"people\":[]}\n")

// S2 sorted, unique, trimmed, invalid left out
let b = SlackScope(isOn: true, channels: ["C0ZZZZZZZ", " C0AAAAAAA ", "C0ZZZZZZZ", "#general", "U012AB3CD", "c0aaaaaaa"], people: ["W0BBBBBBB", "U0AAAAAAA", "U0AAAAAAA", "C024BE7LR"])
check("S2 sorted unique clean", text(b.encode()) == "{\"v\":1,\"on\":true,\"channels\":[\"C0AAAAAAA\",\"C0ZZZZZZZ\"],\"people\":[\"U0AAAAAAA\",\"W0BBBBBBB\"]}\n", text(b.encode()))

// S3 cap and size
let many = (0..<60).map { String(format: "C%014d", $0) }
let big = SlackScope(isOn: true, channels: many, people: many.map { "U" + $0.dropFirst() })
let bigData = big.encode()
let back = SlackScope.decode(bigData)
check("S3 51st item cut", back?.channels.count == 50 && back?.people.count == 50 && back?.channels.last == String(format: "C%014d", 49))
check("S3b widest file is under the byte cap", bigData.count <= SlackScope.maxBytes, "\(bigData.count)")

// S4 IDs
check("S4 channel kinds", ["C024BE7LR", "G024BE7LR", "D024BE7LR", "C0123456789ABCD"].allSatisfy { SlackScope.parseID($0, kind: .channel) == $0 })
check("S4 person kinds", ["U012AB3CD", "W012AB3CD"].allSatisfy { SlackScope.parseID($0, kind: .person) == $0 })
check("S4 bad", ["", "C", "C0123456", "C0123456789ABCDE", "c024be7lr", "C024-BE7LR", "#general", "U012AB3CD", "C024BE7LR\n x"].allSatisfy { SlackScope.parseID($0, kind: .channel) == nil })
check("S4 person is not a channel", SlackScope.parseID("C024BE7LR", kind: .person) == nil && SlackScope.parseID("U012AB3CD", kind: .channel) == nil)
check("S4 trimmed", SlackScope.parseID(" C024BE7LR\n", kind: .channel) == "C024BE7LR")

// S5 decode strict
func d(_ s: String) -> SlackScope? { SlackScope.decode(Data(s.utf8)) }
let ok = "{\"v\":1,\"on\":true,\"channels\":[\"C024BE7LR\"],\"people\":[\"U012AB3CD\"]}"
check("S5 decode good", d(ok) == a && d(ok + "\n") == a)
let bad: [(String, String)] = [
    ("extra key", "{\"v\":1,\"on\":true,\"channels\":[],\"people\":[],\"x\":1}"),
    ("missing key", "{\"v\":1,\"on\":true,\"channels\":[]}"),
    ("v 2", "{\"v\":2,\"on\":true,\"channels\":[],\"people\":[]}"),
    ("v true", "{\"v\":true,\"on\":true,\"channels\":[],\"people\":[]}"),
    ("on 1", "{\"v\":1,\"on\":1,\"channels\":[],\"people\":[]}"),
    ("on string", "{\"v\":1,\"on\":\"true\",\"channels\":[],\"people\":[]}"),
    ("channels not array", "{\"v\":1,\"on\":true,\"channels\":\"C024BE7LR\",\"people\":[]}"),
    ("number item", "{\"v\":1,\"on\":true,\"channels\":[1],\"people\":[]}"),
    ("bad id", "{\"v\":1,\"on\":true,\"channels\":[\"general\"],\"people\":[]}"),
    ("DM id in channels", "{\"v\":1,\"on\":true,\"channels\":[\"D024BE7LR\"],\"people\":[]}"),
    ("person in channels", "{\"v\":1,\"on\":true,\"channels\":[\"U012AB3CD\"],\"people\":[]}"),
    ("unsorted", "{\"v\":1,\"on\":true,\"channels\":[\"C0ZZZZZZZ\",\"C0AAAAAAA\"],\"people\":[]}"),
    ("duplicate", "{\"v\":1,\"on\":true,\"channels\":[\"C0AAAAAAA\",\"C0AAAAAAA\"],\"people\":[]}"),
    ("array", "[]"),
    ("not json", "nope"),
    ("untrimmed id", "{\"v\":1,\"on\":true,\"channels\":[\" C024BE7LR\"],\"people\":[]}"),
]
for (name, s) in bad { check("S5 rejects \(name)", d(s) == nil) }
check("S5b encode leaves a DM ID out", String(decoding: SlackScope(isOn: true, channels: ["D024BE7LR", "C024BE7LR"], people: []).encode(), as: UTF8.self) == "{\"v\":1,\"on\":true,\"channels\":[\"C024BE7LR\"],\"people\":[]}\n")
let fiftyOne = (0..<51).map { "\"" + String(format: "C%014d", $0) + "\"" }.joined(separator: ",")
check("S5 rejects 51 items", d("{\"v\":1,\"on\":true,\"channels\":[\(fiftyOne)],\"people\":[]}") == nil)
check("S5 rejects oversize", SlackScope.decode(Data((ok + String(repeating: " ", count: 2100)).utf8)) == nil)
check("S5 accepts exactly the cap", SlackScope.decode(Data((ok + String(repeating: " ", count: SlackScope.maxBytes - ok.utf8.count)).utf8)) == a)

// S6 round trip
for s in [a, b, big, SlackScope(isOn: false, channels: [], people: []), SlackScope(isOn: true, channels: [], people: [])] {
    let r = SlackScope.decode(s.encode())
    check("S6 round trip", r != nil && r!.encode() == s.encode())
}

// S7 writer: 0600, canonical bytes, no leftover temp, replaces atomically
check("S7 writes", writeScope(a, home: home))
let path = home + "/scope.json"
let mode = ((try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]) as? NSNumber)?.intValue
check("S7 mode 0600", mode == 0o600, "\(String(describing: mode))")
check("S7 bytes", (try? Data(contentsOf: URL(fileURLWithPath: path))) == a.encode())
check("S7 no temp file", !FileManager.default.fileExists(atPath: path + ".tmp"))
check("S7 rewrite", writeScope(b, home: home) && (try? Data(contentsOf: URL(fileURLWithPath: path))) == b.encode())
check("S7 unwritable home", !writeScope(a, home: home + "/missing"))

// S8 dms:false golden bytes (the key sits right after "on"; true writes the same bytes as before)
let noDMs = SlackScope(isOn: true, dms: false, channels: [ch], people: [usr])
check("S8 dms false golden bytes", text(noDMs.encode()) == "{\"v\":1,\"on\":true,\"dms\":false,\"channels\":[\"C024BE7LR\"],\"people\":[\"U012AB3CD\"]}\n", text(noDMs.encode()))
check("S8b dms true writes no key", text(SlackScope(isOn: true, dms: true, channels: [ch], people: [usr]).encode()) == text(a.encode()))

// S9 decode of the optional dms key
let withDMs = "{\"v\":1,\"on\":true,\"dms\":true,\"channels\":[\"C024BE7LR\"],\"people\":[\"U012AB3CD\"]}"
let withoutDMs = "{\"v\":1,\"on\":true,\"dms\":false,\"channels\":[\"C024BE7LR\"],\"people\":[\"U012AB3CD\"]}"
check("S9 4 keys means dms true", d(ok)?.dms == true)
check("S9 dms true accepted", d(withDMs)?.dms == true)
check("S9 dms false accepted", d(withoutDMs) == noDMs && d(withoutDMs)?.dms == false)
check("S9 rejects dms string", d("{\"v\":1,\"on\":true,\"dms\":\"no\",\"channels\":[],\"people\":[]}") == nil)
check("S9 rejects dms 1", d("{\"v\":1,\"on\":true,\"dms\":1,\"channels\":[],\"people\":[]}") == nil)
check("S9 rejects unknown key beside dms", d("{\"v\":1,\"on\":true,\"dms\":false,\"x\":1,\"channels\":[],\"people\":[]}") == nil)
check("S9 rejects unknown key without dms", d("{\"v\":1,\"on\":true,\"x\":false,\"channels\":[],\"people\":[]}") == nil)
check("S9 round trip with dms false", d(withoutDMs)?.encode() == noDMs.encode())

// S10 worst case: 50 channels and 50 people of the longest IDs with dms:false fit the byte cap, and the write is 0600
let longChannels = (0..<50).map { String(format: "C%014d", $0) }
let longPeople = (0..<50).map { String(format: "U%014d", $0) }
let worst = SlackScope(isOn: true, dms: false, channels: longChannels, people: longPeople).encode()
check("S10 worst case under 2048 bytes", worst.count <= SlackScope.maxBytes && SlackScope.decode(worst)?.channels.count == 50, "\(worst.count)")
let tmpHome = home + "/s10"
try? FileManager.default.createDirectory(atPath: tmpHome, withIntermediateDirectories: true)
check("S10 writeScope with dms false", writeScope(noDMs, home: tmpHome))
let mode10 = ((try? FileManager.default.attributesOfItem(atPath: scopePath(home: tmpHome))[.posixPermissions]) as? NSNumber)?.intValue
check("S10 mode 0600", mode10 == 0o600, "\(String(describing: mode10))")
check("S10 readScope reads it back", readScope(home: tmpHome) == noDMs)

exit(failed == 0 ? 0 : 1)
