import Foundation
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection

// The runtime metadata of the fixture's types, read through the loaded
// image (see `walkRuntimeMetadata()`). A metadata's offset is written as
// `runtimePlace(ofOffset:)`: the runtime allocates some metadata on the
// heap, whose address moves from run to run.

extension ABIRecordWalker {
    /// One type's accessor, called with a blocking request for complete
    /// metadata.
    func describe(_ accessor: MetadataAccessorFunction, typeName: String, descriptorOffset: Int) -> ABIRecord {
        makeRecord("MetadataAccessorFunction", at: nil, label: typeName) { record in
            record.position("descriptor") { descriptorOffset }
            record.child { describe(try accessor.callAsFunction(request: MetadataRequest())) }
            record.value("answersTheSameMetadataAgain") {
                let first = try accessor.callAsFunction(request: MetadataRequest())
                let second = try accessor.callAsFunction(request: .completeAndBlocking)
                return first.value.address == second.value.address
            }
        }
    }

    func describe(_ response: MetadataResponse) -> ABIRecord {
        makeRecord("MetadataResponse", at: nil) { record in
            record.described("state") { response.state }
            record.field("value") { runtimePlace(ofAddress: response.value.address) }
            record.child { describe(try response.value.resolve(in: context)) }
        }
    }

    /// A metadata by its kind, with the record of that kind as a child.
    func describe(_ wrapper: MetadataWrapper) -> ABIRecord {
        makeRecord("MetadataWrapper", at: nil) { record in
            record.value("case") { metadataWrapperCaseName(wrapper) }
            record.field("anyMetadata.offset") { runtimePlace(ofOffset: wrapper.anyMetadata.offset) }
            record.described("anyMetadata.kind") { wrapper.anyMetadata.kind }
            record.field("valueWitnessTable") { runtimePlace(ofOffset: try wrapper.valueWitnessTable(in: context).offset) }
            record.value("resolvedAgain") {
                metadataWrapperCaseName(try MetadataWrapper.resolve(at: context.addressFromOffset(wrapper.anyMetadata.offset), in: context))
            }
            record.child {
                switch wrapper {
                case .struct(let metadata):
                    return describe(metadata)
                case .enum(let metadata),
                     .optional(let metadata):
                    return describe(metadata)
                case .class(let metadata):
                    return describe(metadata)
                default:
                    return nil
                }
            }
        }
    }

    /// What every metadata offers, read on a value or class metadata.
    func describeMetadataProtocol<Header: TypeMetadataHeaderBaseProtocol>(_ metadata: some MetadataProtocol<Header>) -> ABIRecord {
        makeRecord("MetadataProtocol", at: nil) { record in
            record.described("kind") { metadata.kind }
            record.value("isAnyExistentialType") { metadata.isAnyExistentialType }
            record.value("asMetadataWrapper") { metadataWrapperCaseName(try metadata.asMetadataWrapper(in: context)) }
            record.field("typeContextDescriptorWrapper") {
                guard let descriptor = try metadata.typeContextDescriptorWrapper(in: context) else { return .absent }
                return .position(descriptor.typeContextDescriptor.offset)
            }
            record.value("typeLayout") { try metadata.typeLayout(in: context).debugDescription }
            record.child { describe(try metadata.asMetadata(in: context)) }
            record.child { describe(try metadata.asFullMetadata(in: context)) }
            record.child { describe(try metadata.valueWitnesses(in: context)) }
            record.child {
                guard let image = machO.asMachOImage else { return nil }
                return describeMetadataCreation(metadata.asPointerWrapper(in: image))
            }
        }
    }

    /// The members that make a metadata from a metatype, read on the
    /// metadata as the process sees it (its offset is its address).
    ///
    /// The generic parameter is named after the protocol on purpose: a
    /// protocol's static members are reached only through a conforming
    /// type, and the coverage scanner keys `MetadataProtocol.createInMachO`
    /// by the spelling of the described parameter's type.
    func describeMetadataCreation<MetadataProtocol: MachOSwiftSection.MetadataProtocol>(_ inProcessMetadata: MetadataProtocol) -> ABIRecord {
        makeRecord("MetadataProtocol.createIn", at: nil) { record in
            record.described("kind") { inProcessMetadata.kind }
            record.value("asMetatypeIsTheSameType") {
                // `asMetatype()` binds its type parameter from the result
                // alone; a class metatype keeps the pointer it was given.
                let recovered: MetatypeCarrier.Type = try inProcessMetadata.asMetatype()
                return unsafeBitCast(recovered, to: UnsafeRawPointer.self) == (try inProcessMetadata.asPointer)
            }
            record.field("createInMachO") {
                let metatype = unsafeBitCast(try inProcessMetadata.asPointer, to: Any.Type.self)
                guard let created = try MetadataProtocol.createInMachO(metatype) else { return .absent }
                guard let image = machO.asMachOImage, created.machO.ptr == image.ptr else { return .text("another image") }
                return runtimePlace(ofOffset: created.metadata.offset)
            }
            record.value("createInProcessReadsTheSameMetadata") {
                let metatype = unsafeBitCast(try inProcessMetadata.asPointer, to: Any.Type.self)
                let created = try MetadataProtocol.createInProcess(metatype)
                return created.offset == inProcessMetadata.offset && created.layout == inProcessMetadata.layout
            }
        }
    }

    func describe(_ metadata: Metadata) -> ABIRecord {
        makeRecord("Metadata", at: nil) { record in
            record.field("offset") { runtimePlace(ofOffset: metadata.offset) }
            // A class's kind word is its isa pointer: written as a kind.
            record.described("layout.kind") { MetadataKind.enumeratedMetadataKind(metadata.layout.kind) }
        }
    }

    func describe<Described: MachOSwiftSection.MetadataProtocol>(_ fullMetadata: FullMetadata<Described>) -> ABIRecord where Described.HeaderType: TypeMetadataHeaderBaseProtocol {
        makeRecord("FullMetadata", at: nil) { record in
            record.field("offset") { runtimePlace(ofOffset: fullMetadata.offset) }
            record.field("layout.header.valueWitnesses") { runtimePlace(ofAddress: fullMetadata.layout.header.valueWitnesses.address) }
            record.described("layout.metadata.kind") { MetadataKind.enumeratedMetadataKind(fullMetadata.layout.metadata.kind) }
        }
    }


    /// A layout string the fixture image holds, or none: the runtime
    /// instantiates a layout string for a type on demand, so whether one
    /// exists outside the image depends on what the process did before.
    static func fixtureLayoutString(_ place: ABIRecordValue) -> ABIRecordValue {
        if case .position = place { return place }
        return .text("none in the fixture image")
    }

    // MARK: - Headers

    func describe(_ header: TypeMetadataHeader) -> ABIRecord {
        makeRecord("TypeMetadataHeader", at: nil) { record in
            record.field("offset") { runtimePlace(ofOffset: header.offset) }
            record.field("layout.layoutString") { Self.fixtureLayoutString(runtimePlace(ofAddress: header.layout.layoutString.address)) }
            record.field("layout.valueWitnesses") { runtimePlace(ofAddress: header.layout.valueWitnesses.address) }
        }
    }

    func describe(_ header: HeapMetadataHeader) -> ABIRecord {
        makeRecord("HeapMetadataHeader", at: nil) { record in
            record.field("offset") { runtimePlace(ofOffset: header.offset) }
            record.field("layout.layoutString") { Self.fixtureLayoutString(runtimePlace(ofAddress: header.layout.layoutString.address)) }
            record.field("layout.destroy") { runtimePlace(ofAddress: header.layout.destroy.address) }
            record.field("layout.valueWitnesses") { runtimePlace(ofAddress: header.layout.valueWitnesses.address) }
        }
    }

    func describe(_ prefix: HeapMetadataHeaderPrefix) -> ABIRecord {
        makeRecord("HeapMetadataHeaderPrefix", at: nil) { record in
            record.field("offset") { runtimePlace(ofOffset: prefix.offset) }
            record.field("layout.destroy") { runtimePlace(ofAddress: prefix.layout.destroy.address) }
        }
    }

    // MARK: - Value metadata

    func describe(_ metadata: StructMetadata) -> ABIRecord {
        makeRecord("StructMetadata", at: nil) { record in
            record.field("offset") { runtimePlace(ofOffset: metadata.offset) }
            record.layout { metadata.layout }
            record.value("descriptorOffset") { StructMetadata.descriptorOffset }
            record.child { describeStructMetadataProtocol(metadata) }
            record.child { describe(try ValueMetadata.resolve(at: context.addressFromOffset(metadata.offset), in: context)) }
            record.child { describe(try TypeMetadataHeader.resolve(at: metadata.offset - TypeMetadataHeader.layoutSize, in: context)) }
            record.child { describeMetadataProtocol(metadata) }
        }
    }

    func describe(_ metadata: EnumMetadata) -> ABIRecord {
        makeRecord("EnumMetadata", at: nil) { record in
            record.field("offset") { runtimePlace(ofOffset: metadata.offset) }
            record.layout { metadata.layout }
            record.child { describeEnumMetadataProtocol(metadata) }
            record.child { describe(try ValueMetadata.resolve(at: context.addressFromOffset(metadata.offset), in: context)) }
            record.child { describe(try TypeMetadataHeader.resolve(at: metadata.offset - TypeMetadataHeader.layoutSize, in: context)) }
            record.child { describeMetadataProtocol(metadata) }
        }
    }

    func describe(_ metadata: ValueMetadata) -> ABIRecord {
        makeRecord("ValueMetadata", at: nil) { record in
            record.field("offset") { runtimePlace(ofOffset: metadata.offset) }
            record.layout { metadata.layout }
            record.child { describeValueMetadataProtocol(metadata) }
        }
    }

    func describeValueMetadataProtocol(_ metadata: some ValueMetadataProtocol) -> ABIRecord {
        makeRecord("ValueMetadataProtocol", at: nil) { record in
            record.position("descriptor") { try metadata.descriptor(in: context).contextDescriptor.offset }
        }
    }

    func describeStructMetadataProtocol(_ metadata: some StructMetadataProtocol) -> ABIRecord {
        makeRecord("StructMetadataProtocol", at: nil) { record in
            record.position("structDescriptor") { try metadata.structDescriptor(in: context).offset }
            record.value("fieldOffsets") { try metadata.fieldOffsets(in: context) }
        }
    }

    func describeEnumMetadataProtocol(_ metadata: some EnumMetadataProtocol) -> ABIRecord {
        makeRecord("EnumMetadataProtocol", at: nil) { record in
            record.position("enumDescriptor") { try metadata.enumDescriptor(in: context).offset }
            record.value("payloadSize") { try metadata.payloadSize(in: context) }
        }
    }
}

/// Receives a metatype `asMetatype()` recovers: the method takes its type
/// parameter from the result type, and a class metatype is a plain pointer
/// whatever metadata it points at.
private class MetatypeCarrier {}
