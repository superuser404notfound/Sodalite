#if os(iOS) || os(macOS)
import AetherEngine
import Combine

extension PictureInPictureSession {
    /// Keeps an open window through a failed load while the view model can still recover (an episode Sonarr
    /// replaced gets a second load) and closes it once it shows its error.
    func closesWindowWhenGivingUp(_ viewModel: PlayerViewModel) -> AnyCancellable {
        closesWindowOnFailedReplacement = false
        var failed = false
        viewModel.onErrorShown = { [weak self] in
            if failed { self?.stop() }
        }
        return events.sink { [weak self, weak viewModel] event in
            switch event {
            case .replacementFailed(.loadFailed):
                failed = true
                if viewModel?.errorMessage != nil { self?.stop() }
            case .replacementFailed(.noPicture):
                self?.stop()
            case .replacementStarted, .replaced, .didStop:
                failed = false
            default:
                break
            }
        }
    }
}
#endif
