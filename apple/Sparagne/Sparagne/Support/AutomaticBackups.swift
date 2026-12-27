import Foundation
import Observation
import SparagneCore

/// When an automatic backup is due and which ones are past keeping, from the
/// names of the files alone.
enum BackupRotation {
    /// Days from one to the next.
    static let interval = 7
    /// How many are kept.
    static let kept = 4

    private static let prefix = "Sparagne auto "
    private static let suffix = ".sqlite"

    /// `Sparagne auto 2026-12-27.sqlite`.
    static func fileName(on day: NaiveDate) -> String { prefix + day + suffix }

    /// The day in the name of an automatic backup; `nil` for any other file,
    /// which the rotation never touches.
    static func day(of fileName: String) -> NaiveDate? {
        guard fileName.hasPrefix(prefix), fileName.hasSuffix(suffix),
              fileName.count > prefix.count + suffix.count
        else { return nil }
        let day = String(fileName.dropFirst(prefix.count).dropLast(suffix.count))
        guard let date = CoreDate.localDay(day), CoreDate.day(date) == day else { return nil }
        return day
    }

    /// The day of the last one, as of `today`. One dated later was made with
    /// the clock wrong, and must not hold the next ones back for years.
    static func last(in fileNames: [String], today: NaiveDate) -> NaiveDate? {
        fileNames.compactMap(day(of:)).filter { $0 <= today }.max()
    }

    static func isDue(in fileNames: [String], today: NaiveDate) -> Bool {
        guard let last = last(in: fileNames, today: today) else { return true }
        guard let next = NaiveDay.adding(interval, to: last) else { return true }
        return next <= today
    }

    /// The ones past the last `kept`; those dated after `today` go first.
    static func expired(in fileNames: [String], today: NaiveDate) -> [String] {
        let dated = fileNames.compactMap { name in day(of: name).map { (name: name, day: $0) } }
        let newestFirst = dated.sorted { first, second in
            let isPast = (first.day <= today, second.day <= today)
            return isPast.0 == isPast.1 ? first.day > second.day : isPast.0
        }
        return newestFirst.dropFirst(kept).map(\.name)
    }
}

/// A copy of the database a week in Sparagne's own folder, the last four kept
/// (`BackupRotation`), unless turned off in Settings.
///
/// The app's container needs no permission and no panel. It is on the same
/// disk, so it helps against a mistake or a broken database, not a lost Mac:
/// that is what Back Up Database… is for.
@Observable
final class AutomaticBackups {
    static let shared = AutomaticBackups()

    static let enabledKey = "automaticBackups"

    /// On until turned off: who needs one did not know it beforehand.
    private(set) var isOn: Bool
    /// The day of the last one, `nil` before the first.
    private(set) var last: NaiveDate?
    /// Why the last attempt did not go through; `nil` once one has.
    private(set) var failure: String?

    @ObservationIgnored private let defaults: UserDefaults
    /// `nil` when the app's folder cannot be reached.
    @ObservationIgnored let folder: URL?
    @ObservationIgnored private var core: CoreActor?
    @ObservationIgnored private var isRunning = false

    /// The tests pass a `core` of their own, and ask for each day themselves.
    init(
        defaults: UserDefaults = .standard,
        folder: URL? = CoreLog.attempt("find the backups folder", in: .files) { try DatabaseRestore.ofTheApp().backups },
        core: CoreActor? = nil
    ) {
        self.core = core
        self.defaults = defaults
        self.folder = folder
        isOn = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        last = BackupRotation.last(in: Self.files(in: folder), today: CoreDate.day(Date()))
    }

    private static func files(in folder: URL?) -> [String] {
        // Not there before the first one.
        guard let path = folder?.path(percentEncoded: false), FileManager.default.fileExists(atPath: path) else { return [] }
        return CoreLog.attempt("list the automatic backups", in: .files) {
            try FileManager.default.contentsOfDirectory(atPath: path)
        } ?? []
    }

    /// Turned back on, it makes the one that is due.
    func setOn(_ on: Bool) async {
        isOn = on
        defaults.set(on, forKey: Self.enabledKey)
        if !on { failure = nil }
        await runIfDue()
    }

    /// Follows `core` for the rest of the launch: now, and at every midnight
    /// for an app left open.
    func start(_ core: CoreActor) {
        guard self.core == nil else { return }
        self.core = core
        Task {
            await runIfDue()
            for await _ in NotificationCenter.default.messages(of: Calendar.self, for: .calendarDayChanged) {
                await runIfDue()
            }
        }
    }

    /// The backup, if it is on and one is due. The old ones go only after it
    /// is there. A database without vaults is not worth one, and must not
    /// push out those of one that had them.
    func runIfDue(today: NaiveDate = CoreDate.day(Date())) async {
        guard isOn, !isRunning, let core, let folder,
              BackupRotation.isDue(in: Self.files(in: folder), today: today)
        else { return }
        isRunning = true
        defer { isRunning = false }
        do {
            guard try await !core.read({ try $0.vaults() }).isEmpty else { return }
            let manager = FileManager.default
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            // Named only once whole: half a copy would count as one.
            let partial = folder.appending(path: "Sparagne auto.partial", directoryHint: .notDirectory)
            defer { try? manager.removeItem(at: partial) }
            try await VaultExporter.backup(core: core, to: partial)
            try manager.moveItem(
                at: partial,
                to: folder.appending(path: BackupRotation.fileName(on: today), directoryHint: .notDirectory)
            )
            for name in BackupRotation.expired(in: Self.files(in: folder), today: today) {
                CoreLog.attempt("remove an old automatic backup", in: .files) {
                    try manager.removeItem(at: folder.appending(path: name, directoryHint: .notDirectory))
                }
            }
            last = today
            failure = nil
        } catch {
            failure = ErrorMessages.text(for: error)
        }
    }
}
