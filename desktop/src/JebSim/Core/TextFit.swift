// How a line of text wraps into the bubble: the stage owns the policy (the width, the font), the sim only asks.

import Foundation

public protocol TextFit {
    /// The line wrapped to the bubble's lines (at most two; a word too long is cut with two dots).
    func lines(_ s: String) -> [String]
}
