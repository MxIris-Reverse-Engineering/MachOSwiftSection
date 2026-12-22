import Foundation
import MachOBase
import SwiftSectionUtilities

@Layout
public protocol ForeignReferenceTypeMetadataLayout: MetadataLayout {
    var descriptor: Pointer<ClassDescriptor> { get }
    var reserved: StoredPointer { get }
}
