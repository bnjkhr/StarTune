//
//  FavoritesService.swift
//  StarTune
//
//  Created on 2025-10-24.
//

import Foundation
import MusadoraKit
import MusicKit

/// Favoriten laufen in Apple Music über Bewertungen: „Favorit“ ist die frühere „Love“-Bewertung (`.like`).
final class FavoritesService {

    /// Prüft, ob ein Song favorisiert ist. Ein Fehler (z. B. 404 ohne Bewertung) gilt als „nicht favorisiert“.
    func isFavorited(song: Song) async -> Bool {
        guard let rating = try? await MCatalog.getRating(for: song) else { return false }
        return rating.value == .like
    }

    func addToFavorites(song: Song) async throws {
        try ensureAuthorized()
        do {
            _ = try await MCatalog.addRating(for: song, rating: .like)
        } catch {
            throw FavoritesError.requestFailed
        }
    }

    func removeFromFavorites(song: Song) async throws {
        try ensureAuthorized()
        do {
            _ = try await MCatalog.deleteRating(for: song)
        } catch {
            throw FavoritesError.requestFailed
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
