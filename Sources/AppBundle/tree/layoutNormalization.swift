import AppKit
import Common

// Per-workspace layout normalizations, which let AeroSpace behave like a dynamic tiling window manager.
// https://github.com/nikitabobko/AeroSpace/issues/260
//
// A normalization is described by a LayoutTemplate: a tree of containers with numbered window slots and a single
// "others" placeholder that swallows all the remaining windows. Windows fill the slots in order. Unfilled slots
// and containers that end up with a single child are collapsed.
//
// The template is the model that a future declarative normalization file can be parsed into.

/// Persistent normalizations. Keyed by workspace name, so that the setting survives workspace garbage collection
@MainActor var workspaceLayoutNormalizations: [String: LayoutNormalizationPreset] = [:]

indirect enum LayoutTemplate: Equatable {
    /// Zero-based window ordinal
    case slot(Int)
    case others
    case container(Orientation, [LayoutTemplate])
}

/// A template instantiated for a concrete number of windows
indirect enum LayoutShape: Equatable {
    /// Zero-based window ordinal
    case window(Int)
    case container(Orientation, [LayoutShape])
}

extension LayoutNormalizationPreset {
    func template(windowCount: Int) -> LayoutTemplate? {
        switch self {
            case .none: nil
            case .columns: .container(.h, [.others])
            case .rows: .container(.v, [.others])
            case .primaryOthers: .container(.h, [.slot(0), .container(.v, [.others])])
            case .othersPrimary: .container(.h, [.container(.v, [.others]), .slot(0)])
            case .vPrimaryOthers: .container(.v, [.slot(0), .container(.h, [.others])])
            case .vOthersPrimary: .container(.v, [.container(.h, [.others]), .slot(0)])
            case .bsp: bspTemplate(windowCount: windowCount, slot: 0, .h)
        }
    }
}

/// h[0, v[1, h[2, v[3, others]]]]. Every window splits the space left by the previous one in half
private func bspTemplate(windowCount: Int, slot: Int, _ orientation: Orientation) -> LayoutTemplate {
    slot >= windowCount - 2
        ? .container(orientation, [.slot(slot), .others])
        : .container(orientation, [.slot(slot), bspTemplate(windowCount: windowCount, slot: slot + 1, orientation.opposite)])
}

extension LayoutTemplate {
    var maxSlot: Int {
        switch self {
            case .slot(let i): i
            case .others: -1
            case .container(_, let children): children.map(\.maxSlot).max() ?? -1
        }
    }

    /// The root of the result is always a container (the root container can't be collapsed). nil for zero windows
    func instantiate(windowCount: Int) -> LayoutShape? {
        let othersStart = maxSlot + 1
        func rec(_ template: LayoutTemplate) -> [LayoutShape] {
            switch template {
                case .slot(let i): i < windowCount ? [.window(i)] : []
                case .others: othersStart < windowCount ? (othersStart ..< windowCount).map(LayoutShape.window) : []
                case .container(let orientation, let children):
                    switch children.flatMap(rec) {
                        case let kids where kids.count >= 2: [.container(orientation, kids)]
                        case let kids: kids // Collapse empty and single-child containers
                    }
            }
        }
        guard case .container(let rootOrientation, _) = self else { die("Template root must be a container") }
        return switch rec(self).singleOrNil() {
            case .container(let o, let kids)?: .container(o, kids)
            case .window(let i)?: .container(rootOrientation, [.window(i)])
            case nil: nil
        }
    }
}

extension Workspace {
    @MainActor func applyLayoutNormalization(_ preset: LayoutNormalizationPreset) {
        let root = rootTilingContainer
        let allWindows = root.allLeafWindowsRecursive
        let liveWindows = allWindows.filter { $0.lifeStatus.isInhabited }
        guard let shape = preset.template(windowCount: liveWindows.count)?.instantiate(windowCount: liveWindows.count) else {
            layoutNormalizationOrder = []
            return
        }
        if let slots = root.windowSlots(matching: shape) {
            // Already normalized. The user might have reordered windows (e.g. with `swap`). Remember the new order
            layoutNormalizationOrder = (0 ..< liveWindows.count).map { slots[$0].orDie() }
            return
        }
        let order = mergeNormalizationOrder(stored: layoutNormalizationOrder, treeOrder: liveWindows)
        layoutNormalizationOrder = order
        rebuildTree(root, shape, order, tombstones: allWindows.filter { !$0.lifeStatus.isInhabited })
    }

    @MainActor private func rebuildTree(_ root: TilingContainer, _ shape: LayoutShape, _ order: [Window], tombstones: [Window]) {
        guard case .container(let rootOrientation, let rootChildren) = shape else { die("Shape root must be a container") }
        let mru = mostRecentWindowRecursive
        let oldShares = root.collectWindowShares()
        let weightUnits = root.weightUnits
        let oldRootChildren = root.children

        root.changeOrientation(rootOrientation)
        if root.layout != .tiles { root.layout = .tiles }
        for child in rootChildren {
            bindShape(child, to: root, order)
        }
        // Tombstones (closed windows, background native tabs, windows on invisible macOS Spaces) must stay in the tree.
        // They don't take space, so it doesn't matter where they are
        for tombstone in tombstones {
            tombstone.bind(to: root, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        }
        for case let oldContainer as TilingContainer in oldRootChildren where oldContainer.parent === root {
            oldContainer.unbindFromParent() // Only empty containers are left there
        }
        root.restoreWeights(oldShares, weightUnits)
        mru?.markAsMostRecentChild()
    }

    @MainActor private func bindShape(_ shape: LayoutShape, to parent: TilingContainer, _ order: [Window]) {
        switch shape {
            case .window(let i):
                order[i].bind(to: parent, adaptiveWeight: 1, index: INDEX_BIND_LAST)
            case .container(let orientation, let children):
                let container = TilingContainer(parent: parent, adaptiveWeight: 1, orientation, .tiles, index: INDEX_BIND_LAST)
                for child in children {
                    bindShape(child, to: container, order)
                }
        }
    }
}

/// Keeps the previously known order. New windows are placed right after the window that precedes them in the tree,
/// which is where AeroSpace binds new windows (next to the focused window)
func mergeNormalizationOrder<T: Hashable>(stored: [T], treeOrder: [T]) -> [T] {
    let alive = treeOrder.toSet()
    var result: [T] = []
    for it in stored where alive.contains(it) && !result.contains(it) {
        result.append(it)
    }
    var known = result.toSet()
    var prev: T? = nil
    for it in treeOrder {
        if !known.contains(it) {
            let index = prev.flatMap { result.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            result.insert(it, at: index)
            known.insert(it)
        }
        prev = it
    }
    return result
}

extension TreeNode {
    /// A node is live if it's a live window, or a container with at least one live window
    @MainActor fileprivate var isLive: Bool {
        switch nodeCases {
            case .window(let window): window.lifeStatus.isInhabited
            case .tilingContainer(let container): container.children.contains { $0.isLive }
            default: false
        }
    }

    /// Maps window ordinals to windows, if the tree has exactly the shape. nil otherwise
    @MainActor fileprivate func windowSlots(matching shape: LayoutShape) -> [Int: Window]? {
        switch (nodeCases, shape) {
            case (.window(let window), .window(let i)):
                return [i: window]
            case (.tilingContainer(let container), .container(let orientation, let shapeChildren)):
                let liveChildren = container.children.filter(\.isLive)
                guard container.orientation == orientation && container.layout == .tiles && liveChildren.count == shapeChildren.count else { return nil }
                var result: [Int: Window] = [:]
                for (child, shapeChild) in zip(liveChildren, shapeChildren) {
                    guard let slots = child.windowSlots(matching: shapeChild) else { return nil }
                    result.merge(slots) { a, _ in a }
                }
                return result
            default:
                return nil
        }
    }
}

/// The fraction of the root container that a window occupied, in both dimensions
private struct Share {
    var h: CGFloat
    var v: CGFloat

    func get(_ orientation: Orientation) -> CGFloat { orientation == .h ? h : v }
    mutating func scale(_ orientation: Orientation, _ factor: CGFloat) {
        switch orientation {
            case .h: h *= factor
            case .v: v *= factor
        }
    }
}

// Sizes made with `resize` are kept across rebuilds: every window remembers which share of the screen it occupied, and
// every container of the new tree gets the share that its windows used to occupy.
// New windows don't have a share. They get the average share of their siblings

extension TilingContainer {
    @MainActor fileprivate func collectWindowShares() -> [Window: Share] {
        var result: [Window: Share] = [:]
        collectWindowShares(Share(h: 1, v: 1), into: &result)
        return result
    }

    @MainActor private func collectWindowShares(_ share: Share, into result: inout [Window: Share]) {
        let liveChildren = children.filter(\.isLive)
        let total = CGFloat(liveChildren.sumOfDouble { $0.getWeight(orientation) })
        for child in liveChildren {
            var childShare = share
            if layout == .tiles {
                childShare.scale(orientation, total > 0 ? child.getWeight(orientation) / total : 1 / CGFloat(liveChildren.count))
            }
            switch child.nodeCases {
                case .window(let window): result[window] = childShare
                case .tilingContainer(let container): container.collectWindowShares(childShare, into: &result)
                default: break
            }
        }
    }

    /// Weights are in the same units as the size of the container (see layoutTiles)
    @MainActor fileprivate var weightUnits: Share {
        if let rect = lastAppliedLayoutVirtualRect {
            return Share(h: rect.width, v: rect.height)
        }
        let total = CGFloat(children.filter(\.isLive).sumOfDouble { $0.getWeight(orientation) })
        return Share(h: total, v: total)
    }

    @MainActor fileprivate func restoreWeights(_ shares: [Window: Share], _ units: Share) {
        let liveChildren = children.filter(\.isLive)
        let extents = liveChildren.map { $0.extent(orientation, shares) }
        let known = extents.compactMap { $0 }
        if !known.isEmpty {
            let average = known.reduce(0, +) / CGFloat(known.count)
            for (child, extent) in zip(liveChildren, extents) {
                child.setWeight(orientation, (extent ?? average) * units.get(orientation))
            }
        }
        for child in liveChildren {
            (child as? TilingContainer)?.restoreWeights(shares, units)
        }
    }
}

extension TreeNode {
    /// The share of the screen that windows of this node used to occupy along the orientation. nil for new windows
    @MainActor fileprivate func extent(_ orientation: Orientation, _ shares: [Window: Share]) -> CGFloat? {
        switch nodeCases {
            case .window(let window):
                return shares[window]?.get(orientation)
            case .tilingContainer(let container):
                let extents = container.children.filter(\.isLive).map { $0.extent(orientation, shares) }
                let known = extents.compactMap { $0 }
                if known.isEmpty { return nil }
                if container.orientation == orientation && container.layout == .tiles {
                    let average = known.reduce(0, +) / CGFloat(known.count)
                    return known.reduce(0, +) + average * CGFloat(extents.count - known.count)
                }
                return known.max()
            default:
                return nil
        }
    }
}
