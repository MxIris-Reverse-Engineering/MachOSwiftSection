import MachOKit
import MachOKitExtensions

extension MachOFile {
    /// The platform the file was built for, as its load commands name it;
    /// `nil` when none does.
    ///
    /// That is `LC_BUILD_VERSION`, which came with macOS 10.14. Before, each
    /// platform had an `LC_VERSION_MIN_*` command of its own, the one a
    /// simulator shares with its device.
    var buildPlatform: MachOKit.Platform? {
        if let buildVersionCommand = loadCommands.buildVersionCommand {
            return buildVersionCommand.platform
        }
        for loadCommand in loadCommands {
            switch loadCommand {
            case .versionMinMacosx: return .macOS
            case .versionMinIphoneos: return .iOS
            case .versionMinTvos: return .tvOS
            case .versionMinWatchos: return .watchOS
            default: continue
            }
        }
        return nil
    }
}
