import AppKit

class SoundManager {
    static let shared = SoundManager()
    
    enum Sound: String, CaseIterable {
        case reminder, completion, streakMilestone
    }
    
    private var players: [Sound: NSSound] = [:]
    
    init() {
        for sound in Sound.allCases {
            if let url = Bundle.main.url(forResource: sound.rawValue, withExtension: "aiff") {
                players[sound] = NSSound(contentsOf: url, byReference: false)
            } else {
                switch sound {
                case .reminder: players[sound] = NSSound(named: "Pop")
                case .completion: players[sound] = NSSound(named: "Funk")
                case .streakMilestone: players[sound] = NSSound(named: "Submarine")
                }
            }
        }
    }
    
    func play(_ sound: Sound) {
        guard SettingsManager.shared.settings.soundEnabled else { return }
        let player = players[sound]
        player?.volume = Float(SettingsManager.shared.settings.soundVolume)
        player?.play()
    }
}
