import Foundation
import MachOKit
import MachOBase
import SwiftSectionUtilities

@Layout
public protocol TypeMetadataLayoutPrefixLayout: LayoutProtocol {
    var layoutString: Pointer<String?> { get }
}
