import Foundation
import MachOBase
import SwiftSectionUtilities

@Layout
public protocol NamedContextDescriptorLayout: ContextDescriptorLayout {
    var name: RelativeDirectPointer<String> { get }
}
