import ChaiMusicCore
import SwiftUI

/// Shuffle, repeat and autoplay over the list of what plays next.
struct QueuePanel: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    /// What the last Clear or Remove took out, offered back for a few seconds.
    @State private var undo: Undo?
    @State private var removals = 0
    @State private var showsSmartShuffleSettings = false
    @State private var showsIntegrity = false

    private enum Undo: Equatable {
        case cleared([Song])
        /// One song, and where it stood among the upcoming ones.
        case removed(Song, at: Int)

        var label: String {
            switch self {
            case .cleared: String(localized: "Undo")
            case .removed: String(localized: "Undo Remove")
            }
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            modeToggles
            PlaylistQueueLoadingView()
            if let session = player.queue.session {
                let total = player.queue.items.count
                let position = (player.queue.currentIndex ?? 0) + 1
                Text("Cycle \(session.cycleNumber) · \(position) / \(total) · \(player.upcoming.count) up next")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("queue.cycleSummary")
            }
            // Above the list rather than a sticky section header: iOS draws those on a band
            // of their own, which showed as an outline over the songs scrolling under it.
            HStack {
                Text(player.upcoming.isEmpty ? String(localized: "Nothing Up Next") : String(localized: "Up Next"))
                    .font(.headline)
                    .foregroundStyle(Color.primary)
                Spacer()
                Button {
                    showsSmartShuffleSettings = true
                } label: {
                    Image(systemName: "sparkles")
                        .foregroundStyle(player.isSmartShuffled ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Smart Shuffle Settings")
                Menu {
                    Button("Playback Integrity", systemImage: "checklist") { showsIntegrity = true }
                        .accessibilityIdentifier("queue.integrity")
                    if player.isShuffled {
                        Button("Reshuffle Remaining Tracks", systemImage: "shuffle") { player.reshuffleRemaining() }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Queue Options")
                if let undo {
                    Button(undo.label) { perform(undo) }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.primary)
                        .transition(.opacity)
                } else if !player.upcoming.isEmpty {
                    Button("Clear") { clear() }
                        .font(.subheadline)
                        .foregroundStyle(Color.secondary)
                        .transition(.opacity)
                }
            }
            .animation(.smooth(duration: 0.2), value: undo)
            List {
                Section {
                    ForEach(player.upcoming) { item in
                        QueueRow(song: item.song)
                            .contentShape(.rect)
                            .onTapGesture { player.jump(to: item.id) }
                            // The cover lines up with the toggles and the heading above.
                            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                            .listRowBackground(Color.clear)
                            .listRowSeparatorTint(Color.primary.opacity(0.15))
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button("Remove", systemImage: "minus.circle", role: .destructive) { remove(item) }
                            }
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { moveToTop(item) }
                                    .tint(.indigo)
                            }
                            .contextMenu { menu(for: item) }
                            .accessibilityAction(named: "Remove from Queue") { remove(item) }
                            .accessibilityAction(named: "Play Next") { moveToTop(item) }
                    }
                    // Outside edit mode a row is picked up with a long press and dragged. Edit
                    // mode would show grab handles, but it also switches every swipe action off,
                    // which left songs impossible to remove.
                    .onMove { source, destination in player.moveUpcoming(fromOffsets: source, toOffset: destination) }
                }
            }
            .listStyle(.plain)
            // Shuffle reorders every row; a fresh list draws only the rows on screen,
            // where diffing would animate a move for each of hundreds of songs.
            .id(player.isShuffled)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .scrollContentBackground(.hidden)
            .sensoryFeedback(.impact(weight: .light), trigger: removals)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                                         .init(color: .black, location: 0.94), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
        }
        .sheet(isPresented: $showsIntegrity) { PlaybackIntegritySheet().environment(player) }
        .sheet(isPresented: $showsSmartShuffleSettings) {
            NavigationStack {
                SmartShuffleSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showsSmartShuffleSettings = false }
                        }
                    }
            }
        }
        .task(id: undo) {
            guard undo != nil else { return }
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            undo = nil
        }
    }

    @ViewBuilder
    private func menu(for item: QueueItem) -> some View {
        Section {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { moveToTop(item) }
            Button("Remove from Queue", systemImage: "minus.circle", role: .destructive) { remove(item) }
        }
        Section {
            let liked = library.isLiked(item.song)
            Button(liked ? String(localized: "Remove from Liked") : String(localized: "Like"), systemImage: liked ? "heart.slash" : "heart") { library.toggleLike(item.song) }
            AddToPlaylistMenu(songs: [item.song])
            if let album = item.song.album {
                Button("Go to Album", systemImage: "square.stack") {
                    model.open(.album(AlbumSummary(id: album.id, title: album.title, artistLine: item.song.artistLine,
                                                   artists: item.song.artists, artwork: item.song.artwork)))
                }
            }
            GoToArtistItems(song: item.song) { model.open(.artist($0)) }
        }
    }

    private func remove(_ item: QueueItem) {
        guard let index = player.upcoming.firstIndex(where: { $0.id == item.id }) else { return }
        withAnimation { player.remove(item.id) }
        undo = .removed(item.song, at: index)
        removals += 1
    }

    private func moveToTop(_ item: QueueItem) {
        guard let index = player.upcoming.firstIndex(where: { $0.id == item.id }), index > 0 else { return }
        withAnimation { player.moveUpcoming(fromOffsets: [index], toOffset: 0) }
    }

    private func clear() {
        undo = .cleared(player.upcoming.map(\.song))
        withAnimation { player.clearUpcoming() }
    }

    private func perform(_ undo: Undo) {
        self.undo = nil
        withAnimation {
            switch undo {
            case .cleared(let songs):
                // Restore before later additions without discarding their occurrences.
                player.restoreClearedUpcoming(songs)
            case .removed(let song, let index):
                // Back where it was: inserted first, then moved down; a move to offset n lands it at n - 1.
                player.playNext([song])
                if index > 0 { player.moveUpcoming(fromOffsets: [0], toOffset: min(index, player.upcoming.count - 1) + 1) }
            }
        }
    }

    private var modeToggles: some View {
        HStack(spacing: 8) {
            toggle("Shuffle", systemImage: "shuffle", isOn: player.isShuffled) {
                player.setShuffle(!player.isShuffled)
            }
            .contextMenu {
                Button("Ordinary Shuffle", systemImage: "shuffle") { player.useOrdinaryShuffle() }
                Button(player.smartShuffleSettings.enabled ? String(localized: "Turn Off Smart Shuffle") : String(localized: "Smart Shuffle"),
                       systemImage: "sparkles") { player.setSmartShuffle(!player.smartShuffleSettings.enabled) }
                Button("Smart Shuffle Settings", systemImage: "slider.horizontal.3") { showsSmartShuffleSettings = true }
            }
            .accessibilityAction(named: "Smart Shuffle") { player.setSmartShuffle(!player.smartShuffleSettings.enabled) }
            .accessibilityAction(named: "Smart Shuffle Settings") { showsSmartShuffleSettings = true }
            toggle(player.repeatMode == .one ? "Repeat One" : "Repeat",
                   systemImage: player.repeatMode == .one ? "repeat.1" : "repeat",
                   isOn: player.repeatMode != .off) {
                player.cycleRepeat()
            }
            toggle("Autoplay", systemImage: "infinity", isOn: player.autoplay) {
                player.autoplay.toggle()
            }
            toggle("AutoMix", systemImage: "waveform", isOn: player.autoMix) {
                player.autoMix.toggle()
            }
        }
    }

    private func toggle(_ title: LocalizedStringKey, systemImage: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 40)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(PlayerToggleStyle(isOn: isOn, offFill: 0.12))
        .sensoryFeedback(.selection, trigger: isOn)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? String(localized: "On") : String(localized: "Off"))
    }
}

private struct QueueRow: View {
    let song: Song

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(artwork: song.artwork, size: 44, cornerRadius: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(.subheadline.weight(.medium)).lineLimit(1)
                Text(song.artistLine).font(.caption).foregroundStyle(Color.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color.primary)
    }
}
