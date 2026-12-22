import Foundation
import MachOBase
import SwiftSectionUtilities

@Layout
public protocol FixedArrayTypeMetadataLayout: MetadataLayout {
    var count: StoredPointerDifference { get }
    var element: ConstMetadataPointer<Metadata> { get }
}
