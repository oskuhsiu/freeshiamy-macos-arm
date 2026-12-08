enum ZhuyinKeyboard {
    static let initialKeys = "1qaz2wsxedcrfv5tgbyhn"
    static let medialKeys = "ujm"
    static let finalKeys = "8ik,9ol.0p;/-"
    static let toneKeys = "6347"
    static let symbols = Dictionary(uniqueKeysWithValues: zip(
        initialKeys + medialKeys + finalKeys + toneKeys,
        "ㄅㄆㄇㄈㄉㄊㄋㄌㄍㄎㄏㄐㄑㄒㄓㄔㄕㄖㄗㄘㄙㄧㄨㄩㄚㄛㄜㄝㄞㄟㄠㄡㄢㄣㄤㄥㄦˊˇˋ˙"
    ))
    static let keysBySymbol = Dictionary(uniqueKeysWithValues: symbols.map { ($0.value, $0.key) } + [("ˉ", " ")])

    static func display(_ keys: some Sequence<Character>) -> String {
        var result = keys.compactMap { symbols[$0] }
        if result.last == "˙" {
            result.removeLast()
            result.insert("˙", at: 0)
        }
        return String(result)
    }
}

public struct ZhuyinLookup {
    public enum Tone: Character, CaseIterable {
        case first = " "
        case second = "6"
        case third = "3"
        case fourth = "4"
        case neutral = "7"

        fileprivate var suffix: String {
            self == .first ? "" : String(rawValue)
        }
    }

    public struct Candidate: Equatable {
        public let text: String
        public let pronunciations: [String]
        public let codes: [String]
    }

    private let dictionary: BoshiamyDictionary
    private var initial: Character?
    private var medial: Character?
    private var final: Character?

    public private(set) var tone: Tone?
    public private(set) var candidates: [Candidate] = []

    init(dictionary: BoshiamyDictionary) {
        self.dictionary = dictionary
    }

    public var syllable: String {
        ZhuyinKeyboard.display(syllableCode + (tone?.suffix ?? ""))
    }

    private var syllableCode: String {
        String([initial, medial, final].compactMap { $0 })
    }

    @discardableResult
    public mutating func input(_ text: String) -> Bool {
        let normalized = text.lowercased()
        guard normalized.count == 1, let character = normalized.first else { return false }
        let key = ZhuyinKeyboard.keysBySymbol[character] ?? character
        if let tone = Tone(rawValue: key) { return selectTone(tone) }

        if ZhuyinKeyboard.initialKeys.contains(key) {
            initial = key
        } else if ZhuyinKeyboard.medialKeys.contains(key) {
            medial = key
        } else if ZhuyinKeyboard.finalKeys.contains(key) {
            final = key
        } else {
            return false
        }

        refreshCandidates()
        return true
    }

    @discardableResult
    public mutating func selectTone(_ tone: Tone) -> Bool {
        guard !syllableCode.isEmpty else { return false }
        self.tone = tone
        refreshCandidates()
        return true
    }

    @discardableResult
    public mutating func backspace() -> Bool {
        if tone != nil {
            tone = nil
        } else if final != nil {
            final = nil
        } else if medial != nil {
            medial = nil
        } else if initial != nil {
            initial = nil
        } else {
            return false
        }

        refreshCandidates()
        return true
    }

    private mutating func refreshCandidates() {
        let base = syllableCode
        guard !base.isEmpty else {
            candidates = []
            return
        }

        let values = dictionary.values(forPronunciation: base + (tone?.suffix ?? ""), matchTone: tone != nil)
        let matchingTones = tone.map { [$0] } ?? Tone.allCases
        var pronunciations: [String: [String]] = [:]
        for matchingTone in matchingTones {
            let reading = base + matchingTone.suffix
            let display = ZhuyinKeyboard.display(reading)
            for value in dictionary.values(forPronunciation: reading, matchTone: true) {
                pronunciations[value, default: []].append(display)
            }
        }
        candidates = values.map { value in
            Candidate(text: value, pronunciations: pronunciations[value] ?? [], codes: dictionary.codes(for: value))
        }
    }
}
