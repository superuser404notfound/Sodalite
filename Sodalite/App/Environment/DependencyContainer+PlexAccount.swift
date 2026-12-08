import Foundation

extension DependencyContainer {
    /// A plex.tv client that signs with this install's device key, read from and written to the
    /// keychain item `KeychainKeys.plexDeviceKey` through the container's keychain service.
    func makePlexAccountClient() -> PlexAccountClient {
        PlexAccountClient(keyStore: KeychainPlexDeviceKeyStore(keychain: keychainService))
    }
}
