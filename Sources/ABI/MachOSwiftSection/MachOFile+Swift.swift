import Foundation
import MachOKit
import MachOBase

extension MachOFile {
    public struct Swift {
        private let machO: MachOFile

        fileprivate init(machO: MachOFile) {
            self.machO = machO
        }
    }

    public var swift: Swift { .init(machO: self) }
}

extension MachOFile.Swift: SwiftSectionRepresentable {
    public var types: [TypeContextWrapper] {
        get throws {
            try typeContextDescriptors.map { try TypeContextWrapper.forTypeContextDescriptorWrapper($0, in: machO.context) }
        }
    }

    public var protocols: [`Protocol`] {
        get throws {
            try protocolDescriptors.map { try Protocol(descriptor: $0, in: machO.context) }
        }
    }

    public var protocolConformances: [ProtocolConformance] {
        get throws {
            try protocolConformanceDescriptors.map { try ProtocolConformance(descriptor: $0, in: machO.context) }
        }
    }

    public var associatedTypes: [AssociatedType] {
        get throws {
            try associatedTypeDescriptors.map { try AssociatedType(descriptor: $0, in: machO.context) }
        }
    }

    public var builtinTypes: [BuiltinType] {
        get throws {
            try builtinTypeDescriptors.map { try BuiltinType(descriptor: $0, in: machO.context) }
        }
    }

    public var contextDescriptors: [ContextDescriptorWrapper] {
        get throws {
            let noncopyableTypes = try? _readTypeMetadataRecords(from: .__swift5_types2)
            do {
                return try _readTypeMetadataRecords(from: .__swift5_types) + noncopyableTypes
            } catch MachOSwiftSectionError.sectionNotFound where noncopyableTypes != nil {
                // An image none of whose types can be copied.
                return noncopyableTypes ?? []
            }
        }
    }

    /// Whether `__swift5_types2`, the list of the types that cannot be copied,
    /// is there and cannot be read. `contextDescriptors` has the types of the
    /// other list alone then, and does not tell.
    package var hasUnreadableSecondTypeList: Bool {
        do {
            _ = try _readTypeMetadataRecords(from: .__swift5_types2)
            return false
        } catch MachOSwiftSectionError.sectionNotFound {
            return false
        } catch {
            return true
        }
    }

    public var typeContextDescriptors: [TypeContextDescriptorWrapper] {
        get throws {
            return try contextDescriptors.compactMap { $0.typeContextDescriptorWrapper }
        }
    }

    public var protocolDescriptors: [ProtocolDescriptor] {
        get throws {
            return try _readProtocolRecords(from: .__swift5_protos)
        }
    }

    public var protocolConformanceDescriptors: [ProtocolConformanceDescriptor] {
        get throws {
            return try _readRelativeDescriptors(from: .__swift5_proto)
        }
    }

    public var associatedTypeDescriptors: [AssociatedTypeDescriptor] {
        get throws {
            return try _readDescriptors(from: .__swift5_assocty)
        }
    }

    public var builtinTypeDescriptors: [BuiltinTypeDescriptor] {
        get throws {
            return try _readDescriptors(from: .__swift5_builtin)
        }
    }

    public var multiPayloadEnumDescriptors: [MultiPayloadEnumDescriptor] {
        get throws {
            return try _readDescriptors(from: .__swift5_mpenum)
        }
    }

    /// The `__swift5_capture` records: one per closure context or box the
    /// module emits, describing what it captures and how the runtime
    /// recovers generic metadata from it.
    public var captureDescriptors: [CaptureDescriptor] {
        get throws {
            return try _readDescriptors(from: .__swift5_capture)
        }
    }

    /// The `__swift5_fieldmd` records, every one the image emits — including
    /// those no type descriptor points at: a Swift-declared `@objc`
    /// protocol's, which is the only Swift metadata such a protocol gets.
    ///
    /// Throws `MachOSwiftSectionError.sectionNotFound` when the image was
    /// built without reflection metadata.
    public var fieldDescriptors: [FieldDescriptor] {
        get throws {
            return try _readDescriptors(from: .__swift5_fieldmd)
        }
    }

    /// The `__swift5_acfuncs` records: functions the runtime can find again
    /// by string key and call through a fully abstracted entry point
    /// (distributed actor targets, today).
    ///
    /// Throws `MachOSwiftSectionError.sectionNotFound` when the image emits
    /// no such section, which is the common case — a module only gets one if
    /// something in it needs dynamic lookup.
    public var accessibleFunctionRecords: [AccessibleFunctionRecord] {
        get throws {
            return try _readFixedSizeRecords(from: .__swift5_acfuncs)
        }
    }
}

extension MachOFile.Swift {
    private func _sectionOffsetAndSize(of swiftMachOSection: MachOSwiftSectionName) throws -> (offset: Int, size: Int) {
        let section = try machO.section(for: swiftMachOSection)
        // The header's fields are unsigned, and a damaged one can hold what no
        // `Int` does; `section.address` and `section.size` trap there.
        let start = if let cache = machO.cache {
            section.unsignedAddress &- cache.mainCacheHeader.sharedRegionStart
        } else {
            section.unsignedOffset
        }
        guard let offset = Int(exactly: start),
              let size = Int(exactly: section.unsignedSize),
              !offset.addingReportingOverflow(size).overflow
        else {
            throw MachOSwiftSectionError.sectionOutOfRange(section: swiftMachOSection, offset: start, size: section.unsignedSize)
        }
        return (offset, size)
    }

    private func _readDescriptors<Descriptor: TopLevelDescriptor>(from swiftMachOSection: MachOSwiftSectionName) throws -> [Descriptor] {
        let (offset, size) = try _sectionOffsetAndSize(of: swiftMachOSection)
        var descriptors: [Descriptor] = []
        var currentOffset = offset
        let endOffset = offset + size
        while currentOffset < endOffset {
            let descriptor: Descriptor = try machO.readWrapperElement(offset: currentOffset)
            currentOffset += descriptor.actualSize
            descriptors.append(descriptor)
        }
        return descriptors
    }

    private func _readRelativeDescriptors<Descriptor: Resolvable>(from swiftMachOSection: MachOSwiftSectionName) throws -> [Descriptor] {
        let (offset, size) = try _sectionOffsetAndSize(of: swiftMachOSection)
        let pointerSize: Int = MemoryLayout<RelativeDirectPointer<Descriptor>>.size
        let data: [AnyLocatableLayoutWrapper<RelativeDirectPointer<Descriptor>>] = try machO.readWrapperElements(offset: offset, numberOfElements: size / pointerSize)
        return try data.map { try $0.layout.resolve(at: $0.offset, in: machO.context) }
    }

    private func _readTypeMetadataRecords(from swiftMachOSection: MachOSwiftSectionName) throws -> [ContextDescriptorWrapper] {
        let (offset, size) = try _sectionOffsetAndSize(of: swiftMachOSection)
        let recordSize = TypeMetadataRecord.layoutSize
        let records: [TypeMetadataRecord] = try machO.readWrapperElements(offset: offset, numberOfElements: size / recordSize)
        return try records.compactMap { try $0.contextDescriptor(in: machO.context) }
    }

    private func _readProtocolRecords(from swiftMachOSection: MachOSwiftSectionName) throws -> [ProtocolDescriptor] {
        let (offset, size) = try _sectionOffsetAndSize(of: swiftMachOSection)
        let recordSize = ProtocolRecord.layoutSize
        let records: [ProtocolRecord] = try machO.readWrapperElements(offset: offset, numberOfElements: size / recordSize)
        return try records.compactMap { try $0.protocolDescriptor(in: machO.context) }
    }

    /// Reads a section that is a flat, gapless array of fixed-size records —
    /// the record itself, not a relative pointer to one.
    private func _readFixedSizeRecords<Record: ResolvableLocatableLayoutWrapper>(from swiftMachOSection: MachOSwiftSectionName) throws -> [Record] {
        let (offset, size) = try _sectionOffsetAndSize(of: swiftMachOSection)
        return try machO.readWrapperElements(offset: offset, numberOfElements: size / Record.layoutSize)
    }
}
