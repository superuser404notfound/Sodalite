import Foundation

/// The one user setting Home reads: the libraries unticked under "Display on home screen"
/// (Jellyfin) or "Latest media" (Emby). A DTO of its own, so a shape it does not expect costs the
/// Home layout its hint and never a sign-in, which decodes the same user object.
nonisolated struct JellyfinUserConfigurationDTO: Decodable, Sendable {
    /// Nil when the answer carries no readable setting.
    let latestItemsExcludes: [String]?

    private enum CodingKeys: String, CodingKey {
        case configuration = "Configuration"
    }

    private enum ConfigurationKeys: String, CodingKey {
        case latestItemsExcludes = "LatestItemsExcludes"
    }

    init(latestItemsExcludes: [String]?) {
        self.latestItemsExcludes = latestItemsExcludes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let configuration = try? container.nestedContainer(keyedBy: ConfigurationKeys.self, forKey: .configuration)
        latestItemsExcludes = (try? configuration?.decodeIfPresent([String].self, forKey: .latestItemsExcludes)) ?? nil
    }
}
