import Foundation
import MachOFoundation
import MachOKit
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// The `.symbolNamedRecords` family: the records no `__swift5_*` section
    /// lists and only the symbol table leads to — every property descriptor
    /// a `…MV` symbol names, and every async function pointer a `…Tu`
    /// symbol names.
    ///
    /// Several symbols can name one record (every trivial property
    /// descriptor of a type is one shared word), so each record is read once
    /// and carries how many symbols name it.
    func walkSymbolNamedRecords() -> [ABIRecord] {
        let symbolOffsets = symbolNamedRecordOffsets()
        let propertyDescriptors = symbolOffsets.propertyDescriptors.sorted { $0.key < $1.key }.map { offset, symbolCount in
            symbolNamedRecord("PropertyDescriptor", at: offset, symbolCount: symbolCount) {
                describe(try PropertyDescriptor.resolve(at: try context.addressFromOffset(offset), in: context))
            }
        }
        let asyncFunctionPointers = symbolOffsets.asyncFunctionPointers.sorted { $0.key < $1.key }.map { offset, symbolCount in
            symbolNamedRecord("AsyncFunctionPointer", at: offset, symbolCount: symbolCount) {
                describe(try AsyncFunctionPointer.resolve(at: try context.addressFromOffset(offset), in: context))
            }
        }
        return propertyDescriptors + asyncFunctionPointers
    }

    /// A record read at a symbol's offset, with how many symbols name it; a
    /// record that cannot be read stays in the family as a failure at its
    /// position.
    private func symbolNamedRecord(_ kind: String, at offset: Int, symbolCount: Int, _ read: () throws -> ABIRecord) -> ABIRecord {
        do {
            var record = try read()
            record.fields.append(ABIRecordField(name: "symbolCount", value: .signed(Int64(symbolCount))))
            return record
        } catch {
            return ABIRecord(kind: kind, position: offset, fields: [ABIRecordField(name: "read", value: .failure(String(describing: error)))])
        }
    }

    /// The offsets the image's `…MV` and `…Tu` symbols name, with how many
    /// symbols name each. Debug (STABS) entries carry the same names with a
    /// zero value, and undefined symbols name another image's records, so
    /// both are left out.
    private func symbolNamedRecordOffsets() -> (propertyDescriptors: [Int: Int], asyncFunctionPointers: [Int: Int]) {
        var propertyDescriptors: [Int: Int] = [:]
        var asyncFunctionPointers: [Int: Int] = [:]
        for symbol in machO.symbols {
            guard symbol.nlist.flags?.stab == nil, symbol.nlist.sectionNumber != nil else { continue }
            let name = symbol.name
            guard name.hasPrefix("_$s") || name.hasPrefix("$s") else { continue }
            if name.hasSuffix("MV") {
                propertyDescriptors[symbol.offset, default: 0] += 1
            } else if name.hasSuffix("Tu") {
                asyncFunctionPointers[symbol.offset, default: 0] += 1
            }
        }
        return (propertyDescriptors, asyncFunctionPointers)
    }
}
