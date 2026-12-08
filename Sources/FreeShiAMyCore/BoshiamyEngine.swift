public enum OutputMode: String {
    case traditional, simplified, english
}

public enum InputKey {
    case text(String)
    case literal(String)
    case space, enter, rawCommit, backspace, escape
    case left, right, up, down, pageUp, pageDown, firstPage
    case toggleWidth, togglePractice, toggleShortestCodeHints
    case select(Int)
}

public struct InputResult: Equatable {
    public let handled: Bool
    public let committed: String?
    public let rejected: Bool

    fileprivate init(handled: Bool = true, committed: String? = nil, rejected: Bool = false) {
        self.handled = handled
        self.committed = committed
        self.rejected = rejected
    }

    fileprivate static let passThrough = Self(handled: false)
    fileprivate static let consumed = Self()
    fileprivate static let invalid = Self(rejected: true)
}

public struct BoshiamyEngine {
    public enum CodeAssistance: String {
        case off, practice, hints
    }

    private enum Lookup {
        case composing
        case choosingHomophoneBase
        case enteringPronunciation
        case choosingHomophone
        case choosingPronunciation
    }

    public static let pageSize = 10
    private static let roots = Set("abcdefghijklmnopqrstuvwxyz,.'[]")
    private static let digits = Array("0123456789")
    private static let wildcardKeys = Set("[]*?")
    private static let selectionSuffixes = Array("vrsfwlcb")

    private let dictionary: BoshiamyDictionary
    private var lookup: Lookup = .composing
    private var selectableCount = 0
    private var matchedWildcard = false

    public private(set) var code = ""
    public private(set) var candidates: [String] = []
    public private(set) var page = 0
    public private(set) var highlightedIndex = -1
    public private(set) var mode: OutputMode = .traditional
    public private(set) var isFullWidth = false
    public private(set) var codeAssistance: CodeAssistance = .off
    public private(set) var lastCodeHint: String?

    public var isPracticing: Bool { codeAssistance == .practice }
    public var showsShortestCodeHints: Bool { codeAssistance == .hints }

    public init(dictionary: BoshiamyDictionary) {
        self.dictionary = dictionary
    }

    public var pageCount: Int {
        (candidates.count + Self.pageSize - 1) / Self.pageSize
    }

    public var pageCandidates: [String] {
        Array(candidates.dropFirst(pageStart).prefix(Self.pageSize))
    }

    public var displayCode: String {
        guard lookup == .enteringPronunciation || lookup == .choosingPronunciation else { return code }
        return "注音：" + ZhuyinKeyboard.display(normalizedCode.dropFirst(2))
    }

    public func isKeyboardSelectable(_ pageIndex: Int) -> Bool {
        (0..<Self.pageSize).contains(pageIndex) && pageStart + pageIndex < selectableCount
    }

    public func codes(for text: String) -> [String] {
        dictionary.codes(for: text)
    }

    public func values(forPronunciation code: String, matchTone: Bool) -> [String] {
        dictionary.values(forPronunciation: code, matchTone: matchTone)
    }

    public func makeZhuyinLookup() -> ZhuyinLookup {
        ZhuyinLookup(dictionary: dictionary)
    }

    public mutating func commitZhuyinCandidate(_ candidate: ZhuyinLookup.Candidate) -> InputResult {
        commit(candidate.text, hint: codeHint(for: candidate.text))
    }

    public mutating func reset() {
        code = ""
        lookup = .composing
        matchedWildcard = false
        lastCodeHint = nil
        show([], selectable: 0)
    }

    public mutating func setMode(_ mode: OutputMode) -> InputResult {
        guard mode != self.mode else { return .consumed }
        let raw = mode == .english ? rawText : nil
        self.mode = mode
        reset()
        return InputResult(committed: raw)
    }

    public mutating func setCodeAssistance(_ mode: CodeAssistance) {
        guard mode != codeAssistance else { return }
        codeAssistance = mode
        lastCodeHint = nil
    }

    public mutating func handle(_ key: InputKey) -> InputResult {
        switch key {
        case .text(let text):
            return input(text)
        case .literal(let text):
            return insertLiteral(text, alwaysHandle: mode != .english)
        case .space:
            return space()
        case .enter, .rawCommit:
            guard !code.isEmpty else { return .passThrough }
            let raw = rawText
            reset()
            return InputResult(committed: raw)
        case .backspace:
            guard !code.isEmpty else { return .passThrough }
            if lookup != .choosingHomophone && lookup != .choosingPronunciation {
                code.removeLast()
            }
            refresh()
            return .consumed
        case .escape:
            guard !code.isEmpty else { return .passThrough }
            reset()
            return .consumed
        case .left, .up:
            return moveHighlight(by: -1)
        case .right, .down:
            return moveHighlight(by: 1)
        case .pageUp:
            return changePage(to: page - 1)
        case .pageDown:
            return changePage(to: page + 1)
        case .firstPage:
            return changePage(to: 0)
        case .toggleWidth:
            isFullWidth.toggle()
            return .consumed
        case .togglePractice:
            setCodeAssistance(isPracticing ? .off : .practice)
            return .consumed
        case .toggleShortestCodeHints:
            setCodeAssistance(showsShortestCodeHints ? .off : .hints)
            return .consumed
        case .select(let index):
            return select(index, allowPreview: true)
        }
    }

    private var pageStart: Int { page * Self.pageSize }

    private var rawText: String? {
        code.isEmpty || lookup == .choosingHomophone || lookup == .choosingPronunciation ? nil : code
    }

    private mutating func input(_ text: String) -> InputResult {
        guard !text.isEmpty else { return .passThrough }
        if mode == .english { return insertLiteral(text) }

        let normalized = text.lowercased()
        guard normalized.count == 1, let key = normalized.first else { return insertLiteral(text) }
        if lookup == .enteringPronunciation {
            guard ZhuyinKeyboard.symbols[key] != nil else { return .invalid }
            return append(text, limit: 6)
        }
        if let digit = Self.digits.firstIndex(of: key) {
            guard !code.isEmpty else { return insertLiteral(text) }
            if let command = commandMode, digit == 0 { return setCommandMode(command) }
            if normalizedCode == ",,sp", digit == 0 { return togglePracticeCommand() }
            if selectableCount > 0 { return select(digit) }
            if !dictionary.prefix(normalizedCode + normalized).isEmpty {
                return append(text, limit: max(5, dictionary.maxCodeLength) + 1)
            }
            return .invalid
        }

        if lookup == .choosingHomophone || lookup == .choosingPronunciation { reset() }
        let isPronunciationPrefix = code == "'" && key == ";"
        let isRoot = Self.roots.contains(key) || Self.wildcardKeys.contains(key)
        let isImportedRoot = dictionary.inputKeys.contains(key) &&
            (!code.isEmpty || !dictionary.prefix(normalized).isEmpty)
        guard isPronunciationPrefix || isRoot || isImportedRoot else { return insertLiteral(text) }
        let lookupPrefix = code.hasPrefix("'") ? 1 : 0
        return append(text, limit: max(5, dictionary.maxCodeLength) + lookupPrefix)
    }

    private var normalizedCode: String { code.lowercased() }

    private var commandMode: OutputMode? {
        switch normalizedCode {
        case ",,t": return .traditional
        case ",,ct": return .simplified
        default: return nil
        }
    }

    private mutating func setCommandMode(_ mode: OutputMode) -> InputResult {
        self.mode = mode
        reset()
        return .consumed
    }

    private mutating func togglePracticeCommand() -> InputResult {
        reset()
        return handle(.togglePractice)
    }

    private mutating func append(_ text: String, limit: Int) -> InputResult {
        guard code.count < limit else { return .invalid }
        code += text
        refresh()
        return .consumed
    }

    private mutating func space() -> InputResult {
        guard !code.isEmpty else { return insertLiteral(" ") }
        if let command = commandMode { return setCommandMode(command) }
        if normalizedCode == ",,sp" { return togglePracticeCommand() }

        switch lookup {
        case .enteringPronunciation:
            let pronunciation = String(normalizedCode.dropFirst(2))
            let matchTone = pronunciation.last.map(ZhuyinKeyboard.toneKeys.contains) ?? false
            let values = dictionary.values(forPronunciation: pronunciation, matchTone: matchTone)
            guard !values.isEmpty else { return .invalid }
            lookup = .choosingPronunciation
            show(values, selectable: values.count)
            return .consumed
        case .choosingHomophone:
            return changePage(to: (page + 1) % pageCount)
        default:
            return select(highlightedIndex)
        }
    }

    private mutating func refresh() {
        lastCodeHint = nil
        lookup = .composing
        matchedWildcard = false
        var query = normalizedCode
        if query.hasPrefix("';") {
            lookup = .enteringPronunciation
            show([], selectable: 0)
            return
        }
        if query.hasPrefix("'"), query.count > 1, dictionary.exact(query).isEmpty {
            query.removeFirst()
            lookup = .choosingHomophoneBase
        }

        var exact = dictionary.exact(query)
        if exact.isEmpty && query.contains(where: Self.wildcardKeys.contains) {
            matchedWildcard = true
            let values = dictionary.wildcard(query)
            show(values, selectable: values.count)
            return
        }
        if exact.isEmpty, query.count > 1, let suffix = query.last,
           let index = Self.selectionSuffixes.firstIndex(of: suffix) {
            let base = dictionary.exact(String(query.dropLast()))
            if base.indices.contains(index + 1) { exact = [base[index + 1]] }
        }

        let exactValues = Set(exact)
        let previews = dictionary.prefix(query).filter { !exactValues.contains($0) }
        show(exact + previews, selectable: exact.count)
    }

    private mutating func show(_ values: [String], selectable: Int) {
        candidates = values
        selectableCount = selectable
        page = 0
        highlightedIndex = selectable > 0 ? 0 : -1
    }

    private mutating func changePage(to index: Int) -> InputResult {
        guard !candidates.isEmpty else { return code.isEmpty ? .passThrough : .invalid }
        page = min(max(index, 0), pageCount - 1)
        highlightedIndex = isKeyboardSelectable(0) ? 0 : -1
        return .consumed
    }

    private mutating func moveHighlight(by delta: Int) -> InputResult {
        guard isKeyboardSelectable(highlightedIndex) else { return code.isEmpty ? .passThrough : .invalid }
        let absoluteIndex = min(max(pageStart + highlightedIndex + delta, 0), selectableCount - 1)
        page = absoluteIndex / Self.pageSize
        highlightedIndex = absoluteIndex % Self.pageSize
        return .consumed
    }

    private mutating func select(_ index: Int, allowPreview: Bool = false) -> InputResult {
        guard (0..<Self.pageSize).contains(index), candidates.indices.contains(pageStart + index),
              allowPreview || isKeyboardSelectable(index) else { return .invalid }
        let value = candidates[pageStart + index]
        if lookup == .choosingHomophoneBase, isKeyboardSelectable(index), value.unicodeScalars.count == 1 {
            let values = dictionary.homophones(of: value)
            lookup = .choosingHomophone
            show(values.isEmpty ? [value] : values, selectable: max(values.count, 1))
            return .consumed
        }
        let isRootComposition = lookup == .composing && !matchedWildcard
        let isExactSelection = isRootComposition && isKeyboardSelectable(index)
        if isPracticing, isExactSelection, let hint = dictionary.codes(for: value).first, hint.count < code.count {
            lastCodeHint = hint
            return .invalid
        }
        let compareCodeLength = isRootComposition && (showsShortestCodeHints || isExactSelection)
        let hint = codeHint(for: value, shorterThan: compareCodeLength ? code.count : nil)
        return commit(value, hint: hint)
    }

    private func codeHint(for value: String, shorterThan length: Int? = nil) -> String? {
        guard showsShortestCodeHints else {
            return length == nil ? dictionary.codes(for: value).first : nil
        }
        guard let hint = dictionary.shortestUniqueCode(for: value) else { return nil }
        if let length, hint.count >= length { return nil }
        return hint
    }

    private mutating func commit(_ value: String, hint: String?) -> InputResult {
        let output = mode == .simplified ? dictionary.simplified(value) : value
        reset()
        lastCodeHint = hint
        return InputResult(committed: output)
    }

    private mutating func insertLiteral(_ text: String, alwaysHandle: Bool = false) -> InputResult {
        let raw = rawText
        if !code.isEmpty { reset() }
        if isFullWidth {
            let fullWidth = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
                switch scalar.value {
                case 0x20: return "　"
                case 0x21...0x7E: return UnicodeScalar(scalar.value + 0xFEE0) ?? scalar
                default: return scalar
                }
            }))
            return InputResult(committed: (raw ?? "") + fullWidth)
        }
        if alwaysHandle { return InputResult(committed: (raw ?? "") + text) }
        return InputResult(handled: false, committed: raw)
    }
}
