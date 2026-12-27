import Foundation
import FoundationToolbox
import MachOKit
@_spi(Internals) import MachOAddressResolution
import MachOFoundation

/// The file a loaded image was mapped from, and where the image's addresses
/// lie in it.
///
/// ``AccessorThunkReader`` reads files: what a thunk's calls reach is spelled
/// out in a file's binds and rebases, and an in-process image has only the
/// addresses dyld put in their place. The file of an image in the shared
/// cache is that cache's, opened once per process; any other image's is the
/// one it was loaded from.
///
/// There may be none this process can read, and the file at the image's path
/// need not be the image any more — an application updated while it runs. So
/// one is taken only when its `LC_UUID` is the image's and its code is not
/// encrypted, and everything read through it describes the code that is
/// loaded.
@Loggable(.private, subsystem: "com.machoswiftsection.swift-thunk-analysis", category: "LoadedImageFile")
package struct LoadedImageFile {
    package let machO: MachOFile
    private let addressSpace: ImageAddressSpace
    private let virtualMemoryAddressSlide: Int

    /// `nil` when no file this process can read holds the image's code, or
    /// when it is not ARM64 code, the only kind the thunk reader reads.
    package init?(of image: MachOImage) {
        guard image.header.cpuType == .arm64,
              let virtualMemoryAddressSlide = image.vmaddrSlide,
              let uuid = Self.uuid(of: image)
        else { return nil }
        guard let machO = Self.filesAtPath(of: image).first(where: { Self.uuid(of: $0) == uuid }) else {
            #log(.info, "no file holds the loaded image \(image.path ?? "", privacy: .public)")
            return nil
        }
        guard !machO.isEncrypted else {
            #log(.info, "the code of \(machO.imagePath, privacy: .public) is encrypted on disk")
            return nil
        }
        self.machO = machO
        self.addressSpace = ImageAddressSpace(of: machO)
        self.virtualMemoryAddressSlide = virtualMemoryAddressSlide
    }

    /// The loaded image `address` lies in.
    package static func loadedImage(containing address: UInt) -> MachOImage? {
        guard let information = dynamicLinkerInformation(at: UnsafeRawPointer(bitPattern: address)), let header = information.dli_fbase else { return nil }
        return MachOImage(ptr: UnsafeRawPointer(header).assumingMemoryBound(to: mach_header.self))
    }

    /// The offset ``machO``'s readers take for what the image has loaded at
    /// `address`, or `nil` for an address the file holds nothing for.
    package func offset(forLoadedAddress address: UInt) -> Int? {
        guard let loadedAddress = Int(exactly: address) else { return nil }
        let (unslidAddress, overflow) = loadedAddress.subtractingReportingOverflow(virtualMemoryAddressSlide)
        guard !overflow, let unslidAddress = UInt64(exactly: unslidAddress), addressSpace.containsAddress(unslidAddress) else { return nil }
        return addressSpace.offset(forAddress: unslidAddress)
    }

    /// The files at the path the image was loaded from: the cache's image, or
    /// every slice of the file.
    private static func filesAtPath(of image: MachOImage) -> [MachOFile] {
        // dyld's own path for the image. The one in its load commands is the
        // install name, which for `@rpath/…` names no file.
        guard let loadedPath = dynamicLinkerInformation(at: image.ptr)?.dli_fname.map({ String(cString: $0) }) else { return [] }
        if image.header.isInDyldCache {
            return FullDyldCache.cachedHost?.machOFile(by: .path(loadedPath)).map { [$0] } ?? []
        }
        do {
            return try File.loadFromFile(url: URL(fileURLWithPath: loadedPath)).machOFiles
        } catch {
            #log(.info, "could not open \(loadedPath, privacy: .public): \(String(describing: error), privacy: .public)")
            return []
        }
    }

    private static func dynamicLinkerInformation(at address: UnsafeRawPointer?) -> Dl_info? {
        guard let address else { return nil }
        var information = Dl_info()
        guard dladdr(address, &information) != 0 else { return nil }
        return information
    }

    private static func uuid(of machO: some MachORepresentable) -> UUID? {
        machO.loadCommands.info(of: LoadCommand.uuid)?.uuid
    }
}
