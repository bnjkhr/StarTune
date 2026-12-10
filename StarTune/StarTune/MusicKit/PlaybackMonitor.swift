//
//  PlaybackMonitor.swift
//  StarTune
//
//  Created on 2025-10-24.
//

import Combine
import Foundation
import MusicKit
import OSLog

/// Beobachtet Music.app und schlägt den laufenden Titel im Apple-Music-Katalog nach.
///
/// Die lokale AppleScript-Abfrage läuft alle 2 s. Katalogsuche und Favoritenstatus
/// laufen nur, wenn sich der Titel ändert (oder die Berechtigung neu dazukommt).
@MainActor
final class PlaybackMonitor: ObservableObject {
    @Published private(set) var track: NowPlayingTrack?
    @Published private(set) var playerState: PlayerState = .stopped
    @Published private(set) var currentSong: Song?
    @Published private(set) var isFavorited = false
    @Published private(set) var isLookingUp = false
    /// Wird nach erfolgreichem Favorisieren kurz `true` (Häkchen im Menüleisten-Symbol).
    @Published private(set) var showsConfirmation = false

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.benkohler.StarTune",
        category: "PlaybackMonitor"
    )

    private let bridge = MusicAppBridge()
    private let favoritesService = FavoritesService()
    private var timer: Timer?
    private var lookupTask: Task<Void, Never>?
    private var confirmationTask: Task<Void, Never>?
    private var wasAuthorized = MusicAuthorization.currentStatus == .authorized

    // MARK: - Monitoring

    func startMonitoring() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    /// Schlägt den aktuellen Titel erneut nach, z. B. nachdem die Berechtigung erteilt wurde.
    func refreshCurrentTrack() {
        wasAuthorized = MusicAuthorization.currentStatus == .authorized
        if let track {
            startLookup(for: track)
        }
    }

    /// Setzt den Favoritenstatus nach Hinzufügen oder Entfernen.
    func setFavorited(_ value: Bool) {
        isFavorited = value
        guard value else { return }
        confirmationTask?.cancel()
        showsConfirmation = true
        confirmationTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            showsConfirmation = false
        }
    }

    // MARK: - Tick

    private func tick() {
        let snapshot = bridge.snapshot()

        if snapshot.state != playerState {
            Self.logger.info("Player state: \(String(describing: snapshot.state), privacy: .public)")
            playerState = snapshot.state
        }

        let authorized = MusicAuthorization.currentStatus == .authorized
        let authorizationChanged = authorized != wasAuthorized
        wasAuthorized = authorized

        guard let newTrack = snapshot.track else {
            clearTrack()
            return
        }

        if newTrack != track {
            track = newTrack
            startLookup(for: newTrack)
        } else if authorizationChanged {
            startLookup(for: newTrack)
        }
    }

    private func clearTrack() {
        guard track != nil else { return }
        lookupTask?.cancel()
        track = nil
        currentSong = nil
        isFavorited = false
        isLookingUp = false
    }

    // MARK: - Katalogsuche

    private func startLookup(for track: NowPlayingTrack) {
        lookupTask?.cancel()
        currentSong = nil
        isFavorited = false

        guard MusicAuthorization.currentStatus == .authorized else {
            isLookingUp = false
            return
        }

        isLookingUp = true
        lookupTask = Task { [weak self] in
            await self?.lookUp(track)
        }
    }

    private func lookUp(_ lookedUpTrack: NowPlayingTrack) async {
        var song: Song?
        var favorited = false
        do {
            var request = MusicCatalogSearchRequest(
                term: "\(lookedUpTrack.title) \(lookedUpTrack.artist)",
                types: [Song.self]
            )
            request.limit = 10
            let response = try await request.response()
            song = Self.bestMatch(in: response.songs, for: lookedUpTrack)
            if let song {
                favorited = await favoritesService.isFavorited(song: song)
            }
        } catch {
            Self.logger.error("Catalog search failed: \(error.localizedDescription, privacy: .public)")
        }

        // Der Titel kann während der Anfrage gewechselt haben: dann gehört das Ergebnis nicht mehr hierher.
        guard !Task.isCancelled, track == lookedUpTrack else { return }
        currentSong = song
        isFavorited = favorited
        isLookingUp = false
    }

    // MARK: - Abgleich

    /// Titel muss passen, bei bekanntem Künstler auch dieser. Album-Gleichheit entscheidet nur bei Gleichstand.
    private static func bestMatch(in songs: MusicItemCollection<Song>, for track: NowPlayingTrack) -> Song? {
        let title = normalize(track.title)
        let artist = normalize(track.artist)
        let album = normalize(track.album)

        var best: (song: Song, score: Int)?
        for song in songs {
            let songTitle = normalize(song.title)
            guard matches(songTitle, title) else { continue }

            let songArtist = normalize(song.artistName)
            if !artist.isEmpty, !matches(songArtist, artist) { continue }

            var score = 0
            if songTitle == title { score += 2 }
            if !artist.isEmpty, songArtist == artist { score += 2 }
            if !album.isEmpty, let songAlbum = song.albumTitle, normalize(songAlbum) == album { score += 1 }

            if best == nil || score > best!.score {
                best = (song, score)
            }
        }
        return best?.song
    }

    /// Gleich oder einer enthält den anderen (z. B. „ – Remastered“).
    private static func matches(_ a: String, _ b: String) -> Bool {
        !a.isEmpty && !b.isEmpty && (a == b || a.contains(b) || b.contains(a))
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
