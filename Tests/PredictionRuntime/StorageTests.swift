import Foundation

func testStorageBoundaries() {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    func location(_ id: String?) -> URL {
        PredictionStorage.root(support: root, bundleID: id)
    }
    let installed = location("ru.keyboop.app")
    let pilot = location("ru.keyboop.app.stage46")
    precondition(installed.lastPathComponent == "Keyboop" && location(nil) == installed)
    precondition(pilot.lastPathComponent == "Keyboop-ru.keyboop.app.stage46")
    precondition(pilot != installed && pilot != location("ru.keyboop.app.dev"))
    precondition(location("ru.keyboop.app.stage46/../Keyboop").deletingLastPathComponent().path == root.path)
}
