import Foundation
import CoreAudio

/// Громкость системного вывода: приглушить на время диктовки и вернуть как было.
///
/// Зачем (просьба автора 30.07): человек диктует, а в наушниках играет музыка или идёт видео. Она
/// лезет в микрофон и мешает распознаванию, а главное — мешает самому человеку говорить.
///
/// ⚠️ Почему ГРОМКОСТЬ, а не «поставить медиа на паузу». Пауза делается медиа-клавишей, то есть
/// системным событием, и попадает она в то приложение, которое macOS сейчас считает «главным
/// источником». Когда открыты вкладка с ютубом, музыка и созвон, угадать это невозможно: на паузу
/// встанет не то, что играет, а иногда всё сразу. Громкость же принадлежит устройству вывода и
/// ведёт себя одинаково всегда (разбор с автором 30.07).
enum SystemVolume {

    private static let ducker = OutputVolumeDucker(outputs: channels, read: read, write: write)
    static func duck(to level: Float) { ducker.duck(to: level) }
    static func restore() { ducker.restore() }
    static func restoreForTermination() { ducker.restoreImmediately() }

    private static func channels() -> [OutputVolumeChannel] {
        guard let device = defaultOutputDevice() else { return [] }
        var result: [OutputVolumeChannel] = []
        for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            let channel = OutputVolumeChannel(device: device, element: element)
            var address = channel.address
            var settable = DarwinBoolean(false)
            guard AudioObjectHasProperty(device, &address),
                  AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue else { continue }
            result.append(channel)
            if element == kAudioObjectPropertyElementMain { break }
        }
        return result
    }

    private static func read(_ channel: OutputVolumeChannel) -> Float? {
        var address = channel.address
        var value: Float32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(channel.device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func write(_ channel: OutputVolumeChannel, _ volume: Float) -> Bool {
        var address = channel.address
        var value = volume
        return AudioObjectSetPropertyData(channel.device, &address, 0, nil,
                                          UInt32(MemoryLayout.size(ofValue: value)), &value) == noErr
    }

    private static func defaultOutputDevice() -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr,
              dev != kAudioObjectUnknown else { return nil }
        return dev
    }
}

struct OutputVolumeChannel: Hashable {
    let device: AudioDeviceID
    let element: AudioObjectPropertyElement
    var address: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                   mScope: kAudioDevicePropertyScopeOutput, mElement: element)
    }
}

/// Owned on the main queue. Every step uses the hardware channel captured before ducking.
final class OutputVolumeDucker {
    private struct Change {
        let original: Float
        var last: Float
        var from: Float
        var target: Float
    }
    private var changes: [OutputVolumeChannel: Change] = [:]
    private let outputs: () -> [OutputVolumeChannel]
    private let read: (OutputVolumeChannel) -> Float?
    private let write: (OutputVolumeChannel, Float) -> Bool
    private var timer: DispatchSourceTimer?
    private var restoring = false

    init(outputs: @escaping () -> [OutputVolumeChannel], read: @escaping (OutputVolumeChannel) -> Float?,
         write: @escaping (OutputVolumeChannel, Float) -> Bool) {
        self.outputs = outputs
        self.read = read
        self.write = write
    }

    func duck(to level: Float) {
        if restoring {
            // A second dictation can begin before the preceding restore fade has finished.
            advance(to: 1)
        }
        guard changes.isEmpty else { return }
        let target = max(0, min(1, level))
        for channel in outputs() {
            guard let value = read(channel), value > target else { continue }
            changes[channel] = Change(original: value, last: value, from: value, target: target)
        }
        fade()
    }

    func restore() {
        guard !changes.isEmpty, !restoring else { return }
        restoring = true
        for (channel, var change) in changes {
            change.from = change.last
            change.target = change.original
            changes[channel] = change
        }
        fade()
    }

    func restoreImmediately() {
        restore()
        if restoring { advance(to: 1) }
    }

    private func fade() {
        timer?.cancel()
        timer = nil
        guard !changes.isEmpty else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        var step = 0
        t.schedule(deadline: .now(), repeating: .milliseconds(12))
        t.setEventHandler { [weak self] in
            step += 1
            self?.advance(to: min(1, Float(step) / 15))
        }
        timer = t
        t.resume()
    }

    private func advance(to progress: Float) {
        let eased = progress * progress * (3 - 2 * progress)
        for (channel, var change) in changes {
            guard let current = read(channel), abs(current - change.last) <= 0.02 else {
                // Hardware disappeared or the user changed this channel. Leave its level alone.
                changes[channel] = nil
                continue
            }
            let next = change.from + (change.target - change.from) * eased
            if write(channel, next) {
                change.last = read(channel) ?? next
                changes[channel] = change
            } else {
                changes[channel] = nil
            }
        }
        if progress == 1 || changes.isEmpty {
            timer?.cancel()
            timer = nil
            if restoring { changes.removeAll(); restoring = false }
        }
    }
}
