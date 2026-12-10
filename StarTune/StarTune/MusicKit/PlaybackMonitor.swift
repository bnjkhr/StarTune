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
    /// Die Katalogsuche ist an Netz oder Timeout gescheitert (nicht zu verwechseln mit „kein Treffer“).
    @Published private(set) var lookupFailed = false
    /// Automation für Musik wurde verweigert.
    @Published private(set) var automationDenied = false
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
    private var tickInFlight = false
    private var lastLookupStart = Date.distantPast
    private static let retryInterval: TimeInterval = 15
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

    /// Neuer Versuch nach einer gescheiterten Suche, z. B. beim Öffnen des Fensters.
    func retryLookupIfNeeded() {
        guard lookupFailed, !isLookingUp, let track else { return }
        startLookup(for: track)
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
        guard !tickInFlight else { return }
        tickInFlight = true
        Task { [weak self] in
            guard let self else { return }
            let snapshot = await bridge.snapshot()
            tickInFlight = false
            apply(snapshot)
        }
    }

    private func apply(_ snapshot: NowPlayingSnapshot) {
        if snapshot.automationDenied != automationDenied {
            Self.logger.info("Automation denied: \(snapshot.automationDenied, privacy: .public)")
            automationDenied = snapshot.automationDenied
        }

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
        } else if lookupFailed, !isLookingUp,
                  Date.now.timeIntervalSince(lastLookupStart) >= Self.retryInterval {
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
        lookupFailed = false
    }

    // MARK: - Katalogsuche

    private func startLookup(for track: NowPlayingTrack) {
        lookupTask?.cancel()
        currentSong = nil
        isFavorited = false
        lookupFailed = false

        guard !track.isStream, MusicAuthorization.currentStatus == .authorized else {
            isLookingUp = false
            return
        }

        isLookingUp = true
        lastLookupStart = .now
        lookupTask = Task { [weak self] in
            await self?.lookUp(track)
        }
    }

    private func lookUp(_ lookedUpTrack: NowPlayingTrack) async {
        var song: Song?
        var favorited = false
        var failed = false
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
            failed = true
            Self.logger.error("Catalog search failed: \(error.localizedDescription, privacy: .public)")
        }

        // Der Titel kann während der Anfrage gewechselt haben: dann gehört das Ergebnis nicht mehr hierher.
        guard !Task.isCancelled, track == lookedUpTrack else { return }
        currentSong = song
        isFavorited = favorited
        lookupFailed = failed
        isLookingUp = false
    }

    // MARK: - Abgleich

    /// Grundtitel muss exakt passen (Zusätze in Klammern und nach „ - “ zählen nicht). Bei bekanntem Künstler
    /// muss auch er passen (gleich oder enthalten, wegen Features), sonst muss das Album passen.
    /// Gleichstand entscheiden Album, dann der exakte Volltitel.
    private static func bestMatch(in songs: MusicItemCollection<Song>, for track: NowPlayingTrack) -> Song? {
        let baseTitle = baseName(track.title)
        let artist = normalize(track.artist)
        let album = baseName(track.album)

        var best: (song: Song, score: Int)?
        for song in songs {
            guard !baseTitle.isEmpty, baseName(song.title) == baseTitle else { continue }

            let albumMatches = !album.isEmpty && song.albumTitle.map { baseName($0) == album } == true

            if artist.isEmpty {
                guard albumMatches else { continue }
            } else {
                let songArtist = normalize(song.artistName)
                guard !songArtist.isEmpty, songArtist == artist || songArtist.contains(artist) || artist.contains(songArtist) else { continue }
            }

            var score = 0
            if albumMatches { score += 2 }
            if normalize(song.title) == normalize(track.title) { score += 1 }

            if best == nil || score > best!.score {
                best = (song, score)
            }
        }
        return best?.song
    }

    /// Titel ohne Klammer-Zusätze und ohne Anhang nach „ - “/„ – “/„ — “, normalisiert.
    private static func baseName(_ text: String) -> String {
        var result = text.replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]"#, with: " ", options: .regularExpression)
        for separator in [" - ", " – ", " — "] {
            if let range = result.range(of: separator) {
                result = String(result[..<range.lowerBound])
            }
        }
        let base = normalize(result)
        return base.isEmpty ? normalize(text) : base
    }

    /// Kleinbuchstaben, ohne Akzente, einheitliche Apostrophe, „&“ = „and“, einfache Leerzeichen.
    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "ʼ", with: "'")
            .replacingOccurrences(of: "&", with: " and ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
