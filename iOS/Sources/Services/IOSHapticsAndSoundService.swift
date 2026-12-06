import AudioToolbox
import UIKit

/// Gentle tactile feedback + a soft system chime, gated by the user's sound setting.
@MainActor
final class IOSHapticsAndSoundService {

    enum Feedback {
        /// Starting a focus block.
        case start
        /// Finishing a block / completing a task.
        case success
        /// A countdown or rest reached its end.
        case chime
        /// Light selection tick (mode / category pills).
        case selection
        /// Something needs attention.
        case warning
    }

    /// Soft "Tink"-like system sound used for completions.
    private static let chimeSoundID: SystemSoundID = 1057
    /// Subtle tap for starting a block.
    private static let startSoundID: SystemSoundID = 1104

    var soundEnabled = true
    var hapticsEnabled = true

    private let impactLight = UIImpactFeedbackGenerator(style: .light)
    private let impactSoft = UIImpactFeedbackGenerator(style: .soft)
    private let notification = UINotificationFeedbackGenerator()
    private let selection = UISelectionFeedbackGenerator()

    func play(_ feedback: Feedback) {
        if hapticsEnabled {
            switch feedback {
            case .start: impactSoft.impactOccurred(intensity: 0.8)
            case .success: notification.notificationOccurred(.success)
            case .chime: impactLight.impactOccurred()
            case .selection: selection.selectionChanged()
            case .warning: notification.notificationOccurred(.warning)
            }
        }
        guard soundEnabled else { return }
        switch feedback {
        case .success, .chime: AudioServicesPlaySystemSound(Self.chimeSoundID)
        case .start: AudioServicesPlaySystemSound(Self.startSoundID)
        case .selection, .warning: break
        }
    }

    /// Warms up the Taptic Engine before an imminent interaction.
    func prepare() {
        guard hapticsEnabled else { return }
        impactSoft.prepare()
        notification.prepare()
    }
}
