import Foundation
import MachOKit
import MachOSwiftSection
import SwiftDeclarationRendering
import CrossReferenceAnalysis
@_spi(Internals) import MachOAddressResolution

/// The witness implementation provider the `dump` request installs: it reads
/// arm64 code offline through the cross-reference analysis (evolution proposal
/// `witness-implementation-references`).
///
/// Every function-kind witness of the image is worked out before the dump
/// prints — the slots decoded, each entry followed through a leading tail
/// call, the functions an unnamed implementation references named in one
/// batch — so that each question the printer asks is a lookup.
struct CrossReferenceWitnessImplementations: WitnessImplementationProviding {
    private let slotContents: [UInt64: WitnessTableSlotContent]
    private let implementations: [UInt64: WitnessImplementation]

    func content(ofWitnessTableSlotAt slotAddress: UInt64) -> WitnessTableSlotContent? {
        slotContents[slotAddress]
    }

    func implementation(ofWitnessAt entryAddress: UInt64) -> WitnessImplementation? {
        implementations[entryAddress]
    }

    /// Works out every function-kind witness of `machOFile`, the image at
    /// `imageIndex` of `analyzer`.
    static func index(ofEveryWitnessIn machOFile: MachOFile, imageIndex: Int, analyzer: CrossReferenceAnalyzer) -> CrossReferenceWitnessImplementations {
        let slotResolver = SlotResolver(machO: machOFile)
        var slotContents: [UInt64: WitnessTableSlotContent] = [:]
        var entryAddresses: [UInt64] = []
        var seenEntryAddresses: Set<UInt64> = []

        let conformances = (try? machOFile.swift.protocolConformances) ?? []
        for conformance in conformances {
            for site in ConformanceWitnessSites.sites(of: conformance, in: machOFile) {
                let targetAddress: UInt64
                switch site.location {
                case .slot(let slotAddress):
                    guard let content = slotResolver.content(ofSlotAt: slotAddress) else { continue }
                    switch content {
                    case .address(let address):
                        slotContents[slotAddress] = .address(address)
                        targetAddress = address
                    case .boundSymbol(let name):
                        slotContents[slotAddress] = .boundSymbol(name: name)
                        continue
                    }
                case .record(let recordAddress):
                    targetAddress = recordAddress
                }
                for candidate in ConformanceWitnessSites.entryCandidates(forWitnessAt: targetAddress, recordKind: site.recordKind, in: machOFile) {
                    if seenEntryAddresses.insert(candidate).inserted {
                        entryAddresses.append(candidate)
                    }
                }
            }
        }

        // Each entry that starts a function, followed once through a leading
        // tail call; only an unnamed implementation is read further.
        var resolvedEntries: [(entryAddress: UInt64, implementation: CodeFunction, references: [CodeReference])] = []
        for entryAddress in entryAddresses {
            // Looked up in the image holding it: a cache image's slot holds
            // the address itself, and a witness the optimizer removed leads
            // into libswiftCore's `swift_deletedMethodError` (2026-12-04
            // codebase audit, finding 1).
            guard let entryLocation = analyzer.location(ofAddress: entryAddress, readInImageAt: imageIndex),
                  let entryFunction = analyzer.function(containing: entryLocation), entryFunction.location == entryLocation
            else { continue }
            let implementationFunction = tailCallTarget(ofFunctionAt: entryFunction, analyzer: analyzer) ?? entryFunction
            let references = implementationFunction.name == nil
                ? analyzer.references(madeBy: implementationFunction).filter { !$0.isRuntimeHelperCall }
                : []
            resolvedEntries.append((entryAddress, implementationFunction, references))
        }

        // Every function the unnamed implementations reference, named in one
        // batch: each image touched has its function table built once.
        var referencedLocations: Set<CodeLocation> = []
        for resolvedEntry in resolvedEntries {
            for reference in resolvedEntry.references {
                if case .function(let location) = reference.target {
                    referencedLocations.insert(location)
                }
            }
        }
        let referencedFunctions = analyzer.functions(containing: referencedLocations)

        var implementations: [UInt64: WitnessImplementation] = [:]
        for resolvedEntry in resolvedEntries {
            implementations[resolvedEntry.entryAddress] = WitnessImplementation(
                entryAddress: resolvedEntry.entryAddress,
                address: resolvedEntry.implementation.location.address,
                name: resolvedEntry.implementation.name?.spelling,
                foldedSymbolNames: resolvedEntry.implementation.foldedSymbolNames,
                references: witnessReferences(of: resolvedEntry.references, referencedFunctions: referencedFunctions, analyzer: analyzer)
            )
        }
        return CrossReferenceWitnessImplementations(slotContents: slotContents, implementations: implementations)
    }

    private init(slotContents: [UInt64: WitnessTableSlotContent], implementations: [UInt64: WitnessImplementation]) {
        self.slotContents = slotContents
        self.implementations = implementations
    }

    /// The function `function` tail-calls with its first instruction — the
    /// shape of a witness thunk that only forwards — when one starts at the
    /// branch's target.
    private static func tailCallTarget(ofFunctionAt function: CodeFunction, analyzer: CrossReferenceAnalyzer) -> CodeFunction? {
        guard let firstReference = analyzer.references(madeBy: function).first,
              firstReference.instructionAddress == function.location.address,
              firstReference.kind == .tailCall,
              case .function(let targetLocation) = firstReference.target,
              let targetFunction = analyzer.function(containing: targetLocation),
              targetFunction.location == targetLocation
        else { return nil }
        return targetFunction
    }

    /// `references` as the dump lists them: each target once, in the order
    /// the code first references it, without runtime helpers and without
    /// what names nothing a reader could use.
    private static func witnessReferences(of references: [CodeReference], referencedFunctions: [CodeLocation: CodeFunction], analyzer: CrossReferenceAnalyzer) -> [WitnessImplementation.Reference] {
        var witnessReferences: [WitnessImplementation.Reference] = []
        var seenReferences: Set<WitnessImplementation.Reference> = []
        func append(_ reference: WitnessImplementation.Reference) {
            if seenReferences.insert(reference).inserted {
                witnessReferences.append(reference)
            }
        }
        for reference in references {
            switch reference.target {
            case .function(let location):
                guard let function = referencedFunctions[location], function.location == location else {
                    append(.unnamedFunction(address: location.address))
                    continue
                }
                if function.isRuntimeHelper { continue }
                if let name = function.name?.spelling {
                    append(.namedFunction(name))
                } else {
                    append(.unnamedFunction(address: location.address))
                }
            case .importedSymbol(let name):
                append(.namedFunction(name))
            case .messageSend(let selector, _),
                 .superMessageSend(let selector, _),
                 .selector(let selector):
                append(.selector(selector))
            case .swiftType(let descriptor):
                if let identity = analyzer.swiftTypeIdentity(ofDescriptorAt: descriptor) {
                    append(.swiftType(mangledName: identity.key))
                }
            case .swiftTypeName(let name):
                for key in analyzer.swiftTypeKeys(in: name) {
                    append(.swiftType(mangledName: key))
                }
            case .objectiveCClass(let name, _):
                append(.objectiveCClass(name: name))
            case .objectiveCInstanceVariable(let className, let name):
                append(.objectiveCInstanceVariable(className: className, name: name))
            case .cString(let string),
                 .constantString(let string):
                append(.string(string))
            case .indirect,
                 .unrecognized:
                continue
            }
        }
        return witnessReferences
    }
}

extension MachOSource {
    /// The cross-reference analyzer the `dump` request's witness lines read
    /// code through, and the position of `machOFile` — the image this source
    /// loaded — among its images: every image of a dyld shared cache, or the
    /// one file. String references are recorded, as a witness's literals can
    /// say what it does.
    func witnessImplementationAnalyzer(for machOFile: MachOFile) throws -> (analyzer: CrossReferenceAnalyzer, imageIndex: Int) {
        let analyzer: CrossReferenceAnalyzer
        switch self {
        case .file:
            analyzer = try CrossReferenceAnalyzer(machOFiles: [machOFile], recordingStringReferences: true)
            return (analyzer, 0)
        case .dyldSharedCache(let cachePath, _):
            analyzer = try CrossReferenceAnalyzer(dyldCache: FullDyldCache(url: URL(fileURLWithPath: cachePath)), recordingStringReferences: true)
        case .systemDyldSharedCache:
            guard let dyldCache = FullDyldCache.cachedHost else { throw MachOSourceError.systemDyldSharedCacheUnavailable }
            analyzer = try CrossReferenceAnalyzer(dyldCache: dyldCache, recordingStringReferences: true)
        }
        guard let imageIndex = analyzer.imagePaths.firstIndex(of: machOFile.imagePath) else {
            throw CrossReferenceRequestError.imageNotFound(name: machOFile.imagePath)
        }
        return (analyzer, imageIndex)
    }
}
