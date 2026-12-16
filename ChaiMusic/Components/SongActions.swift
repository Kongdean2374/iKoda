import ChaiMusicCore
import SwiftUI

/// What can be done with a song, shared by its long-press menu and its ellipsis button.
struct SongMenuItems: View {
    enum Scope { case playback, collection, information }
    let song: Song
    var scope: Scope? = nil
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library

    var body: some View {
        if scope == nil || scope == .playback {
            Section {
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([song]) }
                Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue([song]) }
                Button("Start Radio", systemImage: "dot.radiowaves.left.and.right") { player.startRadio(from: song) }
            }
        }
        if scope == nil || scope == .collection {
            Section {
                let liked = library.isLiked(song)
                Button(liked ? String(localized: "Remove from Liked") : String(localized: "Like"), systemImage: liked ? "heart.slash" : "heart") { library.toggleLike(song) }
                AddToPlaylistMenu(songs: [song])
                DownloadMenuItem(song: song)
                PinMenuItem(pin: .song(song))
                NotInterestedMenu(song: song)
            }
        }
        if scope == nil || scope == .information {
            Section {
                if let album = song.album {
                    Button("Go to Album", systemImage: "square.stack") {
                        model.open(.album(AlbumSummary(id: album.id, title: album.title, artistLine: song.artistLine, artists: song.artists, artwork: song.artwork)))
                    }
                }
                GoToArtistItems(song: song) { model.open(.artist($0)) }
                ShareLink(item: URL(string: "https://music.youtube.com/watch?v=\(song.id)")!) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }
        }
    }
}

/// Pins to the top of Library, or unpins, as Music's Pin.
struct PinMenuItem: View {
    let pin: Pin
    @Environment(Library.self) private var library

    var body: some View {
        let pinned = library.isPinned(pin)
        Button(pinned ? String(localized: "Unpin") : String(localized: "Pin"), systemImage: pinned ? "pin.slash" : "pin") {
            withAnimation(.smooth) { library.togglePin(pin) }
        }
    }
}

/// "Suggest less" for a song or the artists on it: kept out of Home, mixes, radio and autoplay
/// from then on. The playing song, turned down, is skipped at once.
struct NotInterestedMenu: View {
    let song: Song
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library

    var body: some View {
        let artists = song.artists.filter { $0.id != nil }
        if library.notInterested.songs.contains(where: { $0.id == song.id }) {
            Button("Suggest This Song Again", systemImage: "hand.thumbsup") { library.unhide(song) }
        } else if artists.isEmpty {
            Button("Suggest Less of This Song", systemImage: "hand.thumbsdown") { hide { library.hide(song) } }
        } else {
            Menu("Suggest Less", systemImage: "hand.thumbsdown") {
                Button("This Song", systemImage: "music.note") { hide { library.hide(song) } }
                ForEach(artists, id: \.self) { artist in
                    if library.isHidden(artist: artist) {
                        Button("Suggest \(artist.name) Again", systemImage: "hand.thumbsup") { library.unhide(artist: artist) }
                    } else {
                        Button("Songs by \(artist.name)", systemImage: "music.mic") { hide { library.hide(artist: artist) } }
                    }
                }
            }
        }
    }

    private func hide(_ change: () -> Void) {
        change()
        if player.current?.id == song.id, library.isHidden(song) { player.next() }
    }
}

/// The ellipsis button at the end of a song row.
struct SongMenuButton: View {
    let song: Song

    var body: some View {
        if Platform.isMac {
            MacMoreMenu(size: 28, isGlass: false) { SongMenuItems(song: song) }
        } else {
            phoneMenu
        }
    }

    private var phoneMenu: some View {
        Menu {
            SongMenuItems(song: song)
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: ControlMetrics.touchTarget, height: ControlMetrics.touchTarget)
                .contentShape(.rect)
        }
        .accessibilityLabel("More")
    }
}
