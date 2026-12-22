import Foundation
import MachOBase
import SwiftSectionUtilities

@Layout
public protocol ForeignClassMetadataLayout: MetadataLayout {
    var descriptor: Pointer<ClassDescriptor> { get }
    var superclass: ConstMetadataPointer<ForeignClassMetadata> { get }
    var reserved: StoredPointer { get }
}
