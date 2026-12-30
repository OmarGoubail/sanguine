import Foundation

extension SyncClient {
    /// Called once when a local copy is first matched to a server book. A position read only on this Mac is
    /// published when the server has none, and becomes a conflict when the server already chose another one.
    public func link(_ book: ServerBook, localProgress: String?, percentage: Double?) throws {
        guard let local = localProgress, Position.isStorable(local) else { return }
        try mutateState(keepLocalIntent: true) { s in
            let pid = book.progressID
            guard s.conflicts[pid] == nil, s.inflight[pid] == nil else { return }
            if let head = s.heads[pid], let theirs = head.progress {
                if theirs != local {
                    s.conflicts[pid] = PositionConflict(mine: local, minePercentage: percentage ?? 0, theirs: theirs,
                                                        theirsPercentage: head.percentage, theirsDevice: head.device)
                }
            } else {
                s.queued[pid] = .init(progress: local, percentage: percentage ?? 0)
            }
        }
    }
}
