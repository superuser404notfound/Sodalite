@testable import Sodalite

extension PageRequest {
    /// The start an offset request carries, nil for a cursor or no start.
    var offsetStart: Int? {
        if case .offset(let start, _) = self { return start }
        return nil
    }
}
