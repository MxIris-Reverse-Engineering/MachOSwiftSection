import Foundation
import MachOKit
import MachOBase
import SwiftSectionUtilities

@Layout
public protocol HeapMetadataHeaderLayout: TypeMetadataLayoutPrefixLayout, HeapMetadataHeaderPrefixLayout, TypeMetadataHeaderBaseLayout {}
