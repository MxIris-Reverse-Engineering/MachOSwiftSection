import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
import SwiftSectionFixtureSupport
@testable import SwiftSectionTestingSupport
import SwiftThunkAnalysis

/// Where a loaded image's addresses lie in the file it came from (evolution
/// proposal `in-process-accessor-thunks-from-file`): an address that converts
/// to the wrong place reads some other, plausible bytes, so every conversion
/// is checked against what is read at both ends.
@Suite(.serialized)
final class LoadedImageFileTests: MachOSwiftSectionFixtureTests, @unchecked Sendable {
    /// How many of the image's type descriptors read the same name at their
    /// loaded address and at the offset the file is given for it.
    private func comparedDescriptorCount(in image: MachOImage, sourceLocation: SourceLocation = #_sourceLocation) throws -> Int {
        let file = try #require(LoadedImageFile(of: image), "no file for \(image.path ?? "?")", sourceLocation: sourceLocation)
        var comparedCount = 0
        for descriptor in try image.swift.typeContextDescriptors {
            let loadedAddress = UInt(bitPattern: image.ptr) + UInt(descriptor.typeContextDescriptor.offset)
            let offset = try #require(file.offset(forLoadedAddress: loadedAddress), sourceLocation: sourceLocation)
            let fileDescriptor: ContextDescriptorWrapper = try ContextDescriptorWrapper.resolve(at: offset, in: file.machO.context)
            let fileName = try fileDescriptor.namedContextDescriptor?.name(in: file.machO.context)
            let imageName = try descriptor.typeContextDescriptor.name(in: image.context)
            #expect(fileName == imageName, sourceLocation: sourceLocation)
            comparedCount += 1
        }
        return comparedCount
    }

    @Test func everyDescriptorOfACacheImageReadsTheSameInTheCachesFile() throws {
        let image = try #require(MachOImage(name: "Foundation"))
        try #require(image.header.isInDyldCache)
        #expect(try comparedDescriptorCount(in: image) > 100)
    }

    @Test func everyDescriptorOfAStandaloneImageReadsTheSameInItsFile() throws {
        try #require(!machOImage.header.isInDyldCache)
        #expect(try comparedDescriptorCount(in: machOImage) > 100)
    }

    /// A segment's place in memory and its place in the file drift apart
    /// after `__TEXT`, so an address in the data is not its distance from
    /// the header.
    @Test func anAddressInEverySegmentFindsItsPlaceInTheFile() throws {
        let file = try #require(LoadedImageFile(of: machOImage))
        let textAddress = try #require(machOImage.segments64.first { $0.segmentName == "__TEXT" }).virtualMemoryAddress
        var checkedSegmentNames: [String] = []
        for segment in file.machO.segments64 where segment.fileSize > 8 {
            let loadedAddress = UInt(bitPattern: machOImage.ptr) + UInt(segment.virtualMemoryAddress - textAddress) + 8
            #expect(file.offset(forLoadedAddress: loadedAddress) == segment.fileOffset + 8, "\(segment.segmentName)")
            checkedSegmentNames.append(segment.segmentName)
        }
        #expect(checkedSegmentNames.contains { $0.hasPrefix("__DATA") }, "\(checkedSegmentNames)")
        #expect(file.offset(forLoadedAddress: UInt(bitPattern: machOImage.ptr) - 8) == nil)
    }

    @Test func findsTheLoadedImageAnAddressLiesIn() throws {
        let descriptor = try #require(try machOImage.swift.typeContextDescriptors.first)
        let loadedAddress = UInt(bitPattern: machOImage.ptr) + UInt(descriptor.typeContextDescriptor.offset)
        #expect(LoadedImageFile.loadedImage(containing: loadedAddress)?.ptr == machOImage.ptr)
        #expect(LoadedImageFile.loadedImage(containing: 0) == nil)
    }

    /// The file at an image's path is not always the image: an application
    /// updated while it runs leaves another build there, or nothing.
    @Test func takesNoFileThatIsNotTheImage() throws {
        let directoryURL = FileManager.default.temporaryDirectory.appendingPathComponent("LoadedImageFileTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directoryURL) }
        let source = "public struct LoadedImageFileProbe { public var value: Int }"
        let builtURL = try FixtureCompiler.shared.dynamicLibrary(named: "LoadedImageFileProbe", language: .swift, source: source)
        let otherBuildURL = try FixtureCompiler.shared.dynamicLibrary(named: "LoadedImageFileProbe", language: .swift, source: source + "\npublic struct Another {}")
        let loadedURL = directoryURL.appendingPathComponent("libLoadedImageFileProbe.dylib")

        /// Puts a file at the image's path the way an installer does, by
        /// moving it there: the image stays mapped from the file it had.
        func install(_ bytes: Data) throws {
            let stagedURL = directoryURL.appendingPathComponent("staged")
            try bytes.write(to: stagedURL)
            try? FileManager.default.removeItem(at: loadedURL)
            try FileManager.default.moveItem(at: stagedURL, to: loadedURL)
        }

        let imageBytes = try Data(contentsOf: builtURL)
        try install(imageBytes)
        try #require(dlopen(loadedURL.path, RTLD_NOW) != nil, "\(String(cString: dlerror()))")
        let image = try #require((0 ..< _dyld_image_count()).lazy
            .filter { String(cString: _dyld_get_image_name($0)).hasSuffix("\(directoryURL.lastPathComponent)/libLoadedImageFileProbe.dylib") }
            .compactMap { _dyld_get_image_header($0) }
            .map { MachOImage(ptr: $0) }
            .first)
        #expect(LoadedImageFile(of: image) != nil)

        try FileManager.default.removeItem(at: loadedURL)
        #expect(LoadedImageFile(of: image) == nil, "the file is gone")

        try install(Data(contentsOf: otherBuildURL))
        #expect(LoadedImageFile(of: image) == nil, "another build")

        // The image's own build with its symbol table command made an
        // encryption one, which has the same size: first for code that is
        // not encrypted, then for code that is.
        try install(Self.bytes(imageBytes, declaringEncryption: 0))
        #expect(LoadedImageFile(of: image) != nil, "an encryption command alone encrypts nothing")
        try install(Self.bytes(imageBytes, declaringEncryption: 1))
        #expect(LoadedImageFile(of: image) == nil, "encrypted code")
    }

    /// `bytes`, a thin Mach-O file's, with `LC_SYMTAB` replaced by an
    /// `LC_ENCRYPTION_INFO_64` of the given `cryptid`.
    private static func bytes(_ bytes: Data, declaringEncryption encryptionIdentifier: UInt32) throws -> Data {
        func word(at offset: Int) -> UInt32 { bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) } }
        try #require(word(at: 0) == MH_MAGIC_64)
        var commandOffset = MemoryLayout<mach_header_64>.size
        for _ in 0 ..< word(at: 16) {
            if word(at: commandOffset) == UInt32(LC_SYMTAB) {
                try #require(word(at: commandOffset + 4) == UInt32(MemoryLayout<encryption_info_command_64>.size))
                var patched = bytes
                CompiledFixtureCopies.write(UInt32(LC_ENCRYPTION_INFO_64), at: commandOffset, in: &patched)
                CompiledFixtureCopies.write(UInt32(0x4000), at: commandOffset + 8, in: &patched)
                CompiledFixtureCopies.write(UInt32(0x4000), at: commandOffset + 12, in: &patched)
                CompiledFixtureCopies.write(encryptionIdentifier, at: commandOffset + 16, in: &patched)
                CompiledFixtureCopies.write(UInt32(0), at: commandOffset + 20, in: &patched)
                return patched
            }
            commandOffset += Int(word(at: commandOffset + 4))
        }
        Issue.record("the library has no LC_SYMTAB")
        return bytes
    }
}
