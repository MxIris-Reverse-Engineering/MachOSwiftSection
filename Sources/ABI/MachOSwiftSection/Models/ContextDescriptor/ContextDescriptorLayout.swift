import Foundation
import MachOBase
import SwiftSectionUtilities

@Layout
public protocol ContextDescriptorLayout: LayoutProtocol {
    var flags: ContextDescriptorFlags { get }
    var parent: RelativeContextPointer { get }
}
