import CallTapCore
import Foundation
import Speech

/// Model install state for the macOS 26 modules, through `AssetInventory`.
///
/// Two traps measured on this API (docs/research/PHASE1.md R1.1c and the
/// Phase 2 probe): `AssetInventory.status(forModules:)` reported `.supported`
/// for an installed model, so readiness is "no installation request"; and
/// `assetInstallationRequest(supporting:)` silently *reserves* the locale,
/// one of only `maximumReservedLocales` (5) slots, even when nothing is
/// downloaded. `availability` therefore gives back a reservation it created
/// just by asking, and `install` frees a slot before reserving a new one.
@available(macOS 26, *)
enum SpeechAssets {
    static func availability(of module: any SpeechModule, locale: Locale, installed: [Locale]) async -> Availability {
        if installed.contains(where: { LocaleCatalog.same($0, locale) }) { return .ready }
        let reservedBefore = await AssetInventory.reservedLocales
        do {
            guard try await AssetInventory.assetInstallationRequest(supporting: [module]) != nil else {
                return .ready
            }
            if !reservedBefore.contains(where: { LocaleCatalog.same($0, locale) }) {
                await AssetInventory.release(reservedLocale: locale)
            }
            return .needsDownload
        } catch {
            // All slots taken: not installed (checked above), and `install` makes room.
            Log.transcription.info("asset request for \(locale.identifier, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return .needsDownload
        }
    }

    static func install(module: any SpeechModule, locale: Locale,
                        progress: @escaping @Sendable (Double) -> Void) async throws {
        await makeRoom(for: locale)
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) else {
            progress(1)
            return
        }
        Log.transcription.info("downloading speech model for \(locale.identifier, privacy: .public)")
        // `Progress` is KVO-only; polling keeps the callback off arbitrary KVO threads.
        let reporter = Task {
            while !Task.isCancelled {
                progress(request.progress.fractionCompleted)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        defer { reporter.cancel() }
        try await request.downloadAndInstall()
        progress(1)
    }

    /// Frees the oldest of our reservations when every slot is taken. The
    /// released model stays on disk until the system needs the space, and
    /// `prepare()` can fetch it again.
    private static func makeRoom(for locale: Locale) async {
        let reserved = await AssetInventory.reservedLocales
        guard !reserved.contains(where: { LocaleCatalog.same($0, locale) }),
              reserved.count >= AssetInventory.maximumReservedLocales,
              let oldest = reserved.first else { return }
        Log.transcription.info("releasing speech locale \(oldest.identifier, privacy: .public) to make room")
        await AssetInventory.release(reservedLocale: oldest)
    }
}
