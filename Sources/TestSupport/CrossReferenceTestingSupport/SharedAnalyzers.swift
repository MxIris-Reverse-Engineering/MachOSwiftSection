import CrossReferenceAnalysis
import MachOKit
import MachOKitExtensions

/// One analyzer for the whole test process: building it reads every image
/// of the shared cache. `nil` outside an arm64 process with a dyld shared
/// cache.
public enum SharedAnalyzer {
    public static let analyzer = CrossReferenceAnalyzer()
}

/// The analyzer made from the running system's dyld shared cache file:
/// the same images the process maps, read where they lie on disk.
public enum RunningCacheFileAnalyzer {
    public static let analyzer: CrossReferenceAnalyzer? = FullDyldCache.cachedHost.flatMap { try? CrossReferenceAnalyzer(dyldCache: $0) }
}
