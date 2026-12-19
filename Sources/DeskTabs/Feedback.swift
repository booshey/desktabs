import AppKit

/// Trackpad haptic feedback for tab switching and reordering.
@MainActor
final class Feedback {
    var hapticsEnabled = true

    /// A light alignment tick when switching or reordering tabs. Only felt on Force Touch trackpads.
    func tick() {
        guard hapticsEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}
