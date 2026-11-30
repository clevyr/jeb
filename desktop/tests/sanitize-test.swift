// Checks Sanitize.accept, the grants, SeqState and ConnectorSnapshot, and the ConnectorWire encoders
// (desktop/src/ConnectorWire.swift and Sanitize.swift). Compiled with those two files alone by run-sanitize-test.sh.
//
// The accept table is the seam: each row hands Sanitize.accept a raw line, a grants preset and a state
// preset, and observes the returned value (and the reply bytes the host would write back). Every row
// carries its own expected outcome, written from docs/design/connectors.md 3.4, 3.5 and 3.8 and the chunk 1
// plan, not read back from the code. The rows and every encoder output are also written to argv[1] in the
// golden format, which run-sanitize-test.sh diffs against sanitize-golden.txt.

import Foundation

var failures = 0
func check(_ name: String, _ got: String?, _ want: String?) {
    if got == want { print("ok    \(name)") } else { print("FAIL  \(name): got \(got ?? "nil"), want \(want ?? "nil")"); failures += 1 }
}
func yes(_ name: String, _ condition: Bool) { check(name, condition ? "yes" : "no", "yes") }

// MARK: - presets

let slackEmits = ["connector.status@1", "slack.presence@1", "slack.inbox@1", "slack.post.result@1"]
let slackAccepts = ["jeb.ack@1", "jeb.post@1"]
let declaredEmits = EventType.allCases.filter { $0.inbound }
let declaredAccepts = EventType.allCases.filter { !$0.inbound }

func offered(post: Bool) -> Grants {
    Grants.offer(connectorId: "com.jeb.slack", manifestEmits: slackEmits, manifestAccepts: slackAccepts,
                 grantedEmits: post ? slackEmits : Array(slackEmits.prefix(3)), grantedAccepts: ["jeb.ack@1"], eventsPerMinute: 30, maxLineBytes: 16384)
}
func grants(_ preset: String) -> Grants {
    switch preset {
    case "G": return offered(post: false).narrowed(emits: declaredEmits, accepts: declaredAccepts)
    case "G+post": return offered(post: true).narrowed(emits: declaredEmits, accepts: declaredAccepts)
    default: return offered(post: false)   // G0: offered, not narrowed
    }
}
func state(_ preset: String) -> SeqState {
    let issued: [Int: IssuedRequest] = [1: .initialize, 9: .ping, 12: .shutdown]
    let refs: Set<UInt32> = [0xa1b2c3d4]
    switch preset {
    case "S42": return SeqState(nowMs: 1_000_000, lastSeq: 42, issued: issued, issuedRefs: refs)
    case "Sdry": return SeqState(nowMs: 1_000_000, issued: issued, issuedRefs: refs, bucket: RateBucket(units: 0, stampMs: 1_000_000))
    case "Srefill": return SeqState(nowMs: 1_000_000, issued: issued, issuedRefs: refs, bucket: RateBucket(units: 0, stampMs: 998_000))
    case "S42dry": return SeqState(nowMs: 1_000_000, lastSeq: 42, issued: issued, issuedRefs: refs, bucket: RateBucket(units: 0, stampMs: 1_000_000))
    default: return SeqState(nowMs: 1_000_000, issued: issued, issuedRefs: refs)
    }
}

// MARK: - helpers that build lines and expected text

func ev(_ type: String, _ seq: String, _ data: String, v: String = "1") -> String {
    #"{"jsonrpc":"2.0","method":"event","params":{"type":"\#(type)","v":\#(v),"seq":\#(seq),"data":\#(data)}}"#
}
let designEmits = #"["connector.status@1","slack.presence@1","slack.inbox@1","slack.post.result@1"]"#
func initResult(proto: String = "1", cid: String = "com.jeb.slack", ver: String = "1.0.0", emits: String = designEmits, extra: String = "") -> String {
    #"{"jsonrpc":"2.0","id":1,"result":{"protocol":\#(proto),"connector":{"id":"\#(cid)","version":"\#(ver)"},"capabilities":{"emits":\#(emits),"accepts":["jeb.ack@1","jeb.post@1"]}\#(extra)}}"#
}
func errLine(code: String = "-32010", message: String = "unsupported protocol", data: String = #"{"supported":[1],"requested":2}"#) -> String {
    #"{"jsonrpc":"2.0","id":1,"error":{"code":\#(code),"message":"\#(message)","data":\#(data)}}"#
}
func rej(_ reason: String, _ seq: String) -> String { "reject dropped reason=\(reason) seq=\(seq)" }
func inbox(_ seq: Int, _ l: Int, _ m: Int) -> String { "ok event seq=\(seq) slack.inbox letters=\(l) mentions=\(m)" }
let initOk = "ok response id=1 initialize protocol=1 version=1.0.0 emits=connector.status@1,slack.presence@1,slack.inbox@1,slack.post.result@1 accepts=jeb.ack@1,jeb.post@1"
let tokenWant = "reject dropped reason=token_shape seq=null parks"
func inboxData(_ l: String, _ m: String = "1") -> String { #"{"letters":\#(l),"mentions":\#(m)}"# }
func presenceData(_ until: String) -> String { #"{"kind":"meeting","untilMin":\#(until)}"# }
func statusData(_ state: String, _ retry: String = "0") -> String { #"{"state":\#(state),"retryAfterS":\#(retry)}"# }

struct Row { let name: String, g: String, s: String, input: [UInt8], want: String }
var rows: [Row] = []
func row(_ name: String, _ input: String, _ want: String, g: String = "G", s: String = "S") {
    rows.append(Row(name: name, g: g, s: s, input: Array(input.utf8), want: want))
}
func rowBytes(_ name: String, _ input: [UInt8], _ want: String, g: String = "G", s: String = "S") {
    rows.append(Row(name: name, g: g, s: s, input: input, want: want))
}

// MARK: - the accept table (each row's want is fixed here, before anything runs)

// valid lines
row("valid design inbox", ev("slack.inbox", "42", #"{"letters":2,"mentions":1}"#), inbox(42, 2, 1))
row("valid design presence", ev("slack.presence", "43", #"{"kind":"meeting","untilMin":45}"#), "ok event seq=43 slack.presence kind=meeting untilMin=45")
row("valid design status", ev("connector.status", "44", #"{"state":"connected","retryAfterS":0}"#), "ok event seq=44 connector.status state=connected retryAfterS=0")
row("valid status rate_limited 3600", ev("connector.status", "1", statusData(#""rate_limited""#, "3600")), "ok event seq=1 connector.status state=rate_limited retryAfterS=3600")
row("valid presence none 0", ev("slack.presence", "1", #"{"kind":"none","untilMin":0}"#), "ok event seq=1 slack.presence kind=none untilMin=0")
row("valid presence vacation 1440", ev("slack.presence", "1", #"{"kind":"vacation","untilMin":1440}"#), "ok event seq=1 slack.presence kind=vacation untilMin=1440")
row("valid inbox 0 0", ev("slack.inbox", "1", inboxData("0", "0")), inbox(1, 0, 0))
row("valid post result posted", ev("slack.post.result", "5", #"{"ref":"a1b2c3d4","outcome":"posted"}"#), "ok event seq=5 slack.post.result ref=a1b2c3d4 outcome=posted", g: "G+post")
row("valid spaces tabs trailing CR", "{ \"jsonrpc\" : \"2.0\",\t\"method\":\"event\", \"params\":{\"type\":\"slack.inbox\",\"v\":1,\"seq\":6,\"data\":{\"letters\":3,\"mentions\":4}} }\r", inbox(6, 3, 4))
row("valid reordered keys", #"{"method":"event","params":{"data":{"mentions":1,"letters":2},"seq":7,"v":1,"type":"slack.inbox"},"jsonrpc":"2.0"}"#, inbox(7, 2, 1))
row("valid seq 0", ev("slack.inbox", "0", inboxData("1")), inbox(0, 1, 1))
row("valid seq 4294967295", ev("slack.inbox", "4294967295", inboxData("1")), inbox(4294967295, 1, 1))
row("valid initialized", #"{"jsonrpc":"2.0","method":"initialized","params":{}}"#, "ok initialized")
row("valid design initialize result", initResult(), initOk)
row("valid initialize result, unknown name dropped", initResult(emits: #"["connector.status@1","slack.presence@1","slack.inbox@1","slack.post.result@1","slack.inbox@2"]"#), initOk)
row("valid design unsupported-protocol error", errLine(), "ok response id=1 unsupported_protocol supported=1 requested=2")
row("valid ping result", #"{"jsonrpc":"2.0","id":9,"result":{}}"#, "ok response id=9 pong")
row("valid shutdown result", #"{"jsonrpc":"2.0","id":12,"result":{}}"#, "ok response id=12 shutdown_done")
row("valid ping result, empty bucket", #"{"jsonrpc":"2.0","id":9,"result":{}}"#, "ok response id=9 pong", s: "Sdry")
let padBase = ev("slack.inbox", "3", inboxData("1"))
rows.append(Row(name: "valid line of exactly 16384 bytes", g: "G", s: "S", input: Array((padBase + String(repeating: " ", count: 16384 - padBase.utf8.count)).utf8), want: inbox(3, 1, 1)))

// clamp
row("clamp letters 150", ev("slack.inbox", "2", inboxData("150")), inbox(2, 99, 1))
row("clamp mentions 100", ev("slack.inbox", "2", inboxData("1", "100")), inbox(2, 1, 99))
row("clamp retryAfterS 7200", ev("connector.status", "2", statusData(#""error""#, "7200")), "ok event seq=2 connector.status state=error retryAfterS=3600")
row("clamp untilMin 7 up to 15", ev("slack.presence", "2", presenceData("7")), "ok event seq=2 slack.presence kind=meeting untilMin=15")
row("clamp untilMin 1 up to 15", ev("slack.presence", "2", presenceData("1")), "ok event seq=2 slack.presence kind=meeting untilMin=15")
row("clamp untilMin 14 up to 15", ev("slack.presence", "2", presenceData("14")), "ok event seq=2 slack.presence kind=meeting untilMin=15")
row("clamp untilMin 15 stays", ev("slack.presence", "2", presenceData("15")), "ok event seq=2 slack.presence kind=meeting untilMin=15")
row("clamp untilMin 46 up to 60", ev("slack.presence", "2", presenceData("46")), "ok event seq=2 slack.presence kind=meeting untilMin=60")
row("clamp untilMin 1439 up to 1440", ev("slack.presence", "2", presenceData("1439")), "ok event seq=2 slack.presence kind=meeting untilMin=1440")
row("clamp untilMin 2000", ev("slack.presence", "2", presenceData("2000")), "ok event seq=2 slack.presence kind=meeting untilMin=1440")
row("clamp untilMin 4294967295", ev("slack.presence", "2", presenceData("4294967295")), "ok event seq=2 slack.presence kind=meeting untilMin=1440")

// check 0: token shape wins over everything, and parks
row("token xoxb in an enum slot", ev("connector.status", "5", statusData(#""xoxb-123""#)), tokenWant)
row("token xapp in an extra key", ev("slack.inbox", "5", #"{"letters":1,"mentions":1,"xapp-1":2}"#), tokenWant)
row("token inside invalid JSON", "hello xoxp-abc", tokenWant)
rows.append(Row(name: "token inside an oversize line", g: "G", s: "S", input: Array(("xoxb-" + String(repeating: " ", count: 16385)).utf8), want: tokenWant))
row("token xoxe- after a colon", #"{"a":xoxe-1}"#, tokenWant)

// check 1: size and bytes
rows.append(Row(name: "oversize 16385 bytes", g: "G", s: "S", input: Array((padBase + String(repeating: " ", count: 16385 - padBase.utf8.count)).utf8), want: rej("oversize", "null")))
rowBytes("NUL byte", Array(padBase.utf8) + [0x00], rej("bad_json", "null"))
rowBytes("invalid UTF-8 C3 28", Array(#"{"jsonrpc":"2.0","method":"initialized","params":{"a":""#.utf8) + [0xC3, 0x28] + Array(#""}}"#.utf8), rej("bad_json", "null"))
row("bad_json non-ASCII", ev("connector.status", "5", statusData("\"mé\"")), rej("bad_json", "null"))
rowBytes("control byte 0x01", Array(padBase.utf8) + [0x01], rej("bad_json", "null"))
rowBytes("DEL byte 0x7F", Array(padBase.utf8) + [0x7F], rej("bad_json", "null"))
rowBytes("LF inside the line", Array(padBase.utf8) + [0x0A], rej("bad_json", "null"))
row("empty line", "", rej("bad_json", "null"))

// check 2: parse, jsonrpc
row("not JSON", "hello", rej("bad_json", "null"))
row("array root", "[]", rej("bad_json", "null"))
row("trailing garbage", ev("slack.inbox", "8", inboxData("1")) + "x", rej("bad_json", "null"))
row("trailing comma", ev("slack.inbox", "8", #"{"letters":2,"mentions":1,}"#), rej("bad_json", "null"))
row("duplicate key at the root", #"{"jsonrpc":"2.0","jsonrpc":"2.0","method":"initialized","params":{}}"#, rej("bad_json", "null"))
row("duplicate key in data", ev("slack.inbox", "8", #"{"letters":2,"letters":3,"mentions":1}"#), rej("bad_json", "null"))
row("jsonrpc 1.0", #"{"jsonrpc":"1.0","method":"initialized","params":{}}"#, rej("bad_json", "null"))
row("jsonrpc missing", #"{"method":"initialized","params":{}}"#, rej("bad_json", "null"))
row("jsonrpc an int", #"{"jsonrpc":2,"method":"initialized","params":{}}"#, rej("bad_json", "null"))
row("leading zero seq", ev("slack.inbox", "042", inboxData("1")), rej("bad_json", "null"))
row("leading plus", ev("slack.inbox", "+4", inboxData("1")), rej("bad_json", "null"))
row("bare minus", ev("slack.inbox", "-", inboxData("1")), rej("bad_json", "null"))
row("number over 24 bytes", ev("slack.inbox", "8", inboxData("1000000000000000000000000")), rej("bad_json", "null"))
row("backslash u escape", ev("connector.status", "8", statusData("\"conn" + String(UnicodeScalar(0x5C)) + "u0065cted\"")), rej("bad_json", "null"))
row("backslash n escape", ev("connector.status", "8", statusData(#""a\nb""#)), rej("bad_json", "null"))
row("bad literal", ev("slack.inbox", "8", inboxData("tru")), rej("bad_json", "null"))
row("depth 6", #"{"jsonrpc":"2.0","method":"initialized","params":{"a":{"b":{"c":{"d":{}}}}}}"#, rej("bad_json", "null"))
row("17 members in an array", initResult(emits: "[" + (1...17).map { "\"a.b\($0)@1\"" }.joined(separator: ",") + "]"), rej("bad_json", "null"))
row("string of 65 bytes", ev("connector.status", "8", statusData("\"" + String(repeating: "a", count: 65) + "\"")), rej("bad_json", "null"))

// check 3: requests and responses
row("request int id echoed", #"{"jsonrpc":"2.0","id":3,"method":"ping"}"#, "reject method_not_found id=3")
row("request id 2147483647 echoed", #"{"jsonrpc":"2.0","id":2147483647,"method":"ping"}"#, "reject method_not_found id=2147483647")
row("request with an extra top-level key", #"{"jsonrpc":"2.0","id":3,"method":"ping","foo":1}"#, "reject method_not_found id=3")
row("request with extra keys and params", #"{"jsonrpc":"2.0","id":4,"method":"event","params":{},"foo":1,"bar":[]}"#, "reject method_not_found id=4")
row("request extra key, id out of range not echoed", #"{"jsonrpc":"2.0","id":2147483648,"method":"ping","foo":1}"#, "reject method_not_found id=null")
row("request extra key, duplicate key still bad_json", #"{"jsonrpc":"2.0","id":3,"method":"ping","foo":1,"foo":2}"#, rej("bad_json", "null"))
row("request extra key, token shape still wins", #"{"jsonrpc":"2.0","id":3,"method":"ping","foo":"xoxb-1"}"#, tokenWant)
row("request id 2147483648 not echoed", #"{"jsonrpc":"2.0","id":2147483648,"method":"ping"}"#, "reject method_not_found id=null")
row("request negative id not echoed", #"{"jsonrpc":"2.0","id":-1,"method":"ping"}"#, "reject method_not_found id=null")
row("request fraction id not echoed", #"{"jsonrpc":"2.0","id":1.5,"method":"ping"}"#, "reject method_not_found id=null")
row("request string id not echoed", #"{"jsonrpc":"2.0","id":"x","method":"ping"}"#, "reject method_not_found id=null")
row("request method initialize", #"{"jsonrpc":"2.0","id":4,"method":"initialize","params":{}}"#, "reject method_not_found id=4")
row("response id not issued", #"{"jsonrpc":"2.0","id":99,"result":{}}"#, "reject unknown_response")
row("response string id", #"{"jsonrpc":"2.0","id":"9","result":{}}"#, "reject unknown_response")
row("response negative id", #"{"jsonrpc":"2.0","id":-9,"result":{}}"#, "reject unknown_response")
row("response result and error", #"{"jsonrpc":"2.0","id":9,"result":{},"error":{}}"#, rej("field_not_allowed", "null"))
row("response neither result nor error", #"{"jsonrpc":"2.0","id":9}"#, rej("field_not_allowed", "null"))
row("response with params", #"{"jsonrpc":"2.0","id":9,"result":{},"params":{}}"#, rej("field_not_allowed", "null"))
row("ping result with a key", #"{"jsonrpc":"2.0","id":9,"result":{"ok":true}}"#, rej("field_not_allowed", "null"))
row("ping answered with an error", #"{"jsonrpc":"2.0","id":9,"error":{"code":-32010,"message":"x","data":{"supported":[1],"requested":2}}}"#, rej("field_not_allowed", "null"))
row("shutdown result with a key", #"{"jsonrpc":"2.0","id":12,"result":{"a":1}}"#, rej("field_not_allowed", "null"))
row("initialize answered with {}", #"{"jsonrpc":"2.0","id":1,"result":{}}"#, rej("field_not_allowed", "null"))
row("initialize result extra key", initResult(extra: #","extra":1"#), rej("field_not_allowed", "null"))
row("initialize result protocol a string", initResult(proto: #""1""#), rej("field_not_allowed", "null"))
row("initialize result protocol 0", initResult(proto: "0"), rej("out_of_range", "null"))
row("initialize result protocol 256", initResult(proto: "256"), rej("out_of_range", "null"))
row("initialize result wrong connector id", initResult(cid: "com.jeb.other"), rej("out_of_range", "null"))
row("initialize result version 1.0.0-beta", initResult(ver: "1.0.0-beta"), rej("out_of_range", "null"))
row("initialize result version 1.0", initResult(ver: "1.0"), rej("out_of_range", "null"))
row("initialize result version 12345.0.0", initResult(ver: "12345.0.0"), rej("out_of_range", "null"))
row("initialize result version 1.2.3 kept", initResult(ver: "1.2.3"), "ok response id=1 initialize protocol=1 version=1.2.3 emits=connector.status@1,slack.presence@1,slack.inbox@1,slack.post.result@1 accepts=jeb.ack@1,jeb.post@1")
row("initialize result capability Slack.inbox@1", initResult(emits: #"["Slack.inbox@1"]"#), rej("out_of_range", "null"))
row("initialize result capability slack.inbox@0", initResult(emits: #"["slack.inbox@0"]"#), rej("out_of_range", "null"))
row("initialize result capability slack.inbox@10000", initResult(emits: #"["slack.inbox@10000"]"#), rej("out_of_range", "null"))
row("initialize result capability no version", initResult(emits: #"["slack.inbox"]"#), rej("out_of_range", "null"))
row("initialize result emits an int", initResult(emits: "[1]"), rej("field_not_allowed", "null"))
row("initialize result outbound name in emits dropped", initResult(emits: #"["jeb.ack@1","slack.inbox@1"]"#), "ok response id=1 initialize protocol=1 version=1.0.0 emits=slack.inbox@1 accepts=jeb.ack@1,jeb.post@1")
row("error code -32000", errLine(code: "-32000"), rej("out_of_range", "null"))
row("error code a fraction", errLine(code: "-32010.0"), rej("field_not_allowed", "null"))
row("error message empty", errLine(message: ""), rej("out_of_range", "null"))
row("error supported empty", errLine(data: #"{"supported":[],"requested":2}"#), rej("out_of_range", "null"))
row("error supported 9 entries", errLine(data: #"{"supported":[1,2,3,4,5,6,7,8,9],"requested":2}"#), rej("out_of_range", "null"))
row("error supported 0", errLine(data: #"{"supported":[0],"requested":2}"#), rej("out_of_range", "null"))
row("error supported a string", errLine(data: #"{"supported":["1"],"requested":2}"#), rej("field_not_allowed", "null"))
row("error requested 256", errLine(data: #"{"supported":[1],"requested":256}"#), rej("out_of_range", "null"))
row("error data extra key", errLine(data: #"{"supported":[1],"requested":2,"x":1}"#), rej("field_not_allowed", "null"))
row("error supported 1,2 kept", errLine(data: #"{"supported":[1,2],"requested":3}"#), "ok response id=1 unsupported_protocol supported=1,2 requested=3")

// check 4: notification methods
row("notification method log", #"{"jsonrpc":"2.0","method":"log","params":{"msg":"x"}}"#, rej("unknown_type", "null"))
row("notification method not a string", #"{"jsonrpc":"2.0","method":5,"params":{}}"#, rej("field_not_allowed", "null"))
row("neither method nor id", #"{"jsonrpc":"2.0","params":{}}"#, rej("field_not_allowed", "null"))
row("initialized with params content", #"{"jsonrpc":"2.0","method":"initialized","params":{"a":1}}"#, rej("field_not_allowed", "null"))
row("initialized without params", #"{"jsonrpc":"2.0","method":"initialized"}"#, rej("field_not_allowed", "null"))
row("event without params", #"{"jsonrpc":"2.0","method":"event"}"#, rej("field_not_allowed", "null"))

// check 5: catalogue and grants
row("unknown type foo.bar", ev("foo.bar", "8", "{}"), rej("unknown_type", "8"))
row("slack.inbox v2", ev("slack.inbox", "9", inboxData("1"), v: "2"), rej("unknown_type", "9"))
row("slack.inbox v0", ev("slack.inbox", "9", inboxData("1"), v: "0"), rej("unknown_type", "9"))
row("slack.inbox v negative", ev("slack.inbox", "9", inboxData("1"), v: "-1"), rej("unknown_type", "9"))
row("outbound jeb.ack sent inbound", ev("jeb.ack", "9", #"{"what":"inbox"}"#), rej("unknown_type", "9"))
row("outbound jeb.post sent inbound", ev("jeb.post", "9", "{}"), rej("unknown_type", "9"))
row("post.result under G not granted", ev("slack.post.result", "9", #"{"ref":"a1b2c3d4","outcome":"posted"}"#), rej("not_granted", "9"))
row("inbox under G0 not granted", ev("slack.inbox", "9", inboxData("1")), rej("not_granted", "9"), g: "G0")
row("jeb.ack under G0 is unknown_type", ev("jeb.ack", "9", #"{"what":"inbox"}"#), rej("unknown_type", "9"), g: "G0")

// envelope
row("params extra key ts", #"{"jsonrpc":"2.0","method":"event","params":{"type":"slack.inbox","v":1,"seq":10,"ts":5,"data":{"letters":1,"mentions":1}}}"#, rej("field_not_allowed", "10"))
row("params seq missing", #"{"jsonrpc":"2.0","method":"event","params":{"type":"slack.inbox","v":1,"data":{"letters":1,"mentions":1}}}"#, rej("field_not_allowed", "null"))
row("extra root key", #"{"jsonrpc":"2.0","method":"event","extra":1,"params":{"type":"slack.inbox","v":1,"seq":11,"data":{"letters":1,"mentions":1}}}"#, rej("field_not_allowed", "11"))
row("v a string", ev("slack.inbox", "12", inboxData("1"), v: #""1""#), rej("field_not_allowed", "12"))
row("v a fraction", ev("slack.inbox", "12", inboxData("1"), v: "1.0"), rej("field_not_allowed", "12"))
row("type an int", #"{"jsonrpc":"2.0","method":"event","params":{"type":5,"v":1,"seq":13,"data":{}}}"#, rej("field_not_allowed", "13"))
row("params an array", #"{"jsonrpc":"2.0","method":"event","params":[]}"#, rej("field_not_allowed", "null"))
row("event with an id key is a request", #"{"jsonrpc":"2.0","id":5,"method":"event","params":{}}"#, "reject method_not_found id=5")

// check 6: data keys
row("data extra channel key", ev("slack.inbox", "45", #"{"letters":2,"mentions":1,"channel":"C0123"}"#), rej("field_not_allowed", "45"))
row("data key missing", ev("slack.inbox", "46", #"{"letters":2}"#), rej("field_not_allowed", "46"))
row("data wrong key", ev("slack.inbox", "46", #"{"letters":2,"mention":1}"#), rej("field_not_allowed", "46"))
row("data an array", ev("slack.inbox", "47", "[]"), rej("field_not_allowed", "47"))
row("data empty", ev("slack.inbox", "47", "{}"), rej("field_not_allowed", "47"))

// check 7: integers
row("untilMin 45.5", ev("slack.presence", "21", presenceData("45.5")), rej("field_not_allowed", "21"))
row("untilMin 45.0", ev("slack.presence", "21", presenceData("45.0")), rej("field_not_allowed", "21"))
row("untilMin 4.5e1", ev("slack.presence", "21", presenceData("4.5e1")), rej("field_not_allowed", "21"))
row("letters a string", ev("slack.inbox", "21", inboxData(#""2""#)), rej("field_not_allowed", "21"))
row("letters true", ev("slack.inbox", "21", inboxData("true")), rej("field_not_allowed", "21"))
row("letters null", ev("slack.inbox", "21", inboxData("null")), rej("field_not_allowed", "21"))
row("letters an object", ev("slack.inbox", "21", inboxData(#"{"a":1}"#)), rej("field_not_allowed", "21"))
row("letters an array", ev("slack.inbox", "21", inboxData("[1]")), rej("field_not_allowed", "21"))
row("letters -1", ev("slack.inbox", "22", inboxData("-1")), rej("out_of_range", "22"))
row("letters -0", ev("slack.inbox", "22", inboxData("-0")), rej("out_of_range", "22"))
row("untilMin -15", ev("slack.presence", "22", presenceData("-15")), rej("out_of_range", "22"))
row("letters 99999999999", ev("slack.inbox", "22", inboxData("99999999999")), rej("out_of_range", "22"))
row("letters 4294967296", ev("slack.inbox", "22", inboxData("4294967296")), rej("out_of_range", "22"))
row("letters 24 digits", ev("slack.inbox", "22", inboxData("999999999999999999999999")), rej("out_of_range", "22"))
row("seq -1", ev("slack.inbox", "-1", inboxData("1")), rej("out_of_range", "null"))
row("seq 4294967296", ev("slack.inbox", "4294967296", inboxData("1")), rej("out_of_range", "null"))
row("seq a string", ev("slack.inbox", #""43""#, inboxData("1")), rej("field_not_allowed", "null"))
row("seq a fraction", ev("slack.inbox", "4.5", inboxData("1")), rej("field_not_allowed", "null"))
row("type error before range error", ev("slack.inbox", "23", inboxData("-1", #""x""#)), rej("field_not_allowed", "23"))
row("state an int", ev("connector.status", "24", statusData("1")), rej("field_not_allowed", "24"))
row("kind null", ev("slack.presence", "24", #"{"kind":null,"untilMin":0}"#), rej("field_not_allowed", "24"))

// check 8: enums and refs
row("state sleeping", ev("connector.status", "25", statusData(#""sleeping""#)), rej("out_of_range", "25"))
row("state Connected", ev("connector.status", "25", statusData(#""Connected""#)), rej("out_of_range", "25"))
row("state SECRET", ev("connector.status", "25", statusData(#""SECRET""#)), rej("out_of_range", "25"))
row("kind unknown", ev("slack.presence", "25", #"{"kind":"nap","untilMin":0}"#), rej("out_of_range", "25"))
row("outcome unknown", ev("slack.post.result", "25", #"{"ref":"a1b2c3d4","outcome":"sent"}"#), rej("out_of_range", "25"), g: "G+post")
row("ref not issued", ev("slack.post.result", "25", #"{"ref":"deadbeef","outcome":"posted"}"#), rej("out_of_range", "25"), g: "G+post")
row("ref uppercase", ev("slack.post.result", "25", #"{"ref":"A1B2C3D4","outcome":"posted"}"#), rej("out_of_range", "25"), g: "G+post")
row("ref 7 chars", ev("slack.post.result", "25", #"{"ref":"a1b2c3d","outcome":"posted"}"#), rej("out_of_range", "25"), g: "G+post")
row("ref 9 chars", ev("slack.post.result", "25", #"{"ref":"a1b2c3d44","outcome":"posted"}"#), rej("out_of_range", "25"), g: "G+post")
row("ref an int", ev("slack.post.result", "25", #"{"ref":5,"outcome":"posted"}"#), rej("field_not_allowed", "25"), g: "G+post")

// check 10: seq must rise
row("seq 42 after 42", ev("slack.inbox", "42", inboxData("1")), rej("seq_regressed", "42"), s: "S42")
row("seq 41 after 42", ev("slack.inbox", "41", inboxData("1")), rej("seq_regressed", "41"), s: "S42")
row("seq 43 after 42", ev("slack.inbox", "43", inboxData("1")), inbox(43, 1, 1), s: "S42")
row("seq 0 with no last", ev("slack.inbox", "0", inboxData("1")), inbox(0, 1, 1))

// check 11: rate bucket
row("empty bucket", ev("slack.inbox", "50", inboxData("1")), rej("rate_limited", "50"), s: "Sdry")
row("bucket refilled after 2 s", ev("slack.inbox", "51", inboxData("1")), inbox(51, 1, 1), s: "Srefill")

// precedence
row("extra key beats unknown enum", ev("connector.status", "20", #"{"state":"sleeping","retryAfterS":0,"x":1}"#), rej("field_not_allowed", "20"))
row("not granted beats extra key", ev("slack.post.result", "20", #"{"ref":"a1b2c3d4","outcome":"posted","x":1}"#), rej("not_granted", "20"))
row("seq_regressed beats empty bucket", ev("slack.inbox", "40", inboxData("1")), rej("seq_regressed", "40"), s: "S42dry")
row("out_of_range beats seq_regressed", ev("slack.inbox", "41", inboxData("-1")), rej("out_of_range", "41"), s: "S42")
row("unknown_type beats not_granted", ev("foo.bar", "20", "{}"), rej("unknown_type", "20"), g: "G0")
row("token shape beats oversize and bad JSON", "xoxb-" + String(repeating: "\u{1}", count: 3), tokenWant)

// MARK: - describing and escaping

func esc(_ b: [UInt8]) -> String {
    var s = ""
    for c in b {
        if c == 0x5C { s += "\\\\" } else if c == 0x0A { s += "\\n" } else if c >= 0x20 && c <= 0x7E { s.unicodeScalars.append(Unicode.Scalar(c)) } else { s += String(format: "\\x%02x", c) }
    }
    return s
}
func escInput(_ b: [UInt8]) -> String { b.count > 200 ? esc(Array(b.prefix(60))) + "...(\(b.count) bytes)" : esc(b) }

func describe(_ r: Result<ConnectorEvent, Reject>) -> String {
    switch r {
    case .success(.initialized): return "ok initialized"
    case .success(.event(let seq, let d)):
        switch d {
        case .status(let s, let r): return "ok event seq=\(seq) connector.status state=\(s.rawValue) retryAfterS=\(r)"
        case .presence(let k, let u): return "ok event seq=\(seq) slack.presence kind=\(k.rawValue) untilMin=\(u)"
        case .inbox(let l, let m): return "ok event seq=\(seq) slack.inbox letters=\(l) mentions=\(m)"
        case .postResult(let ref, let o): return "ok event seq=\(seq) slack.post.result ref=\(ref.hex) outcome=\(o.rawValue)"
        }
    case .success(.response(let id, let reply)):
        switch reply {
        case .pong: return "ok response id=\(id) pong"
        case .shutdownDone: return "ok response id=\(id) shutdown_done"
        case .unsupportedProtocol(let s, let r): return "ok response id=\(id) unsupported_protocol supported=\(s.map(String.init).joined(separator: ",")) requested=\(r)"
        case .initialize(let p, let v, let e, let a):
            return "ok response id=\(id) initialize protocol=\(p) version=\(v.major).\(v.minor).\(v.patch) emits=\(e.map { $0.rawValue }.joined(separator: ",")) accepts=\(a.map { $0.rawValue }.joined(separator: ","))"
        }
    case .failure(let reject):
        switch reject {
        case .dropped(let reason, let seq): return "reject dropped reason=\(reason.rawValue) seq=\(seq.map(String.init) ?? "null")" + (reject.parks ? " parks" : "")
        case .methodNotFound(let id): return "reject method_not_found id=\(id.map(String.init) ?? "null")"
        case .unknownResponse: return "reject unknown_response"
        }
    }
}

// MARK: - run the table

var golden = "# accept\n"
var leaks = 0
let secrets = ["xoxb-", "xapp-", "SECRET", "C0123", "mé"]
for r in rows {
    let result = Sanitize.accept(line: Data(r.input), grants: grants(r.g), last: state(r.s))
    let got = describe(result.map { $0.event })
    check("accept: \(r.name)", got, r.want)
    var reply = "-"
    if case .failure(let reject) = result {
        var text = String(describing: reject)
        if let bytes = ConnectorWire.reply(to: reject) { reply = esc([UInt8](bytes)); text += reply }
        if secrets.contains(where: { text.contains($0) }) { leaks += 1 }
    }
    golden += "\(r.name) [\(r.g)/\(r.s)]\n  in:    \(escInput(r.input))\n  out:   \(got)\n  reply: \(reply)\n"
}
check("accept: no plugin text in any reject or reply (leaks)", String(leaks), "0")
check("accept: row names are unique", String(Set(rows.map { $0.name }).count), String(rows.count))

// MARK: - grants

let g3 = offered(post: false)
check("grants: offered emits (design 3.4)", g3.offeredEmits.map { $0.rawValue }.joined(separator: ","), "connector.status@1,slack.presence@1,slack.inbox@1")
check("grants: offered accepts (post declared, not granted)", g3.offeredAccepts.map { $0.rawValue }.joined(separator: ","), "jeb.ack@1")
check("grants: before narrowing nothing is effective", "\(g3.emits.count)/\(g3.accepts.count)", "0/0")
let gn = g3.narrowed(emits: declaredEmits, accepts: declaredAccepts)
check("grants: effective emits (post.result not offered)", gn.emits.map { $0.rawValue }.sorted().joined(separator: ","), "connector.status@1,slack.inbox@1,slack.presence@1")
check("grants: effective accepts (jeb.post not granted)", gn.accepts.map { $0.rawValue }.joined(separator: ","), "jeb.ack@1")
let gnarrow = g3.narrowed(emits: [.slackInbox], accepts: [])
check("grants: the plugin may declare fewer", "\(gnarrow.emits.map { $0.rawValue }.joined(separator: ","))/\(gnarrow.accepts.count)", "slack.inbox@1/0")
let gweird = Grants.offer(connectorId: "x", manifestEmits: ["bogus@1", "slack.inbox@1", "jeb.ack@1"], manifestAccepts: ["slack.inbox@1", "jeb.ack@1"],
                          grantedEmits: ["bogus@1", "slack.inbox@1", "jeb.ack@1"], grantedAccepts: ["slack.inbox@1", "jeb.ack@1"], eventsPerMinute: 500, maxLineBytes: 99999)
check("grants: unknown and wrong-direction names dropped, limits capped", "\(gweird.offeredEmits.map { $0.rawValue })/\(gweird.offeredAccepts.map { $0.rawValue })/\(gweird.eventsPerMinute)/\(gweird.burst)/\(gweird.maxLineBytes)",
      "[\"slack.inbox@1\"]/[\"jeb.ack@1\"]/30/10/16384")
let gsmall = Grants.offer(connectorId: "x", manifestEmits: [], manifestAccepts: [], grantedEmits: [], grantedAccepts: [], eventsPerMinute: 5, maxLineBytes: 4096)
check("grants: a smaller manifest limit wins", "\(gsmall.eventsPerMinute)/\(gsmall.maxLineBytes)", "5/4096")

let gclampLow = Grants.offer(connectorId: "x", manifestEmits: [], manifestAccepts: [], grantedEmits: [], grantedAccepts: [], eventsPerMinute: 0, maxLineBytes: 0)
check("grants: limits of 0 clamp up to 1", "\(gclampLow.eventsPerMinute)/\(gclampLow.maxLineBytes)", "1/1")
let gclampNeg = Grants.offer(connectorId: "x", manifestEmits: [], manifestAccepts: [], grantedEmits: [], grantedAccepts: [], eventsPerMinute: -3, maxLineBytes: -1)
check("grants: negative limits clamp up to 1", "\(gclampNeg.eventsPerMinute)/\(gclampNeg.maxLineBytes)", "1/1")

// MARK: - SeqState.after

let base = state("S")
let gG = grants("G")
let inboxEv = ConnectorEvent.event(seq: 42, .inbox(letters: 2, mentions: 1))
let afterEv = base.after(inboxEv, grants: gG)
check("after: event advances lastSeq", afterEv.lastSeq.map(String.init), "42")
check("after: event takes one token", String(afterEv.bucket.units), String(10 * 60000 - 60000))
check("after: event does not touch issued", String(afterEv.issued.count), "3")
let afterPong = base.after(.response(id: 9, .pong), grants: gG)
check("after: answered id removed", afterPong.issued.keys.sorted().map(String.init).joined(separator: ","), "1,12")
check("after: a response takes no token and keeps lastSeq", "\(afterPong.bucket.units)/\(afterPong.lastSeq.map(String.init) ?? "nil")", "600000/nil")
let afterPost = base.after(.event(seq: 5, .postResult(ref: PostRef(value: 0xa1b2c3d4), outcome: .posted)), grants: gG)
check("after: matched ref removed", String(afterPost.issuedRefs.count), "0")
let afterOther = base.after(.event(seq: 5, .inbox(letters: 0, mentions: 0)), grants: gG)
check("after: other events keep the refs", String(afterOther.issuedRefs.count), "1")
check("after: initialized changes nothing", String(base.after(.initialized, grants: gG) == base), "true")
let afterSlow = SeqState(nowMs: 1_000_000, bucket: RateBucket(units: 120_000, stampMs: 997_000)).after(inboxEv, grants: gG)   // 3 s at 30/min = +1.5 tokens
check("after: refill then take", String(afterSlow.bucket.units), String(120_000 + 90_000 - 60_000))
let afterSlowGrant = SeqState(nowMs: 1_000_000, bucket: RateBucket(units: 120_000, stampMs: 997_000)).after(inboxEv, grants: gsmall)   // 3 s at a granted 5/min = +0.25 tokens
check("after: refills at the granted rate, not the default", String(afterSlowGrant.bucket.units), String(120_000 + 15_000 - 60_000))
check("after: bucket never above burst", String(RateBucket.full(burst: 10, atMs: 0).refilled(nowMs: 99_999_999, perMinute: 30, burst: 10).units), "600000")
check("after: a clock going backwards adds nothing", String(RateBucket(units: 1, stampMs: 500).refilled(nowMs: 100, perMinute: 30, burst: 10).units), "1")
// two accepted events in a row: the second sees the first's seq, through accept's own returned state
let first = Sanitize.accept(line: Data(ev("slack.inbox", "42", inboxData("1")).utf8), grants: grants("G"), last: base)
check("accept: first event accepted", describe(first.map { $0.event }), inbox(42, 1, 1))
let afterFirst = (try? first.get())?.next ?? base
let second = Sanitize.accept(line: Data(ev("slack.inbox", "42", inboxData("1")).utf8), grants: grants("G"), last: afterFirst)
check("after: the same seq twice is regressed", describe(second.map { $0.event }), rej("seq_regressed", "42"))
let third = Sanitize.accept(line: Data(ev("slack.inbox", "43", inboxData("1")).utf8), grants: grants("G"), last: afterFirst)
check("after: the next seq is accepted from the returned state", describe(third.map { $0.event }), inbox(43, 1, 1))
check("accept: a returned state takes one token per event", "\(afterFirst.bucket.units)/\(((try? third.get())?.next.bucket.units).map(String.init) ?? "nil")", "\(600_000 - 60_000)/\(600_000 - 120_000)")
// next state uses the same refilled bucket and grants as the rate check: 3 s at a granted 5/min = +15000 units, then one token taken
let slowGrants = Grants.offer(connectorId: "com.jeb.slack", manifestEmits: slackEmits, manifestAccepts: slackAccepts, grantedEmits: slackEmits, grantedAccepts: ["jeb.ack@1"],
                              eventsPerMinute: 5, maxLineBytes: 16384).narrowed(emits: declaredEmits, accepts: declaredAccepts)
let slowLast = SeqState(nowMs: 1_000_000, bucket: RateBucket(units: 120_000, stampMs: 997_000))
let slow = try? Sanitize.accept(line: Data(ev("slack.inbox", "5", inboxData("1")).utf8), grants: slowGrants, last: slowLast).get()
check("accept: next bucket refilled at the granted rate, once", "\(slow?.next.bucket.units.description ?? "nil")/\(slow?.next.bucket.stampMs.description ?? "nil")/\(slow?.next.lastSeq.map(String.init) ?? "nil")", "\(120_000 + 15_000 - 60_000)/1000000/5")
let pongNext = try? Sanitize.accept(line: Data(#"{"jsonrpc":"2.0","id":9,"result":{}}"#.utf8), grants: gG, last: base).get()
check("accept: a response spends its id in the next state", pongNext?.next.issued.keys.sorted().map(String.init).joined(separator: ",") ?? "nil", "1,12")
let initNext = try? Sanitize.accept(line: Data(#"{"jsonrpc":"2.0","method":"initialized","params":{}}"#.utf8), grants: gG, last: base).get()
check("accept: initialized leaves the state as it was", String(initNext?.next == base), "true")
let postNext = try? Sanitize.accept(line: Data(ev("slack.post.result", "5", #"{"ref":"a1b2c3d4","outcome":"posted"}"#).utf8), grants: grants("G+post"), last: base).get()
check("accept: a matched ref is spent in the next state", String(postNext?.next.issuedRefs.count ?? -1), "0")

// MARK: - snapshot fold

let ref = PostRef(value: 0xa1b2c3d4)
check("fold: empty defaults", String(describing: ConnectorSnapshot.empty), String(describing: ConnectorSnapshot(state: .starting, retryAfterS: 0, presence: .noStatus, untilMin: 0, presenceAtMs: nil, letters: 0, mentions: 0, lastPost: nil, atMs: nil)))
var snap = ConnectorSnapshot.empty.folding(.status(.connected, retryAfterS: 0), atMs: 100)
snap = snap.folding(.inbox(letters: 2, mentions: 1), atMs: 200)
snap = snap.folding(.presence(.meeting, untilMin: 45), atMs: 300)
check("fold: connected, inbox, presence", String(snap == ConnectorSnapshot(state: .connected, retryAfterS: 0, presence: .meeting, untilMin: 45, presenceAtMs: 300, letters: 2, mentions: 1, lastPost: nil, atMs: 300)), "true")
snap = snap.folding(.inbox(letters: 0, mentions: 0), atMs: 400)
check("fold: inbox replaces, never adds", "\(snap.letters)/\(snap.mentions)/\(snap.presence.rawValue)", "0/0/meeting")
snap = snap.folding(.inbox(letters: 3, mentions: 2), atMs: 450)
snap = snap.folding(.status(.revoked, retryAfterS: 0), atMs: 500)
check("fold: revoked zeroes counts and resets presence", String(snap == ConnectorSnapshot(state: .revoked, retryAfterS: 0, presence: .noStatus, untilMin: 0, presenceAtMs: nil, letters: 0, mentions: 0, lastPost: nil, atMs: 500)), "true")
snap = snap.folding(.postResult(ref: ref, outcome: .failed), atMs: 600)
check("fold: post result", String(snap == ConnectorSnapshot(state: .revoked, retryAfterS: 0, presence: .noStatus, untilMin: 0, presenceAtMs: nil, letters: 0, mentions: 0, lastPost: .failed, atMs: 600)), "true")
let again = snap.folding(.postResult(ref: ref, outcome: .failed), atMs: 700)
check("fold: an identical event leaves the snapshot equal, atMs unchanged", "\(again == snap)/\(again.atMs.map(String.init) ?? "nil")", "true/600")
let sameStatus = snap.folding(.status(.revoked, retryAfterS: 0), atMs: 800)
check("fold: an identical status leaves it equal", String(sameStatus == snap), "true")
var signedIn = ConnectorSnapshot.empty.folding(.inbox(letters: 4, mentions: 4), atMs: 10).folding(.presence(.lunch, untilMin: 30), atMs: 11)
signedIn = signedIn.folding(.status(.needsAuth, retryAfterS: 0), atMs: 12)
check("fold: needs_auth zeroes counts and resets presence", "\(signedIn.state.rawValue)/\(signedIn.letters)/\(signedIn.mentions)/\(signedIn.presence.rawValue)/\(signedIn.untilMin)/\(signedIn.presenceAtMs.map(String.init) ?? "nil")", "needs_auth/0/0/none/0/nil")
let offline = ConnectorSnapshot.empty.folding(.inbox(letters: 4, mentions: 4), atMs: 10).folding(.status(.offline, retryAfterS: 30), atMs: 11)
check("fold: offline keeps counts", "\(offline.state.rawValue)/\(offline.retryAfterS)/\(offline.letters)/\(offline.mentions)", "offline/30/4/4")
let changedUntil = ConnectorSnapshot.empty.folding(.presence(.meeting, untilMin: 45), atMs: 10).folding(.presence(.meeting, untilMin: 30), atMs: 20)
check("fold: a new untilMin restamps presence", "\(changedUntil.untilMin)/\(changedUntil.presenceAtMs.map(String.init) ?? "nil")/\(changedUntil.atMs.map(String.init) ?? "nil")", "30/20/20")

let restamped = ConnectorSnapshot.empty.folding(.presence(.meeting, untilMin: 45), atMs: 10).folding(.presence(.meeting, untilMin: 45), atMs: 20)
check("fold: an identical presence restamps presence and atMs", "\(restamped.presenceAtMs.map(String.init) ?? "nil")/\(restamped.atMs.map(String.init) ?? "nil")", "20/20")
let revokedSnap = ConnectorSnapshot.empty.folding(.status(.revoked, retryAfterS: 0), atMs: 10)
check("fold: inbox while revoked changes nothing", String(revokedSnap.folding(.inbox(letters: 5, mentions: 5), atMs: 20) == revokedSnap), "true")
check("fold: presence while revoked changes nothing", String(revokedSnap.folding(.presence(.lunch, untilMin: 30), atMs: 20) == revokedSnap), "true")
let signedOut = ConnectorSnapshot.empty.folding(.status(.needsAuth, retryAfterS: 0), atMs: 10)
check("fold: inbox while needs_auth changes nothing", String(signedOut.folding(.inbox(letters: 5, mentions: 5), atMs: 20) == signedOut), "true")
check("fold: presence while needs_auth changes nothing", String(signedOut.folding(.presence(.lunch, untilMin: 30), atMs: 20) == signedOut), "true")
let lifted = signedOut.folding(.status(.connected, retryAfterS: 0), atMs: 30).folding(.inbox(letters: 5, mentions: 2), atMs: 40).folding(.presence(.lunch, untilMin: 30), atMs: 50)
check("fold: a connected status lets inbox and presence fold again", "\(lifted.state.rawValue)/\(lifted.letters)/\(lifted.mentions)/\(lifted.presence.rawValue)/\(lifted.presenceAtMs.map(String.init) ?? "nil")", "connected/5/2/lunch/50")

// MARK: - encoders

var wire = "# wire\n"
/// `strict` also runs StrictJSONParser (it refuses any backslash and strings over 64 bytes, so escaped or long posts skip it); every line goes
/// through Foundation's JSONSerialization as an independent check, and `text`, when given, must round-trip through data.text.
func encoded(_ name: String, _ data: Data?, want: String?, strict: Bool = true, text expectedText: String? = nil) {
    guard let data = data else { check("wire: \(name)", nil, want); wire += "\(name)\n  bytes: -\n"; return }
    let b = [UInt8](data)
    let text = String(decoding: b, as: UTF8.self)
    check("wire: \(name)", text, want.map { $0 })
    let body = Array(b.dropLast())
    yes("wire: \(name) ends in one newline and has no other", b.last == 0x0A && !body.contains(0x0A))
    yes("wire: \(name) is printable ASCII", body.allSatisfy { $0 >= 0x20 && $0 <= 0x7E })
    if strict { yes("wire: \(name) parses strictly", StrictJSONParser.parse(body) != nil) }
    let object = try? JSONSerialization.jsonObject(with: Data(body))
    yes("wire: \(name) parses with JSONSerialization", object is [String: Any])
    if let expectedText = expectedText {
        let params = (object as? [String: Any])?["params"] as? [String: Any]
        let dataObject = params?["data"] as? [String: Any]
        check("wire: \(name) text round-trips", dataObject?["text"] as? String, expectedText)
    }
    wire += "\(name)\n  bytes: \(esc(b))\n"
}
let designInit = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocol":1,"host":{"name":"jeb-desktop","version":"1.10.0"},"connector":{"id":"com.jeb.slack"},"grants":{"emits":["connector.status@1","slack.presence@1","slack.inbox@1"],"accepts":["jeb.ack@1"]},"limits":{"maxLineBytes":16384,"eventsPerMinute":30,"pingEveryS":60}}}"# + "\n"
encoded("initialize (design 3.4)", ConnectorWire.initialize(id: 1, hostVersion: "1.10.0", grants: g3), want: designInit)
encoded("initialize with post.result granted", ConnectorWire.initialize(id: 2, hostVersion: "1.10.0+dev-1", grants: offered(post: true)),
        want: #"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocol":1,"host":{"name":"jeb-desktop","version":"1.10.0+dev-1"},"connector":{"id":"com.jeb.slack"},"grants":{"emits":["connector.status@1","slack.presence@1","slack.inbox@1","slack.post.result@1"],"accepts":["jeb.ack@1"]},"limits":{"maxLineBytes":16384,"eventsPerMinute":30,"pingEveryS":60}}}"# + "\n")
encoded("ping 9", ConnectorWire.ping(id: 9), want: #"{"jsonrpc":"2.0","id":9,"method":"ping"}"# + "\n")
check("wire: ping id 0 is nil", ConnectorWire.ping(id: 0).map { _ in "data" }, nil)
check("wire: ping id 2147483648 is nil", ConnectorWire.ping(id: 2147483648).map { _ in "data" }, nil)
check("wire: ping id -1 is nil", ConnectorWire.ping(id: -1).map { _ in "data" }, nil)
check("wire: shutdown id 0 is nil", ConnectorWire.shutdown(id: 0, reason: .appQuit).map { _ in "data" }, nil)
check("wire: shutdown id 2147483648 is nil", ConnectorWire.shutdown(id: 2147483648, reason: .appQuit).map { _ in "data" }, nil)
encoded("ping 2147483647", ConnectorWire.ping(id: 2147483647), want: #"{"jsonrpc":"2.0","id":2147483647,"method":"ping"}"# + "\n")
encoded("shutdown 12 app_quit", ConnectorWire.shutdown(id: 12, reason: .appQuit), want: #"{"jsonrpc":"2.0","id":12,"method":"shutdown","params":{"reason":"app_quit"}}"# + "\n")
for (reason, name) in [(ShutdownReason.disabled, "disabled"), (.handover, "handover"), (.update, "update"), (.parked, "parked")] {
    encoded("shutdown 13 \(name)", ConnectorWire.shutdown(id: 13, reason: reason), want: #"{"jsonrpc":"2.0","id":13,"method":"shutdown","params":{"reason":"\#(name)"}}"# + "\n")
}
encoded("ack 7 inbox", ConnectorWire.ack(seq: 7, what: .inbox), want: #"{"jsonrpc":"2.0","method":"event","params":{"type":"jeb.ack","v":1,"seq":7,"data":{"what":"inbox"}}}"# + "\n")
let postText = "Jeb's farm today: 3 cows home, 2 harvests in."
encoded("post 8 farm_report (design 3.4)", ConnectorWire.post(seq: 8, ref: ref, template: .farmReport, text: postText),
        want: #"{"jsonrpc":"2.0","method":"event","params":{"type":"jeb.post","v":1,"seq":8,"data":{"ref":"a1b2c3d4","template":"farm_report","text":"Jeb's farm today: 3 cows home, 2 harvests in."}}}"# + "\n", text: postText)
let quoteText = #"say "hi" \ ok"#
encoded("post with a quote and a backslash", ConnectorWire.post(seq: 9, ref: PostRef(value: 0x0000002a), template: .harvestDone, text: quoteText),
        want: #"{"jsonrpc":"2.0","method":"event","params":{"type":"jeb.post","v":1,"seq":9,"data":{"ref":"0000002a","template":"harvest_done","text":"say \"hi\" \\ ok"}}}"# + "\n", strict: false, text: quoteText)
encoded("post back_from_break, 280 bytes", ConnectorWire.post(seq: 10, ref: ref, template: .backFromBreak, text: String(repeating: "a", count: 280)),
        want: #"{"jsonrpc":"2.0","method":"event","params":{"type":"jeb.post","v":1,"seq":10,"data":{"ref":"a1b2c3d4","template":"back_from_break","text":""# + String(repeating: "a", count: 280) + #""}}}"# + "\n", strict: false, text: String(repeating: "a", count: 280))
let allPrintable = String((0x20...0x7E).map { Character(Unicode.Scalar($0)) })
encoded("post with every printable ASCII byte", ConnectorWire.post(seq: 11, ref: ref, template: .farmReport, text: allPrintable),
        want: ConnectorWire.post(seq: 11, ref: ref, template: .farmReport, text: allPrintable).map { String(decoding: $0, as: UTF8.self) }, strict: false, text: allPrintable)
encoded("rejected 45 field_not_allowed (design 3.4)", ConnectorWire.rejected(seq: 45, reason: .fieldNotAllowed), want: #"{"jsonrpc":"2.0","method":"rejected","params":{"seq":45,"reason":"field_not_allowed"}}"# + "\n")
encoded("rejected null oversize", ConnectorWire.rejected(seq: nil, reason: .oversize), want: #"{"jsonrpc":"2.0","method":"rejected","params":{"seq":null,"reason":"oversize"}}"# + "\n")
for reason in ["bad_json", "unknown_type", "not_granted", "out_of_range", "seq_regressed", "rate_limited", "token_shape"] {
    encoded("rejected 1 \(reason)", ConnectorWire.rejected(seq: 1, reason: RejectReason(rawValue: reason)!), want: #"{"jsonrpc":"2.0","method":"rejected","params":{"seq":1,"reason":"\#(reason)"}}"# + "\n")
}
encoded("-32601 id 3", ConnectorWire.methodNotFound(id: 3), want: #"{"jsonrpc":"2.0","id":3,"error":{"code":-32601,"message":"Method not found"}}"# + "\n")
encoded("-32601 id null", ConnectorWire.methodNotFound(id: nil), want: #"{"jsonrpc":"2.0","id":null,"error":{"code":-32601,"message":"Method not found"}}"# + "\n")
encoded("-32601 id out of range", ConnectorWire.methodNotFound(id: 2147483648), want: #"{"jsonrpc":"2.0","id":null,"error":{"code":-32601,"message":"Method not found"}}"# + "\n")
encoded("-32601 id negative", ConnectorWire.methodNotFound(id: -4), want: #"{"jsonrpc":"2.0","id":null,"error":{"code":-32601,"message":"Method not found"}}"# + "\n")

// refusals the encoders must make
check("wire: post of 281 bytes is nil", ConnectorWire.post(seq: 1, ref: ref, template: .farmReport, text: String(repeating: "a", count: 281)).map { _ in "data" }, nil)
check("wire: post with non-ASCII is nil", ConnectorWire.post(seq: 1, ref: ref, template: .farmReport, text: "caf\u{e9}").map { _ in "data" }, nil)
check("wire: post with a newline is nil", ConnectorWire.post(seq: 1, ref: ref, template: .farmReport, text: "a\nb").map { _ in "data" }, nil)
check("wire: post with empty text is nil", ConnectorWire.post(seq: 1, ref: ref, template: .farmReport, text: "").map { _ in "data" }, nil)
check("wire: post of exactly 280 bytes is a line", ConnectorWire.post(seq: 1, ref: ref, template: .farmReport, text: String(repeating: "a", count: 280)).map { _ in "data" }, "data")
check("wire: initialize host version \"1 0\" is nil", ConnectorWire.initialize(id: 1, hostVersion: "1 0", grants: g3).map { _ in "data" }, nil)
check("wire: initialize host version \"\" is nil", ConnectorWire.initialize(id: 1, hostVersion: "", grants: g3).map { _ in "data" }, nil)
check("wire: initialize host version of 33 bytes is nil", ConnectorWire.initialize(id: 1, hostVersion: String(repeating: "1", count: 33), grants: g3).map { _ in "data" }, nil)
check("wire: initialize id 0 is nil", ConnectorWire.initialize(id: 0, hostVersion: "1.0.0", grants: g3).map { _ in "data" }, nil)
check("wire: initialize id 2147483648 is nil", ConnectorWire.initialize(id: 2147483648, hostVersion: "1.0.0", grants: g3).map { _ in "data" }, nil)
let badId = Grants.offer(connectorId: "Com.Jeb", manifestEmits: [], manifestAccepts: [], grantedEmits: [], grantedAccepts: [], eventsPerMinute: 30, maxLineBytes: 16384)
check("wire: initialize connector id with capitals is nil", ConnectorWire.initialize(id: 1, hostVersion: "1.0.0", grants: badId).map { _ in "data" }, nil)
let zeroLimit = Grants(connectorId: "a", offeredEmits: [], offeredAccepts: [], emits: [], accepts: [], eventsPerMinute: 0, burst: ConnectorWire.burst, maxLineBytes: 16384)   // offer() clamps, so build it directly
check("wire: initialize with 0 events per minute is nil", ConnectorWire.initialize(id: 1, hostVersion: "1.0.0", grants: zeroLimit).map { _ in "data" }, nil)
check("wire: reply to an unknown response is none", ConnectorWire.reply(to: .unknownResponse).map { _ in "data" }, nil)
check("wire: PostRef hex pads to 8", PostRef(value: 0x2a).hex, "0000002a")
check("wire: catalogue names and versions", EventType.allCases.map { "\($0.name)/\($0.version)/\($0.inbound)" }.joined(separator: ","),
      "connector.status/1/true,slack.presence/1/true,slack.inbox/1/true,slack.post.result/1/true,jeb.ack/1/false,jeb.post/1/false")
check("parks: only token shape", "\(Reject.dropped(.tokenShape, seq: nil).parks)/\(Reject.dropped(.badJson, seq: nil).parks)/\(Reject.unknownResponse.parks)", "true/false/false")
check("token shape: xoxb- and xapp- found, near misses not", "\(Sanitize.hasTokenShape(Array("a xoxb-1".utf8)))/\(Sanitize.hasTokenShape(Array("xapp-".utf8)))/\(Sanitize.hasTokenShape(Array("xoxB-1".utf8)))/\(Sanitize.hasTokenShape(Array("xox-1".utf8)))/\(Sanitize.hasTokenShape(Array("xapp".utf8)))", "true/true/false/false/false")

golden += wire
do { try golden.write(toFile: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/dev/null", atomically: false, encoding: .utf8) } catch { print("FAIL  could not write the produced golden: \(error)"); failures += 1 }
print(failures == 0 ? "sanitize: \(rows.count) accept rows, all ok" : "sanitize: \(failures) FAIL")
exit(failures == 0 ? 0 : 1)
