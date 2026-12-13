import MachOKit
import MachOBase
import SwiftSectionUtilities

@Layout
public protocol AnyClassMetadataObjCInteropLayout: HeapMetadataLayout {
    var superclass: Pointer<AnyClassMetadataObjCInterop?> { get }
    var cache: RawPointer { get }
    var vtable: RawPointer { get }
    var data: StoredSize { get }
}
