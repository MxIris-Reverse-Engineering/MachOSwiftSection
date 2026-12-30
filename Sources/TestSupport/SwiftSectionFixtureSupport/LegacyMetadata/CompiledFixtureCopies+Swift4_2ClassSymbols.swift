#if os(macOS)

import Foundation
import MachOFixtureSupport

extension CompiledFixtureCopies {
    /// A copy of `library` that knows the classes of the module `moduleName`,
    /// another library's, by the symbols a Swift 4.2 compiler gives their
    /// metadata: `_$S…CN` in place of `_$s…CN`. That is all the copy has from
    /// back then.
    ///
    /// Throws when there is no such symbol. The copy is for reading as a file:
    /// no library exports the names.
    package static func copyNamingClassesAsSwift4_2(of library: URL, inModule moduleName: String) throws -> URL {
        try patchedCopy(of: library) { bytes, _ in
            let prefix = Data("_$s\(moduleName.utf8.count)\(moduleName)".utf8)
            var renamedSymbolCount = 0
            var searchedRange = bytes.startIndex ..< bytes.endIndex
            // In the symbol table and among the names dyld binds.
            while let match = bytes.range(of: prefix, in: searchedRange) {
                let end = bytes[match.upperBound...].firstIndex(of: 0) ?? bytes.endIndex
                if bytes[match.upperBound ..< end].suffix(2).elementsEqual("CN".utf8) {
                    bytes[match.lowerBound + 2] = UInt8(ascii: "S")
                    renamedSymbolCount += 1
                }
                searchedRange = match.upperBound ..< bytes.endIndex
            }
            guard renamedSymbolCount > 0 else {
                throw Failure(description: "\(library.lastPathComponent) is bound to no class of \(moduleName)")
            }
        }
    }
}

#endif
