import CFreeShiAMyCore
import Foundation

private final class FSZhuyinBox {
    let dictBox: FSDictBox
    var raw = FSZhuyinLookup()

    init(dictBox: FSDictBox) {
        self.dictBox = dictBox
        fs_zhuyin_lookup_init(&raw, dictBox.ptr)
    }

    deinit {
        fs_zhuyin_lookup_free(&raw)
    }
}

public struct ZhuyinLookup {
    public enum Tone: Character, CaseIterable {
        case first = " "
        case second = "6"
        case third = "3"
        case fourth = "4"
        case neutral = "7"

        var cValue: FSZhuyinTone {
            switch self {
            case .first:   return FS_TONE_FIRST
            case .second:  return FS_TONE_SECOND
            case .third:   return FS_TONE_THIRD
            case .fourth:  return FS_TONE_FOURTH
            case .neutral: return FS_TONE_NEUTRAL
            }
        }

        init?(_ cValue: FSZhuyinTone) {
            switch cValue {
            case FS_TONE_FIRST:   self = .first
            case FS_TONE_SECOND:  self = .second
            case FS_TONE_THIRD:   self = .third
            case FS_TONE_FOURTH:  self = .fourth
            case FS_TONE_NEUTRAL: self = .neutral
            default:              return nil
            }
        }
    }

    public struct Candidate: Equatable {
        public let text: String
        public let pronunciations: [String]
        public let codes: [String]
    }

    private var box: FSZhuyinBox

    init(dictionary: BoshiamyDictionary) {
        self.box = FSZhuyinBox(dictBox: dictionary.box)
    }

    public var tone: Tone? {
        Tone(box.raw.tone)
    }

    public var syllable: String {
        var buf = [CChar](repeating: 0, count: 64)
        let n = fs_zhuyin_lookup_syllable(&box.raw, &buf, buf.count)
        return String(decoding: buf.prefix(n).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    public var candidates: [Candidate] {
        let count = box.raw.candidates.count
        var out: [Candidate] = []
        out.reserveCapacity(Int(count))
        var prons = FSStringList()
        var codes = FSStringList()
        fs_strlist_init(&prons)
        fs_strlist_init(&codes)
        defer {
            fs_strlist_free(&prons)
            fs_strlist_free(&codes)
        }
        for i in 0..<count {
            var len = 0
            guard let ptr = fs_strlist_get(&box.raw.candidates, i, &len) else { continue }
            let buf = UnsafeBufferPointer(start: UnsafeRawPointer(ptr).assumingMemoryBound(to: UInt8.self), count: len)
            let text = String(decoding: buf, as: UTF8.self)
            fs_zhuyin_lookup_candidate_pronunciations(&box.raw, i, &prons)
            fs_zhuyin_lookup_candidate_codes(&box.raw, i, &codes)
            out.append(Candidate(text: text, pronunciations: readStringList(&prons), codes: readStringList(&codes)))
        }
        return out
    }

    @discardableResult
    public mutating func input(_ text: String) -> Bool {
        text.withCString { fs_zhuyin_lookup_input(&box.raw, $0, text.utf8.count) }
    }

    @discardableResult
    public mutating func selectTone(_ tone: Tone) -> Bool {
        fs_zhuyin_lookup_select_tone(&box.raw, tone.cValue)
    }

    @discardableResult
    public mutating func backspace() -> Bool {
        fs_zhuyin_lookup_backspace(&box.raw)
    }
}
