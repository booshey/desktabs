import AppKit
import DeskTabsCore
import QuartzCore

/// Converts global AX coordinates (top-left origin, y down) to AppKit screen coordinates (bottom-left origin, y up).
func cocoaRect(fromAX r: CGRect, primaryHeight: CGFloat) -> CGRect {
    CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
}

private final class PreviewRootView: NSView {
    override var isFlipped: Bool { true }
}

/// Floating hover preview card displaying a live window screenshot (or app icon fallback) and full window title.
@MainActor
final class WindowPreviewPanel: NSPanel {
    private static let padding: CGFloat = 10
    private static let headerHeight: CGFloat = 22
    private static let headerGap: CGFloat = 8
    private static let maxPreviewSize = CGSize(width: 340, height: 220)

    private let effectView = NSVisualEffectView()
    private let appIconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let appNameLabel = NSTextField(labelWithString: "")
    private let previewContainer = NSView()
    private let previewImageView = NSImageView()
    private let fallbackIconView = NSImageView()
    private let fallbackHintLabel = NSTextField(wrappingLabelWithString: "")

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 320, height: 220),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: true)
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.autoresizingMask = [.width, .height]
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 12
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 1
        effectView.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor

        appIconView.imageScaling = .scaleProportionallyUpOrDown

        titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1

        appNameLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        appNameLabel.textColor = .secondaryLabelColor
        appNameLabel.alignment = .right
        appNameLabel.lineBreakMode = .byTruncatingTail
        appNameLabel.maximumNumberOfLines = 1

        previewContainer.wantsLayer = true
        previewContainer.layer?.cornerRadius = 7
        previewContainer.layer?.masksToBounds = true
        previewContainer.layer?.backgroundColor = NSColor(white: 0.14, alpha: 0.72).cgColor
        previewContainer.layer?.borderWidth = 0.5
        previewContainer.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor

        previewImageView.imageScaling = .scaleProportionallyUpOrDown
        previewImageView.imageAlignment = .alignCenter
        previewContainer.addSubview(previewImageView)

        fallbackIconView.imageScaling = .scaleProportionallyUpOrDown
        previewContainer.addSubview(fallbackIconView)

        fallbackHintLabel.font = .systemFont(ofSize: 11)
        fallbackHintLabel.textColor = .secondaryLabelColor
        fallbackHintLabel.alignment = .center
        fallbackHintLabel.maximumNumberOfLines = 2
        previewContainer.addSubview(fallbackHintLabel)

        let root = PreviewRootView()
        root.addSubview(effectView)
        effectView.addSubview(appIconView)
        effectView.addSubview(titleLabel)
        effectView.addSubview(appNameLabel)
        effectView.addSubview(previewContainer)
        contentView = root
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(title: String, appName: String, appIcon: NSImage?, windowSize: CGSize, image: NSImage?,
              hasScreenRecording: Bool, anchorAX: CGRect, barPosition: TabBarPosition,
              barFrameAX: CGRect, visibleFrameAX: CGRect, primaryHeight: CGFloat, animateMove: Bool) {
        let imageSize = TabBarLayout.previewImageSize(windowSize: windowSize, maxSize: Self.maxPreviewSize)
        let cardWidth = max(210, imageSize.width + 2 * Self.padding)
        let cardHeight = Self.padding + Self.headerHeight + Self.headerGap + imageSize.height + Self.padding
        let cardSize = CGSize(width: cardWidth, height: cardHeight)

        let axFrame = TabBarLayout.previewCardFrame(
            anchorRect: anchorAX,
            cardSize: cardSize,
            barPosition: barPosition,
            barFrame: barFrameAX,
            visibleFrame: visibleFrameAX
        )
        let cocoaFrame = cocoaRect(fromAX: axFrame, primaryHeight: primaryHeight)

        appIconView.image = appIcon
        fallbackIconView.image = appIcon
        let primaryText = title.isEmpty ? appName : title
        titleLabel.stringValue = primaryText
        let showSecondaryApp = !appName.isEmpty && appName != primaryText
        appNameLabel.stringValue = showSecondaryApp ? appName : ""
        appNameLabel.isHidden = !showSecondaryApp

        fallbackHintLabel.stringValue = hasScreenRecording
            ? ""
            : "Enable Screen Recording in Settings for live previews"

        applyImage(image, hasScreenRecording: hasScreenRecording)
        layoutSubviews(cardSize: cardSize, imageSize: imageSize, showSecondaryApp: showSecondaryApp)

        if animateMove && isVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.animator().setFrame(cocoaFrame, display: true)
                self.animator().alphaValue = 1
            }
        } else {
            setFrame(cocoaFrame, display: true)
            alphaValue = 0
            orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                self.animator().alphaValue = 1
            }
        }
    }

    func updateImage(_ image: NSImage) {
        applyImage(image, hasScreenRecording: true)
    }

    func hide(animated: Bool) {
        guard isVisible else { return }
        if animated {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.10
                self.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    if self?.alphaValue == 0 { self?.orderOut(nil) }
                }
            })
        } else {
            alphaValue = 0
            orderOut(nil)
        }
    }

    private func applyImage(_ image: NSImage?, hasScreenRecording: Bool) {
        if let image {
            previewImageView.image = image
            previewImageView.isHidden = false
            fallbackIconView.isHidden = true
            fallbackHintLabel.isHidden = true
        } else {
            previewImageView.image = nil
            previewImageView.isHidden = true
            fallbackIconView.isHidden = false
            fallbackHintLabel.isHidden = hasScreenRecording
        }
    }

    private func layoutSubviews(cardSize: CGSize, imageSize: CGSize, showSecondaryApp: Bool) {
        let bounds = CGRect(origin: .zero, size: cardSize)
        contentView?.frame = bounds
        effectView.frame = bounds

        // effectView is non-flipped (AppKit bottom-left origin).
        let p = Self.padding
        let headerY = cardSize.height - p - Self.headerHeight
        let iconSize: CGFloat = 18
        appIconView.frame = CGRect(x: p, y: headerY + (Self.headerHeight - iconSize) / 2, width: iconSize, height: iconSize)

        let textLeft = p + iconSize + 7
        let availableTextWidth = max(40, cardSize.width - textLeft - p)
        if showSecondaryApp {
            appNameLabel.sizeToFit()
            let appW = min(appNameLabel.frame.width, availableTextWidth * 0.38)
            appNameLabel.frame = CGRect(x: cardSize.width - p - appW, y: headerY + 3, width: appW, height: 16)
            titleLabel.frame = CGRect(x: textLeft, y: headerY + 2, width: max(40, availableTextWidth - appW - 8), height: 18)
        } else {
            titleLabel.frame = CGRect(x: textLeft, y: headerY + 2, width: availableTextWidth, height: 18)
        }

        let previewX = ((cardSize.width - imageSize.width) / 2).rounded()
        previewContainer.frame = CGRect(x: previewX, y: p, width: imageSize.width, height: imageSize.height)
        previewImageView.frame = previewContainer.bounds

        let bigIcon: CGFloat = 48
        let hintHeight: CGFloat = fallbackHintLabel.isHidden ? 0 : 30
        let totalFallbackH = bigIcon + (hintHeight > 0 ? 8 + hintHeight : 0)
        let fallbackBaseY = ((imageSize.height - totalFallbackH) / 2).rounded()
        if hintHeight > 0 {
            fallbackHintLabel.frame = CGRect(x: 16, y: fallbackBaseY, width: imageSize.width - 32, height: hintHeight)
            fallbackIconView.frame = CGRect(x: ((imageSize.width - bigIcon) / 2).rounded(),
                                            y: fallbackBaseY + hintHeight + 8, width: bigIcon, height: bigIcon)
        } else {
            fallbackIconView.frame = CGRect(x: ((imageSize.width - bigIcon) / 2).rounded(),
                                            y: fallbackBaseY, width: bigIcon, height: bigIcon)
        }
    }
}
