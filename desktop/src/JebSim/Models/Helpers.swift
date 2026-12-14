import Foundation

/// The band's string hash (pixel-scene.ts hashOf).
public func hashOf(_ s: String) -> UInt32 {
    var h: UInt32 = 0
    for u in s.utf16 { h = h &* 31 &+ UInt32(u) }
    return h
}

/// The words wrapped to at most two lines of `chars`; a word too long is cut with two dots.
public func bubbleLines(_ line: String, chars: Int) -> [String] {
    var queue = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).map(String.init)
    let cut = { (word: String) in String(word.prefix(max(0, chars - 2))) + ".." }
    var lines = [""]
    while !queue.isEmpty {
        let word = queue.removeFirst()
        let current = lines[lines.count - 1]
        if lines.count == 1 && current.isEmpty && word.count > chars {
            lines[0] = String(word.prefix(chars))
            queue.insert(String(word.dropFirst(chars)), at: 0)
            lines.append("")
            continue
        }
        let next = current.isEmpty ? word : "\(current) \(word)"
        if next.count <= chars {
            lines[lines.count - 1] = next
        } else if lines.count < 2 {
            lines.append(word.count > chars ? cut(word) : word)
            if word.count > chars { break }
        } else if current.isEmpty {
            lines[1] = cut(word)
            break
        } else {
            let kept = current.count + 2 <= chars ? current : String(current.prefix(chars - 2))
            lines[1] = kept.trimmingCharacters(in: .whitespaces) + ".."
            break
        }
    }
    return lines.filter { !$0.isEmpty }
}
