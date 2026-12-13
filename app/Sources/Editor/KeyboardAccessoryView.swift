import UIKit

/// Bar above the software keyboard: a row of keys chosen in the settings
/// (symbols scroll on the left; Undo/Redo/Hide Keyboard stay on the right),
/// and above it a row of completions shown only while there are any.
/// Without keys the bar only appears while there are completions.
final class KeyboardAccessoryView: UIInputView {
    var onInsert: ((String) -> Void)?
    var onCompletion: ((Completion) -> Void)?
    var onToggleComment: (() -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onDismiss: (() -> Void)?
    /// Called after the bar changed height (completion row shown or hidden).
    var onHeightChange: ((CGFloat) -> Void)?

    private let suggestionStack = UIStackView()
    private let suggestionScroll = UIScrollView()
    private var completions: [Completion] = []
    private var selectedCompletion: Int?
    private let keys = UIStackView()
    /// The customizable keys on the left (scrolls when it does not fit).
    private let symbolStack = UIStackView()
    private let symbolScroll = UIScrollView()
    /// Undo / Redo / Hide Keyboard, when chosen.
    private let rightStack = UIStackView()
    private var shownKeys: [KeyBarKey] = []
    private weak var undoButton: UIButton?
    private weak var redoButton: UIButton?
    private var undoState = (canUndo: false, canRedo: false)

    static let baseHeight: CGFloat = 52
    /// Size of the keys and the side margin of the bar (the console button
    /// over the editor matches the Hide Keyboard key).
    static let keyHeight: CGFloat = 40
    static let iconKeyWidth: CGFloat = 50
    static let sideMargin: CGFloat = 8
    private static let keysHeight: CGFloat = baseHeight
    private static let suggestionsHeight: CGFloat = 40
    private var suggestionHeight: NSLayoutConstraint!

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 100, height: Self.keysHeight), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        autoresizingMask = [.flexibleHeight]
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The setting that hides the row of keys.
    var keysHidden = false {
        didSet {
            guard keysHidden != oldValue else { return }
            updateKeysVisibility(hadKeys: !oldValue && !shownKeys.isEmpty)
        }
    }

    private var showsKeys: Bool { !keysHidden && !shownKeys.isEmpty }

    private func updateKeysVisibility(hadKeys: Bool) {
        keys.isHidden = !showsKeys
        if hadKeys != showsKeys {
            invalidateIntrinsicContentSize()
            onHeightChange?(intrinsicContentSize.height)
        }
    }

    override var intrinsicContentSize: CGSize {
        let rows = (showsKeys ? Self.keysHeight : 0) + (completions.isEmpty ? 0 : Self.suggestionsHeight)
        return CGSize(width: UIView.noIntrinsicMetric, height: rows > 0 ? rows + bottomMargin : 0)
    }

    /// Extra space below the rows when the bar sits at the bottom of the
    /// screen (hardware keyboard: no on-screen keyboard under it).
    private var bottomMargin: CGFloat = 0
    private static let bottomEdgeMargin: CGFloat = 14
    private var keysBottom: NSLayoutConstraint!

    /// Posted (object: the bar) whenever the bar is laid out, so the editor
    /// screen can place its panels from where the bar really is.
    static let didLayoutNotification = Notification.Name("KeyboardAccessoryViewDidLayout")

    override func didMoveToWindow() {
        super.didMoveToWindow()
        NotificationCenter.default.post(name: Self.didLayoutNotification, object: self)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        defer { NotificationCenter.default.post(name: Self.didLayoutNotification, object: self) }
        guard let window, bounds.height > 0 else { return }
        let atBottom = window.bounds.maxY - convert(bounds, to: window).maxY < 1
        let margin = atBottom ? Self.bottomEdgeMargin : 0
        guard margin != bottomMargin else { return }
        bottomMargin = margin
        keysBottom.constant = -6 - margin
        invalidateIntrinsicContentSize()
        onHeightChange?(intrinsicContentSize.height)
    }

    private func build() {
        // Completion row
        suggestionStack.axis = .horizontal
        suggestionStack.spacing = 6
        suggestionStack.translatesAutoresizingMaskIntoConstraints = false
        suggestionScroll.showsHorizontalScrollIndicator = false
        suggestionScroll.translatesAutoresizingMaskIntoConstraints = false
        suggestionScroll.addSubview(suggestionStack)
        suggestionScroll.isHidden = true

        // Symbol row
        keys.axis = .horizontal
        keys.spacing = 6
        keys.distribution = .fill
        keys.translatesAutoresizingMaskIntoConstraints = false
        // Symbols and Tab on the left (scrolling), Undo/Redo/Hide fixed on the right.
        symbolStack.axis = .horizontal
        symbolStack.spacing = 6
        symbolStack.translatesAutoresizingMaskIntoConstraints = false
        symbolScroll.showsHorizontalScrollIndicator = false
        symbolScroll.alwaysBounceHorizontal = false
        symbolScroll.addSubview(symbolStack)
        let fitContent = symbolScroll.widthAnchor.constraint(equalTo: symbolStack.widthAnchor)
        fitContent.priority = .defaultHigh - 50
        NSLayoutConstraint.activate([
            symbolStack.topAnchor.constraint(equalTo: symbolScroll.contentLayoutGuide.topAnchor),
            symbolStack.bottomAnchor.constraint(equalTo: symbolScroll.contentLayoutGuide.bottomAnchor),
            symbolStack.leadingAnchor.constraint(equalTo: symbolScroll.contentLayoutGuide.leadingAnchor),
            symbolStack.trailingAnchor.constraint(equalTo: symbolScroll.contentLayoutGuide.trailingAnchor),
            symbolStack.heightAnchor.constraint(equalTo: symbolScroll.frameLayoutGuide.heightAnchor),
            fitContent,
        ])
        symbolScroll.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        keys.addArrangedSubview(symbolScroll)
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        keys.addArrangedSubview(spacer)
        rightStack.axis = .horizontal
        rightStack.spacing = 6
        keys.addArrangedSubview(rightStack)

        addSubview(suggestionScroll)
        addSubview(keys)
        let g = safeAreaLayoutGuide
        suggestionHeight = suggestionScroll.heightAnchor.constraint(equalToConstant: 0)
        keysBottom = keys.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        NSLayoutConstraint.activate([
            suggestionHeight,
            suggestionScroll.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            suggestionScroll.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 8),
            suggestionScroll.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -8),
            suggestionStack.topAnchor.constraint(equalTo: suggestionScroll.contentLayoutGuide.topAnchor),
            suggestionStack.bottomAnchor.constraint(equalTo: suggestionScroll.contentLayoutGuide.bottomAnchor),
            suggestionStack.leadingAnchor.constraint(equalTo: suggestionScroll.contentLayoutGuide.leadingAnchor),
            suggestionStack.trailingAnchor.constraint(equalTo: suggestionScroll.contentLayoutGuide.trailingAnchor),
            suggestionStack.heightAnchor.constraint(equalTo: suggestionScroll.frameLayoutGuide.heightAnchor),
            keysBottom,
            keys.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: Self.sideMargin),
            keys.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -Self.sideMargin),
            keys.heightAnchor.constraint(equalToConstant: Self.keyHeight),
        ])
        setKeys(KeyBarKey.keys(from: ""))
    }

    /// Replaces the keys. An empty list hides the row.
    func setKeys(_ items: [KeyBarKey]) {
        guard items != shownKeys else { return }
        let hadKeys = showsKeys
        shownKeys = items
        symbolStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        rightStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for k in items {
            let b = key(title: k.image == nil ? k.label : nil, image: k.image,
                        accessibility: String(localized: k.name)) { [weak self] in self?.perform(k.action) }
            (k.pinsRight ? rightStack : symbolStack).addArrangedSubview(b)
            if k.action == .undo { undoButton = b }
            if k.action == .redo { redoButton = b }
        }
        setUndoState(canUndo: undoState.canUndo, canRedo: undoState.canRedo)
        symbolScroll.setContentOffset(.zero, animated: false)
        updateKeysVisibility(hadKeys: hadKeys)
    }

    private func perform(_ action: KeyBarKey.Action) {
        switch action {
        case .insert(let text): onInsert?(text)
        case .toggleComment: onToggleComment?()
        case .undo: onUndo?()
        case .redo: onRedo?()
        case .dismiss: onDismiss?()
        }
    }

    func setUndoState(canUndo: Bool, canRedo: Bool) {
        undoState = (canUndo, canRedo)
        undoButton?.isEnabled = canUndo
        redoButton?.isEnabled = canRedo
    }

    /// Shows the completions; `selected` is highlighted (the one Tab on a
    /// hardware keyboard inserts), nil for none.
    func setCompletions(_ items: [Completion], selected: Int? = nil) {
        if items != completions {
            let wasEmpty = completions.isEmpty
            completions = items
            selectedCompletion = nil
            suggestionStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            if wasEmpty != items.isEmpty {
                // Show the completion row only while there are completions.
                suggestionScroll.isHidden = items.isEmpty
                suggestionHeight.constant = items.isEmpty ? 0 : Self.suggestionsHeight - 6
                invalidateIntrinsicContentSize()
                onHeightChange?(intrinsicContentSize.height)
            }
            for item in items {
                let button = UIButton(configuration: Self.completionConfig(item, selected: false),
                                      primaryAction: UIAction { [weak self] _ in self?.onCompletion?(item) })
                button.accessibilityLabel = item.label
                suggestionStack.addArrangedSubview(button)
            }
            suggestionScroll.setContentOffset(.zero, animated: false)
        }
        guard selected != selectedCompletion else { return }
        let buttons = suggestionStack.arrangedSubviews.compactMap { $0 as? UIButton }
        for i in [selectedCompletion, selected].compactMap({ $0 }) where i < buttons.count {
            buttons[i].configuration = Self.completionConfig(items[i], selected: i == selected)
            buttons[i].isSelected = i == selected
        }
        selectedCompletion = selected
        if let selected, selected < buttons.count {
            suggestionScroll.layoutIfNeeded()
            suggestionScroll.scrollRectToVisible(buttons[selected].frame.insetBy(dx: -12, dy: 0), animated: true)
        }
    }

    private static func completionConfig(_ item: Completion, selected: Bool) -> UIButton.Configuration {
        var config = selected ? UIButton.Configuration.prominentGlass() : .glass()
        config.baseForegroundColor = selected ? .white : .label
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        var title = AttributedString(item.label)
        title.font = .monospacedSystemFont(ofSize: 15, weight: .medium)
        config.attributedTitle = title
        if let detail = item.detail, !detail.isEmpty {
            var sub = AttributedString(detail.count > 40 ? String(detail.prefix(40)) + "…" : detail)
            sub.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            sub.foregroundColor = selected ? UIColor.white.withAlphaComponent(0.8) : .secondaryLabel
            config.attributedSubtitle = sub
            config.titleAlignment = .leading
            config.titlePadding = 0
        }
        config.image = UIImage(systemName: icon(for: item.kind))?
            .withConfiguration(UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        let tint = selected ? UIColor.white : Self.tint(for: item.kind)
        config.imageColorTransformer = UIConfigurationColorTransformer { _ in tint }
        config.imagePadding = 6
        return config
    }

    private static func icon(for kind: String) -> String {
        switch kind {
        case "func": return "f.square"
        case "type": return "t.square"
        case "var", "local": return "v.square"
        case "const": return "c.square"
        case "package": return "shippingbox"
        case "keyword": return "k.square"
        case "snippet": return "curlybraces.square"
        default: return "b.square"
        }
    }

    private static func tint(for kind: String) -> UIColor {
        switch kind {
        case "func": return .systemBlue
        case "type": return .systemPurple
        case "keyword", "snippet": return .systemPink
        case "package": return .systemBrown
        default: return .systemGray
        }
    }

    private func key(title: String? = nil, image: String? = nil, accessibility: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.glass()
        config.baseForegroundColor = .label
        config.cornerStyle = .capsule
        if let title {
            var t = AttributedString(title)
            t.font = .monospacedSystemFont(ofSize: 18, weight: .medium)
            config.attributedTitle = t
            config.titleLineBreakMode = .byClipping
        }
        if let image {
            config.image = UIImage(systemName: image)
        }
        let b = UIButton(configuration: config, primaryAction: UIAction { _ in
            UIDevice.current.playInputClick()
            action()
        })
        b.accessibilityLabel = accessibility
        if title == nil {
            b.widthAnchor.constraint(equalToConstant: Self.iconKeyWidth).isActive = true
        } else {
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        }
        // Keys keep their size; the symbol row scrolls instead.
        b.setContentCompressionResistancePriority(.required, for: .horizontal)
        return b
    }
}

extension KeyboardAccessoryView: UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}
