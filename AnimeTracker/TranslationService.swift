import Foundation
import SwiftUI

// MARK: - Arabic translation (Nexep 3.2)
//
// Uses the free MyMemory translation API (no key, no account):
// GET https://api.mymemory.translated.net/get?q=...&langpair=en|ar
// Documented anonymous limit: 5,000 characters/day per IP and
// 500 bytes per request, so long text is split into chunks and
// every translation is cached on device (30 days) to save quota.
// Only the text the user explicitly taps "ترجم" on is sent —
// no personal data, no identifiers. Apple's on-device
// Translation framework needs iOS 17.4+ and a downloaded
// language pack, so it is not used on the iOS 16 baseline.

enum TranslationError: LocalizedError {
    case quotaFinished
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .quotaFinished:
            return "انتهت حصة الترجمة المجانية اليوم (٥٠٠٠ حرف). جرّب بكرة، أو اقرأ النص الأصلي."
        case .failed(let message):
            return message
        }
    }
}

struct TranslationService {
    static let shared = TranslationService()

    /// True when the text is already mostly Arabic.
    static func looksArabic(_ text: String) -> Bool {
        var arabic = 0
        var letters = 0
        for scalar in text.unicodeScalars {
            if CharacterSet.letters.contains(scalar) {
                letters += 1
                if (0x0600...0x06FF).contains(scalar.value) {
                    arabic += 1
                }
            }
        }
        guard letters > 0 else { return false }
        return Double(arabic) / Double(letters) > 0.5
    }

    /// Translates English (or other Latin-script) text to Arabic.
    /// Returns the original unchanged when it is already Arabic.
    func translateToArabic(_ text: String) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return text }
        if Self.looksArabic(trimmed) { return trimmed }

        let cacheKey = "translate:ar:" + Self.stableHash(trimmed)
        if let cached = await MetadataCache.shared.data(forKey: cacheKey),
           !cached.isEmpty,
           let value = String(data: cached, encoding: .utf8) {
            return value
        }

        var parts: [String] = []
        for chunk in Self.chunks(of: trimmed, maxBytes: 450) {
            parts.append(try await translateChunk(chunk))
        }
        let joined = parts.joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else {
            throw TranslationError.failed("تعذّرت الترجمة الحين. حاول مرة أخرى.")
        }
        await MetadataCache.shared.store(
            Data(joined.utf8), forKey: cacheKey,
            ttl: 30 * 24 * 60 * 60)
        return joined
    }

    private struct MyMemoryResponse: Decodable {
        struct ResponseData: Decodable {
            var translatedText: String?
        }
        var responseData: ResponseData?
        var responseStatus: Int?
        var quotaFinished: Bool?
    }

    private func translateChunk(_ chunk: String) async throws -> String {
        var components = URLComponents(
            string: "https://api.mymemory.translated.net/get")!
        components.queryItems = [
            URLQueryItem(name: "q", value: chunk),
            URLQueryItem(name: "langpair", value: "en|ar")
        ]
        guard let url = components.url else {
            throw TranslationError.failed("تعذّرت الترجمة الحين.")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Nexep iOS", forHTTPHeaderField: "User-Agent")
        let data: Data
        do {
            let (body, response) = try await URLSession.shared.data(for: request)
            data = body
            if let http = response as? HTTPURLResponse,
               http.statusCode == 429 || http.statusCode == 403 {
                throw TranslationError.quotaFinished
            }
        } catch let error as TranslationError {
            throw error
        } catch {
            throw TranslationError.failed(
                "تعذّرت الترجمة: تحقق من اتصالك وحاول مرة أخرى.")
        }
        guard let decoded = try? JSONDecoder().decode(
            MyMemoryResponse.self, from: data) else {
            throw TranslationError.failed("تعذّرت الترجمة الحين. حاول مرة أخرى.")
        }
        if decoded.quotaFinished == true {
            throw TranslationError.quotaFinished
        }
        let translated = (decoded.responseData?.translatedText ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // MyMemory can return HTTP 200 with an error string in
        // translatedText when the daily quota is exhausted.
        if translated.uppercased().contains("QUERY LENGTH LIMIT")
            || translated.uppercased().contains("YOU USED ALL AVAILABLE FREE TRANSLATIONS") {
            throw TranslationError.quotaFinished
        }
        guard decoded.responseStatus == nil || decoded.responseStatus == 200,
              !translated.isEmpty else {
            throw TranslationError.failed("تعذّرت الترجمة الحين. حاول مرة أخرى.")
        }
        return translated
    }

    /// Splits on sentence/word boundaries under the byte limit.
    static func chunks(of text: String, maxBytes: Int) -> [String] {
        if text.utf8.count <= maxBytes { return [text] }
        var result: [String] = []
        var current = ""
        for word in text.split(separator: " ", omittingEmptySubsequences: true) {
            let candidate = current.isEmpty ? String(word) : current + " " + word
            if candidate.utf8.count > maxBytes, !current.isEmpty {
                result.append(current)
                current = String(word)
            } else {
                current = candidate
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private static func stableHash(_ text: String) -> String {
        // FNV-1a; cache key only, not security.
        var hash: UInt64 = 1469598103934665603
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return String(hash, radix: 16) + ":" + String(text.count)
    }
}

// MARK: - Reusable translate button + text

/// Shows original text with a «ترجم» button; after translation
/// shows Arabic with a toggle back to the original. Used for
/// news titles/summaries and Trakt comments.
struct TranslatableText: View {
    let original: String
    var font: Font = .subheadline
    var lineLimit: Int? = nil

    @State private var translated: String?
    @State private var showingTranslation = false
    @State private var loading = false
    @State private var errorMessage: String?

    private var alreadyArabic: Bool {
        TranslationService.looksArabic(original)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showingTranslation, let translated {
                Text(translated)
                    .font(font)
                    .lineLimit(lineLimit)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(original)
                    .font(font)
                    .lineLimit(lineLimit)
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(\.layoutDirection, .leftToRight)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !alreadyArabic {
                HStack(spacing: 10) {
                    Button {
                        Task { await toggle() }
                    } label: {
                        if loading {
                            HStack(spacing: 6) {
                                ProgressView()
                                Text("يترجم…")
                            }
                            .font(.caption.bold())
                        } else {
                            Label(
                                showingTranslation ? "النص الأصلي" : "ترجم للعربية",
                                systemImage: "character.bubble")
                                .font(.caption.bold())
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(Color.accentColor)
                    .disabled(loading)
                    if showingTranslation {
                        Text("ترجمة آلية")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func toggle() async {
        errorMessage = nil
        if showingTranslation {
            showingTranslation = false
            return
        }
        if translated != nil {
            showingTranslation = true
            return
        }
        loading = true
        do {
            translated = try await TranslationService.shared
                .translateToArabic(original)
            showingTranslation = true
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "تعذّرت الترجمة الحين."
        }
        loading = false
    }
}
