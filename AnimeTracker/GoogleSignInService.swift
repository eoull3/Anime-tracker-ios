import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

// MARK: - Sign in with Google (Nexep 3.2)
//
// Practical alternative to Sign in with Apple, whose entitlement
// a free SideStore signing cannot provision. This is Google's
// documented installed-app OAuth 2.0 flow implemented natively
// (no external SDK):
//   * iOS OAuth client created by the user in Google Cloud
//     Console with bundle id com.ghazoul.animetracker; the
//     Client ID is entered in Settings (advanced) — no key is
//     embedded in the app and no client secret exists for iOS
//     clients.
//   * Authorization code + PKCE (S256) through
//     ASWebAuthenticationSession, so the app never sees the
//     user's Google password.
//   * Redirect uses the reversed Client ID scheme Google
//     assigns to iOS clients
//     (com.googleusercontent.apps.<id>:/oauth2redirect),
//     derived from the entered Client ID at runtime.
//   * Tokens are exchanged at oauth2.googleapis.com/token and
//     the profile (name/email/picture) is read from the OpenID
//     Connect userinfo endpoint. Scopes: openid email profile
//     only — no Gmail/Drive access.
// Honest scope: like Apple sign-in this is a local identity.
// There is no Nexep server and no cloud sync; tokens live in
// the Keychain on this device only.

/// Profile returned by Google's userinfo endpoint.
struct GoogleIdentity {
    var userID: String
    var name: String?
    var email: String?
    var pictureURLString: String?
}

/// Tokens returned by Google's token endpoint.
struct GoogleTokens {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?
}

enum GoogleSignInError: Error, LocalizedError {
    case missingClientId
    case invalidClientId
    case cancelled
    case stateMismatch
    case invalidCallback
    case server(message: String)
    case network
    case couldNotStart

    var errorDescription: String? {
        switch self {
        case .missingClientId:
            return "أدخل Google Client ID أولًا في الإعدادات ← متقدم، ثم اضغط تسجيل الدخول. خطوات إنشائه موجودة تحت الزر."
        case .invalidClientId:
            return "Client ID شكله غير صحيح. لازم يكون عميل OAuth من نوع iOS وينتهي بـ .apps.googleusercontent.com — انسخه كاملًا من Google Cloud Console."
        case .cancelled:
            return "أُلغي تسجيل الدخول بـ Google. تقدر تكمل كضيف، قائمتك ما تتأثر."
        case .stateMismatch:
            return "تعذّر التحقق من رد Google. حاول تسجيل الدخول مرة أخرى."
        case .invalidCallback:
            return "رجع Google برد غير مفهوم. تأكد أن عميل OAuth من نوع iOS وأن Bundle ID المسجل هو com.ghazoul.animetracker، ثم حاول مرة أخرى."
        case .server(let message):
            return "رفض Google تسجيل الدخول: \(message)"
        case .network:
            return "تعذّر الاتصال بـ Google. تحقق من الإنترنت وحاول مرة أخرى."
        case .couldNotStart:
            return "تعذّر فتح صفحة تسجيل دخول Google."
        }
    }
}

@MainActor
final class GoogleSignInService: NSObject {
    private var session: ASWebAuthenticationSession?

    /// Reversed Client ID scheme Google assigns to iOS clients,
    /// e.g. com.googleusercontent.apps.1234567890-abcdef.
    /// Returns nil when the entered value is not an iOS/web
    /// Google Client ID at all.
    static func reversedScheme(forClientId clientId: String) -> String? {
        let trimmed = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = ".apps.googleusercontent.com"
        guard trimmed.hasSuffix(suffix) else { return nil }
        let prefix = String(trimmed.dropLast(suffix.count))
        guard !prefix.isEmpty,
              prefix.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else {
            return nil
        }
        return "com.googleusercontent.apps.\(prefix)"
    }

    static func isValidClientId(_ clientId: String) -> Bool {
        reversedScheme(forClientId: clientId) != nil
    }

    /// Full sign-in: authorization code + PKCE, token exchange,
    /// then userinfo. Returns tokens for the Keychain and the
    /// profile to display.
    func signIn(clientId: String) async throws -> (tokens: GoogleTokens, identity: GoogleIdentity) {
        let clientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientId.isEmpty else { throw GoogleSignInError.missingClientId }
        guard let scheme = Self.reversedScheme(forClientId: clientId) else {
            throw GoogleSignInError.invalidClientId
        }
        let redirectURI = "\(scheme):/oauth2redirect"
        let verifier = Self.randomString(length: 64)
        let state = Self.randomString(length: 32)

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid email profile"),
            URLQueryItem(name: "code_challenge", value: Self.pkceChallenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state)
        ]
        guard let url = components.url else { throw GoogleSignInError.couldNotStart }

        let callback = try await authenticate(url: url, callbackScheme: scheme)
        let query = Self.queryItems(of: callback)
        if let error = query["error"], !error.isEmpty {
            throw GoogleSignInError.server(message: Self.friendlyError(error))
        }
        guard query["state"] == state else { throw GoogleSignInError.stateMismatch }
        guard let code = query["code"], !code.isEmpty else {
            throw GoogleSignInError.invalidCallback
        }

        let tokens = try await tokenRequest(fields: [
            ("code", code),
            ("client_id", clientId),
            ("redirect_uri", redirectURI),
            ("grant_type", "authorization_code"),
            ("code_verifier", verifier)
        ])
        let identity = try await fetchUserInfo(accessToken: tokens.accessToken)
        return (tokens, identity)
    }

    /// Refreshes an expired access token. Google may or may not
    /// return a new refresh token; the caller keeps the old one
    /// when the response has none.
    func refresh(clientId: String, refreshToken: String) async throws -> GoogleTokens {
        let clientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientId.isEmpty else { throw GoogleSignInError.missingClientId }
        guard Self.isValidClientId(clientId) else {
            throw GoogleSignInError.invalidClientId
        }
        return try await tokenRequest(fields: [
            ("client_id", clientId),
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken)
        ])
    }

    /// Re-reads the profile with a (possibly refreshed) token so
    /// name/picture changes on the Google account show up.
    func fetchUserInfo(accessToken: String) async throws -> GoogleIdentity {
        var request = URLRequest(
            url: URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw GoogleSignInError.network
        }
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(statusCode) else {
            if statusCode == 401 || statusCode == 403 {
                throw GoogleSignInError.server(
                    message: "انتهت جلسة Google أو أُلغيت الصلاحية. سجّل الدخول من جديد.")
            }
            throw GoogleSignInError.server(message: "رمز الخطأ \(statusCode) عند جلب ملفك من Google.")
        }
        guard let decoded = try? JSONDecoder().decode(GoogleUserInfoResponse.self, from: data),
              !decoded.sub.isEmpty else {
            throw GoogleSignInError.invalidCallback
        }
        func cleaned(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil
        }
        return GoogleIdentity(
            userID: decoded.sub,
            name: cleaned(decoded.name),
            email: cleaned(decoded.email),
            pictureURLString: cleaned(decoded.picture)
        )
    }

    /// Best-effort token revocation on sign-out. Failure is
    /// ignored: local sign-out must always succeed.
    func revoke(token: String) async {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody([("token", token)])
        _ = try? await URLSession.shared.data(for: request)
    }

    // MARK: - Token endpoint

    private func tokenRequest(fields: [(String, String)]) async throws -> GoogleTokens {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Self.formBody(fields)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw GoogleSignInError.network
        }
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(statusCode) else {
            let serverError = try? JSONDecoder().decode(GoogleOAuthErrorResponse.self, from: data)
            let detail = serverError?.errorDescription ?? serverError?.error
            if let detail, !detail.isEmpty {
                throw GoogleSignInError.server(message: Self.friendlyError(detail))
            }
            throw GoogleSignInError.server(
                message: "رمز الخطأ \(statusCode). تأكد من Client ID وأن عميل OAuth من نوع iOS بمعرّف حزمة com.ghazoul.animetracker.")
        }
        guard let decoded = try? JSONDecoder().decode(GoogleTokenResponse.self, from: data),
              !decoded.accessToken.isEmpty else {
            throw GoogleSignInError.invalidCallback
        }
        return GoogleTokens(
            accessToken: decoded.accessToken,
            refreshToken: decoded.refreshToken,
            expiresAt: decoded.expiresIn.map { Date().addingTimeInterval(TimeInterval($0)) }
        )
    }

    private static func friendlyError(_ raw: String) -> String {
        switch raw {
        case "access_denied":
            return "رفضت منح الصلاحية في صفحة Google."
        case "invalid_client":
            return "Client ID غير صحيح، أو عميل OAuth ليس من نوع iOS. أنشئ عميل iOS في Google Cloud Console بمعرّف حزمة com.ghazoul.animetracker وانسخ Client ID كاملًا."
        case "redirect_uri_mismatch":
            return "عدم تطابق إعادة التوجيه. غالبًا معرّف الحزمة المسجل في عميل iOS لا يطابق com.ghazoul.animetracker، أو Client ID لعميل من نوع آخر (Web/Android)."
        case "invalid_grant":
            return "انتهت الجلسة أو أُلغيت الصلاحية من حساب Google. سجّل الدخول من جديد."
        case "admin_policy_enforced":
            return "حساب Google Workspace هذا ممنوع إداريًا من منح الصلاحية. جرّب حساب Gmail شخصيًا."
        default:
            return raw
        }
    }

    // MARK: - Web authentication session

    private func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: callbackScheme
            ) { [weak self] callbackURL, error in
                self?.session = nil
                if let callbackURL {
                    continuation.resume(returning: callbackURL)
                    return
                }
                if let authError = error as? ASWebAuthenticationSessionError,
                   authError.code == .canceledLogin {
                    continuation.resume(throwing: GoogleSignInError.cancelled)
                    return
                }
                continuation.resume(throwing: GoogleSignInError.couldNotStart)
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() {
                self.session = nil
                continuation.resume(throwing: GoogleSignInError.couldNotStart)
            }
        }
    }

    // MARK: - Helpers

    /// Base64url(SHA-256(verifier)) without padding (S256).
    private static func pkceChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func randomString(length: Int) -> String {
        let characters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in
            characters[Int.random(in: 0..<characters.count, using: &generator)]
        })
    }

    private static func queryItems(of url: URL) -> [String: String] {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return [:]
        }
        var values: [String: String] = [:]
        for item in components.queryItems ?? [] {
            values[item.name] = item.value ?? ""
        }
        return values
    }

    private static func formBody(_ fields: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = fields.map { key, value in
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(encodedKey)=\(encodedValue)"
        }
        return Data(encoded.joined(separator: "&").utf8)
    }
}

extension GoogleSignInService: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(
        for session: ASWebAuthenticationSession
    ) -> ASPresentationAnchor {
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

private struct GoogleTokenResponse: Decodable {
    var accessToken: String
    var refreshToken: String?
    var expiresIn: Int?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }
}

private struct GoogleOAuthErrorResponse: Decodable {
    var error: String?
    var errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case error
        case errorDescription = "error_description"
    }
}

private struct GoogleUserInfoResponse: Decodable {
    var sub: String
    var name: String?
    var email: String?
    var picture: String?
}
