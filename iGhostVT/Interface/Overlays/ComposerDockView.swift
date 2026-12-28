//
//  ComposerDockView.swift
//  iGhostVT
//

#if os(iOS) && !targetEnvironment(macCatalyst)
    import Combine
    import ImageIO
    import UIKit

    /// The active tab's message field over the keyboard: a draft of several lines, its attachments, and Send.
    /// One stays in the window for good, as the find dock does; the root controller places and shows it.
    final class ComposerDockView: UIView {
        private static let inset: CGFloat = 12
        private static let buttonSide: CGFloat = 36
        private static let grabberArea: CGFloat = 16
        private static let stripHeight: CGFloat = 64
        private static let spacing: CGFloat = 6
        private static let maximumLines: CGFloat = 6

        var composer: MessageComposer? {
            didSet {
                guard composer !== oldValue else { return }
                oldValue?.isEditing = false
                observe()
            }
        }

        /// The key bar of the terminal in front, which stays while the message has the keyboard.
        var keyBar: (() -> UIView?)? {
            get { field.keyBar }
            set { field.keyBar = newValue }
        }

        var onHeightChange: (() -> Void)?

        private let glass = GlassView(shape: .rounded(26), look: .card)
        private let grabber = UIView()
        private let strip = AttachmentStrip()
        private let field = ComposerTextView()
        private let placeholder = StyledLabel(.body, color: .placeholderText)
        private let add = BarButton(symbol: "plus", label: String(localized: "Attach"), side: buttonSide)
        private let send = UIButton(configuration: .filled())
        private var observations: Set<AnyCancellable> = []
        private var reportedHeight: CGFloat = 0

        init() {
            super.init(frame: .zero)
            addSubview(glass)
            grabber.backgroundColor = .tertiaryLabel
            grabber.layer.cornerRadius = 2.5
            for view in [grabber, strip, field, placeholder, add, send] {
                view.translatesAutoresizingMaskIntoConstraints = true
                glass.contentView.addSubview(view)
            }
            placeholder.text = String(localized: "Type a message")
            placeholder.isAccessibilityElement = false
            field.accessibilityLabel = String(localized: "Type a message")
            field.delegate = self
            field.onSend = { [weak self] in self?.sendMessage() }
            field.onClose = { [weak self] in self?.composer?.dismiss() }
            field.onPasteFiles = { [weak self] providers in
                guard let composer = self?.composer else { return }
                Task { await composer.attach(providers) }
            }
            strip.onRemove = { [weak self] in self?.composer?.remove($0) }

            add.showsMenuAsPrimaryAction = true
            add.menu = UIMenu(children: AttachmentPicker.Source.allCases.map { source in
                UIAction(title: source.title, image: UIImage(systemName: source.symbol)) { [weak self] _ in
                    guard let self, let composer else { return }
                    AttachmentPicker.present(source, over: self) { [weak composer] in await composer?.attach($0) }
                }
            })
            send.configuration?.cornerStyle = .capsule
            send.configuration?.contentInsets = .zero
            send.configuration?.image = UIImage(systemName: "arrow.up")
            send.configuration?.preferredSymbolConfigurationForImage = DS.symbolConfiguration(.control)
            send.accessibilityLabel = String(localized: "Send")
            send.addAction(UIAction { [weak self] _ in self?.sendMessage() }, for: .primaryActionTriggered)

            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swipedDown))
            swipe.direction = .down
            addGestureRecognizer(swipe)
            accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: String(localized: "Close")) { [weak self] _ in
                    self?.composer?.dismiss()
                    return true
                },
            ]
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        @objc private func swipedDown() {
            composer?.dismiss()
        }

        override func accessibilityPerformEscape() -> Bool {
            composer?.dismiss()
            return true
        }

        private func sendMessage() {
            guard let composer else { return }
            // Text still being composed belongs to the message.
            field.unmarkText()
            composer.text = field.text
            Task { await composer.send() }
        }

        // MARK: - The composer

        /// Each value arrives before the composer holds it, so what depends on several is read a turn later.
        private func observe() {
            observations = []
            field.unmarkText()
            show(text: composer?.text ?? "")
            guard let composer else {
                strip.show([], loading: 0)
                return field.releaseFocus()
            }
            Publishers.CombineLatest(composer.$attachments, composer.$loadingCount)
                .sink { [weak self] attachments, loading in
                    self?.strip.show(attachments, loading: loading)
                    self?.heightMayHaveChanged()
                }
                .store(in: &observations)
            Publishers.CombineLatest4(
                composer.$text, composer.$attachments, composer.$loadingCount, composer.$isSending,
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateControls() }
            .store(in: &observations)
            composer.textDidReset
                .sink { [weak self] in self?.show(text: "") }
                .store(in: &observations)
            composer.$focusRequest
                .sink { [weak self] _ in self?.takeFocusIfAsked() }
                .store(in: &observations)
            composer.$isPresented
                .filter { !$0 }
                .sink { [weak self] _ in self?.field.releaseFocus() }
                .store(in: &observations)
            updateControls()
        }

        private func updateControls() {
            guard let composer else { return }
            send.isEnabled = composer.canSend
            send.configuration?.showsActivityIndicator = composer.isSending
            add.isEnabled = !composer.isSending
        }

        private func show(text: String) {
            if field.text != text {
                field.text = text
            }
            placeholder.isHidden = !text.isEmpty
            heightMayHaveChanged()
        }

        /// A turn later, when the menu or the tab switch it came from is done with the focus.
        private func takeFocusIfAsked() {
            DispatchQueue.main.async { [weak self] in
                guard let self, window != nil, let composer, composer.isPresented, composer.takeFocusRequest() else {
                    return
                }
                _ = field.becomeFirstResponder()
            }
        }

        // MARK: - Layout

        /// With nothing in it but one line: what the terminal makes room for. Anything more lies over the terminal,
        /// which would otherwise be resized with every line.
        var restingHeight: CGFloat {
            Self.grabberArea + lineHeight + Self.spacing + Self.buttonSide + Self.inset
        }

        func height(width: CGFloat) -> CGFloat {
            let more = max(0, fieldHeight(width: width) - lineHeight)
            return restingHeight + more + (strip.isEmpty ? 0 : Self.stripHeight + Self.spacing)
        }

        private var lineHeight: CGFloat {
            ceil(field.font?.lineHeight ?? 20) + field.textContainerInset.top + field.textContainerInset.bottom
        }

        private func fieldHeight(width: CGFloat) -> CGFloat {
            let room = CGSize(width: max(1, width - 2 * Self.inset), height: .greatestFiniteMagnitude)
            let limit = lineHeight + (Self.maximumLines - 1) * ceil(field.font?.lineHeight ?? 20)
            return min(limit, max(lineHeight, ceil(field.sizeThatFits(room).height)))
        }

        private func heightMayHaveChanged() {
            guard bounds.width > 0 else { return }
            let height = height(width: bounds.width)
            guard height != reportedHeight else { return }
            reportedHeight = height
            onHeightChange?()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            glass.frame = bounds
            let width = max(0, bounds.width - 2 * Self.inset)
            grabber.frame = CGRect(x: bounds.midX - 18, y: 6, width: 36, height: 5)
            var y = Self.grabberArea
            if !strip.isEmpty {
                strip.frame = CGRect(x: Self.inset, y: y, width: width, height: Self.stripHeight)
                y += Self.stripHeight + Self.spacing
            }
            let fieldHeight = fieldHeight(width: bounds.width)
            field.frame = CGRect(x: Self.inset, y: y, width: width, height: fieldHeight)
            placeholder.frame = CGRect(x: Self.inset + 5, y: y, width: max(0, width - 5), height: lineHeight)
            let row = bounds.height - Self.inset - Self.buttonSide
            let isRightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
            let start = CGRect(x: Self.inset, y: row, width: Self.buttonSide, height: Self.buttonSide)
            let end = CGRect(x: bounds.width - Self.inset - Self.buttonSide, y: row, width: Self.buttonSide, height: Self.buttonSide)
            add.frame = isRightToLeft ? end : start
            send.frame = isRightToLeft ? start : end
        }

        override func traitCollectionDidChange(_ previous: UITraitCollection?) {
            super.traitCollectionDidChange(previous)
            if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
                setNeedsLayout()
                heightMayHaveChanged()
            }
        }
    }

    extension ComposerDockView: UITextViewDelegate {
        func textViewDidChange(_ textView: UITextView) {
            composer?.text = textView.text
            placeholder.isHidden = !textView.text.isEmpty
            heightMayHaveChanged()
            setNeedsLayout()
        }

        /// The field is emptied once a message has gone, along with anything written since.
        func textView(_: UITextView, shouldChangeTextIn _: NSRange, replacementText _: String) -> Bool {
            composer?.isSending != true
        }

        func textViewDidBeginEditing(_: UITextView) {
            composer?.isEditing = true
        }

        func textViewDidEndEditing(_: UITextView) {
            composer?.isEditing = false
        }
    }

    // MARK: - The Field

    private final class ComposerTextView: UITextView {
        var keyBar: (() -> UIView?)?
        var onSend: (() -> Void)?
        var onClose: (() -> Void)?
        var onPasteFiles: (([NSItemProvider]) -> Void)?

        init() {
            super.init(frame: .zero, textContainer: nil)
            backgroundColor = .clear
            font = .preferredFont(forTextStyle: .body)
            adjustsFontForContentSizeCategory = true
            textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
            // What is written may be a command: nothing is to change its quotes, dashes or first letter.
            autocapitalizationType = .none
            smartDashesType = .no
            smartQuotesType = .no
            smartInsertDeleteType = .no
            focusEffect = nil
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var inputAccessoryView: UIView? {
            get { keyBar?() }
            set {}
        }

        /// A turn later: whoever takes over the keyboard has done so by then, and it does not go down in between.
        func releaseFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let self, isFirstResponder else { return }
                guard (delegate as? ComposerDockView)?.composer?.isPresented != true else { return }
                resignFirstResponder()
            }
        }

        override var keyCommands: [UIKeyCommand]? {
            guard markedTextRange == nil else { return super.keyCommands }
            let send = UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(sendPressed))
            let close = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(closePressed))
            for command in [send, close] {
                command.wantsPriorityOverSystemBehavior = true
            }
            return (super.keyCommands ?? []) + [send, close]
        }

        @objc private func sendPressed() {
            onSend?()
        }

        @objc private func closePressed() {
            onClose?()
        }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)), TerminalDropDelegate.pasteNeedsUpload() {
                return true
            }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            guard TerminalDropDelegate.pasteNeedsUpload() else { return super.paste(sender) }
            onPasteFiles?(UIPasteboard.general.itemProviders)
        }
    }

    // MARK: - Attachments

    private final class AttachmentStrip: UIScrollView {
        var onRemove: ((MessageComposer.Attachment) -> Void)?
        private let row = UIStackView()
        private var tiles: [UUID: AttachmentTile] = [:]
        private(set) var isEmpty = true

        init() {
            super.init(frame: .zero)
            showsHorizontalScrollIndicator = false
            row.spacing = 8
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor),
                row.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor),
                row.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor),
                row.heightAnchor.constraint(equalTo: frameLayoutGuide.heightAnchor),
            ])
            isHidden = true
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func show(_ attachments: [MessageComposer.Attachment], loading: Int) {
            isEmpty = attachments.isEmpty && loading == 0
            isHidden = isEmpty
            row.arrangedSubviews.forEach { $0.removeFromSuperview() }
            let kept = tiles
            tiles = [:]
            for attachment in attachments {
                let tile = kept[attachment.id] ?? AttachmentTile(attachment) { [weak self] in self?.onRemove?(attachment) }
                tiles[attachment.id] = tile
                row.addArrangedSubview(tile)
            }
            for _ in 0 ..< loading {
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                spinner.backgroundColor = .tertiarySystemFill
                spinner.layer.cornerRadius = AttachmentTile.radius
                spinner.widthAnchor.constraint(equalTo: spinner.heightAnchor).isActive = true
                row.addArrangedSubview(spinner)
            }
        }
    }

    /// An image as its picture, any other file as its name.
    private final class AttachmentTile: UIView {
        static let radius: CGFloat = 12
        private static let pixels = 256

        init(_ attachment: MessageComposer.Attachment, onRemove: @escaping () -> Void) {
            super.init(frame: .zero)
            backgroundColor = .tertiarySystemFill
            layer.cornerRadius = Self.radius
            layer.cornerCurve = .continuous
            clipsToBounds = true
            if let picture = Self.thumbnail(of: attachment.path) {
                let image = UIImageView(image: picture)
                image.contentMode = .scaleAspectFill
                addSubview(image, insets: .zero)
                widthAnchor.constraint(equalTo: heightAnchor).isActive = true
            } else {
                let name = StyledLabel(.caption, color: .label)
                name.text = attachment.name
                name.numberOfLines = 2
                name.lineBreakMode = .byTruncatingMiddle
                addSubview(name, insets: NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 30))
                widthAnchor.constraint(equalToConstant: 140).isActive = true
            }
            var configuration = UIButton.Configuration.plain()
            configuration.contentInsets = .zero
            configuration.image = UIImage(
                systemName: "xmark.circle.fill",
                withConfiguration: UIImage.SymbolConfiguration(paletteColors: [.white, .black.withAlphaComponent(0.6)]),
            )
            let remove = UIButton(configuration: configuration, primaryAction: UIAction { _ in onRemove() })
            remove.configuration?.image = configuration.image
            remove.accessibilityLabel = String(localized: "Remove \(attachment.name)")
            remove.translatesAutoresizingMaskIntoConstraints = false
            addSubview(remove)
            NSLayoutConstraint.activate([
                remove.topAnchor.constraint(equalTo: topAnchor),
                remove.trailingAnchor.constraint(equalTo: trailingAnchor),
                remove.widthAnchor.constraint(equalToConstant: 30),
                remove.heightAnchor.constraint(equalToConstant: 30),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        /// Read small: a whole photo would take tens of megabytes for a picture of 64 points.
        private static func thumbnail(of path: String) -> UIImage? {
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(UIImage.init(cgImage:))
        }
    }
#endif
