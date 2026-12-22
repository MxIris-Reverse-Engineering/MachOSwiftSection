import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection

/// Descriptors whose bytes no compiler writes, laid out in memory and read
/// in-process, where each read used to stop the process (2026-12-04
/// codebase audit, findings 9 and 10): a kind the reader does not know — a
/// malformed binary's, or a future compiler's — was force-unwrapped or met
/// a `preconditionFailure`; two counts multiplied in 32 bits, a symbolic
/// reference's offset plus one in 32 bits, and a spare-bit mask header the
/// descriptor's own size leaves out overflowed or ran off the end. Each
/// read runs in a child process; a value the reader cannot take now reads
/// as `nil` or as an error.
@Suite
struct MalformedDescriptorTests {
    /// The bytes of `words`, copied into memory that outlives the read (the
    /// child process exits right after it).
    private static func memory(holding bytes: [UInt8]) -> UnsafeRawPointer {
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: max(bytes.count, 1), alignment: 16)
        bytes.withUnsafeBytes { buffer.copyMemory(from: $0.baseAddress!, byteCount: bytes.count) }
        return UnsafeRawPointer(buffer)
    }

    private static func littleEndianBytes(of value: some FixedWidthInteger) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }

    private static func run(_ read: () throws -> Bool) -> Int32 {
        do {
            return try read() ? EXIT_SUCCESS : 2
        } catch {
            return EXIT_FAILURE
        }
    }

    // MARK: - Kinds this reader does not know

    @Test func aFieldDescriptorOfAnUnknownKindHasNoKind() async {
        await #expect(processExitsWith: .success) {
            exit(Self.run {
                // mangledTypeName, superclass, kind 9, fieldRecordSize, numFields
                let bytes = Self.littleEndianBytes(of: Int32(0)) + Self.littleEndianBytes(of: Int32(0)) + Self.littleEndianBytes(of: UInt16(9)) + Self.littleEndianBytes(of: UInt16(0)) + Self.littleEndianBytes(of: UInt32(0))
                let descriptor: FieldDescriptor = try FieldDescriptor.resolve(at: Self.memory(holding: bytes), in: InProcessContext.shared)
                return descriptor.kind == nil
            })
        }
    }

    @Test func aPackShapeOfAnUnknownKindHasNoKind() async {
        await #expect(processExitsWith: .success) {
            exit(Self.run {
                // kind 2, index, shapeClass, unused
                let bytes = Self.littleEndianBytes(of: UInt16(2)) + Self.littleEndianBytes(of: UInt16(0)) + Self.littleEndianBytes(of: UInt16(0)) + Self.littleEndianBytes(of: UInt16(0))
                let descriptor: GenericPackShapeDescriptor = try GenericPackShapeDescriptor.resolve(at: Self.memory(holding: bytes), in: InProcessContext.shared)
                return descriptor.kind == nil
            })
        }
    }

    @Test func aValueParameterOfAnUnknownTypeHasNoType() async {
        await #expect(processExitsWith: .success) {
            exit(Self.run {
                let bytes = Self.littleEndianBytes(of: UInt32(1))
                let descriptor: GenericValueDescriptor = try GenericValueDescriptor.resolve(at: Self.memory(holding: bytes), in: InProcessContext.shared)
                return descriptor.type == nil
            })
        }
    }

    @Test func aGenericRequirementOfAnUnknownKindHasNoContent() async {
        await #expect(processExitsWith: .success) {
            exit(Self.run {
                // flags (kind 6), param, content
                let bytes = Self.littleEndianBytes(of: UInt32(6)) + Self.littleEndianBytes(of: Int32(0)) + Self.littleEndianBytes(of: Int32(0))
                let descriptor: GenericRequirementDescriptor = try GenericRequirementDescriptor.resolve(at: Self.memory(holding: bytes), in: InProcessContext.shared)
                return descriptor.content == nil
            })
        }
    }

    @Test func aLayoutRequirementOfAnUnknownLayoutHasNoContent() async {
        await #expect(processExitsWith: .success) {
            exit(Self.run {
                // flags (kind `layout`), param, content (layout kind 7)
                let bytes = Self.littleEndianBytes(of: UInt32(0x1F)) + Self.littleEndianBytes(of: Int32(0)) + Self.littleEndianBytes(of: Int32(7))
                let descriptor: GenericRequirementDescriptor = try GenericRequirementDescriptor.resolve(at: Self.memory(holding: bytes), in: InProcessContext.shared)
                return descriptor.content == nil
            })
        }
    }

    @Test func aConformanceOfAnUnknownTypeReferenceKindHasNoTypeReference() async {
        await #expect(processExitsWith: .success) {
            exit(Self.run {
                // protocolDescriptor, typeReference, witnessTablePattern, flags (type reference kind 4)
                let bytes = Self.littleEndianBytes(of: Int32(0)) + Self.littleEndianBytes(of: Int32(0)) + Self.littleEndianBytes(of: Int32(0)) + Self.littleEndianBytes(of: UInt32(4 << 3))
                let descriptor: ProtocolConformanceDescriptor = try ProtocolConformanceDescriptor.resolve(at: Self.memory(holding: bytes), in: InProcessContext.shared)
                guard descriptor.typeReference == nil else { return false }
                do {
                    _ = try descriptor.resolvedTypeReference(in: InProcessContext.shared)
                    return false
                } catch {
                    return true
                }
            })
        }
    }

    // MARK: - Counts and offsets

    @Test func anAssociatedTypeDescriptorsSizeDoesNotOverflow() async {
        await #expect(processExitsWith: .success) {
            exit(Self.run {
                // conformingTypeName, protocolTypeName, numAssociatedTypes, associatedTypeRecordSize
                let bytes = Self.littleEndianBytes(of: Int32(0)) + Self.littleEndianBytes(of: Int32(0)) + Self.littleEndianBytes(of: UInt32(0x1_0000)) + Self.littleEndianBytes(of: UInt32(0x1_0000))
                let descriptor: AssociatedTypeDescriptor = try AssociatedTypeDescriptor.resolve(at: Self.memory(holding: bytes), in: InProcessContext.shared)
                return descriptor.actualSize == 16 + 0x1_0000 * 0x1_0000
            })
        }
    }

    @Test func aSymbolicReferenceAtTheEndOfTheRangeIsNoName() async {
        await #expect(processExitsWith: .success) {
            exit(Self.run {
                // A direct symbolic reference whose offset is `Int32.max`.
                let bytes: [UInt8] = [0x01] + Self.littleEndianBytes(of: Int32.max) + [0x00]
                do {
                    _ = try MangledName.resolve(at: Self.memory(holding: bytes), in: InProcessContext.shared)
                    return false
                } catch {
                    return true
                }
            })
        }
    }

    @Test func aSpareBitMaskHeaderPastTheContentsIsAnError() async {
        await #expect(processExitsWith: .success) {
            exit(Self.run {
                // mangledTypeName, sizeFlags: one word of contents, spare bits used
                let bytes = Self.littleEndianBytes(of: Int32(0)) + Self.littleEndianBytes(of: UInt32(1 << 16 | 1)) + Self.littleEndianBytes(of: UInt32(0))
                let descriptor: MultiPayloadEnumDescriptor = try MultiPayloadEnumDescriptor.resolve(at: Self.memory(holding: bytes), in: InProcessContext.shared)
                let offsetIsAnError = (try? descriptor.payloadSpareBitMaskByteOffset(in: InProcessContext.shared)) == nil
                let countIsAnError = (try? descriptor.payloadSpareBitMaskByteCount(in: InProcessContext.shared)) == nil
                return offsetIsAnError && countIsAnError
            })
        }
    }
}
