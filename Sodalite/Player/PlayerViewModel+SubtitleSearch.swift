import Foundation

/// What identifies an external subtitle stream across a renumbering: Jellyfin keeps no file name on
/// the stream, and the index shifts when a file is added or removed in front of it (audit PUI-202).
struct ExternalSubtitleSignature: Hashable, Sendable {
    let language: String?
    let codec: String?
    let title: String?
    let displayTitle: String?

    init(_ stream: MediaTrack) {
        language = stream.language?.lowercased()
        codec = stream.codec?.lowercased()
        title = stream.title
        displayTitle = stream.displayTitle
    }

    static func externals(in streams: [MediaTrack]) -> [ExternalSubtitleSignature] {
        streams.filter { $0.isExternal == true }.map(ExternalSubtitleSignature.init)
    }

    /// The external stream that is new in `after`: the first one whose signature occurs more often
    /// than in `before`. Works whichever way Jellyfin orders the externals.
    static func newlyAttached(before: [ExternalSubtitleSignature], after: [MediaTrack]) -> MediaTrack? {
        var remaining = before.reduce(into: [ExternalSubtitleSignature: Int]()) { $0[$1, default: 0] += 1 }
        for stream in after where stream.isExternal == true {
            let signature = ExternalSubtitleSignature(stream)
            if let left = remaining[signature], left > 0 {
                remaining[signature] = left - 1
            } else {
                return stream
            }
        }
        return nil
    }
}

/// Feature #4: in-player subtitle search/download via Jellyfin RemoteSearch
/// (server needs OpenSubtitles plugin); downloads attach server-side as
/// external streams, applied live through the sidecar subtitle path.
@MainActor
extension PlayerViewModel {

    /// ISO 639-2/T codes (`Locale` output) mapped to /B codes (curated list +
    /// Jellyfin) for the languages where the two variants differ.
    static let alpha3TtoB: [String: String] = [
        "deu": "ger", "fra": "fre", "ces": "cze", "nld": "dut",
        "ell": "gre", "ron": "rum", "zho": "chi"
    ]

    var subtitleSearchLanguageOptions: [PlaybackPreferences.LanguageChoice] {
        Self.subtitleSearchLanguageChoices
    }

    /// Jellyfin turns `chi` into `zh`, and the OpenSubtitles plugin always reads `zh` as zh-CN, so
    /// Traditional Chinese needs its own entry. `zh-tw` is in the server's culture table since
    /// 10.10 and reaches the plugin as is. `chi` stays the Simplified one, it is the path that
    /// already worked. Search only: the settings list matches the 3-letter codes on tracks.
    static let traditionalChineseSearchCode = "zh-tw"

    /// Settings language list minus the "Auto" (nil) entry, with Chinese split in two.
    static let subtitleSearchLanguageChoices: [PlaybackPreferences.LanguageChoice] =
        PlaybackPreferences.subtitleLanguageChoices.flatMap { choice -> [PlaybackPreferences.LanguageChoice] in
            guard let code = choice.code else { return [] }
            guard code == "chi" else { return [choice] }
            return [
                PlaybackPreferences.LanguageChoice(code: "chi", short: "ZH-CN", titleKey: choice.titleKey),
                PlaybackPreferences.LanguageChoice(
                    code: traditionalChineseSearchCode, short: "ZH-TW", titleKey: choice.titleKey
                ),
            ]
        }

    /// Preferred subtitle language, else device language, else English. Chinese on a device set to
    /// Traditional Chinese (script Hant, or Taiwan, Hong Kong, Macao) starts on the Traditional entry.
    static func subtitleSearchSeed(preferred: String?, locale: Locale) -> String {
        let deviceCode = locale.language.languageCode?.identifier(.alpha3)
            .map { alpha3TtoB[$0] ?? $0 }
        let seed = preferred ?? deviceCode ?? "eng"
        guard seed == "chi", deviceCode == "chi" else { return seed }
        // A named script wins: zh-Hans-HK is Simplified in Hong Kong. The region only decides
        // when the locale names no script.
        let isTraditional: Bool
        if let script = locale.language.script?.identifier {
            isTraditional = script == "Hant"
        } else {
            isTraditional = ["TW", "HK", "MO"].contains(locale.region?.identifier ?? "")
        }
        return isTraditional ? traditionalChineseSearchCode : seed
    }

    /// Opens the overlay and runs the first search.
    func presentSubtitleSearch() {
        subtitleSearchLanguage = Self.subtitleSearchSeed(
            preferred: preferences.preferredSubtitleLanguage, locale: Locale.current
        )
        subtitleSearchFocus = .language(subtitleSearchCurrentLanguageIndex)
        subtitleSearchVisible = true
        Task { [weak self] in await self?.searchSubtitles() }
    }

    func dismissSubtitleSearch() {
        subtitleSearchGeneration += 1
        subtitleSearchVisible = false
        subtitleSearchState = .idle
    }

    func setSubtitleSearchLanguage(_ code: String) {
        guard code != subtitleSearchLanguage else { return }
        subtitleSearchLanguage = code
        Task { [weak self] in await self?.searchSubtitles() }
    }

    func searchSubtitles() async {
        subtitleSearchState = .loading
        subtitleSearchGeneration += 1
        let generation = subtitleSearchGeneration
        let itemID = item.id
        let language = subtitleSearchLanguage
        let versionID = mediaSourceID
        do {
            let raw = try await searchRemoteSubtitlesWithRetry(language: language, itemID: itemID, versionID: versionID)
            // Drop a late result of an older search (another language, the same one asked twice) or of
            // an item the player has left.
            guard generation == subtitleSearchGeneration, item.id == itemID else { return }
            // Hash matches are timed against this exact file; surface first, then popularity.
            let results = raw.sorted { lhs, rhs in
                if lhs.isHashMatch != rhs.isHashMatch {
                    return lhs.isHashMatch
                }
                return (lhs.downloads ?? 0) > (rhs.downloads ?? 0)
            }
            let hashMatchCount = results.filter { $0.isHashMatch }.count
            LogTap.shared.note("[SubSearch] lang=\(subtitleSearchLanguage) results=\(results.count) hashMatch=\(hashMatchCount)")
            if results.isEmpty {
                subtitleSearchState = .empty
                subtitleSearchFocus = .language(subtitleSearchCurrentLanguageIndex)
            } else {
                subtitleSearchState = .results(results)
                subtitleSearchFocus = .result(0)
            }
        } catch {
            guard generation == subtitleSearchGeneration, item.id == itemID else { return }
            subtitleSearchState = .error(
                String(localized: "player.subtitle.search.error",
                       defaultValue: "Subtitle search failed. The server may not have a subtitle provider installed.")
            )
            subtitleSearchFocus = .language(subtitleSearchCurrentLanguageIndex)
        }
    }

    /// RemoteSearch with one retry: the OpenSubtitles provider cold-starts and
    /// times out on a session's first query, so a retry avoids a false "no
    /// provider installed" message.
    private func searchRemoteSubtitlesWithRetry(language: String, itemID: String, versionID: String) async throws -> [RemoteSubtitleCandidate] {
        do {
            return try await playbackService.searchRemoteSubtitles(itemID: itemID, versionID: versionID, language: language)
        } catch {
            LogTap.shared.note("[SubSearch] first attempt failed (\(error)); retrying once")
            try await Task.sleep(for: .milliseconds(400))
            return try await playbackService.searchRemoteSubtitles(itemID: itemID, versionID: versionID, language: language)
        }
    }

    /// Downloads `info` server-side, finds the newly attached external stream,
    /// applies it live, and dismisses. If the server hasn't attached it by the
    /// time polling stops (slow CDN), parks in `.downloadTimedOut` ("Try again").
    func downloadAndApplySubtitle(_ info: RemoteSubtitleCandidate) async {
        subtitleSearchState = .downloading(id: info.id)
        // External subs are never deduped; their signatures (not their indices, which shift when the
        // server renumbers) are the "before" snapshot for spotting the newly attached one.
        let before = ExternalSubtitleSignature.externals(in: subtitleStreams)
        let itemID = item.id
        let sourceID = mediaSourceID
        let downloaded: MediaTrack?
        do {
            downloaded = try await playbackService.downloadRemoteSubtitle(itemID: itemID, versionID: sourceID, candidate: info)
        } catch {
            guard item.id == itemID else { return }
            // Download request itself failed (real error, not slow-CDN pending).
            subtitleSearchState = .error(
                String(localized: "player.subtitle.search.downloadFailed",
                       defaultValue: "Could not download this subtitle. Please try another one.")
            )
            subtitleSearchFocus = .language(subtitleSearchCurrentLanguageIndex)
            return
        }
        if let downloaded, playbackService.subtitleDownloadNeedsNewSession {
            // The backend named the new track, and the running session's plan does not list it. No poll:
            // a reopen through the track-change path reads it from a fresh plan, and the carry selects
            // the track by its own id once that session loaded. It is not a lost-session recovery, so
            // the recovery caps stay untouched.
            guard item.id == itemID else { return }
            pendingSessionCarry = SessionCarry(
                subtitleStreamIndex: downloaded.index, secondarySubtitleStreamIndex: activeSecondarySubtitleIndex,
                speedIndex: activeSpeedIndex)
            dismissSubtitleSearch()
            reopenServerSession(log: "[SubSearch] reopen for the downloaded subtitle", quality: nil,
                                audioStreamIndex: playingJellyfinAudioStreamIndex)
            return
        }
        await applyNewlyAttachedSubtitle(info: info, before: before, itemID: itemID, sourceID: sourceID)
    }

    /// Re-checks a timed-out download without re-issuing it. Backs "Try again".
    func retryTimedOutDownload() async {
        guard case .downloadTimedOut(let info, let before, _) = subtitleSearchState else { return }
        subtitleSearchState = .downloading(id: info.id)
        await applyNewlyAttachedSubtitle(info: info, before: before, itemID: item.id, sourceID: mediaSourceID)
    }

    /// Polls PlaybackInfo (5 attempts) for an external subtitle not in `before`.
    /// On success applies + dismisses; on timeout parks in `.downloadTimedOut`.
    /// Per-attempt errors swallowed so a slow-CDN hiccup reads as pending.
    /// `itemID` / `sourceID` are the session the download was started for: the poll outlives an
    /// auto-advance, and reading them live would apply this item's new stream index to the next one.
    private func applyNewlyAttachedSubtitle(
        info: RemoteSubtitleCandidate, before: [ExternalSubtitleSignature], itemID: String, sourceID: String
    ) async {
        var newStream: MediaTrack?
        for attempt in 0..<5 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(600)) }
            guard item.id == itemID else { return }
            let offer = try? await playbackService.offer(PlaybackRequest(
                itemID: itemID, userID: userID, capabilities: nil, purpose: .stream
            ))
            guard item.id == itemID else { return }
            guard let offer else { continue }
            guard let source = offer.sources.first(where: { $0.id == sourceID })
                ?? offer.sources.first else { continue }
            let refreshed = Self.dedupedSubtitleStreams(from: source.tracks)
            if let added = ExternalSubtitleSignature.newlyAttached(before: before, after: refreshed) {
                adoptRefreshedMediaStreams(source.tracks)
                newStream = added
                break
            }
        }

        guard let applied = newStream else {
            // Accepted but not yet attached; on a slow CDN the fetch finishes
            // seconds later, so this is "still working", not a failure.
            subtitleSearchState = .downloadTimedOut(
                info: info,
                before: before,
                message: String(localized: "player.subtitle.search.downloadPending",
                                defaultValue: "The download is taking longer than expected. The server may still be fetching it on a slow connection. Wait a moment, then tap Try again.")
            )
            subtitleSearchFocus = .retry
            return
        }
        selectSubtitleTrack(id: applied.index, userInitiated: true)
        dismissSubtitleSearch()
        scheduleControlsHide()
    }

    // MARK: - Host-driven focus navigation

    var subtitleSearchCurrentLanguageIndex: Int {
        subtitleSearchLanguageOptions.firstIndex { $0.code == subtitleSearchLanguage } ?? 0
    }

    private var currentSubtitleResults: [RemoteSubtitleCandidate] {
        if case .results(let r) = subtitleSearchState { return r }
        return []
    }

    func subtitleSearchMoveLeft() {
        if case .language(let i) = subtitleSearchFocus, i > 0 {
            subtitleSearchFocus = .language(i - 1)
        }
    }

    func subtitleSearchMoveRight() {
        if case .language(let i) = subtitleSearchFocus,
           i + 1 < subtitleSearchLanguageOptions.count {
            subtitleSearchFocus = .language(i + 1)
        }
    }

    func subtitleSearchMoveDown() {
        switch subtitleSearchFocus {
        case .language:
            if !currentSubtitleResults.isEmpty {
                subtitleSearchFocus = .result(0)
            } else if isSubtitleDownloadTimedOut {
                subtitleSearchFocus = .retry
            }
        case .result(let i):
            if i + 1 < currentSubtitleResults.count { subtitleSearchFocus = .result(i + 1) }
        case .retry:
            break
        }
    }

    func subtitleSearchMoveUp() {
        switch subtitleSearchFocus {
        case .language:
            break
        case .result(let i):
            subtitleSearchFocus = i > 0 ? .result(i - 1) : .language(subtitleSearchCurrentLanguageIndex)
        case .retry:
            subtitleSearchFocus = .language(subtitleSearchCurrentLanguageIndex)
        }
    }

    func subtitleSearchConfirm() {
        switch subtitleSearchFocus {
        case .language(let i):
            let opts = subtitleSearchLanguageOptions
            guard opts.indices.contains(i), let code = opts[i].code else { return }
            setSubtitleSearchLanguage(code)
        case .result(let i):
            let results = currentSubtitleResults
            guard results.indices.contains(i) else { return }
            Task { [weak self] in await self?.downloadAndApplySubtitle(results[i]) }
        case .retry:
            Task { [weak self] in await self?.retryTimedOutDownload() }
        }
    }

    private var isSubtitleDownloadTimedOut: Bool {
        if case .downloadTimedOut = subtitleSearchState { return true }
        return false
    }

    // MARK: - Delete external subtitle (hold-to-delete)

    func requestSubtitleDeletion(streamIndex: Int) {
        subtitleDeleteFocus = .cancel
        subtitleDeleteState = .confirm(streamIndex: streamIndex)
        trackDropdown = .none
    }

    func subtitleDeletePromptToggleFocus() {
        guard case .confirm = subtitleDeleteState else { return }
        subtitleDeleteFocus = subtitleDeleteFocus == .cancel ? .delete : .cancel
    }

    func subtitleDeletePromptConfirm() {
        switch subtitleDeleteState {
        case .confirm(let streamIndex):
            if subtitleDeleteFocus == .delete {
                subtitleDeleteState = .deleting
                Task { [weak self] in await self?.performSubtitleDeletion(streamIndex: streamIndex) }
            } else {
                subtitleDeleteState = .hidden
                scheduleControlsHide()
            }
        case .error:
            subtitleDeleteState = .hidden
            scheduleControlsHide()
        case .deleting, .hidden:
            break
        }
    }

    /// Touch path (iOS): confirm deletion directly, bypassing the focus-toggle dance the remote uses.
    func subtitleDeletePromptConfirmDelete() {
        subtitleDeleteFocus = .delete
        subtitleDeletePromptConfirm()
    }

    /// Menu/back: dismiss, ignored mid-deletion.
    func subtitleDeletePromptDismiss() {
        if case .deleting = subtitleDeleteState { return }
        subtitleDeleteState = .hidden
        scheduleControlsHide()
    }

    private func performSubtitleDeletion(streamIndex: Int) async {
        if activeSubtitleIndex == streamIndex { selectSubtitleTrack(id: nil) }
        if activeSecondarySubtitleIndex == streamIndex { selectSecondarySubtitleTrack(id: nil) }
        let itemID = item.id
        do {
            try await playbackService.deleteSubtitle(itemID: itemID, index: streamIndex)
            let offer = try await playbackService.offer(PlaybackRequest(
                itemID: itemID, userID: userID, capabilities: nil, purpose: .stream
            ))
            guard item.id == itemID else { return }
            if let source = offer.sources.first(where: { $0.id == mediaSourceID })
                ?? offer.sources.first {
                adoptRefreshedMediaStreams(source.tracks, removing: streamIndex)
            }
            subtitleDeleteState = .hidden
            if playbackService.subtitleDownloadNeedsNewSession {
                // Deleting moves every later stored subtitle down an ordinal in the plan.
                reopenServerSession(log: "[SubSearch] reopen after a subtitle was deleted", quality: nil,
                                    audioStreamIndex: playingJellyfinAudioStreamIndex)
                return
            }
            scheduleControlsHide()
        } catch {
            subtitleDeleteState = .error(
                String(localized: "player.subtitle.delete.failed",
                       defaultValue: "Could not delete the subtitle. You may not have permission.")
            )
        }
    }
}

// MARK: - Renumbered streams

extension PlayerViewModel {

    /// Takes a fresh PlaybackInfo stream list after a subtitle was added or removed. Jellyfin renumbers
    /// the streams, so the active picks and the engine track map are re-keyed to the streams they named,
    /// and both stream lists change together (audit PUI-202, PUI-203).
    func adoptRefreshedMediaStreams(_ mediaStreams: [MediaTrack]?, removing removedIndex: Int? = nil) {
        let old = subtitleStreams.filter { $0.index != removedIndex }
        let new = subtitleMenuStreams(from: mediaStreams ?? [])
        activeSubtitleIndex = Self.remappedSubtitleIndex(activeSubtitleIndex, old: old, new: new)
        activeSecondarySubtitleIndex = Self.remappedSubtitleIndex(activeSecondarySubtitleIndex, old: old, new: new)
        externalEngineTrackIDs = externalEngineTrackIDs.reduce(into: [:]) { result, entry in
            if let index = Self.remappedSubtitleIndex(entry.key, old: old, new: new) {
                result[index] = entry.value
            }
        }
        subtitleStreams = new
        sourceMediaStreams = mediaStreams ?? []
    }

    /// Where the stream that carried `index` in `old` sits in `new`: the same kind of stream (language,
    /// codec, titles, external flag), counted by occurrence so two identical files keep their order.
    /// nil when it is gone.
    static func remappedSubtitleIndex(_ index: Int?, old: [MediaTrack], new: [MediaTrack]) -> Int? {
        guard let index, let target = old.first(where: { $0.index == index }) else { return nil }
        func key(_ stream: MediaTrack) -> [String?] {
            [stream.language?.lowercased(), stream.codec?.lowercased(), stream.title, stream.displayTitle,
             stream.isExternal == true ? "external" : "embedded", stream.isForced == true ? "forced" : nil]
        }
        let targetKey = key(target)
        let ordinal = old.prefix { $0.index != index }.filter { key($0) == targetKey }.count
        let matches = new.filter { key($0) == targetKey }
        return matches.indices.contains(ordinal) ? matches[ordinal].index : nil
    }
}
