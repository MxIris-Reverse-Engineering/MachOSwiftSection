import Foundation
import Semantic
import MachOKit
import MachOSwiftSection
@_spi(Internals) import SwiftInspection

/// The storage of a `weak` or `unowned` reference, which differs from the
/// reference's own in what bit patterns it leaves free.
package enum ReferenceStorage: Sendable, Hashable {
    case weak
    /// Storage that a move copies bit by bit when Swift's runtime alone
    /// counts the referent; one the Objective-C runtime may count is moved by
    /// the runtime.
    case unowned(isBitwiseTakable: Bool)

    /// The layout of a field storing a reference whose type is laid out as
    /// `typeLayout`; `isOptional` when that type is an `Optional`.
    ///
    /// The reference word of `weak` storage has no extra inhabitant, null
    /// being a value it takes; the one of `unowned` storage has null alone,
    /// which `Optional` takes when there is one (IRGen's
    /// `getReferenceStorageExtraInhabitantCount`). The words behind it, the
    /// witness tables of a protocol's existential, stay ordinary pointers and
    /// keep their count.
    func layout(of typeLayout: TypeLayout, isOptional: Bool) -> TypeLayout {
        let holdsWitnessTables = typeLayout.size > StoredSize(MemoryLayout<StoredPointer>.size)
        switch self {
        case .weak:
            return typeLayout.replacingExtraInhabitantCount(with: holdsWitnessTables ? ValueWitnessFlags.maxNumExtraInhabitants : 0, adding: .isNonBitwiseTakable)
        case .unowned(let isBitwiseTakable):
            return typeLayout.replacingExtraInhabitantCount(
                with: holdsWitnessTables ? ValueWitnessFlags.maxNumExtraInhabitants : isOptional ? 0 : 1,
                adding: isBitwiseTakable ? [] : .isNonBitwiseTakable
            )
        }
    }
}

extension MetadataWrapper {
    /// The type layout comment, or for a tuple the block of its elements'
    /// layouts and its own. Marking comment structure, the whole of it is one
    /// `typeLayout` region, each element a `typeLayoutElement` inside it.
    ///
    /// `referenceStorage` is how a `weak` or `unowned` field stores a value of
    /// the type.
    @SemanticStringBuilder
    package func dumpTypeLayout(using configuration: DumperConfiguration, storedAs referenceStorage: ReferenceStorage? = nil) async throws -> SemanticString {
        try await configuration.commentRegion(.typeLayout) {
            try await typeLayoutLines(using: configuration, storedAs: referenceStorage)
        }
    }

    @SemanticStringBuilder
    private func typeLayoutLines(using configuration: DumperConfiguration, storedAs referenceStorage: ReferenceStorage?) async throws -> SemanticString {
        var isTuple = false
        if let tupleMetadata = tuple {
            configuration.indentString
            configuration.comment(.tupleTypeLayoutHeading, as: nil)
            BreakLine()
            for (_, element) in try tupleMetadata.elements(in: .inProcess).enumerated() {
                let tupleElementMetadata = try element.type.resolve(in: .inProcess)
                if let descriptor = try tupleElementMetadata.typeContextDescriptorWrapper(in: .inProcess)?.asContextDescriptorWrapper {
                    let elementTypeName = try await configuration.demangleResolver.resolve(for: SymbolicDemangler.demangleContext(for: descriptor, in: .inProcess)).string
                    let elementLayout = try tupleElementMetadata.asFullMetadata(in: .inProcess).valueWitnesses.resolve(in: .inProcess).typeLayout
                    configuration.commentRegion(.typeLayoutElement) {
                        configuration.indentString
                        configuration.comment(.tupleElementType(elementTypeName), as: nil)
                        BreakLine()
                        configuration.indentString
                        if let transformer = configuration.typeLayoutTransformer {
                            configuration.templatedComment(transformer(elementLayout), as: nil)
                        } else {
                            configuration.comment(elementLayout.structuredComment(labeled: "Layout"), as: nil)
                        }
                        BreakLine()
                    }
                }
            }
            configuration.indentString
            configuration.comment(.tupleTypeLayoutTotal, as: nil)
            BreakLine()
            isTuple = true
        }
        let ownTypeLayout = try valueWitnessTable(in: .inProcess).typeLayout
        let typeLayout = referenceStorage?.layout(of: ownTypeLayout, isOptional: optional != nil) ?? ownTypeLayout
        configuration.indentString
        if let transformer = configuration.typeLayoutTransformer {
            configuration.templatedComment(transformer(typeLayout), as: nil)
        } else if isTuple {
            configuration.comment(typeLayout.structuredComment(labeled: "Layout"), as: nil)
        } else {
            configuration.comment(typeLayout.structuredComment(labeled: "Type Layout"), as: nil)
        }
        BreakLine()
    }
}

extension TypeLayout {
    /// `// Type Layout: (size: …)`, or under `Layout` in a tuple's block.
    fileprivate func structuredComment(labeled label: String) -> StructuredComment {
        StructuredComment.typeLayout(labeled: label, size: size, stride: stride, alignment: flags.alignment, extraInhabitantCount: extraInhabitantCount)
    }

    fileprivate var dumpDebugDescription: String {
        "\(description.dropLast(1)), isPOD: \(flags.isPOD), isInlineStorage: \(flags.isInlineStorage), isBitwiseTakable: \(flags.isBitwiseTakable), isBitwiseBorrowable: \(flags.isBitwiseBorrowable), isCopyable: \(flags.isCopyable), hasEnumWitnesses: \(flags.hasEnumWitnesses), isIncomplete: \(flags.isIncomplete))"
    }
}
