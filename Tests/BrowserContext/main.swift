import Darwin
import Foundation

func kbLog(_ message: String) {}
let suite = "ru.keyboop.fixture." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
let rules = SiteRuleStore(defaults: defaults)
let chrome = "com.google.Chrome"
let beta = "com.google.Chrome.beta"
var foreground = chrome
let provider = WebsiteContextProvider(rules: rules, identifyPeer: { _ in chrome }, frontmostBundleID: { foreground })
func packet(_ domain: String, incognito: Bool) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["type": "context", "browser": "chrome", "incognito": incognito,
                                                "focused": true, "domain": domain])
}
let ordinary = try packet("normal.example", incognito: false)
let hidden = try packet("private.example", incognito: true)
precondition(provider.blocksPrivateReplyContext(in: chrome))
precondition(provider.learningScope(in: chrome) == nil && provider.learningScope(in: "com.apple.TextEdit") != nil)
provider.injectTestMessage(ordinary, bundleID: chrome)
precondition(!provider.blocksPrivateReplyContext(in: chrome))
let originalScope = provider.learningScope(in: chrome)!
provider.injectTestMessage(ordinary, bundleID: chrome)
precondition(originalScope == provider.learningScope(in: chrome))
for incomplete: [String: Any] in [
    ["type": "context", "focused": true],
    ["type": "context", "incognito": false],
    ["type": "context", "incognito": 0, "focused": true]
] {
    provider.injectTestMessage(try JSONSerialization.data(withJSONObject: incomplete), bundleID: chrome)
    precondition(provider.learningScope(in: chrome) == nil && provider.blocksPrivateReplyContext(in: chrome),
                 "a missing or malformed privacy signal must revoke learning")
    provider.injectTestMessage(ordinary, bundleID: chrome)
}
provider.injectTestMessage(hidden, bundleID: chrome)
precondition(provider.learningScope(in: chrome) == nil)
precondition(provider.activeSiteForQuickAdd() == nil && provider.blocksPrivateReplyContext(in: chrome))
rules.trackIncognito = true
provider.injectTestMessage(hidden, bundleID: chrome)
precondition(provider.learningScope(in: chrome) == nil, "private site rules must not opt in to learning")
provider.injectTestMessage(ordinary, bundleID: chrome)
precondition(provider.learningScope(in: chrome) != nil && provider.learningScope(in: chrome) != originalScope,
             "returning to a tab must not authorize pending learning from an earlier session")
provider.injectTestMessage(hidden, bundleID: chrome)
precondition(provider.activeSiteForQuickAdd()?.domain == "private.example" && provider.blocksPrivateReplyContext(in: chrome))
let blur = try JSONSerialization.data(withJSONObject: ["type": "context", "browser": "chrome", "focused": false])
provider.injectTestMessage(blur, bundleID: chrome)
rules.trackIncognito = false
precondition(provider.activeSiteForQuickAdd() == nil)
provider.privateRulePreferenceChanged()
provider.injectTestMessage(Data(), bundleID: chrome)  // serialize behind the update
precondition(provider.activeSiteForQuickAdd() == nil)
provider.clearTestClients()
print("Browser context privacy and preference changes passed.")

provider.injectTestMessage(ordinary, bundleID: chrome)
foreground = beta
provider.requestFreshContext(forBundleID: beta)
precondition(provider.snapshot(forBundleID: beta).status == .unknown)
precondition(provider.activeSiteForQuickAdd() == nil && provider.blocksPrivateReplyContext(in: beta))
provider.injectTestMessage(hidden, clientID: 2, bundleID: nil)
precondition(provider.snapshot(forBundleID: beta).status == .unknown)
provider.injectTestMessage(hidden, clientID: 3, bundleID: beta)
provider.injectTestMessage(ordinary, bundleID: chrome)
precondition(provider.snapshot(forBundleID: beta).status == .incognitoBlocked)
precondition(provider.activeSiteForQuickAdd() == nil && provider.blocksPrivateReplyContext(in: beta))
precondition(provider.snapshot(forBundleID: chrome).activeDomain == "normal.example")
provider.injectTestMessage(try packet("beta.example", incognito: false), clientID: 3, bundleID: beta)
provider.injectTestMessage(blur, bundleID: chrome)
precondition(provider.activeSiteForQuickAdd()?.domain == "beta.example")
foreground = "ru.keyboop"
provider.injectTestMessage(blur, clientID: 3, bundleID: beta)
precondition(provider.activeSiteForQuickAdd()?.domain == "beta.example")
precondition(provider.blocksPrivateReplyContext(in: beta))
provider.clearTestClients()
foreground = chrome
print("Stable, Beta, unknown socket owner and delayed profile messages passed.")

let archiveKey = "siteRulesSchemaV1"
let saved = SiteRule(domainPattern: "existing.example")
let valid = SiteRuleSchema(trackIncognito: true, rules: [saved])
let future = SiteRuleSchema(schemaVersion: 2, trackIncognito: true, rules: [saved])
let validBytes = try JSONEncoder().encode(valid)
defaults.set(validBytes, forKey: archiveKey)
precondition(SiteRuleStore(defaults: defaults).allRules == [saved])
var invalidEntry = try JSONSerialization.jsonObject(with: validBytes) as! [String: Any]
var badRules = invalidEntry["rules"] as! [[String: Any]]
badRules[0]["browser"] = "unsupported"
invalidEntry["rules"] = badRules
for bytes in [try JSONSerialization.data(withJSONObject: invalidEntry), try JSONEncoder().encode(future), Data([0xff])] {
    defaults.set(bytes, forKey: archiveKey)
    let store = SiteRuleStore(defaults: defaults)
    precondition(store.isReadOnly && !store.trackIncognito)
    store.trackIncognito = true
    store.remove(id: saved.id)
    store.setEnabled(id: saved.id, enabled: false)
    do {
        try store.upsert(saved)
        fatalError("unexpected write to unreadable archive")
    } catch SiteRuleStore.StoreError.unreadableArchive {}
    precondition(defaults.data(forKey: archiveKey) == bytes && SiteRuleStore(defaults: defaults).isReadOnly)
    store.resetUnreadableArchive()
    precondition(defaults.data(forKey: archiveKey + ".backup") == bytes)
    precondition(!store.isReadOnly && !store.trackIncognito && store.allRules.isEmpty)
    try store.upsert(saved)
    precondition(SiteRuleStore(defaults: defaults).rule(id: saved.id) != nil)
}
defaults.set("invalid preferences type", forKey: archiveKey)
let wrongType = SiteRuleStore(defaults: defaults)
wrongType.trackIncognito = true
precondition(wrongType.isReadOnly && defaults.string(forKey: archiveKey) == "invalid preferences type")
print("Site rules with malformed, unsupported or incorrectly typed archives passed.")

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
