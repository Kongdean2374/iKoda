import KodaCore
import SwiftUI
import UIKit

struct ImmersiveLyricDisplay: View {
    let profile: ImmersiveProfile
    let wide: Bool
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title) private var scale = 1.0
    @State private var imported: [Int: String] = [:]
    @State private var follows = true
    @State private var importedIdentity: LyricsCandidate.Identity?
    @State private var chineseRows: [Int: LyricLine] = [:]
    @State private var chineseIdentity: LyricsCandidate.Identity?

    private var versions: LyricsVersions { app.lyricsTranslation.versions }
    private var candidate: LyricsCandidate? {
        guard let current = versions.current, current.songID == player.current?.id else { return nil }
        return current
    }
    private var offset: TimeInterval { app.effectiveLyricsOffset(player.current?.id) }
    private var style: LyricsStyle {
        var result = LyricsStyle(app.settings)
        result.fontSize = min(wide ? 92 : 72, profile.originalSize * scale)
        result.translationFontSize = min(wide ? 48 : 42, profile.translationSize * scale)
        result.translationSpacing = profile.translationSpacing
        result.wordHighlight = profile.words
        result.fadeNeighbors = profile.fadeNeighbors
        result.immersiveAlignment = profile.alignment
        result.motion = !reduceMotion && result.motion
        return result
    }

    private struct Identity: Equatable {
        var candidate: LyricsCandidate.Identity?
        var edits: Int
    }

    var body: some View {
        Group {
            if let candidate {
                GeometryReader { geometry in
                    lyricContent(candidate, size: geometry.size)
                }
            } else if player.current.map({ library.instrumentalSongs[$0.id] != nil }) == true {
                Label("Instrumental", systemImage: "music.note")
            } else if versions.searching {
                ProgressView("Searching for Lyrics")
            } else {
                Label("No Lyrics", systemImage: "quote.bubble")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(legibleLyricColor)
        .environment(\.immersiveLyricColor, legibleLyricColor)
        .task(id: candidate?.id) {
            guard let candidate else {
                chineseRows = [:]
                chineseIdentity = nil
                return
            }
            let job = Task.detached(priority: .utility) { Self.chineseDisplayRows(candidate.lyrics) }
            let value = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
            guard !Task.isCancelled, candidate.id == self.candidate?.id else { return }
            chineseRows = value
            chineseIdentity = candidate.id
        }
        .task(id: Identity(candidate: candidate?.id, edits: versions.editRevision)) {
            follows = profile.autoFollow
            guard let candidate else { imported = [:]; importedIdentity = nil; return }
            let original = Self.rows(candidate.lyrics)
            let document = versions.importedDocument(for: candidate)
            let value = await Task.detached(priority: .utility) {
                guard case .synced = candidate.lyrics else { return [Int: String]() }
                return document?.aligned(to: original) ?? [:]
            }.value
            guard !Task.isCancelled, candidate.id == self.candidate?.id else { return }
            imported = value
            importedIdentity = candidate.id
        }
        .onChange(of: profile.autoFollow) { _, follow in follows = follow }
    }

    private func lyricContent(_ candidate: LyricsCandidate, size: CGSize) -> some View {
        let lines = Self.rows(candidate.lyrics)
        let extras = profile.translation ? app.lyricsTranslation.result(songID: candidate.songID,
            lines: lines.map { .init(id: $0.id, text: $0.text) },
            imported: importedIdentity == candidate.id ? imported : [:],
            importsEnabled: app.settings.importedLyricsEnabled).lines : [:]
        return Group {
            switch candidate.lyrics {
            case .synced(let lines): synced(lines, extras: extras, size: size)
            case .plain:
                ScrollView {
                    LazyVStack(spacing: min(profile.lineSpacing, size.height * 0.05)) {
                        ForEach(lines, id: \.id) { row in
                            lyricRow(row, extra: extras[row.id], current: true, distance: 0, hasDuet: false,
                                     available: size, height: size.height - 8)
                        }
                    }
                }
                .scrollDisabled(!profile.manualScroll)
            }
        }
    }

    nonisolated private static func chineseDisplayRows(_ lyrics: Lyrics) -> [Int: LyricLine] {
        let rows = rows(lyrics)
        let profile = LyricLanguageProfile(rows: rows.map { .init(id: $0.id, text: $0.text) })
        guard profile.primary?.language == "zh", (profile.primary?.confidence ?? 0) >= 0.70 else { return [:] }
        var result: [Int: LyricLine] = [:]
        for row in rows where profile.rowLanguages[row.id] == "zh" {
            if Task.isCancelled { return [:] }
            // A Chinese line containing alphabetic words from another script
            // still needs the ordinary bilingual display.
            guard !row.text.unicodeScalars.contains(where: {
                $0.properties.isAlphabetic
                    && !(0x3400...0x9FFF).contains($0.value) && !(0x20000...0x323AF).contains($0.value)
            }) else { continue }
            result[row.id] = TraditionalChineseLyrics.displayLine(row)
        }
        return result
    }

    private func lyricRow(_ original: LyricLine, extra: String?, current: Bool, distance: Int, hasDuet: Bool,
                          available: CGSize, height: CGFloat) -> some View {
        let chinese = candidate?.id == chineseIdentity ? chineseRows[original.id] : nil
        let redundant = chinese.map { extra == $0.text || extra == original.text } ?? false
        let useTraditional = chinese != nil && profile.chineseDisplay == .traditional && (extra == nil || redundant)
        var row = useTraditional ? chinese ?? original : original
        let translated = (redundant && (useTraditional || extra == original.text)) || (chinese != nil && profile.chineseDisplay == .original)
            ? nil : extra
        var rowStyle = style
        rowStyle.immersiveGlow = 0.14
        if !current {
            rowStyle.fontSize *= 0.67
            rowStyle.translationFontSize *= 0.80
        }
        let width = max(1, available.width - (hasDuet && rowStyle.duetSides ? 50 : 12))
        if profile.fitsLyrics {
            let target = max(16, height)
            let vocals = row.background.map(\.text).joined()
            let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
            func measured(_ text: String, _ size: CGFloat, _ weight: UIFont.Weight) -> CGFloat {
                (text as NSString).boundingRect(with: .init(width: width, height: .greatestFiniteMagnitude),
                    options: options, attributes: [.font: UIFont.systemFont(ofSize: size, weight: weight)], context: nil).height
            }
            for _ in 0..<5 {
                var required = measured(row.text, rowStyle.fontSize, .bold)
                if let translated {
                    required += profile.translationSpacing + measured(translated, rowStyle.translationFontSize, .semibold)
                }
                if !vocals.isEmpty && rowStyle.showsBackingVocals {
                    required += measured(vocals, rowStyle.fontSize * 0.7, .semibold)
                }
                guard required > target, rowStyle.fontSize > 18 else { break }
                let ratio = max(0.72, min(0.94, target / required))
                rowStyle.fontSize = max(18, rowStyle.fontSize * ratio)
                rowStyle.translationFontSize = max(13, rowStyle.translationFontSize * ratio)
            }
        }
        let font = UIFont.systemFont(ofSize: rowStyle.fontSize, weight: .bold)
        if row.words.contains(where: { ($0.text as NSString).size(withAttributes: [.font: font]).width > width })
            || row.background.contains(where: {
                ($0.text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: rowStyle.fontSize * 0.7, weight: .semibold)]).width > width
            }) {
            // Some providers assign one timing range to an entire phrase. If an
            // individual token cannot fit, line highlighting preserves all text
            // and its real cue rather than clipping the token or inventing times.
            row.words = []
        }
        return LyricRow(line: row, isCurrent: current, distance: distance, hasDuet: hasDuet,
                        offset: offset, style: rowStyle, player: player, extra: translated, isTranslation: true)
    }

    nonisolated private static func rows(_ lyrics: Lyrics) -> [LyricLine] {
        switch lyrics {
        case .synced(let lines): lines
        case .plain(let text): LyricsCandidate.plainLines(text).enumerated().map {
            LyricLine(id: $0.offset, time: 0, text: $0.element)
        }
        }
    }

    private var legibleLyricColor: Color {
        let c = profile.lyricColor
        let luminance = c.red * 0.2126 + c.green * 0.7152 + c.blue * 0.0722
        return luminance < 0.50 ? Color.white : c.color
    }

    private func synced(_ lines: [LyricLine], extras: [Int: String], size: CGSize) -> some View {
        let hasDuet = lines.contains { $0.voice != .lead }
        return TimelineView(.animation(minimumInterval: 0.10, paused: !player.wantsToPlay || scene != .active)) { context in
            let index = Lyrics.index(of: player.position(at: context.date) + SyncedLyrics.lead - offset, in: lines)
            let current = index.map { lines[$0].time }
            let vector = visibleRange(lines, index: index)
            let spacing = min(profile.lineSpacing, size.height * 0.045)
            let neighborCount = profile.visibleLines == 0 ? 2 : max(0, vector.count - 1)
            let lineRoom = max(20, size.height - 10 - CGFloat(neighborCount) * spacing)
            let currentRoom = neighborCount == 0 ? lineRoom : lineRoom * 0.60
            let neighborRoom = lineRoom * 0.40 / CGFloat(max(1, neighborCount))
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: spacing) {
                        ForEach(vector, id: \.self) { i in
                            let row = lines[i]
                            let active = current == row.time
                            let lyric = lyricRow(row, extra: extras[row.id], current: active,
                                distance: abs(i - (index ?? 0)), hasDuet: hasDuet,
                                available: size, height: active ? currentRoom : neighborRoom)
                            if profile.seekFromLyrics {
                                Button {
                                    player.seek(to: row.time + offset)
                                } label: { lyric.contentShape(Rectangle()) }
                                .buttonStyle(.plain)
                            } else { lyric }
                        }
                    }
                    .padding(.vertical, 5)
                }
                .defaultScrollAnchor(.center, for: .alignment)
                .scrollDisabled(!profile.manualScroll && profile.visibleLines == 0)
                .onScrollPhaseChange { _, next in
                    if profile.manualScroll, profile.visibleLines == 0, next == .interacting { follows = false }
                }
                .onChange(of: index, initial: true) { _, value in
                    guard follows, let value else { return }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.26)) { scroll.scrollTo(value, anchor: .center) }
                }
                .onChange(of: follows) { _, value in
                    if value, profile.visibleLines == 0, let index { scroll.scrollTo(index, anchor: .center) }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !follows && profile.visibleLines == 0 {
                        Button("Follow", systemImage: "arrow.down.to.line") { follows = true }
                            .frame(minHeight: 44)
                            .buttonStyle(.glass)
                    }
                }
            }
        }
    }

    private func visibleRange(_ lines: [LyricLine], index: Int?) -> Range<Int> {
        guard profile.visibleLines > 0, !lines.isEmpty else { return lines.indices }
        let current = index ?? 0
        var start = current
        while start > 0 && lines[start - 1].time == lines[current].time { start -= 1 }
        let previous = (profile.visibleLines - 1) / 2
        let lower = max(0, start - previous)
        return lower..<min(lines.count, max(current + 1, lower + profile.visibleLines))
    }
}

extension EnvironmentValues {
    @Entry var immersiveLyricColor: Color? = nil
}
