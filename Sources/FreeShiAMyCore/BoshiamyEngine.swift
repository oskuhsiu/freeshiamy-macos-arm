import CFreeShiAMyCore
import Foundation

public enum OutputMode: String {
    case traditional, simplified, english

    var cValue: FSOutputMode {
        switch self {
        case .traditional: return FS_MODE_TRADITIONAL
        case .simplified:  return FS_MODE_SIMPLIFIED
        case .english:     return FS_MODE_ENGLISH
        }
    }

    init(_ cValue: FSOutputMode) {
        switch cValue {
        case FS_MODE_SIMPLIFIED: self = .simplified
        case FS_MODE_ENGLISH:    self = .english
        default:                 self = .traditional
        }
    }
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

    init(_ r: FSInputResult) {
        self.handled = r.handled
        self.rejected = r.rejected
        if r.has_committed, let ptr = r.committed {
            let buf = UnsafeBufferPointer(start: UnsafeRawPointer(ptr).assumingMemoryBound(to: UInt8.self), count: r.committed_len)
            self.committed = String(decoding: buf, as: UTF8.self)
        } else {
            self.committed = nil
        }
    }
}

private final class FSEngineBox {
    let dictBox: FSDictBox
    var raw = FSEngine()

    init(dictBox: FSDictBox) {
        self.dictBox = dictBox
        fs_engine_init(&raw, dictBox.ptr)
    }

    deinit {
        fs_engine_free(&raw)
    }
}

public struct BoshiamyEngine {
    public enum CodeAssistance: String {
        case off, practice, hints

        var cValue: FSCodeAssistance {
            switch self {
            case .off:      return FS_ASSIST_OFF
            case .practice: return FS_ASSIST_PRACTICE
            case .hints:    return FS_ASSIST_HINTS
            }
        }

        init(_ cValue: FSCodeAssistance) {
            switch cValue {
            case FS_ASSIST_PRACTICE: self = .practice
            case FS_ASSIST_HINTS:    self = .hints
            default:                 self = .off
            }
        }
    }

    public static let pageSize = Int(FS_PAGE_SIZE)

    private let dictionary: BoshiamyDictionary
    private var box: FSEngineBox

    public init(dictionary: BoshiamyDictionary) {
        self.dictionary = dictionary
        self.box = FSEngineBox(dictBox: dictionary.box)
    }

    public var code: String {
        withUnsafeBytes(of: box.raw.code) { rawBuf in
            let slice = rawBuf.prefix(box.raw.code_len)
            return String(decoding: slice, as: UTF8.self)
        }
    }

    public var candidates: [String] {
        readStringList(&box.raw.candidates)
    }

    public var page: Int { Int(box.raw.page) }
    public var highlightedIndex: Int { Int(box.raw.highlighted_index) }
    public var mode: OutputMode { OutputMode(box.raw.mode) }
    public var isFullWidth: Bool { box.raw.is_full_width }
    public var codeAssistance: CodeAssistance { CodeAssistance(box.raw.code_assistance) }
    public var isPracticing: Bool { codeAssistance == .practice }
    public var showsShortestCodeHints: Bool { codeAssistance == .hints }

    public var lastCodeHint: String? {
        guard box.raw.has_last_code_hint else { return nil }
        return withUnsafeBytes(of: box.raw.last_code_hint) { rawBuf in
            String(decoding: rawBuf.prefix(box.raw.last_code_hint_len), as: UTF8.self)
        }
    }

    public var pageCount: Int { Int(fs_engine_page_count(&box.raw)) }

    public var pageCandidates: [String] {
        let start = page * Self.pageSize
        let total = Int(box.raw.candidates.count)
        guard start < total else { return [] }
        let end = min(start + Self.pageSize, total)
        var out: [String] = []
        out.reserveCapacity(end - start)
        for i in start..<end {
            var len = 0
            if let ptr = fs_strlist_get(&box.raw.candidates, UInt32(i), &len) {
                let buf = UnsafeBufferPointer(start: UnsafeRawPointer(ptr).assumingMemoryBound(to: UInt8.self), count: len)
                out.append(String(decoding: buf, as: UTF8.self))
            }
        }
        return out
    }

    public var displayCode: String {
        var buf = [CChar](repeating: 0, count: 160)
        let n = fs_engine_display_code(&box.raw, &buf, buf.count)
        return String(decoding: buf.prefix(n).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    public func isKeyboardSelectable(_ pageIndex: Int) -> Bool {
        fs_engine_is_keyboard_selectable(&box.raw, Int32(pageIndex))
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
        let res = candidate.text.withCString { cstr in
            fs_engine_commit_zhuyin(&box.raw, cstr, candidate.text.utf8.count)
        }
        return InputResult(res)
    }

    public mutating func reset() {
        fs_engine_reset(&box.raw)
    }

    public mutating func setMode(_ mode: OutputMode) -> InputResult {
        InputResult(fs_engine_set_mode(&box.raw, mode.cValue))
    }

    public mutating func setCodeAssistance(_ mode: CodeAssistance) {
        fs_engine_set_code_assistance(&box.raw, mode.cValue)
    }

    public mutating func handle(_ key: InputKey) -> InputResult {
        let res: FSInputResult
        switch key {
        case .text(let s):
            res = s.withCString { fs_engine_handle(&box.raw, FS_KEY_TEXT, $0, s.utf8.count, 0) }
        case .literal(let s):
            res = s.withCString { fs_engine_handle(&box.raw, FS_KEY_LITERAL, $0, s.utf8.count, 0) }
        case .space:
            res = fs_engine_handle(&box.raw, FS_KEY_SPACE, nil, 0, 0)
        case .enter:
            res = fs_engine_handle(&box.raw, FS_KEY_ENTER, nil, 0, 0)
        case .rawCommit:
            res = fs_engine_handle(&box.raw, FS_KEY_RAW_COMMIT, nil, 0, 0)
        case .backspace:
            res = fs_engine_handle(&box.raw, FS_KEY_BACKSPACE, nil, 0, 0)
        case .escape:
            res = fs_engine_handle(&box.raw, FS_KEY_ESCAPE, nil, 0, 0)
        case .left:
            res = fs_engine_handle(&box.raw, FS_KEY_LEFT, nil, 0, 0)
        case .right:
            res = fs_engine_handle(&box.raw, FS_KEY_RIGHT, nil, 0, 0)
        case .up:
            res = fs_engine_handle(&box.raw, FS_KEY_UP, nil, 0, 0)
        case .down:
            res = fs_engine_handle(&box.raw, FS_KEY_DOWN, nil, 0, 0)
        case .pageUp:
            res = fs_engine_handle(&box.raw, FS_KEY_PAGE_UP, nil, 0, 0)
        case .pageDown:
            res = fs_engine_handle(&box.raw, FS_KEY_PAGE_DOWN, nil, 0, 0)
        case .firstPage:
            res = fs_engine_handle(&box.raw, FS_KEY_FIRST_PAGE, nil, 0, 0)
        case .toggleWidth:
            res = fs_engine_handle(&box.raw, FS_KEY_TOGGLE_WIDTH, nil, 0, 0)
        case .togglePractice:
            res = fs_engine_handle(&box.raw, FS_KEY_TOGGLE_PRACTICE, nil, 0, 0)
        case .toggleShortestCodeHints:
            res = fs_engine_handle(&box.raw, FS_KEY_TOGGLE_SHORTEST_HINTS, nil, 0, 0)
        case .select(let idx):
            res = fs_engine_handle(&box.raw, FS_KEY_SELECT, nil, 0, Int32(idx))
        }
        return InputResult(res)
    }
}
