//
//  MusicAppBridge.swift
//  StarTune
//
//  Created on 2025-10-24.
//

import Foundation
import OSLog

/// Wiedergabezustand von Music.app. „Nicht gestartet“ zählt als `stopped`.
enum PlayerState: Equatable {
    case playing
    case paused
    case stopped
}

/// Der Titel, den Music.app gerade geladen hat (Angaben aus Music.app, nicht aus dem Katalog).
struct NowPlayingTrack: Equatable {
    let title: String
    let artist: String
    let album: String
}

/// Momentaufnahme aus Music.app.
struct NowPlayingSnapshot: Equatable {
    let state: PlayerState
    let track: NowPlayingTrack?

    static let stopped = NowPlayingSnapshot(state: .stopped, track: nil)
}

/// Liest per AppleScript, was Music.app gerade abspielt.
final class MusicAppBridge {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.benkohler.StarTune",
        category: "MusicAppBridge"
    )

    /// ASCII 31 (Unit Separator) kommt in Titeln praktisch nie vor, anders als `|`.
    private static let separator = Character(UnicodeScalar(31))

    private static let script = """
        set sep to character id 31
        if application "Music" is not running then return "stopped"
        tell application "Music"
            try
                set playerStatus to "stopped"
                if player state is playing then set playerStatus to "playing"
                if player state is paused then set playerStatus to "paused"
                if playerStatus is "stopped" then return "stopped"
                set t to current track
                return playerStatus & sep & (name of t) & sep & (artist of t) & sep & (album of t)
            on error errMsg number errNum
                return "error" & sep & errNum & sep & errMsg
            end try
        end tell
        """

    private var lastError: String?

    /// Fragt Music.app ab. Liefert bei Fehlern `.stopped` und loggt jeden neuen Fehler einmal.
    func snapshot() -> NowPlayingSnapshot {
        var errorInfo: NSDictionary?
        guard let script = NSAppleScript(source: Self.script) else {
            logFailure("Could not create AppleScript object")
            return .stopped
        }
        let output = script.executeAndReturnError(&errorInfo)

        if let errorInfo {
            let number = errorInfo["NSAppleScriptErrorNumber"] as? Int ?? 0
            let message = errorInfo["NSAppleScriptErrorMessage"] as? String ?? "unknown"
            logFailure("AppleScript error \(number): \(message)")
            return .stopped
        }

        guard let text = output.stringValue else {
            logFailure("AppleScript returned no text")
            return .stopped
        }

        let parts = text.split(separator: Self.separator, omittingEmptySubsequences: false).map(String.init)
        switch parts.first {
        case "playing", "paused":
            guard parts.count >= 4, !parts[1].isEmpty else {
                logFailure("Unexpected AppleScript result with \(parts.count) fields")
                return .stopped
            }
            lastError = nil
            return NowPlayingSnapshot(
                state: parts[0] == "playing" ? .playing : .paused,
                track: NowPlayingTrack(title: parts[1], artist: parts[2], album: parts[3])
            )
        case "error":
            logFailure("Music.app error \(parts.dropFirst().joined(separator: ": "))")
            return .stopped
        default:
            lastError = nil
            return .stopped
        }
    }

    private func logFailure(_ message: String) {
        guard message != lastError else { return }
        lastError = message
        Self.logger.error("\(message, privacy: .public)")
    }
}
