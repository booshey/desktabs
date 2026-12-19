import AppKit
import CoreGraphics
import ScreenCaptureKit

/// Off-main actor that captures individual window previews via ScreenCaptureKit and returns Sendable `CGImage`s.
private actor ScreenCaptureWorker {
    func captureSingle(windowID: CGWindowID, maxWidth: Int, maxHeight: Int) async -> CGImage? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
              let scWindow = content.windows.first(where: { $0.windowID == windowID }) else {
            return nil
        }
        let frame = scWindow.frame
        guard frame.width >= 2, frame.height >= 2 else { return nil }
        let scale = min(CGFloat(maxWidth) / frame.width, CGFloat(maxHeight) / frame.height, 2.0)
        let targetW = max(2, Int((frame.width * scale).rounded()))
        let targetH = max(2, Int((frame.height * scale).rounded()))

        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let config = SCStreamConfiguration()
        config.width = targetW
        config.height = targetH
        config.showsCursor = false
        config.scalesToFit = true
        config.ignoreShadowsSingleWindow = true
        config.captureResolution = .best
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}

/// Caches on-demand high-resolution window previews for DeskTabs' hover preview card.
/// Never invokes ScreenCaptureKit unless Screen Recording permission has already been granted.
@MainActor
final class WindowThumbnailStore {
    private struct Entry {
        let image: NSImage
        let capturedAt: TimeInterval
    }

    private let worker = ScreenCaptureWorker()
    private var previews: [CGWindowID: Entry] = [:]
    private var previewTask: Task<Void, Never>?
    private var previewingID: CGWindowID?

    /// Non-prompting check for Screen Recording access.
    static var hasScreenRecordingAccess: Bool { CGPreflightScreenCaptureAccess() }

    /// Prompts macOS for Screen Recording access (or reveals DeskTabs in Screen Recording settings).
    @discardableResult
    static func requestScreenRecordingAccess() -> Bool { CGRequestScreenCaptureAccess() }

    static func openScreenRecordingSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    func preview(for id: CGWindowID) -> NSImage? {
        previews[id]?.image
    }

    /// Captures a high-resolution preview for the hovered window if missing or older than `staleAfter`.
    func refreshPreview(for id: CGWindowID, staleAfter: TimeInterval = 1.2,
                        onUpdate: @escaping @MainActor (CGWindowID, NSImage) -> Void) {
        guard Self.hasScreenRecordingAccess else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let entry = previews[id], now - entry.capturedAt < staleAfter { return }
        if previewingID == id && previewTask != nil { return }
        previewTask?.cancel()
        previewingID = id
        let worker = self.worker
        previewTask = Task { [weak self] in
            let cg = await worker.captureSingle(windowID: id, maxWidth: 720, maxHeight: 480)
            guard !Task.isCancelled, let self else { return }
            self.previewTask = nil
            self.previewingID = nil
            guard let cg else { return }
            let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            self.previews[id] = Entry(image: image, capturedAt: ProcessInfo.processInfo.systemUptime)
            onUpdate(id, image)
        }
    }

    func prune(keeping activeIDs: Set<CGWindowID>) {
        previews = previews.filter { activeIDs.contains($0.key) }
    }

    func clear() {
        previewTask?.cancel(); previewTask = nil
        previewingID = nil
        previews = [:]
    }
}
