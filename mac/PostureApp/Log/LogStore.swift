import Foundation
import SwiftData
import os

/// Saves walk prompts, camera flags with their photos, daily time at the Mac and camera test numbers,
/// on this Mac only.
final class LogStore {
    private let container: ModelContainer
    private var context: ModelContext { container.mainContext }
    private var openPrompt: WalkPrompt?
    private var unsavedActive: TimeInterval = 0
    private let photoFolder: URL?
    static let photosLast: TimeInterval = 30 * 24 * 60 * 60

    // Without a sandbox, SwiftData's default location is shared by every app, so set our own.
    static let defaultFolder = URL.applicationSupportDirectory.appending(path: "PostureApp")

    /// Pass nil to keep the log in memory only.
    init(folder: URL?) throws {
        let schema = Schema([WalkPrompt.self, DaySummary.self, CameraSample.self, Flag.self])
        photoFolder = folder?.appending(path: "Photos")
        let configuration: ModelConfiguration
        if let folder {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            configuration = ModelConfiguration(schema: schema, url: folder.appending(path: "log.store"))
        } else {
            configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        }
        container = try ModelContainer(for: schema, configurations: configuration)
    }

    func promptShown(at date: Date) {
        guard openPrompt == nil else { return }
        let prompt = WalkPrompt(shownAt: date)
        context.insert(prompt)
        openPrompt = prompt
        save()
    }

    func snoozed() {
        openPrompt?.snoozes += 1
        save()
    }

    func walkCancelled() {
        openPrompt?.stays += 1
        save()
    }

    func promptEnded(_ outcome: WalkTimer.Outcome, at date: Date) {
        openPrompt?.outcome = outcome.rawValue
        openPrompt?.endedAt = date
        openPrompt = nil
        save()
    }

    /// Saves about once a minute rather than on every tick.
    func addActive(_ seconds: TimeInterval, at date: Date) {
        unsavedActive += seconds
        if unsavedActive >= 60 { flush(at: date) }
    }

    func flush(at date: Date) {
        guard unsavedActive > 0 else { return }
        let summary = summary(for: date) ?? {
            let new = DaySummary(day: Calendar.current.startOfDay(for: date))
            context.insert(new)
            return new
        }()
        summary.activeSeconds += unsavedActive
        unsavedActive = 0
        save()
    }

    func activeTime(on date: Date) -> TimeInterval {
        (summary(for: date)?.activeSeconds ?? 0) + unsavedActive
    }

    /// Prompts that ended with you actually leaving the Mac, so not ones you reset by hand.
    func breaks(on date: Date) -> Int {
        let start = Calendar.current.startOfDay(for: date)
        let restarted = WalkTimer.Outcome.restarted.rawValue
        let descriptor = FetchDescriptor<WalkPrompt>(
            predicate: #Predicate { $0.shownAt >= start && $0.outcome != nil && $0.outcome != restarted }
        )
        return (try? context.fetchCount(descriptor)) ?? 0
    }

    func prompts() -> [WalkPrompt] {
        (try? context.fetch(FetchDescriptor<WalkPrompt>(sortBy: [SortDescriptor(\.shownAt)]))) ?? []
    }

    /// Adds up the last `count` days, oldest first and ending on `today`.
    func stats(days count: Int, endingOn today: Date) -> [DayStats] {
        let calendar = Calendar.current
        let last = calendar.startOfDay(for: today)
        let days = (0..<count).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: last) }
        guard let first = days.first else { return [] }
        var stats = Dictionary(uniqueKeysWithValues: days.map { ($0, DayStats(day: $0)) })
        func change(_ date: Date, _ body: (inout DayStats) -> Void) {
            let day = calendar.startOfDay(for: date)
            guard var changed = stats[day] else { return }
            body(&changed)
            stats[day] = changed
        }

        let summaries = try? context.fetch(FetchDescriptor<DaySummary>(predicate: #Predicate { $0.day >= first }))
        for summary in summaries ?? [] { change(summary.day) { $0.active = summary.activeSeconds } }
        if unsavedActive > 0 { change(today) { $0.active = ($0.active ?? 0) + unsavedActive } }

        let prompts = try? context.fetch(FetchDescriptor<WalkPrompt>(predicate: #Predicate { $0.shownAt >= first }))
        for prompt in prompts ?? [] {
            change(prompt.shownAt) {
                $0.snoozes += prompt.snoozes
                $0.cancelledWalks += prompt.stays
                switch prompt.outcome.flatMap(WalkTimer.Outcome.init) {
                case .walked: $0.walks += 1
                case .steppedAway: $0.steppedAway += 1
                case .restarted, nil: break
                }
            }
        }

        let flags = try? context.fetch(FetchDescriptor<Flag>(predicate: #Predicate { $0.at >= first }))
        for flag in flags ?? [] where flag.kind == "mouth" {
            change(flag.at) {
                if flag.response == Flag.Response.wrongCall.rawValue { $0.wrongCalls += 1 } else { $0.mouthNudges += 1 }
            }
        }
        return days.compactMap { stats[$0] }
    }

    func add(_ sample: CameraSample) {
        context.insert(sample)
        save()
    }

    func remove(_ sample: CameraSample) {
        context.delete(sample)
        save()
    }

    func cameraSamples() -> [CameraSample] {
        (try? context.fetch(FetchDescriptor<CameraSample>(sortBy: [SortDescriptor(\.takenAt)]))) ?? []
    }

    // MARK: Flags

    func add(_ flag: Flag, photo: Data?) {
        context.insert(flag)
        if let photo, let photoFolder {
            let name = "\(flag.kind)-\(UUID().uuidString).jpg"
            do {
                try FileManager.default.createDirectory(
                    at: photoFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
                )
                try photo.write(to: photoFolder.appending(path: name), options: .atomic)
                flag.photo = name
            } catch {
                Log.store.error("photo not saved: \(error.localizedDescription, privacy: .public)")
            }
        }
        save()
    }

    func answer(_ flag: Flag, _ response: Flag.Response) {
        flag.response = response.rawValue
        save()
    }

    func flags() -> [Flag] {
        (try? context.fetch(FetchDescriptor<Flag>(sortBy: [SortDescriptor(\.at)]))) ?? []
    }

    /// The numbers stay. Goes by the files themselves, so one the log lost track of goes too.
    func deleteOldPhotos(now: Date) {
        guard let photoFolder else { return }
        let cutoff = now.addingTimeInterval(-Self.photosLast)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: photoFolder, includingPropertiesForKeys: [.creationDateKey]
        )) ?? []
        var deleted: Set<String> = []
        for file in files where file.pathExtension == "jpg" {
            guard let created = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate, created < cutoff
            else { continue }
            do {
                try FileManager.default.removeItem(at: file)
                deleted.insert(file.lastPathComponent)
            } catch {
                Log.store.error("old photo not deleted: \(error.localizedDescription, privacy: .public)")
            }
        }
        guard !deleted.isEmpty else { return }
        for flag in flags() where flag.photo.map(deleted.contains) == true { flag.photo = nil }
        save()
        Log.store.info("deleted \(deleted.count) old photos")
    }

    private func summary(for date: Date) -> DaySummary? {
        let day = Calendar.current.startOfDay(for: date)
        return try? context.fetch(FetchDescriptor<DaySummary>(predicate: #Predicate { $0.day == day })).first
    }

    private func save() {
        do { try context.save() } catch {
            Log.store.error("save failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
