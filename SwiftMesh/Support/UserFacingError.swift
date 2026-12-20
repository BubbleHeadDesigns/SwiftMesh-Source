//
//  UserFacingError.swift
//  SwiftMesh
//
//  Words for errors shown on screen. Interpolating an error ("\(error)")
//  prints its Swift description, so people saw things like
//  "CancellationError()", "timeout" or "deviceError(code: 3)". Use
//  `error.userMessage` anywhere an error reaches the screen; logs keep the
//  raw description.
//

import Foundation
import MeshCore

extension Error {
    /// A short sentence fragment for status text, e.g. "the node didn't
    /// answer". Starts lowercase so it reads after "Couldn't add contact: ".
    var userMessage: String {
        UserFacingError.message(for: self)
    }

    /// `userMessage` as a sentence on its own: capitalized, with a full
    /// stop.
    var userSentence: String {
        let text = userMessage
        guard let first = text.first else { return text }
        let capitalized = first.uppercased() + text.dropFirst()
        return capitalized.hasSuffix(".") ? capitalized : capitalized + "."
    }

    /// True for a cancelled task or request, which isn't a failure worth
    /// showing (leaving a screen, a newer request replacing an older one).
    var isCancellation: Bool {
        if self is CancellationError { return true }
        if let urlError = self as? URLError, urlError.code == .cancelled { return true }
        return false
    }
}

enum UserFacingError {
    static func message(for error: Error) -> String {
        if error.isCancellation {
            return String(localized: "the request was cancelled")
        }
        if let error = error as? MeshCoreError {
            return message(for: error)
        }
        if let error = error as? MeshTransportError {
            return message(for: error)
        }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return String(localized: "there's no internet connection")
            case .timedOut:
                return String(localized: "the server didn't answer in time")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return String(localized: "couldn't reach the server")
            default:
                break
            }
        }
        // Errors that describe themselves (LocalizedError) and system
        // errors (Foundation, Core Bluetooth, Network) already carry a
        // readable, localized description.
        let domain = (error as NSError).domain
        if error is LocalizedError || ["NS", "kCF", "CB", "Network", "SwiftData"].contains(where: domain.hasPrefix) {
            return error.localizedDescription
        }
        return String(localized: "something went wrong (\(String(describing: error)))")
    }

    static func message(for error: MeshCoreError) -> String {
        switch error {
        case .timeout:
            return String(localized: "the node didn't answer. Check it's connected and in range")
        case let .deviceError(code):
            if let known = ErrorCode(rawValue: code) { return known.summary }
            return String(localized: "the node reported error \(code)")
        case .notConnected, .sessionNotStarted:
            return String(localized: "the node isn't connected")
        case .connectionLost:
            return String(localized: "the connection to the node was lost")
        case .bluetoothUnavailable:
            return String(localized: "Bluetooth isn't available on this device")
        case .bluetoothUnauthorized:
            return String(localized: "SwiftMesh doesn't have Bluetooth permission. Turn it on in Settings > Privacy & Security > Bluetooth")
        case .bluetoothPoweredOff:
            return String(localized: "Bluetooth is turned off")
        case .featureDisabled:
            return String(localized: "this feature is turned off on the node")
        case .contactNotFound:
            return String(localized: "the node doesn't have that contact")
        case let .dataTooLarge(maxSize, _):
            return String(localized: "that's too large to send (limit \(maxSize) bytes)")
        case .signingFailed:
            return String(localized: "the node couldn't sign the request")
        case let .invalidInput(detail):
            return String(localized: "invalid input: \(detail)")
        case .parseError, .invalidResponse:
            return String(localized: "the node sent a reply SwiftMesh couldn't read. Its firmware may be newer or older than expected")
        case let .commandFailed(_, reason):
            return String(localized: "the node refused the command: \(reason)")
        case let .unknown(detail):
            return String(localized: "something went wrong (\(detail))")
        @unknown default:
            return String(localized: "something went wrong (\(String(describing: error)))")
        }
    }

    static func message(for error: MeshTransportError) -> String {
        switch error {
        case .notConnected:
            return String(localized: "the node isn't connected")
        case .connectionFailed:
            return String(localized: "couldn't connect to the node. Check it's on and in range")
        case .sendFailed:
            return String(localized: "couldn't send to the node")
        case .deviceNotFound:
            return String(localized: "the node wasn't found. Check it's on and in range")
        case .serviceNotFound, .characteristicNotFound:
            return String(localized: "this device doesn't look like a MeshCore companion node")
        }
    }
}
