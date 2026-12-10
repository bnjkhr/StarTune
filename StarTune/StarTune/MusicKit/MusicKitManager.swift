//
//  MusicKitManager.swift
//  StarTune
//
//  Created on 2025-10-24.
//

import Combine
import Foundation
import MusicKit

/// Hält den MusicKit-Berechtigungsstatus. Fragt nie von selbst nach, nur auf Anforderung.
@MainActor
final class MusicKitManager: ObservableObject {
    @Published private(set) var authorizationStatus = MusicAuthorization.currentStatus

    var isAuthorized: Bool { authorizationStatus == .authorized }

    /// Liest den aktuellen Status neu (z. B. nachdem der Nutzer in den Systemeinstellungen etwas geändert hat).
    func refreshAuthorizationStatus() {
        let current = MusicAuthorization.currentStatus
        if current != authorizationStatus {
            authorizationStatus = current
        }
    }

    /// Zeigt den System-Dialog für die Apple-Music-Berechtigung.
    @discardableResult
    func requestAuthorization() async -> MusicAuthorization.Status {
        let status = await MusicAuthorization.request()
        refreshAuthorizationStatus()
        return status
    }
}
