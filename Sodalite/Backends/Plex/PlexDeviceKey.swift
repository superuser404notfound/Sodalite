import CryptoKit
import Foundation

/// Where the install's private key lives. The app's store is the keychain item
/// `KeychainKeys.plexDeviceKey`; tests hand in one of their own.
nonisolated protocol PlexDeviceKeyStore: Sendable {
    func loadKey() -> Data?
    func saveKey(_ data: Data)
}

nonisolated struct KeychainPlexDeviceKeyStore: PlexDeviceKeyStore {
    let keychain: KeychainServiceProtocol

    func loadKey() -> Data? {
        (try? keychain.loadData(for: KeychainKeys.plexDeviceKey)) ?? nil
    }

    func saveKey(_ data: Data) {
        try? keychain.save(data, for: KeychainKeys.plexDeviceKey)
    }
}

/// The public half as plex.tv wants it: an OKP key with the RFC 7638 thumbprint as `kid`.
nonisolated struct PlexJWK: Codable, Sendable, Equatable {
    let kty: String
    let crv: String
    let x: String
    let kid: String
    let alg: String
    let use: String
}

/// One Ed25519 key per install. plex.tv learns its public half with the sign-in code (or through
/// `auth/jwk`) and from then on hands out a Plex JWT for any device JWT it signs. The private key
/// never leaves the keychain item.
nonisolated struct PlexDeviceKey: Sendable {
    let privateKeyData: Data

    var privateKey: Curve25519.Signing.PrivateKey {
        // The data was produced by `rawRepresentation` or checked in `loadOrCreate`.
        try! Curve25519.Signing.PrivateKey(rawRepresentation: privateKeyData)
    }

    var publicKey: Curve25519.Signing.PublicKey { privateKey.publicKey }

    var jwk: PlexJWK {
        let x = PlexJWT.base64URL(publicKey.rawRepresentation)
        // RFC 7638: the required members in lexical order, no whitespace.
        let thumbprintInput = "{\"crv\":\"Ed25519\",\"kty\":\"OKP\",\"x\":\"\(x)\"}"
        let kid = PlexJWT.base64URL(Data(SHA256.hash(data: Data(thumbprintInput.utf8))))
        return PlexJWK(kty: "OKP", crv: "Ed25519", x: x, kid: kid, alg: "EdDSA", use: "sig")
    }

    /// The stored key, or a new one written to the store. An unreadable item is replaced: the old
    /// key is lost either way, and the next refresh then asks for a new sign-in.
    static func loadOrCreate(store: any PlexDeviceKeyStore) -> PlexDeviceKey {
        if let data = store.loadKey(), (try? Curve25519.Signing.PrivateKey(rawRepresentation: data)) != nil {
            return PlexDeviceKey(privateKeyData: data)
        }
        let data = Curve25519.Signing.PrivateKey().rawRepresentation
        store.saveKey(data)
        return PlexDeviceKey(privateKeyData: data)
    }
}
