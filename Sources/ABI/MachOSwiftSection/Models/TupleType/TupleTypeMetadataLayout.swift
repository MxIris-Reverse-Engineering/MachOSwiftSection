import Foundation
import MachOBase
import SwiftSectionUtilities

@Layout
public protocol TupleTypeMetadataLayout: MetadataLayout {
    var numberOfElements: StoredSize { get }
    var labels: Pointer<String> { get }
}
