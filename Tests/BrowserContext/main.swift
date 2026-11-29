import Darwin
import Foundation

func kbLog(_ message: String) {}
let suite = "ru.keyboop.fixture." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
let rules = SiteRuleStore(defaults: defaults)
let provider = WebsiteContextProvider(rules: rules)
let chrome = "com.google.Chrome"
func packet(_ domain: String, incognito: Bool) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["type": "context", "browser": "chrome", "incognito": incognito,
                                                "focused": true, "domain": domain])
}
let ordinary = try packet("normal.example", incognito: false)
let hidden = try packet("private.example", incognito: true)
precondition(provider.blocksPrivateReplyContext(in: chrome))
provider.injectTestMessage(ordinary)
precondition(!provider.blocksPrivateReplyContext(in: chrome))
provider.injectTestMessage(hidden)
precondition(provider.activeSiteForQuickAdd() == nil && provider.blocksPrivateReplyContext(in: chrome))
rules.trackIncognito = true
provider.injectTestMessage(hidden)
precondition(provider.activeSiteForQuickAdd()?.domain == "private.example" && provider.blocksPrivateReplyContext(in: chrome))
let blur = try JSONSerialization.data(withJSONObject: ["type": "context", "browser": "chrome", "focused": false])
provider.injectTestMessage(blur)
rules.trackIncognito = false
precondition(provider.activeSiteForQuickAdd() == nil)
provider.privateRulePreferenceChanged()
provider.injectTestMessage(Data())  // serialize behind the update
precondition(provider.activeSiteForQuickAdd() == nil)
provider.clearTestClients()
print("Browser context privacy and preference changes passed.")

func until(_ predicate: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(3)
    while Date() < deadline {
        if predicate() { return true }
        Thread.sleep(forTimeInterval: 0.005)
    }
    return predicate()
}
func connectClient() -> Int32 {
    var sockets: [Int32] = [-1, -1]
    precondition(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
    provider.attachConnectedClient(sockets[0])
    return sockets[1]
}
func send(_ bytes: Data, to fd: Int32) {
    precondition(bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) } == bytes.count)
}
let fd = connectClient()
send(ordinary.prefix(5), to: fd)
send(ordinary.dropFirst(5) + Data([10]), to: fd)
precondition(until { provider.activeSiteForQuickAdd()?.domain == "normal.example" })
send(hidden.prefix(5), to: fd)
Darwin.close(fd)
precondition(until { !provider.isConnected })
let next = connectClient()
send(hidden + Data([10]), to: next)
precondition(until { provider.snapshot(forBundleID: chrome).status == .incognitoBlocked })
Darwin.close(next)
print("Fragmented frames, disconnect and fresh connection passed.")
provider.stop()
