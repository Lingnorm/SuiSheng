import Foundation

/// Keep the recognizer's volatile text separate from explicit clicks. Anchor
/// marks to graphemes, ignoring whitespace and punctuation that can be revised
/// between partial and final results. A second choice corrects the same mark.
struct ManualPunctuation {
    private var choices: [Int: PunctuationMark] = [:]
    var isEmpty: Bool { choices.isEmpty }

    private static func isText(_ character: Character) -> Bool {
        !character.isWhitespace && !"，。？！,.?!".contains(character)
    }

    mutating func choose(_ mark: PunctuationMark, after speech: String) {
        let index = speech.count(where: Self.isText)
        choices[index] = mark
    }

    func applying(to speech: String) -> String {
        guard !choices.isEmpty else { return speech }
        var index = 0
        var output = choices[0]?.rawValue ?? ""
        for character in speech {
            if Self.isText(character) {
                output.append(character)
                index += 1
                if let mark = choices[index] { output += mark.rawValue }
            } else if choices[index] == nil || character.isWhitespace {
                output.append(character)
            }
        }
        // A final recognition result can be shorter than its last preview.
        if choices[index] == nil, let last = choices.keys.max(), last > index, let mark = choices[last] {
            return Self.ending(output, with: mark)
        }
        return Transcript.clean(output)
    }

    static func ending(_ text: String, with mark: PunctuationMark) -> String {
        var output = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = output.last, "，。？！,.?!".contains(last) { output.removeLast() }
        return Transcript.clean(output + mark.rawValue)
    }
}
