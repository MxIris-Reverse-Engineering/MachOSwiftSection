import Foundation
import MachOKit
import MachOBase
import SwiftSectionUtilities

@Layout
public protocol TypeMetadataHeaderBaseLayout: LayoutProtocol {
    var valueWitnesses: Pointer<ValueWitnessTable> { get }
}
