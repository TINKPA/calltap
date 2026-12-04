import CallTapCore
import Foundation
import Recording

/// `calltap transcribe <file> [--locale ID]`: one file through the same
/// engine choice the app makes, segments printed as they are recognized.
func transcribe(file: String, locale identifier: String?) async throws {
    let url = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
    guard FileManager.default.isReadableFile(atPath: url.path) else { throw CLIError("cannot read \(url.path)") }
    let locale = identifier.map(Locale.init(identifier:)) ?? .current
    let started = Date()
    let (engine, segments): (String, AsyncThrowingStream<Segment, any Error>)
    do {
        (engine, segments) = try await OnDeviceTranscription.transcribe(url, locale: locale)
    } catch {
        throw CLIError("cannot transcribe: \(error.description)")
    }
    print("# \(url.lastPathComponent) · \(locale.identifier(.bcp47)) · \(engine)")
    var count = 0
    do {
        for try await s in segments {
            count += 1
            let confidence = s.confidence.map { String(format: " (%.2f)", $0) } ?? ""
            print("[\(clockString(s.start))–\(clockString(s.end))]\(confidence) \(s.text)")
        }
    } catch {
        throw CLIError("transcription failed after \(count) segments: \(error.localizedDescription)")
    }
    print(String(format: "# %d segments in %.1f s", count, Date().timeIntervalSince(started)))
}
