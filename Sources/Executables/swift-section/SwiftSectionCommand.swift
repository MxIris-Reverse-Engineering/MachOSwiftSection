import ArgumentParser

@main
struct SwiftSectionCommand: AsyncParsableCommand {
    static let configuration: CommandConfiguration = .init(
        commandName: "swift-section",
        version: BundledVersion.value,
        subcommands: [
            DumpCommand.self,
            InterfaceCommand.self,
            DiffCommand.self,
            SnapshotCommand.self,
            EvolutionCommand.self,
            TransformerCommand.self,
            ObjCCommand.self,
            ReferencesCommand.self,
            SymbolicateCommand.self,
            FunctionsCommand.self,
            DisassembleCommand.self,
        ],
        defaultSubcommand: DumpCommand.self
    )
}
