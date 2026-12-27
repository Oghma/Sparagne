import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// File ▸ Restore from Backup…: the panel, the question and the relaunch
/// around `DatabaseRestore`. On the window itself rather than on `MainWindow`:
/// a database that does not open is when a backup is wanted most.
struct RestoreFromBackup: ViewModifier {
    let store: AppStore?
    let engine: SyncEngine?
    /// The database is still to be put back: no other may take its place.
    let isBlocked: Bool
    /// What this launch put in place, told once.
    @Binding var applied: DatabaseRestore.Applied?
    /// Why a backup was not restored, now or by this launch.
    @Binding var failure: Failure?

    /// The backup checked, while the alert asks.
    @State private var candidate: DatabaseRestore.Candidate?

    struct Failure: Identifiable {
        let id = UUID()
        let text: String
    }

    func body(content: Content) -> some View {
        content
            .onWindowCommand { command in
                if command == .restoreBackup { Task { await choose() } }
            }
            .alert(String(localized: "Replace the database with this backup?"), item: $candidate) { candidate in
                Button(String(localized: "Restore"), role: .destructive) {
                    Task { await restore(candidate) }
                }
                Button(String(localized: "Cancel"), role: .cancel) { candidate.discard() }
            } message: { candidate in
                Text(DatabaseRestore.confirmation(candidate, syncs: engine?.isLoggedIn == true))
            }
            .alert(String(localized: "The backup was not restored"), item: $failure) { _ in
                Button(String(localized: "OK"), role: .cancel) {}
            } message: { failure in
                Text(failure.text)
            }
            .alert(String(localized: "Backup restored"), item: $applied) { applied in
                if let kept = applied.kept {
                    Button(String(localized: "Show in Finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([kept])
                    }
                }
                Button(String(localized: "OK"), role: .cancel) {}
            } message: { applied in
                if let kept = applied.kept {
                    Text(String(localized: "The database from before is kept in Sparagne's Backups folder as \(kept.lastPathComponent)."))
                }
            }
    }

    private func choose() async {
        // A demo database is not the one a restore replaces.
        guard LaunchOptions.database == nil, !isBlocked else { return }
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choose a backup of Sparagne")
        panel.prompt = String(localized: "Choose")
        panel.allowedContentTypes = [UTType(filenameExtension: "sqlite") ?? .data]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        // Where the automatic ones are, until the user goes elsewhere.
        if let backups = CoreLog.attempt("find the backups folder", in: .files, { try DatabaseRestore.ofTheApp().backups }),
           FileManager.default.fileExists(atPath: backups.path(percentEncoded: false)) {
            panel.directoryURL = backups
        }
        let response: NSApplication.ModalResponse
        if let window = NSApp.keyWindow {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }
        guard response == .OK, let picked = panel.url else { return }
        do {
            candidate = try await DatabaseRestore.check(picked)
        } catch {
            fail(error)
        }
    }

    /// Leaves nothing half written behind, as a quit does (`AppDelegate`),
    /// then puts the backup aside for the next launch and starts it.
    private func restore(_ candidate: DatabaseRestore.Candidate) async {
        if let store {
            guard store.ledgerEditor.finish() else {
                candidate.discard()
                store.tab = .ledger
                return
            }
            await store.ledgerEditor.settle()
            await store.flushPendingUndo()
        }
        do {
            try DatabaseRestore.ofTheApp().schedule(candidate)
        } catch {
            candidate.discard()
            fail(error)
            return
        }
        await Relaunch.openAgain()
        NSApp.terminate(nil)
    }

    private func fail(_ error: Error) {
        let text = (error as? DatabaseRestore.Refusal)?.explanation ?? error.localizedDescription
        failure = Failure(text: text)
    }
}

/// Sparagne closing and opening again by itself.
enum Relaunch {
    /// Starts another copy of the app, which waits for this one to quit
    /// (`waitForOthers`). When the system refuses, the user opens it.
    static func openAgain() async {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        await withCheckedContinuation { continuation in
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { @Sendable _, error in
                if let error { CoreLog.failed("open Sparagne again", error, in: .app) }
                continuation.resume()
            }
        }
    }

    /// Waits until no other Sparagne is running, for half a minute at most:
    /// `false` when one still is.
    static func waitForOthers() async -> Bool {
        for _ in 0..<300 {
            if !othersAreRunning { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return !othersAreRunning
    }

    private static var othersAreRunning: Bool {
        guard let identifier = Bundle.main.bundleIdentifier else { return false }
        let own = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .contains { $0.processIdentifier != own && !$0.isTerminated }
    }
}
