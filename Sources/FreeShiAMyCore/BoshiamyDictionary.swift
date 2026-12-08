import Foundation

public struct BoshiamyDictionary: Sendable {
    public enum LoadError: LocalizedError, Equatable {
        case emptyTable

        public var errorDescription: String? {
            "The input table contains no code and candidate rows."
        }
    }

    let inputKeys: Set<Character>
    let maxCodeLength: Int

    private let exactValues: [String: [String]]
    private let longerValues: [String: [String]]
    private let orderedCodes: [String]
    private let codesByValue: [String: [String]]
    private let firstReading: [String: String]
    private let valuesByReading: [String: [String]]
    private let valuesBySyllable: [String: [String]]
    private let simplifiedCharacters: [Unicode.Scalar: String]

    public init(table: String, phonetics: String? = nil, simplified: String? = nil) throws {
        let rows = Self.rows(in: table)
        guard !rows.isEmpty else { throw LoadError.emptyTable }

        var exactValues: [String: [String]] = [:]
        var longerValues: [String: [String]] = [:]
        var orderedCodes: [String] = []
        var codesByValue: [String: Set<String>] = [:]
        var inputKeys: Set<Character> = []
        var maxCodeLength = 0

        for (code, value) in rows {
            if exactValues[code] == nil {
                orderedCodes.append(code)
                inputKeys.formUnion(code)
                maxCodeLength = max(maxCodeLength, code.count)
            }
            exactValues[code, default: []].append(value)
            codesByValue[value, default: []].insert(code)

            var prefix = code.dropLast()
            while !prefix.isEmpty {
                longerValues[String(prefix), default: []].append(value)
                prefix = prefix.dropLast()
            }
        }

        self.inputKeys = inputKeys
        self.maxCodeLength = maxCodeLength
        self.exactValues = exactValues.mapValues(Self.unique)
        self.longerValues = longerValues.mapValues(Self.unique)
        self.orderedCodes = orderedCodes
        self.codesByValue = codesByValue.mapValues { codes in
            codes.sorted { lhs, rhs in
                if lhs.count == rhs.count { return lhs.utf8.lexicographicallyPrecedes(rhs.utf8) }
                return lhs.count < rhs.count
            }
        }

        var firstReading: [String: String] = [:]
        var valuesByReading: [String: [String]] = [:]
        var valuesBySyllable: [String: [String]] = [:]
        for (reading, rawValue) in Self.rows(in: phonetics ?? "") {
            let value = rawValue.components(separatedBy: " #")[0].trimmingCharacters(in: .whitespaces)
            guard value.unicodeScalars.count == 1 else { continue }
            if firstReading[value] == nil { firstReading[value] = reading }
            valuesByReading[reading, default: []].append(value)
            valuesBySyllable[Self.withoutTone(reading), default: []].append(value)
        }
        self.firstReading = firstReading
        self.valuesByReading = valuesByReading.mapValues(Self.unique)
        self.valuesBySyllable = valuesBySyllable.mapValues(Self.unique)

        var simplifiedCharacters: [Unicode.Scalar: String] = [:]
        for line in (simplified ?? "").split(whereSeparator: \.isNewline) {
            let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard fields.count == 2, fields[0].unicodeScalars.count == 1,
                  let source = fields[0].unicodeScalars.first,
                  let target = fields[1].split(whereSeparator: \.isWhitespace).first else { continue }
            simplifiedCharacters[source] = String(target)
        }
        self.simplifiedCharacters = simplifiedCharacters
    }

    func exact(_ code: String) -> [String] {
        exactValues[code.lowercased()] ?? []
    }

    func prefix(_ code: String) -> [String] {
        let normalized = code.lowercased()
        return Self.unique((exactValues[normalized] ?? []) + (longerValues[normalized] ?? []))
    }

    func wildcard(_ pattern: String) -> [String] {
        let tokens = Array(pattern.lowercased())
        guard !tokens.isEmpty else { return [] }
        let codes = orderedCodes.lazy.filter { Self.matches($0, tokens: tokens) }
        return Self.unique(codes.flatMap { exactValues[$0] ?? [] })
    }

    func homophones(of value: String) -> [String] {
        guard let reading = firstReading[value], let values = valuesByReading[reading] else { return [value] }
        return Self.unique([value] + values)
    }

    func values(forPronunciation code: String, matchTone: Bool) -> [String] {
        let normalized = code.lowercased()
        if matchTone { return valuesByReading[normalized] ?? [] }
        return valuesBySyllable[Self.withoutTone(normalized)] ?? []
    }

    func simplified(_ value: String) -> String {
        var result = ""
        for scalar in value.unicodeScalars {
            if let replacement = simplifiedCharacters[scalar] {
                result.append(replacement)
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    public func codes(for value: String) -> [String] {
        codesByValue[value] ?? []
    }

    func shortestUniqueCode(for value: String) -> String? {
        codes(for: value).first { exactValues[$0]?.count == 1 }
    }

    private static func rows(in text: String) -> [(code: String, value: String)] {
        let content = text.hasPrefix("\u{FEFF}") ? text.dropFirst() : text[...]
        let lines = content.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let sectionMarkers = lines.map { line in
            line.lowercased().split(whereSeparator: \.isWhitespace)
        }
        let hasSections = sectionMarkers.contains(["%chardef", "begin"])
        var inCharacterDefinitions = !hasSections
        var rows: [(String, String)] = []

        for (line, marker) in zip(lines, sectionMarkers) {
            if marker == ["%chardef", "begin"] {
                inCharacterDefinitions = true
            } else if marker == ["%chardef", "end"] {
                inCharacterDefinitions = false
            } else if inCharacterDefinitions, !line.hasPrefix("%"), !line.hasPrefix("# "),
                      let separator = line.firstIndex(where: \.isWhitespace) {
                let code = line[..<separator].lowercased()
                let value = line[separator...].trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { rows.append((code, value)) }
            }
        }
        return rows
    }

    private static func withoutTone(_ code: String) -> String {
        guard let last = code.last, ZhuyinKeyboard.toneKeys.contains(last) else { return code }
        return String(code.dropLast())
    }

    private static func unique<S: Sequence>(_ values: S) -> [String] where S.Element == String {
        var seen: Set<String> = []
        return values.filter { seen.insert($0).inserted }
    }

    private static func matches(_ code: String, tokens: [Character]) -> Bool {
        let keys = Array(code)
        var keyIndex = 0
        var tokenIndex = 0
        var lastManyToken: Int?
        var lastManyEnd = 0

        while keyIndex < keys.count {
            if tokenIndex < tokens.count, tokens[tokenIndex] == "[" || tokens[tokenIndex] == "*" {
                lastManyToken = tokenIndex
                lastManyEnd = keyIndex
                tokenIndex += 1
            } else if tokenIndex < tokens.count,
                      tokens[tokenIndex] == "]" || tokens[tokenIndex] == "?" || tokens[tokenIndex] == keys[keyIndex] {
                keyIndex += 1
                tokenIndex += 1
            } else if let lastManyToken {
                lastManyEnd += 1
                keyIndex = lastManyEnd
                tokenIndex = lastManyToken + 1
            } else {
                return false
            }
        }
        return tokens[tokenIndex...].allSatisfy { $0 == "[" || $0 == "*" }
    }
}
