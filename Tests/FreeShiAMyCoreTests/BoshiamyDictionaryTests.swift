import Foundation
import Testing
@testable import FreeShiAMyCore

struct BoshiamyDictionaryTests {
    @Test
    func testStandardCINPreservesCandidateOrderAndKeepsMetadataOut() throws {
        let dictionary = try BoshiamyDictionary(table: """
        \u{FEFF}%gen_inp
        %ename Example
        %keyname begin
        a Ａ
        %keyname end
        %chardef begin
        # table comment
        abc 長字碼
        A 首選
        ab 同字
        a 同字
        a 首選
        az 有 空 格
        aa 𠀀
        #a ＃
        %chardef end
        foo ignored
        """)

        #expect(dictionary.exact("a") == ["首選", "同字"])
        #expect(dictionary.prefix("A") == ["首選", "同字", "長字碼", "有 空 格", "𠀀"])
        #expect(dictionary.exact("az") == ["有 空 格"])
        #expect(dictionary.exact("#a") == ["＃"])
        #expect(dictionary.exact("foo").isEmpty)
        #expect(dictionary.codes(for: "同字") == ["a", "ab"])
        #expect(dictionary.codes(for: "𠀀") == ["aa"])
        #expect(dictionary.maxCodeLength == 3)
        #expect(dictionary.inputKeys == Set("#abcz"))
    }

    @Test
    func testDesktopWildcardsKeepTableCodeOrder() throws {
        let dictionary = try BoshiamyDictionary(table: """
        abcz 補
        b 八
        a 啊
        ab 阿
        axb 甲
        ac 次
        ab 乙
        zz 末
        """)

        #expect(dictionary.wildcard("A[B") == ["阿", "乙", "甲"])
        #expect(dictionary.wildcard("a*b") == ["阿", "乙", "甲"])
        #expect(dictionary.wildcard("a]b") == ["甲"])
        #expect(dictionary.wildcard("a?b") == ["甲"])
        #expect(dictionary.wildcard("a[") == ["補", "啊", "阿", "乙", "甲", "次"])
        #expect(dictionary.wildcard("[b[") == ["補", "八", "阿", "乙", "甲"])
        #expect(dictionary.wildcard("]") == ["八", "啊"])
        #expect(dictionary.wildcard("a]]]]b").isEmpty)
    }

    @Test
    func testPhoneticsAndSimplifiedConversion() throws {
        let dictionary = try BoshiamyDictionary(
            table: "a 妳\nb 你\nc 𠀀\nd 臺灣",
            phonetics: """
            su3 你
            su6 尼
            su3 妳
            su3 妳
            su3 𠀀 # comment
            su3 多字
            su06 娘
            su4 逆
            2k 的
            2k7 地
            """,
            simplified: "臺\t台 檯\n灣\t湾\n𠀀\t𠀁\n"
        )

        #expect(dictionary.homophones(of: "妳") == ["妳", "你", "𠀀"])
        #expect(dictionary.homophones(of: "臺灣") == ["臺灣"])
        #expect(dictionary.values(forPronunciation: "SU3", matchTone: true) == ["你", "妳", "𠀀"])
        #expect(dictionary.values(forPronunciation: "su3", matchTone: false) == ["你", "尼", "妳", "𠀀", "逆"])
        #expect(dictionary.values(forPronunciation: "2k", matchTone: true) == ["的"])
        #expect(dictionary.values(forPronunciation: "2k7", matchTone: true) == ["地"])
        #expect(dictionary.simplified("臺灣𠀀👩🏽‍💻") == "台湾𠀁👩🏽‍💻")
    }

    @Test
    func testEmptyCINReportsLoadError() {
        #expect(throws: BoshiamyDictionary.LoadError.emptyTable) {
            try BoshiamyDictionary(table: "%chardef begin\n%chardef end")
        }
    }

    @Test
    func testCompiledBinaryDictionaryMatchesTextTables() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let dataDir = root.appendingPathComponent("docs/data", isDirectory: true)
        let tempFSDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("freeshiamy-test-\(UUID().uuidString).fsdb")
        defer { try? FileManager.default.removeItem(at: tempFSDB) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = [
            root.appendingPathComponent("scripts/compile_dict.py").path,
            dataDir.path,
            tempFSDB.path,
        ]
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let textDict = try BoshiamyDictionary(
            table: String(contentsOf: dataDir.appendingPathComponent("freeshiamy.cin"), encoding: .utf8),
            phonetics: String(contentsOf: dataDir.appendingPathComponent("cht_spells.cin"), encoding: .utf8),
            simplified: String(contentsOf: dataDir.appendingPathComponent("opencc/TSCharacters.txt"), encoding: .utf8)
        )
        let binDict = try BoshiamyDictionary(binaryFileURL: tempFSDB)

        #expect(binDict.maxCodeLength == textDict.maxCodeLength)
        #expect(binDict.inputKeys == textDict.inputKeys)

        for code in ["a", "oek", "mhu", "mhuv", "ewdv", "yneu", "yneuk", ",[", ",]", ",m", "aad", "cofu", "feba", "[", "]", "'", ","] {
            #expect(binDict.exact(code) == textDict.exact(code), "exact(\(code))")
            #expect(binDict.prefix(code) == textDict.prefix(code), "prefix(\(code))")
        }
        for pat in ["a[b", "cd]", "a]", "mhu]", "mhuv[", "[b[", "]", "yneu]"] {
            #expect(binDict.wildcard(pat) == textDict.wildcard(pat), "wildcard(\(pat))")
        }
        for ch in ["對", "嘸", "精", "睛", "蝦", "霞", "龍", "創", "鷇", "（\u{F87F}", "豰"] {
            #expect(binDict.codes(for: ch) == textDict.codes(for: ch), "codes(\(ch))")
            #expect(binDict.shortestUniqueCode(for: ch) == textDict.shortestUniqueCode(for: ch), "shortestUnique(\(ch))")
        }
        for ch in ["瞎", "蝦", "鈵", "你", "妳", "的", "下"] {
            #expect(binDict.homophones(of: ch) == textDict.homophones(of: ch), "homophones(\(ch))")
        }
        for pron in ["vu8", "vu84", "vu86", "su3", "2k", "2k7", "1u/", "1u/3", "-"] {
            #expect(binDict.values(forPronunciation: pron, matchTone: true) == textDict.values(forPronunciation: pron, matchTone: true))
            #expect(binDict.values(forPronunciation: pron, matchTone: false) == textDict.values(forPronunciation: pron, matchTone: false))
        }
        #expect(binDict.simplified("臺灣蝦對嘸精霞龍創𠀀👩🏽‍💻") == textDict.simplified("臺灣蝦對嘸精霞龍創𠀀👩🏽‍💻"))

        var engine = BoshiamyEngine(dictionary: binDict)
        for ch in "oek" { _ = engine.handle(.text(String(ch))) }
        #expect(engine.handle(.space).committed == "嘸")
        _ = engine.setMode(.simplified)
        for ch in "cofu" { _ = engine.handle(.text(String(ch))) }
        #expect(engine.handle(.space).committed == "虾")
    }
}
