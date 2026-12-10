//
//  AutoStartManager.swift
//  StarTune
//
//  Created on 2025-11-18.
//

import ServiceManagement

/// Kapselt „Beim Anmelden starten“ über `SMAppService.mainApp`.
/// Die Quelle der Wahrheit ist immer der Systemstatus, nicht eine eigene Einstellung.
struct AutoStartManager {
    var status: SMAppService.Status {
        SMAppService.mainApp.status
    }

    /// `true`, auch wenn das System noch die Bestätigung in den Systemeinstellungen abwartet.
    var isRegistered: Bool {
        status == .enabled || status == .requiresApproval
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            guard !isRegistered else { return }
            try SMAppService.mainApp.register()
        } else {
            guard status != .notRegistered else { return }
            try SMAppService.mainApp.unregister()
        }
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
