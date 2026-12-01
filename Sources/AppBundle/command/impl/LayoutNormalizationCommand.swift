import AppKit
import Common

struct LayoutNormalizationCommand: Command {
    let args: LayoutNormalizationCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = true

    func run(_ env: CmdEnv, _ io: CmdIo) -> BinaryExitCode {
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        let workspace = target.workspace
        let preset = args.preset.val
        if !args.once {
            workspaceLayoutNormalizations[workspace.name] = preset == .none ? nil : preset
        }
        workspace.layoutNormalizationOrder = [] // Take the window order from the current tree
        if preset != .none {
            workspace.applyLayoutNormalization(preset)
        }
        return .succ
    }
}
