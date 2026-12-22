import Foundation
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection

// A class's runtime metadata on Apple platforms is the Objective-C interop
// form. Its isa and superclass words are pointers whose values move from run
// to run: they are written as where they lead. The class data word is
// written only as its two Swift bits. The two method-cache words are left
// out: the Objective-C runtime owns them and rewrites them as the process
// sends messages, so they say nothing about the fixture.

extension ABIRecordWalker {
    func describe(_ metadata: ClassMetadataObjCInterop) -> ABIRecord {
        makeRecord("ClassMetadataObjCInterop", at: nil) { record in
            record.field("offset") { runtimePlace(ofOffset: metadata.offset) }
            record.value("runtimeName") { objectiveCRuntimeName(ofClassAtOffset: metadata.offset) }
            record.value("descriptorOffset") { ClassMetadataObjCInterop.descriptorOffset }
            record.field("layout.kind") { runtimePlace(ofAddress: metadata.layout.kind) }
            record.field("layout.superclass") { runtimePlace(ofAddress: metadata.layout.superclass.address) }
            record.bits("layout.data.swiftBits") { metadata.layout.data & 0x3 }
            record.bits("layout.flags") { metadata.layout.flags }
            record.value("layout.instanceAddressPoint") { metadata.layout.instanceAddressPoint }
            record.value("layout.instanceSize") { metadata.layout.instanceSize }
            record.value("layout.instanceAlignmentMask") { metadata.layout.instanceAlignmentMask }
            record.value("layout.reserved") { metadata.layout.reserved }
            record.value("layout.classSize") { metadata.layout.classSize }
            record.value("layout.classAddressPoint") { metadata.layout.classAddressPoint }
            record.field("layout.descriptor") { runtimePlace(ofAddress: metadata.layout.descriptor.address) }
            record.field("layout.iVarDestroyer") { runtimePlace(ofAddress: metadata.layout.iVarDestroyer.address) }
            record.child { describeAnyClassMetadataObjCInteropProtocol(metadata) }
            record.child { describeFinalClassMetadataProtocol(metadata) }
            record.child { describe(try AnyClassMetadataObjCInterop.resolve(at: context.addressFromOffset(metadata.offset), in: context)) }
            record.child { describe(try ClassMetadata.resolve(at: context.addressFromOffset(metadata.offset), in: context)) }
            record.child { describe(try AnyClassMetadata.resolve(at: context.addressFromOffset(metadata.offset), in: context)) }
            record.child { describe(try HeapMetadataHeader.resolve(at: metadata.offset - HeapMetadataHeader.layoutSize, in: context)) }
            record.child {
                let headerOffset = metadata.offset - HeapMetadataHeader.layoutSize
                let destroyOffset = MemoryLayout<HeapMetadataHeader.Layout>.offset(of: \HeapMetadataHeader.Layout.destroy) ?? 0
                return describe(try HeapMetadataHeaderPrefix.resolve(at: headerOffset + destroyOffset, in: context))
            }
            record.child { describeMetadataProtocol(metadata) }
        }
    }

    func describe(_ metadata: AnyClassMetadataObjCInterop) -> ABIRecord {
        makeRecord("AnyClassMetadataObjCInterop", at: nil) { record in
            record.field("offset") { runtimePlace(ofOffset: metadata.offset) }
            record.field("layout.kind") { runtimePlace(ofAddress: metadata.layout.kind) }
            record.field("layout.superclass") { runtimePlace(ofAddress: metadata.layout.superclass.address) }
            record.bits("layout.data.swiftBits") { metadata.layout.data & 0x3 }
        }
    }

    /// The non-interop class layout read over an interop metadata: only
    /// its first two words — isa and superclass — mean the same in both
    /// layouts; the rest would read the interop words beneath and is left
    /// out.
    func describe(_ metadata: ClassMetadata) -> ABIRecord {
        makeRecord("ClassMetadata", at: nil) { record in
            record.field("offset") { runtimePlace(ofOffset: metadata.offset) }
            record.value("descriptorOffset") { ClassMetadata.descriptorOffset }
            record.field("layout.kind") { runtimePlace(ofAddress: metadata.layout.kind) }
            record.field("layout.superclass") { runtimePlace(ofAddress: metadata.layout.superclass.address) }
            record.child { describeAnyClassMetadataProtocol(metadata) }
        }
    }

    func describe(_ metadata: AnyClassMetadata) -> ABIRecord {
        makeRecord("AnyClassMetadata", at: nil) { record in
            record.field("offset") { runtimePlace(ofOffset: metadata.offset) }
            record.field("layout.kind") { runtimePlace(ofAddress: metadata.layout.kind) }
            record.field("layout.superclass") { runtimePlace(ofAddress: metadata.layout.superclass.address) }
            record.child { describeAnyClassMetadataProtocol(metadata) }
        }
    }

    func describeAnyClassMetadataProtocol(_ metadata: some AnyClassMetadataProtocol) -> ABIRecord {
        makeRecord("AnyClassMetadataProtocol", at: nil) { record in
            record.field("asFinalClassMetadata.offset") { runtimePlace(ofOffset: try metadata.asFinalClassMetadata(in: context).offset) }
        }
    }

    func describeAnyClassMetadataObjCInteropProtocol(_ metadata: some AnyClassMetadataObjCInteropProtocol) -> ABIRecord {
        makeRecord("AnyClassMetadataObjCInteropProtocol", at: nil) { record in
            record.value("isPureObjC") { metadata.isPureObjC }
            record.value("isTypeMetadata") { metadata.isTypeMetadata }
            record.field("asFinalClassMetadata.offset") { runtimePlace(ofOffset: try metadata.asFinalClassMetadata(in: context).offset) }
            record.child { try metadata.superclass(in: context).map(superclassRecord) }
        }
    }

    /// A class's superclass: where its metadata lies, the name the
    /// Objective-C runtime knows it by, and for a Swift superclass where its
    /// descriptor lies — a position when the fixture declares it.
    private func superclassRecord(_ superclass: AnyClassMetadataObjCInterop) -> ABIRecord {
        makeRecord("Superclass", at: nil) { record in
            record.field("offset") { runtimePlace(ofOffset: superclass.offset) }
            record.value("runtimeName") { objectiveCRuntimeName(ofClassAtOffset: superclass.offset) }
            record.value("isTypeMetadata") { superclass.isTypeMetadata }
            record.field("descriptor") {
                guard superclass.isTypeMetadata else { return .absent }
                let swiftSuperclass = try superclass.asFinalClassMetadata(in: context)
                return runtimePlace(ofAddress: swiftSuperclass.layout.descriptor.address)
            }
        }
    }

    /// The generic parameter is named after the protocol on purpose: the
    /// protocol's members need its `Layout` to be a `FinalClassMetadataLayout`,
    /// which an opaque parameter cannot say, and the coverage scanner keys
    /// members by the spelling of the described parameter's type.
    func describeFinalClassMetadataProtocol<FinalClassMetadataProtocol: MachOSwiftSection.FinalClassMetadataProtocol>(
        _ metadata: FinalClassMetadataProtocol
    ) -> ABIRecord where FinalClassMetadataProtocol.Layout: FinalClassMetadataLayout {
        makeRecord("FinalClassMetadataProtocol", at: nil) { record in
            record.field("descriptor") {
                guard let descriptor = try metadata.descriptor(in: context) else { return .absent }
                return .position(descriptor.offset)
            }
            record.value("fieldOffsets") { try metadata.fieldOffsets(in: context) }
        }
    }
}
