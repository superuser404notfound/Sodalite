import AetherEngine
import Foundation

/// Ruling R21: under a transcode or a server-written playlist, a subtitle the backend has no file for
/// can still be shown when the backend burns it in (`burnsInSubtitleWithoutSidecar`). The pick reopens
/// the session with it as `RouteOpenOptions.subtitleTrack`; turning it off, or picking one that has a
/// file, reopens without. The app draws nothing for a burned track, and the menu shows it as active.
extension PlayerViewModel {
    /// Whether a pick of `stream` needs the server to burn it in.
    func needsBurnIn(_ stream: MediaTrack) -> Bool {
        playbackService.burnsInSubtitleWithoutSidecar && servesOneAudioPerTranscode
            && playbackService.subtitleURL(itemID: item.id, versionID: mediaSourceID,
                                           track: stream, format: stream.codec ?? "srt") == nil
    }

    /// True when the pick was handled here: the burned track came back after its reload, the pick
    /// reopened the session, or a transient pick was refused.
    func handleBurnedSubtitlePick(id: Int?, userInitiated: Bool, transient: Bool = false) -> Bool {
        // The skip-back and system caption windows last seconds; a transcoder restart for them costs
        // more than they give. They leave a running burn alone and never open a burn-only track.
        if transient, !userInitiated {
            let burns = id.flatMap { id in subtitleStreams.first { $0.index == id } }.map(needsBurnIn) ?? false
            if burnedSubtitleIndex != nil || burns { return true }
        }
        if let id, id == burnedSubtitleIndex, servesOneAudioPerTranscode {
            if userInitiated, let key = memoryScopeKey,
               let stream = subtitleStreams.first(where: { $0.index == id }) {
                trackMemory?.recordSubtitle(.track(TrackSelectionMatcher.subtitleSignature(stream)), for: key)
            }
            forcedSubtitleFallback = .none
            activeSubtitleIndex = id
            activeSubtitleCodec = subtitleStreams.first { $0.index == id }?.codec?.lowercased()
            subtitleCues = []
            deactivateASSRendering()
            player.clearSubtitle()
            return true
        }
        if !userInitiated { return handleAutomaticBurn(id: id) }
        guard id != activeSubtitleIndex else { return false }
        let burns = id.flatMap { id in subtitleStreams.first { $0.index == id } }.map(needsBurnIn) ?? false
        guard burns || burnedSubtitleIndex != nil else { return false }
        if let key = memoryScopeKey {
            if let id, let stream = subtitleStreams.first(where: { $0.index == id }) {
                trackMemory?.recordSubtitle(.track(TrackSelectionMatcher.subtitleSignature(stream)), for: key)
            } else if id == nil {
                trackMemory?.recordSubtitle(.off, for: key)
            }
        }
        let previous = burnedSubtitleIndex
        burnedSubtitleIndex = burns ? id : nil
        // The reload carries this as the pick; a track with a file loads as a sidecar again.
        activeSubtitleIndex = id
        reopenServerSession(
            log: "[Subtitles] burn-in \(previous.map(String.init) ?? "none") -> \(burnedSubtitleIndex.map(String.init) ?? "none")",
            quality: nil, audioStreamIndex: nil)
        return true
    }

    /// An automatic pick (the remembered track, the language rule, a reload's carry) that starts or
    /// ends a burn: a subtitle the server must burn, or a track with a file or Off while one burns.
    /// The menu shows it at once and nothing is remembered. Mid-play the session reopens; during a
    /// load the reopen waits for `reopenForAutomaticBurnIfPending`, because the load still has its
    /// start report and observers to run for the session it opened.
    private func handleAutomaticBurn(id: Int?) -> Bool {
        let stream = id.flatMap { id in subtitleStreams.first { $0.index == id } }
        let burns = stream.map(needsBurnIn) ?? false
        let previous = burnedSubtitleIndex
        if burns {
            guard id != previous else { return false }
        } else {
            guard previous != nil else { return false }
        }
        burnedSubtitleIndex = burns ? id : nil
        forcedSubtitleFallback = .none
        activeSubtitleIndex = id
        activeSubtitleCodec = stream?.codec?.lowercased()
        // Until the reopen lands the stream still carries the old burn, so the new pick draws
        // nothing yet; the reload's carry loads a sidecar.
        subtitleCues = []
        deactivateASSRendering()
        player.clearSubtitle()
        let change = "\(previous.map(String.init) ?? "none") -> \(burnedSubtitleIndex.map(String.init) ?? "none")"
        if hostLoadActive {
            burnReopenAfterLoad = true
            LogTap.shared.note("[Subtitles] burn-in \(change) picked during the load; reopening once it finished")
        } else {
            reopenServerSession(log: "[Subtitles] burn-in \(change) (automatic)", quality: nil,
                                audioStreamIndex: playingJellyfinAudioStreamIndex)
        }
        return true
    }

    /// Called once a load resolved its tracks. True when an automatic pick started or ended a burn
    /// the session that just opened does not match: the load then hands over to one reopen, at the
    /// position the load started from, and must stop.
    func reopenForAutomaticBurnIfPending() -> Bool {
        guard burnReopenAfterLoad else { return false }
        burnReopenAfterLoad = false
        guard servesOneAudioPerTranscode else { return false }
        if resumeOverrideSeconds == nil, resumePosition > .zero { resumeOverrideSeconds = resumePosition.inSeconds }
        // The audio the session just opened with, so a pick the page or the start rule made stays;
        // the sink that would say so is not armed yet.
        reopenServerSession(log: "[Subtitles] burn-in -> \(burnedSubtitleIndex.map(String.init) ?? "none") (automatic, at load)",
                            quality: nil, audioStreamIndex: transcodedAudioStreamIndex)
        return true
    }
}
