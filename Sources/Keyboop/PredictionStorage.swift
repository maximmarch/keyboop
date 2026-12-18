import Foundation

/// Split mutable model and term stores for pilot bundles. Keep the existing installed
/// and local development paths so upgrading cannot make a user's dictionary disappear.
enum PredictionStorage {
    static func root(
        support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
        bundleID: String? = Bundle.main.bundleIdentifier
    ) -> URL {
        guard let id = bundleID, id.hasPrefix("ru.keyboop.app.stage") else {
            return support.appendingPathComponent("Keyboop", isDirectory: true)
        }
        let safe = id.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "-", options: .regularExpression)
        return support.appendingPathComponent("Keyboop-\(safe)", isDirectory: true)
    }
}
