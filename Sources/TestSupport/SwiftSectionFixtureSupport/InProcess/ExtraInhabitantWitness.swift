import Foundation
import MachOSwiftSection
import MachOSwiftSectionC

/// The extra inhabitants of a type loaded in this process, written by the type's
/// own value witness — what a statically derived pattern is checked against.
package struct ExtraInhabitantWitness {
    private let metadataPointer: UnsafeRawPointer
    private let tablePointer: UnsafeRawPointer
    private let size: Int
    private let alignment: Int

    /// How many extra inhabitants the value witness table counts.
    package let count: Int

    package init(of type: Any.Type) throws {
        let metadataPointer = unsafeBitCast(type, to: UnsafeRawPointer.self)
        self.metadataPointer = metadataPointer
        // The table pointer sits one word before the metadata, signed on arm64e.
        self.tablePointer = try metadataPointer
            .load(fromByteOffset: -MemoryLayout<UnsafeRawPointer>.size, as: UnsafeRawPointer.self)
            .stripPointerTags()
        let layout = tablePointer.load(as: ValueWitnessTable.Layout.self)
        self.size = Int(layout.size)
        self.alignment = Int(layout.flags.alignment)
        self.count = Int(layout.numExtraInhabitants)
    }

    /// The bytes `storeEnumTagSinglePayload` writes for extra inhabitant number
    /// `index`, by offset. It is called over a buffer of zeros and one of ones: a
    /// byte the two agree on afterwards is one it wrote.
    package func bytes(at index: Int) -> [Int: UInt8] {
        precondition(index >= 0 && index < count)
        let zeros = storedBuffer(at: index, filledWith: 0x00)
        let ones = storedBuffer(at: index, filledWith: 0xFF)
        var bytes: [Int: UInt8] = [:]
        for (offset, (zerosByte, onesByte)) in zip(zeros, ones).enumerated() where zerosByte == onesByte {
            bytes[offset] = zerosByte
        }
        return bytes
    }

    private func storedBuffer(at index: Int, filledWith fill: UInt8) -> [UInt8] {
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: alignment)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: fill)
        swift_section_vwt_storeEnumTagSinglePayload(tablePointer, buffer.baseAddress, UInt32(index + 1), UInt32(count), metadataPointer)
        return Array(buffer)
    }
}
