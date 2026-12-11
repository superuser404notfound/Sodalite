import Foundation
import AetherEngine

/// A remembered track, described by what it IS rather than where it sits. Stream indices
/// shift between the episodes of a series, so a remembered pick is re-resolved against
/// each title's own track list.
struct TrackSignature: Codable, Equatable, Sendable {
    var language: String?
    var isForced: Bool
    var isExternal: Bool
    var codec: String?
    /// Normalized track role: commentary | described | signs | songs | sdh | forced, else nil.
    var descriptor: String?
    /// Audio only (2 = stereo, 6 = 5.1); nil for subtitles.
    var channels: Int?
}

/// "Off" is a real, rememberable choice, not the absence of one: without it the automatic
/// resolution turns subtitles back on at the next load.
enum RememberedSubtitle: Codable, Equatable, Sendable {
    case off
    case track(TrackSignature)
}

struct TrackMemoryEntry: Codable, Equatable, Sendable {
    /// nil = nothing remembered on this axis yet, so the automatic path still owns it.
    var subtitle: RememberedSubtitle?
    var audio: TrackSignature?
    /// Per entry, not per store: the cloud merge unions entries and compares these.
    var updatedAt: Date
    /// Seconds added to the global subtitle delay for this one file, nil when none is set. Only
    /// ever written under `TrackSelectionMemory.itemKey`, never under a series key.
    var subtitleOffset: Double? = nil
    /// This title's dialogue boost and night mode, as raw values, nil while it follows the device
    /// setting. Written under the series key like the audio pick, so a whole show shares them.
    /// A cleared one is `TrackSelectionMemory.followsDevice`, not nil, for the same reason as the
    /// offset: the cloud merge fills nil from the older entry. Strings, not the enums, so a value a
    /// newer build adds reads as no override instead of failing the whole memory's decode.
    var dialogueBoost: String? = nil
    var nightMode: String? = nil

    var dialogueBoostOverride: DialogueBoost? { dialogueBoost.flatMap(DialogueBoost.init(rawValue:)) }
    var nightModeOverride: NightMode? { nightMode.flatMap(NightMode.init(rawValue:)) }
}

struct TrackSelectionPlan: Equatable {
    enum SubtitleAction: Equatable {
        case off
        case select(streamIndex: Int)
        /// Nothing remembered or nothing matched: today's automatic resolution decides.
        case fallThrough
    }
    var subtitle: SubtitleAction
    /// Engine track id to force after load, nil to keep the engine's own first-frame pick.
    var audioTrackID: Int?
}

/// Pure decisions for the per-title track memory (Sodalite#46), split out of PlayerViewModel
/// the way ForcedSubtitleFallback is, so the whole policy stays unit-testable.
enum TrackSelectionMatcher {

    // MARK: - Signatures

    static func subtitleSignature(_ stream: MediaTrack) -> TrackSignature {
        TrackSignature(
            language: stream.language?.lowercased(),
            isForced: stream.isForced == true || (stream.title?.lowercased().contains("forced") ?? false),
            isExternal: stream.isExternal == true,
            codec: stream.codec?.lowercased(),
            descriptor: descriptor(title: stream.title, isCommentary: false),
            channels: nil
        )
    }

    static func audioSignature(_ track: TrackInfo) -> TrackSignature {
        TrackSignature(
            language: track.language?.lowercased(),
            isForced: false,
            isExternal: false,
            codec: track.codec.lowercased(),
            descriptor: track.isVisualImpaired
                ? describedDescriptor
                : descriptor(title: track.name, isCommentary: track.isCommentary),
            channels: track.channels
        )
    }

    /// AetherEngine#919: an audio description, from the container's disposition only.
    static let describedDescriptor = "described"

    /// Same vocabulary the subtitle deduping already uses, collapsed to one canonical token
    /// so "German (SDH)" and "Deutsch SDH" compare equal across episodes.
    static func descriptor(title: String?, isCommentary: Bool) -> String? {
        if isCommentary { return "commentary" }
        let text = (title ?? "").lowercased()
        if text.contains("commentary") { return "commentary" }
        if text.contains("signs") { return "signs" }
        if ["songs", "music", "musik"].contains(where: { text.contains($0) }) { return "songs" }
        if ["sdh", "hearing", "cc"].contains(where: { text.contains($0) }) { return "sdh" }
        if text.contains("forced") { return "forced" }
        return nil
    }

    // MARK: - Matching

    /// Language is a hard filter, and so is a remembered FORCED pick: forced lines only and every
    /// line are different choices, not a close match, so a forced memory never adopts a full track.
    static func matchSubtitle(_ signature: TrackSignature, in streams: [MediaTrack]) -> MediaTrack? {
        best(in: streams.filter {
                 languageMatches(signature.language, $0.language)
                     && (!signature.isForced || subtitleSignature($0).isForced)
             },
             index: { $0.index },
             score: { stream in
                 let candidate = subtitleSignature(stream)
                 var score = 0
                 if candidate.isForced == signature.isForced { score += 4 }
                 if candidate.isExternal == signature.isExternal { score += 2 }
                 if candidate.descriptor == signature.descriptor { score += 2 }
                 if candidate.codec == signature.codec { score += 1 }
                 return score
             })
    }

    /// An audio description and the programme mix are different choices, like forced and full
    /// subtitles, so the descriptor is a hard filter on that axis: neither ever adopts the other.
    static func matchAudio(_ signature: TrackSignature, in tracks: [TrackInfo]) -> TrackInfo? {
        let wantsDescribed = signature.descriptor == describedDescriptor
        let candidates = tracks.filter {
            languageMatches(signature.language, $0.language) && $0.isVisualImpaired == wantsDescribed
        }
        return best(in: candidates,
             index: { $0.id },
             score: { track in
                 let candidate = audioSignature(track)
                 var score = 0
                 if candidate.channels == signature.channels { score += 4 }
                 if candidate.descriptor == signature.descriptor { score += 2 }
                 if candidate.codec == signature.codec { score += 1 }
                 return score
             })
    }

    /// The system's Audio Descriptions setting, applied where nothing remembered decided the audio:
    /// the audio description in the language the engine picked, or nil when the pick already is one
    /// or that language has none. Never crosses a language.
    static func describedAudio(for active: TrackInfo?, in tracks: [TrackInfo]) -> TrackInfo? {
        guard let active, !active.isVisualImpaired else { return nil }
        return best(in: tracks.filter { $0.isVisualImpaired && languageMatches(active.language, $0.language) },
                    index: { $0.id },
                    score: { $0.channels == active.channels ? 1 : 0 })
    }

    /// The remembered audio pick resolved against the source's own stream list before the engine
    /// opens it, as the container index `load(audioSourceStreamIndex:)` takes. Handing the engine only
    /// the language opens the first track of it, so a remembered second track of the same language
    /// (DTS-HD MA behind TrueHD Atmos) cost a reload about three seconds into every start.
    ///
    /// Only valid where Jellyfin's indices describe the file the engine opens (direct play of the
    /// original), and nil hands the pick back to the post-load `plan`: nothing remembered, no match,
    /// or a remembered audio description, which Jellyfin's stream list does not mark.
    static func preloadAudioStreamIndex(entry: TrackMemoryEntry?, mediaStreams: [MediaTrack]) -> Int? {
        rememberedAudio(entry: entry, mediaStreams: mediaStreams) { audioTrackInfo($0, in: mediaStreams) }
    }

    /// The same match, answered as the Jellyfin index PlaybackInfo takes. A transcode carries only the
    /// audio PlaybackInfo named, so that is where a remembered track has to go (Sodalite#253).
    static func rememberedJellyfinAudioIndex(entry: TrackMemoryEntry?, mediaStreams: [MediaTrack]) -> Int? {
        rememberedAudio(entry: entry, mediaStreams: mediaStreams) { audioTrackInfo($0, id: $0.index) }
    }

    private static func rememberedAudio(entry: TrackMemoryEntry?, mediaStreams: [MediaTrack],
                                        track: (MediaTrack) -> TrackInfo) -> Int? {
        guard let signature = entry?.audio, signature.descriptor != describedDescriptor else { return nil }
        return matchAudio(signature, in: jellyfinAudioStreams(mediaStreams).map(track))?.id
    }

    // MARK: - Jellyfin audio in engine shape

    /// The file's own audio streams as Jellyfin lists them. External audio files are left out, the
    /// engine never opens them.
    static func jellyfinAudioStreams(_ mediaStreams: [MediaTrack]?) -> [MediaTrack] {
        mediaStreams?.filter { $0.kind == .audio && $0.isExternal != true } ?? []
    }

    /// A Jellyfin audio stream as the engine would list it, so a pick made before the engine has
    /// opened anything (the detail page, the preload) signs and labels the way the player does.
    /// Jellyfin marks no audio description, so this never claims one.
    static func audioTrackInfo(_ stream: MediaTrack, in mediaStreams: [MediaTrack]) -> TrackInfo {
        audioTrackInfo(stream, id: PlayerViewModel.embeddedEngineTrackID(forJellyfinIndex: stream.index, in: mediaStreams))
    }

    /// The same track under an id of the caller's choosing: the transcode audio menu keys its rows by
    /// Jellyfin index, because the engine never sees those tracks (Sodalite#253).
    static func audioTrackInfo(_ stream: MediaTrack, id: Int) -> TrackInfo {
        let codec = stream.codec ?? ""
        return TrackInfo(
            id: id,
            name: stream.title ?? "",
            codec: codec,
            language: stream.language,
            channels: stream.channels ?? 0,
            isDefault: stream.isDefault == true,
            isAtmos: codec.lowercased() == "eac3"
                && (stream.profile?.localizedCaseInsensitiveContains("Atmos") ?? false),
            profile: stream.profile
        )
    }

    static func audioSignature(_ stream: MediaTrack, in mediaStreams: [MediaTrack]) -> TrackSignature {
        audioSignature(audioTrackInfo(stream, in: mediaStreams))
    }

    // MARK: - Plan

    static func plan(
        entry: TrackMemoryEntry?,
        subtitleStreams: [MediaTrack],
        audioTracks: [TrackInfo]
    ) -> TrackSelectionPlan {
        guard let entry else { return TrackSelectionPlan(subtitle: .fallThrough, audioTrackID: nil) }

        let subtitle: TrackSelectionPlan.SubtitleAction
        switch entry.subtitle {
        case .off:
            subtitle = .off
        case .track(let signature):
            if let match = matchSubtitle(signature, in: subtitleStreams) {
                subtitle = .select(streamIndex: match.index)
            } else if signature.isForced {
                // No forced track of that language here: stay off rather than let the automatic
                // path pick the full one. The silent forced fallback still applies on its own terms.
                subtitle = .off
            } else {
                subtitle = .fallThrough
            }
        case nil:
            subtitle = .fallThrough
        }

        let audioTrackID = entry.audio.flatMap { matchAudio($0, in: audioTracks) }?.id
        return TrackSelectionPlan(subtitle: subtitle, audioTrackID: audioTrackID)
    }

    // MARK: - Helpers

    /// Unknown ("und", empty, nil) only pairs with unknown: a remembered track with no
    /// language must not adopt a tagged one, and vice versa.
    private static func languageMatches(_ remembered: String?, _ candidate: String?) -> Bool {
        let rememberedUnknown = isUnknown(remembered)
        let candidateUnknown = isUnknown(candidate)
        if rememberedUnknown || candidateUnknown { return rememberedUnknown && candidateUnknown }
        return PlayerViewModel.languagesMatch(remembered, candidate)
    }

    private static func isUnknown(_ language: String?) -> Bool {
        PlayerViewModel.isLanguageUnknown(language)
    }

    /// Highest score wins; equal scores break on the lowest index so the pick is stable.
    private static func best<T>(in candidates: [T], index: (T) -> Int, score: (T) -> Int) -> T? {
        candidates
            .map { (item: $0, score: score($0), index: index($0)) }
            .max { a, b in
                a.score != b.score ? a.score < b.score : a.index > b.index
            }?
            .item
    }
}
