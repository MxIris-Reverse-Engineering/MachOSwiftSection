import Foundation
import MachOBase
import SwiftSectionUtilities

@Layout
public protocol MetatypeMetadataLayout: MetadataLayout {
    var instanceType: ConstMetadataPointer<Metadata> { get }
}
