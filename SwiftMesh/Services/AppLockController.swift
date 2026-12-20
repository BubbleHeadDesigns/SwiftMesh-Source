//
//  AppLockController.swift
//  SwiftMesh
//
//  App lock / biometrics (Nice, but cheap and worth having given the kind
//  of contact/location data this app handles). Gates the whole app at
//  launch and on return from background; does not protect individual
//  screens.
//

import Foundation
import LocalAuthentication
import Observation

@MainActor
@Observable
final class AppLockController {
    var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Self.defaultsKey) }
    }
    private(set) var isUnlocked = true

    private static let defaultsKey = "appLockEnabled"

    init() {
        isEnabled = UserDefaults.standard.bool(forKey: Self.defaultsKey)
        isUnlocked = !isEnabled
    }

    func lock() {
        guard isEnabled else { return }
        isUnlocked = false
    }

    @discardableResult
    func unlock() async -> Bool {
        guard isEnabled else { isUnlocked = true; return true }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No biometrics/passcode configured on this device — don't lock
            // the user out of their own contacts.
            isUnlocked = true
            return true
        }
        do {
            let success = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "Unlock SwiftMesh"
            )
            isUnlocked = success
            return success
        } catch {
            isUnlocked = false
            return false
        }
    }
}
