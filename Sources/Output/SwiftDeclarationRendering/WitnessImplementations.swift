import MachOKit
import MachOSwiftSection
import Demangling
@_spi(Internals) import SwiftInspection

// MARK: - What a provider answers

/// The code a protocol witness runs, as the dump shows it.
///
/// A witness table slot, or a resilient witness record, leads to the
/// witness's entry: usually a thunk the compiler emitted for the conformance.
/// When the thunk's first instruction is a tail call to another function, that
/// function is the implementation; otherwise the thunk is the implementation
/// itself, the optimizer having inlined the body into it.
public struct WitnessImplementation: Hashable, Sendable {
    /// Something the implementation's code references.
    public enum Reference: Hashable, Sendable {
        /// A function it calls or tail-calls, named by its symbol, its export,
        /// an Objective-C method list or the Swift metadata, as that source
        /// spells it: a mangled Swift name, a C name, or `-[Class selector]`.
        case namedFunction(String)
        /// A function it calls or tail-calls that nothing names, by its
        /// unslid address.
        case unnamedFunction(address: UInt64)
        /// A Swift type it references, by the type's mangling (`7SwiftUI4ViewP`,
        /// without the `$s` prefix).
        case swiftType(mangledName: String)
        /// An Objective-C class it references, by the class's runtime name.
        case objectiveCClass(name: String)
        /// An Objective-C instance variable whose offset it loads: the
        /// declaring class, by its runtime name, and the variable's name.
        case objectiveCInstanceVariable(className: String, name: String)
        /// A selector it sends.
        case selector(String)
        /// A C string or a constant string it loads.
        case string(String)
    }

    /// What the witness table slot or the resilient witness record leads to,
    /// as an unslid address.
    public var entryAddress: UInt64

    /// The function the witness runs: the target of a tail call at
    /// `entryAddress` when that is the entry's first instruction, otherwise
    /// `entryAddress` itself.
    public var address: UInt64

    /// The implementation's name, when the image names it: a symbol, an
    /// export, an Objective-C method or a name rebuilt from Swift metadata.
    public var name: String?

    /// Other symbols identical code folding left at `address`.
    public var foldedSymbolNames: [String]

    /// What the implementation references, in the order its code first
    /// references each, without retains, releases and other runtime helper
    /// calls. Empty when `name` is set: a named implementation is not read.
    public var references: [Reference]

    public init(entryAddress: UInt64, address: UInt64, name: String?, foldedSymbolNames: [String] = [], references: [Reference] = []) {
        self.entryAddress = entryAddress
        self.address = address
        self.name = name
        self.foldedSymbolNames = foldedSymbolNames
        self.references = references
    }

    /// Whether the implementation tail-calls through from a thunk rather
    /// than being the entry itself.
    public var isReachedThroughTailCall: Bool {
        address != entryAddress
    }
}

/// What a witness table slot holds.
public enum WitnessTableSlotContent: Hashable, Sendable {
    /// An unslid address in the image: the witness's entry, or for an async
    /// or callee-allocated coroutine requirement the function pointer record
    /// that leads to it.
    case address(UInt64)
    /// The name of a symbol of another image the slot binds to, as the file
    /// spells it: `_swift_deletedMethodError` for a requirement whose witness
    /// the optimizer removed.
    case boundSymbol(name: String)
}

/// What tells the dump where each protocol witness leads. This package
/// supplies none: the one that reads arm64 code lives with the
/// cross-reference analysis, which moved out of this repository, and reaches
/// the `dump` request through `DumpRequest.witnessImplementationProviderFactory`.
///
/// It is asked from the printing thread, once for every function-kind witness
/// printed, so an answer should cost a lookup: work out the whole image before
/// printing.
public protocol WitnessImplementationProviding: Sendable {
    /// What the witness table slot at the unslid `slotAddress` holds; `nil`
    /// when the slot cannot be decoded.
    func content(ofWitnessTableSlotAt slotAddress: UInt64) -> WitnessTableSlotContent?

    /// The code a witness entering at the unslid `entryAddress` runs; `nil`
    /// when no function of the image starts there.
    func implementation(ofWitnessAt entryAddress: UInt64) -> WitnessImplementation?
}

// MARK: - Where a dump reads witnesses from

/// What the address a witness's slot or record holds leads to before it
/// reaches code.
@_spi(Internals) public enum WitnessRecordKind: Hashable, Sendable {
    /// The address is the witness's code.
    case code
    /// The address is an async function's `AsyncFunctionPointer`: the
    /// compiler hands out the record wherever the function's address would go.
    case asyncFunctionPointer
    /// The address is a callee-allocated coroutine's `CoroFunctionPointer`.
    case coroutineFunctionPointer
    /// The requirement's flags are not readable — its descriptor lives in
    /// another image — so the address is tried as code first, then as a
    /// function pointer record.
    case unknown

    /// The kind for a requirement with `flags`; `nil` for a requirement
    /// whose witness is not code: a base protocol, an associated type or an
    /// associated conformance, or a kind this reader does not know.
    package init?(requirementFlags flags: ProtocolRequirementFlags) {
        switch flags.kind {
        case .method,
             .`init`,
             .getter,
             .setter,
             .readCoroutine,
             .modifyCoroutine:
            if flags.isAsync {
                self = .asyncFunctionPointer
            } else if flags.isCoroutine, flags.contains(.maybeAsync) {
                // `swift::ProtocolRequirementFlags::isCalleeAllocatedCoroutine`:
                // a coroutine kind with the async bit set.
                self = .coroutineFunctionPointer
            } else {
                self = .code
            }
        case .baseProtocol,
             .associatedTypeAccessFunction,
             .associatedConformanceAccessFunction,
             nil:
            return nil
        }
    }
}

/// One place a dump reads a witness from.
@_spi(Internals) public struct WitnessSite: Hashable, Sendable {
    @_spi(Internals) public enum Location: Hashable, Sendable {
        /// A slot of the conformance's witness table pattern, at an unslid
        /// address; what it holds is the provider's to decode.
        case slot(address: UInt64)
        /// The address a resilient witness record's implementation pointer
        /// leads to.
        case record(address: UInt64)
    }

    @_spi(Internals) public let location: Location
    @_spi(Internals) public let recordKind: WitnessRecordKind

    @_spi(Internals) public init(location: Location, recordKind: WitnessRecordKind) {
        self.location = location
        self.recordKind = recordKind
    }
}

/// Where the dump of a conformance reads each function-kind witness from, in
/// one place for the dumper and for a provider that works an image out ahead
/// of it.
@_spi(Internals) public enum ConformanceWitnessSites {
    /// The unslid address of the witness table slot of the requirement at
    /// `requirementIndex`: slot 0 holds the conformance descriptor, the
    /// requirements follow in the protocol's order.
    package static func slotAddress(ofRequirementAt requirementIndex: Int, witnessTablePatternOffset: Int, in machO: some MachORepresentableWithCache) -> UInt64 {
        machO.address(forOffset: witnessTablePatternOffset + MemoryLayout<UInt64>.size * (requirementIndex + 1))
    }

    /// The record kind of a resilient witness's requirement: from its flags
    /// when the descriptor is in this image, `.unknown` when it is a method
    /// descriptor of another image, `nil` when the witness is not code.
    package static func recordKind(of requirement: SymbolOrElement<ProtocolRequirement>?, in machO: some MachOSwiftSectionRepresentableWithCache) -> WitnessRecordKind? {
        switch requirement {
        case .element(let element)?:
            return WitnessRecordKind(requirementFlags: element.layout.flags)
        case .symbol(let symbol)?:
            // Another image's requirement: only its descriptor's symbol
            // says whether it is a method (`…Tq`) rather than an associated
            // type (`…Tl`) or conformance (`…Tn`, `…Tb`). Swift 4.2 names a
            // method by its dispatch thunk (`…Tj`).
            guard let node = SymbolicDemangler.demangleSymbolReference(for: symbol, in: machO) else { return nil }
            return namesMethod(node) ? .unknown : nil
        case nil:
            return nil
        }
    }

    /// The addresses to ask a provider about, in order, for a witness whose
    /// slot or record holds `address`. The first one a function of the image
    /// starts at is the entry.
    @_spi(Internals) public static func entryCandidates(forWitnessAt address: UInt64, recordKind: WitnessRecordKind, in machO: some MachOSwiftSectionRepresentableWithCache) -> [UInt64] {
        switch recordKind {
        case .code:
            return [address]
        case .asyncFunctionPointer,
             .coroutineFunctionPointer:
            return functionAddress(ofFunctionPointerRecordAt: address, in: machO).map { [$0] } ?? []
        case .unknown:
            return [address] + (functionAddress(ofFunctionPointerRecordAt: address, in: machO).map { [$0] } ?? [])
        }
    }

    /// Every place the dump of `conformance` reads a function-kind witness
    /// from: the witness table slots of a conformance without resilient
    /// witnesses, its resilient witness records otherwise — the same split
    /// the dump prints.
    @_spi(Internals) public static func sites(of conformance: ProtocolConformance, in machO: some MachOSwiftSectionRepresentableWithCache) -> [WitnessSite] {
        if conformance.resilientWitnesses.isEmpty {
            guard let protocolDescriptor = conformance.protocol?.resolved,
                  let witnessTablePattern = conformance.witnessTablePattern,
                  let protocolModel = try? MachOSwiftSection.Protocol(descriptor: protocolDescriptor, in: machO.context)
            else { return [] }
            return protocolModel.requirements.enumerated().compactMap { requirementIndex, requirement in
                guard let recordKind = WitnessRecordKind(requirementFlags: requirement.layout.flags) else { return nil }
                let slotAddress = slotAddress(ofRequirementAt: requirementIndex, witnessTablePatternOffset: witnessTablePattern.offset, in: machO)
                return WitnessSite(location: .slot(address: slotAddress), recordKind: recordKind)
            }
        }
        return conformance.resilientWitnesses.compactMap { resilientWitness in
            guard let implementationOffset = try? resilientWitness.implementationAddress(in: machO.context),
                  let recordKind = recordKind(of: try? resilientWitness.requirement(in: machO.context), in: machO)
            else { return nil }
            return WitnessSite(location: .record(address: machO.address(forOffset: implementationOffset)), recordKind: recordKind)
        }
    }

    /// The function an `AsyncFunctionPointer` or `CoroFunctionPointer` at
    /// `address` points at. Both records start with the same relative pointer
    /// to the function.
    private static func functionAddress(ofFunctionPointerRecordAt address: UInt64, in machO: some MachOSwiftSectionRepresentableWithCache) -> UInt64? {
        // Subtracted as unsigned numbers: a slot's or record's eight bytes
        // can make any address, and one past 2^63 trapped on its way to an
        // `Int` (2026-12-04 codebase audit, finding 7).
        let imageStart = machO.address(forOffset: 0)
        guard address >= imageStart, let distance = Int(exactly: address - imageStart) else { return nil }
        // A distance in memory: no place in a standalone file once zero-filled
        // memory lies in between.
        let recordOffset = machO.context.advanceAddress(0, by: distance)
        do {
            let record: AsyncFunctionPointer = try AsyncFunctionPointer.resolve(at: recordOffset, in: machO.context)
            // An `.unknown` witness is decoded as a record even where it is
            // code, so the pointer may be any four bytes: one that leads
            // before the image is no function of it, and an offset that
            // negative cannot become an address.
            guard let functionOffset = try record.functionAddress(in: machO.context), functionOffset >= 0 else { return nil }
            return machO.address(forOffset: functionOffset)
        } catch {
            return nil
        }
    }

    private static func namesMethod(_ node: NodeReference) -> Bool {
        var current = node
        while current.kind == .global, let first = current.children.first {
            current = first
        }
        return current.kind == .methodDescriptor || current.kind == .dispatchThunk
    }
}
