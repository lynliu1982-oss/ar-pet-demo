import Foundation

struct VoiceFragment: Equatable {
    let text: String
    let final: Bool
    let begin: Double
    let end: Double
}

struct VoiceUpdate {
    let fragments: [VoiceFragment]
    // The legacy recognizer returns a revised snapshot of all its timed words.
    let cumulative: Bool
}

// One utterance at a time. Results are merged by audio time, not by when the
// callback arrives or by a fragile string prefix from a prior partial result.
struct VoiceUtterance {
    private(set) var parts: [VoiceFragment] = []
    private(set) var consumedThrough = -1.0
    private var lastCommitted = ""

    var text: String { parts.sorted { $0.begin < $1.begin }.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines) }
    var isEmpty: Bool { text.isEmpty }
    var isFinal: Bool { !parts.isEmpty && parts.allSatisfy(\.final) }
    private static func overlap(_ a: VoiceFragment, _ b: VoiceFragment) -> Bool {
        min(a.end,b.end) - max(a.begin,b.begin) > 0.015 || abs(a.begin-b.begin) < 0.025
    }
    // Remove an overlapping known prefix only if the actual words agree.
    // Ignore formatting punctuation, whitespace and case, not spoken letters.
    private static func suffix(_ text: String, after prefix: String) -> String? {
        func relevant(_ c: Character) -> Bool { c.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) } }
        let expected = Array(prefix.filter(relevant).lowercased())
        guard !expected.isEmpty else { return text }
        var i = text.startIndex
        var index = 0
        while i < text.endIndex && index < expected.count {
            let char = text[i]
            i = text.index(after: i)
            if !relevant(char) { continue }
            guard String(char).lowercased() == String(expected[index]) else { return nil }
            index += 1
        }
        guard index == expected.count else { return nil }
        while i < text.endIndex && !relevant(text[i]) { i = text.index(after: i) }
        return String(text[i...])
    }

    mutating func accept(_ update: VoiceUpdate) -> Bool {
        let before = parts
        let incoming = update.fragments.filter {
            $0.begin.isFinite && $0.end.isFinite && $0.end >= $0.begin &&
            $0.end > consumedThrough + 0.02 && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if update.cumulative {
            // Use segment timestamps to exclude already executed words even
            // when Apple's earlier transcript changes punctuation or wording.
            parts = incoming.filter { $0.begin >= consumedThrough - 0.03 }.sorted { $0.begin < $1.begin }
            return parts != before
        }
        for incomingPart in incoming {
            var item = incomingPart
            if item.begin < consumedThrough - 0.03 {
                guard let tail = Self.suffix(item.text,after:lastCommitted), !tail.isEmpty else { continue }
                item = VoiceFragment(text:tail,final:item.final,begin:consumedThrough,end:item.end)
            }
            // A final segment can cover the first portion of a provisional
            // segment. Keep its recognizable unfinalized tail.
            if item.final {
                let replaced = parts.filter { Self.overlap($0,item) }
                parts.removeAll { Self.overlap($0,item) }
                parts.append(item)
                for provisional in replaced where !provisional.final && provisional.end > item.end + 0.02 && provisional.begin <= item.begin + 0.05 {
                    if let tail = Self.suffix(provisional.text,after:item.text), !tail.isEmpty {
                        parts.append(VoiceFragment(text:tail,final:false,begin:item.end,end:provisional.end))
                    }
                }
            } else {
                // Revisions replace old provisional ranges, but don't overwrite
                // finalized words or duplicate their prefix in a longer result.
                let finalized = parts.filter { $0.final && Self.overlap($0,item) }.sorted { $0.begin < $1.begin }
                if let last = finalized.last {
                    guard item.end > last.end + 0.02,
                          let tail = Self.suffix(item.text,after:finalized.map(\.text).joined(separator:" ")),
                          !tail.isEmpty else { continue }
                    item = VoiceFragment(text:tail,final:false,begin:last.end,end:item.end)
                }
                parts.removeAll { !$0.final && Self.overlap($0,item) }
                parts.append(item)
            }
        }
        parts.sort { $0.begin < $1.begin }
        return parts != before
    }

    mutating func commit() -> String? {
        let phrase = text
        guard !phrase.isEmpty else { return nil }
        consumedThrough = max(consumedThrough,parts.map(\.end).max() ?? consumedThrough)
        lastCommitted = phrase
        parts.removeAll(keepingCapacity:true)
        return phrase
    }
}

// No action is dispatched from a partial-result callback. A brief ASR silence
// alone is not enough if microphone audio still has speech-like energy.
struct VoiceEndpoint {
    private(set) var lastSpeech = -Double.infinity
    private(set) var lastRevision = -Double.infinity
    mutating func speech(at time: Double) { if time.isFinite { lastSpeech = max(lastSpeech,time) } }
    mutating func revision(at time: Double) { if time.isFinite { lastRevision = max(lastRevision,time) } }
    // Silence and transcript settling are separate timers. Do not restart the
    // entire silence window when a late ASR revision arrives.
    static let silence: Double = 0.68
    static let nameSilence: Double = 0.95
    static let revisionSettle: Double = 0.18
    func ready(at time: Double, nameOnly: Bool = false) -> Bool {
        guard lastRevision.isFinite else { return false }
        let quiet = nameOnly ? Self.nameSilence : Self.silence
        // When the energy probe has no usable activity, use conservative
        // text-revision timing rather than assuming silence.
        if !lastSpeech.isFinite { return time - lastRevision >= quiet }
        return time - lastSpeech >= quiet && time - lastRevision >= Self.revisionSettle
    }
    mutating func reset() { self = Self() }
}
