import Foundation
import MachOBase
import SwiftSectionUtilities

@Layout
public protocol MetadataLayout: LayoutProtocol {
    var kind: StoredPointer { get }
}
