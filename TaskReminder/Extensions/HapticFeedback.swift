import AppKit

enum HapticFeedback {
    static func trigger() {
        guard SettingsManager.shared.settings.hapticEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }
    
    static func triggerCompletion() {
        guard SettingsManager.shared.settings.hapticEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }
}
