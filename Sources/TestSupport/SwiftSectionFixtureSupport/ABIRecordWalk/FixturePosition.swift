import Foundation

/// Where a position in the SymbolTestsCore fixture lies, spelled so that it
/// does not move when another compiler lays the image out differently.
///
/// A raw offset is pinned to one build: every descriptor after a changed one
/// shifts, and a newer toolchain shifts all of them. The compiler names most
/// records with a symbol of their own, and a record without one — a generic
/// context, a field record, a property descriptor's body — sits inside one
/// that has. Records of the few sections whose records carry no symbol at
/// all are told apart by their place in the section.
package enum FixturePosition: Hashable, Sendable, CustomStringConvertible {
    /// At or after the symbol of the record that holds it:
    /// `$s15SymbolTestsCore7StructsO10StructTestVMn + 0x1c`.
    case symbol(name: String, delta: Int)
    /// A record of a section whose records carry no symbol:
    /// `__swift5_capture[3] + 0x4`.
    case sectionRecord(section: String, index: Int, delta: Int)
    /// Inside a section, with neither a symbol before it nor a record the
    /// walk saw: `__const + 0x18`.
    case section(name: String, delta: Int)
    /// Outside every section of the image.
    case outsideSections(offset: Int)
    /// Offset zero, or a null relative pointer.
    case none

    package var description: String {
        switch self {
        case .symbol(let name, let delta):
            return Self.spelling(name, delta)
        case .sectionRecord(let section, let index, let delta):
            return Self.spelling("\(section)[\(index)]", delta)
        case .section(let name, let delta):
            return Self.spelling(name, delta)
        case .outsideSections(let offset):
            return "outside sections 0x\(String(offset, radix: 16))"
        case .none:
            return "none"
        }
    }

    private static func spelling(_ base: String, _ delta: Int) -> String {
        delta == 0 ? base : "\(base) + 0x\(String(delta, radix: 16))"
    }
}
