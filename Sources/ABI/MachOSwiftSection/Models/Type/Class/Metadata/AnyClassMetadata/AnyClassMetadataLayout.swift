import MachOKit
import MachOBase
import SwiftSectionUtilities

@Layout
public protocol AnyClassMetadataLayout: HeapMetadataLayout {
    var superclass: Pointer<AnyClassMetadata?> { get }
}
