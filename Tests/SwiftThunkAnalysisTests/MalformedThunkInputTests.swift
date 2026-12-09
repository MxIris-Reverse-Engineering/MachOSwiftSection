import Foundation
import Testing
import MachOKit
import MachOFoundation
@_spi(Internals) import MachOAddressResolution
@testable import SwiftThunkAnalysis
import SwiftSectionFixtureSupport

/// What the thunk analysis is handed when a binary is not what the compiler
/// writes, or a host hands it an address from another image — each used to
/// stop or hang the process (2026-12-04 codebase audit, findings 11 to 13).
/// Each runs in a child process.
@Suite
struct MalformedThunkInputTests {
    // MARK: - A word that is no metadata kind (finding 11)

    /// A thunk that returns an address it built is taken to return type
    /// metadata, whose first word is its kind. A word wider than 32 bits —
    /// any pointer — was narrowed with `numericCast`, which traps. The
    /// fixture's class metadata holds one: its superclass word, a bind to
    /// `_TtCs12_SwiftObject`, with nothing named at its address.
    @Test func aWordWiderThanAKindNamesNoType() async {
        await #expect(processExitsWith: .success) {
            exit(Self.nameTheClassMetadatasSuperclassWord())
        }
    }

    private static func nameTheClassMetadatasSuperclassWord() -> Int32 {
        do {
            let library = try FixtureCompiler.shared.dynamicLibrary(
                named: "MetadataKindWordFixture",
                language: .swift,
                source: "public final class FixtureAnchor {}",
                arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
            )
            let machOFile = try HostSlice.machOFile(at: library)
            let addressSpace = ImageAddressSpace(of: machOFile)
            // The one class's metadata, `…CN`.
            guard let classMetadata = machOFile.symbols.first(where: { $0.name.hasPrefix("_$s") && $0.name.hasSuffix("AnchorCN") }),
                  let classMetadataAddress = addressSpace.address(forSymbolValue: classMetadata.offset)
            else { return 3 }
            let superclassWordAddress = classMetadataAddress + 8
            guard let superclassWordOffset = addressSpace.offset(forAddress: superclassWordAddress) else { return 4 }
            let superclassWord: UInt64 = try machOFile.readElement(offset: superclassWordOffset)
            guard superclassWord > UInt64(UInt32.max) else { return 5 }
            return MetadataNaming.typeNode(forMetadataAt: superclassWordAddress, addressSpace: addressSpace, in: machOFile) == nil ? EXIT_SUCCESS : 2
        } catch {
            return EXIT_FAILURE
        }
    }

    // MARK: - A descriptor word whose rebase target carries the top bit

    /// A value metadata record's second word is its descriptor, read
    /// through `resolveRebase(fileOffset:)`. Since MachOKitExtensions 3.7.2
    /// that answers a target carrying the top bit — a Swift string object's
    /// pointer has it, which a chained fixup keeps in `high8` — as an offset
    /// of 2^63 or more, and converting it with `Int(_:)` traps. The fixture
    /// lays out a record with a struct kind whose descriptor word is such a
    /// pointer; no descriptor lives there, so it names nothing.
    @Test func aDescriptorWordCarryingTheTopBitNamesNoType() async {
        await #expect(processExitsWith: .success) {
            exit(Self.nameARecordWhoseDescriptorWordCarriesTheTopBit())
        }
    }

    private static func nameARecordWhoseDescriptorWordCarriesTheTopBit() -> Int32 {
        do {
            let library = try FixtureCompiler.shared.dynamicLibrary(
                named: "TopBitDescriptorWordFixture",
                language: .c,
                source: """
                char descriptorStandIn = 1;
                /* A struct metadata record's shape: the kind (0x200), then the descriptor. */
                struct { unsigned long long kind; char *descriptor; } topBitMetadataRecord = {
                    0x200, &descriptorStandIn + 0x8000000000000000ULL
                };
                """,
                arguments: ["-target", "arm64-apple-macosx15.0"]
            )
            let machOFile = try HostSlice.machOFile(at: library)
            let addressSpace = ImageAddressSpace(of: machOFile)
            guard let record = machOFile.symbols.first(where: { $0.name == "_topBitMetadataRecord" }),
                  let recordAddress = addressSpace.address(forSymbolValue: record.offset),
                  let recordOffset = addressSpace.offset(forAddress: recordAddress)
            else { return 3 }
            // The precondition the trap needs: the target is answered with
            // its top bit.
            guard let target = machOFile.resolveRebase(fileOffset: recordOffset + 8), target >= 1 << 63 else { return 4 }
            return MetadataNaming.typeNode(forMetadataAt: recordAddress, addressSpace: addressSpace, in: machOFile) == nil ? EXIT_SUCCESS : 2
        } catch {
            return EXIT_FAILURE
        }
    }

    // MARK: - An address carrying the top bit, in a cache image

    /// A cache image's address space turns an address into an offset from
    /// the shared region's start, and an address carrying the top bits — a
    /// word the evaluator loaded out of the image's data — into one of 2^63
    /// or more, which no `Int` holds. MachOKitExtensions answers it `nil`
    /// (`Int(exactly:)`, since before 3.5.0; this package needs 3.7.2), so
    /// naming metadata at such an address, and demangling a mangled-name
    /// reference there, answer nothing rather than stop the process
    /// (ReviewAdjudications A113).
    @Test(.enabled(if: FullDyldCache.cachedHost != nil, "needs the host's dyld shared cache"))
    func metadataAtAnAddressCarryingTheTopBitNamesNoType() async {
        await #expect(processExitsWith: .success) {
            exit(Self.nameTopBitAddressInACacheImage(asMangledNameReference: false))
        }
    }

    @Test(.enabled(if: FullDyldCache.cachedHost != nil, "needs the host's dyld shared cache"))
    func mangledNameReferenceAtAnAddressCarryingTheTopBitNamesNoType() async {
        await #expect(processExitsWith: .success) {
            exit(Self.nameTopBitAddressInACacheImage(asMangledNameReference: true))
        }
    }

    private static let topBitAddress: UInt64 = 0xFFFF_FFF0_0000_1000

    private static func nameTopBitAddressInACacheImage(asMangledNameReference: Bool) -> Int32 {
        guard let cache = FullDyldCache.cachedHost?.mainCache, let swiftUI = cache.machOFile(named: .SwiftUI) else { return 3 }
        if asMangledNameReference {
            let builder = ThunkTypeNodeBuilder(machO: swiftUI, environment: MachOThunkEnvironment(machO: swiftUI), ownerLayout: .unknown)
            return builder.typeNode(for: .instantiatedFromMangledName(argumentAddresses: [topBitAddress])) == nil ? EXIT_SUCCESS : 2
        }
        return MetadataNaming.typeNode(forMetadataAt: topBitAddress, addressSpace: ImageAddressSpace(of: swiftUI), in: swiftUI) == nil ? EXIT_SUCCESS : 2
    }

    // MARK: - Loops in every followed function (finding 12)

    /// Every call the evaluator cannot name it follows into the callee, a
    /// run of each at most 1024 steps — but the bound was per run, so
    /// functions three deep that each loop around a call to the next ran
    /// about 512³ × 1024 steps. Counted here by the calls the environment is
    /// asked to name, with a ceiling that ends the child.
    private final class CountingEnvironment: ThunkEvaluationEnvironment {
        static let calleeQueryCeiling = 1_000_000
        static let ceilingExitCode: Int32 = 3

        let functionsByAddress: [UInt64: [ThunkInstruction]]
        private var calleeQueryCount = 0

        init(functionsByAddress: [UInt64: [ThunkInstruction]]) {
            self.functionsByAddress = functionsByAddress
        }

        func callee(at address: UInt64) -> ThunkCallee {
            calleeQueryCount += 1
            if calleeQueryCount > Self.calleeQueryCeiling { exit(Self.ceilingExitCode) }
            return .unknown
        }

        func pointer(at address: UInt64) -> UInt64? { nil }
        func slotSymbolName(at address: UInt64) -> String? { nil }
        func instructions(ofFunctionAt address: UInt64) -> [ThunkInstruction]? { functionsByAddress[address] }
    }

    /// Function `level` at `entry(level)`: call the next level, then branch
    /// back to the call on a register nothing set — which the policy
    /// decides, here always back round the loop.
    private static func entry(ofLevel level: Int) -> UInt64 { 0x10_0000 * UInt64(level + 1) }

    private static func loopingFunction(ofLevel level: Int) -> [ThunkInstruction] {
        let entry = entry(ofLevel: level)
        return [
            ThunkInstruction(address: entry, operation: .call(target: Self.entry(ofLevel: level + 1)), mnemonic: "bl"),
            ThunkInstruction(address: entry + 4, operation: .branchIfNotZero(register: ThunkRegister(number: 9), target: entry), mnemonic: "cbnz"),
            ThunkInstruction(address: entry + 8, operation: .returnFromFunction, mnemonic: "ret"),
        ]
    }

    @Test func followedLoopsShareOneStepBudget() async {
        await #expect(processExitsWith: .success) {
            exit(Self.runNestedLoops())
        }
    }

    private static func runNestedLoops() -> Int32 {
        var functionsByAddress: [UInt64: [ThunkInstruction]] = [:]
        for level in 1 ... 5 {
            functionsByAddress[entry(ofLevel: level)] = loopingFunction(ofLevel: level)
        }
        let environment = CountingEnvironment(functionsByAddress: functionsByAddress)
        var evaluator = ThunkTypeEvaluator(environment: environment, instructions: loopingFunction(ofLevel: 0))
        _ = evaluator.run(policy: .assumeConditionTrue)
        return EXIT_SUCCESS
    }

    // MARK: - An implementation below the image (finding 13)

    /// In-process, an ObjC method's IMP is resolved against the image of the
    /// class being read; a category method another image adds, loaded below
    /// it, resolves to a negative offset. The thunk reader turned it into an
    /// unsigned address, which traps.
    @Test func anImplementationBelowTheImageReferencesNothing() async {
        await #expect(processExitsWith: .success) {
            exit(Self.readAnImplementationBelowTheImage())
        }
    }

    private static func readAnImplementationBelowTheImage() -> Int32 {
        guard let image = MachOImage(name: "libswiftCore") else { return 3 }
        let names = ObjCMethodThunkReferences.referencedSwiftSymbolNames(atImplementationOffset: -0x1000, in: image)
        return names.isEmpty ? EXIT_SUCCESS : 2
    }
}
