//
//  StarTuneApp.swift
//  StarTune
//
//  Created on 2025-10-24.
//

import SwiftUI

@main
struct StarTuneApp: App {
    @StateObject private var musicKitManager: MusicKitManager
    @StateObject private var playbackMonitor: PlaybackMonitor

    init() {
        // Menüleisten-App ohne Dock-Symbol (LSUIElement in der Info.plist).
        // Das Monitoring startet mit der App, damit das Symbol von Anfang an stimmt.
        let monitor = PlaybackMonitor()
        monitor.startMonitoring()
        _playbackMonitor = StateObject(wrappedValue: monitor)
        _musicKitManager = StateObject(wrappedValue: MusicKitManager())
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(
                musicKitManager: musicKitManager,
                playbackMonitor: playbackMonitor
            )
        } label: {
            MenuBarLabel(playbackMonitor: playbackMonitor)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Menüleisten-Symbol: Umriss = nichts läuft, gefüllt = Song läuft, Häkchen = gerade favorisiert.
private struct MenuBarLabel: View {
    @ObservedObject var playbackMonitor: PlaybackMonitor

    var body: some View {
        if playbackMonitor.showsConfirmation {
            Image(systemName: "checkmark")
                .accessibilityLabel("Added to Favorites")
        } else {
            Image(systemName: isPlaying ? "star.fill" : "star")
                .accessibilityLabel("StarTune")
        }
    }

    private var isPlaying: Bool {
        playbackMonitor.track != nil && playbackMonitor.playerState == .playing
    }
}
