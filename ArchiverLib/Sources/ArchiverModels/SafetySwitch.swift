//
//  SafetySwitch.swift
//  ArchiverLib
//

import Foundation

/// Local kill switches for risky behaviour. They default to the normal behaviour and can be flipped
/// without a release, e.g. `defaults write <bundle id> keepOriginalsAfterImport -bool YES`.
public enum SafetySwitch {
    /// UserDefaults key of ``keepOriginals``.
    public static let keepOriginalsKey = "keepOriginalsAfterImport"

    /// When `true`, an import never deletes its source: staged files move to `RetainedOriginals` in Application Support and a
    /// document moved between storage providers stays at its source.
    public static var keepOriginals: Bool {
        UserDefaults.standard.bool(forKey: keepOriginalsKey)
    }
}
