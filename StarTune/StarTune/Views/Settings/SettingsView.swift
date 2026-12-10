//
//  SettingsView.swift
//  StarTune
//
//  Created on 2025-11-18.
//

import AppKit
import ServiceManagement
import SwiftUI

/// Einstellungen: „Beim Anmelden starten“ (Systemstatus) und Version.
struct SettingsView: View {
    private let autoStart = AutoStartManager()

    @State private var launchAtLogin = false
    @State private var needsApproval = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                Toggle("Launch at Login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { setLaunchAtLogin($0) }
                ))

                if needsApproval {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Confirm StarTune in System Settings under Login Items.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Open Login Items") {
                            autoStart.openLoginItemsSettings()
                        }
                        .buttonStyle(.link)
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section {
                LabeledContent("Version", value: versionText)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    private func refresh() {
        launchAtLogin = autoStart.isRegistered
        needsApproval = autoStart.status == .requiresApproval
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try autoStart.setEnabled(enabled)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        // Zeigt immer den echten Systemstatus, auch wenn das Umschalten fehlschlug.
        refresh()
    }
}

#Preview {
    SettingsView()
}
