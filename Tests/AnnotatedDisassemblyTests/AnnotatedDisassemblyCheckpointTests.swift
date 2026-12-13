import Foundation
import Testing
import MachOKit
import MachOKitExtensions
@testable import CrossReferenceAnalysis
@testable import AnnotatedDisassembly
import CrossReferenceTestingSupport

/// Checkpoint C1 of evolution proposal
/// `function-catalog-and-annotated-disassembly`: the facade works on all
/// three readings — in-process, a dyld shared cache file (archived or the
/// running system's), a standalone file.
///
/// Opt-in: set `CROSS_REFERENCE_DISASSEMBLY_CHECKPOINT=1`. It reads the
/// running system's cache in the process and from its file, the archived
/// macOS 27.2 cache under `/Volumes/DyldSharedCaches`, and ControlCenter.
/// The counts go to standard error.
@Suite(.enabled(if: AnnotatedDisassemblyCheckpointEnvironment.isEnabled, "set CROSS_REFERENCE_DISASSEMBLY_CHECKPOINT=1"))
struct AnnotatedDisassemblyCheckpointTests {
    static let sampleCount = 20
    /// Functions shorter than this are left out of a sample: a thunk or a
    /// stub-like function says little about the text.
    static let minimumSampledFunctionSize = 32
    static let foundationSuffix = "/Foundation.framework/Versions/C/Foundation"
    static let appKitSuffix = "/AppKit.framework/Versions/C/AppKit"
    static let archivedCachePath = "/Volumes/DyldSharedCaches/macOS/27.2/dyld_shared_cache_arm64e"
    static let standalonePath = "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter"
    static let operationStartName = "-[NSOperation start]"

    /// The same Foundation functions read from the process's memory and
    /// from the running system's cache file print the same text, character
    /// for character.
    @Test func inProcessAndRunningCacheFileTextsAreIdentical() throws {
        let inProcess = try #require(SharedAnalyzer.analyzer, "needs an arm64 process with a dyld shared cache")
        let fromFile = try #require(RunningCacheFileAnalyzer.analyzer, "needs the running system's dyld shared cache file")
        let inProcessIndex = try #require(inProcess.imagePaths.firstIndex { $0.hasSuffix(Self.foundationSuffix) })
        let fileIndex = try #require(fromFile.imagePaths.firstIndex { $0.hasSuffix(Self.foundationSuffix) })
        let sample = try Self.sampledFunctions(of: inProcess, inImageAt: inProcessIndex, including: Self.operationStartName)
        #expect(sample.count == Self.sampleCount)
        #expect(sample.contains { $0.name?.spelling == Self.operationStartName })

        let fileFunctionsByAddress = Dictionary(fromFile.functions(inImageAt: fileIndex).map { ($0.location.address, $0) }, uniquingKeysWith: { first, _ in first })
        var differences: [String] = []
        var identicalCount = 0
        for inProcessFunction in sample {
            let functionName = Self.describe(inProcessFunction)
            guard let fileFunction = fileFunctionsByAddress[inProcessFunction.location.address] else {
                differences.append("\(functionName): no function at this address in the file")
                continue
            }
            let inProcessText = try inProcess.disassembly(of: inProcessFunction).annotatedText()
            let fileText = try fromFile.disassembly(of: fileFunction).annotatedText()
            if inProcessText == fileText {
                identicalCount += 1
                continue
            }
            let inProcessLines = inProcessText.split(separator: "\n", omittingEmptySubsequences: false)
            let fileLines = fileText.split(separator: "\n", omittingEmptySubsequences: false)
            let firstDifference = zip(inProcessLines, fileLines).first { $0 != $1 }
            differences.append("\(functionName): \(inProcessLines.count) / \(fileLines.count) lines; first differing line (process, file):\n  \(firstDifference.map { "\($0.0)\n  \($0.1)" } ?? "(one text is a prefix of the other)")")
        }
        let report = "C1 identity: \(identicalCount) of \(sample.count) Foundation functions print identical text in the process and from the running system's cache file\n"
        fputs(report, stderr)
        #expect(differences.isEmpty, "\(report)\(differences.joined(separator: "\n"))")
    }

    /// Every call and tail call `references(madeBy:)` reports is named on its
    /// instruction's line, on each reading and in each text style.
    @Test(arguments: CheckpointReading.allCases, CheckpointTextStyle.allCases)
    func everyCallTargetIsNamedOnItsLine(reading: CheckpointReading, style: CheckpointTextStyle) throws {
        let measurement = try CheckpointMeasurements.measurement(of: reading, style: style).get()
        let report = measurement.report(of: reading)
        #expect(measurement.functionCount == Self.sampleCount, "\(report)")
        #expect(measurement.callCount > 0, "\(report)")
        let counterexamples = measurement.counterexamples.prefix(10).map(\.description).joined(separator: "\n")
        #expect(measurement.namedCallCount == measurement.callCount, "\(report)\n\(measurement.categorySummary)\nfirst counterexamples:\n\(counterexamples)")
    }

    /// How many functions and calls each reading's check covered.
    @Test func countsAreReportedForEachReading() throws {
        var lines: [String] = []
        for reading in CheckpointReading.allCases {
            for style in CheckpointTextStyle.allCases {
                let measurement = try CheckpointMeasurements.measurement(of: reading, style: style).get()
                lines.append(measurement.report(of: reading))
                #expect(measurement.functionCount == Self.sampleCount, "\(measurement.report(of: reading))")
            }
        }
        let report = lines.joined(separator: "\n") + "\n"
        fputs(report, stderr)
        #expect(lines.count == CheckpointReading.allCases.count * CheckpointTextStyle.allCases.count, "\(report)")
    }

    // MARK: - Sampling

    /// `sampleCount` functions spread evenly over the image's function
    /// table: at each of `sampleCount` evenly spaced positions, the first
    /// function from there on that is at least
    /// `minimumSampledFunctionSize` bytes long and makes a call the check
    /// counts. With `requiredName`, that function takes the place of the
    /// sample nearest it.
    static func sampledFunctions(of analyzer: CrossReferenceAnalyzer, inImageAt imageIndex: Int, including requiredName: String? = nil) throws -> [CodeFunction] {
        let candidates = analyzer.functions(inImageAt: imageIndex).filter { $0.size >= minimumSampledFunctionSize }
        try #require(candidates.count >= sampleCount * 4, "only \(candidates.count) candidate functions in \(analyzer.imagePaths[imageIndex])")
        var sample: [CodeFunction] = []
        for sampleIndex in 0..<sampleCount {
            let start = sampleIndex * candidates.count / sampleCount
            let end = (sampleIndex + 1) * candidates.count / sampleCount
            if let chosen = candidates[start..<end].first(where: { countedCalls(madeBy: $0, in: analyzer).isEmpty == false }) {
                sample.append(chosen)
            }
        }
        if let requiredName, !sample.contains(where: { $0.name?.spelling == requiredName }) {
            let required = try #require(candidates.first { $0.name?.spelling == requiredName }, "no function \(requiredName) in \(analyzer.imagePaths[imageIndex])")
            if sample.count == sampleCount, let nearest = sample.indices.min(by: { distance(sample[$0], required) < distance(sample[$1], required) }) {
                sample[nearest] = required
            } else {
                sample.append(required)
            }
            sample.sort { $0.location.address < $1.location.address }
        }
        return sample
    }

    private static func distance(_ first: CodeFunction, _ second: CodeFunction) -> UInt64 {
        first.location.address > second.location.address ? first.location.address - second.location.address : second.location.address - first.location.address
    }

    /// The calls and tail calls whose target the check expects named: a
    /// function, an imported symbol, a message send. An indirect call and an
    /// unrecognized target name nothing.
    static func countedCalls(madeBy function: CodeFunction, in analyzer: CrossReferenceAnalyzer) -> [CodeReference] {
        analyzer.references(madeBy: function).filter { reference in
            guard reference.kind == .call || reference.kind == .tailCall else { return false }
            switch reference.target {
            case .function, .importedSymbol, .messageSend, .superMessageSend: return true
            default: return false
            }
        }
    }

    static func describe(_ function: CodeFunction) -> String {
        function.name?.spelling ?? "0x" + String(function.location.address, radix: 16)
    }
}

enum AnnotatedDisassemblyCheckpointEnvironment {
    static let isEnabled = ProcessInfo.processInfo.environment["CROSS_REFERENCE_DISASSEMBLY_CHECKPOINT"] == "1"
}

/// The three ways the facade reads an image.
enum CheckpointReading: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// Foundation, read from the process's memory.
    case inProcess
    /// AppKit, read from the archived macOS 27.2 cache file.
    case archivedCacheFile
    /// ControlCenter's arm64e slice, read alone.
    case standaloneFile

    var testDescription: String { rawValue }
}

/// The two layouts of the annotated text the check reads: each must name
/// every call on its line.
enum CheckpointTextStyle: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case aligned
    case compact

    var annotatedTextStyle: FunctionDisassembly.AnnotatedTextStyle {
        switch self {
        case .aligned: .aligned
        case .compact: .compact
        }
    }

    var testDescription: String { rawValue }
}

/// One reading's check: the sampled functions, their counted calls, and the
/// calls whose line did not name their target.
struct CheckpointMeasurement: Sendable {
    struct Counterexample: Sendable, CustomStringConvertible {
        let functionName: String
        let instructionAddress: UInt64
        let line: String
        let expectedName: String
        /// The target's kind and the route the call took, for sorting the
        /// counterexamples into categories.
        let category: String

        var description: String {
            "\(functionName) @ 0x\(String(instructionAddress, radix: 16)) [\(category)] expected \"\(expectedName)\" in: \(line)"
        }
    }

    let imageName: String
    let style: CheckpointTextStyle
    let functionCount: Int
    let callCount: Int
    let namedCallCount: Int
    /// Calls and tail calls of targets the check does not count — an
    /// indirect call, an unrecognized target, a Swift type's accessor —
    /// reported so that the counted share is read against them.
    let uncountedCallCount: Int
    let counterexamples: [Counterexample]

    func report(of reading: CheckpointReading) -> String {
        "C1 \(reading.rawValue) (\(imageName), \(style.rawValue)): \(functionCount) functions, \(callCount) calls, \(namedCallCount) named on their line; \(uncountedCallCount) indirect or other calls not counted"
    }

    var categorySummary: String {
        Dictionary(grouping: counterexamples, by: \.category)
            .map { "\($0.key): \($0.value.count)" }
            .sorted()
            .joined(separator: ", ")
    }
}

/// Each reading measured once, in both text styles, shared by the test that
/// asserts on it and the one that reports the counts.
enum CheckpointMeasurements {
    static let inProcess = Result { try measure(.inProcess) }
    static let archivedCacheFile = Result { try measure(.archivedCacheFile) }
    static let standaloneFile = Result { try measure(.standaloneFile) }

    static func measurement(of reading: CheckpointReading, style: CheckpointTextStyle) -> Result<CheckpointMeasurement, any Error> {
        let measurements = switch reading {
        case .inProcess: inProcess
        case .archivedCacheFile: archivedCacheFile
        case .standaloneFile: standaloneFile
        }
        return measurements.flatMap { measurementsByStyle -> Result<CheckpointMeasurement, any Error> in
            guard let measurement = measurementsByStyle[style] else { return .failure(MissingStyleMeasurement(style: style)) }
            return .success(measurement)
        }
    }

    private struct MissingStyleMeasurement: Error {
        let style: CheckpointTextStyle
    }

    private static func measure(_ reading: CheckpointReading) throws -> [CheckpointTextStyle: CheckpointMeasurement] {
        let (analyzer, imageIndex, requiredName) = try analyzerAndImage(for: reading)
        let sample = try AnnotatedDisassemblyCheckpointTests.sampledFunctions(of: analyzer, inImageAt: imageIndex, including: requiredName)
        let speller = DisplayNameSpeller(spelling: .demangled)
        var measurementsByStyle: [CheckpointTextStyle: CheckpointMeasurement] = [:]
        for style in CheckpointTextStyle.allCases {
            var callCount = 0
            var namedCallCount = 0
            var uncountedCallCount = 0
            var counterexamples: [CheckpointMeasurement.Counterexample] = []
            for function in sample {
                let text = try analyzer.disassembly(of: function).annotatedText(style: style.annotatedTextStyle)
                let linesByAddress = linesByInstructionAddress(in: text, style: style, functionStart: function.location.address)
                let calls = analyzer.references(madeBy: function).filter { $0.kind == .call || $0.kind == .tailCall }
                for call in calls {
                    guard let expectedName = expectedName(of: call.target, in: analyzer, speller: speller) else {
                        uncountedCallCount += 1
                        continue
                    }
                    callCount += 1
                    let line = linesByAddress[call.instructionAddress] ?? "(no line at this address)"
                    if line.contains(expectedName) {
                        namedCallCount += 1
                    } else {
                        counterexamples.append(.init(
                            functionName: AnnotatedDisassemblyCheckpointTests.describe(function),
                            instructionAddress: call.instructionAddress,
                            line: line,
                            expectedName: expectedName,
                            category: "\(targetKind(of: call.target, callingImageIndex: imageIndex)) via \(call.route)"
                        ))
                    }
                }
            }
            measurementsByStyle[style] = CheckpointMeasurement(
                imageName: (analyzer.imagePaths[imageIndex] as NSString).lastPathComponent,
                style: style,
                functionCount: sample.count,
                callCount: callCount,
                namedCallCount: namedCallCount,
                uncountedCallCount: uncountedCallCount,
                counterexamples: counterexamples
            )
        }
        return measurementsByStyle
    }

    private static func analyzerAndImage(for reading: CheckpointReading) throws -> (CrossReferenceAnalyzer, Int, String?) {
        switch reading {
        case .inProcess:
            let analyzer = try #require(SharedAnalyzer.analyzer, "needs an arm64 process with a dyld shared cache")
            let imageIndex = try #require(analyzer.imagePaths.firstIndex { $0.hasSuffix(AnnotatedDisassemblyCheckpointTests.foundationSuffix) })
            return (analyzer, imageIndex, AnnotatedDisassemblyCheckpointTests.operationStartName)
        case .archivedCacheFile:
            let cachePath = AnnotatedDisassemblyCheckpointTests.archivedCachePath
            try #require(FileManager.default.fileExists(atPath: cachePath), "no archived macOS 27.2 cache at \(cachePath)")
            let analyzer = try CrossReferenceAnalyzer(dyldCache: FullDyldCache(url: URL(fileURLWithPath: cachePath)))
            let imageIndex = try #require(analyzer.imagePaths.firstIndex { $0.hasSuffix(AnnotatedDisassemblyCheckpointTests.appKitSuffix) })
            return (analyzer, imageIndex, nil)
        case .standaloneFile:
            let path = AnnotatedDisassemblyCheckpointTests.standalonePath
            let file: MachOFile
            switch try MachOKit.loadFromFile(url: URL(fileURLWithPath: path)) {
            case .machO(let machO):
                file = machO
            case .fat(let fatFile):
                let slices = try fatFile.machOFiles()
                file = try #require(
                    slices.first { $0.header.cpuSubType == .arm64(.arm64e) } ?? slices.first { $0.header.cpuType == .arm64 },
                    "no arm64 slice in \(path)"
                )
            }
            return (try CrossReferenceAnalyzer(machOFiles: [file]), 0, nil)
        }
    }

    /// Each instruction line of an annotated text by the address of its
    /// instruction: the address an aligned line starts with, the function's
    /// start plus the offset (`+0x1c`) a compact line starts with. The
    /// header is left out: an unnamed function's header also starts with its
    /// first instruction's address.
    private static func linesByInstructionAddress(in text: String, style: CheckpointTextStyle, functionStart: UInt64) -> [UInt64: String] {
        let prefix = switch style {
        case .aligned: "0x"
        case .compact: "+0x"
        }
        var linesByAddress: [UInt64: String] = [:]
        for line in text.split(separator: "\n").dropFirst() {
            guard line.hasPrefix(prefix), let separator = line.firstIndex(of: " "),
                  let number = UInt64(line[line.index(line.startIndex, offsetBy: prefix.count)..<separator], radix: 16)
            else { continue }
            let address = style == .compact ? functionStart + number : number
            linesByAddress[address] = String(line)
        }
        return linesByAddress
    }

    /// The name a call's line must carry: a function's display name — its
    /// address when nothing names it — an imported symbol's display name, a
    /// sent selector. `nil` for a target the check does not count.
    private static func expectedName(of target: CodeReferenceTarget, in analyzer: CrossReferenceAnalyzer, speller: DisplayNameSpeller) -> String? {
        switch target {
        case .function(let location):
            guard let function = analyzer.function(containing: location), let name = function.name else {
                return "0x" + String(location.address, radix: 16)
            }
            return speller.displayName(of: name)
        case .importedSymbol(let name):
            return speller.displayName(ofSymbol: name)
        case .messageSend(let selector, _), .superMessageSend(let selector, _):
            return selector
        default:
            return nil
        }
    }

    private static func targetKind(of target: CodeReferenceTarget, callingImageIndex: Int) -> String {
        switch target {
        case .function(let location):
            location.imageIndex == callingImageIndex ? "function in the same image" : "function in another image"
        case .importedSymbol: "importedSymbol"
        case .messageSend: "messageSend"
        case .superMessageSend: "superMessageSend"
        default: "other"
        }
    }
}
