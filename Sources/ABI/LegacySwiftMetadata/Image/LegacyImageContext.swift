import MachOBase
import MachOKit
import MachOSwiftSection

/// Reads the records of an image that is being rewritten, as the image is now.
///
/// An address, and the `offset` of a record read here, is an unslid virtual
/// address, so a relative reference is added to it as it stands. Every read
/// goes through ``LegacyImage`` and is checked there.
///
/// `@unchecked Sendable`: one rewriter owns the image, and neither leaves it.
struct LegacyImageContext: ReadingContext, @unchecked Sendable {
    typealias Runtime = RuntimeTarget64
    typealias Address = Int

    let image: LegacyImage

    func readElement<Element>(at address: Int) throws -> Element {
        try image.withBytes(at: address.unslidAddress, count: MemoryLayout<Element>.size) { bytes in
            bytes.loadUnaligned(as: Element.self)
        }
    }

    func readElements<Element>(at address: Int, numberOfElements: Int) throws -> [Element] {
        try image.recordAddresses(at: address.unslidAddress, count: numberOfElements, stride: MemoryLayout<Element>.size).map { elementAddress in
            try readElement(at: Int(elementAddress))
        }
    }

    func readWrapperElement<Element: LocatableLayoutWrapper>(at address: Int) throws -> Element {
        try Element(layout: readElement(at: address), offset: address)
    }

    func readWrapperElements<Element: LocatableLayoutWrapper>(at address: Int, numberOfElements: Int) throws -> [Element] {
        try image.recordAddresses(at: address.unslidAddress, count: numberOfElements, stride: MemoryLayout<Element.Layout>.size).map { elementAddress in
            try readWrapperElement(at: Int(elementAddress))
        }
    }

    func readString(at address: Int) throws -> String {
        try image.string(at: address.unslidAddress)
    }

    func advanceAddress(_ address: Int, by offset: Int) -> Int {
        address &+ offset
    }

    func advanceAddress<Element>(_ address: Int, of type: Element.Type) -> Int {
        address &+ MemoryLayout<Element>.size
    }

    func addressFromOffset(_ offset: Int) throws -> Int {
        offset
    }

    /// Throws for a null pointer. In a library linked at zero, that would be
    /// the address of the Mach-O header.
    func addressFromVirtualAddress(_ virtualAddress: UInt64) throws -> Int {
        guard virtualAddress != 0, let address = Int(exactly: virtualAddress) else {
            throw image.outOfBounds(virtualAddress)
        }
        return address
    }

    func offsetFromAddress(_ address: Int) throws -> Int {
        address
    }

    var bindRebaseResolver: (any MachOBindRebaseResolving)? {
        BindResolver(image: image)
    }

    /// Answers by address, which is this context's offset. Says nothing of
    /// rebases: a file this old stores the address itself, and reading the slot
    /// takes in what was written to it here.
    private struct BindResolver: MachOBindRebaseResolving, @unchecked Sendable {
        let image: LegacyImage

        func resolveBind(fileOffset address: Int) -> String? {
            guard let symbolName = image.boundSymbolName(at: address.unslidAddress), !image.isRebased(at: address.unslidAddress) else { return nil }
            return symbolName
        }

        func resolveRebase(fileOffset address: Int) -> UInt64? {
            nil
        }
    }
}

extension Int {
    /// Negative where a damaged reference led below zero, and then outside
    /// every image.
    fileprivate var unslidAddress: UInt64 {
        UInt64(bitPattern: Int64(self))
    }
}

extension LegacyImage {
    var context: LegacyImageContext {
        LegacyImageContext(image: self)
    }

    func withBytes<Result>(at address: UInt64, count: Int, _ body: (UnsafeRawBufferPointer) throws -> Result) throws -> Result {
        let start = try fileOffset(of: address, count: count)
        return try contents.withUnsafeBytes { bytes in
            try body(UnsafeRawBufferPointer(rebasing: bytes[start ..< start + count]))
        }
    }

    /// The record at `address`.
    func record<Record: LocatableLayoutWrapper>(_ type: Record.Type = Record.self, at address: UInt64) throws -> Record {
        try context.readWrapperElement(at: Int(truncatingIfNeeded: address))
    }
}
