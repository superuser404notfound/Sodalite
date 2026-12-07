import CryptoKit
import Foundation

/// The device JWT this install signs for plex.tv, and the few claims it reads back out of the
/// Plex JWT plex.tv answers with. Plex's own signature is not checked here: the token only ever
/// goes back to plex.tv, which checks it, and the claims read are hints (account id, expiry).
nonisolated enum PlexJWT {
    /// What a device JWT says. plex.tv checks `iss` against the client identifier the key was
    /// registered under (measured: "Invalid issuer. Expected [...]") and wants a fresh `nonce` on a
    /// refresh (a reused or missing one answers 422 "Invalid nonce").
    struct Claims: Encodable, Sendable {
        let aud: String
        let iss: String
        let iat: Int
        let exp: Int
        let nonce: String?

        /// Five minutes, like plexapi.
        static let lifetime = 300

        init(clientIdentifier: String, now: Date, nonce: String? = nil) {
            aud = "plex.tv"
            iss = clientIdentifier
            iat = Int(now.timeIntervalSince1970)
            exp = iat + Self.lifetime
            self.nonce = nonce
        }
    }

    private struct Header: Encodable {
        let kid: String
        let alg = "EdDSA"
        let typ = "JWT"
    }

    static func sign(claims: Claims, key: PlexDeviceKey) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let input = base64URL(try encoder.encode(Header(kid: key.jwk.kid))) + "."
            + base64URL(try encoder.encode(claims))
        let signature = try key.privateKey.signature(for: Data(input.utf8))
        return input + "." + base64URL(signature)
    }

    /// What Sodalite reads from a Plex JWT. Measured on 2026-12-07: `user.id` is the plex.tv
    /// account id and `exp` is seven days after `iat`.
    struct TokenClaims: Sendable, Equatable {
        let accountID: String?
        let expiresAt: Date?
    }

    /// nil for anything that is not a JWT, such as a legacy 20-character token.
    static func claims(of token: String) -> TokenClaims? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let data = base64URLDecode(String(parts[1])),
              let payload = try? JSONDecoder().decode(Payload.self, from: data)
        else { return nil }
        return TokenClaims(
            accountID: payload.user?.id,
            expiresAt: payload.exp.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        )
    }

    private struct Payload: Decodable {
        let exp: Int?
        let user: User?

        struct User: Decodable {
            let id: String?
            enum CodingKeys: String, CodingKey { case id }
            init(from decoder: Decoder) throws {
                id = try decoder.container(keyedBy: CodingKeys.self).lenientString(forKey: .id)
            }
        }

        enum CodingKeys: String, CodingKey { case exp, user }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            exp = c.lenientInt(forKey: .exp)
            user = c.lenient(User.self, forKey: .user)
        }
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64URLDecode(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }
}
