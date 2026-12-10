//
//  MenuBarView.swift
//  StarTune
//
//  Created on 2025-10-24.
//

import AppKit
import MusicKit
import SwiftUI

/// Stellt sicher, dass es nur ein Einstellungsfenster gibt.
private enum SettingsWindowManager {
    private static var settingsWindow: NSWindow?

    static func open() {
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            window.title = String(localized: "Settings Window Title")
            window.isReleasedWhenClosed = false
            window.styleMask = [.titled, .closable]
            settingsWindow = window
        }

        NSApp.activate()
        settingsWindow?.center()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

/// Inhalt des Menüleisten-Fensters: ein Zustand, eine Hauptaktion.
struct MenuBarView: View {
    @ObservedObject var musicKitManager: MusicKitManager
    @ObservedObject var playbackMonitor: PlaybackMonitor

    @Environment(\.openURL) private var openURL

    @State private var favoritesService = FavoritesService()
    @State private var isProcessing = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content

            Divider()
                .padding(.horizontal, -14)

            footer
        }
        .padding(14)
        .frame(width: 300)
        .onAppear { musicKitManager.refreshAuthorizationStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            musicKitManager.refreshAuthorizationStatus()
        }
        .onChange(of: playbackMonitor.track) {
            errorMessage = nil
        }
    }

    @ViewBuilder
    private var content: some View {
        if !musicKitManager.isAuthorized {
            accessMissing
        } else if let track = playbackMonitor.track {
            nowPlaying(track)
        } else {
            nothingPlaying
        }
    }

    // MARK: - Zustände

    private var accessMissing: some View {
        let canAsk = musicKitManager.authorizationStatus == .notDetermined
        return VStack(spacing: 14) {
            placeholder(
                symbol: "star",
                title: "Access to Apple Music Is Missing",
                message: "Without access, StarTune can’t add songs to your favorites."
            )
            Button {
                if canAsk {
                    Task {
                        await musicKitManager.requestAuthorization()
                        playbackMonitor.refreshCurrentTrack()
                    }
                } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Media") {
                    openURL(url)
                }
            } label: {
                Text(canAsk ? "Allow Access" : "Open System Settings")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    private var nothingPlaying: some View {
        VStack(spacing: 14) {
            placeholder(
                symbol: "music.note",
                title: "Nothing Playing",
                message: "Start a song in Music, then you can favorite it here with one click."
            )
            Button {
                openMusic()
            } label: {
                Text("Open Music")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    private func placeholder(symbol: String, title: LocalizedStringKey, message: LocalizedStringKey) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .padding(.bottom, 2)
                .accessibilityHidden(true)
            Text(title)
                .font(.body.weight(.semibold))
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private func nowPlaying(_ track: NowPlayingTrack) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                cover
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    Text([track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if playbackMonitor.playerState == .paused {
                        Text("Paused")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }

            favoriteControls

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var cover: some View {
        Group {
            if let artwork = playbackMonitor.currentSong?.artwork {
                ArtworkImage(artwork, width: 64, height: 64)
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(.quaternary)
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .frame(width: 64, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("Album cover")
    }

    @ViewBuilder
    private var favoriteControls: some View {
        if playbackMonitor.isFavorited {
            HStack {
                Label {
                    Text("In Your Favorites")
                        .font(.body.weight(.semibold))
                } icon: {
                    Image(systemName: "star.fill")
                        .foregroundStyle(.yellow)
                }
                Spacer()
                Button("Remove") {
                    update(adding: false)
                }
                .buttonStyle(.link)
                .disabled(isProcessing)
            }
        } else {
            VStack(spacing: 6) {
                Button {
                    update(adding: true)
                } label: {
                    HStack(spacing: 6) {
                        if isProcessing {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "star")
                        }
                        Text("Add to Favorites")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(playbackMonitor.currentSong == nil || isProcessing)

                if playbackMonitor.currentSong == nil && !playbackMonitor.isLookingUp {
                    Text("Not found in the Apple Music catalog")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("Settings…") {
                SettingsWindowManager.open()
            }
            .buttonStyle(.link)

            Spacer()

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                HStack(spacing: 4) {
                    Text("Quit")
                    Text("⌘Q")
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q")
        }
    }

    // MARK: - Aktionen

    private func update(adding: Bool) {
        guard let song = playbackMonitor.currentSong else { return }
        let track = playbackMonitor.track
        isProcessing = true
        errorMessage = nil

        Task {
            do {
                if adding {
                    try await favoritesService.addToFavorites(song: song)
                } else {
                    try await favoritesService.removeFromFavorites(song: song)
                }
                if playbackMonitor.track == track {
                    playbackMonitor.setFavorited(adding)
                }
            } catch {
                if playbackMonitor.track == track {
                    errorMessage = error.localizedDescription
                }
            }
            isProcessing = false
        }
    }

    private func openMusic() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Music") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
