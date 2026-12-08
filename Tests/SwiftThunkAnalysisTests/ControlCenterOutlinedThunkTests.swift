import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
import Demangling
@_spi(Internals) import SwiftInspection
import SwiftSectionFixtureSupport
@testable import SwiftThunkAnalysis

/// The ControlCenter build the offsets were measured in. Outside the suite:
/// a suite's trait naming a member of the suite itself is a circular
/// reference to the `@Suite` macro.
enum ControlCenterSample {
    static let path = "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter"
    static let arm64eSliceUUID = UUID(uuidString: "885273CF-C396-3570-834A-4A4048452FD9")!

    /// The slice whose `LC_UUID` is the one the offsets were measured in;
    /// `nil` when the file is missing or is another build.
    static func gatedSlice() -> MachOFile? {
        guard FileManager.default.fileExists(atPath: path),
              let file = try? MachOKit.loadFromFile(url: URL(fileURLWithPath: path))
        else { return nil }
        let slices: [MachOFile]
        switch file {
        case .machO(let machOFile):
            slices = [machOFile]
        case .fat(let fatFile):
            guard let fatSlices = try? fatFile.machOFiles() else { return nil }
            slices = fatSlices
        }
        return slices.first { slice in
            slice.loadCommands.info(of: LoadCommand.uuid)?.uuid == arm64eSliceUUID
        }
    }

    static let sliceIsAvailable = gatedSlice() != nil
}

/// The four accessor thunks of macOS 27.2's ControlCenter that the
/// outlined-accessor-thunks proposal set out to read: the first app sample
/// built for size, where the machine outliner moved the version check's
/// arguments, the accessors' arguments and an opaque type descriptor's
/// address into frameless helpers.
///
/// Measured before that proposal (release CLI on `next` at bd1bf034):
/// `interface -a arm64e` printed seven `accessor function at N` lines for
/// these four thunks (30116 three times, 42092 twice), and one branch
/// comment.
///
/// Gated on the arm64e slice's `LC_UUID`: the offsets below belong to that
/// build alone, and any other is skipped rather than read at the wrong
/// addresses.
@Suite(.serialized, .enabled(if: ControlCenterSample.sliceIsAvailable, "needs macOS 27.2's ControlCenter (arm64e LC_UUID 885273CF-C396-3570-834A-4A4048452FD9)"))
struct ControlCenterOutlinedThunkTests {
    /// One thunk: where it is, the version it checks, and a fragment of the
    /// type each branch prints as, satisfied branch first.
    struct ExpectedThunk: Sendable, CustomTestStringConvertible {
        let offset: Int
        let major: UInt32
        let minor: UInt32
        let satisfiedFragment: String
        let notSatisfiedFragment: String

        var testDescription: String { "thunk at \(offset)" }
    }

    static let expectedThunks: [ExpectedThunk] = [
        // `staticAllowsWindowActivationEvents()` against
        // `allowsWindowActivationEvents(_:)`: two opaque types of SwiftUI,
        // the descriptor of one bound by name; the thunk's own first
        // parameter is the argument of each.
        ExpectedThunk(
            offset: 42092,
            major: 26,
            minor: 0,
            satisfiedFragment: "staticAllowsWindowActivationEvents",
            notSatisfiedFragment: "allowsWindowActivationEvents"
        ),
        ExpectedThunk(
            offset: 42264,
            major: 26,
            minor: 4,
            satisfiedFragment: "SwiftUI.ModifiedContent<A, SwiftUI._TaskModifier2>",
            notSatisfiedFragment: "SwiftUI.ModifiedContent<A, SwiftUI._TaskModifier>"
        ),
        ExpectedThunk(
            offset: 6044136,
            major: 26,
            minor: 4,
            satisfiedFragment: "SwiftUI.ModifiedContent<A, SwiftUI._TaskValueModifier2<A1>>",
            notSatisfiedFragment: "SwiftUI.ModifiedContent<A, SwiftUI._TaskValueModifier<A1>>"
        ),
        ExpectedThunk(
            offset: 30116,
            major: 26,
            minor: 0,
            satisfiedFragment: "SwiftUI._TagTraitWritingModifier",
            notSatisfiedFragment: "SwiftUI._TraitWritingModifier<SwiftUI.TagValueTraitKey"
        ),
    ]

    private static let macOSPlatform: UInt32 = 1

    @Test(arguments: expectedThunks)
    func controlCenterOutlinedThunksAllRead(expected: ExpectedThunk) async throws {
        let machOFile = try #require(ControlCenterSample.gatedSlice())
        let thunksByOffset = try ReachableAccessorThunks.thunksByOffset(in: machOFile)
        let ownerLayout = try #require(thunksByOffset[expected.offset], "no associated-type witness leads to the thunk at \(expected.offset); reachable: \(thunksByOffset.keys.sorted())")

        let resolved = try AccessorThunkReader.read(thunkAtOffset: expected.offset, in: machOFile, ownerLayout: ownerLayout)

        #expect(resolved.limitations.isEmpty, "\(resolved.limitations)")
        let availabilityCheck = try #require(resolved.availabilityCheck, "no version check read; limitations: \(resolved.limitations)")
        #expect(
            [availabilityCheck.platform, availabilityCheck.major, availabilityCheck.minor, availabilityCheck.patch] == [Self.macOSPlatform, expected.major, expected.minor, 0],
            "\(availabilityCheck)"
        )
        var branches: [(condition: ThunkCandidate.Condition, text: String)] = []
        for underlyingType in resolved.underlyingTypes {
            branches.append((underlyingType.condition, await underlyingType.typeNode.print(using: DemangleOptions.default)))
        }
        try #require(branches.count == 2, "\(branches)")
        #expect(branches.map(\.condition) == [.availabilitySatisfied, .availabilityNotSatisfied], "\(branches)")
        #expect(branches[0].text.contains(expected.satisfiedFragment), "\(branches[0].text)")
        #expect(branches[1].text.contains(expected.notSatisfiedFragment), "\(branches[1].text)")
        for branch in branches {
            #expect(!branch.text.contains("accessor function at"), "\(branch.text)")
        }
    }
}
