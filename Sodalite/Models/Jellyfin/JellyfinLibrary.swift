import Foundation

/// One page of items and the total the server counts, as the screens read it. The backend decodes
/// `JellyfinItemsResponseDTO` and maps it into this.
nonisolated struct JellyfinItemsResponse: Sendable {
    let items: [MediaItem]
    let totalRecordCount: Int

    init(items: [MediaItem], totalRecordCount: Int) {
        self.items = items
        self.totalRecordCount = totalRecordCount
    }
}

/// Says out loud when the lenient decode above threw elements away.
///
/// The leniency exists so one malformed item cannot strand a whole grid, and it works, which is
/// exactly why it is invisible: a response whose every element is malformed decodes to an empty
/// array and renders as "nothing here" (Sodalite#88). The count is the discriminator between a
/// library that is empty and a library the client could not read.
nonisolated enum JellyfinDecodeReport {
    static func droppedElements(_ dropped: Int, of total: Int) {
        guard dropped > 0 else { return }
        LogTap.shared.note("[jellyfin] response dropped \(dropped) of \(total) items that failed to decode")
    }
}
