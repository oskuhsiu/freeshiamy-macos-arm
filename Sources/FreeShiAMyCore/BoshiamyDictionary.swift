import CFreeShiAMyCore
import Foundation

final class FSDictBox: @unchecked Sendable {
    let ptr: OpaquePointer

    init(ptr: OpaquePointer) {
        self.ptr = ptr
    }

    deinit {
        fs_dict_free(ptr)
    }
}

func readStringList(_ list: inout FSStringList) -> [String] {
    var result: [String] = []
    result.reserveCapacity(Int(list.count))
    for i in 0..<list.count {
        var len = 0
        if let cstr = fs_strlist_get(&list, i, &len) {
            let buf = UnsafeBufferPointer(start: UnsafeRawPointer(cstr).assumingMemoryBound(to: UInt8.self), count: len)
            result.append(String(decoding: buf, as: UTF8.self))
        }
    }
    return result
}

public struct BoshiamyDictionary: Sendable {
    public enum LoadError: LocalizedError, Equatable {
        case emptyTable

        public var errorDescription: String? {
            "The input table contains no code and candidate rows."
        }
    }

    let box: FSDictBox

    public init(table: String, phonetics: String? = nil, simplified: String? = nil) throws {
        let ptr: OpaquePointer? = table.withCString { tPtr in
            let tLen = table.utf8.count
            func withOptCString<R>(_ s: String?, _ body: (UnsafePointer<CChar>?, Int) -> R) -> R {
                guard let s else { return body(nil, 0) }
                return s.withCString { body($0, s.utf8.count) }
            }
            return withOptCString(phonetics) { pPtr, pLen in
                withOptCString(simplified) { sPtr, sLen in
                    fs_dict_load_text(tPtr, tLen, pPtr, pLen, sPtr, sLen)
                }
            }
        }
        guard let ptr else { throw LoadError.emptyTable }
        self.box = FSDictBox(ptr: ptr)
    }

    public init(binaryFileURL url: URL) throws {
        guard let ptr = url.path.withCString({ fs_dict_load_fsdb_file($0) }) else {
            throw LoadError.emptyTable
        }
        self.box = FSDictBox(ptr: ptr)
    }

    var inputKeys: Set<Character> {
        var list = FSStringList()
        fs_strlist_init(&list)
        defer { fs_strlist_free(&list) }
        fs_dict_input_keys(box.ptr, &list)
        return Set(readStringList(&list).compactMap(\.first))
    }

    var maxCodeLength: Int {
        Int(fs_dict_max_code_length(box.ptr))
    }

    func exact(_ code: String) -> [String] {
        var list = FSStringList()
        fs_strlist_init(&list)
        defer { fs_strlist_free(&list) }
        code.withCString { fs_dict_exact(box.ptr, $0, code.utf8.count, &list) }
        return readStringList(&list)
    }

    func prefix(_ code: String) -> [String] {
        var list = FSStringList()
        fs_strlist_init(&list)
        defer { fs_strlist_free(&list) }
        code.withCString { fs_dict_prefix(box.ptr, $0, code.utf8.count, &list) }
        return readStringList(&list)
    }

    func wildcard(_ pattern: String) -> [String] {
        var list = FSStringList()
        fs_strlist_init(&list)
        defer { fs_strlist_free(&list) }
        pattern.withCString { fs_dict_wildcard(box.ptr, $0, pattern.utf8.count, &list) }
        return readStringList(&list)
    }

    func homophones(of value: String) -> [String] {
        var list = FSStringList()
        fs_strlist_init(&list)
        defer { fs_strlist_free(&list) }
        value.withCString { fs_dict_homophones(box.ptr, $0, value.utf8.count, &list) }
        return readStringList(&list)
    }

    func values(forPronunciation code: String, matchTone: Bool) -> [String] {
        var list = FSStringList()
        fs_strlist_init(&list)
        defer { fs_strlist_free(&list) }
        code.withCString { fs_dict_pronunciation(box.ptr, $0, code.utf8.count, matchTone, &list) }
        return readStringList(&list)
    }

    func simplified(_ value: String) -> String {
        let cap = value.utf8.count * 4 + 16
        var buf = [CChar](repeating: 0, count: cap)
        let n = value.withCString { cstr in
            fs_dict_simplified(box.ptr, cstr, value.utf8.count, &buf, cap)
        }
        return String(decoding: buf.prefix(n).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    public func codes(for value: String) -> [String] {
        var list = FSStringList()
        fs_strlist_init(&list)
        defer { fs_strlist_free(&list) }
        value.withCString { fs_dict_codes_for(box.ptr, $0, value.utf8.count, &list) }
        return readStringList(&list)
    }

    func shortestUniqueCode(for value: String) -> String? {
        var buf = [CChar](repeating: 0, count: 64)
        var len = 0
        let ok = value.withCString { cstr in
            fs_dict_shortest_unique_code(box.ptr, cstr, value.utf8.count, &buf, buf.count, &len)
        }
        guard ok else { return nil }
        return String(decoding: buf.prefix(len).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
