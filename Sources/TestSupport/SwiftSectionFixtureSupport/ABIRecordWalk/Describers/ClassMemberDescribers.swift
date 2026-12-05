import Foundation
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A class assembled with its trailing objects: resilient superclass,
    /// metadata initialization, vtable, override tables, Objective-C stub and
    /// canonical specializations.
    func describe(_ classType: Class) -> ABIRecord {
        makeRecord("Class", at: classType.descriptor.offset) { record in
            record.position("descriptor") { classType.descriptor.offset }
            record.position("genericContext") { classType.genericContext?.offset }
            record.field("invertibleProtocolSet") { Self.value(of: classType.invertibleProtocolSet) }
            record.value("init(descriptor:in:) reads the same trailing objects") {
                let rebuilt = try Class(descriptor: classType.descriptor, in: context)
                return Self.trailingObjectOffsets(of: rebuilt) == Self.trailingObjectOffsets(of: classType)
            }
            record.child {
                classType.resilientSuperclass.map { describe($0, referenceKind: classType.descriptor.resilientSuperclassReferenceKind) }
            }
            record.child { classType.foreignMetadataInitialization.map { describe($0) } }
            record.child {
                classType.singletonMetadataInitialization.map {
                    describe($0, resilientClassPatternIfResilient: classType.descriptor.hasResilientSuperclass)
                }
            }
            record.child { classType.vTableDescriptorHeader.map { describe($0) } }
            record.value("methodDescriptors") { classType.methodDescriptors.map { describe($0) } }
            record.child { classType.overrideTableHeader.map { describe($0) } }
            record.value("methodOverrideDescriptors") { classType.methodOverrideDescriptors.map { describe($0) } }
            record.child { classType.objcResilientClassStubInfo.map { describe($0) } }
            record.child { classType.canonicalSpecializedMetadatasListCount.map { describe($0) } }
            record.value("canonicalSpecializedMetadatas") { classType.canonicalSpecializedMetadatas.map { describe($0) } }
            record.value("canonicalSpecializedMetadataAccessors") { classType.canonicalSpecializedMetadataAccessors.map { describe($0) } }
            record.child { classType.canonicalSpecializedMetadatasCachingOnceToken.map { describe($0) } }
            record.child { classType.singletonMetadataPointer.map { describe($0) } }
            record.child { classType.methodDefaultOverrideTableHeader.map { describe($0) } }
            record.value("methodDefaultOverrideDescriptors") { classType.methodDefaultOverrideDescriptors.map { describe($0) } }
        }
    }

    func describe(_ header: VTableDescriptorHeader) -> ABIRecord {
        makeRecord("VTableDescriptorHeader", at: header.offset) { record in
            record.position("offset") { header.offset }
            record.layout { header.layout }
        }
    }

    func describe(_ descriptor: MethodDescriptor) -> ABIRecord {
        makeRecord("MethodDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }
            record.position("implementationOffset") { descriptor.implementationOffset }
            record.position("implementationAddress") { try descriptor.implementationAddress(in: context) }
            record.child { describe(descriptor.layout.flags) }
        }
    }

    func describe(_ flags: MethodDescriptorFlags) -> ABIRecord {
        makeRecord("MethodDescriptorFlags", at: nil) { record in
            record.bits("rawValue") { flags.rawValue }
            record.value("init(rawValue:) round-trips") { MethodDescriptorFlags(rawValue: flags.rawValue) == flags }
            record.described("kind") { flags.kind }
            record.value("isDynamic") { flags.isDynamic }
            record.value("isInstance") { flags.isInstance }
            record.value("_hasAsyncBitSet") { flags._hasAsyncBitSet }
            record.value("isAsync") { flags.isAsync }
            record.value("isCoroutine") { flags.isCoroutine }
            record.value("isCalleeAllocatedCoroutine") { flags.isCalleeAllocatedCoroutine }
            record.value("isData") { flags.isData }
            record.bits("extraDiscriminator") { flags.extraDiscriminator }
        }
    }

    func describe(_ header: OverrideTableHeader) -> ABIRecord {
        makeRecord("OverrideTableHeader", at: header.offset) { record in
            record.position("offset") { header.offset }
            record.layout { header.layout }
        }
    }

    func describe(_ descriptor: MethodOverrideDescriptor) -> ABIRecord {
        makeRecord("MethodOverrideDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }
            record.field("classDescriptor") {
                referenceValueAcrossImages(try descriptor.classDescriptor(in: context)) { $0.contextDescriptor.offset }
            }
            record.field("methodDescriptor") {
                referenceValueAcrossImages(try descriptor.methodDescriptor(in: context)) { $0.offset }
            }
            record.position("implementationOffset") { descriptor.implementationOffset }
            record.position("implementationAddress") { try descriptor.implementationAddress(in: context) }
        }
    }

    func describe(_ header: MethodDefaultOverrideTableHeader) -> ABIRecord {
        makeRecord("MethodDefaultOverrideTableHeader", at: header.offset) { record in
            record.position("offset") { header.offset }
            record.layout { header.layout }
        }
    }

    func describe(_ descriptor: MethodDefaultOverrideDescriptor) -> ABIRecord {
        makeRecord("MethodDefaultOverrideDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }
            record.field("originalMethodDescriptor") {
                referenceValueAcrossImages(try descriptor.originalMethodDescriptor(in: context)) { $0.offset }
            }
            record.field("replacementMethodDescriptor") {
                referenceValueAcrossImages(try descriptor.replacementMethodDescriptor(in: context)) { $0.offset }
            }
            record.position("implementationOffset") { descriptor.implementationOffset }
            record.position("implementationAddress") { try descriptor.implementationAddress(in: context) }
        }
    }

    /// The reference to a resilient superclass's descriptor. What it points
    /// at depends on the class's `resilientSuperclassReferenceKind`: the
    /// descriptor itself, or a slot holding it.
    func describe(_ resilientSuperclass: ResilientSuperclass, referenceKind: TypeReferenceKind?) -> ABIRecord {
        makeRecord("ResilientSuperclass", at: resilientSuperclass.offset) { record in
            record.position("offset") { resilientSuperclass.offset }
            record.layout { resilientSuperclass.layout }
            record.field("superclass") {
                guard let targetOffset = resilientSuperclass.resolvedDirectOffset(from: \.superclass) else { return .absent }
                // An indirect reference points at a slot the dynamic linker
                // binds; the symbol it binds names the superclass, where the
                // slot's place among the image's imports would not.
                if referenceKind == .indirectTypeDescriptor, let symbolName = try boundSymbolName(ofSlotAt: targetOffset) {
                    return .text("symbol " + symbolName)
                }
                return .position(targetOffset)
            }
        }
    }

    /// The symbol the dynamic linker binds the pointer slot at `offset` to:
    /// the file's bind record, or — in the loaded image — the symbol at the
    /// address the slot holds.
    private func boundSymbolName(ofSlotAt offset: Int) throws -> String? {
        if let image = machO.asMachOImage {
            guard let target = image.ptr.advanced(by: offset).load(as: UnsafeRawPointer?.self) else { return nil }
            return Self.symbolNameInAnotherImage(at: target, than: image).map { "_" + $0 }
        }
        return context.bindRebaseResolver?.resolveBind(fileOffset: offset)
    }

    func describe(_ stubInfo: ObjCResilientClassStubInfo) -> ABIRecord {
        makeRecord("ObjCResilientClassStubInfo", at: stubInfo.offset) { record in
            record.position("offset") { stubInfo.offset }
            record.layout { stubInfo.layout }
            record.position("stub") { stubInfo.resolvedDirectOffset(from: \.stub) }
        }
    }

    /// The flag word a class with a resilient superclass keeps where the
    /// positive metadata size would otherwise be.
    func describe(_ flags: ExtraClassDescriptorFlags) -> ABIRecord {
        makeRecord("ExtraClassDescriptorFlags", at: nil) { record in
            record.bits("rawValue") { flags.rawValue }
            record.value("init(rawValue:) round-trips") { ExtraClassDescriptorFlags(rawValue: flags.rawValue) == flags }
            record.value("hasObjCResilientClassStub") { flags.hasObjCResilientClassStub }
        }
    }

    /// ``referenceValue(_:position:)``, except that a reference the loaded
    /// image followed into another image is named by the symbol there, the
    /// way the file names the bind it cannot follow. The two readers then
    /// read a reference to another image's descriptor alike.
    func referenceValueAcrossImages<Element>(
        _ reference: SymbolOrElement<Element>?,
        position: (Element) -> Int
    ) -> ABIRecordValue {
        if case .element(let element) = reference,
           let image = machO.asMachOImage,
           let symbolName = Self.symbolNameInAnotherImage(at: image.ptr.advanced(by: position(element)), than: image) {
            return .text("symbol _" + symbolName)
        }
        return referenceValue(reference, position: position)
    }

    /// The name of the symbol exactly at `address` when `address` lies in
    /// an image other than `image`.
    private static func symbolNameInAnotherImage(at address: UnsafeRawPointer, than image: MachOImage) -> String? {
        var information = Dl_info()
        guard dladdr(address, &information) != 0,
              let imageBase = information.dli_fbase,
              UnsafeRawPointer(imageBase) != image.ptr,
              let symbolAddress = information.dli_saddr,
              UnsafeRawPointer(symbolAddress) == address,
              let symbolName = information.dli_sname
        else { return nil }
        return String(cString: symbolName)
    }

    private static func trailingObjectOffsets(of classType: Class) -> [Int?] {
        var offsets: [Int?] = [
            classType.genericContext?.offset,
            classType.resilientSuperclass?.offset,
            classType.foreignMetadataInitialization?.offset,
            classType.singletonMetadataInitialization?.offset,
            classType.vTableDescriptorHeader?.offset,
            classType.overrideTableHeader?.offset,
            classType.objcResilientClassStubInfo?.offset,
            classType.canonicalSpecializedMetadatasCachingOnceToken?.offset,
            classType.singletonMetadataPointer?.offset,
            classType.methodDefaultOverrideTableHeader?.offset,
        ]
        offsets.append(contentsOf: classType.methodDescriptors.map(\.offset))
        offsets.append(contentsOf: classType.methodOverrideDescriptors.map(\.offset))
        offsets.append(contentsOf: classType.canonicalSpecializedMetadatas.map(\.offset))
        offsets.append(contentsOf: classType.canonicalSpecializedMetadataAccessors.map(\.offset))
        offsets.append(contentsOf: classType.methodDefaultOverrideDescriptors.map(\.offset))
        return offsets
    }
}
