import Foundation
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection
#if canImport(ObjectiveC)
import ObjectiveC
#endif

extension ABIRecordWalker {
    /// The `.runtimeMetadata` family: the metadata the Swift runtime hands
    /// out for every non-generic struct, enum and class of the fixture, read
    /// through the type's metadata accessor. Only the loaded image can call
    /// an accessor; the walk over a file is empty.
    ///
    /// The records hold only what the fixture decides: kinds, flags, sizes,
    /// field offsets, and where a pointer leads — a position in the fixture
    /// image, or `"outside the fixture image"` for metadata the runtime
    /// allocated and tables of other libraries. An address itself changes
    /// from run to run and is never written.
    func walkRuntimeMetadata() -> [ABIRecord] {
        guard machO.asMachOImage != nil else { return [] }
        let descriptors: [TypeContextDescriptorWrapper]
        do {
            descriptors = try machO.swift.typeContextDescriptors
        } catch {
            return [ABIRecord(kind: "failure", position: nil, fields: [ABIRecordField(name: "list", value: .failure(String(describing: error)))])]
        }
        return descriptors
            .filter { !isGeneric($0) && !isImportedFromC($0) }
            .map { runtimeMetadataRecord(ofTypeDescribedBy: $0) }
    }

    /// The accessor's record of one type, labelled with the type's name.
    private func runtimeMetadataRecord(ofTypeDescribedBy wrapper: TypeContextDescriptorWrapper) -> ABIRecord {
        let typeName = qualifiedName(of: wrapper)
        let descriptorOffset = wrapper.typeContextDescriptor.offset
        let accessor: MetadataAccessorFunction?
        do {
            accessor = try wrapper.typeContextDescriptor.metadataAccessorFunction(in: context)
        } catch {
            return makeRecord("MetadataAccessorFunction", at: descriptorOffset, label: typeName) { record in
                record.position("descriptor") { descriptorOffset }
                record.field("accessor") { .failure(String(describing: error)) }
            }
        }
        guard let accessor else {
            return makeRecord("MetadataAccessorFunction", at: descriptorOffset, label: typeName) { record in
                record.position("descriptor") { descriptorOffset }
                record.field("accessor") { .absent }
            }
        }
        // The heading names the type's descriptor too: two same-named
        // private types of different files would otherwise share a heading,
        // which an override file could not tell apart.
        var record = describe(accessor, typeName: typeName, descriptorOffset: descriptorOffset)
        record.position = descriptorOffset
        return record
    }

    private func isGeneric(_ wrapper: TypeContextDescriptorWrapper) -> Bool {
        switch wrapper {
        case .struct(let descriptor): return descriptor.layout.flags.isGeneric
        case .enum(let descriptor): return descriptor.layout.flags.isGeneric
        case .class(let descriptor): return descriptor.layout.flags.isGeneric
        }
    }

    /// Whether the type is a C type the fixture imports (`__C.NSDecimal`).
    /// The runtime keeps one metadata per process for such a type, from
    /// whichever image asked for it first: read through the fixture's
    /// accessor it lies in the fixture in one process and in Foundation in
    /// the next, so the walk leaves these types out. A module name that
    /// cannot be read keeps the type in, where its records show the failure.
    private func isImportedFromC(_ wrapper: TypeContextDescriptorWrapper) -> Bool {
        do {
            var parent = try wrapper.parent(in: context)
            while case .element(let parentWrapper) = parent {
                if let moduleDescriptor = parentWrapper.moduleContextDescriptor {
                    return try moduleDescriptor.name(in: context).hasPrefix("__C")
                }
                parent = try parentWrapper.parent(in: context)
            }
            return false
        } catch {
            return false
        }
    }

    /// The type's name qualified by its enclosing contexts, without the
    /// module: `Structs.StructTest`. An extension context reads
    /// `(extension)` and an anonymous one `(anonymous)`; the record's
    /// `descriptor` position tells two equally named types apart.
    private func qualifiedName(of wrapper: TypeContextDescriptorWrapper) -> String {
        do {
            var components = [try wrapper.namedContextDescriptor.name(in: context)]
            var parent = try wrapper.parent(in: context)
            while let currentParent = parent {
                switch currentParent {
                case .symbol(let symbol):
                    components.insert(symbol.name, at: 0)
                    parent = nil
                case .element(let parentWrapper):
                    switch parentWrapper {
                    case .module:
                        parent = nil
                        continue
                    case .extension:
                        components.insert("(extension)", at: 0)
                    case .anonymous:
                        components.insert("(anonymous)", at: 0)
                    default:
                        components.insert(try parentWrapper.namedContextDescriptor?.name(in: context) ?? "(unnamed)", at: 0)
                    }
                    parent = try parentWrapper.parent(in: context)
                }
            }
            return components.joined(separator: ".")
        } catch {
            return "<error: \(error)>"
        }
    }

    // MARK: - Where a runtime pointer leads

    /// Where an offset the loaded image's reader reports lies: a position
    /// in the fixture image, or outside it.
    func runtimePlace(ofOffset offset: Int) -> ABIRecordValue {
        guard let image = machO.asMachOImage else { return .absent }
        if Self.fixtureImageOffsets(of: image).contains(offset) {
            return .position(offset)
        }
        return .text("outside the fixture image")
    }

    /// Where an address of this process lies: a position in the fixture
    /// image, outside it, or `nil` for a null pointer.
    func runtimePlace(ofAddress address: UInt64) -> ABIRecordValue {
        guard address != 0, let image = machO.asMachOImage else { return .absent }
        return runtimePlace(ofOffset: Int(bitPattern: UInt(address)) - Int(bitPattern: image.ptr))
    }

    /// The name the Objective-C runtime knows the class at `offset` by —
    /// stable, unlike its address.
    func objectiveCRuntimeName(ofClassAtOffset offset: Int) -> String? {
        #if canImport(ObjectiveC)
        guard let image = machO.asMachOImage else { return nil }
        let classObject: AnyClass = unsafeBitCast(image.ptr.advanced(by: offset), to: AnyClass.self)
        return String(cString: class_getName(classObject))
        #else
        return nil
        #endif
    }

    /// The offsets the loaded image spans, from its header to the end of
    /// its last segment.
    private static func fixtureImageOffsets(of image: MachOImage) -> Range<Int> {
        let segments = image.segments.filter { $0.segmentName != "__PAGEZERO" }
        guard let textSegment = segments.first(where: { $0.segmentName == "__TEXT" }) else { return 0 ..< 0 }
        let end = segments.map { $0.virtualMemoryAddress + $0.virtualMemorySize }.max() ?? textSegment.virtualMemoryAddress
        return 0 ..< (end - textSegment.virtualMemoryAddress)
    }

    /// The case of a metadata wrapper, without its payload (which carries
    /// an offset).
    func metadataWrapperCaseName(_ wrapper: MetadataWrapper) -> String {
        switch wrapper {
        case .class: return "class"
        case .struct: return "struct"
        case .enum: return "enum"
        case .optional: return "optional"
        case .foreignClass: return "foreignClass"
        case .foreignReferenceType: return "foreignReferenceType"
        case .opaque: return "opaque"
        case .tuple: return "tuple"
        case .function: return "function"
        case .existential: return "existential"
        case .metatype: return "metatype"
        case .objcClassWrapper: return "objcClassWrapper"
        case .existentialMetatype: return "existentialMetatype"
        case .extendedExistential: return "extendedExistential"
        case .fixedArray: return "fixedArray"
        case .borrow: return "borrow"
        case .heapLocalVariable: return "heapLocalVariable"
        case .heapGenericLocalVariable: return "heapGenericLocalVariable"
        case .errorObject: return "errorObject"
        case .task: return "task"
        case .job: return "job"
        }
    }
}
