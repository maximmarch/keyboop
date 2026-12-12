import AppKit

enum SettingsSection: Int, CaseIterable {
    case switching, predictiveInput, exceptions, sites, ambiguous, voice, models, snippets, typography, general, updates, privacy, about
    case personalization, weekly

    // Keep the raw identifiers stable. Ambiguous words open from Exceptions.
    static let sidebarCases: [SettingsSection] = [
        .switching, .predictiveInput, .exceptions, .sites, .voice, .models, .personalization,
        .snippets, .typography, .general, .privacy, .weekly, .updates, .about
    ]

    var l10nKey: String {
        switch self {
        case .switching: return "sec.switching"
        case .predictiveInput: return "sec.predictiveInput"
        case .exceptions: return "sec.exceptions"
        case .sites:      return "sec.sites"
        case .ambiguous:  return "sec.ambiguous"
        case .snippets:   return "sec.snippets"
        case .typography: return "sec.typography"
        case .voice:      return "sec.voice"
        case .models:     return "sec.models"
        case .general:    return "sec.general"
        case .updates:    return "sec.updates"
        case .privacy:    return "sec.privacy"
        case .personalization: return "sec.personalization"
        case .weekly:     return "sec.weekly"
        case .about:      return "sec.about"
        }
    }
    var symbol: String {
        switch self {
        case .switching: return "keyboard"
        case .predictiveInput: return "text.cursor"
        case .exceptions: return "tag"
        case .sites:      return "globe"
        case .ambiguous:  return "arrow.left.arrow.right"
        case .snippets:   return "wand.and.stars"
        case .typography: return "textformat.abc"
        case .voice:      return "mic"
        case .models:     return "cube.box"
        case .general:    return "gearshape"
        case .updates:    return "arrow.triangle.2.circlepath"
        case .privacy:    return "lock.shield"
        case .personalization: return "person.crop.circle"
        case .weekly:     return "chart.bar"
        case .about:      return "info.circle"
        }
    }
}

enum BasicSettingsPage: String {
    case layout, suggestions, dictation, snippets, privacy, weekly
    static let rows: [Self] = [.layout, .suggestions, .dictation, .snippets, .privacy]

    var advanced: SettingsSection {
        switch self {
        case .layout: return .switching
        case .suggestions: return .predictiveInput
        case .dictation: return .voice
        case .snippets: return .snippets
        case .privacy: return .privacy
        case .weekly: return .weekly
        }
    }

    var key: String {
        switch self {
        case .privacy, .weekly: return advanced.l10nKey
        default: return "basic." + rawValue
        }
    }

    var tint: NSColor {
        switch self {
        case .layout: return .systemBlue
        case .suggestions: return .systemIndigo
        case .dictation: return .systemRed
        case .snippets: return .systemOrange
        case .privacy: return .systemTeal
        case .weekly: return .systemGreen
        }
    }
}

/// A single keyboard and VoiceOver target, including the status and disclosure arrow.
final class SettingsPageButton: NSButton {
    private let page: BasicSettingsPage
    private let navigate: (BasicSettingsPage) -> Void
    private var hovered = false { didSet { needsDisplay = true } }

    init(page: BasicSettingsPage, detail: String, status: String, navigate: @escaping (BasicSettingsPage) -> Void) {
        self.page = page
        self.navigate = navigate
        super.init(frame: .zero)
        let name = L10n.t(page.key)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        target = self
        action = #selector(openPage)
        identifier = NSUserInterfaceItemIdentifier("basic." + page.rawValue)
        setAccessibilityLabel(name)
        let stateText = [detail, status].filter { !$0.isEmpty }.joined(separator: ", ")
        setAccessibilityValue(stateText)
        cell?.setAccessibilityLabel(name)
        cell?.setAccessibilityHelp(stateText)

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: page.advanced.symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 16, weight: .medium)
        icon.contentTintColor = page.tint
        let heading = NSTextField(labelWithString: name)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        let caption = NSTextField(labelWithString: detail)
        caption.font = .systemFont(ofSize: 12)
        caption.textColor = .secondaryLabelColor
        let text = NSStackView(views: [heading, caption])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let value = NSTextField(labelWithString: status)
        value.font = .systemFont(ofSize: 12, weight: .medium)
        value.textColor = .secondaryLabelColor
        value.lineBreakMode = .byTruncatingTail
        value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let arrow = NSImageView()
        arrow.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        arrow.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        arrow.contentTintColor = .secondaryLabelColor
        for label in [heading, caption, value] { label.setAccessibilityElement(false) }
        for child in [icon, text, value, arrow] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
            child.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 58),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.widthAnchor.constraint(equalToConstant: 32),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            text.trailingAnchor.constraint(lessThanOrEqualTo: value.leadingAnchor, constant: -8),
            value.trailingAnchor.constraint(equalTo: arrow.leadingAnchor, constant: -12),
            arrow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func openPage() { navigate(page) }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
                                       owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func draw(_ dirtyRect: NSRect) {
        if hovered || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.10 : 0.05).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 2), xRadius: 8, yRadius: 8).fill()
        }
        page.tint.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: NSRect(x: 14, y: bounds.midY - 16, width: 32, height: 32),
                     xRadius: 8, yRadius: 8).fill()
    }
}
