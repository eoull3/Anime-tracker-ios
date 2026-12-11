import AuthenticationServices
import Foundation
import UIKit

// MARK: - Sign in with Apple (Anitr 3.1)
//
// Honest scope: this is a *local identity only*. There is no
// Anitr server and no cloud sync: the Apple user identifier is
// kept in the Keychain and the name/email Apple shares (only on
// the first authorization) in UserDefaults, purely so the app
// can greet you by name. Signing out clears that local identity
// and nothing else; your list, ratings and history are untouched
// either way.
//
// Entitlement honesty: Sign in with Apple normally requires the
// `com.apple.developer.applesignin` entitlement, which a free
// Apple ID / SideStore re-signing may not be able to provision.
// Anitr deliberately does NOT add that entitlement, because an
// entitlement the signing identity cannot provision can break
// installation entirely. The button and flow below are the real
// AuthenticationServices ones; if iOS refuses the authorization
// (missing entitlement / provisioning), the user gets a clear
// Arabic explanation and the app keeps working as guest.

/// Result of one Apple authorization, already reduced to the
/// fields Anitr stores locally. `name`/`email` are only present
/// on the first authorization for this app, per Apple.
struct AppleIdentity {
    var userID: String
    var name: String?
    var email: String?
}

/// Runs the programmatic `ASAuthorizationController` flow (used
/// from the home profile header) and converts both that and the
/// official `SignInWithAppleButton` completion into
/// `AppleIdentity` / Arabic error messages for the store.
@MainActor
final class AppleSignInService: NSObject {
    /// Called with the authorized identity, or an Arabic message
    /// explaining the failure/cancellation.
    var onResult: ((Result<AppleIdentity, AppleSignInFailure>) -> Void)?

    private var controller: ASAuthorizationController?

    /// Starts Sign in with Apple requesting the full name and
    /// email scopes. The system sheet is presented from the
    /// key window.
    func signIn() {
        let provider = ASAuthorizationAppleIDProvider()
        let request = provider.createRequest()
        request.requestedScopes = [.fullName, .email]
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        self.controller = controller
        controller.performRequests()
    }

    /// Converts a credential from either flow into the stored
    /// identity. Returns nil for non-Apple-ID credentials.
    static func identity(from credential: ASAuthorizationCredential) -> AppleIdentity? {
        guard let appleCredential = credential as? ASAuthorizationAppleIDCredential else {
            return nil
        }
        let formatter = PersonNameComponentsFormatter()
        formatter.style = .default
        let formattedName = appleCredential.fullName.map { formatter.string(from: $0) }
        let name = formattedName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let email = appleCredential.email?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return AppleIdentity(
            userID: appleCredential.user,
            name: (name?.isEmpty == false) ? name : nil,
            email: (email?.isEmpty == false) ? email : nil
        )
    }

    /// Clear Arabic explanation for an authorization failure,
    /// including the free-signing entitlement limit.
    static func failureMessage(for error: Error) -> String {
        if let authError = error as? ASAuthorizationError {
            switch authError.code {
            case .canceled:
                return "أُلغي تسجيل الدخول بـ Apple. تقدر تكمل كضيف، قائمتك ما تتأثر."
            case .notHandled, .failed, .invalidResponse, .notInteractive:
                return "تعذّر تسجيل الدخول بـ Apple. غالبًا لأن قدرة Sign in with Apple تحتاج entitlement في توقيع التطبيق، والتوقيع المجاني عبر SideStore قد لا يدعمه. التطبيق يكمل كضيف وقائمتك محفوظة على جهازك كما هي."
            case .unknown:
                return "حدث خطأ غير معروف أثناء تسجيل الدخول بـ Apple. جرّب مرة ثانية، أو أكمل كضيف — قائمتك ما تتأثر."
            @unknown default:
                return "تعذّر تسجيل الدخول بـ Apple. أكمل كضيف، قائمتك محفوظة على جهازك."
            }
        }
        return "تعذّر تسجيل الدخول بـ Apple: \(error.localizedDescription). أكمل كضيف، قائمتك ما تتأثر."
    }

    /// Current credential state for a stored user identifier,
    /// checked when the app opens so a revoked Apple sign-in is
    /// reflected locally instead of showing a stale name.
    static func credentialState(
        forUserID userID: String,
        completion: @escaping (ASAuthorizationAppleIDProvider.CredentialState) -> Void
    ) {
        ASAuthorizationAppleIDProvider().getCredentialState(forUserID: userID) { state, _ in
            DispatchQueue.main.async { completion(state) }
        }
    }
}

/// Failure carrying a ready-to-show Arabic message.
struct AppleSignInFailure: Error {
    var message: String
}

extension AppleSignInService: ASAuthorizationControllerDelegate {
    nonisolated func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        let credential = authorization.credential
        Task { @MainActor in
            self.controller = nil
            if let identity = Self.identity(from: credential) {
                self.onResult?(.success(identity))
            } else {
                self.onResult?(.failure(AppleSignInFailure(
                    message: "وصلنا رد غير متوقع من Apple، فما سجّلنا دخول. أكمل كضيف، قائمتك ما تتأثر.")))
            }
        }
    }

    nonisolated func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithError error: Error
    ) {
        Task { @MainActor in
            self.controller = nil
            self.onResult?(.failure(AppleSignInFailure(
                message: Self.failureMessage(for: error))))
        }
    }
}

extension AppleSignInService: ASAuthorizationControllerPresentationContextProviding {
    nonisolated func presentationAnchor(
        for controller: ASAuthorizationController
    ) -> ASPresentationAnchor {
        // The delegate callbacks are delivered on the main queue
        // for ASAuthorizationController presentation; read the
        // key window synchronously there.
        if Thread.isMainThread {
            return Self.keyWindow() ?? ASPresentationAnchor()
        }
        return DispatchQueue.main.sync { Self.keyWindow() ?? ASPresentationAnchor() }
    }

    private nonisolated static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }
}
