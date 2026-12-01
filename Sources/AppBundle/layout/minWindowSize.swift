import AppKit
import Common

// Some apps (e.g. Slack, Claude, Electron apps in general) enforce a minimum window size.
// macOS silently ignores AX size requests below that minimum, so a tile that is narrower than the
// minimum makes the window overflow onto its siblings or even onto the adjacent monitor.
//
// AeroSpace can't query the minimum size via AX, so it learns it: after every frame request, the
// actually applied size is read back (see MacApp.setAxFrame). If the window ended up bigger than
// requested, the applied size is remembered as the window's minimum size, and the next layout pass
// takes it into account.

private let minSizeTolerance: CGFloat = 1

extension Window {
    /// Returns true if the learned minimum size has grown, which means the current layout is stale
    @MainActor
    @discardableResult
    func recordAppliedAxSize(requested: CGSize, applied: CGSize) -> Bool {
        let prev = observedMinSize ?? .zero
        let newWidth = learnMinDimension(prev: prev.width, requested: requested.width, applied: applied.width)
        let newHeight = learnMinDimension(prev: prev.height, requested: requested.height, applied: applied.height)
        let new = CGSize(width: newWidth, height: newHeight)
        if new == prev { return false }
        observedMinSize = new == .zero ? nil : new
        return newWidth > prev.width || newHeight > prev.height
    }
}

private func learnMinDimension(prev: CGFloat, requested: CGFloat, applied: CGFloat) -> CGFloat {
    if applied > requested + minSizeTolerance {
        return applied // The app refused to shrink
    }
    if abs(applied - requested) <= minSizeTolerance && requested < prev - minSizeTolerance {
        return 0 // The app accepted a size smaller than the learned minimum. The minimum is gone (e.g. the app changed its UI)
    }
    return prev
}

extension TreeNode {
    /// The minimum size along the orientation that the node needs to be laid out without overflowing
    @MainActor
    func minLayoutSize(_ orientation: Orientation, _ gaps: ResolvedGaps) -> CGFloat {
        switch nodeCases {
            case .window(let window):
                guard let min = window.observedMinSize else { return 0 }
                return orientation == .h ? min.width : min.height
            case .tilingContainer(let container):
                let children = container.inhabitedChildren
                let childMins = children.map { $0.minLayoutSize(orientation, gaps) }
                guard let maxChildMin = childMins.max() else { return 0 }
                if container.orientation != orientation { return maxChildMin }
                switch container.layout {
                    case .tiles:
                        let gap = CGFloat(gaps.inner.get(orientation))
                        return childMins.reduce(0, +) + gap * CGFloat(children.count - 1)
                    case .accordion:
                        return maxChildMin + (children.count > 1 ? 2 * CGFloat(config.accordionPadding) : 0)
                }
            case .workspace, .monitor, .workspacesContainer, .floatingWindowsContainer,
                 .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer,
                 .macosPopupWindowsContainer, .macosHiddenAppsWindowsContainer:
                return 0
        }
    }
}

/// Distributes `total` among tiles proportionally to `weights`, while guaranteeing every tile at least its `mins`.
/// The space required to satisfy the minimums is taken from the remaining tiles, proportionally to their weights.
/// If the minimums don't fit into `total`, every tile gets exactly its minimum (the sum exceeds `total`).
func allocateTileSizes(weights: [CGFloat], mins: [CGFloat], total: CGFloat) -> [CGFloat] {
    check(weights.count == mins.count)
    var sizes = weights
    var pinned = Array(repeating: false, count: weights.count)
    if mins.allSatisfy({ $0 <= 0 }) { return sizes }
    while true {
        let freeSpace = total - zip(mins, pinned).filter { $0.1 }.map(\.0).reduce(0, +)
        let freeWeight = zip(weights, pinned).filter { !$0.1 }.map(\.0).reduce(0, +)
        let freeCount = pinned.count(where: { !$0 })
        for i in sizes.indices where !pinned[i] {
            sizes[i] = freeWeight > 0 ? weights[i] / freeWeight * freeSpace : freeSpace / CGFloat(freeCount)
        }
        var changed = false
        for i in sizes.indices where !pinned[i] && sizes[i] < mins[i] {
            pinned[i] = true
            sizes[i] = mins[i]
            changed = true
        }
        if !changed { return sizes }
    }
}

/// Offsets of the tiles along the container. When the sizes overflow `total` (minimums don't fit),
/// tiles are pulled back so that none of them sticks out of the container (and onto the adjacent monitor).
/// They overlap each other instead.
func tileOffsets(sizes: [CGFloat], total: CGFloat) -> [CGFloat] {
    var result: [CGFloat] = []
    var cursor: CGFloat = 0
    for size in sizes {
        result.append(max(0, min(cursor, total - size)))
        cursor += size
    }
    return result
}
