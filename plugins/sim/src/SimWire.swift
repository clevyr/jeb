// The simulator's side of the line protocol (docs/design/connectors.md, 3.4): the lines it writes, built by
// plain concatenation, and a reader for the lines the host sends. Standalone: it does not use the app's wire code,
// so a mistake in one cannot hide a mistake in the other.

import Foundation

enum SimHostMessage: Equatable {
    case initialize(id: Int, requested: Int)
    case ping(id: Int)
    case shutdown(id: Int)
    case event(type: String, seq: Int?)
    case rejected(seq: Int?, reason: String)
    case error(id: Int?)
}

enum SimWire {
    static let connectorId = "com.jeb.sim"
    static let version = "0.1.0"
    static let emits = ["connector.status@1", "slack.presence@1", "slack.inbox@1", "slack.post.result@1"]
    static let accepts = ["jeb.ack@1", "jeb.post@1"]

    static func line(_ s: String) -> [UInt8] { Array((s + "\n").utf8) }

    static func quote(_ s: String) -> String {
        var out = "\""
        for c in s.unicodeScalars {
            if c == "\"" || c == "\\" { out += "\\" }
            out.unicodeScalars.append(c)
        }
        return out + "\""
    }

    static func event(type: String, version: Int = 1, seq: Int, data: String) -> [UInt8] {
        line("{\"jsonrpc\":\"2.0\",\"method\":\"event\",\"params\":{\"type\":\"\(type)\",\"v\":\(version),\"seq\":\(seq),\"data\":\(data)}}")
    }

    static func initializeResult(id: Int, protocolVersion: Int, version: String) -> [UInt8] {
        let list = { (a: [String]) in "[" + a.map { "\"\($0)\"" }.joined(separator: ",") + "]" }
        return line("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"result\":{\"protocol\":\(protocolVersion),\"connector\":{\"id\":\"\(connectorId)\",\"version\":\"\(version)\"},"
            + "\"capabilities\":{\"emits\":\(list(emits)),\"accepts\":\(list(accepts))}}}")
    }

    static func initialized() -> [UInt8] { line("{\"jsonrpc\":\"2.0\",\"method\":\"initialized\",\"params\":{}}") }

    static func unsupported(id: Int, supported: Int, requested: Int) -> [UInt8] {
        line("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"error\":{\"code\":-32010,\"message\":\"unsupported protocol\",\"data\":{\"supported\":[\(supported)],\"requested\":\(requested)}}}")
    }

    static func emptyResult(id: Int) -> [UInt8] { line("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"result\":{}}") }

    /// One host line (without its newline); nil when it is not one the simulator understands.
    static func parseHostLine(_ bytes: [UInt8]) -> SimHostMessage? {
        guard !bytes.isEmpty, let obj = (try? JSONSerialization.jsonObject(with: Data(bytes))) as? [String: Any] else { return nil }
        let id = obj["id"] as? Int
        let params = obj["params"] as? [String: Any]
        guard let method = obj["method"] as? String else {
            return obj["error"] != nil ? .error(id: id) : nil
        }
        switch method {
        case "initialize":
            guard let id = id else { return nil }
            return .initialize(id: id, requested: params?["protocol"] as? Int ?? 1)
        case "ping":
            guard let id = id else { return nil }
            return .ping(id: id)
        case "shutdown":
            guard let id = id else { return nil }
            return .shutdown(id: id)
        case "event":
            guard let type = params?["type"] as? String else { return nil }
            return .event(type: type, seq: params?["seq"] as? Int)
        case "rejected":
            return .rejected(seq: params?["seq"] as? Int, reason: params?["reason"] as? String ?? "")
        default:
            return nil
        }
    }
}
