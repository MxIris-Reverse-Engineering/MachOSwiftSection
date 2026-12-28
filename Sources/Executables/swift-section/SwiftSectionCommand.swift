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
            HierarchyCommand.self,
            RelationshipsCommand.self,
            MembersCommand.self,
            TransformerCommand.self,
            ObjCCommand.self,
        ],
        defaultSubcommand: DumpCommand.self
    )
}
