import MachOBase
import MachOKit
import MachOSwiftSection

/// What a record of `__swift3_fieldmd` begins with in Swift 3.0 and 3.1
/// (`include/swift/Reflection/Records.h`). Swift 4.0 put the superclass behind
/// the name; for where it was, see ``Swift3SuperclassRecords``.
@ResolvableLocatableLayoutWrapper
struct Swift3FieldDescriptor {
    struct Layout: LayoutProtocol {
        let typeName: RelativeDirectPointer<MangledName>
        /// `FieldDescriptorKind`.
        let kind: UInt16
        let fieldRecordSize: UInt16
        let fieldCount: UInt32
    }
}
