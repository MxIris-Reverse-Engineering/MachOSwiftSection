import Foundation
import MachOBase
import MachOKit
import SwiftSectionFixtureSupport

extension MachOFile {
    /// The unslid address of the symbol `name`.
    func symbolAddress(_ name: String) throws -> UInt64 {
        guard let symbol = symbols.first(where: { $0.name == name }) else {
            throw LegacyMetadataFixture.Failure(description: "no symbol \(name)")
        }
        return symbol.rawValue
    }

    var uuid: UUID? {
        loadCommands.info(of: LoadCommand.uuid)?.uuid
    }
}
