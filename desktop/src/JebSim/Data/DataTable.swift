// A plain-data table a registered system reads: named rows of named numbers. A rule change that only changes numbers is a
// data edit here, not a code change in a system.

import Foundation

public struct DataTable: Equatable {
    public struct Row: Equatable {
        public let id: String
        public let values: [String: Int]
        public init(_ id: String, _ values: [String: Int]) { self.id = id; self.values = values }
    }
    public let name: String
    public let rows: [Row]
    public init(name: String, rows: [Row]) { self.name = name; self.rows = rows }
}
