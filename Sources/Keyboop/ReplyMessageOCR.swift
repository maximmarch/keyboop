import AppKit
import ScreenCaptureKit
import Vision

enum ReplyMessageOCR {
    // Called only on the AX worker, for a known quotation or incoming bubble in the focused window.
    static func capture(in box: CGRect, window: CGRect, pid: pid_t, active: @escaping () -> Bool) -> CGImage? {
        guard #available(macOS 14.0, *), CGPreflightScreenCaptureAccess(), window.contains(box),
              box.width >= 12, box.height >= 8, box.width * box.height <= 650_000, active() else { return nil }
        let result = DispatchSemaphore(value: 0)
        var region: CGImage?
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { content, _ in
            let windows = content?.windows.filter {
                $0.owningApplication?.processID == pid && $0.windowLayer == 0 &&
                    abs($0.frame.minX - window.minX) < 2 && abs($0.frame.minY - window.minY) < 2 &&
                    abs($0.frame.width - window.width) < 2 && abs($0.frame.height - window.height) < 2
            } ?? []
            guard active(), windows.count == 1, let match = windows.first else { result.signal(); return }
            let filter = SCContentFilter(desktopIndependentWindow: match)
            let config = SCStreamConfiguration()
            config.sourceRect = box.offsetBy(dx: -match.frame.minX, dy: -match.frame.minY)
            config.width = Int(ceil(box.width * 2))
            config.height = Int(ceil(box.height * 2))
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, _ in
                region = image
                result.signal()
            }
        }
        guard result.wait(timeout: .now() + .milliseconds(350)) == .success, let region, active() else { return nil }
        return region
    }

    static func recognize(_ image: CGImage) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ru-RU", "en-US"]
        request.usesLanguageCorrection = false
        do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { return nil }
        let words = (request.results ?? []).compactMap { observation -> String? in
            guard let best = observation.topCandidates(1).first, best.confidence >= 0.6 else { return nil }
            return best.string
        }
        return ReplyMessageText.bounded(words.joined(separator: "\n"))
    }
}
