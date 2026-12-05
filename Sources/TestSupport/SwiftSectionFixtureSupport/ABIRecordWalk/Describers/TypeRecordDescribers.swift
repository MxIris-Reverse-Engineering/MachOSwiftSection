import Foundation
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// The sections that register the image's types with the runtime.
    private static var typeMetadataRecordSections: [MachOSwiftSectionName] { [.__swift5_types, .__swift5_types2] }

    /// The `__swift5_types` / `__swift5_types2` records that point at the
    /// type descriptor at `descriptorOffset` — one, for every type the image
    /// registers. The family lists descriptors through these records, so
    /// each record is described under the descriptor it leads to.
    func describeTypeMetadataRecords(targetingDescriptorAt descriptorOffset: Int) throws -> [ABIRecord] {
        var records: [ABIRecord] = []
        for sectionName in Self.typeMetadataRecordSections {
            guard let sectionRecords = try typeMetadataRecords(in: sectionName) else { continue }
            for typeMetadataRecord in sectionRecords {
                guard try targetOffset(of: typeMetadataRecord) == descriptorOffset else { continue }
                records.append(describe(typeMetadataRecord, inSection: sectionName.rawValue))
            }
        }
        return records
    }

    func describe(_ typeMetadataRecord: TypeMetadataRecord, inSection sectionName: String) -> ABIRecord {
        noteRecordStart(typeMetadataRecord.offset, inSection: sectionName)
        return makeRecord("TypeMetadataRecord", at: typeMetadataRecord.offset) { record in
            record.position("offset") { typeMetadataRecord.offset }
            record.layout { typeMetadataRecord.layout }
            record.described("typeKind") { typeMetadataRecord.typeKind }
            record.position("contextDescriptor") { try typeMetadataRecord.contextDescriptor(in: context)?.contextDescriptor.offset }
            record.child {
                let fieldOffset = typeMetadataRecord.offset(of: \.nominalTypeDescriptor)
                let relativeOffset = typeMetadataRecord.layout.nominalTypeDescriptor.relativeOffset
                return describe(
                    TypeReference.forKind(typeMetadataRecord.typeKind, at: relativeOffset),
                    kind: typeMetadataRecord.typeKind,
                    relativeOffset: relativeOffset,
                    fieldOffset: fieldOffset
                )
            }
        }
    }

    /// The reference a type metadata record holds, read the way the runtime
    /// reads it: the arm for the record's kind (`TypeReference.forKind(_:at:)`)
    /// resolved at the record's field.
    func describe(_ reference: TypeReference, kind: TypeReferenceKind, relativeOffset: RelativeOffset, fieldOffset: Int) -> ABIRecord {
        makeRecord("TypeReference", at: nil) { record in
            record.described("arm") { Self.armName(of: reference) }
            record.value("forKind picks the same arm") {
                Self.armName(of: TypeReference.forKind(kind, at: relativeOffset)) == Self.armName(of: reference)
            }
            record.field("resolve") {
                switch try reference.resolve(at: fieldOffset, in: context) {
                case .directTypeDescriptor(let descriptor):
                    return descriptor.map { .position($0.contextDescriptor.offset) } ?? .absent
                case .indirectTypeDescriptor(let descriptor):
                    return referenceValueAcrossImages(descriptor) { $0.contextDescriptor.offset }
                case .directObjCClassName(let name):
                    return name.abiRecordValue
                case .indirectObjCClass(let classMetadata):
                    return referenceValueAcrossImages(classMetadata) { $0.offset }
                }
            }
        }
    }

    private static func armName(of reference: TypeReference) -> String {
        switch reference {
        case .directTypeDescriptor: return "directTypeDescriptor"
        case .indirectTypeDescriptor: return "indirectTypeDescriptor"
        case .directObjCClassName: return "directObjCClassName"
        case .indirectObjCClass: return "indirectObjCClass"
        }
    }

    /// Every record of `section`, or `nil` when the image has no such
    /// section — `__swift5_types2` is optional, as the readers treat it.
    private func typeMetadataRecords(in section: MachOSwiftSectionName) throws -> [TypeMetadataRecord]? {
        // `__swift5_types` must be there; a missing one is the reader's error.
        let isOptional = section != .__swift5_types
        guard let (sectionOffset, sectionSize) = try sectionOffsetAndSize(of: section, isOptional: isOptional) else {
            return nil
        }
        return try context.readWrapperElements(
            at: try context.addressFromOffset(sectionOffset),
            numberOfElements: sectionSize / TypeMetadataRecord.layoutSize
        )
    }

    /// Where a section starts in the reader's offsets, computed as the
    /// readers compute it (`MachOFile.Swift` / `MachOImage.Swift`).
    private func sectionOffsetAndSize(of section: MachOSwiftSectionName, isOptional: Bool) throws -> (offset: Int, size: Int)? {
        if let file = machO.asMachOFile {
            let found: any SectionProtocol
            do {
                found = try file.section(for: section)
            } catch where isOptional {
                return nil
            }
            if let cache = file.cache {
                return (found.address - Int(cache.mainCacheHeader.sharedRegionStart), found.size)
            }
            return (found.offset, found.size)
        }
        if let image = machO.asMachOImage {
            let found: any SectionProtocol
            do {
                found = try image.section(for: section)
            } catch where isOptional {
                return nil
            }
            let slide = try required(image.vmaddrSlide)
            let start = try required(UnsafeRawPointer(bitPattern: found.address + slide))
            return (image.ptr.distance(to: start), found.size)
        }
        return nil
    }

    /// The offset of the descriptor a record points at. A direct record
    /// points at it by relative offset; an indirect one is resolved.
    private func targetOffset(of typeMetadataRecord: TypeMetadataRecord) throws -> Int? {
        switch typeMetadataRecord.typeKind {
        case .directTypeDescriptor:
            return typeMetadataRecord.offset(of: \.nominalTypeDescriptor) + Int(typeMetadataRecord.layout.nominalTypeDescriptor.relativeOffset)
        case .indirectTypeDescriptor:
            return try typeMetadataRecord.contextDescriptor(in: context)?.contextDescriptor.offset
        case .directObjCClassName, .indirectObjCClass:
            return nil
        }
    }
}
