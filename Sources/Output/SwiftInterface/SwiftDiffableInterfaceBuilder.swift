import SwiftDeclaration
@_spi(Support) import SwiftIndexing
import SwiftDeclarationRendering
import SwiftDiffing
import MachOSwiftSection
import SwiftInspection
@_spi(Internals) import SwiftSymbols
import Dependencies
import OrderedCollections

/// The ABI-diff analogue of ``SwiftInterfaceBuilder``.
///
/// Where `SwiftInterfaceBuilder` indexes one binary and *prints* it,
/// `SwiftDiffableInterfaceBuilder` indexes one binary and *freezes* it into the
/// `ABIModule` / `ABISnapshot` currency that `ABIDiffer` compares. Build one per
/// binary, `prepare()` each, then hand their `abiModule()`s (or `snapshot()`s)
/// to `ABIDiffer`.
///
/// Unlike the printer-driven flow, the differ never prints, so `prepare()` must
/// force the otherwise-lazy per-definition member indexing itself — see below.
public final class SwiftDiffableInterfaceBuilder<MachO: MachOFieldLayoutRenderable>: Sendable {
    public let machO: MachO

    @_spi(Support)
    public let indexer: SwiftDeclarationIndexer<MachO>

    public init(
        configuration: SwiftDeclarationIndexConfiguration = .init(),
        eventHandlers: [any SwiftIndexEvents.Handler] = [],
        in machO: MachO
    ) {
        self.machO = machO
        self.indexer = .init(configuration: configuration, eventHandlers: eventHandlers, in: machO)
    }

    /// Index the binary **and** fully index every definition's members so the
    /// resulting `ABIModule` is complete.
    ///
    /// `indexer.prepare()` only populates the coarse buckets; each definition's
    /// members stay empty until `index(in:)` is called on it — normally driven
    /// lazily by the printer. The differ never prints, so we drive that pass
    /// here. (`index(in:)` is `package`-scoped and idempotent, so this is safe
    /// and cheap to re-enter; it is callable because this builder lives in the
    /// same package as the model.)
    ///
    /// Runs on the demangler's large-stack task executor
    /// (`LargeStackTaskExecution.run`), so the per-definition indexing pass
    /// — the bulk of a diff's cost — demangles inline instead of hopping to
    /// a pool thread per symbol.
    public func prepare() async throws {
        try await LargeStackTaskExecution.run {
            try await prepareContents()
        }
    }

    private func prepareContents() async throws {
        try await indexer.prepare()

        for typeDefinition in indexer.allTypeDefinitions.values {
            try typeDefinition.index(in: machO)
        }
        for protocolDefinition in indexer.allProtocolDefinitions.values {
            try protocolDefinition.index(in: machO)
        }
        for bucket in [
            indexer.typeExtensionDefinitions,
            indexer.protocolExtensionDefinitions,
            indexer.typeAliasExtensionDefinitions,
            indexer.conformanceExtensionDefinitions,
        ] {
            for extensionDefinitions in bucket.values {
                for extensionDefinition in extensionDefinitions {
                    try extensionDefinition.index(in: machO)
                }
            }
        }
        // Globals are fully built by `indexer.prepare()`; no per-definition pass.
    }

    /// The frozen-input snapshot. Every definition field is a 1:1 passthrough
    /// of an indexer property, so this is a pure projection (call after
    /// `prepare()`); the symbol-table facts come from the image's symbol
    /// index (evolution proposal `evolution-unobservable-presence`), and what
    /// its metadata does not record from the file it was rewritten from
    /// (evolution proposal `legacy-swift-metadata`).
    public func abiModule() -> ABIModule {
        @Dependency(\.swiftSymbolIndexStore) var symbolIndexStore
        let machO = machO
        return ABIModule(
            rootTypeDefinitions: indexer.rootTypeDefinitions,
            allTypeDefinitions: indexer.allTypeDefinitions,
            rootProtocolDefinitions: indexer.rootProtocolDefinitions,
            allProtocolDefinitions: indexer.allProtocolDefinitions,
            typeExtensionDefinitions: indexer.typeExtensionDefinitions,
            protocolExtensionDefinitions: indexer.protocolExtensionDefinitions,
            typeAliasExtensionDefinitions: indexer.typeAliasExtensionDefinitions,
            conformanceExtensionDefinitions: indexer.conformanceExtensionDefinitions,
            globalVariableDefinitions: indexer.globalVariableDefinitions,
            globalFunctionDefinitions: indexer.globalFunctionDefinitions,
            // An unavailable index claims nothing: without it the image is
            // not known to be stripped.
            hasLocalSwiftSymbols: symbolIndexStore.hasLocalSwiftSymbols(in: machO) ?? true,
            memberExportVerdict: { symbolNames in
                symbolIndexStore.isExportedIncludingDerivedSymbols(names: symbolNames, in: machO)
            },
            // The names are those the method descriptors' symbols derive from
            // when the image has none of the members' own.
            isNamedOnlyByMethodDescriptor: { symbolNames in
                symbolNames.allSatisfy { symbolName in
                    !symbolIndexStore.containsSymbol(named: symbolName, in: machO) && symbolIndexStore.containsSymbol(named: symbolName + "Tq", in: machO)
                }
            },
            unrecordedFacts: unrecordedFacts
        )
    }

    /// What the metadata of the image does not record.
    var unrecordedFacts: ABIUnrecordedFacts {
        ABIUnrecordedFacts(machO.unrecordedSwiftFacts)
    }

    /// Convenience: freeze straight to the `Codable` snapshot for persistence
    /// (store it as a baseline and diff against it later without the binary).
    public func snapshot() -> ABISnapshot {
        ABIDiffer().snapshot(of: abiModule())
    }
}
