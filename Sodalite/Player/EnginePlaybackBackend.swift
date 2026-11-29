import AetherEngine

/// The engine's own `PlaybackBackend` (native, software, audio, none). The app's backend protocol
/// of the same name shadows it inside this module, so code that means the engine's says this.
typealias EnginePlaybackBackend = AetherEngine::PlaybackBackend
