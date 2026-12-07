import Foundation

/// Privacy switches. Both are left out of backups: incognito is a passing choice, and the lock depends on this device.
extension AppSettings {
    /// While on, the reader records nothing: no history, no chapter progress, no reading sessions.
    static let incognitoKey = "privacy.incognito"
    /// Ask for Face ID / Touch ID (or the passcode) when Poyomi opens or comes back. Off by default.
    static let appLockKey = "privacy.appLock"

    static var incognito: Bool {
        get { UserDefaults.standard.bool(forKey: incognitoKey) }
        set { UserDefaults.standard.set(newValue, forKey: incognitoKey) }
    }

    static var appLock: Bool {
        get { UserDefaults.standard.bool(forKey: appLockKey) }
        set { UserDefaults.standard.set(newValue, forKey: appLockKey) }
    }
}
