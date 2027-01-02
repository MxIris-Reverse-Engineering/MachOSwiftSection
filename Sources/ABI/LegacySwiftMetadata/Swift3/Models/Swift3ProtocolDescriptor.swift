import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftStdlibToolbox

/// Laid out as an Objective-C protocol up to the flags, which tell the two
/// apart. Of its requirements it says nothing. A 64-bit field is a pointer.
@ResolvableLocatableLayoutWrapper
struct Swift3ProtocolDescriptor {
    struct Layout: LayoutProtocol {
        let isa: UInt64
        /// The mangled name of the type any value conforming to the protocol
        /// has, `_T07Drawing9Container_pD`, prefix included.
        let mangledName: UInt64
        /// The number of inherited protocols and a pointer to each.
        let inheritedProtocols: UInt64
        let requiredInstanceMethods: UInt64
        let requiredClassMethods: UInt64
        let optionalInstanceMethods: UInt64
        let optionalClassMethods: UInt64
        let instanceProperties: UInt64
        /// Always 72.
        let size: UInt32
        /// But for the special protocol, which is ``Swift3SpecialProtocolFlags``.
        let flags: ProtocolDescriptorFlags
        /// What a resilient protocol has of its witness table, and no protocol
        /// of the time is one.
        let minimumWitnessTableSizeInWords: UInt16
        let defaultWitnessTableSizeInWords: UInt16
        let reserved: UInt32
    }
}

extension Swift3ProtocolDescriptor {
    /// The record at `address`, or `nil` for an Objective-C protocol, one
    /// written in Swift included.
    static func swiftProtocol(at address: UInt64, in context: LegacyImageContext) throws -> Self? {
        let flags = try value(of: \.flags, inRecordAt: address, in: context)
        guard flags.isSwift, flags.dispatchStrategy != .objc else { return nil }
        return try context.image.record(at: address)
    }

    func mangledNameAddress(in context: LegacyImageContext) throws -> UInt64? {
        try pointerTargetAddress(of: \.mangledName, in: context)
    }

    /// The pointer slots of the protocols it refines.
    func inheritedProtocolSlots(in context: LegacyImageContext) throws -> [UInt64] {
        guard let listAddress = try pointerTargetAddress(of: \.inheritedProtocols, in: context) else { return [] }
        return try context.pointerSlots(inListAt: listAddress)
    }

    func isErrorProtocol(in grammar: Swift3Mangling.Grammar) -> Bool {
        Swift3SpecialProtocolFlags(rawValue: layout.flags.rawValue).isErrorProtocol(in: grammar)
    }
}

/// The one part of a protocol's flags that has changed since: Swift 3 had a
/// number for `AnyObject` too, in front of the one for `Error`.
struct Swift3SpecialProtocolFlags {
    let rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    @BitField(bits: 6..<10)
    private var specialProtocolNumber: UInt8

    func isErrorProtocol(in grammar: Swift3Mangling.Grammar) -> Bool {
        switch grammar {
        case .swift3: specialProtocolNumber == 2
        case .swift4: specialProtocolNumber == 1
        }
    }
}
