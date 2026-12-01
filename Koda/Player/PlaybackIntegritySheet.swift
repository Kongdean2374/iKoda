import KodaCore
import SwiftUI

struct IntegrityReadout: View {
    struct Row {
        let label: String
        let value: String
        var identifier: String? = nil
    }

    let title: LocalizedStringKey
    let sections: [(LocalizedStringKey, [Row])]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(sections.indices, id: \.self) { section in
                    Section(sections[section].0) {
                        let rows = sections[section].1
                        ForEach(rows.indices, id: \.self) { index in
                            LabeledContent {
                                Text(verbatim: rows[index].value).monospacedDigit()
                            } label: {
                                Text(verbatim: rows[index].label)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(verbatim: rows[index].label))
                            .accessibilityValue(Text(verbatim: rows[index].value))
                            .accessibilityIdentifier(rows[index].identifier ?? "integrity.row.\(section).\(index)")
                        }
                    }
                }
                Button("Copy Diagnostics", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = sections.flatMap { $0.1 }.map { "\($0.label) — \($0.value)" }
                        .joined(separator: "\n")
                }
            }
            .navigationTitle(title)
            .accessibilityIdentifier("integrity.report")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    static var unknown: String { String(localized: "Not Measured") }
    static func enabled(_ value: Bool) -> String { value ? String(localized: "Yes") : String(localized: "No") }
    static func number(_ value: Int?) -> String { value?.formatted() ?? unknown }
    static func date(_ value: Date?) -> String { value?.formatted(date: .abbreviated, time: .standard) ?? unknown }
}

struct PlaybackIntegritySheet: View {
    @Environment(Player.self) private var player

    var body: some View {
        let queue = player.queue
        let status = player.playbackStorage
        let session = queue.session
        let source = session?.source
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        let outcomes = session?.outcomes.values.map { $0 } ?? []
        let videos = queue.items.map(\.song.id)
        let sessionRows: [IntegrityReadout.Row] = [
            .init(label: String(localized: "App Version"), value: [version, build].compactMap { $0 }.joined(separator: " · ")),
            .init(label: String(localized: "Session"), value: session.map { String($0.id.uuidString.prefix(8)) } ?? IntegrityReadout.unknown),
            .init(label: String(localized: "Playlist"), value: source?.title ?? source?.playlistID ?? IntegrityReadout.unknown),
            .init(label: String(localized: "Source Type"), value: sourceDescription(source?.kind)),
            .init(label: String(localized: "Reported Entries"), value: IntegrityReadout.number(source?.expectedCount),
                  identifier: "integrity.playback.expectedCount"),
            .init(label: String(localized: "Source Tracks"), value: IntegrityReadout.number(session?.sourceOrder.count)),
            .init(label: String(localized: "Unavailable Entries"), value: IntegrityReadout.number(source?.unavailable.count)),
            .init(label: String(localized: "Duplicate Video IDs"), value: IntegrityReadout.number(videos.count - Set(videos).count)),
            .init(label: String(localized: "Cycle"), value: IntegrityReadout.number(session?.cycleNumber)),
            .init(label: String(localized: "Source Entry IDs"), value: IntegrityReadout.number(session?.serverOccurrenceIDs?.count)),
            .init(label: String(localized: "Cycle Membership Verified"), value: session == nil ? IntegrityReadout.unknown : IntegrityReadout.enabled(queue.isSessionOrderValid)),
            .init(label: String(localized: "Cycle Tracks"), value: IntegrityReadout.number(queue.items.count)),
            .init(label: String(localized: "Current Position"), value: IntegrityReadout.number(queue.currentIndex.map { $0 + 1 })),
            .init(label: String(localized: "Finished Tracks"), value: IntegrityReadout.number(outcomes.count(where: { $0 == .finished }))),
            .init(label: String(localized: "Skipped Tracks"), value: IntegrityReadout.number(outcomes.count(where: { $0 == .skipped }))),
            .init(label: String(localized: "Failed Tracks"), value: IntegrityReadout.number(outcomes.count(where: { $0 == .failed }) + (session?.failedOccurrence == nil ? 0 : 1))),
            .init(label: String(localized: "Inferred History"), value: IntegrityReadout.number(outcomes.count(where: { $0 == .inferred }))),
            .init(label: String(localized: "Explicit Replays"), value: IntegrityReadout.number(session?.manualReplays)),
            .init(label: String(localized: "Upcoming Tracks"), value: IntegrityReadout.number(player.upcoming.count)),
            .init(label: String(localized: "Next Cycle Prepared"), value: IntegrityReadout.enabled(session?.nextCycle != nil)),
            .init(label: String(localized: "Last Ordering Change"), value: orderReason(session?.orderingReason)),
            .init(label: String(localized: "Shuffle"), value: queue.isSmartShuffled ? String(localized: "Smart Shuffle") : IntegrityReadout.enabled(queue.isShuffled)),
            .init(label: String(localized: "Repeat"), value: repeatDescription(queue.repeatMode)),
        ]
        let snapshotRows: [IntegrityReadout.Row] = [
            .init(label: String(localized: "Snapshot Schema"), value: status.schemaVersion.formatted()),
            .init(label: String(localized: "Snapshot Revision"), value: status.revision.map { String($0.uuidString.prefix(8)) } ?? IntegrityReadout.unknown),
            .init(label: String(localized: "Saving"), value: IntegrityReadout.enabled(status.pending)),
            .init(label: String(localized: "Last Structure Save"), value: IntegrityReadout.date(status.structureSavedAt)),
            .init(label: String(localized: "Last Position Save"), value: IntegrityReadout.date(status.positionSavedAt)),
            .init(label: String(localized: "Snapshot Size"), value: status.bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? IntegrityReadout.unknown),
            .init(label: String(localized: "Save Duration"), value: status.milliseconds.map { "\($0.formatted(.number.precision(.fractionLength(1)))) ms" } ?? IntegrityReadout.unknown),
            .init(label: String(localized: "Backup Available"), value: IntegrityReadout.enabled(status.backupAvailable)),
            .init(label: String(localized: "Last Save Error"), value: saveFailure(status.failure)),
            .init(label: String(localized: "Restoration Source"), value: restoreDescription(status.restore)),
            .init(label: String(localized: "Restored Tracks"), value: IntegrityReadout.number(status.restoredCount)),
            .init(label: String(localized: "Restored Order Fingerprint"), value: status.restoredFingerprint ?? IntegrityReadout.unknown),
            .init(label: String(localized: "Current Order Fingerprint"), value: queue.orderFingerprint)
        ]
        return IntegrityReadout(title: "Playback Integrity", sections: [
            ("Playback Session", sessionRows),
            ("Local Snapshot", snapshotRows)
        ])
    }

    private func sourceDescription(_ kind: PlaybackSession.Source.Kind?) -> String {
        switch kind {
        case .collection: String(localized: "Collection")
        case .cloudPlaylist: String(localized: "Cloud Playlist")
        case .localPlaylist: String(localized: "Legacy On-Device Playlist")
        case .flow: String(localized: "Koda Flow")
        case nil: IntegrityReadout.unknown
        }
    }

    private func orderReason(_ reason: PlaybackSession.OrderingReason?) -> String {
        switch reason {
        case .sourceSelected: String(localized: "Source selected")
        case .strategyChanged: String(localized: "Shuffle strategy changed")
        case .userReshuffle: String(localized: "Remaining tracks reshuffled")
        case .queueEdited: String(localized: "Queue edited")
        case .cycleCompleted: String(localized: "Cycle completed")
        case .legacyRestore: String(localized: "Previous-version snapshot")
        case nil: IntegrityReadout.unknown
        }
    }

    private func repeatDescription(_ mode: RepeatMode) -> String {
        switch mode {
        case .off: String(localized: "Off")
        case .all: String(localized: "Repeat All")
        case .one: String(localized: "Repeat One")
        }
    }

    private func saveFailure(_ failure: PlaybackStorageDiagnostics.Failure?) -> String {
        switch failure {
        case .encoding: String(localized: "Snapshot could not be encoded")
        case .write: String(localized: "Snapshot could not be written")
        case .positionWrite: String(localized: "Position could not be written")
        case nil: String(localized: "None")
        }
    }

    private func restoreDescription(_ source: PlaybackStorageDiagnostics.Restore) -> String {
        switch source {
        case .none: String(localized: "None")
        case .primary: String(localized: "Local Snapshot")
        case .backup: String(localized: "Restored an earlier backup")
        case .migrated: String(localized: "Previous-version snapshot")
        case .unreadable: String(localized: "No valid snapshot was found")
        }
    }
}

struct PlaylistIntegritySheet: View {
    let report: PlaylistLoadReport?
    let snapshot: PlaylistQueueLoader.Checkpoint?
    let title: String

    var body: some View {
        IntegrityReadout(title: "Playlist Loading Diagnostics", sections: [
            ("Playlist", [
                .init(label: String(localized: "Playlist"), value: title),
                .init(label: String(localized: "Pages Loaded"), value: IntegrityReadout.number(report?.pages ?? snapshot?.pagesLoaded)),
                .init(label: String(localized: "Playable Entries"), value: IntegrityReadout.number(report?.playable ?? snapshot?.songs.count)),
                .init(label: String(localized: "Unavailable Entries"), value: IntegrityReadout.number(report?.unavailable ?? snapshot?.unavailable.count)),
                .init(label: String(localized: "Reported Entries"), value: IntegrityReadout.number(report?.expected ?? snapshot?.expectedCount)),
                .init(label: String(localized: "Returned Entries"), value: IntegrityReadout.number(report?.returnedCount ?? snapshot?.occurrenceCount)),
                .init(label: String(localized: "Next Page Available"), value: IntegrityReadout.enabled(report?.hasNextPage ?? (snapshot?.continuation != nil))),
                .init(label: String(localized: "Retries"), value: IntegrityReadout.number(report?.retries)),
                .init(label: String(localized: "Last Error"), value: failureDescription)
            ])
        ])
    }

    private var failureDescription: String {
        switch report?.failure {
        case .request: String(localized: "Request failed")
        case .unrecognizedPage: String(localized: "Unrecognized page format")
        case .repeatedPage: String(localized: "Repeated page")
        case .occurrence: String(localized: "Repeated source entry")
        case .countMismatch: String(localized: "Reported count does not match")
        case .limit: String(localized: "Loading limit exceeded")
        case .invalidState: String(localized: "Invalid loading state")
        case nil: String(localized: "None")
        }
    }
}


struct CloudCatalogIntegritySheet: View {
    let coordinator: CloudPlaylistCoordinator

    var body: some View {
        let result = coordinator.lastCatalogRead
        let details = result?.diagnostics
        let issues = result?.issueDescriptions ?? []
        let error = issues.isEmpty ? coordinator.refreshError : issues.joined(separator: "\n")
        return IntegrityReadout(title: "Cloud Playlist Diagnostics", sections: [
            ("Cloud Playlists", [
                .init(label: String(localized: "Pages Loaded"), value: IntegrityReadout.number(details?.successfulPages)),
                .init(label: String(localized: "Failed Pages"), value: IntegrityReadout.number(details?.failedPages)),
                .init(label: String(localized: "Recognized Entries"), value: IntegrityReadout.number(details?.recognizedCards)),
                .init(label: String(localized: "Unrecognized Entries"), value: IntegrityReadout.number(details?.unknownCards)),
                .init(label: String(localized: "Podcast Entries"), value: IntegrityReadout.number(details?.podcastCards)),
                .init(label: String(localized: "System Entries"), value: IntegrityReadout.number(details?.systemCards)),
                .init(label: String(localized: "Next Page Available"), value: details.map { IntegrityReadout.enabled($0.hasNextPage) } ?? IntegrityReadout.unknown),
                .init(label: String(localized: "Retries"), value: IntegrityReadout.number(details?.retries)),
                .init(label: String(localized: "Using Local Cache"), value: IntegrityReadout.enabled(coordinator.isFromCache)),
                .init(label: String(localized: "Last Successful Sync"), value: IntegrityReadout.date(coordinator.lastRefreshed)),
                .init(label: String(localized: "Last Failed Sync"), value: IntegrityReadout.date(coordinator.catalogFailedAt)),
                .init(label: String(localized: "Last Error"), value: error ?? String(localized: "None"))
            ])
        ])
    }
}
