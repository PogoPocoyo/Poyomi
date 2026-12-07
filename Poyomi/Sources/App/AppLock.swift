import LocalAuthentication
import Observation
import SwiftUI
import UIKit

/// The optional Face ID lock. When it's on, Poyomi locks whenever it goes to the background and asks for Face ID,
/// Touch ID or the device passcode when it comes back. The lock screen lives in its own window above everything,
/// so it also covers the reader and any open sheet, and it hides the app in the app switcher.
@MainActor
@Observable
final class AppLock {
    enum Biometry { case faceID, touchID, opticID, passcode, none }

    /// Unlocking is required before the app can be used.
    private(set) var isLocked = false
    private(set) var isAuthenticating = false
    /// The cover is up, either locked or only hiding the app while it's inactive.
    private(set) var isCovering = false

    @ObservationIgnored private var window: UIWindow?
    /// Set when the app went to the background while locked, so coming back asks straight away. Not set by the
    /// inactive/active bounce the Face ID prompt itself causes, so cancelling the prompt doesn't re-open it in a loop.
    @ObservationIgnored private var promptOnActive = false

    init() {
        if AppSettings.appLock {
            isLocked = true
            promptOnActive = true
        }
    }

    var isEnabled: Bool { AppSettings.appLock }

    /// What the device can use to unlock.
    static func biometry() -> Biometry {
        let context = LAContext()
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) {
            switch context.biometryType {
            case .faceID: return .faceID
            case .touchID: return .touchID
            case .opticID: return .opticID
            default: break
            }
        }
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) ? .passcode : .none
    }

    static func biometryName(_ biometry: Biometry) -> String {
        switch biometry {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .opticID: "Optic ID"
        case .passcode, .none: "Passcode"
        }
    }

    static func biometrySymbol(_ biometry: Biometry) -> String {
        switch biometry {
        case .faceID: "faceid"
        case .touchID: "touchid"
        case .opticID: "opticid"
        case .passcode, .none: "lock.fill"
        }
    }

    /// Asks for Face ID, Touch ID or the passcode. True when the person proved it's them.
    static func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return false }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    /// Turns the lock on after a successful check, so nobody turns it on with a face the device doesn't know.
    /// Turning it off needs a check too. Returns the setting now in effect.
    @discardableResult
    func setEnabled(_ enabled: Bool) async -> Bool {
        guard enabled != AppSettings.appLock else { return enabled }
        let reason = enabled ? "Lock Poyomi with your device's sign-in." : "Turn off the lock for Poyomi."
        guard await Self.authenticate(reason: reason) else { return AppSettings.appLock }
        AppSettings.appLock = enabled
        if !enabled { isLocked = false; promptOnActive = false; removeCover() }
        return enabled
    }

    // MARK: Scene phases

    func sceneChanged(to phase: ScenePhase) {
        guard AppSettings.appLock else {
            isLocked = false
            removeCover()
            return
        }
        switch phase {
        case .background:
            isLocked = true
            promptOnActive = true
            showCover()
        case .inactive:
            // Hides the library in the app switcher; the Face ID prompt passes through here too.
            showCover()
        case .active:
            if isLocked {
                showCover()
                if promptOnActive {
                    promptOnActive = false
                    Task { await unlock() }
                }
            } else {
                removeCover()
            }
        @unknown default:
            break
        }
    }

    func unlock() async {
        guard isLocked, !isAuthenticating else { return }
        isAuthenticating = true
        let success = await Self.authenticate(reason: "Unlock Poyomi.")
        isAuthenticating = false
        if success {
            isLocked = false
            removeCover()
        }
    }

    // MARK: Cover window

    private func showCover() {
        isCovering = true
        guard window == nil else { return }
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState != .unattached }
        guard let scene else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        let host = UIHostingController(rootView: AppLockScreen(lock: self))
        host.view.backgroundColor = .black
        window.rootViewController = host
        window.overrideUserInterfaceStyle = .dark
        window.isHidden = false
        self.window = window
    }

    private func removeCover() {
        isCovering = false
        guard let window else { return }
        UIView.animate(withDuration: 0.25, animations: { window.alpha = 0 }) { _ in
            window.isHidden = true
        }
        self.window = nil
    }
}

/// What the cover window shows: a plain black screen while hiding the app, an unlock button while locked.
struct AppLockScreen: View {
    let lock: AppLock
    private let biometry = AppLock.biometry()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Theme.paper)
                Text("Poyomi")
                    .font(Theme.display(30, .bold))
                    .foregroundStyle(Theme.paper)
                if lock.isLocked {
                    Button {
                        Task { await lock.unlock() }
                    } label: {
                        Label("Unlock with \(AppLock.biometryName(biometry))", systemImage: AppLock.biometrySymbol(biometry))
                            .font(Theme.ui(16, .bold))
                            .foregroundStyle(Theme.ink)
                            .padding(.horizontal, 22)
                            .frame(height: 48)
                            .background(Capsule().fill(Theme.paper))
                    }
                    .buttonStyle(PressableStyle(scale: 0.94))
                    .disabled(lock.isAuthenticating)
                    .opacity(lock.isAuthenticating ? 0.5 : 1)
                    .padding(.top, 10)
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.2), value: lock.isLocked)
        }
        .preferredColorScheme(.dark)
    }
}
