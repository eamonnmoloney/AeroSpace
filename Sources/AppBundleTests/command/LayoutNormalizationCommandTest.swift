@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct LayoutNormalizationCommandTest {
    init() { setUpWorkspacesForTests() }

    @Test func testParse() {
        assertEquals(parseArgs("layout-normalization bsp")?.preset.val, .bsp)
        assertEquals(parseArgs("layout-normalization bsp")?.once, false)
        assertEquals(parseArgs("layout-normalization --once primary-others")?.preset.val, .primaryOthers)
        assertEquals(parseArgs("layout-normalization --once primary-others")?.once, true)
        assertEquals(parseCommand("layout-normalization --once none").errorOrNil, "--once can't be used together with 'none'")
        #expect(parseCommand("layout-normalization foo").errorOrNil != nil)
    }

    @Test func testTemplateInstantiation() {
        let tall = LayoutNormalizationPreset.primaryOthers.template(windowCount: 4)!
        assertEquals(tall.instantiate(windowCount: 0), nil)
        assertEquals(tall.instantiate(windowCount: 1), .container(.h, [.window(0)]))
        assertEquals(tall.instantiate(windowCount: 2), .container(.h, [.window(0), .window(1)]))
        assertEquals(tall.instantiate(windowCount: 4), .container(.h, [.window(0), .container(.v, [.window(1), .window(2), .window(3)])]))

        let bsp = LayoutNormalizationPreset.bsp
        assertEquals(bsp.template(windowCount: 2)!.instantiate(windowCount: 2), .container(.h, [.window(0), .window(1)]))
        assertEquals(
            bsp.template(windowCount: 4)!.instantiate(windowCount: 4),
            .container(.h, [.window(0), .container(.v, [.window(1), .container(.h, [.window(2), .window(3)])])]),
        )
    }

    @Test func testMergeOrder() {
        // A new window (5) is placed after the window that precedes it in the tree
        assertEquals(mergeNormalizationOrder(stored: [1, 2, 3], treeOrder: [1, 5, 2, 3]), [1, 5, 2, 3])
        assertEquals(mergeNormalizationOrder(stored: [3, 1, 2], treeOrder: [3, 1, 2, 5]), [3, 1, 2, 5])
        // Closed windows are dropped
        assertEquals(mergeNormalizationOrder(stored: [1, 2, 3], treeOrder: [3, 1]), [1, 3])
        // Nothing is known yet
        assertEquals(mergeNormalizationOrder(stored: [], treeOrder: [4, 2]), [4, 2])
    }

    @Test func testPrimaryOthers() async {
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            assertEquals(TestWindow.new(id: 1, parent: $0).focusWindow(), true)
            TestWindow.new(id: 2, parent: $0)
            TestWindow.new(id: 3, parent: $0)
        }
        await parseCommand("layout-normalization primary-others").cmdOrDie.run(.defaultEnv.withWorkspaceName(name), .emptyStdin)
        assertEquals(workspace.rootTilingContainer.layoutDescription, .h_tiles([
            .window(1),
            .v_tiles([.window(2), .window(3)]),
        ]))
        // Focus is preserved
        assertEquals(globalFocus.windowOrNil?.windowId, 1)
    }

    @Test func testNewWindowIsInsertedNextToItsNeighbourAndLayoutIsKept() async {
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            TestWindow.new(id: 2, parent: $0)
            TestWindow.new(id: 3, parent: $0)
        }
        await parseCommand("layout-normalization primary-others").cmdOrDie.run(.defaultEnv.withWorkspaceName(name), .emptyStdin)
        // A new window appears right after window 1 (that's where AeroSpace binds new windows next to the focused one)
        TestWindow.new(id: 4, parent: workspace.rootTilingContainer).apply {
            $0.bind(to: workspace.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: 1)
        }
        workspace.normalizeContainers()
        assertEquals(workspace.rootTilingContainer.layoutDescription, .h_tiles([
            .window(1),
            .v_tiles([.window(4), .window(2), .window(3)]),
        ]))
    }

    @Test func testClosingPrimaryPromotesNextWindow() async {
        let workspace = Workspace.get(byName: name)
        var window1: Window!
        workspace.rootTilingContainer.apply {
            window1 = TestWindow.new(id: 1, parent: $0)
            TestWindow.new(id: 2, parent: $0)
            TestWindow.new(id: 3, parent: $0)
        }
        await parseCommand("layout-normalization primary-others").cmdOrDie.run(.defaultEnv.withWorkspaceName(name), .emptyStdin)
        window1.unbindFromParent()
        workspace.normalizeContainers()
        assertEquals(workspace.rootTilingContainer.layoutDescription, .h_tiles([.window(2), .window(3)]))
    }

    @Test func testSwapIsRemembered() async {
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            assertEquals(TestWindow.new(id: 1, parent: $0).focusWindow(), true)
            TestWindow.new(id: 2, parent: $0)
            TestWindow.new(id: 3, parent: $0)
        }
        await parseCommand("layout-normalization primary-others").cmdOrDie.run(.defaultEnv.withWorkspaceName(name), .emptyStdin)
        await parseCommand("swap right").cmdOrDie.run(.defaultEnv, .emptyStdin)
        workspace.normalizeContainers()
        // `swap right` swaps with the most recent window on the right (3). The normalization remembers the new order
        assertEquals(workspace.rootTilingContainer.layoutDescription, .h_tiles([
            .window(3),
            .v_tiles([.window(2), .window(1)]),
        ]))
    }

    @Test func testResizeIsKeptWhenWindowIsAdded() async {
        let workspace = Workspace.get(byName: name)
        var window1: Window!
        workspace.rootTilingContainer.apply {
            window1 = TestWindow.new(id: 1, parent: $0)
            TestWindow.new(id: 2, parent: $0)
        }
        await parseCommand("layout-normalization primary-others").cmdOrDie.run(.defaultEnv.withWorkspaceName(name), .emptyStdin)
        window1.setWeight(.h, 3)
        TestWindow.new(id: 3, parent: workspace.rootTilingContainer)
        workspace.normalizeContainers()
        assertEquals(workspace.rootTilingContainer.layoutDescription, .h_tiles([
            .window(1),
            .v_tiles([.window(2), .window(3)]),
        ]))
        assertEquals(window1.hWeight, 3)
    }

    @Test func testTombstonesAreKept() async {
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            TestWindow.new(id: 2, parent: $0).lifeStatus = .invisible
            TestWindow.new(id: 3, parent: $0)
            TestWindow.new(id: 4, parent: $0)
        }
        await parseCommand("layout-normalization bsp").cmdOrDie.run(.defaultEnv.withWorkspaceName(name), .emptyStdin)
        let windows = workspace.rootTilingContainer.allLeafWindowsRecursive.map(\.windowId).toSet()
        assertEquals(windows, [1, 2, 3, 4])
        assertEquals(workspace.rootTilingContainer.inhabitedChildren.count, 2)
    }

    @Test func testBspWithDefaultNormalizationsIsStable() async {
        config.enableNormalizationFlattenContainers = true
        config.enableNormalizationOppositeOrientationForNestedContainers = true
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            for id: OpaqueWindowId in [1, 2, 3, 4] { TestWindow.new(id: id, parent: $0) }
        }
        await parseCommand("layout-normalization bsp").cmdOrDie.run(.defaultEnv.withWorkspaceName(name), .emptyStdin)
        let expected: LayoutDescription = .h_tiles([
            .window(1),
            .v_tiles([.window(2), .h_tiles([.window(3), .window(4)])]),
        ])
        workspace.normalizeContainers()
        assertEquals(workspace.rootTilingContainer.layoutDescription, expected)
        let rootChildren = workspace.rootTilingContainer.children
        workspace.normalizeContainers()
        assertEquals(workspace.rootTilingContainer.layoutDescription, expected)
        // Idempotent: nothing is rebuilt when the tree is already normalized
        #expect(workspace.rootTilingContainer.children.elementsEqual(rootChildren, by: ===))
    }

    @Test func testOnceDoesntPersist() async {
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            TestWindow.new(id: 2, parent: $0)
        }
        await parseCommand("layout-normalization --once rows").cmdOrDie.run(.defaultEnv.withWorkspaceName(name), .emptyStdin)
        assertEquals(workspace.rootTilingContainer.layoutDescription, .v_tiles([.window(1), .window(2)]))
        assertEquals(workspaceLayoutNormalizations[workspace.name], nil)

        await parseCommand("layout-normalization columns").cmdOrDie.run(.defaultEnv.withWorkspaceName(name), .emptyStdin)
        assertEquals(workspaceLayoutNormalizations[workspace.name], .columns)
        await parseCommand("layout-normalization none").cmdOrDie.run(.defaultEnv.withWorkspaceName(name), .emptyStdin)
        assertEquals(workspaceLayoutNormalizations[workspace.name], nil)
    }
}

@MainActor
private func parseArgs(_ raw: String) -> LayoutNormalizationCmdArgs? {
    guard case .cmd(.cmd(let cmd)) = parseCommand(raw) else { return nil }
    return cmd.args as? LayoutNormalizationCmdArgs
}
