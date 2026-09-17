import Foundation
import Combine

class SettingsManager: ObservableObject {
    static let shared = SettingsManager()
    
    private let defaults = UserDefaults.standard
    private let settingsKey = "taskReminderSettings"
    private var cancellables = Set<AnyCancellable>()
    
    @Published var settings: SettingsModel {
        didSet {
            observeChanges()
            save()
        }
    }
    
    private init() {
        if let data = defaults.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(SettingsModel.self, from: data) {
            settings = decoded
        } else {
            settings = SettingsModel()
        }
        observeChanges()
    }
    
    private func observeChanges() {
        cancellables.removeAll()
        settings.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            DispatchQueue.main.async {
                self?.save()
            }
        }.store(in: &cancellables)
    }
    
    func save() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: settingsKey)
        }
    }
    
    func resetToDefaults() {
        settings = SettingsModel()
        save()
    }
}
