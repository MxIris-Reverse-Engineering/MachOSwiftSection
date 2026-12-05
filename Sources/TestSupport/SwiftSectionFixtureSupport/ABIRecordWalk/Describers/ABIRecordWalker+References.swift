import Foundation
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A reference that leads either to a record of this image or to a
    /// symbol another image binds: the record's position, or the symbol's
    /// name.
    ///
    /// A record of another image is named by its symbol for both readers.
    /// The file resolves a pointer the dynamic loader binds to the symbol it
    /// names; the loaded image has no bind information and follows the
    /// bound pointer into the other image's memory, where the record has no
    /// position of this image. The symbol the dynamic loader finds at that
    /// address is the one the file names — spelling both by it makes the
    /// readers agree, and checks that the pointer leads where the bind says.
    package func referenceValue<Element>(
        _ reference: SymbolOrElement<Element>?,
        position: (Element) -> Int
    ) -> ABIRecordValue {
        switch reference {
        case .none:
            return .absent
        case .symbol(let symbol):
            return .text("symbol \(symbol.name)")
        case .element(let element):
            return positionOrSymbolInAnotherImage(position(element))
        }
    }

    /// A position, or the symbol of another image it lies at.
    package func positionOrSymbolInAnotherImage(_ offset: Int) -> ABIRecordValue {
        if let symbolName = symbolNameInAnotherImage(atOffset: offset) {
            return .text("symbol \(symbolName)")
        }
        return .position(offset)
    }

    /// The symbol at `offset` from the loaded image's header when that lies
    /// in another loaded image, spelled as the symbol table spells it (with
    /// the leading underscore). `nil` when walking a file, or when the
    /// offset lies in the image itself.
    package func symbolNameInAnotherImage(atOffset offset: Int) -> String? {
        guard let machOImage = machO.asMachOImage else { return nil }
        let address = machOImage.ptr.advanced(by: offset)
        var information = Dl_info()
        guard dladdr(address, &information) != 0,
              let imageBase = information.dli_fbase,
              UnsafeRawPointer(imageBase) != machOImage.ptr
        else { return nil }
        guard let symbolName = information.dli_sname,
              let symbolAddress = information.dli_saddr,
              UnsafeRawPointer(symbolAddress) == address
        else {
            let imagePath = information.dli_fname.map { String(cString: $0) } ?? "an unnamed image"
            return "<no symbol at this address in \(imagePath)>"
        }
        return "_" + String(cString: symbolName)
    }
}
