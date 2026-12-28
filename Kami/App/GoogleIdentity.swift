import AuthenticationServices
import CryptoKit
import UIKit

/// Asks Google who the person is. Used only to register, and later to prove, the account that may set a
/// new profile password. Nothing but the account's number is kept.
@MainActor
final class GoogleIdentity: NSObject, ASWebAuthenticationPresentationContextProviding {
    enum Trouble: LocalizedError {
        case failed
        var errorDescription: String? { "Googleで確認できませんでした。もう一度試してください。" }
    }

    /// Public, not a secret: names this app to Google. Empty until the app is registered there.
    static var clientID: String? {
        let id = Bundle.main.object(forInfoDictionaryKey: "GoogleClientID") as? String ?? ""
        return id.hasSuffix(".apps.googleusercontent.com") ? id : nil
    }

    private var session: ASWebAuthenticationSession?

    /// nil: the person closed the window.
    func subject() async throws -> String? {
        guard let client = Self.clientID else { throw Trouble.failed }
        let scheme = client.split(separator: ".").reversed().joined(separator: ".")
        let back = scheme + ":/oauth2redirect"
        let proof = Self.text(PasswordHash.random(32)), state = Self.text(PasswordHash.random(16)), nonce = Self.text(PasswordHash.random(16))
        var ask = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        ask.queryItems = [
            .init(name: "client_id", value: client), .init(name: "redirect_uri", value: back), .init(name: "response_type", value: "code"),
            .init(name: "scope", value: "openid"), .init(name: "state", value: state), .init(name: "nonce", value: nonce),
            .init(name: "prompt", value: "select_account"), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: Self.text(Data(SHA256.hash(data: Data(proof.utf8))))),
        ]
        let answer: URL? = try await withCheckedThrowingContinuation { done in
            let session = ASWebAuthenticationSession(url: ask.url!, callbackURLScheme: scheme) { url, error in
                if let url { return done.resume(returning: url) }
                if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { return done.resume(returning: nil) }
                done.resume(throwing: Trouble.failed)
            }
            // Without the logins of Safari: whoever holds the phone must really sign in.
            session.prefersEphemeralWebBrowserSession = true
            session.presentationContextProvider = self
            self.session = session
            if !session.start() { done.resume(throwing: Trouble.failed) }
        }
        guard let answer else { return nil }
        let items = URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == state, let code = items.first(where: { $0.name == "code" })?.value else { throw Trouble.failed }

        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let form = ["client_id": client, "code": code, "code_verifier": proof, "grant_type": "authorization_code", "redirect_uri": back]
        request.httpBody = Data(form.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&").utf8)
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let token = reply["id_token"] as? String,
              let subject = Self.subject(in: token, client: client, nonce: nonce) else { throw Trouble.failed }
        return subject
    }

    /// The token comes straight from Google over TLS, so its signature needs no second check.
    static func subject(in token: String, client: String, nonce: String, now: Date = Date()) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var body = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        body += String(repeating: "=", count: (4 - body.count % 4) % 4)
        guard let data = Data(base64Encoded: body), let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              ["https://accounts.google.com", "accounts.google.com"].contains(claims["iss"] as? String ?? ""),
              claims["aud"] as? String == client, claims["nonce"] as? String == nonce,
              let end = claims["exp"] as? Double, end > now.timeIntervalSince1970,
              let subject = claims["sub"] as? String, !subject.isEmpty else { return nil }
        return subject
    }

    private static func text(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first(where: \.isKeyWindow) }.first ?? ASPresentationAnchor()
    }
}
