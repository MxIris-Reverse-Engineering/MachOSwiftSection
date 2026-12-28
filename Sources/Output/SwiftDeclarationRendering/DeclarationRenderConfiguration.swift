import Foundation
import MachOKit
import MachOSwiftSection
import Semantic
import SwiftSectionUtilities
import MemberwiseInit
import Demangling
import SwiftLayout
@_spi(Internals) import SwiftInspection

// MARK: - Identifiable Closure

/// A wrapper that pairs a closure with a stable identity for equatable comparison.
public struct IdentifiableClosure<Input, Output>: Sendable {
    public let id: UUID
    public let closure: @Sendable (Input) -> Output

    public init(id: UUID = UUID(), _ closure: @escaping @Sendable (Input) -> Output) {
        self.id = id
        self.closure = closure
    }

    public func callAsFunction(_ input: Input) -> Output {
        closure(input)
    }
}

extension IdentifiableClosure: Equatable {
    public static func == (left: Self, right: Self) -> Bool {
        left.id == right.id
    }
}

// MARK: - Transformer Closure Type Aliases

public typealias FieldOffsetTransformer = IdentifiableClosure<(startOffset: Int, endOffset: Int?), SemanticString>
public typealias TypeLayoutTransformer = IdentifiableClosure<TypeLayout, SemanticString>
public typealias EnumLayoutTransformer = IdentifiableClosure<EnumLayoutCalculator.LayoutResult, SemanticString>
public typealias EnumLayoutCaseTransformer = IdentifiableClosure<(caseProjection: EnumLayoutCalculator.EnumCaseProjection, indentation: Int), SemanticString>
public typealias MemberAddressTransformer = IdentifiableClosure<Int, SemanticString>
public typealias VTableOffsetTransformer = IdentifiableClosure<(slotOffset: Int, label: String?), SemanticString>
public typealias ExpandedFieldOffsetTransformer = IdentifiableClosure<(fieldName: String, typeName: String, offset: Int, treePrefix: String), SemanticString>
public typealias SpareBitAnalysisTransformer = IdentifiableClosure<(analysis: SpareBitAnalyzer.Analysis, indentation: Int), SemanticString>

// MARK: - Declaration Render Configuration

/// Source-compatibility alias for the former `DumperConfiguration` name. The
/// configuration was lifted out of `SwiftDump` into `SwiftDeclarationRendering`
/// so both the raw-descriptor dump path and the model-driven interface path can
/// share it; existing call sites keep compiling through this alias.
public typealias DumperConfiguration = DeclarationRenderConfiguration

@MemberwiseInit(.public)
public struct DeclarationRenderConfiguration: Sendable {
    public var demangleResolver: DemangleResolver
    public var indentation: Int = 1
    public var displayParentName: Bool = true
    public var printFieldOffset: Bool = false
    public var printTypeLayout: Bool = false
    public var printEnumLayout: Bool = false
    public var printSpareBitAnalysis: Bool = false
    public var printMemberAddress: Bool = false
    public var printVTableOffset: Bool = false
    public var printExpandedFieldOffsets: Bool = false
    public var printConformancePWTAddress: Bool = false

    /// Emit a `// not exported` comment on member-symbol lines whose symbol
    /// has no export-trie entry (evolution proposal 0008). A symbol-table
    /// FACT, not an access-level guess; nothing is emitted when the image
    /// carries no export information.
    public var printExportStatus: Bool = false

    /// Emit a `// access: …` comment on every declaration, field and
    /// member-symbol line whose access level the binary tells, with what it
    /// was read from (evolution proposal `access-level-recovery`).
    public var printAccessLevel: Bool = false
    public var memberAddressTransformer: MemberAddressTransformer? = nil
    public var vtableOffsetTransformer: VTableOffsetTransformer? = nil
    public var fieldOffsetTransformer: FieldOffsetTransformer? = nil
    public var expandedFieldOffsetTransformer: ExpandedFieldOffsetTransformer? = nil
    public var typeLayoutTransformer: TypeLayoutTransformer? = nil
    public var enumLayoutTransformer: EnumLayoutTransformer? = nil
    public var enumLayoutCaseTransformer: EnumLayoutCaseTransformer? = nil
    public var spareBitAnalysisTransformer: SpareBitAnalysisTransformer? = nil

    /// Injected once per session: the static (offline) field-layout source the
    /// `MachOFile` rendering path uses to compute field offsets / type layouts /
    /// the expanded tree without loading the process. `nil` ⇒ either the
    /// runtime / `MachOImage` path, or graceful degradation when no provider
    /// could be built. See ``MachOFileStaticFieldLayoutProvider``.
    public var staticFieldLayoutProvider: (any StaticFieldLayoutProvider)? = nil

    /// How the static `MachOFile` path resolves cross-module field / superclass
    /// / protocol types when a provider is built. Defaults to the full
    /// transitive dependency closure over the system dyld shared cache.
    public var staticLayoutDependencyResolution: StaticLayoutDependencyResolution = .default

    /// Set by a printer that marks optional content
    /// (`SwiftDeclarationPrintConfiguration.marksOptionalContent`): every
    /// layout comment is worked out and printed, each conditioned on its
    /// option with a `VisibilityRegion`, whatever the `print…` flags say.
    public var marksOptionalContent: Bool = false

    /// Set by a printer that marks comment structure
    /// (`SwiftDeclarationPrintConfiguration.marksCommentStructure`): every
    /// comment goes in an `AnnotationRegion` of its kind, its parts in
    /// segments of their roles. The dump never sets it.
    @Init(.ignore)
    package var marksCommentStructure: Bool = false

    /// Set by a printer that spells its declarations' types through
    /// `demangleResolver` — `SwiftDeclarationPrinter`, whose resolver is its
    /// own type printer: the expanded field offset tree's rows then spell
    /// their types the same way, with the C-imported type name spelling,
    /// module selectors and `any` (evolution proposal
    /// `consistent-c-imported-type-spelling`). The dump never sets it: its
    /// rows keep the `.default` spelling the tree was built with.
    @Init(.ignore)
    package var spellsFieldLayoutTypeNamesThroughResolver: Bool = false

    /// Where the dump learns the source file of each private discriminator
    /// (evolution proposal `private-declaration-source-files`). With one, a
    /// declaration whose name reads a discriminator the declaration it is
    /// printed inside does not carry is printed under a comment naming the
    /// file; `nil` prints none and reads no name for it.
    public var privateDeclarationSourceFileProvider: (any PrivateDeclarationSourceFileProviding)? = nil

    /// Where the dump learns the code each protocol witness runs. With one, every
    /// function-kind witness of a conformance is printed with its entry, the
    /// function it runs and — when nothing names that function — what the
    /// function references; `nil` prints none of it and reads no slot.
    public var witnessImplementationProvider: (any WitnessImplementationProviding)? = nil

    public static func demangleOptions(_ demangleOptions: DemangleOptions) -> Self {
        .init(demangleResolver: .options(demangleOptions))
    }
}

extension DeclarationRenderConfiguration {
    package var indentString: Indent {
        .init(level: indentation)
    }

    /// Whether the flag for `option` is on. Options this configuration does
    /// not carry read as off.
    package func isEnabled(_ option: SwiftVisibilityOption) -> Bool {
        switch option {
        case .printFieldOffset: printFieldOffset
        case .printExpandedFieldOffsets: printExpandedFieldOffsets
        case .printMemberAddress: printMemberAddress
        case .printVTableOffset: printVTableOffset
        case .printTypeLayout: printTypeLayout
        case .printEnumLayout: printEnumLayout
        case .printAccessLevel: printAccessLevel
        case .printStrippedSymbolicItem, .printPWTOffset, .infersObjCOverridesFromSelectorNames, .printExportedDeclarationsOnly, .opaqueTypeResolution, .expandsMacros: false
        }
    }

    /// Whether the content `option` controls is worked out at all: when its
    /// flag is on, and always when marking.
    package func producesContent(for option: SwiftVisibilityOption) -> Bool {
        marksOptionalContent || isEnabled(option)
    }

    /// `content` when `option`'s flag is on; when marking, always, in a
    /// region conditioned on `option`.
    @SemanticStringBuilder
    package func optionalContent(_ option: SwiftVisibilityOption, @SemanticStringBuilder content: () -> SemanticString) -> SemanticString {
        if marksOptionalContent {
            VisibilityRegion(.enabled(option.rawValue), content: content())
        } else if isEnabled(option) {
            content()
        }
    }

    /// The async form of `optionalContent(_:content:)`.
    @SemanticStringBuilder
    package func optionalContent(_ option: SwiftVisibilityOption, @SemanticStringBuilder content: () async throws -> SemanticString) async rethrows -> SemanticString {
        if marksOptionalContent {
            try await VisibilityRegion(.enabled(option.rawValue), content: content)
        } else if isEnabled(option) {
            try await content()
        }
    }

    /// This configuration, marking comment structure or not.
    package func markingCommentStructure(_ marksCommentStructure: Bool) -> Self {
        var configuration = self
        configuration.marksCommentStructure = marksCommentStructure
        return configuration
    }

    /// This configuration, spelling the expanded field offset tree's type
    /// names through `demangleResolver` or not
    /// (``spellsFieldLayoutTypeNamesThroughResolver``).
    package func spellingFieldLayoutTypeNamesThroughResolver(_ spellsThroughResolver: Bool) -> Self {
        var configuration = self
        configuration.spellsFieldLayoutTypeNamesThroughResolver = spellsThroughResolver
        return configuration
    }

    /// The type name an expanded field offset tree row prints: `typeNode`
    /// spelled through `demangleResolver` when
    /// ``spellsFieldLayoutTypeNamesThroughResolver`` is set, else
    /// `printedName`, the `.default` spelling the row was built with — which
    /// is also what the row prints when its type has no node, or the
    /// resolver fails or spells nothing, so a row never loses its type.
    package func fieldLayoutTypeName(printedName: String, typeNode: Node?) async -> String {
        guard spellsFieldLayoutTypeNamesThroughResolver,
              let typeNode,
              let spelledName = try? await demangleResolver.resolve(for: typeNode).string,
              !spelledName.isEmpty
        else { return printedName }
        return spelledName
    }

    /// `content`; when marking comment structure, in a region of `kind` —
    /// one spanning several comments: a field offset and its tree, a tree
    /// row and the rows under it, a case's layout block.
    @SemanticStringBuilder
    package func commentRegion(_ kind: AnnotationRegion.Kind, @SemanticStringBuilder content: () -> SemanticString) -> SemanticString {
        if marksCommentStructure {
            AnnotationRegion(kind, content: content())
        } else {
            content()
        }
    }

    /// The async form of `commentRegion(_:content:)`.
    @SemanticStringBuilder
    package func commentRegion(_ kind: AnnotationRegion.Kind, @SemanticStringBuilder content: () async throws -> SemanticString) async rethrows -> SemanticString {
        if marksCommentStructure {
            try await AnnotationRegion(kind, content: content)
        } else {
            try await content()
        }
    }

    /// `comment` as printed, marked as a comment of `kind` when marking
    /// comment structure (see `StructuredComment.printed(markingStructure:as:)`).
    package func comment(_ comment: StructuredComment, as kind: AnnotationRegion.Kind?) -> SemanticString {
        comment.printed(markingStructure: marksCommentStructure, as: kind)
    }

    /// What a transformer printed in place of a comment of `kind` (see
    /// `StructuredComment.printedTemplate(_:markingStructure:as:)`).
    package func templatedComment(_ output: SemanticString, as kind: AnnotationRegion.Kind?) -> SemanticString {
        StructuredComment.printedTemplate(output, markingStructure: marksCommentStructure, as: kind)
    }

    /// Builds a member address comment line for the given symbol offset.
    ///
    /// The returned ``SemanticString`` includes indentation and a trailing line break.
    @SemanticStringBuilder
    package func memberAddressComment(offset: Int, addressString: String, label: String? = nil) -> SemanticString {
        indentString
        if let memberAddressTransformer {
            templatedComment(memberAddressTransformer(offset), as: .memberAddress)
        } else {
            comment(.memberAddress(addressString: addressString, qualifier: label), as: .memberAddress)
        }
        BreakLine()
    }

    /// The comment lines naming the source files of the private declarations
    /// `nodes` read that `enclosingNodes` do not (evolution proposal
    /// `private-declaration-source-files`; see
    /// `PrivateDeclarationSourceFileComments`). Nothing without a
    /// `privateDeclarationSourceFileProvider`, and the nodes are only worked
    /// out with one.
    ///
    /// Each line is indented to `indentationLevel` and followed by a line
    /// break.
    @SemanticStringBuilder
    package func privateDeclarationSourceFileComments(
        for nodes: @autoclosure () -> [any DemanglingNode],
        enclosedBy enclosingNodes: @autoclosure () -> [any DemanglingNode] = [],
        indentationLevel: Int
    ) -> SemanticString {
        if let privateDeclarationSourceFileProvider {
            for sourceFileComment in PrivateDeclarationSourceFileComments.comments(for: nodes(), enclosedBy: enclosingNodes(), provider: privateDeclarationSourceFileProvider) {
                Indent(level: indentationLevel)
                comment(sourceFileComment, as: .privateDeclarationSource)
                BreakLine()
            }
        }
    }

    /// Builds a `not exported` comment line (evolution proposal 0008),
    /// emitted by the dumpers next to a member-symbol line whose symbol
    /// provably has no export-trie entry.
    ///
    /// The returned ``SemanticString`` includes indentation and a trailing line break.
    @SemanticStringBuilder
    package func exportStatusComment() -> SemanticString {
        indentString
        comment(.exportStatus, as: .exportStatus)
        BreakLine()
    }

    /// Builds the `access: …` line the dumpers emit above a declaration, a
    /// field or a member symbol (evolution proposal `access-level-recovery`).
    ///
    /// The returned ``SemanticString`` includes indentation and a trailing line break.
    @SemanticStringBuilder
    package func accessLevelComment(_ answer: AccessLevelRecovery.Answer, indentationLevel: Int) -> SemanticString {
        Indent(level: indentationLevel)
        comment(.access(answer), as: .accessLevel)
        BreakLine()
    }

    /// Builds the `setter: not public` line that follows the one above on a
    /// public stored property whose setter is narrower.
    ///
    /// The returned ``SemanticString`` includes indentation and a trailing line break.
    @SemanticStringBuilder
    package func setterAccessLevelComment() -> SemanticString {
        indentString
        comment(.nonpublicSetter, as: .accessLevel)
        BreakLine()
    }

    /// Builds the line the dumpers emit above a SE-0400 init accessor's
    /// symbol (evolution proposal `init-accessor-recovery`): the fields it
    /// is inferred to initialize, or that the binary does not record them.
    ///
    /// The returned ``SemanticString`` includes indentation and a trailing line break.
    @SemanticStringBuilder
    package func initAccessorFieldsComment(initializedFieldNames: [String]?) -> SemanticString {
        indentString
        if let initializedFieldNames {
            comment(.initAccessorInitializedFields(initializedFieldNames), as: .initAccessorFields)
        } else {
            comment(.initAccessorFieldsNotRecorded, as: .initAccessorFields)
        }
        BreakLine()
    }

    /// Builds a field offset comment line for the given start and end offsets.
    ///
    /// The returned ``SemanticString`` includes indentation and a trailing line break.
    /// Marking comment structure, it is not a region of its own: the caller
    /// puts it in a `fieldOffset` region with the expanded tree under it.
    @SemanticStringBuilder
    package func fieldOffsetComment(startOffset: Int, endOffset: Int?) -> SemanticString {
        indentString
        if let fieldOffsetTransformer {
            templatedComment(fieldOffsetTransformer((startOffset, endOffset)), as: nil)
        } else {
            comment(.fieldOffset(startOffset), as: nil)
        }
        BreakLine()
    }

    /// Builds the comment line for a field whose offset could not be computed
    /// statically, naming the degradation reason — so a reader can tell "the
    /// engine cannot know this" apart from "the flag is off".
    ///
    /// The returned ``SemanticString`` includes indentation and a trailing line break.
    @SemanticStringBuilder
    package func unknownFieldOffsetComment(reasonDescription: String) -> SemanticString {
        indentString
        comment(.unknownFieldOffset(reasonDescription: reasonDescription), as: .fieldOffsetUnknown)
        BreakLine()
    }

    /// Builds an expanded field offset comment line for a nested struct sub-field.
    ///
    /// The returned ``SemanticString`` includes indentation and a trailing line break.
    /// Marking comment structure, it is not a region of its own: the walk puts
    /// it in a `fieldLayoutNode` region with the rows nested under it.
    @SemanticStringBuilder
    package func expandedFieldOffsetComment(fieldName: String, typeName: String, offset: Int, baseIndentation: Int, ancestors: [Bool], isLast: Bool) -> SemanticString {
        let treePrefix = Self.buildTreePrefix(ancestors: ancestors, isLast: isLast)
        Indent(level: baseIndentation)
        if let expandedFieldOffsetTransformer {
            templatedComment(expandedFieldOffsetTransformer((fieldName, typeName, offset, treePrefix)), as: nil)
        } else {
            comment(.fieldLayoutNode(treePrefix: treePrefix, fieldName: fieldName, typeName: typeName, offset: offset), as: nil)
        }
        BreakLine()
    }

    /// Builds a tree-style prefix string from ancestor continuation info.
    private static func buildTreePrefix(ancestors: [Bool], isLast: Bool) -> String {
        var prefix = ""
        for ancestorIsLast in ancestors {
            prefix += ancestorIsLast ? "    " : "│   "
        }
        prefix += isLast ? "└── " : "├── "
        return prefix
    }

    /// Builds a vtable offset comment line for the given vtable slot offset.
    ///
    /// The returned ``SemanticString`` includes indentation and a trailing line break.
    @SemanticStringBuilder
    package func vtableOffsetComment(slot: VTableSlot, label: String? = nil) -> SemanticString {
        vtableOffsetComment(slotOffset: slot.offset, label: slot.base.qualifier(with: label))
    }

    /// The comment for a slot offset whose `label` already says what it is
    /// counted from (``VTableOffsetBase/qualifier(with:)``).
    @SemanticStringBuilder
    package func vtableOffsetComment(slotOffset: Int, label: String? = nil) -> SemanticString {
        indentString
        if let vtableOffsetTransformer {
            templatedComment(vtableOffsetTransformer((slotOffset, label)), as: .vtableOffset)
        } else {
            comment(.vtableOffset(slotOffset, qualifier: label), as: .vtableOffset)
        }
        BreakLine()
    }

    /// Builds the comment marking a vtable slot whose implementation pointer is
    /// null.
    ///
    /// The member was deleted while the slot stayed behind for ABI stability;
    /// the class metadata binds such a slot to `swift_deletedMethodError`, so
    /// calling it traps. The declaration that follows (recovered from the
    /// descriptor's `Tq` symbol, when the image has one) names what USED to be
    /// here — without this line it would read as an ordinary member.
    @SemanticStringBuilder
    package func deletedMethodSlotComment() -> SemanticString {
        indentString
        comment(.deletedMethodSlot, as: .deletedMethodSlot)
        BreakLine()
    }

    /// Builds the comment marking a vtable slot whose member could not be
    /// proven.
    ///
    /// The descriptor carries no `Tq` symbol and its implementation address is
    /// shared by identical-code-folded siblings, so the name that follows is
    /// the best available candidate rather than an established fact.
    @SemanticStringBuilder
    package func ambiguousAttributionComment(foldedSymbolCount: Int) -> SemanticString {
        indentString
        comment(.ambiguousAttribution(foldedSymbolCount: foldedSymbolCount), as: .ambiguousAttribution)
        BreakLine()
    }

    /// Builds an enum layout per-case comment block for the given case projection.
    ///
    /// Marking comment structure, it is not a region of its own: the caller
    /// puts it in an `enumLayoutCase` region with the `/* Enum Layout */` line
    /// above it. Each line of the built-in block is a region of its own kind.
    @SemanticStringBuilder
    package func enumLayoutCaseComment(caseProjection: EnumLayoutCalculator.EnumCaseProjection) -> SemanticString {
        if let enumLayoutCaseTransformer {
            templatedComment(enumLayoutCaseTransformer((caseProjection: caseProjection, indentation: indentation)), as: nil)
        } else if marksCommentStructure {
            StructuredComment.annotatedEnumLayoutCaseBlock(caseProjection, indentation: indentation)
        } else {
            StructuredComment.enumLayoutCaseBlock(caseProjection.description(indent: indentation, prefix: "//"))
        }
    }

    /// Builds a spare bit analysis comment block for the given analysis result.
    @SemanticStringBuilder
    package func spareBitAnalysisComment(analysis: SpareBitAnalyzer.Analysis) -> SemanticString {
        indentString
        if let spareBitAnalysisTransformer {
            templatedComment(spareBitAnalysisTransformer((analysis: analysis, indentation: indentation)), as: .spareBits)
        } else {
            comment(.spareBits(totalSpareBits: analysis.totalSpareBits), as: .spareBits)
        }
        BreakLine()
    }

    /// Builds an enum layout strategy comment line for the given layout result.
    ///
    /// The returned ``SemanticString`` includes indentation and a trailing line break.
    @SemanticStringBuilder
    package func enumLayoutComment(layoutResult: EnumLayoutCalculator.LayoutResult) -> SemanticString {
        indentString
        if let enumLayoutTransformer {
            templatedComment(enumLayoutTransformer(layoutResult), as: .enumLayoutSummary)
        } else {
            comment(.enumLayoutSummary(layoutResult), as: .enumLayoutSummary)
        }
        BreakLine()
    }

    /// Builds the `// Type Layout:` comment for a statically-computed field type
    /// layout (the `MachOFile` path), mirroring the default format of
    /// `MetadataWrapper.dumpTypeLayout` (the runtime path).
    ///
    /// This intentionally does not route through `typeLayoutTransformer`: that
    /// transformer is typed on the runtime `TypeLayout`, which cannot be
    /// synthesized from the static `StaticTypeLayout` outside `MachOSwiftSection`.
    /// A custom transformer therefore applies to the runtime / `MachOImage` path
    /// only; the static path always emits the default format.
    @SemanticStringBuilder
    package func staticTypeLayoutComment(_ staticTypeLayout: StaticTypeLayout) -> SemanticString {
        indentString
        comment(
            .typeLayout(
                size: staticTypeLayout.size,
                stride: staticTypeLayout.stride,
                alignment: staticTypeLayout.alignment,
                extraInhabitantCount: staticTypeLayout.extraInhabitantCount
            ),
            as: .typeLayout
        )
        BreakLine()
    }
}
