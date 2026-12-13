import Foundation
import MachOKit
import MachOBase
import SwiftSectionUtilities

@Layout
public protocol HeapMetadataHeaderPrefixLayout: LayoutProtocol {
    var destroy: RawPointer { get }
}
