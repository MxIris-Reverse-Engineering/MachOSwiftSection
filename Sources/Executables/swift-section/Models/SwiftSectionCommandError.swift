import Foundation

/// The loading failures as the command line has always worded them. The first
/// three are combinations of options a `MachOSource` cannot express; the rest
/// translate `MachOSourceError` and `InterfaceRequestError` (see
/// `CommandLineErrorTranslation`).
enum SwiftSectionCommandError: LocalizedError {
    case missingFilePath
    case ambiguousCacheImageNameAndCacheImagePath
    case missingCacheImageNameOrCacheImagePath
    case imageNotFound
    case invalidArchitecture
    case fatBinaryRequiresArchitecture(availableArchitectures: [String])
    case unsupportedSystemVersionForDyldSharedCache
    case noSwiftDeclaration(typeName: String, objcDeclarationNames: [String])

    var errorDescription: String? {
        switch self {
        case .missingFilePath:
            "The filePath is required when uses-system-dyld-shared-cache is false. Please provide a valid Mach-O file path."
        case .ambiguousCacheImageNameAndCacheImagePath:
            "Both cacheImageName and cacheImagePath are provided, but only one should be specified."
        case .missingCacheImageNameOrCacheImagePath:
            "Either cacheImageName or cacheImagePath must be provided when dyldSharedCache is true."
        case .imageNotFound:
            "The specified image was not found in the dyld shared cache."
        case .invalidArchitecture:
            "The specified architecture is not found or supported."
        case .fatBinaryRequiresArchitecture(let availableArchitectures):
            "The file is a fat (universal) binary. You must specify an architecture using --architecture (-a). Available architectures: \(availableArchitectures.joined(separator: ", "))"
        case .unsupportedSystemVersionForDyldSharedCache:
            "The minimum system version that supports the --uses-system-dyld-shared-cache flag is macOS 11.0. Current system version: \(ProcessInfo.processInfo.operatingSystemVersionString)."
        case .noSwiftDeclaration(let typeName, let objcDeclarationNames):
            "This image has no Swift declaration of \(typeName)"
                + (objcDeclarationNames.first.map { "; `swift-section objc interface \(Self.shellQuoted($0))` prints its header." } ?? ".")
        }
    }

    /// A category's name has parentheses.
    private static func shellQuoted(_ name: String) -> String {
        name.contains("(") ? "'\(name)'" : name
    }
}
