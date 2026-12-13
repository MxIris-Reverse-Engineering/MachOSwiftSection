import Foundation
import MachOKit
import MachOSwiftSection
import Semantic
import SwiftSectionUtilities
@_spi(Internals) import SwiftInspection
import Demangling
import OrderedCollections
import SwiftDeclarationRendering

package struct AssociatedTypeDumper<MachO: MachOFieldLayoutRenderable>: ConformedDumper {
    package let dumped: AssociatedType

    package let configuration: DumperConfiguration

    package let machO: MachO

    package init(_ dumped: AssociatedType, using configuration: DumperConfiguration, in machO: MachO) {
        self.dumped = dumped
        self.configuration = configuration
        self.machO = machO
    }

    private var demangleResolver: DemangleResolver {
        configuration.demangleResolver
    }

    package var declaration: SemanticString {
        get async throws {
            Keyword(.extension)

            Space()

            let typeName = try await typeName

            typeName

            Standard(":")

            Space()

            try await protocolName
        }
    }

    @SemanticStringBuilder
    package var records: SemanticString {
        get async throws {
            for (offset, record) in dumped.records.offsetEnumerated() {
                let recordName = try record.name(in: machO.context)
                let witnessMangledName = try record.substitutedTypeName(in: machO.context)
                // The dump's spelling of a reference that could not be
                // expanded names the owner declaration in a trailing comment;
                // the interface's, the indexer's default, does not.
                let resolution = try SymbolicDemangler.demangleType(for: witnessMangledName, in: machO.context)
                    .resolveOpaqueTypeCollectingConditionalCandidates(witnessMangledName: witnessMangledName, conformingTypeName: dumped.conformingTypeName, in: machO, spelling: .annotated)

                // Every branch of an availability-conditional witness, above
                // the `typealias` that shows the newest platform's one — and
                // every hop of a projected member, above the answer.
                let commentLines = try await resolution.conditionalWitnessCommentLines(associatedTypeName: recordName, resolvedBy: demangleResolver)
                    + resolution.projectedMemberCommentLines(associatedTypeName: recordName, resolvedBy: demangleResolver)
                for line in commentLines {
                    BreakLine()

                    Indent(level: 1)

                    Comment(line)
                }

                BreakLine()

                Indent(level: 1)

                Keyword(.typealias)

                Space()

                TypeDeclaration(kind: .other, recordName)

                Space()

                Standard("=")

                Space()

                try await demangleResolver.resolve(for: resolution.node)

                if offset.isEnd {
                    BreakLine()
                }
            }
        }
    }

    package var body: SemanticString {
        get async throws {
            // The associated types of a conformance of a private type, or to
            // a private protocol, are declared in that type's or protocol's
            // file (evolution proposal `private-declaration-source-files`).
            configuration.privateDeclarationSourceFileComments(
                for: [
                    try? SymbolicDemangler.demangleType(for: dumped.conformingTypeName, in: machO.context),
                    try? SymbolicDemangler.demangleType(for: dumped.protocolTypeName, in: machO.context),
                ].compactMap { $0 },
                indentationLevel: 0
            )

            try await declaration

            Space()

            Standard("{")

            try await records

            Standard("}")
        }
    }

    package var typeName: SemanticString {
        get async throws {
            try await dumped.dumpedTypeName(using: demangleResolver, in: machO.context)
        }
    }

    package var protocolName: SemanticString {
        get async throws {
            try await dumped.dumpedProtocolName(using: demangleResolver, in: machO.context)
        }
    }
}
