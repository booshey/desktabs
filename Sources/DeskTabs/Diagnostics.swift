import Foundation

/// Live permission and service status shown in DeskTabs Settings.
@MainActor
final class Diagnostics: ObservableObject {
    enum Status { case ok, warning, error }

    @Published private(set) var accessibility = false
    @Published private(set) var screenRecording = false
    @Published private(set) var eventTapRunning = false

    var overall: Status {
        if !accessibility || !eventTapRunning { return .error }
        if !screenRecording { return .warning }
        return .ok
    }

    var permissions: Status { accessibility ? .ok : .error }
    var previews: Status { screenRecording ? .ok : .warning }

    var summary: String {
        if !accessibility { return "Accessibility permission is required to wrap and switch windows." }
        if !eventTapRunning { return "Event tap is not running. Try toggling Accessibility permission." }
        if !screenRecording { return "Ready. Grant Screen Recording for live hover previews." }
        return "All systems ready."
    }

    func update(eventTapRunning: Bool) {
        self.eventTapRunning = eventTapRunning
        run()
    }

    func run() {
        accessibility = PermissionsOnboarding.isTrusted(prompt: false)
        screenRecording = WindowThumbnailStore.hasScreenRecordingAccess
    }
}
