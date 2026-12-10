//
//  FavoritesService.swift
//  StarTune
//
//  Created on 2025-10-24.
//

import Foundation
import MusadoraKit
import MusicKit

/// Favoriten in Apple Music.
///
/// Hinzufügen läuft über den Favoriten-Endpunkt (`/me/favorites`): Nur dann zeigt Musik den Titel
/// sofort unter „Lieblingstitel“. Eine reine Bewertung (`.like`) übernimmt Musik erst nach einem
/// Neustart, deshalb dient sie nur als Rückfall. Status und Entfernen laufen über die Bewertung,
/// weil die API kein Lesen oder Löschen von Favoriten anbietet.
final class FavoritesService {

    /// Prüft, ob ein Song favorisiert ist. Ein Fehler (z. B. 404 ohne Bewertung) gilt als „nicht favorisiert“.
    func isFavorited(song: Song) async -> Bool {
        guard let rating = try? await MCatalog.getRating(for: song) else { return false }
        return rating.value == .like
    }

    func addToFavorites(song: Song) async throws {
        try ensureAuthorized()
        if (try? await MCatalog.favorite(song: song)) == true {
            return
        }
        do {
            _ = try await MCatalog.addRating(for: song, rating: .like)
        } catch {
            throw FavoritesError.requestFailed
        }
    }

    /// Entfernt den Favoriten zuerst direkt in Music.app (nur wenn dort noch derselbe Titel läuft),
    /// damit er sofort verschwindet. Danach wird die Bewertung gelöscht. Hat Music.app den Wert
    /// gesetzt, ist ein Fehler beim Löschen der Bewertung unerheblich.
    func removeFromFavorites(song: Song, track: NowPlayingTrack, bridge: MusicAppBridge) async throws {
        try ensureAuthorized()
        let removedInMusic = await bridge.setFavorited(false, title: track.title, artist: track.artist)
        do {
            _ = try await MCatalog.deleteRating(for: song)
        } catch {
            if !removedInMusic {
                throw FavoritesError.requestFailed
            }
        }
    }

    private func ensureAuthorized() throws {
        guard MusicAuthorization.currentStatus == .authorized else {
            throw FavoritesError.notAuthorized
        }
    }
}

enum FavoritesError: LocalizedError {
    case notAuthorized
    case requestFailed

    var errorDescription: String? {
        switch self {
        case .notAuthorized:
            return String(localized: "Access to Apple Music isn’t allowed.")
        case .requestFailed:
            return String(localized: "Couldn’t update your favorites. Please try again.")
        }
    }
}
