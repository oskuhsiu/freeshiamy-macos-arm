import AppKit
import Carbon
import FreeShiAMyCore
import InputMethodKit

@MainActor
private enum SharedInputSettings {
    static var mode = OutputMode.traditional
    static var fullWidth = false

    nonisolated static var codeAssistance: BoshiamyEngine.CodeAssistance {
        get {
            UserDefaults.standard.string(forKey: "CodeAssistance")
                .flatMap(BoshiamyEngine.CodeAssistance.init(rawValue:)) ?? .off
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "CodeAssistance") }
    }
}

private func onMain<Result: Sendable>(_ action: @MainActor () -> Result) -> Result {
    if Thread.isMainThread { return MainActor.assumeIsolated(action) }
    return DispatchQueue.main.sync { action() }
}

@objc(FreeShiAMyInputController)
final class FreeShiAMyInputController: IMKInputController {
    private struct ZhuyinSession {
        static let pageSize = 8

        var lookup: ZhuyinLookup
        var highlightedIndex: Int?
        var expandedIndex: Int?

        var page: Int { (highlightedIndex ?? 0) / Self.pageSize }
        var pageStart: Int { page * Self.pageSize }
        var pageCount: Int { (lookup.candidates.count + Self.pageSize - 1) / Self.pageSize }

        mutating func moveHighlight(by delta: Int) {
            guard !lookup.candidates.isEmpty else { return }
            let index = highlightedIndex.map { $0 + delta } ?? (delta < 0 ? lookup.candidates.count - 1 : 0)
            highlightedIndex = min(max(0, index), lookup.candidates.count - 1)
        }

        mutating func changePage(to index: Int) {
            guard pageCount > 0 else { return }
            highlightedIndex = min(max(0, index), pageCount - 1) * Self.pageSize
        }

        mutating func resetSelection() {
            highlightedIndex = nil
            expandedIndex = nil
        }
    }

    private static let currentSelection = NSRange(location: NSNotFound, length: NSNotFound)
    private var engine: BoshiamyEngine
    private var markedCode = ""
    private var zhuyinSession: ZhuyinSession?
    private weak var zhuyinClient: IMKTextInput?

    override init!(server: IMKServer!, delegate: Any!, client: Any!) {
        guard case let .success(dictionary) = DictionaryResources.dictionary else { return nil }
        var engine = BoshiamyEngine(dictionary: dictionary)
        engine.setCodeAssistance(SharedInputSettings.codeAssistance)
        self.engine = engine
        super.init(server: server, delegate: delegate, client: client)
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        onMain {
            guard let event, event.type == .keyDown, let client = sender as? IMKTextInput else { return false }
            let key = inputKey(for: event)
            if zhuyinSession != nil {
                if zhuyinClient === client, let key {
                    handleZhuyinLookup(key, for: client)
                    return true
                }
                closeZhuyinLookup()
            }
            guard let key else { return false }
            return process(key, for: client).handled
        }
    }

    override func activateServer(_ sender: Any!) {
        onMain {
            closeZhuyinLookup()
            engine.reset()
            markedCode = ""
            _ = engine.setMode(SharedInputSettings.mode)
            if engine.isFullWidth != SharedInputSettings.fullWidth { _ = engine.handle(.toggleWidth) }
            engine.setCodeAssistance(SharedInputSettings.codeAssistance)
        }
    }

    override func deactivateServer(_ sender: Any!) {
        onMain {
            closeZhuyinLookup()
            if !markedCode.isEmpty, let client = sender as? IMKTextInput {
                setMarkedText("", for: client)
            }
            engine.reset()
            markedCode = ""
            CandidatePanel.shared.hide(owner: self)
        }
    }

    override func commitComposition(_ sender: Any!) {
        onMain {
            closeZhuyinLookup()
            guard !engine.code.isEmpty, let client = sender as? IMKTextInput else { return }
            let result = engine.handle(.rawCommit)
            present(result, for: client)
        }
    }

    override func hidePalettes() {
        onMain {
            closeZhuyinLookup()
            CandidatePanel.shared.hide(owner: self)
        }
        super.hidePalettes()
    }

    override func inputControllerWillClose() {
        onMain {
            closeZhuyinLookup()
            engine.reset()
            markedCode = ""
            CandidatePanel.shared.hide(owner: self)
        }
        super.inputControllerWillClose()
    }

    override func menu() -> NSMenu! {
        var sourceMenu: NSMenu?
        onMain {
            let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "FreeShiamy"
            let menu = NSMenu(title: displayName)
            let modes: [(OutputMode, String, Selector)] = [
                (.traditional, "繁體中文", #selector(selectTraditional(_:))),
                (.simplified, "簡體中文", #selector(selectSimplified(_:))),
                (.english, "英文", #selector(selectEnglish(_:)))
            ]
            for (mode, title, action) in modes {
                let item = addMenuItem(title, action: action, to: menu)
                item.state = engine.mode == mode ? .on : .off
            }
            menu.addItem(.separator())
            let width = addMenuItem("全形英數", action: #selector(toggleWidth(_:)), to: menu)
            width.state = engine.isFullWidth ? .on : .off
            let practice = addMenuItem("練習模式", action: #selector(togglePractice(_:)), to: menu)
            practice.state = engine.isPracticing ? .on : .off
            let shortestCodeHints = addMenuItem("最簡碼提示", action: #selector(toggleShortestCodeHints(_:)), to: menu)
            shortestCodeHints.state = engine.showsShortestCodeHints ? .on : .off
            menu.addItem(.separator())
            addMenuItem("注音找字…", action: #selector(openZhuyinLookup(_:)), to: menu)
            addMenuItem("查詢選取文字的字碼", action: #selector(lookupSelection(_:)), to: menu)
            sourceMenu = menu
        }
        return sourceMenu
    }

    @MainActor
    @discardableResult
    private func addMenuItem(_ title: String, action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func selectTraditional(_ sender: Any?) {
        selectMode(.traditional, sender: sender)
    }

    @objc private func selectSimplified(_ sender: Any?) {
        selectMode(.simplified, sender: sender)
    }

    @objc private func selectEnglish(_ sender: Any?) {
        selectMode(.english, sender: sender)
    }

    private func selectMode(_ mode: OutputMode, sender: Any?) {
        onMain {
            guard let client = menuClient(sender) else { return }
            closeZhuyinLookup()
            let result = engine.setMode(mode)
            SharedInputSettings.mode = engine.mode
            present(result, for: client)
        }
    }

    @objc private func toggleWidth(_ sender: Any?) {
        onMain { applyMenuKey(.toggleWidth, sender: sender) }
    }

    @objc private func togglePractice(_ sender: Any?) {
        onMain { applyMenuKey(.togglePractice, sender: sender) }
    }

    @objc private func toggleShortestCodeHints(_ sender: Any?) {
        onMain { applyMenuKey(.toggleShortestCodeHints, sender: sender) }
    }

    @MainActor
    private func applyMenuKey(_ key: InputKey, sender: Any?) {
        guard let client = menuClient(sender) else { return }
        closeZhuyinLookup()
        process(key, for: client)
    }

    @objc private func openZhuyinLookup(_ sender: Any?) {
        onMain {
            guard let client = menuClient(sender) else { return }
            if zhuyinClient !== client || zhuyinSession == nil {
                zhuyinSession = ZhuyinSession(lookup: engine.makeZhuyinLookup())
                zhuyinClient = client
            }
            showZhuyinLookup(for: client)
        }
    }

    @objc private func lookupSelection(_ sender: Any?) {
        onMain {
            guard let client = menuClient(sender) else { return }
            closeZhuyinLookup()
            let range = client.selectedRange()
            let title = "字碼查詢"
            let caret = caretRect(for: client)
            guard range.location != NSNotFound, (1...32).contains(range.length),
                  let selection = client.attributedSubstring(from: range)?.string,
                  (1...6).contains(selection.count) else {
                CandidatePanel.shared.showMessage(["請先選取一至六個字。"], heading: title, at: caret, owner: self)
                return
            }

            let lines = selection.map { character in
                let text = String(character)
                let codes = engine.codes(for: text)
                return "\(text)  \(codes.isEmpty ? "無字碼" : codes.joined(separator: "  "))"
            }
            CandidatePanel.shared.showMessage(lines, heading: title, at: caret, owner: self)
        }
    }

    private func menuClient(_ sender: Any?) -> IMKTextInput? {
        (sender as? NSDictionary)?[kIMKCommandClientName] as? IMKTextInput ?? client()
    }

    @MainActor
    private func closeZhuyinLookup() {
        guard zhuyinSession != nil else { return }
        zhuyinSession = nil
        zhuyinClient = nil
        CandidatePanel.shared.hide(owner: self)
    }

    @MainActor
    private func handleZhuyinLookup(_ key: InputKey, for client: IMKTextInput) {
        guard var session = zhuyinSession else { return }
        let edited: Bool
        switch key {
        case .escape:
            closeZhuyinLookup()
            present(for: client)
            return
        case .enter:
            if let index = session.highlightedIndex {
                commitZhuyinCandidate(at: index, for: client)
            }
            return
        case .text(let text), .literal(let text):
            edited = session.lookup.input(text)
        case .space:
            edited = session.lookup.selectTone(.first)
        case .backspace:
            edited = session.lookup.backspace()
        case .left, .up:
            session.moveHighlight(by: -1)
            edited = false
        case .right, .down:
            session.moveHighlight(by: 1)
            edited = false
        case .pageUp:
            session.changePage(to: session.page - 1)
            edited = false
        case .pageDown:
            session.changePage(to: session.page + 1)
            edited = false
        case .firstPage:
            session.changePage(to: 0)
            edited = false
        default:
            return
        }
        if edited { session.resetSelection() }
        zhuyinSession = session
        showZhuyinLookup(for: client)
    }

    @MainActor
    private func showZhuyinLookup(for client: IMKTextInput) {
        guard let session = zhuyinSession else { return }
        let syllable = session.lookup.syllable
        let opening = syllable.isEmpty
        let toneLabel: String
        switch session.lookup.tone {
        case .first: toneLabel = "一聲"
        case .second: toneLabel = "二聲"
        case .third: toneLabel = "三聲"
        case .fourth: toneLabel = "四聲"
        case .neutral: toneLabel = "輕聲"
        case nil: toneLabel = "全部聲調"
        }

        let pageStart = session.pageStart
        let candidates = session.lookup.candidates.dropFirst(pageStart).prefix(ZhuyinSession.pageSize)
        let rows = candidates.enumerated().map { offset, candidate in
            let index = pageStart + offset
            return CandidatePanel.ZhuyinCandidate(
                text: candidate.text,
                pronunciation: candidate.pronunciations.joined(separator: "、"),
                codes: candidate.codes,
                expanded: session.expandedIndex == index,
                highlighted: session.highlightedIndex == index
            )
        }
        let status = opening ? "用標準注音鍵位輸入一個音節。" : "找不到符合這個注音的字。"
        let pageDescription = session.pageCount > 1 ? "\(session.page + 1) / \(session.pageCount)" : nil
        CandidatePanel.shared.showZhuyinLookup(
            heading: opening ? "注音找字" : "注音找字　\(syllable)",
            toneLabel: opening ? nil : toneLabel,
            candidates: rows,
            status: rows.isEmpty ? status : nil,
            pageDescription: pageDescription,
            at: caretRect(for: client),
            owner: self,
            select: { [weak self] offset in
                guard let self, let client = self.activeZhuyinClient() else { return }
                self.commitZhuyinCandidate(at: pageStart + offset, for: client)
            },
            toggleCodes: { [weak self] offset in
                guard let self, let client = self.activeZhuyinClient() else { return }
                let index = pageStart + offset
                self.zhuyinSession?.expandedIndex = session.expandedIndex == index ? nil : index
                self.showZhuyinLookup(for: client)
            },
            selectFirstTone: { [weak self] in
                guard let self, let client = self.activeZhuyinClient() else { return }
                self.handleZhuyinLookup(.space, for: client)
            }
        )
    }

    @MainActor
    private func activeZhuyinClient() -> IMKTextInput? {
        guard let client = zhuyinClient, client === self.client() else {
            closeZhuyinLookup()
            return nil
        }
        return client
    }

    @MainActor
    private func commitZhuyinCandidate(at index: Int, for client: IMKTextInput) {
        guard let candidates = zhuyinSession?.lookup.candidates, candidates.indices.contains(index) else { return }
        let result = engine.commitZhuyinCandidate(candidates[index])
        closeZhuyinLookup()
        present(result, for: client)
    }

    @MainActor
    private func inputKey(for event: NSEvent) -> InputKey? {
        let modifiers = event.modifierFlags
        guard modifiers.isDisjoint(with: [.command, .control, .option]) else { return nil }
        let shift = modifiers.contains(.shift)

        switch Int(event.keyCode) {
        case kVK_Space: return shift ? .toggleWidth : .space
        case kVK_Return, kVK_ANSI_KeypadEnter: return .enter
        case kVK_Delete: return .backspace
        case kVK_Escape: return .escape
        case kVK_LeftArrow: return .left
        case kVK_RightArrow: return .right
        case kVK_UpArrow: return .up
        case kVK_DownArrow: return .down
        case kVK_PageUp: return .pageUp
        case kVK_PageDown: return .pageDown
        default: break
        }

        guard let text = event.characters, !text.isEmpty, text.unicodeScalars.allSatisfy({ scalar in
            // AppKit represents function and editing keys as private-use values in this range.
            !CharacterSet.controlCharacters.contains(scalar) && !(0xF700...0xF8FF).contains(scalar.value)
        }) else { return nil }
        if shift {
            // The layout supplies characters like < and > even on keyboards with different key positions.
            switch text {
            case "<" where zhuyinSession != nil || !engine.code.isEmpty: return .pageUp
            case ">" where zhuyinSession != nil || !engine.code.isEmpty: return .pageDown
            case "?" where zhuyinSession != nil || !engine.code.isEmpty: return .firstPage
            default:
                if text.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.letters.contains($0) }) {
                    return .literal(text)
                }
            }
        }
        if text == "*" || text == "?" { return .literal(text) }
        return .text(text)
    }

    @MainActor
    @discardableResult
    private func process(_ key: InputKey, for client: IMKTextInput) -> InputResult {
        let mode = engine.mode
        let fullWidth = engine.isFullWidth
        let assistance = engine.codeAssistance
        let result = engine.handle(key)
        if engine.mode != mode { SharedInputSettings.mode = engine.mode }
        if engine.isFullWidth != fullWidth { SharedInputSettings.fullWidth = engine.isFullWidth }
        if engine.codeAssistance != assistance {
            SharedInputSettings.codeAssistance = engine.codeAssistance
        }
        present(result, for: client, practiceChanged: engine.isPracticing != (assistance == .practice))
        return result
    }

    @MainActor
    private func present(_ result: InputResult? = nil, for client: IMKTextInput, practiceChanged: Bool = false) {
        if let text = result?.committed {
            client.insertText(text, replacementRange: Self.currentSelection)
            markedCode = ""
        }
        let displayCode = engine.displayCode
        if markedCode != displayCode {
            setMarkedText(displayCode, for: client)
        }
        let rejected = result?.rejected == true
        if rejected { NSSound.beep() }

        let panel = CandidatePanel.shared
        if !engine.pageCandidates.isEmpty {
            let candidates = engine.pageCandidates.enumerated().map { index, value in
                CandidatePanel.Candidate(
                    text: value,
                    key: engine.isKeyboardSelectable(index) ? String(index) : nil,
                    highlighted: engine.highlightedIndex == index
                )
            }
            let paging = engine.pageCount > 1 ? "\(engine.page + 1) / \(engine.pageCount)" : nil
            panel.showCandidates(candidates, code: displayCode, pageDescription: paging,
                                 codeHint: rejected ? engine.lastCodeHint : nil, isPracticing: engine.isPracticing,
                                 at: caretRect(for: client), owner: self) { [weak self] index in
                self?.commitCandidate(at: index)
            }
        } else if result?.committed != nil, let hint = engine.lastCodeHint, !hint.isEmpty {
            panel.showMessage([hint], heading: "字碼提示", at: caretRect(for: client), owner: self)
        } else if practiceChanged {
            let message = engine.isPracticing ? "已開啟。若長碼被攔下，請改用提示的最簡碼。" : "已關閉。"
            panel.showMessage([message], heading: "練習模式", at: caretRect(for: client), owner: self)
        } else {
            panel.hide(owner: self)
        }
    }

    @MainActor
    private func commitCandidate(at index: Int) {
        guard !engine.code.isEmpty, let client = client() else { return }
        let result = engine.handle(.select(index))
        present(result, for: client)
    }

    private func setMarkedText(_ text: String, for client: IMKTextInput) {
        markedCode = text
        client.setMarkedText(
            text,
            selectionRange: NSRange(location: text.utf16.count, length: 0),
            replacementRange: Self.currentSelection
        )
    }

    private func caretRect(for client: IMKTextInput) -> NSRect {
        var rect = NSRect.zero
        // InputMethodKit takes an index relative to the active marked text, or zero at the selection.
        client.attributes(forCharacterIndex: 0, lineHeightRectangle: &rect)
        guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite else { return .zero }
        return rect
    }
}
