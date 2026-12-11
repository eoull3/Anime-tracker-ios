import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

/// Tokens returned by Trakt's OAuth token endpoint (Nexep 2.9).
struct TraktTokens {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?
}

/// Tokens returned by MyAnimeList's OAuth token endpoint.
struct MALTokens {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?
}

enum OAuthError: Error, Equatable, LocalizedError {
    case cancelled
    case invalidClientId(service: String)
    case invalidCallback(service: String)
    case stateMismatch
    case server(service: String, message: String)
    case network(service: String)
    case couldNotStart(service: String)

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return "أُلغي تسجيل الدخول."
        case .invalidClientId(let service):
            return "أدخل Client ID الخاص بـ \(service) أولًا."
        case .invalidCallback(let service):
            return "رجع \(service) برد غير مفهوم. تأكد من Redirect URL في تطبيقك ثم حاول مرة أخرى."
        case .stateMismatch:
            return "تعذّر التحقق من رد تسجيل الدخول. حاول مرة أخرى."
        case .server(let service, let message):
            return "رفض \(service) تسجيل الدخول: \(message)"
        case .network(let service):
            return "تعذّر الاتصال بـ \(service). تحقق من الإنترنت وحاول مرة أخرى."
        case .couldNotStart(let service):
            return "تعذّر فتح صفحة تسجيل دخول \(service)."
        }
    }
}

/// In-app OAuth login for MyAnimeList (authorization code + plain
/// PKCE, no client secret, app type "Other") and AniList (implicit
/// grant). Both return through the app's `anitr://` URL scheme via
/// ASWebAuthenticationSession, so the user never pastes a token and
/// the app never sees their password. Tokens are handed back to the
/// caller (Store) to keep in the Keychain; nothing is logged here.
@MainActor
final class OAuthService: NSObject {
    static let malRedirectURI = "anitr://oauth/mal"
    static let anilistRedirectURI = "anitr://oauth/anilist"
    static let traktRedirectURI = "anitr://oauth/trakt"

    private var session: ASWebAuthenticationSession?
    private let presentationProvider = OAuthPresentationProvider()

    // MARK: - MyAnimeList

    func loginMyAnimeList(clientId: String) async throws -> MALTokens {
        let clientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientId.isEmpty else {
            throw OAuthError.invalidClientId(service: "MyAnimeList")
        }
        // MAL only supports the plain PKCE method, so the challenge
        // is the verifier itself.
        let verifier = Self.randomString(length: 64)
        let state = Self.randomString(length: 32)

        var components = URLComponents(string: "https://myanimelist.net/v1/oauth2/authorize")!
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "redirect_uri", value: Self.malRedirectURI),
            URLQueryItem(name: "code_challenge", value: verifier),
            URLQueryItem(name: "code_challenge_method", value: "plain")
        ]
        guard let url = components.url else {
            throw OAuthError.couldNotStart(service: "MyAnimeList")
        }

        let callback = try await authenticate(url: url, callbackScheme: "anitr", service: "MyAnimeList")
        let query = Self.queryItems(of: callback)
        if let error = query["error"], !error.isEmpty {
            throw OAuthError.server(service: "MyAnimeList", message: Self.friendlyMALError(error))
        }
        guard query["state"] == state else {
            throw OAuthError.stateMismatch
        }
        guard let code = query["code"], !code.isEmpty else {
            throw OAuthError.invalidCallback(service: "MyAnimeList")
        }

        return try await malTokenRequest(fields: [
            ("client_id", clientId),
            ("grant_type", "authorization_code"),
            ("code", code),
            ("code_verifier", verifier),
            ("redirect_uri", Self.malRedirectURI)
        ])
    }

    func refreshMyAnimeList(clientId: String, refreshToken: String) async throws -> MALTokens {
        let clientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientId.isEmpty else {
            throw OAuthError.invalidClientId(service: "MyAnimeList")
        }
        return try await malTokenRequest(fields: [
            ("client_id", clientId),
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken)
        ])
    }

    private func malTokenRequest(fields: [(String, String)]) async throws -> MALTokens {
        let url = URL(string: "https://myanimelist.net/v1/oauth2/token")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Self.formBody(fields)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw OAuthError.network(service: "MyAnimeList")
        }
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(statusCode) else {
            let serverError = (try? JSONDecoder().decode(MALOAuthErrorResponse.self, from: data))
            let detail = serverError?.message ?? serverError?.hint ?? serverError?.error
            if let detail, !detail.isEmpty {
                throw OAuthError.server(service: "MyAnimeList", message: Self.friendlyMALError(detail))
            }
            throw OAuthError.server(
                service: "MyAnimeList",
                message: "رمز الخطأ \(statusCode). تأكد من Client ID وأن نوع التطبيق Other وRedirect URL هو \(Self.malRedirectURI)."
            )
        }
        do {
            let decoded = try JSONDecoder().decode(MALTokenResponse.self, from: data)
            guard !decoded.accessToken.isEmpty else {
                throw OAuthError.invalidCallback(service: "MyAnimeList")
            }
            return MALTokens(
                accessToken: decoded.accessToken,
                refreshToken: decoded.refreshToken,
                expiresAt: decoded.expiresIn.map { Date().addingTimeInterval(TimeInterval($0)) }
            )
        } catch let error as OAuthError {
            throw error
        } catch {
            throw OAuthError.invalidCallback(service: "MyAnimeList")
        }
    }

    private static func friendlyMALError(_ raw: String) -> String {
        switch raw {
        case "invalid_client":
            return "Client ID غير صحيح، أو نوع التطبيق ليس Other."
        case "invalid_grant":
            return "انتهت الجلسة أو رُفض الكود. سجّل الدخول من جديد."
        case "access_denied":
            return "رفضت منح الصلاحية."
        default:
            return raw
        }
    }

    // MARK: - AniList

    /// Implicit grant: AniList redirects to the registered redirect
    /// URL (anitr://oauth/anilist) with the access token in the URL
    /// fragment.
    func loginAniList(clientId: String) async throws -> String {
        let clientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientId.isEmpty else {
            throw OAuthError.invalidClientId(service: "AniList")
        }
        var components = URLComponents(string: "https://anilist.co/api/v2/oauth/authorize")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "response_type", value: "token")
        ]
        guard let url = components.url else {
            throw OAuthError.couldNotStart(service: "AniList")
        }

        let callback = try await authenticate(url: url, callbackScheme: "anitr", service: "AniList")
        // The token arrives in the fragment; query items are checked
        // too in case AniList ever changes that.
        var values = Self.queryItems(of: callback)
        for (key, value) in Self.fragmentItems(of: callback) {
            values[key] = value
        }
        if let error = values["error"], !error.isEmpty {
            let message = error == "invalid_client"
                ? "Client ID غير صحيح، أو Redirect URL المسجل ليس \(Self.anilistRedirectURI)."
                : error
            throw OAuthError.server(service: "AniList", message: message)
        }
        guard let token = values["access_token"], !token.isEmpty else {
            throw OAuthError.invalidCallback(service: "AniList")
        }
        return token
    }


    // MARK: - Trakt (Nexep 2.9)

    /// Authorization code + PKCE (S256), no client secret, per
    /// Trakt's current developer docs (developer.trakt.tv/docs/
    /// pkce): the secret is deprecated for user sign-in and must
    /// never ship in a mobile app. Trakt recommends https
    /// Universal Links over custom schemes; Nexep has no domain,
    /// so it uses `anitr://oauth/trakt` (register exactly this
    /// redirect URI in the user's Trakt API app) — PKCE still
    /// protects the code if another app intercepts the scheme.
    func loginTrakt(clientId: String) async throws -> TraktTokens {
        let clientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientId.isEmpty else {
            throw OAuthError.invalidClientId(service: "Trakt")
        }
        let verifier = Self.randomString(length: 64)
        let state = Self.randomString(length: 32)
        var components = URLComponents(string: "https://auth.trakt.tv/oauth/authorize")!
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: Self.traktRedirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: Self.pkceChallenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        guard let url = components.url else {
            throw OAuthError.couldNotStart(service: "Trakt")
        }
        let callback = try await authenticate(url: url, callbackScheme: "anitr", service: "Trakt")
        let query = Self.queryItems(of: callback)
        if let error = query["error"], !error.isEmpty {
            throw OAuthError.server(service: "Trakt", message: error)
        }
        guard query["state"] == state else {
            throw OAuthError.stateMismatch
        }
        guard let code = query["code"], !code.isEmpty else {
            throw OAuthError.invalidCallback(service: "Trakt")
        }
        return try await traktTokenRequest(body: [
            "code": code,
            "client_id": clientId,
            "redirect_uri": Self.traktRedirectURI,
            "grant_type": "authorization_code",
            "code_verifier": verifier
        ])
    }

    /// Refresh tokens are single-use: the response carries a new
    /// pair and the old refresh token is invalidated immediately.
    func refreshTrakt(clientId: String, refreshToken: String) async throws -> TraktTokens {
        let clientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientId.isEmpty else {
            throw OAuthError.invalidClientId(service: "Trakt")
        }
        return try await traktTokenRequest(body: [
            "refresh_token": refreshToken,
            "client_id": clientId,
            "redirect_uri": Self.traktRedirectURI,
            "grant_type": "refresh_token"
        ])
    }

    private func traktTokenRequest(body: [String: String]) async throws -> TraktTokens {
        let url = URL(string: "https://auth.trakt.tv/oauth/token")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw OAuthError.network(service: "Trakt")
        }
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(statusCode) else {
            let serverError = try? JSONDecoder().decode(
                TraktOAuthErrorResponse.self, from: data)
            let detail = serverError?.errorDescription ?? serverError?.error
            throw OAuthError.server(
                service: "Trakt",
                message: detail ?? "رمز الخطأ \(statusCode). تأكد من Client ID وأن Redirect URI المسجل هو \(Self.traktRedirectURI).")
        }
        guard let decoded = try? JSONDecoder().decode(TraktTokenResponse.self, from: data),
              !decoded.accessToken.isEmpty else {
            throw OAuthError.invalidCallback(service: "Trakt")
        }
        return TraktTokens(
            accessToken: decoded.accessToken,
            refreshToken: decoded.refreshToken,
            expiresAt: decoded.expiresIn.map {
                Date().addingTimeInterval(TimeInterval($0))
            })
    }

    /// Base64url(SHA-256(verifier)) without padding (S256).
    private static func pkceChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - Web authentication session

    private func authenticate(url: URL, callbackScheme: String, service: String) async throws -> URL {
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
                    continuation.resume(throwing: OAuthError.cancelled)
                    return
                }
                continuation.resume(throwing: OAuthError.couldNotStart(service: service))
            }
            session.presentationContextProvider = presentationProvider
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() {
                self.session = nil
                continuation.resume(throwing: OAuthError.couldNotStart(service: service))
            }
        }
    }

    // MARK: - Helpers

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

    private static func fragmentItems(of url: URL) -> [String: String] {
        guard let fragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.fragment,
              !fragment.isEmpty else {
            return [:]
        }
        var values: [String: String] = [:]
        for pair in fragment.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard let key = parts.first else { continue }
            let rawValue = parts.count > 1 ? String(parts[1]) : ""
            values[String(key)] = rawValue.removingPercentEncoding ?? rawValue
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

/// Separate non-isolated provider so the @MainActor OAuthService
/// does not have to satisfy the presentation-context requirement
/// itself. The system calls this on the main thread.
private final class OAuthPresentationProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if let keyWindow = scene.windows.first(where: { $0.isKeyWindow }) {
                return keyWindow
            }
        }
        if let window = scenes.first?.windows.first {
            return window
        }
        return ASPresentationAnchor()
    }
}

private struct MALTokenResponse: Decodable {
    var accessToken: String
    var refreshToken: String?
    var expiresIn: Int?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }
}

private struct MALOAuthErrorResponse: Decodable {
    var error: String?
    var message: String?
    var hint: String?
}

private struct TraktTokenResponse: Decodable {
    var accessToken: String
    var refreshToken: String?
    var expiresIn: Int?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }
}

private struct TraktOAuthErrorResponse: Decodable {
    var error: String?
    var errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case error
        case errorDescription = "error_description"
    }
}
