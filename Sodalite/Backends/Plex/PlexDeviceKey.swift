import CryptoKit
import Foundation

/// Where the install's private key lives. The app's store is the keychain item
/// `KeychainKeys.plexDeviceKey`; tests hand in one of their own.
nonisolated protocol PlexDeviceKeyStore: Sendable {
    /// nil only when no key is stored. A store that could not be read throws, because a key that
    /// is there but unread must never be replaced: plex.tv knows only the registered one.
    func loadKey() throws -> Data?
    func saveKey(_ data: Data) throws
}

nonisolated struct KeychainPlexDeviceKeyStore: PlexDeviceKeyStore {
    let keychain: KeychainServiceProtocol

    func loadKey() throws -> Data? {
        try keychain.loadData(for: KeychainKeys.plexDeviceKey)
    }

    func saveKey(_ data: Data) throws {
        try keychain.save(data, for: KeychainKeys.plexDeviceKey)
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
        // The initializer only takes data that makes a key.
        try! Curve25519.Signing.PrivateKey(rawRepresentation: privateKeyData)
    }

    var publicKey: Curve25519.Signing.PublicKey { privateKey.publicKey }

    /// nil for bytes that are not an Ed25519 private key.
    init?(privateKeyData: Data) {
        guard (try? Curve25519.Signing.PrivateKey(rawRepresentation: privateKeyData)) != nil else { return nil }
        self.privateKeyData = privateKeyData
    }

    var jwk: PlexJWK {
        let x = PlexJWT.base64URL(publicKey.rawRepresentation)
        // RFC 7638: the required members in lexical order, no whitespace.
        let thumbprintInput = "{\"crv\":\"Ed25519\",\"kty\":\"OKP\",\"x\":\"\(x)\"}"
        let kid = PlexJWT.base64URL(Data(SHA256.hash(data: Data(thumbprintInput.utf8))))
        return PlexJWK(kty: "OKP", crv: "Ed25519", x: x, kid: kid, alg: "EdDSA", use: "sig")
    }

    /// The stored key, or a new one written to the store when none is there. A failed read throws
    /// and never makes a new key, and so does a failed write: a key plex.tv learned but this
    /// install could not keep would end the account at the next refresh. Stored bytes that are not
    /// a key are replaced, since plex.tv cannot know a key that does not exist.
    static func loadOrCreate(store: any PlexDeviceKeyStore) throws -> PlexDeviceKey {
        if let data = try store.loadKey(), let key = PlexDeviceKey(privateKeyData: data) {
            return key
        }
        let data = Curve25519.Signing.PrivateKey().rawRepresentation
        try store.saveKey(data)
        return PlexDeviceKey(privateKeyData: data)!
    }
}
