import Foundation
import Testing
import MachOKit
import MachOFoundation
import OrderedCollections
@testable import MachOSwiftSection
@testable import SwiftDeclarationRendering
import SwiftThunkAnalysis
import Demangling
@testable import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport

/// A stand-in for `SwiftThunkAnalysis`: answers from a table keyed by the
/// thunk offset the kind-9 node carries, so the rewriter's contract can be
/// pinned without a disassembler or a binary that happens to contain an
/// availability-conditional opaque type (the fixture does not).
private struct TabledAccessorThunkResolver: AccessorThunkResolving {
    let candidatesByThunkOffset: [Int: [ConditionalUnderlyingType]]

    func underlyingTypes(forAccessorThunkAt offset: Int, in machO: MachOFile, ownerLayout: AccessorThunkOwnerLayout) -> [ConditionalUnderlyingType] {
        candidatesByThunkOffset[offset] ?? []
    }
}

/// The kind-9 rewriter's substitution contract (evolution proposal
/// `offline-opaque-accessor-thunk-resolution`): the current platform's branch
/// by default, any other branch on request, every branch recorded, and a
/// thunk the resolver cannot read left in place — where it prints as
/// `accessor function at N` inside its type rather than erasing the type.
@Suite(.serialized)
final class AccessorFunctionReferenceRewriterTests: MachOSwiftSectionFixtureTests, @unchecked Sendable {
    private static let thunkOffset = 4096

    private func standardLibraryTypeNode(named name: String) -> Node {
        let moduleNode = Node.create(kind: .module, contents: .text("Swift"))
        let identifierNode = Node.create(kind: .identifier, contents: .text(name))
        return Node.create(kind: .type, children: [Node.create(kind: .structure, children: [moduleNode, identifierNode])])
    }

    /// `M.Box<accessor function at 4096>` — the shape a resolved opaque
    /// underlying type has when its argument is a kind-9 reference.
    private func boxTypeNodeAroundAccessorReference() -> Node {
        let moduleNode = Node.create(kind: .module, contents: .text("M"))
        let identifierNode = Node.create(kind: .identifier, contents: .text("Box"))
        let boxNode = Node.create(kind: .type, children: [Node.create(kind: .structure, children: [moduleNode, identifierNode])])
        let accessorReferenceNode = Node.create(kind: .accessorFunctionReference, index: UInt64(Self.thunkOffset))
        let argumentListNode = Node.create(kind: .typeList, children: [Node.create(kind: .type, children: [accessorReferenceNode])])
        return Node.create(kind: .type, children: [Node.create(kind: .boundGenericStructure, children: [boxNode, argumentListNode])])
    }

    private func twoBranchResolver() -> TabledAccessorThunkResolver {
        let satisfied = PlatformAvailabilityCondition(platform: 1, major: 26, minor: 0, patch: 0, isSatisfiedBranch: true)
        let notSatisfied = PlatformAvailabilityCondition(platform: 1, major: 26, minor: 0, patch: 0, isSatisfiedBranch: false)
        return TabledAccessorThunkResolver(candidatesByThunkOffset: [
            Self.thunkOffset: [
                ConditionalUnderlyingType(availability: satisfied, typeNode: standardLibraryTypeNode(named: "Int")),
                ConditionalUnderlyingType(availability: notSatisfied, typeNode: standardLibraryTypeNode(named: "String")),
            ],
        ])
    }

    private func reader(resolvedBy resolver: TabledAccessorThunkResolver) -> AccessorThunkReferenceReader<MachOFile> {
        AccessorThunkReferenceReader(machO: machOFile, position: .imageOffset, resolver: resolver)
    }

    private var thunk: AccessorThunkIdentity { AccessorThunkIdentity(ofThunkAt: Self.thunkOffset, in: machOFile) }

    @MainActor
    @Test func substitutesTheCurrentBranchByDefault() throws {
        let rewriter = Node.AccessorFunctionReferenceRewriter(reader: reader(resolvedBy: twoBranchResolver()))
        let rewritten = rewriter.rewrite(boxTypeNodeAroundAccessorReference())
        #expect(rewritten.print(using: .default) == "M.Box<Swift.Int>")
        #expect(rewriter.didResolveAnyReference)
    }

    @MainActor
    @Test func honorsABranchSelection() throws {
        let rewriter = Node.AccessorFunctionReferenceRewriter(
            reader: reader(resolvedBy: twoBranchResolver()),
            state: Node.OpaqueTypeRewriteState(branchSelection: [thunk: 1])
        )
        let rewritten = rewriter.rewrite(boxTypeNodeAroundAccessorReference())
        #expect(rewritten.print(using: .default) == "M.Box<Swift.String>")
    }

    @MainActor
    @Test func recordsEveryBranchInTheLedger() throws {
        let ledger = Node.AccessorThunkCandidateLedger()
        let rewriter = Node.AccessorFunctionReferenceRewriter(
            reader: reader(resolvedBy: twoBranchResolver()),
            state: Node.OpaqueTypeRewriteState(candidateLedger: ledger)
        )
        _ = rewriter.rewrite(boxTypeNodeAroundAccessorReference())
        let recorded = try #require(ledger.candidatesByThunk[thunk])
        #expect(recorded.map { $0.typeNode.print(using: .default) } == ["Swift.Int", "Swift.String"])
        #expect(recorded.map { $0.availability?.isSatisfiedBranch } == [true, false])
    }

    /// An unreadable thunk is not a reason to lose the type around it: the
    /// reference stays and prints with the same wording a kind-9 field record
    /// gets, inside an otherwise complete type.
    @MainActor
    @Test func leavesAnUnreadableThunkInPlace() throws {
        let resolver = TabledAccessorThunkResolver(candidatesByThunkOffset: [:])
        let rewriter = Node.AccessorFunctionReferenceRewriter(reader: reader(resolvedBy: resolver))
        let rewritten = rewriter.rewrite(boxTypeNodeAroundAccessorReference())
        #expect(rewritten.print(using: .default) == "M.Box<accessor function at \(Self.thunkOffset)>")
        #expect(!rewriter.didResolveAnyReference)
    }

    @MainActor
    @Test func aSelectionBeyondTheBranchesLeavesTheReferenceInPlace() throws {
        let rewriter = Node.AccessorFunctionReferenceRewriter(
            reader: reader(resolvedBy: twoBranchResolver()),
            state: Node.OpaqueTypeRewriteState(branchSelection: [thunk: 5])
        )
        let rewritten = rewriter.rewrite(boxTypeNodeAroundAccessorReference())
        #expect(rewritten.print(using: .default) == "M.Box<accessor function at \(Self.thunkOffset)>")
        #expect(!rewriter.didResolveAnyReference)
    }

    /// A loaded image's thunk is asked for at the offset its own file has it
    /// at, wherever the reference counts from: the image's header for a
    /// field, the process for an opaque type.
    @MainActor
    @Test(arguments: [AccessorThunkReferencePosition.imageOffset, .processAddress])
    func readsALoadedImagesThunkInItsFile(_ position: AccessorThunkReferencePosition) throws {
        let imageDescriptor = try #require(try machOImage.swift.typeContextDescriptors.first).typeContextDescriptor
        let fileDescriptor = try #require(try machOFile.swift.typeContextDescriptors.first).typeContextDescriptor
        let resolver = TabledAccessorThunkResolver(candidatesByThunkOffset: [
            fileDescriptor.offset: [ConditionalUnderlyingType(availability: nil, typeNode: standardLibraryTypeNode(named: "Int"))],
        ])
        let index = switch position {
        case .imageOffset: imageDescriptor.offset
        case .processAddress: Int(bitPattern: machOImage.ptr) + imageDescriptor.offset
        }
        let referenceNode = Node.create(kind: .type, children: [Node.create(kind: .accessorFunctionReference, index: UInt64(index))])
        let rewritten = AccessorThunkResolution.$taskResolver.withValue(resolver) {
            Node.AccessorFunctionReferenceRewriter(reader: AccessorThunkReferenceReader(machO: machOImage, position: position)).rewrite(referenceNode)
        }
        #expect(rewritten.print(using: .default) == "Swift.Int")
    }

    /// What a file's thunk yields may refer into that file. Expanded, the
    /// reference is gone; left over, it is a number the process would read
    /// as something else, so the placeholder stays.
    @MainActor
    @Test func keepsThePlaceholderWhenAnAnswerStillRefersIntoTheFile() throws {
        let imageDescriptor = try #require(try machOImage.swift.typeContextDescriptors.first).typeContextDescriptor
        let fileDescriptor = try #require(try machOFile.swift.typeContextDescriptors.first).typeContextDescriptor
        let unreadableReferenceNode = Node.create(kind: .type, children: [Node.create(kind: .accessorFunctionReference, index: 12)])
        let resolver = TabledAccessorThunkResolver(candidatesByThunkOffset: [
            fileDescriptor.offset: [
                ConditionalUnderlyingType(availability: nil, typeNode: standardLibraryTypeNode(named: "Int")),
                ConditionalUnderlyingType(availability: nil, typeNode: unreadableReferenceNode),
            ],
        ])
        let referenceNode = Node.create(kind: .type, children: [Node.create(kind: .accessorFunctionReference, index: UInt64(imageDescriptor.offset))])
        let rewritten = AccessorThunkResolution.$taskResolver.withValue(resolver) {
            Node.AccessorFunctionReferenceRewriter(reader: AccessorThunkReferenceReader(machO: machOImage, position: .imageOffset)).rewrite(referenceNode)
        }
        #expect(rewritten.print(using: .default) == "accessor function at \(imageDescriptor.offset)")
    }
}
