import AppKit

@MainActor
final class CandidatePanel: NSPanel {
    struct Candidate {
        var text: String
        var key: String?
        var highlighted: Bool
    }

    struct ZhuyinCandidate {
        var text: String
        var pronunciation: String
        var codes: [String]
        var expanded: Bool
        var highlighted: Bool
    }

    static let shared = CandidatePanel()

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private weak var owner: FreeShiAMyInputController?
    private var selectCandidate: ((Int) -> Void)?
    private var presentation = 0

    private init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isFloatingPanel = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
        isReleasedWhenClosed = false
    }

    func showCandidates(
        _ candidates: [Candidate], code: String, pageDescription: String?, codeHint: String?,
        isPracticing: Bool = false, at caret: NSRect, owner: FreeShiAMyInputController,
        select: @escaping (Int) -> Void
    ) {
        var rows: [NSView] = candidates.enumerated().map { index, candidate in
            makeRow(candidate, index: index)
        }
        if let codeHint {
            let message = isPracticing ? "請改用最簡碼  \(codeHint)" : "最簡碼  \(codeHint)"
            let label = NSTextField(labelWithString: message)
            label.font = .monospacedSystemFont(ofSize: 12, weight: isPracticing ? .semibold : .medium)
            label.textColor = isPracticing ? .labelColor : .secondaryLabelColor
            rows.append(label)
        }
        let longestTitle = rows.map { $0.fittingSize.width }.max() ?? 0
        let width = min(360, max(164, longestTitle + 32))
        selectCandidate = select
        let heading = isPracticing ? "練習模式　\(code)" : code
        present(heading: heading, detail: pageDescription, rows: rows, width: width, at: caret, owner: owner)
    }

    func showZhuyinLookup(
        heading: String, toneLabel: String?, candidates: [ZhuyinCandidate], status: String?, pageDescription: String?,
        at caret: NSRect, owner: FreeShiAMyInputController, select: @escaping (Int) -> Void,
        toggleCodes: @escaping (Int) -> Void, selectFirstTone: @escaping () -> Void
    ) {
        let firstTone = CandidateButton(title: "一聲", onClick: selectFirstTone)
        firstTone.isEnabled = toneLabel != nil
        firstTone.toolTip = "按空白鍵限定一聲"
        firstTone.setContentHuggingPriority(.required, for: .horizontal)
        let tone = secondaryLabel(toneLabel ?? "全部聲調")
        let toneControls = NSStackView(views: [tone, firstTone])
        toneControls.orientation = .horizontal
        toneControls.alignment = .centerY
        toneControls.setCustomSpacing(8, after: tone)

        var rows: [NSView] = [toneControls]
        if let status { rows.append(secondaryLabel(status)) }
        for (index, candidate) in candidates.enumerated() {
            rows.append(makeZhuyinRow(candidate, index: index) { toggleCodes(index) })
            if candidate.expanded {
                let codes = secondaryLabel("字碼  \(candidate.codes.joined(separator: "  "))")
                codes.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
                rows.append(codes)
            }
        }

        let shortcuts = candidates.isEmpty ? "Esc 關閉" : "↑↓ 選字　Return 插入　Esc 關閉"
        rows.append(secondaryLabel(pageDescription == nil ? shortcuts : "\(shortcuts)　Page Up／Down 翻頁"))
        selectCandidate = select
        present(heading: heading, detail: pageDescription, rows: rows, width: 336, at: caret, owner: owner)
    }

    func showMessage(_ lines: [String], heading: String, at caret: NSRect, owner: FreeShiAMyInputController) {
        let rows = lines.map { text in
            let label = NSTextField(wrappingLabelWithString: text)
            label.font = .systemFont(ofSize: 13)
            label.maximumNumberOfLines = 0
            return label
        }
        selectCandidate = nil
        present(heading: heading, detail: nil, rows: rows, width: 284, at: caret, owner: owner)
        let currentPresentation = presentation
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(5)) { [weak self, weak owner] in
            guard let self, let owner, self.presentation == currentPresentation else { return }
            self.hide(owner: owner)
        }
    }

    func hide(owner: FreeShiAMyInputController) {
        guard self.owner === owner else { return }
        self.owner = nil
        selectCandidate = nil
        orderOut(nil)
    }

    @objc private func selectRow(_ button: NSButton) {
        selectCandidate?(button.tag)
    }

    private func makeRow(_ candidate: Candidate, index: Int) -> NSButton {
        let title = NSMutableAttributedString(
            string: "\(candidate.key ?? " ")   ",
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor
            ]
        )
        title.append(NSAttributedString(
            string: candidate.text,
            attributes: [
                .font: NSFont.systemFont(ofSize: 16, weight: candidate.highlighted ? .semibold : .regular),
                .foregroundColor: NSColor.labelColor
            ]
        ))

        return candidateButton(title, index: index, accessibilityLabel: candidate.text, highlighted: candidate.highlighted)
    }

    private func makeZhuyinRow(_ candidate: ZhuyinCandidate, index: Int, toggleCodes: @escaping () -> Void) -> NSView {
        let shortestCode = candidate.codes.first ?? "無嘸蝦米碼"
        let title = NSMutableAttributedString(
            string: candidate.text,
            attributes: [
                .font: NSFont.systemFont(ofSize: 16, weight: candidate.highlighted ? .semibold : .regular),
                .foregroundColor: NSColor.labelColor
            ]
        )
        title.append(NSAttributedString(
            string: "   \(candidate.pronunciation)   \(shortestCode)",
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor
            ]
        ))
        let select = candidateButton(
            title, index: index, accessibilityLabel: "插入\(candidate.text)，\(candidate.pronunciation)，\(shortestCode)",
            highlighted: candidate.highlighted
        )
        select.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        guard candidate.codes.count > 1 else { return select }

        let disclosure = CandidateButton(title: candidate.expanded ? "收合" : "更多", onClick: toggleCodes)
        disclosure.setAccessibilityLabel(candidate.expanded ? "收合\(candidate.text)的字碼" : "展開\(candidate.text)的字碼")
        disclosure.setContentHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [select, disclosure])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        return row
    }

    private func secondaryLabel(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func candidateButton(_ title: NSAttributedString, index: Int, accessibilityLabel: String, highlighted: Bool) -> NSButton {
        let row = CandidateButton(title: "", target: self, action: #selector(selectRow(_:)))
        row.attributedTitle = title
        row.alignment = .left
        row.isBordered = false
        row.tag = index
        row.cell?.lineBreakMode = .byTruncatingTail
        row.setAccessibilityLabel(accessibilityLabel)
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 25).isActive = true
        if highlighted {
            row.wantsLayer = true
            row.layer?.cornerRadius = 5
            row.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.19).cgColor
        }
        return row
    }

    private func present(
        heading: String, detail: String?, rows: [NSView], width desiredWidth: CGFloat,
        at caret: NSRect, owner: FreeShiAMyInputController
    ) {
        self.owner = owner
        presentation += 1

        let anchor = caret == .zero ? NSRect(origin: NSEvent.mouseLocation, size: .zero) : caret
        let screen = NSScreen.screens.first { $0.frame.contains(anchor.origin) } ?? NSScreen.main
        let screenFrame = screen?.visibleFrame ?? NSRect(origin: anchor.origin, size: NSSize(width: 800, height: 600))
        let width = min(desiredWidth, screenFrame.width - 16)
        let padding: CGFloat = 10

        let headingView = NSTextField(labelWithString: heading)
        headingView.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        headingView.textColor = .secondaryLabelColor
        headingView.lineBreakMode = .byTruncatingTail
        headingView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let header = NSStackView(views: [headingView])
        header.orientation = .horizontal
        header.distribution = .fill
        if let detail {
            let pageLabel = NSTextField(labelWithString: detail)
            pageLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            pageLabel.textColor = .secondaryLabelColor
            pageLabel.setContentHuggingPriority(.required, for: .horizontal)
            header.addArrangedSubview(pageLabel)
        }

        let stack = NSStackView(views: [header] + rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.setCustomSpacing(5, after: header)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: width - 2 * padding).isActive = true
        for row in [header] + rows {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        let surface = NSVisualEffectView()
        surface.material = .popover
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 11
        surface.layer?.masksToBounds = true
        surface.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: padding),
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: padding),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -padding)
        ])
        contentView = surface

        let height = stack.fittingSize.height + 2 * padding
        let x = min(max(anchor.minX, screenFrame.minX + 8), screenFrame.maxX - width - 8)
        let below = anchor.minY - height - 5
        let preferredY = below >= screenFrame.minY + 8 ? below : anchor.maxY + 5
        let y = max(screenFrame.minY + 8, min(preferredY, screenFrame.maxY - height - 8))
        setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        invalidateShadow()
        // AppKit suppresses window ordering while the input method process is hidden.
        if NSApp.isHidden {
            NSApp.unhideWithoutActivation()
        }
        orderFrontRegardless()
    }
}

private final class CandidateButton: NSButton {
    private var onClick: (() -> Void)?

    convenience init(title: String, onClick: @escaping () -> Void) {
        self.init(title: title, target: nil, action: nil)
        self.onClick = onClick
        target = self
        action = #selector(clicked)
        bezelStyle = .rounded
        controlSize = .small
        refusesFirstResponder = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func clicked() { onClick?() }
}
