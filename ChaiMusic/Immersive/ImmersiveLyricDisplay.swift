import ChaiMusicCore
import SwiftUI
import UIKit

struct ImmersiveLyricDisplay: View {
    let profile: ImmersiveProfile
    let wide: Bool
    let onControlsTap: () -> Void
    @Binding var plainReadingRow: Int?
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title) private var scale = 1.0
    @State private var imported: [Int: String] = [:]
    @State private var follows = true
    @State private var lyricsScrolling = false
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
                VStack(spacing: 2) {
                    if versions.selectionRejected {
                        Label("Lyrics Match Disputed", systemImage: "exclamationmark.triangle")
                            .font(.caption.weight(.semibold))
                    }
                    GeometryReader { geometry in
                        lyricContent(candidate, size: geometry.size)
                    }
                }
                .onAppear { versions.beginReading() }
            } else if player.current.map({ library.instrumentalSongs[$0.id] != nil }) == true {
                Label("Instrumental", systemImage: "music.note")
            } else if versions.searching {
                ProgressView("Searching for Lyrics")
            } else if !versions.candidates.isEmpty {
                Label("Lyrics Found, Match Unconfirmed", systemImage: "questionmark.bubble")
            } else if versions.results.contains(where: { $0.state == .rateLimited }) {
                Label("Source Rate Limited", systemImage: "clock")
            } else if versions.results.contains(where: {
                [.failed, .timedOut, .queueExpired, .budgetExhausted, .dns, .network, .httpClient, .httpServer, .invalid].contains($0.state)
            }) {
                Label("Lyrics Search Unavailable", systemImage: "exclamationmark.bubble")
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
                ImmersivePlainLyrics(rows: lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map {
                    let line = presentedLine($0, extra: extras[$0.id])
                    return .init(id: $0.id, original: line.original.text, translation: line.translation)
                }, style: style, profile: profile, viewport: size, onControlsTap: onControlsTap,
                                      readingRow: $plainReadingRow)
                .id(candidate.songID + ":" + candidate.id.cacheNamespace)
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

    private struct PresentedLine {
        var original: LyricLine
        var translation: String?
    }

    private func presentedLine(_ original: LyricLine, extra: String?) -> PresentedLine {
        let chinese = candidate?.id == chineseIdentity ? chineseRows[original.id] : nil
        let redundant = chinese.map { extra == $0.text || extra == original.text } ?? false
        let useTraditional = chinese != nil && profile.chineseDisplay == .traditional && (extra == nil || redundant)
        let hidesTranslation = (redundant && (useTraditional || extra == original.text))
            || (chinese != nil && profile.chineseDisplay == .original)
        return PresentedLine(original: useTraditional ? chinese ?? original : original,
                             translation: hidesTranslation ? nil : extra)
    }

    private func textWidth(_ available: CGSize, hasDuet: Bool) -> CGFloat {
        max(1, available.width - (hasDuet && app.settings.duetSides ? 50 : 12))
    }

    private func fittedStyle(for line: PresentedLine, starting base: LyricsStyle, width: CGFloat,
                             height: CGFloat, minimum: CGFloat) -> LyricsStyle {
        guard profile.fitsLyrics else { return base }
        var result = base
        let target = max(16, height)
        let vocals = line.original.background.map { $0.text + ($0.spaceAfter ? " " : "") }.joined()
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        func measured(_ text: String, _ size: CGFloat, _ weight: UIFont.Weight) -> CGFloat {
            (text as NSString).boundingRect(with: .init(width: width, height: .greatestFiniteMagnitude),
                options: options, attributes: [.font: UIFont.systemFont(ofSize: size, weight: weight)], context: nil).height
        }
        for _ in 0..<5 {
            var required = measured(line.original.text, result.fontSize, .bold)
            if let translation = line.translation {
                required += profile.translationSpacing + measured(translation, result.translationFontSize, .semibold)
            }
            if !vocals.isEmpty && result.showsBackingVocals {
                required += measured(vocals, result.fontSize * 0.7, .semibold)
            }
            guard required > target, result.fontSize > minimum else { break }
            let ratio = max(0.72, min(0.94, target / required))
            result.fontSize = max(minimum, result.fontSize * ratio)
            result.translationFontSize = max(min(13, base.translationFontSize), result.translationFontSize * ratio)
        }
        return result
    }

    private func lyricRow(_ original: LyricLine, extra: String?, current: Bool, distance: Int, hasDuet: Bool,
                          available: CGSize, height: CGFloat, focusedStyle: LyricsStyle? = nil,
                          isFocus: Bool = false) -> some View {
        let line = presentedLine(original, extra: extra)
        var row = line.original
        var rowStyle = style
        rowStyle.immersiveGlow = 0.14
        if !current {
            rowStyle.fontSize = max(13, min(rowStyle.fontSize * 0.67, (focusedStyle?.fontSize ?? rowStyle.fontSize) * 0.75))
            rowStyle.translationFontSize = max(10, min(rowStyle.translationFontSize * 0.8,
                (focusedStyle?.translationFontSize ?? rowStyle.translationFontSize) * 0.85))
        }
        let width = textWidth(available, hasDuet: hasDuet)
        if isFocus, let focusedStyle {
            rowStyle = focusedStyle
            rowStyle.immersiveGlow = 0.14
        } else {
            rowStyle = fittedStyle(for: line, starting: rowStyle, width: width, height: height, minimum: current ? 18 : 13)
        }
        let font = UIFont.systemFont(ofSize: rowStyle.fontSize, weight: .bold)
        let backingFont = UIFont.systemFont(ofSize: rowStyle.fontSize * 0.7, weight: .semibold)
        if row.words.contains(where: { ($0.text as NSString).size(withAttributes: [.font: font]).width > width })
            || row.background.contains(where: { ($0.text as NSString).size(withAttributes: [.font: backingFont]).width > width }) {
            // Some providers assign one timing range to an entire phrase. If an
            // individual token cannot fit, line highlighting preserves all text
            // and its real cue rather than clipping the token or inventing times.
            row.words = []
        }
        return LyricRow(line: row, isCurrent: current, distance: distance, hasDuet: hasDuet,
                        offset: offset, style: rowStyle, player: player, extra: line.translation, isTranslation: true)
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
            let focusedStyle = index.map {
                let row = lines[$0]
                return fittedStyle(for: presentedLine(row, extra: extras[row.id]), starting: style,
                                   width: textWidth(size, hasDuet: hasDuet), height: currentRoom, minimum: 18)
            }
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: spacing) {
                        ForEach(vector, id: \.self) { i in
                            let row = lines[i]
                            let active = current == row.time
                            let lyric = lyricRow(row, extra: extras[row.id], current: active,
                                distance: abs(i - (index ?? 0)), hasDuet: hasDuet,
                                available: size, height: active ? currentRoom : neighborRoom,
                                focusedStyle: focusedStyle, isFocus: i == index)
                            interactiveLyric(lyric, time: row.time)
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("immersive.lyric.\(row.id)")
                        }
                    }
                    .padding(.vertical, 5)
                }
                .defaultScrollAnchor(.center, for: .alignment)
                .scrollDisabled(!profile.manualScroll && profile.visibleLines == 0)
                .onScrollPhaseChange { _, next in
                    lyricsScrolling = next == .interacting || next == .decelerating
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

    @ViewBuilder
    private func interactiveLyric<Content: View>(_ content: Content, time: TimeInterval) -> some View {
        let row = content.contentShape(Rectangle())
        switch profile.lyricsInteraction {
        case .disabled:
            row.onTapGesture { handle(.tap, time: time) }
        case .singleTap:
            row.onTapGesture { handle(.tap, time: time) }
                .accessibilityAction(named: Text("Seek to Lyric")) { handle(.tap, time: time) }
        case .doubleTap:
            row.gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { result in
                switch result {
                case .first: handle(.doubleTap, time: time)
                case .second: handle(.tap, time: time)
                }
            })
            .accessibilityAction(named: Text("Seek to Lyric")) { handle(.doubleTap, time: time) }
        case .hold:
            row.gesture(LongPressGesture(minimumDuration: 0.48, maximumDistance: 9)
                .exclusively(before: TapGesture()).onEnded { result in
                    switch result {
                    case .first: handle(.hold, time: time)
                    case .second: handle(.tap, time: time)
                    }
                })
                .accessibilityAction(named: Text("Seek to Lyric")) { handle(.hold, time: time) }
        }
    }

    private func handle(_ gesture: ImmersiveLyricsInteraction.Gesture, time: TimeInterval) {
        switch profile.lyricsInteraction.action(for: gesture, time: time, offset: offset, interactive: scene == .active && !lyricsScrolling) {
        case .controls: onControlsTap()
        case .seek(let seconds): player.seek(to: seconds)
        case .none: break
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

private struct ImmersivePlainLyrics: View {
    struct Row: Identifiable {
        let id: Int
        let original: String
        let translation: String?
    }

    let rows: [Row]
    let style: LyricsStyle
    let profile: ImmersiveProfile
    let viewport: CGSize
    let onControlsTap: () -> Void
    @Binding var readingRow: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = ScrollPhase.idle
    @State private var firstHeight: CGFloat = 0
    @State private var lastHeight: CGFloat = 0

    private var pitch: CGFloat {
        max(style.fontSize * 1.12, viewport.height / CGFloat(profile.plainVisibleLines))
    }

    private struct ReadingTarget: ScrollTargetBehavior {
        let snaps: Bool
        func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
            if snaps {
                ViewAlignedScrollTargetBehavior(limitBehavior: .never, anchor: .center)
                    .updateTarget(&target, context: context)
            }
        }
    }

    var body: some View {
        let spacing = min(profile.lineSpacing, pitch * 0.22)
        let rowHeight = max(1, pitch - spacing)
        let center = viewport.height * 0.5
        let step = pitch
        let fade = profile.plainFade
        let edge = Double((profile.plainVisibleLines - 1) / 2)
        let viewportCoordinates = "immersive.plain.viewport"
        return ScrollView {
            LazyVStack(alignment: profile.alignment.horizontal, spacing: spacing) {
                ForEach(rows) { row in
                    VStack(alignment: profile.alignment.horizontal, spacing: profile.translationSpacing) {
                        Text(verbatim: row.original)
                            .font(.system(size: style.fontSize, weight: .bold))
                        if let translation = row.translation {
                            Text(verbatim: translation)
                                .font(.system(size: style.translationFontSize, weight: .semibold))
                        }
                    }
                    .multilineTextAlignment(profile.alignment.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: rowHeight)
                    .padding(.horizontal, 8)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        if row.id == rows.first?.id { firstHeight = height }
                        if row.id == rows.last?.id { lastHeight = height }
                    }
                    .visualEffect { content, geometry in
                        let rowCenter = geometry.frame(in: .named(viewportCoordinates)).midY
                        let distance = Double(abs(rowCenter - center) / step)
                        let core = 1 - 0.15 * min(1, distance)
                        let falloff = max(0, distance - 1) / max(1, edge - 1)
                        return content.opacity(fade ? max(0.08, core - 0.60 * falloff) : 1)
                    }
                    .accessibilityIdentifier("immersive.plain.row.\(row.id)")
                }
            }
            .scrollTargetLayout()
            .background {
                PlainReadingBounce(enabled: profile.plainBounce && !reduceMotion)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .contentMargins(.top, max(0, center - max(firstHeight, rowHeight) / 2), for: .scrollContent)
        .contentMargins(.bottom, max(0, center - max(lastHeight, rowHeight) / 2), for: .scrollContent)
        .scrollPosition(id: $readingRow, anchor: .center)
        .scrollTargetBehavior(ReadingTarget(snaps: profile.plainSnap))
        .scrollIndicators(.hidden)
        .onScrollPhaseChange { _, next in phase = next }
        .contentShape(Rectangle())
        .onTapGesture { if phase == .idle { onControlsTap() } }
        .accessibilityIdentifier("immersive.plain.transcript")
        // Anchor the focus to the visible viewport, outside the scrolling content margins.
        .coordinateSpace(name: viewportCoordinates)
    }
}

private struct PlainReadingBounce: UIViewRepresentable {
    let enabled: Bool

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) {
        view.enabled = enabled
        view.apply()
    }

    final class Probe: UIView {
        var enabled = true

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        func apply() {
            var ancestor = superview
            while let parent = ancestor {
                if let scroll = parent as? UIScrollView {
                    scroll.bounces = enabled
                    scroll.alwaysBounceVertical = enabled
                    return
                }
                ancestor = parent.superview
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var immersiveLyricColor: Color? = nil
}
