//
//  LockedValue.swift
//  SwiftMesh
//

import Foundation

/// A single lock-protected optional, for small process-wide state read
/// from more than one isolation domain.
final class LockedValue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value?

    init(_ initial: Value? = nil) { stored = initial }

    var value: Value? {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}
