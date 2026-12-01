@testable import AppBundle
import AppKit
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct MinWindowSizeTest {
    init() { setUpWorkspacesForTests() }

    @Test func testAllocateWithoutMinsKeepsWeights() {
        assertEquals(allocateTileSizes(weights: [100, 200, 300], mins: [0, 0, 0], total: 600), [100, 200, 300])
    }

    @Test func testAllocateTakesSpaceFromSiblingsProportionally() {
        // Built-in display: 3 windows of ~576px, Slack refuses to go below 655px
        let sizes = allocateTileSizes(weights: [576, 576, 576], mins: [0, 0, 655], total: 1728)
        assertEquals(sizes[2], 655)
        assertEquals(sizes[0], (1728 - 655) / 2)
        assertEquals(sizes[1], (1728 - 655) / 2)
        assertEquals(sizes.reduce(0, +), 1728)
    }

    @Test func testAllocateCascadingMins() {
        // Pinning the last tile pushes the second one below its own minimum
        let sizes = allocateTileSizes(weights: [500, 500, 500], mins: [0, 450, 700], total: 1500)
        assertEquals(sizes, [350, 450, 700])
    }

    @Test func testAllocateMinsDontFit() {
        assertEquals(allocateTileSizes(weights: [500, 500], mins: [700, 600], total: 1000), [700, 600])
    }

    @Test func testOffsetsDontOverflowContainer() {
        assertEquals(tileOffsets(sizes: [300, 300, 400], total: 1000), [0, 300, 600])
        // Overflow: the tiles are pulled back to stay inside the container instead of spilling onto the next monitor
        assertEquals(tileOffsets(sizes: [700, 600], total: 1000), [0, 400])
    }

    @Test func testRecordAppliedAxSize() {
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: name).rootTilingContainer)
        // The app accepted the requested size. Nothing to learn
        #expect(!window.recordAppliedAxSize(requested: CGSize(width: 500, height: 800), applied: CGSize(width: 500, height: 800)))
        assertEquals(window.observedMinSize, nil)

        // The app refused to shrink below 655 in width
        #expect(window.recordAppliedAxSize(requested: CGSize(width: 570, height: 800), applied: CGSize(width: 655, height: 800)))
        assertEquals(window.observedMinSize, CGSize(width: 655, height: 0))

        // Same observation again doesn't require a relayout
        #expect(!window.recordAppliedAxSize(requested: CGSize(width: 570, height: 800), applied: CGSize(width: 655, height: 800)))

        // The app accepted a smaller size than the learned minimum. Forget the minimum
        #expect(!window.recordAppliedAxSize(requested: CGSize(width: 400, height: 800), applied: CGSize(width: 400, height: 800)))
        assertEquals(window.observedMinSize, nil)
    }

    @Test func testMinLayoutSizeOfContainers() {
        let gaps = ResolvedGaps(gaps: Gaps.zero, monitor: Workspace.get(byName: name).workspaceMonitorInfo)
        var hContainer: TilingContainer!
        Workspace.get(byName: name).rootTilingContainer.apply {
            hContainer = TilingContainer.newHTiles(parent: $0, adaptiveWeight: 1).apply {
                TestWindow.new(id: 1, parent: $0).observedMinSize = CGSize(width: 600, height: 300)
                TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                    TestWindow.new(id: 2, parent: $0).observedMinSize = CGSize(width: 200, height: 100)
                    TestWindow.new(id: 3, parent: $0).observedMinSize = CGSize(width: 250, height: 150)
                }
            }
        }
        // Horizontal: 600 + max(200, 250)
        assertEquals(hContainer.minLayoutSize(.h, gaps), 850)
        // Vertical: max(300, 100 + 150)
        assertEquals(hContainer.minLayoutSize(.v, gaps), 300)
    }
}
