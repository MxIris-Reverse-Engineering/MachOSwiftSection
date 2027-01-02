import MachOBase
import MachOKit
import MachOSwiftSection

/// What the access function of a conformance's witness table returns, read off
/// its instructions.
///
/// The compiler wrote such a function in three ways, all others are left
/// alone. Where the table is made at run time, the function hands the record
/// it is made from to the runtime:
///
///     pushq %rbp; movq %rsp, %rbp
///     movq  %rsi, %rax; movq %rdi, %rcx     ; one that takes arguments
///     leaq  record(%rip), %rdi
///
/// where it is not, the function returns it:
///
///     pushq %rbp; movq %rsp, %rbp
///     leaq  table(%rip), %rax
///     popq  %rbp; retq
struct Swift4_2WitnessTableAccessor {
    let witnessTable: UInt64
    /// What a table made at run time is made from; ``witnessTable`` is then what
    /// it starts as.
    let genericWitnessTable: Swift4_2GenericWitnessTable?

    private static let frameSetup: [UInt8] = [0x55, 0x48, 0x89, 0xE5]
    private static let argumentMoves: [UInt8] = [0x48, 0x89, 0xF0, 0x48, 0x89, 0xF9]
    private static let loadAddressAsFirstArgument: [UInt8] = [0x48, 0x8D, 0x3D]
    private static let loadAddressAsResult: [UInt8] = [0x48, 0x8D, 0x05]
    private static let frameTeardownAndReturn: [UInt8] = [0x5D, 0xC3]

    /// `nil` for a function written in no such way. Throws when it is, and
    /// what it leads to is not in the file.
    init?(functionAt address: UInt64, in image: LegacyImage) throws {
        var instructions = InstructionBytes(address: address, image: image)
        guard instructions.skip(Self.frameSetup) else { return nil }
        if instructions.skip(Self.loadAddressAsResult) {
            guard let target = instructions.skipInstructionRelativeAddress(), instructions.skip(Self.frameTeardownAndReturn) else { return nil }
            witnessTable = target
            genericWitnessTable = nil
        } else {
            _ = instructions.skip(Self.argumentMoves)
            guard instructions.skip(Self.loadAddressAsFirstArgument), let target = instructions.skipInstructionRelativeAddress() else { return nil }
            let genericWitnessTable: Swift4_2GenericWitnessTable = try image.record(at: target)
            guard let witnessTable = try genericWitnessTable.witnessTableAddress(in: image.context) else { return nil }
            self.witnessTable = witnessTable
            self.genericWitnessTable = genericWitnessTable
        }
    }
}

/// The bytes of a function, from the front.
private struct InstructionBytes {
    private(set) var address: UInt64
    let image: LegacyImage

    /// Goes past `expectedBytes` if they are next, and tells whether they
    /// were.
    mutating func skip(_ expectedBytes: [UInt8]) -> Bool {
        guard let bytes = try? image.bytes(at: address, count: expectedBytes.count), bytes == expectedBytes else { return false }
        address += UInt64(expectedBytes.count)
        return true
    }

    /// Goes past the distance that ends an instruction and answers where it
    /// leads; `nil` when that is outside the image.
    mutating func skipInstructionRelativeAddress() -> UInt64? {
        guard let distance = try? image.int32(at: address) else { return nil }
        address += UInt64(MemoryLayout<Int32>.size)
        let target = address &+ UInt64(bitPattern: Int64(distance))
        return image.contains(target) ? target : nil
    }
}
