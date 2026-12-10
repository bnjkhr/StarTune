//
//  MusicAppBridge.swift
//  StarTune
//
//  Created on 2025-10-24.
//

import Foundation
import OSLog

/// Wiedergabezustand von Music.app. „Nicht gestartet“ zählt als `stopped`, Spulen als `playing`.
nonisolated enum PlayerState: Equatable {
    case playing
    case paused
    case stopped
}

/// Der Titel, den Music.app gerade geladen hat (Angaben aus Music.app, nicht aus dem Katalog).
nonisolated struct NowPlayingTrack: Equatable {
    let title: String
    let artist: String
    let album: String
    /// Radio oder Stream: nicht im Katalog und nicht favorisierbar.
    var isStream = false
}

/// Momentaufnahme aus Music.app.
nonisolated struct NowPlayingSnapshot: Equatable {
    let state: PlayerState
    let track: NowPlayingTrack?
    /// Der Nutzer hat StarTune die Automation für Musik verweigert (-1743/-1744).
    var automationDenied = false

    static let stopped = NowPlayingSnapshot(state: .stopped, track: nil)
    static let denied = NowPlayingSnapshot(state: .stopped, track: nil, automationDenied: true)
}

/// Liest per AppleScript, was Music.app gerade abspielt.
///
/// Das Skript wird einmal kompiliert und ausschließlich auf einer eigenen seriellen Queue ausgeführt,
/// damit ein hängendes Music.app oder ein offener Automation-Dialog die App nicht einfriert.
nonisolated final class MusicAppBridge: @unchecked Sendable {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.benkohler.StarTune",
        category: "MusicAppBridge"
    )

    /// ASCII 31 (Unit Separator) kommt in Titeln praktisch nie vor, anders als `|`.
    private static let separator = Character(UnicodeScalar(31))

    private static let source = """
        on txt(v)
            if v is missing value then return ""
            try
                return v as text
            on error
                return ""
            end try
        end txt

        set sep to character id 31
        if application "Music" is not running then return "stopped"
        with timeout of 3 seconds
            tell application "Music"
                try
                    set s to player state
                    set playerStatus to "stopped"
                    if s is playing or s is fast forwarding or s is rewinding then set playerStatus to "playing"
                    if s is paused then set playerStatus to "paused"
                    if playerStatus is "stopped" then return "stopped"
                    set entryKind to "track"
                    set n to ""
                    set a to ""
                    set al to ""
                    try
                        set t to current track
                        try
                            if class of t is URL track then set entryKind to "stream"
                        end try
                        try
                            set v to name of t
                            set n to my txt(v)
                        end try
                        try
                            set v to artist of t
                            set a to my txt(v)
                        end try
                        try
                            set v to album of t
                            set al to my txt(v)
                        end try
                        -- Gestreamte Apple-Music-Titel können ebenfalls URL-Tracks sein; Sender haben kein Album.
                        if entryKind is "stream" and al is not "" then set entryKind to "track"
                    on error
                        set entryKind to "stream"
                    end try
                    if entryKind is "stream" then
                        try
                            set v to current stream title
                            set streamTitle to my txt(v)
                            if streamTitle is not "" then set n to streamTitle
                        end try
                    end if
                    return playerStatus & sep & entryKind & sep & n & sep & a & sep & al
                on error errMsg number errNum
                    return "error" & sep & errNum & sep & errMsg
                end try
            end tell
        end timeout
        """

    /// Setzt `favorited` des aktuellen Titels, aber nur, wenn Name und Interpret noch stimmen.
    /// Die Werte kommen als Parameter an, nie per String-Interpolation im Quelltext.
    private static let favoriteSource = """
        on setFav(wanted, expectedName, expectedArtist)
            try
                if application "Music" is not running then return false
                with timeout of 3 seconds
                    tell application "Music"
                        set t to current track
                        if (name of t) is not expectedName then return false
                        if (artist of t) is not expectedArtist then return false
                        set favorited of t to wanted
                        -- Gestreamte Titel sind eigene Objekte; „Lieblingstitel“ zeigt die Kopie in der
                        -- Mediathek. Beim Entfernen auch die passende Kopie (gleiche Dauer ±3 s) ändern.
                        if wanted is false then
                            try
                                set d to duration of t
                                repeat with x in (tracks of library playlist 1 whose name is expectedName and artist is expectedArtist and favorited is true)
                                    set dx to duration of x
                                    if dx - d < 3 and d - dx < 3 then set favorited of x to false
                                end repeat
                            end try
                        end if
                        return true
                    end tell
                end timeout
            on error
                return false
            end try
        end setFav
        """

    // FourCC-Konstanten der Subroutinen-Events (in Swift nicht importiert).
    private static let suiteClass = AEEventClass(0x6173_6372)  // 'ascr'
    private static let subroutineEvent = AEEventID(0x7073_6272)  // 'psbr'
    private static let subroutineNameKey = AEKeyword(0x736E_616D)  // 'snam'

    private let queue = DispatchQueue(label: "com.benkohler.StarTune.music-bridge", qos: .utility)
    // Nur von `queue` aus benutzt.
    private var compiled: NSAppleScript?
    private var compiledFavorite: NSAppleScript?
    private var lastError: String?

    /// Setzt oder entfernt den Favoriten direkt in Music.app, damit die Änderung sofort sichtbar ist.
    /// Gibt `true` zurück, wenn Music.app den Wert gesetzt hat. Titel und Interpret müssen zum
    /// aktuellen Titel in Music.app passen, sonst bleibt alles unverändert.
    func setFavorited(_ value: Bool, title: String, artist: String) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.writeFavorited(value, title: title, artist: artist))
            }
        }
    }

    /// Fragt Music.app ab, ohne den Aufrufer zu blockieren.
    func snapshot() async -> NowPlayingSnapshot {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.readSnapshot())
            }
        }
    }

    // MARK: - Auf der Queue

    private func readSnapshot() -> NowPlayingSnapshot {
        if compiled == nil {
            let script = NSAppleScript(source: Self.source)
            var compileError: NSDictionary?
            script?.compileAndReturnError(&compileError)
            if let compileError {
                logFailure("AppleScript compile error: \(compileError)")
                return .stopped
            }
            compiled = script
        }
        guard let compiled else {
            logFailure("Could not create AppleScript object")
            return .stopped
        }

        var errorInfo: NSDictionary?
        let output = compiled.executeAndReturnError(&errorInfo)

        if let errorInfo {
            let number = errorInfo["NSAppleScriptErrorNumber"] as? Int ?? 0
            let message = errorInfo["NSAppleScriptErrorMessage"] as? String ?? "unknown"
            logFailure("AppleScript error \(number): \(message)")
            return Self.isDenied(number) ? .denied : .stopped
        }

        guard let text = output.stringValue else {
            logFailure("AppleScript returned no text")
            return .stopped
        }

        let parts = text.split(separator: Self.separator, omittingEmptySubsequences: false).map(String.init)
        switch parts.first {
        case "playing", "paused":
            guard parts.count >= 5 else {
                logFailure("Unexpected AppleScript result with \(parts.count) fields")
                return .stopped
            }
            lastError = nil
            let isStream = parts[1] == "stream"
            guard isStream || !parts[2].isEmpty else {
                logFailure("Track without title")
                return .stopped
            }
            return NowPlayingSnapshot(
                state: parts[0] == "playing" ? .playing : .paused,
                track: NowPlayingTrack(title: parts[2], artist: parts[3], album: parts[4], isStream: isStream)
            )
        case "error":
            let number = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            logFailure("Music.app error \(parts.dropFirst().joined(separator: ": "))")
            return Self.isDenied(number) ? .denied : .stopped
        default:
            lastError = nil
            return .stopped
        }
    }

    private func writeFavorited(_ value: Bool, title: String, artist: String) -> Bool {
        if compiledFavorite == nil {
            let script = NSAppleScript(source: Self.favoriteSource)
            var compileError: NSDictionary?
            script?.compileAndReturnError(&compileError)
            if let compileError {
                logFailure("AppleScript compile error (favorite): \(compileError)")
                return false
            }
            compiledFavorite = script
        }
        guard let compiledFavorite else {
            logFailure("Could not create AppleScript object (favorite)")
            return false
        }

        let event = NSAppleEventDescriptor(
            eventClass: Self.suiteClass,
            eventID: Self.subroutineEvent,
            targetDescriptor: NSAppleEventDescriptor.currentProcess(),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(NSAppleEventDescriptor(string: "setfav"), forKeyword: Self.subroutineNameKey)
        let parameters = NSAppleEventDescriptor.list()
        parameters.insert(NSAppleEventDescriptor(boolean: value), at: 1)
        parameters.insert(NSAppleEventDescriptor(string: title), at: 2)
        parameters.insert(NSAppleEventDescriptor(string: artist), at: 3)
        event.setParam(parameters, forKeyword: AEKeyword(keyDirectObject))

        var errorInfo: NSDictionary?
        let result = compiledFavorite.executeAppleEvent(event, error: &errorInfo)
        if let errorInfo {
            let number = errorInfo["NSAppleScriptErrorNumber"] as? Int ?? 0
            let message = errorInfo["NSAppleScriptErrorMessage"] as? String ?? "unknown"
            logFailure("AppleScript error (favorite) \(number): \(message)")
            return false
        }
        return result.booleanValue
    }

    private static func isDenied(_ number: Int) -> Bool {
        number == -1743 || number == -1744
    }

    private func logFailure(_ message: String) {
        guard message != lastError else { return }
        lastError = message
        Self.logger.error("\(message, privacy: .public)")
    }
}
