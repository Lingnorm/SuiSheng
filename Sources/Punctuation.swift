import Foundation

/// Keep clicks separate from the recognizer's changing transcript. Anchor
/// them to graphemes, ignoring spaces and punctuation that speech can revise.
struct ManualEdits {
    private struct Boundary {
        let originalEnding: String
        var keys: [PaletteKey] = []

        func apply(to output: inout String) {
            output += originalEnding
            for key in keys { ManualEdits.apply(key, to: &output) }
        }
    }

    private var edits: [Int: Boundary] = [:]
    var isEmpty: Bool { edits.isEmpty }

    private static func isText(_ character: Character) -> Bool {
        !character.isWhitespace && !"，。？！,.?!".contains(character)
    }

    mutating func choose(_ key: PaletteKey, after speech: String) {
        let visible = applying(to: speech)
        guard key != .deleteBackward || !visible.isEmpty else { return }
        let index = speech.count(where: Self.isText)
        if edits[index] == nil {
            // Snapshot the punctuation that was actually visible. If ASR
            // later drops a period the user erased, keep the preceding word.
            let suffix = visible.reversed().prefix { !Self.isText($0) }
            edits[index] = Boundary(originalEnding: String(suffix.reversed()))
        }
        edits[index]?.keys.append(key)
    }

    func applying(to speech: String) -> String {
        guard !isEmpty else { return speech }
        var index = 0
        var output = ""
        edits[0]?.apply(to: &output)
        var separator: Character?
        for character in speech {
            if Self.isText(character) {
                if let separator { output.append(separator) }
                separator = nil
                output.append(character)
                index += 1
                edits[index]?.apply(to: &output)
            } else if edits[index] == nil {
                output.append(character)
            } else if character.isWhitespace && output.last?.isWhitespace == false {
                // Keep a separator between words, without reintroducing a
                // deleted trailing space or doubling a manual one.
                separator = character
            }
        }
        // A shorter final result can lose the last anchor. Preserve its
        // explicit suffix but never delete an earlier word in its place.
        if edits[index] == nil, let last = edits.keys.max(), last > index {
            var suffix = ""
            edits[last]?.apply(to: &suffix)
            if let first = suffix.first, !first.isWhitespace { Self.stripEnding(&output) }
            output += suffix
        }
        return output
    }

    private static func stripEnding(_ output: inout String) {
        while let last = output.last, !isText(last) { output.removeLast() }
    }

    private static func apply(_ key: PaletteKey, to output: inout String) {
        switch key {
        case .space: output.append(" ")
        case .deleteBackward:
            if !output.isEmpty { output.removeLast() }
        case .mark(let mark):
            stripEnding(&output)
            output += mark.rawValue
        }
    }

    static func ending(_ text: String, with key: PaletteKey) -> String {
        var output = text
        apply(key, to: &output)
        return output
    }
}
