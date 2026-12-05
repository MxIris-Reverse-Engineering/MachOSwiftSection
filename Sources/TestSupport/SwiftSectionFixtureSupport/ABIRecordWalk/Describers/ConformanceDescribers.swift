import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A protocol conformance descriptor: the protocol, the conforming type
    /// and the witness table pattern it names, with the `ProtocolConformance`
    /// read from it — the trailing objects its flags announce.
    func describe(_ descriptor: ProtocolConformanceDescriptor) -> ABIRecord {
        makeRecord("ProtocolConformanceDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            // `layout.typeReference` is a raw relative offset, which moves with
            // the image's layout; the resolved type reference stands for it.
            record.bits("layout.flags") { descriptor.layout.flags.rawValue }
            record.field("protocolDescriptor") {
                crossImageReferenceValue(try descriptor.protocolDescriptor(in: context)) { $0.offset }
            }
            record.value("typeReference") { descriptor.typeReference.map(typeReferenceKindName) }
            record.field("resolvedTypeReference") {
                resolvedTypeReferenceValue(try descriptor.resolvedTypeReference(in: context))
            }
            record.child { describe(descriptor.layout.flags) }
            record.child { try descriptor.witnessTablePattern(in: context).map { describe($0) } }
            record.child { describe(try ProtocolConformance(descriptor: descriptor, in: context)) }
        }
    }

    /// A conformance as read from its descriptor: what the descriptor points
    /// at, and every trailing object.
    func describe(_ conformance: ProtocolConformance) -> ABIRecord {
        makeRecord("ProtocolConformance", at: conformance.descriptor.offset) { record in
            record.position("descriptor") { conformance.descriptor.offset }
            record.bits("flags") { conformance.flags.rawValue }
            record.field("protocol") { crossImageReferenceValue(conformance.protocol) { $0.offset } }
            record.field("typeReference") { resolvedTypeReferenceValue(conformance.typeReference) }
            record.position("witnessTablePattern") { conformance.witnessTablePattern?.offset }
            record.field("retroactiveContextDescriptor") {
                crossImageReferenceValue(conformance.retroactiveContextDescriptor) { $0.contextDescriptor.offset }
            }
            record.value("readsTheSameFromItsDescriptor") {
                let reread = try ProtocolConformance(descriptor: conformance.descriptor, in: context)
                return reread.conditionalRequirements.map(\.offset) == conformance.conditionalRequirements.map(\.offset)
                    && reread.resilientWitnesses.map(\.offset) == conformance.resilientWitnesses.map(\.offset)
                    && reread.witnessTablePattern?.offset == conformance.witnessTablePattern?.offset
                    && reread.genericWitnessTable?.offset == conformance.genericWitnessTable?.offset
                    && reread.globalActorReference?.offset == conformance.globalActorReference?.offset
            }
            record.value("conditionalRequirements") {
                conformance.conditionalRequirements.map { requirementDescriptor in
                    ABIRecordValue.record(genericRequirementSummary(requirementDescriptor))
                }
            }
            record.value("conditionalPackShapeDescriptors") {
                conformance.conditionalPackShapeDescriptors.map { packShapeDescriptor in
                    ABIRecordValue.record(makeRecord("GenericPackShapeDescriptor", at: packShapeDescriptor.offset) { packShapeRecord in
                        packShapeRecord.layout { packShapeDescriptor.layout }
                    })
                }
            }
            record.child { conformance.resilientWitnessesHeader.map { describe($0) } }
            record.children { conformance.resilientWitnesses.map { describe($0) } }
            record.child { conformance.genericWitnessTable.map { describe($0) } }
            record.child { conformance.globalActorReference.map { describe($0) } }
        }
    }

    func describe(_ flags: ProtocolConformanceFlags) -> ABIRecord {
        makeRecord("ProtocolConformanceFlags", at: nil) { record in
            record.bits("rawValue") { flags.rawValue }
            record.described("typeReferenceKind") { flags.typeReferenceKind }
            record.value("isRetroactive") { flags.isRetroactive }
            record.value("isSynthesizedNonUnique") { flags.isSynthesizedNonUnique }
            record.value("isConformanceOfProtocol") { flags.isConformanceOfProtocol }
            record.value("hasGlobalActorIsolation") { flags.hasGlobalActorIsolation }
            record.value("hasNonDefaultSerialExecutorIsIsolatingCurrentContext") { flags.hasNonDefaultSerialExecutorIsIsolatingCurrentContext }
            record.value("hasResilientWitnesses") { flags.hasResilientWitnesses }
            record.value("hasGenericWitnessTable") { flags.hasGenericWitnessTable }
            record.value("numConditionalRequirements") { flags.numConditionalRequirements }
            record.value("numConditionalPackShapeDescriptors") { flags.numConditionalPackShapeDescriptors }
            record.value("rebuildsFromRawValue") { ProtocolConformanceFlags(rawValue: flags.rawValue) == flags }
        }
    }

    /// The witness table pattern a conformance descriptor points at; its
    /// first word points back at the descriptor.
    func describe(_ witnessTable: ProtocolWitnessTable) -> ABIRecord {
        makeRecord("ProtocolWitnessTable", at: witnessTable.offset) { record in
            record.position("offset") { witnessTable.offset }
            // `layout.descriptor` is an absolute pointer back at the
            // conformance descriptor, which the mirror leaves out. The walk
            // does not follow it: `witnessTablePattern(in:)` reads a null
            // relative pointer as a table at the descriptor's own field, and
            // following that table's first word through a `MachOImage`
            // dereferences null.
            record.layout { witnessTable.layout }
        }
    }

    func describe(_ header: ResilientWitnessesHeader) -> ABIRecord {
        makeRecord("ResilientWitnessesHeader", at: header.offset) { record in
            record.position("offset") { header.offset }
            record.layout { header.layout }
        }
    }

    /// One resilient witness: the requirement it satisfies — in this image or
    /// another — and the implementation it supplies.
    func describe(_ witness: ResilientWitness) -> ABIRecord {
        makeRecord("ResilientWitness", at: witness.offset) { record in
            record.position("offset") { witness.offset }
            record.layout { witness.layout }
            record.field("requirement") { crossImageReferenceValue(try witness.requirement(in: context)) { $0.offset } }
            record.position("implementationOffset") { witness.implementationOffset }
            record.position("implementationAddress") { try witness.implementationAddress(in: context) }
            // The address spelled in hex; read back as a position so the
            // snapshot names it instead of pinning the number.
            record.position("implementationAddressString") {
                witness.implementationAddressString(in: machO).flatMap { Int($0, radix: 16) }
            }
        }
    }

    func describe(_ genericWitnessTable: GenericWitnessTable) -> ABIRecord {
        makeRecord("GenericWitnessTable", at: genericWitnessTable.offset) { record in
            record.position("offset") { genericWitnessTable.offset }
            record.layout { genericWitnessTable.layout }
            record.position("layout.instantiator") { genericWitnessTable.resolvedDirectOffset(from: \.instantiator) }
            record.position("layout.privateData") { genericWitnessTable.resolvedDirectOffset(from: \.privateData) }
        }
    }

    /// The global actor a conformance is isolated to: the actor type's
    /// mangled name and its conformance to `GlobalActor`.
    func describe(_ reference: GlobalActorReference) -> ABIRecord {
        makeRecord("GlobalActorReference", at: reference.offset) { record in
            record.position("offset") { reference.offset }
            // `layout.conformance` is a relative offset whose low bit marks
            // an indirect reference; spelled as the position it leads to.
            record.position("layout.conformance") {
                let relativeOffset = Int(reference.layout.conformance)
                guard relativeOffset != 0 else { return nil }
                return reference.offset(of: \.conformance) + (relativeOffset & ~1)
            }
            record.value("layout.conformanceIsIndirect") { reference.layout.conformance & 1 != 0 }
            record.value("typeName") { describe(try reference.typeName(in: context)) }
        }
    }

    // MARK: - Type references

    func typeReferenceKindName(_ typeReference: TypeReference) -> String {
        switch typeReference {
        case .directTypeDescriptor: return "directTypeDescriptor"
        case .indirectTypeDescriptor: return "indirectTypeDescriptor"
        case .directObjCClassName: return "directObjCClassName"
        case .indirectObjCClass: return "indirectObjCClass"
        }
    }

    /// The conforming type a conformance names, as the kind of reference
    /// and what it leads to.
    func resolvedTypeReferenceValue(_ typeReference: ResolvedTypeReference) -> ABIRecordValue {
        switch typeReference {
        case .directTypeDescriptor(let wrapper):
            return .list([.text("directTypeDescriptor"), wrapper.map { .position($0.contextDescriptor.offset) } ?? .absent])
        case .indirectTypeDescriptor(let reference):
            return .list([.text("indirectTypeDescriptor"), crossImageReferenceValue(reference) { $0.contextDescriptor.offset }])
        case .directObjCClassName(let name):
            return .list([.text("directObjCClassName"), name.map { .text($0) } ?? .absent])
        case .indirectObjCClass(let reference):
            return .list([.text("indirectObjCClass"), crossImageReferenceValue(reference) { $0.offset }])
        }
    }
}
