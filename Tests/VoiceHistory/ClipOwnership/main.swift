import CryptoKit
import Foundation

enum AppSettings {
    struct Options { var voiceSaveAudio = true }
    static let shared = Options()
}
enum VoiceHistory { static let storageKey: SymmetricKey? = SymmetricKey(size: .bits256) }
func kbLog(_ text: String) {}
let key = VoiceHistory.storageKey!
let fm = FileManager.default
let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try fm.createDirectory(at: directory, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: directory) }
func makeFile(_ data: Data) throws -> String {
    let id = UUID().uuidString
    try data.write(to: directory.appendingPathComponent(id + ".enc"))
    return id
}
let attachment = VoiceClips.prepareEncoded(Data([1, 2, 3]), wave: [1], duration: 1)!
let owned = try makeFile(attachment.ciphertext)
let referenced = try makeFile(attachment.ciphertext)
_ = try makeFile(Data("user note".utf8))
_ = try makeFile(AES.GCM.seal(Data([4]), using: SymmetricKey(size: .bits256)).combined!)
try attachment.ciphertext.write(to: directory.appendingPathComponent("note.enc"))
try fm.createSymbolicLink(at: directory.appendingPathComponent(UUID().uuidString + ".enc"),
                          withDestinationURL: directory.appendingPathComponent(owned + ".enc"))
let orphans = try VoiceClips.legacyOrphans(in: directory, excluding: [referenced], keys: { [key] })
precondition(orphans == [owned])
print("PASS legacy audio purge selects only authenticated unreferenced regular clips")
