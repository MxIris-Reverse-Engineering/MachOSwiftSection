import Foundation
@_spi(Support) import MachOKit

/// Remembers which file a rewritten one came from.
///
/// The answer hangs off the identity of the opened file, which every
/// `MachOFile` made from one opening shares, and goes away with it. The
/// association is atomic, so any thread may ask.
enum UpgradedSwiftMetadataSourceStore {
    private final class Entry: Sendable {
        let source: UpgradedSwiftMetadataSource

        init(source: UpgradedSwiftMetadataSource) {
            self.source = source
        }
    }

    /// Its address is the association's key.
    private final class AssociationKey: Sendable {}

    private static let associationKey = AssociationKey()

    private static var associationKeyPointer: UnsafeRawPointer {
        UnsafeRawPointer(Unmanaged.passUnretained(associationKey).toOpaque())
    }

    static func source(of machOFile: MachOFile) -> UpgradedSwiftMetadataSource? {
        let owner = machOFile.fileHandleIdentity as AnyObject
        return (objc_getAssociatedObject(owner, associationKeyPointer) as? Entry)?.source
    }

    /// Called once per rewritten file, before anyone else has it.
    static func setSource(_ source: UpgradedSwiftMetadataSource, of machOFile: MachOFile) {
        let owner = machOFile.fileHandleIdentity as AnyObject
        objc_setAssociatedObject(owner, associationKeyPointer, Entry(source: source), .OBJC_ASSOCIATION_RETAIN)
    }
}
