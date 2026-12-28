import Foundation
import TrueWhisper

/// RR-663: voice input from the microphone and the lips at once. Splits a
/// capture into phrases and decides for each which of the two it comes from.
/// The two texts are never mixed within a phrase.
///
/// | Microphone | Lips | Used |
/// |---|---|---|
/// | speech | moving, the texts broadly agree | microphone |
/// | no speech | moving | lips |
/// | speech | still, face in view | neither: someone else is talking |
/// | speech | face not in view | microphone |
/// | speech | moving, the texts clearly disagree | microphone when the mouth's movement follows the sound, else lips |
///
/// Pure: everything it needs is in `Evidence`. All times are seconds on one clock.
enum PhraseArbiter {
    /// Set from recorded speech; `BothRecordedSpeechTests` measures them.
    enum Threshold {
        /// Mouth movement above this counts as moving, as in the lip-reading
        /// service (docs/specs/lipread-pipeline.md, step 4).
        static let movement = 0.024
        /// A mouth moving in at most this share of the frames is still.
        static let stillShare = 0.15
        /// The mouth moves in at least this share of the frames of a silent
        /// stretch that counts as mouthing.
        static let mouthingShare = 0.6
        /// The face counts as in view when it is in this share of the frames.
        static let faceShare = 0.5
        /// Texts with at least this share of their words in common agree.
        static let agreement = 0.35
        /// Correlation of mouth movement and loudness from which the movement
        /// follows the sound.
        static let following = 0.2
        /// Speech is separated by at least this long without a word.
        static let wordGap = 0.6
        /// Words this far outside a phrase of the lips still belong to it.
        static let margin = 0.3
        /// Less speech than this beside a phrase of the lips is part of it, and
        /// is not enough to call the mouth still.
        static let shortSpeech = 1.0
        /// After mouthing this long without a sound, or before, the speech in
        /// the same movement is a phrase of its own.
        static let mouthing = 1.0
    }

    struct Word: Equatable {
        var text: String
        var start: Double
        var end: Double
        var middle: Double { (start + end) / 2 }
    }

    struct Mouth: Equatable {
        var time: Double
        /// As `MouthMovement` measures it; nil without a face.
        var movement: Double?
    }

    struct Loudness: Equatable {
        var time: Double
        var level: Float
    }

    /// A phrase as the lip-reading service found it.
    struct LipPhrase: Equatable {
        var id: Int
        var start: Double
        var end: Double
        var text: String
        var isFinal: Bool
    }

    struct Evidence {
        var words: [Word] = []
        var loudness: [Loudness] = []
        var mouth: [Mouth] = []
        var lips: [LipPhrase] = []
        /// False when the lip-reading model will give no text, so that nothing waits for it.
        var lipsCanBeRead = true
        /// Words said more quietly than this are not speech.
        var minimumLevel: Float = 0
    }

    enum Source: String { case microphone, lips, neither }

    enum Reason: String {
        case textsAgree = "texts agree"
        case noSpeech = "no speech"
        case mouthStill = "mouth still"
        case faceNotInView = "face not in view"
        case mouthMoving = "mouth moving"
        case nothingRead = "nothing read from the lips"
        case movementFollowsSound = "texts disagree, movement follows the sound"
        case movementIgnoresSound = "texts disagree, movement does not follow the sound"
    }

    struct Phrase: Equatable {
        var start: Double
        var end: Double
        var source: Source
        var reason: Reason
        /// Empty when nothing is used.
        var text: String
        /// No text still to come from the lips can change the decision.
        var isSettled: Bool
    }

    // MARK: - Deciding

    /// The phrases in the order they were made.
    static func decide(_ evidence: Evidence) -> [Phrase] {
        // One that turned out to say nothing was only a twitch.
        let lips = evidence.lips.filter { !($0.isFinal && $0.text.isEmpty) }.sorted { $0.start < $1.start }
        var (spoken, loose) = assign(evidence.words, to: lips)
        spoken = spoken.map { heard($0, evidence) ? $0 : [] }
        let read = zip(lips, spoken).map { decide($0, words: $1, evidence) }
        let beside = loose.filter { heard($0, evidence) }.map { decide(speech: $0, evidence) }
        return (read + beside).sorted { $0.start < $1.start }
    }

    static func text(of phrases: [Phrase]) -> String {
        phrases.map(\.text).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func decide(_ phrase: LipPhrase, words: [Word], _ evidence: Evidence) -> Phrase {
        func result(_ source: Source, _ reason: Reason, settled: Bool) -> Phrase {
            Phrase(start: phrase.start, end: phrase.end, source: source, reason: reason,
                   text: source == .microphone ? text(words) : phrase.text, isSettled: settled)
        }
        guard !words.isEmpty else { return result(.lips, .noSpeech, settled: phrase.isFinal) }
        if agreement(text(words), phrase.text) >= Threshold.agreement {
            return result(.microphone, .textsAgree, settled: true)
        }
        // Too short to tell counts as following: the microphone is the more accurate.
        if following(from: phrase.start, to: phrase.end, evidence) ?? 1 >= Threshold.following {
            return result(.microphone, .movementFollowsSound, settled: true)
        }
        guard !phrase.text.isEmpty else {
            return result(.microphone, .nothingRead, settled: !evidence.lipsCanBeRead)
        }
        return result(.lips, .movementIgnoresSound, settled: phrase.isFinal)
    }

    /// Speech while the lips made no phrase.
    private static func decide(speech words: [Word], _ evidence: Evidence) -> Phrase {
        let (start, end) = (words[0].start, words[words.count - 1].end)
        let (source, reason): (Source, Reason)
        switch mouthShares(from: start, to: end, evidence.mouth) {
        case let (face, _) where face < Threshold.faceShare:
            (source, reason) = (.microphone, .faceNotInView)
        case let (_, moving) where moving <= Threshold.stillShare:
            (source, reason) = (.neither, .mouthStill)
        default:
            (source, reason) = (.microphone, .mouthMoving)
        }
        return Phrase(start: start, end: end, source: source, reason: reason,
                      text: source == .microphone ? text(words) : "", isSettled: true)
    }

    /// The words of each phrase of the lips, and the speech outside them, run by run.
    private static func assign(_ words: [Word], to lips: [LipPhrase]) -> (spoken: [[Word]], loose: [[Word]]) {
        var spoken = [[Word]](repeating: [], count: lips.count)
        var loose: [[Word]] = []
        /// The phrase of the word before, or nil when that was loose.
        var previous: (index: Int?, end: Double)?
        for word in words.sorted(by: { $0.start < $1.start }) {
            let near = lips.indices.min { distance(word, lips[$0]) < distance(word, lips[$1]) }
            if let near, distance(word, lips[near]) <= Threshold.margin {
                spoken[near].append(word)
                previous = (near, word.end)
                continue
            }
            if let last = previous, last.index == nil, word.start - last.end < Threshold.wordGap {
                loose[loose.count - 1].append(word)
            } else {
                loose.append([word])
            }
            previous = (nil, word.end)
        }
        // A little speech that runs on from a phrase, or into one, belongs to it.
        loose = loose.filter { run in
            let (start, end) = (run[0].start, run[run.count - 1].end)
            guard end - start < Threshold.shortSpeech else { return true }
            let owner = spoken.indices.first { index in
                spoken[index].contains { abs($0.start - end) < Threshold.wordGap || abs(start - $0.end) < Threshold.wordGap }
            }
            guard let owner else { return true }
            spoken[owner] = (spoken[owner] + run).sorted { $0.start < $1.start }
            return false
        }
        return (spoken, loose)
    }

    private static func distance(_ word: Word, _ phrase: LipPhrase) -> Double {
        max(0, phrase.start - word.middle, word.middle - phrase.end)
    }

    /// Whether the words are more than what a recogniser makes of silence.
    private static func heard(_ words: [Word], _ evidence: Evidence) -> Bool {
        guard let first = words.first, let last = words.last, TranscriptFilter.meaningfulText(text(words)) != nil else { return false }
        guard evidence.minimumLevel > 0 else { return true }
        return evidence.loudness.contains { $0.time >= first.start && $0.time <= last.end && $0.level >= evidence.minimumLevel }
    }

    private static func text(_ words: [Word]) -> String { words.map(\.text).joined(separator: " ") }

    // MARK: - Changing from speaking to mouthing

    /// Where the phrase in progress goes from speaking to mouthing or back, so
    /// that it can be ended there and each part come from its own source. Nil
    /// while it does not. The microphone's words are known up to `heardUntil`.
    static func change(in phrase: LipPhrase, heardUntil: Double, _ evidence: Evidence) -> Double? {
        let spoken = assign(evidence.words, to: [phrase]).spoken[0]
        guard heard(spoken, evidence), let first = spoken.first else { return nil }
        // The service keeps up to 0.48 s from before the mouth moved.
        var silentFrom = phrase.start + 0.48
        for (index, word) in ([first] + spoken.dropFirst()).enumerated() {
            if isMouthing(from: silentFrom, to: word.start, evidence.mouth) {
                let cut = index == 0 ? word.start - 0.1 : silentFrom
                return isOwn(speech: index == 0 ? spoken : Array(spoken[..<index]), in: phrase, evidence) ? cut : nil
            }
            silentFrom = word.end + 0.1
        }
        guard isMouthing(from: silentFrom, to: min(heardUntil, phrase.end), evidence.mouth), isOwn(speech: spoken, in: phrase, evidence) else { return nil }
        return silentFrom
    }

    private static func isMouthing(from start: Double, to end: Double, _ mouth: [Mouth]) -> Bool {
        guard end - start >= Threshold.mouthing else { return false }
        let shares = mouthShares(from: start, to: end, mouth)
        return shares.face >= Threshold.faceShare && shares.moving >= Threshold.mouthingShare
    }

    /// Someone else's speech does not divide what the user mouths meanwhile.
    private static func isOwn(speech words: [Word], in phrase: LipPhrase, _ evidence: Evidence) -> Bool {
        guard let first = words.first, let last = words.last else { return false }
        let (heard, read) = (normalized(text(words)), normalized(phrase.text))
        if Double(inCommon(heard, read)) >= Threshold.agreement * Double(max(heard.count, 1)) { return true }
        return following(from: first.start, to: last.end, evidence) ?? 1 >= Threshold.following
    }

    // MARK: - Measuring

    /// The share of the frames with a face, and of those the share with a moving mouth.
    static func mouthShares(from start: Double, to end: Double, _ mouth: [Mouth]) -> (face: Double, moving: Double) {
        let frames = mouth.filter { $0.time >= start && $0.time <= end }
        let faces = frames.compactMap(\.movement)
        guard !faces.isEmpty else { return (0, 0) }
        let moving = faces.filter { $0 > Threshold.movement }.count
        return (Double(faces.count) / Double(frames.count), Double(moving) / Double(faces.count))
    }

    /// The share of words two texts have in common, in the same order: 1 when
    /// they are the same, 0 when nothing matches or one is empty.
    static func agreement(_ a: String, _ b: String) -> Double {
        let (a, b) = (normalized(a), normalized(b))
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        return 2 * Double(inCommon(a, b)) / Double(a.count + b.count)
    }

    /// How many words are in both, in the same order.
    private static func inCommon(_ a: [String], _ b: [String]) -> Int {
        var row = [Int](repeating: 0, count: b.count + 1)
        for x in a {
            var diagonal = 0
            for (j, y) in b.enumerated() {
                let above = row[j + 1]
                row[j + 1] = x == y ? diagonal + 1 : max(above, row[j])
                diagonal = above
            }
        }
        return row[b.count]
    }

    private static func normalized(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .split { !($0.isLetter || $0.isNumber || $0 == "'") }.map(String.init)
    }

    /// How well the mouth's movement follows the loudness: their correlation
    /// at 25 steps a second, both smoothed over 0.28 s. Nil when there is too
    /// little to tell.
    static func following(from start: Double, to end: Double, _ evidence: Evidence) -> Double? {
        let step = 0.04
        let count = Int((end - start) / step)
        guard count >= 20 else { return nil }
        var movement = [(sum: Double, count: Double)](repeating: (0, 0), count: count)
        var loudness = movement
        func add(_ value: Double, at time: Double, to steps: inout [(sum: Double, count: Double)]) {
            let index = Int(((time - start) / step).rounded(.down))
            guard steps.indices.contains(index) else { return }
            steps[index].sum += value
            steps[index].count += 1
        }
        for frame in evidence.mouth { if let value = frame.movement { add(value, at: frame.time, to: &movement) } }
        for sample in evidence.loudness { add(log10(max(Double(sample.level), 1e-4)), at: sample.time, to: &loudness) }
        var pairs: [(Double, Double)] = []
        for index in 0..<count {
            let window = max(0, index - 3)...min(count - 1, index + 3)
            let a = window.reduce((0, 0)) { ($0.0 + movement[$1].sum, $0.1 + movement[$1].count) }
            let b = window.reduce((0, 0)) { ($0.0 + loudness[$1].sum, $0.1 + loudness[$1].count) }
            if a.1 > 0, b.1 > 0 { pairs.append((a.0 / a.1, b.0 / b.1)) }
        }
        guard pairs.count >= 20 else { return nil }
        let n = Double(pairs.count)
        let mean = (pairs.reduce(0) { $0 + $1.0 } / n, pairs.reduce(0) { $0 + $1.1 } / n)
        var (xx, yy, xy) = (0.0, 0.0, 0.0)
        for (x, y) in pairs {
            xx += (x - mean.0) * (x - mean.0)
            yy += (y - mean.1) * (y - mean.1)
            xy += (x - mean.0) * (y - mean.1)
        }
        return xx > 0 && yy > 0 ? xy / (xx * yy).squareRoot() : 0
    }
}

/// How much the mouth has moved in the last 0.19 s, relative to the distance
/// between the eyes: the lip-reading service's own measure (`Capture::motion`
/// in rust/relay-lipread), so both mean the same by a moving mouth.
struct MouthMovement {
    private var samples: [(time: Double, opening: Double, width: Double)] = []

    /// Nil without a face.
    mutating func add(_ anchors: FaceAnchors?, at time: Double) -> Double? {
        guard let anchors else { return nil }
        if let last = samples.last, time - last.time > 0.35 { samples = [] }
        let span = max(anchors.eyeDistance, 1)
        samples.append((time, anchors.lipOpening / span, anchors.mouthWidth / span))
        while samples.count > 12 || samples[0].time < time - 0.19 { samples.removeFirst() }
        guard samples.count >= 3 else { return 0 }
        func range(_ values: [Double]) -> Double { values.max()! - values.min()! }
        return max(range(samples.map(\.opening)), 0.58 * range(samples.map(\.width)))
    }
}
