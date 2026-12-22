import Foundation
import MachOBase
import SwiftSectionUtilities

@Layout
public protocol ValueMetadataLayout: MetadataLayout {
    var descriptor: Pointer<ValueTypeDescriptorWrapper> { get }
}
