import Semantic
import Demangling
import MachOKit
import MachOSwiftSection
import SwiftSectionUtilities
import Dependencies
import OrderedCollections
@_spi(Internals) import SwiftSymbols
import SwiftDeclarationRendering

package struct ExtensionDumped: Sendable {}

package struct ExtensionDumper<MachO: MachOFieldLayoutRenderable>: Dumper {
    package let dumped: ExtensionDumped

    package let configuration: DumperConfiguration

    package let machO: MachO

    @Dependency(\.swiftSymbolIndexStore)
    private var symbolIndexStore

    package init(_ dumped: ExtensionDumped, using configuration: DumperConfiguration, in machO: MachO) {
        self.dumped = dumped
        self.configuration = configuration
        self.machO = machO
    }

    package var declaration: SemanticString {
        get async throws {}
    }

    package var body: SemanticString {
        get async throws {}
    }
}

package struct GlobalDumper<MachO: MachOFieldLayoutRenderable>: Dumper {
    package let dumped: ExtensionDumped

    package let configuration: DumperConfiguration

    package let machO: MachO

    @Dependency(\.swiftSymbolIndexStore)
    private var symbolIndexStore

    package init(_ dumped: ExtensionDumped, using configuration: DumperConfiguration, in machO: MachO) {
        self.dumped = dumped
        self.configuration = configuration
        self.machO = machO
    }

    package var declaration: SemanticString {
        get async throws {}
    }

    package var body: SemanticString {
        get async throws {}
    }
}
