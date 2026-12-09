import Foundation
import Testing
@_spi(Internals) import Demangling
@testable import SwiftThunkAnalysis

/// A thunk with a version check answers both arms or nothing.
///
/// Read alone, one arm of `if #available` prints as the thunk's only,
/// unconditional type, and nothing in the output says whether it is the type
/// the current platform gets or the one an older system falls back to — a
/// real, fully-qualified type that may be the wrong one. Eudic's
/// `DictDownloadView.Body` printed its pre-macOS 13 type that way while its
/// satisfied arm was unreadable.
///
/// Driven from synthesized `cbz` thunks through ``AccessorThunkAnalyzer``
/// into the reader's naming step, with a tabled naming function: both ways
/// an arm goes missing are covered — the analyzer reads no candidate for it
/// (the arm builds rather than looks up), or its candidate cannot be named.
@Suite
struct AvailabilityArmCompletenessTests {
    private static let checkFunctionAddress: UInt64 = 0x1B67570E4
    private static let satisfiedAccessor: UInt64 = 0x1B6D2F858
    private static let notSatisfiedAccessor: UInt64 = 0x1B6D2F838

    private func instruction(_ operation: ThunkOperation, at address: UInt64) -> ThunkInstruction {
        ThunkInstruction(address: address, operation: operation, mnemonic: "test")
    }

    private func register(_ number: Int) -> ThunkRegister { ThunkRegister(number: number) }

    /// `__isPlatformVersionAtLeast(1, 13, 0, 0)`, then `cbz w0` past the
    /// satisfied arm. Each arm calls its accessor once when it looks one
    /// type up; given more calls, it builds its type and the analyzer reads
    /// no candidate for it.
    private func branchSplitThunk(satisfiedArmCallCount: Int = 1, notSatisfiedArmCallCount: Int = 1) -> [ThunkInstruction] {
        var instructions = [
            instruction(.moveImmediate(destination: register(0), value: 1), at: 0x2000),
            instruction(.moveImmediate(destination: register(1), value: 13), at: 0x2004),
            instruction(.moveImmediate(destination: register(2), value: 0), at: 0x2008),
            instruction(.moveImmediate(destination: register(3), value: 0), at: 0x200C),
            instruction(.call(target: Self.checkFunctionAddress), at: 0x2010),
        ]
        let satisfiedArmAddress: UInt64 = 0x2018
        let notSatisfiedArmAddress = satisfiedArmAddress + 4 + UInt64(satisfiedArmCallCount * 4) + 4
        let returnAddress = notSatisfiedArmAddress + 4 + UInt64(notSatisfiedArmCallCount * 4)
        instructions.append(instruction(.branchIfZero(register: register(0), target: notSatisfiedArmAddress), at: 0x2014))

        instructions.append(instruction(.moveImmediate(destination: register(0), value: 255), at: satisfiedArmAddress))
        var nextAddress = satisfiedArmAddress + 4
        for callIndex in 0 ..< satisfiedArmCallCount {
            instructions.append(instruction(.call(target: Self.satisfiedAccessor + UInt64(callIndex * 0x40)), at: nextAddress))
            nextAddress += 4
        }
        instructions.append(instruction(.branch(target: returnAddress), at: nextAddress))

        instructions.append(instruction(.moveImmediate(destination: register(0), value: 255), at: notSatisfiedArmAddress))
        nextAddress = notSatisfiedArmAddress + 4
        for callIndex in 0 ..< notSatisfiedArmCallCount {
            instructions.append(instruction(.call(target: Self.notSatisfiedAccessor + UInt64(callIndex * 0x40)), at: nextAddress))
            nextAddress += 4
        }
        instructions.append(instruction(.returnFromFunction, at: returnAddress))
        return instructions
    }

    /// Names the accessors in `namedAccessors`, and nothing else.
    private func naming(_ namedAccessors: [UInt64: Node]) -> (ThunkCandidate.Reference) -> Node? {
        { reference in
            guard case .metadataAccessor(let address) = reference else { return nil }
            return namedAccessors[address]
        }
    }

    private func intNode() throws -> Node { try demangleAsNodeTransient("$sSiD") }
    private func stringNode() throws -> Node { try demangleAsNodeTransient("$sSSD") }

    @Test func availabilityCheckWithAnUnreadableSatisfiedArmAnswersNothing() throws {
        // The analyzer reads both arms; the satisfied one cannot be named.
        let bothArmsAnalyzed = AccessorThunkAnalyzer.analyze(instructions: branchSplitThunk())
        #expect(bothArmsAnalyzed.candidates.count == 2)
        let unnamed = AccessorThunkReader.resolve(bothArmsAnalyzed, namingCandidateWith: naming([Self.notSatisfiedAccessor: try stringNode()]))
        #expect(unnamed.availabilityCheck?.major == 13)
        #expect(unnamed.underlyingTypes.isEmpty, "\(unnamed.underlyingTypes.map(\.condition))")
        #expect(unnamed.limitations.contains(.selectionNotRecognized))

        // The satisfied arm builds its type, so the analyzer reads no
        // candidate for it.
        let builtArm = AccessorThunkAnalyzer.analyze(instructions: branchSplitThunk(satisfiedArmCallCount: 4))
        #expect(builtArm.candidates.map(\.condition) == [.availabilityNotSatisfied])
        let unread = AccessorThunkReader.resolve(builtArm, namingCandidateWith: naming([
            Self.satisfiedAccessor: try intNode(),
            Self.notSatisfiedAccessor: try stringNode(),
        ]))
        #expect(unread.underlyingTypes.isEmpty, "\(unread.underlyingTypes.map(\.condition))")
        #expect(unread.limitations == [.branchIsNotASingleLookup(condition: .availabilitySatisfied, callCount: 4)])
    }

    @Test func availabilityCheckWithAnUnreadableFallbackArmAnswersNothing() throws {
        // The analyzer reads both arms; the fallback one cannot be named.
        let bothArmsAnalyzed = AccessorThunkAnalyzer.analyze(instructions: branchSplitThunk())
        let unnamed = AccessorThunkReader.resolve(bothArmsAnalyzed, namingCandidateWith: naming([Self.satisfiedAccessor: try intNode()]))
        #expect(unnamed.underlyingTypes.isEmpty, "\(unnamed.underlyingTypes.map(\.condition))")
        #expect(unnamed.limitations.contains(.selectionNotRecognized))

        // The fallback arm builds its type.
        let builtArm = AccessorThunkAnalyzer.analyze(instructions: branchSplitThunk(notSatisfiedArmCallCount: 4))
        #expect(builtArm.candidates.map(\.condition) == [.availabilitySatisfied])
        let unread = AccessorThunkReader.resolve(builtArm, namingCandidateWith: naming([
            Self.satisfiedAccessor: try intNode(),
            Self.notSatisfiedAccessor: try stringNode(),
        ]))
        #expect(unread.underlyingTypes.isEmpty, "\(unread.underlyingTypes.map(\.condition))")
        #expect(unread.limitations == [.branchIsNotASingleLookup(condition: .availabilityNotSatisfied, callCount: 4)])

        // A check whose arguments did not read (one is negative) still told
        // the arms apart: the same rule holds.
        let uncheckedProgram = AccessorThunkProgram(
            availabilityCheck: nil,
            candidates: [ThunkCandidate(reference: .metadataAccessor(address: Self.satisfiedAccessor), condition: .availabilitySatisfied)],
            limitations: [.branchIsNotASingleLookup(condition: .availabilityNotSatisfied, callCount: 4)]
        )
        let unchecked = AccessorThunkReader.resolve(uncheckedProgram, namingCandidateWith: naming([Self.satisfiedAccessor: try intNode()]))
        #expect(unchecked.underlyingTypes.isEmpty)
    }

    /// Guard: both arms named answers both, the satisfied arm first.
    @Test func availabilityCheckWithBothArmsReadAnswersBoth() async throws {
        let program = AccessorThunkAnalyzer.analyze(instructions: branchSplitThunk())
        let resolved = AccessorThunkReader.resolve(program, namingCandidateWith: naming([
            Self.satisfiedAccessor: try intNode(),
            Self.notSatisfiedAccessor: try stringNode(),
        ]))
        #expect(resolved.limitations.isEmpty)
        #expect(resolved.availabilityCheck?.major == 13)
        #expect(resolved.underlyingTypes.map(\.condition) == [.availabilitySatisfied, .availabilityNotSatisfied])
        var printed: [String] = []
        for underlyingType in resolved.underlyingTypes {
            printed.append(await underlyingType.typeNode.print(using: DemangleOptions.default))
        }
        #expect(printed == ["Swift.Int", "Swift.String"])
    }

    /// Guard: a thunk without a version check has one answer and keeps it;
    /// when that answer cannot be named it stays a placeholder, as before.
    @Test func thunkWithoutAvailabilityCheckIsUnaffected() async throws {
        let program = AccessorThunkProgram(
            availabilityCheck: nil,
            candidates: [ThunkCandidate(reference: .metadataAccessor(address: Self.satisfiedAccessor), condition: .unconditional)],
            limitations: []
        )
        let resolved = AccessorThunkReader.resolve(program, namingCandidateWith: naming([Self.satisfiedAccessor: try intNode()]))
        #expect(resolved.limitations.isEmpty)
        #expect(resolved.underlyingTypes.map(\.condition) == [.unconditional])
        let underlyingType = try #require(resolved.underlyingTypes.first)
        let printed = await underlyingType.typeNode.print(using: DemangleOptions.default)
        #expect(printed == "Swift.Int")

        let unnamed = AccessorThunkReader.resolve(program, namingCandidateWith: naming([:]))
        #expect(unnamed.underlyingTypes.isEmpty)
        #expect(unnamed.limitations == [.selectionNotRecognized])
    }
}
