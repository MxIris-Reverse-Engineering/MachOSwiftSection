import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
import Demangling
@_spi(Internals) import MachOAddressResolution
import SwiftSectionFixtureSupport
import SwiftSectionTestingSupport
@testable import SwiftThunkAnalysis

/// The descriptors `swift_getAssociatedTypeWitness` takes, recognized in an
/// image that has no symbol for them: a protocol's requirements base and
/// one of its associated type requirements, read from the protocol
/// descriptors of the image itself.
///
/// The image is ``RuntimeBuiltProbe``'s stripped copy, whose internal
/// `ProbeKey` and `ProbeReference` lost every descriptor symbol to
/// `strip -x`; the library as compiled keeps them and is the oracle for
/// what each address is.
@Suite(ExclusiveImageAccess(RuntimeBuiltProbe.moduleName))
struct StrippedProtocolDescriptorTests {
    // MARK: - Fixture reading

    /// Where one of the probe's protocols keeps its requirements: its
    /// requirements base, each associated type requirement by member name,
    /// and every other requirement.
    private struct ProtocolRequirementAddresses {
        var requirementsBase: UInt64
        var associatedTypes: [String: UInt64]
        var otherRequirements: [(address: UInt64, kind: ProtocolRequirementKind?)]
        var descriptor: UInt64
    }

    /// The requirement addresses of the probe's protocol `protocolName`, read
    /// from its descriptor in the stripped copy.
    private func requirementAddresses(ofProtocolNamed protocolName: String) throws -> ProtocolRequirementAddresses {
        let machOFile = try RuntimeBuiltProbe.machOFile(.stripped)
        let context = machOFile.context
        let addressSpace = ImageAddressSpace(of: machOFile)
        let descriptor = try #require(try machOFile.swift.protocolDescriptors.first { try $0.name(in: context) == protocolName }, "the probe declares no protocol \(protocolName)")
        let protocolValue = try MachOSwiftSection.Protocol(descriptor: descriptor, in: context)
        let names = try descriptor.associatedTypes(in: context)
        var associatedTypes: [String: UInt64] = [:]
        var otherRequirements: [(address: UInt64, kind: ProtocolRequirementKind?)] = []
        var associatedTypeIndex = 0
        for requirement in protocolValue.requirements {
            let address = try #require(addressSpace.address(forOffset: requirement.offset))
            if requirement.layout.flags.kind == .associatedTypeAccessFunction {
                associatedTypes[names[associatedTypeIndex]] = address
                associatedTypeIndex += 1
            } else {
                otherRequirements.append((address, requirement.layout.flags.kind))
            }
        }
        return ProtocolRequirementAddresses(
            requirementsBase: try #require(protocolValue.baseRequirement.flatMap { addressSpace.address(forOffset: $0.offset) }),
            associatedTypes: associatedTypes,
            otherRequirements: otherRequirements,
            descriptor: try #require(addressSpace.address(forOffset: descriptor.offset))
        )
    }

    /// The probe's own requirements base and associated type descriptor
    /// symbols in the library as compiled, by address.
    private func compiledDescriptorSymbols() throws -> [UInt64: ThunkBoundDataSymbol] {
        let machOFile = try RuntimeBuiltProbe.machOFile(.unstripped)
        let addressSpace = ImageAddressSpace(of: machOFile)
        var symbolsByAddress: [UInt64: ThunkBoundDataSymbol] = [:]
        // A debug-map entry carries the value 0 under the name it describes.
        for symbol in machOFile.symbols where symbol.nlist.flags?.stab == nil && symbol.name.contains(RuntimeBuiltProbe.moduleName) {
            guard let dataSymbol = MachOThunkEnvironment.dataSymbol(named: symbol.name),
                  dataSymbol.kind == .associatedTypeDescriptor || dataSymbol.kind == .protocolRequirementsBaseDescriptor,
                  let address = addressSpace.address(forSymbolValue: symbol.offset)
            else { continue }
            symbolsByAddress[address] = dataSymbol
        }
        return symbolsByAddress
    }

    private func withoutLeadingUnderscore(_ name: String) -> String {
        name.hasPrefix("_") ? String(name.dropFirst()) : name
    }

    // MARK: - The environment

    /// Every requirements base and associated type descriptor the library
    /// as compiled has a symbol for is, in the stripped copy, recognized at
    /// the same address as the same symbol: the protocol descriptor names
    /// the protocol, its associated type name list the member.
    @Test func strippedAssociatedTypeDescriptorIsRecognizedByItsProtocolRequirement() throws {
        let compiled = try compiledDescriptorSymbols()
        // `ProbeKey`'s base, `Identifier` and `Value`; `ProbeReference`'s
        // base and `Value`.
        #expect(compiled.values.filter { $0.kind == .protocolRequirementsBaseDescriptor }.count == 2)
        #expect(compiled.values.compactMap { ProtocolDescriptorSymbols.associatedType(ofDescriptorNamed: $0.name)?.name }.sorted() == ["Identifier", "Value", "Value"])

        let stripped = try RuntimeBuiltProbe.machOFile(.stripped)
        let strippedSymbolNames = Set(stripped.symbols.map(\.name))
        #expect(compiled.values.allSatisfy { !strippedSymbolNames.contains($0.name) }, "the stripped copy still names a descriptor")

        let environment = MachOThunkEnvironment(machO: stripped)
        for (address, symbol) in compiled {
            let recognized = environment.dataSymbol(at: address)
            #expect(recognized?.kind == symbol.kind, "\(symbol.name) at 0x\(String(address, radix: 16))")
            #expect(recognized.map { withoutLeadingUnderscore($0.name) } == withoutLeadingUnderscore(symbol.name), "at 0x\(String(address, radix: 16))")
        }
    }

    /// Only the two kinds `swift_getAssociatedTypeWitness` takes are
    /// recognized: a protocol's other requirements — a method, a getter, an
    /// associated conformance — its descriptor, and an address inside an
    /// associated type requirement are none.
    @Test func addressInsideARequirementOfAnotherKindIsNotRecognized() throws {
        let probeKey = try requirementAddresses(ofProtocolNamed: "ProbeKey")
        let kinds = Set(probeKey.otherRequirements.compactMap(\.kind))
        #expect(kinds.isSuperset(of: [.method, .getter, .associatedConformanceAccessFunction]), "\(kinds)")

        let environment = MachOThunkEnvironment(machO: try RuntimeBuiltProbe.machOFile(.stripped))
        for requirement in probeKey.otherRequirements {
            #expect(environment.dataSymbol(at: requirement.address) == nil, "\(String(describing: requirement.kind)) at 0x\(String(requirement.address, radix: 16))")
        }
        #expect(environment.dataSymbol(at: probeKey.descriptor) == nil)
        let value = try #require(probeKey.associatedTypes["Value"])
        #expect(environment.dataSymbol(at: value + 4) == nil)
        // The control: the requirement itself is recognized.
        #expect(environment.dataSymbol(at: value)?.kind == .associatedTypeDescriptor)
    }

    /// `swift_getAssociatedTypeWitness` with a requirements base of one
    /// protocol and an associated type descriptor of another — both
    /// recognized, neither named by a symbol — reads nothing; the two of
    /// one protocol read the member.
    @Test func requirementBaseOfAnotherProtocolStaysUnrecognized() throws {
        let probeKey = try requirementAddresses(ofProtocolNamed: "ProbeKey")
        let probeReference = try requirementAddresses(ofProtocolNamed: "ProbeReference")
        let keyValue = try #require(probeKey.associatedTypes["Value"])
        let referenceValue = try #require(probeReference.associatedTypes["Value"])
        let environment = ProbeImageEnvironment(image: MachOThunkEnvironment(machO: try RuntimeBuiltProbe.machOFile(.stripped)))

        #expect(evaluated(requirementsBase: probeReference.requirementsBase, descriptor: keyValue, in: environment) == nil)
        #expect(evaluated(requirementsBase: probeKey.requirementsBase, descriptor: referenceValue, in: environment) == nil)
        #expect(evaluated(requirementsBase: keyValue, descriptor: probeKey.requirementsBase, in: environment) == nil)

        let read = try #require(evaluated(requirementsBase: probeReference.requirementsBase, descriptor: referenceValue, in: environment))
        guard case .associatedType(of: .argument(index: 0), descriptor: .address(referenceValue, let symbolName)) = read else {
            Issue.record("read \(read)")
            return
        }
        #expect(ProtocolDescriptorSymbols.associatedType(ofDescriptorNamed: symbolName)?.name == "Value")
    }

    /// The stripped copy's environment for the image's addresses, and one
    /// call target: `swift_getAssociatedTypeWitness`, outside the image.
    private struct ProbeImageEnvironment: ThunkEvaluationEnvironment {
        static let associatedTypeWitness: UInt64 = 0x7F00_0000_0000

        let image: MachOThunkEnvironment

        func callee(at address: UInt64) -> ThunkCallee { address == Self.associatedTypeWitness ? .associatedTypeWitness : .unknown }
        func pointer(at address: UInt64) -> UInt64? { nil }
        func slotSymbolName(at address: UInt64) -> String? { nil }
        func dataSymbol(at address: UInt64) -> ThunkBoundDataSymbol? { image.dataSymbol(at: address) }
    }

    /// What `swift_getAssociatedTypeWitness` yields for the owner's first
    /// argument with `requirementsBase` in `x3` and `descriptor` in `x4`,
    /// each reached with `adrp` / `add` as a thunk reaches its own image's.
    private func evaluated(requirementsBase: UInt64, descriptor: UInt64, in environment: ProbeImageEnvironment) -> ThunkTypeExpression? {
        let operations: [ThunkOperation] = [
            .loadPairFromMemory(first: ThunkRegister(number: 2), second: ThunkRegister(number: 1), base: ThunkRegister(number: 0), displacement: 0, adjustsBase: false),
            .materializePageAddress(destination: ThunkRegister(number: 3), pageBaseAddress: requirementsBase & ~0xFFF),
            .addImmediate(destination: ThunkRegister(number: 3), source: ThunkRegister(number: 3), addend: Int64(requirementsBase & 0xFFF)),
            .materializePageAddress(destination: ThunkRegister(number: 4), pageBaseAddress: descriptor & ~0xFFF),
            .addImmediate(destination: ThunkRegister(number: 4), source: ThunkRegister(number: 4), addend: Int64(descriptor & 0xFFF)),
            .moveImmediate(destination: ThunkRegister(number: 0), value: 0xFF),
            .call(target: ProbeImageEnvironment.associatedTypeWitness),
            .returnFromFunction,
        ]
        let instructions = operations.enumerated().map { index, operation in
            ThunkInstruction(address: 0x1000 + UInt64(index * 4), operation: operation, mnemonic: "test")
        }
        var evaluator = ThunkTypeEvaluator(environment: environment, instructions: instructions)
        return evaluator.run(policy: .assumeConditionFalse).result
    }

    // MARK: - The index and the names

    /// The names pair with the associated type requirements in table
    /// order, the other requirements in between taking none; the slot
    /// before the table is the requirements base.
    @Test func associatedTypeNamesPairWithTheirRequirementsInTableOrder() {
        let index = ProtocolRequirementDescriptorIndex(protocols: [
            .init(
                protocolDescriptorOffset: 0x80,
                requirementsBaseOffset: 0xF8,
                requirements: [(0x100, .associatedConformanceAccessFunction), (0x108, .associatedTypeAccessFunction), (0x110, .getter), (0x118, .associatedTypeAccessFunction), (0x120, nil)],
                associatedTypeNames: ["Identifier", "Value"]
            ),
        ])
        #expect(index.descriptor(atOffset: 0xF8) == .requirementsBase(protocolDescriptorOffset: 0x80))
        #expect(index.descriptor(atOffset: 0x108) == .associatedType(protocolDescriptorOffset: 0x80, memberName: "Identifier"))
        #expect(index.descriptor(atOffset: 0x118) == .associatedType(protocolDescriptorOffset: 0x80, memberName: "Value"))
        for offset in [0x80, 0x100, 0x10C, 0x110, 0x120, 0x128] {
            #expect(index.descriptor(atOffset: offset) == nil, "0x\(String(offset, radix: 16))")
        }
    }

    /// Names that do not pair up one to one with the requirements name no
    /// member — which goes with which would be a guess — and neither does a
    /// list that cannot be read or a name the runtime escapes; an offset
    /// two protocols claim is neither's.
    @Test func associatedTypeNamesThatDoNotPairUpNameNothing() {
        let requirements: [(offset: Int, kind: ProtocolRequirementKind?)] = [(0x100, .associatedTypeAccessFunction), (0x108, .associatedTypeAccessFunction)]
        let cases: [(String, [String]?)] = [
            ("one name too few", ["Value"]),
            ("one name too many", ["Value", "Other", "Third"]),
            ("no list", nil),
        ]
        for (description, names) in cases {
            let index = ProtocolRequirementDescriptorIndex(protocols: [
                .init(protocolDescriptorOffset: 0x80, requirementsBaseOffset: 0xF8, requirements: requirements, associatedTypeNames: names),
            ])
            #expect(index.descriptor(atOffset: 0x100) == nil, "\(description)")
            #expect(index.descriptor(atOffset: 0x108) == nil, "\(description)")
            #expect(index.descriptor(atOffset: 0xF8) == .requirementsBase(protocolDescriptorOffset: 0x80), "\(description)")
        }

        let escaped = ProtocolRequirementDescriptorIndex(protocols: [
            .init(protocolDescriptorOffset: 0x80, requirementsBaseOffset: 0xF8, requirements: requirements, associatedTypeNames: ["Value", "`raw name`"]),
        ])
        #expect(escaped.descriptor(atOffset: 0x100) == .associatedType(protocolDescriptorOffset: 0x80, memberName: "Value"))
        #expect(escaped.descriptor(atOffset: 0x108) == nil)

        let overlapping = ProtocolRequirementDescriptorIndex(protocols: [
            .init(protocolDescriptorOffset: 0x80, requirementsBaseOffset: 0xF8, requirements: requirements, associatedTypeNames: ["Value", "Other"]),
            .init(protocolDescriptorOffset: 0x200, requirementsBaseOffset: 0x108, requirements: [(0x110, .associatedTypeAccessFunction)], associatedTypeNames: ["Element"]),
        ])
        #expect(overlapping.descriptor(atOffset: 0x108) == nil)
        #expect(overlapping.descriptor(atOffset: 0x100) == .associatedType(protocolDescriptorOffset: 0x80, memberName: "Value"))
        #expect(overlapping.descriptor(atOffset: 0x110) == .associatedType(protocolDescriptorOffset: 0x200, memberName: "Element"))
    }

    /// The names spelled for a protocol node are the compiler's own symbols:
    /// `AsyncSequence`'s requirements base and `Element` descriptor, as the
    /// Concurrency library exports them, and the same names read back.
    @Test func spelledNamesAreTheCompilersSymbols() async throws {
        let protocolType = try #require(ProtocolDescriptorSymbols.protocolType(ofRequirementsBaseDescriptorNamed: "_$sSciTL"))
        let requirementsBase = try #require(ProtocolDescriptorSymbols.requirementsBaseDescriptorSymbolName(ofProtocol: protocolType))
        #expect(withoutLeadingUnderscore(requirementsBase) == "$sSciTL")
        let element = try #require(ProtocolDescriptorSymbols.associatedTypeDescriptorSymbolName(memberNamed: "Element", ofProtocol: protocolType))
        #expect(withoutLeadingUnderscore(element) == "$s7ElementSciTl")

        // `Swift.Int`: a type, but no protocol.
        let notAProtocol = try await demangleAsNode("$sSiD")
        #expect(notAProtocol.kind == .type)
        #expect(ProtocolDescriptorSymbols.requirementsBaseDescriptorSymbolName(ofProtocol: notAProtocol) == nil)
        #expect(ProtocolDescriptorSymbols.associatedTypeDescriptorSymbolName(memberNamed: "Element", ofProtocol: notAProtocol) == nil)
        #expect(ProtocolDescriptorSymbols.associatedTypeDescriptorSymbolName(memberNamed: "", ofProtocol: protocolType) == nil)
    }
}
