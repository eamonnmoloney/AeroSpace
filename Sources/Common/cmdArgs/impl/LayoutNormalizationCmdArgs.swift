public struct LayoutNormalizationCmdArgs: CmdArgs {
    /*conforms*/ public var commonState: CmdArgsCommonState
    fileprivate init(rawArgs: StrArrSlice) { self.commonState = .init(rawArgs) }
    public static let parser: CmdParser<Self> = .init(
        kind: .layoutNormalization,
        help: layout_normalization_help_generated,
        flags: [
            "--workspace": workspaceSubArgParser(),
            "--once": trueBoolFlag(\.once),
        ],
        posArgs: [newMandatoryPosArgParser(\.preset, parseLayoutNormalizationPreset, placeholder: LayoutNormalizationPreset.unionLiteral)],
    )

    public var preset: Lateinit<LayoutNormalizationPreset> = .uninitialized
    public var once: Bool = false
}

public enum LayoutNormalizationPreset: String, CaseIterable, Equatable, Sendable {
    case none
    case columns
    case rows
    case primaryOthers = "primary-others"
    case othersPrimary = "others-primary"
    case vPrimaryOthers = "v-primary-others"
    case vOthersPrimary = "v-others-primary"
    case bsp
}

func parseLayoutNormalizationCmdArgs(_ args: StrArrSlice) -> ParsedCmd<LayoutNormalizationCmdArgs> {
    parseSpecificCmdArgs(LayoutNormalizationCmdArgs(rawArgs: args), args)
        .filter("--once can't be used together with 'none'") { !($0.once && $0.preset.val == .none) }
}

private func parseLayoutNormalizationPreset(i: PosArgParserInput) -> ParsedCliArgs<LayoutNormalizationPreset> {
    .init(parseEnum(i.arg, LayoutNormalizationPreset.self), advanceBy: 1)
}
