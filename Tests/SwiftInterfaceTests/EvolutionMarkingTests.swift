import Foundation
import Testing
import Semantic
@testable import SwiftDiffing
@_spi(Support) @testable import SwiftInterface

/// Unit tests for the evolution interface's format layer: how a lifecycle
/// annotation becomes a trailing comment (bitmap, event phrases), which line
/// of a unit carries the annotation (members anchor on their first line,
/// container headers on their last), how a block aligns its annotation
/// column, and how a container assembles.
@Suite
struct EvolutionMarkingTests {
    private let versionAxis: [ABIVersionDescriptor] = [
        ABIVersionDescriptor(label: "1.0"),
        ABIVersionDescriptor(label: "2.0"),
        ABIVersionDescriptor(label: "3.0"),
    ]

    // MARK: - Bitmap & phrases

    @Test func bitmapRendersPresencePerVersion() {
        #expect(EvolutionMarking.bitmap([true, true, false]) == "[●●○]")
        #expect(EvolutionMarking.bitmap([false, true]) == "[○●]")
    }

    @Test func addedAndRemovedPhrasesNameTheTransitionVersion() {
        let added = LineageEvent(versionIndex: 1, status: .added)
        let removed = LineageEvent(versionIndex: 2, status: .removed)
        #expect(EvolutionMarking.phrase(for: added, versions: versionAxis) == "added in 2.0")
        #expect(EvolutionMarking.phrase(for: removed, versions: versionAxis) == "removed in 3.0")
    }

    @Test func modifiedPhraseCarriesTheSignatureArrow() {
        let event = LineageEvent(
            versionIndex: 2,
            status: .modified,
            oldSignature: "var count: Swift.Int32",
            newSignature: "var count: Swift.Int64"
        )
        #expect(
            EvolutionMarking.phrase(for: event, versions: versionAxis)
                == "modified in 3.0: var count: Swift.Int32 → var count: Swift.Int64"
        )
    }

    /// A payload change with no signature-visible difference (accessor set,
    /// symbolic identity) keeps the bare phrase — an identical `A → A` arrow
    /// is pure noise, same reasoning as the two-sided renderer's
    /// identical-rendering collapse.
    @Test func modifiedPhraseOmitsAnIdenticalArrow() {
        let identical = LineageEvent(
            versionIndex: 1,
            status: .modified,
            oldSignature: "var count: Swift.Int32",
            newSignature: "var count: Swift.Int32"
        )
        let missingSide = LineageEvent(versionIndex: 1, status: .modified, oldSignature: "var count: Swift.Int32")
        #expect(EvolutionMarking.phrase(for: identical, versions: versionAxis) == "modified in 2.0")
        #expect(EvolutionMarking.phrase(for: missingSide, versions: versionAxis) == "modified in 2.0")
    }

    @Test func annotationTextJoinsMultipleEvents() {
        let annotation = EvolutionAnnotation(
            presence: [true, false, true],
            events: [
                LineageEvent(versionIndex: 1, status: .removed),
                LineageEvent(versionIndex: 2, status: .added),
            ]
        )
        #expect(
            EvolutionMarking.annotationText(for: annotation, versions: versionAxis)
                == "// [●○●] removed in 2.0 · added in 3.0"
        )
    }

    // MARK: - Versions that cannot show a declaration

    // Evolution proposal `evolution-unobservable-presence`: a version whose
    // image carries no local Swift symbols cannot show a non-exported member.

    @Test func bitmapDrawsTheVersionsThatCouldNotShowTheDeclaration() {
        let annotation = EvolutionAnnotation(
            presence: [true, true, false],
            events: [],
            presenceStates: [.present, .inferredPresent, .unobservable]
        )
        #expect(EvolutionMarking.bitmap(for: annotation) == "[●◍◌]")
    }

    @Test func changeAcrossSuchVersionsIsPlacedBetweenTheVersionsThatSawIt() {
        let removed = LineageEvent(versionIndex: 2, status: .removed, earliestVersionIndex: 1)
        let added = LineageEvent(versionIndex: 2, status: .added, earliestVersionIndex: 1)
        let modified = LineageEvent(versionIndex: 2, status: .modified, oldSignature: "var x: Swift.Int", newSignature: "let x: Swift.Int", earliestVersionIndex: 1)
        #expect(EvolutionMarking.phrase(for: removed, versions: versionAxis) == "removed between 1.0 and 3.0")
        #expect(EvolutionMarking.phrase(for: added, versions: versionAxis) == "added between 1.0 and 3.0")
        #expect(EvolutionMarking.phrase(for: modified, versions: versionAxis) == "modified between 1.0 and 3.0: var x: Swift.Int → let x: Swift.Int")
    }

    @Test func inferredPresenceIsPhrasedWithItsVersions() {
        let annotation = EvolutionAnnotation(
            presence: [true, true, true],
            events: [],
            presenceStates: [.present, .inferredPresent, .present]
        )
        #expect(EvolutionMarking.annotationText(for: annotation, versions: versionAxis) == "// [●◍●] inferred present in 2.0")
    }

    /// The versions an event spans are phrased by the event alone; others
    /// say they could not show the declaration.
    @Test func unobservableVersionsArePhrasedOnlyWhereNoEventSpansThem() {
        let trailing = EvolutionAnnotation(presence: [true, false, false], events: [], presenceStates: [.present, .unobservable, .unobservable])
        #expect(EvolutionMarking.annotationText(for: trailing, versions: versionAxis) == "// [●◌◌] not observable in 2.0–3.0")
        let spanned = EvolutionAnnotation(
            presence: [true, false, false],
            events: [LineageEvent(versionIndex: 2, status: .removed, earliestVersionIndex: 1)],
            presenceStates: [.present, .unobservable, .absent]
        )
        #expect(EvolutionMarking.annotationText(for: spanned, versions: versionAxis) == "// [●◌○] removed between 1.0 and 3.0")
    }

    /// Between two absences the versions only infer absence: the `◌`s say
    /// enough, and the bounds stay observed.
    @Test func unobservableVersionsBetweenTwoAbsencesAddNoPhraseAndKeepTheAttribute() {
        let fourVersionAxis = versionAxis + [ABIVersionDescriptor(label: "4.0")]
        let removedEarlier = EvolutionAnnotation(
            presence: [true, false, false, false],
            events: [LineageEvent(versionIndex: 1, status: .removed)],
            presenceStates: [.present, .absent, .unobservable, .absent]
        )
        #expect(EvolutionMarking.annotationText(for: removedEarlier, versions: fourVersionAxis) == "// [●○◌○] removed in 2.0")
        #expect(EvolutionMarking.availabilityAttributeText(for: removedEarlier, versions: fourVersionAxis, platform: "macOS") == "@available(macOS, obsoleted: 2.0)")
    }

    @Test func phrasesFollowAxisOrder() {
        let fourVersionAxis = versionAxis + [ABIVersionDescriptor(label: "4.0")]
        let annotation = EvolutionAnnotation(
            presence: [false, true, true, true],
            events: [LineageEvent(versionIndex: 1, status: .added)],
            presenceStates: [.absent, .present, .inferredPresent, .present]
        )
        #expect(EvolutionMarking.annotationText(for: annotation, versions: fourVersionAxis) == "// [○●◍●] added in 2.0 · inferred present in 3.0")
    }

    /// A move between the images of a group (evolution proposal
    /// `image-group-evolution`) phrases with the images of both sides, a
    /// group of them joined by ` + `, in axis order with the other phrases.
    @Test func moveBetweenImagesPhrasesWithItsImages() {
        let annotation = EvolutionAnnotation(
            presence: [false, true, true],
            events: [LineageEvent(versionIndex: 1, status: .added)],
            imageMoves: [ImageMove(versionIndex: 2, oldImageNames: ["SwiftUI"], newImageNames: ["SwiftUI", "SwiftUICore"])]
        )
        #expect(EvolutionMarking.annotationText(for: annotation, versions: versionAxis) == "// [○●●] added in 2.0 · moved in 3.0: SwiftUI → SwiftUI + SwiftUICore")
    }

    /// Within one version an event reads before the move: a member that
    /// changed while it moved.
    @Test func eventsOfAVersionReadBeforeItsMoves() {
        let annotation = EvolutionAnnotation(
            presence: [true, true, true],
            events: [LineageEvent(versionIndex: 2, status: .modified)],
            imageMoves: [ImageMove(versionIndex: 2, oldImageNames: ["AppKit"], newImageNames: ["UIFoundation"])]
        )
        #expect(EvolutionMarking.annotationText(for: annotation, versions: versionAxis) == "// [●●●] modified in 3.0 · moved in 3.0: AppKit → UIFoundation")
    }

    /// The warnings tail words a collision as the lineage report does: over
    /// groups of images, each dropped record names its image.
    @Test func warningsNameEachDroppedRecordsImage() throws {
        let evolution = ABIEvolution(
            versions: [
                ABIVersionDescriptor(label: "1.0", imageNames: ["AppKit"]),
                ABIVersionDescriptor(label: "2.0", imageNames: ["AppKit", "UIFoundation"]),
            ],
            keyCollisionsByVersion: [
                [],
                [ABIKeyCollision(key: .mangled("Shared"), containerName: nil, droppedSignatures: ["Shared"], droppedImageNames: ["UIFoundation"])],
            ]
        )
        let warnings = try #require(EvolutionMarking.warningsLines(for: evolution)).string
        #expect(warnings.contains("//   2.0 · dropped: Shared (UIFoundation)"), "\(warnings)")
    }

    @Test func legendNamesTheImageGroupBeforeTheAvailabilityNote() {
        let evolution = ABIEvolution(versions: [
            ABIVersionDescriptor(label: "1.0", imageNames: ["SwiftUI"]),
            ABIVersionDescriptor(label: "2.0", imageNames: ["SwiftUI", "SwiftUICore"]),
        ])
        let legend = EvolutionMarking.legendLines(for: evolution, availabilityAnnotationPlatform: "macOS").string
        #expect(legend.hasPrefix("""
        // Swift ABI evolution across 2 versions: 1.0 → 2.0
        // Bitmap positions: [1] 1.0  [2] 2.0
        // Image group:
        //   [●●] SwiftUI
        //   [○●] SwiftUICore
        // @available(macOS, …)
        """))
    }

    /// An unknown bound — a version that could not show the declaration and
    /// was not inferred present — leaves the lifecycle without an attribute;
    /// inferred presence counts as presence.
    @Test func availabilityAttributeNeedsKnownBounds() {
        let trailing = EvolutionAnnotation(presence: [true, true, false], events: [], presenceStates: [.present, .present, .unobservable])
        #expect(EvolutionMarking.availabilityAttributeText(for: trailing, versions: versionAxis, platform: "macOS") == nil)
        let spanned = EvolutionAnnotation(
            presence: [true, false, false],
            events: [LineageEvent(versionIndex: 2, status: .removed, earliestVersionIndex: 1)],
            presenceStates: [.present, .unobservable, .absent]
        )
        #expect(EvolutionMarking.availabilityAttributeText(for: spanned, versions: versionAxis, platform: "macOS") == nil)
        let inferred = EvolutionAnnotation(
            presence: [false, true, true, true],
            events: [LineageEvent(versionIndex: 1, status: .added)],
            presenceStates: [.absent, .present, .inferredPresent, .present]
        )
        let fourVersionAxis = versionAxis + [ABIVersionDescriptor(label: "4.0")]
        #expect(EvolutionMarking.availabilityAttributeText(for: inferred, versions: fourVersionAxis, platform: "macOS") == "@available(macOS, introduced: 2.0)")
    }

    // MARK: - Line classification

    /// A container header's attribute lines precede the declaration, so the
    /// annotation anchors on the LAST line (the one carrying the brace).
    @Test func headerAnnotationAnchorsOnTheLastLine() {
        let annotation = EvolutionAnnotation(presence: [true, true, false], events: [LineageEvent(versionIndex: 2, status: .removed)])
        let lines = EvolutionMarking.annotatedLines("@propertyWrapper\nstruct Foo", annotation: annotation, indentLevel: 1, anchor: .lastLine)
        #expect(lines.count == 2)
        #expect(lines[0].content.string == "@propertyWrapper")
        #expect(lines[0].annotation == nil)
        #expect(lines[1].content.string == "struct Foo")
        #expect(lines[1].annotation == annotation)
    }

    /// A member's first line IS its declaration (attributes print inline), so
    /// the annotation anchors on the FIRST line — a computed property's
    /// trailing accessor block must never carry it on the closing brace.
    @Test func memberAnnotationAnchorsOnTheFirstLine() {
        let annotation = EvolutionAnnotation(presence: [true, false], events: [LineageEvent(versionIndex: 1, status: .removed)])
        let lines = EvolutionMarking.annotatedLines("var x: Swift.Int {\n    get\n}", annotation: annotation, indentLevel: 1, anchor: .firstLine)
        #expect(lines.count == 3)
        #expect(lines[0].content.string == "var x: Swift.Int {")
        #expect(lines[0].annotation == annotation)
        #expect(lines[1].annotation == nil)
        #expect(lines[2].content.string == "}")
        #expect(lines[2].annotation == nil)
    }

    @Test func emptyUnitProducesNoLinesAndNoStrayAnnotation() {
        let annotation = EvolutionAnnotation(presence: [true], events: [LineageEvent(versionIndex: 1, status: .removed)])
        #expect(EvolutionMarking.annotatedLines(SemanticString(), annotation: annotation, indentLevel: 0, anchor: .firstLine).isEmpty)
        #expect(EvolutionMarking.annotatedLines(SemanticString(), annotation: annotation, indentLevel: 0, anchor: .lastLine).isEmpty)
    }

    // MARK: - Block rendering

    private func annotation(_ presence: [Bool], _ events: [LineageEvent]) -> EvolutionAnnotation {
        EvolutionAnnotation(presence: presence, events: events)
    }

    @Test func annotationsAlignOnOneColumnPerBlock() {
        let removed = annotation([true, true, false], [LineageEvent(versionIndex: 2, status: .removed)])
        let block = [
            EvolutionLine(content: "var a: Swift.Int", indentLevel: 1, annotation: removed),
            EvolutionLine(content: "var muchLonger: Swift.Int", indentLevel: 1, annotation: removed),
        ]
        let rendered = EvolutionMarking.renderBlock(block, versions: versionAxis).string
        let lines = rendered.split(separator: "\n").map(String.init)
        let columns = lines.map { line in try! #require(line.range(of: "// [")).lowerBound.utf16Offset(in: line) }
        #expect(columns.count == 2)
        #expect(columns[0] == columns[1])
        // The widest annotated code line keeps exactly the two-space gutter.
        #expect(lines[1].contains("var muchLonger: Swift.Int  // [●●○] removed in 3.0"))
    }

    @Test func unannotatedLinesCarryNoTrailingWhitespace() {
        let block = [
            EvolutionLine(content: "var plain: Swift.Int", indentLevel: 1, annotation: nil),
            EvolutionLine(
                content: "var changed: Swift.Int",
                indentLevel: 1,
                annotation: annotation([false, true, true], [LineageEvent(versionIndex: 1, status: .added)])
            ),
        ]
        let lines = EvolutionMarking.renderBlock(block, versions: versionAxis).string.split(separator: "\n").map(String.init)
        #expect(lines[0] == "    var plain: Swift.Int")
        #expect(lines[1].hasSuffix("// [○●●] added in 2.0"))
    }

    /// A line whose code runs past the alignment cap pushes its annotation
    /// onto its own comment line, indented one level deeper.
    @Test func overlongLinesOverflowTheirAnnotationToTheNextLine() {
        let overlongName = "var " + String(repeating: "x", count: EvolutionMarking.annotationColumnCap) + ": Swift.Int"
        let block = [
            EvolutionLine(
                content: SemanticString(components: [AtomicComponent(string: overlongName, type: .standard)]),
                indentLevel: 1,
                annotation: annotation([true, false], [LineageEvent(versionIndex: 1, status: .removed)])
            ),
        ]
        let lines = EvolutionMarking.renderBlock(block, versions: [versionAxis[0], versionAxis[1]]).string
            .split(separator: "\n").map(String.init)
        #expect(lines.count == 2)
        #expect(lines[0] == "    " + overlongName)
        #expect(lines[1] == "        // [●○] removed in 2.0")
    }

    @Test func blankLinesEmitNothing() {
        let block = [
            EvolutionLine(content: "struct Foo {", indentLevel: 0, annotation: nil),
            EvolutionLine(content: SemanticString(), indentLevel: 1, annotation: nil),
            EvolutionLine(content: "}", indentLevel: 0, annotation: nil),
        ]
        #expect(EvolutionMarking.renderBlock(block, versions: versionAxis).string == "struct Foo {\n\n}")
    }

    // MARK: - Availability attributes

    /// The whole expressibility matrix: an attribute is emitted only when it
    /// can tell the complete presence story — everything else stays with the
    /// bitmap comment (evolution proposal
    /// draft-evolution-interface-available-annotations).
    @Test func introducedOnlyLifecycleRendersTheAttribute() {
        let lifecycle = annotation([false, true, true], [LineageEvent(versionIndex: 1, status: .added)])
        #expect(
            EvolutionMarking.availabilityAttributeText(for: lifecycle, versions: versionAxis, platform: "macOS")
                == "@available(macOS, introduced: 2.0)"
        )
    }

    @Test func obsoletedOnlyLifecycleRendersTheAttribute() {
        let lifecycle = annotation([true, true, false], [LineageEvent(versionIndex: 2, status: .removed)])
        #expect(
            EvolutionMarking.availabilityAttributeText(for: lifecycle, versions: versionAxis, platform: "macOS")
                == "@available(macOS, obsoleted: 3.0)"
        )
    }

    @Test func boundedLifecycleRendersBothClauses() {
        let lifecycle = annotation(
            [false, true, false],
            [LineageEvent(versionIndex: 1, status: .added), LineageEvent(versionIndex: 2, status: .removed)]
        )
        #expect(
            EvolutionMarking.availabilityAttributeText(for: lifecycle, versions: versionAxis, platform: "iOS")
                == "@available(iOS, introduced: 2.0, obsoleted: 3.0)"
        )
    }

    /// Present from the first version = predates the axis: there is no
    /// introduction fact, and a modified-only history has no `@available`
    /// vocabulary at all.
    @Test func presentThroughoutLifecycleCarriesNoAttribute() {
        let lifecycle = annotation([true, true, true], [LineageEvent(versionIndex: 2, status: .modified)])
        #expect(EvolutionMarking.availabilityAttributeText(for: lifecycle, versions: versionAxis, platform: "macOS") == nil)
    }

    /// A disappeared-and-returned shape (`●○●`) is two presence intervals —
    /// no single attribute can carry it.
    @Test func multiIntervalLifecycleIsNotExpressible() {
        let lifecycle = annotation(
            [true, false, true],
            [LineageEvent(versionIndex: 1, status: .removed), LineageEvent(versionIndex: 2, status: .added)]
        )
        #expect(EvolutionMarking.availabilityAttributeText(for: lifecycle, versions: versionAxis, platform: "macOS") == nil)
    }

    /// An involved label that is not a dotted numeric version cannot become a
    /// version literal — but an unparsable label at an UNINVOLVED axis
    /// position must not block the attribute.
    @Test func onlyInvolvedLabelsMustParseAsVersions() {
        let mixedAxis = [
            ABIVersionDescriptor(label: "Baseline"),
            ABIVersionDescriptor(label: "2.0"),
            ABIVersionDescriptor(label: "beta3"),
        ]
        let introducedAtParsable = annotation([false, true, true], [LineageEvent(versionIndex: 1, status: .added)])
        #expect(
            EvolutionMarking.availabilityAttributeText(for: introducedAtParsable, versions: mixedAxis, platform: "macOS")
                == "@available(macOS, introduced: 2.0)"
        )
        let removedAtUnparsable = annotation([true, true, false], [LineageEvent(versionIndex: 2, status: .removed)])
        #expect(EvolutionMarking.availabilityAttributeText(for: removedAtUnparsable, versions: mixedAxis, platform: "macOS") == nil)
    }

    /// Defensive: a presence bitmap not aligned with the axis proves nothing.
    @Test func misalignedPresenceBitmapCarriesNoAttribute() {
        let lifecycle = annotation([false, true], [LineageEvent(versionIndex: 1, status: .added)])
        #expect(EvolutionMarking.availabilityAttributeText(for: lifecycle, versions: versionAxis, platform: "macOS") == nil)
    }

    @Test func availabilityVersionAcceptsOneToThreeNumericComponents() {
        #expect(EvolutionMarking.availabilityVersion(fromLabel: "26") == "26")
        #expect(EvolutionMarking.availabilityVersion(fromLabel: "18.5") == "18.5")
        #expect(EvolutionMarking.availabilityVersion(fromLabel: "18.5.1") == "18.5.1")
        #expect(EvolutionMarking.availabilityVersion(fromLabel: "SwiftUI") == nil)
        #expect(EvolutionMarking.availabilityVersion(fromLabel: "18.5.1.2") == nil)
        #expect(EvolutionMarking.availabilityVersion(fromLabel: "18.") == nil)
        #expect(EvolutionMarking.availabilityVersion(fromLabel: " 18.5") == nil)
    }

    /// The attribute prepends as its own line at the unit's indent level,
    /// carrying no annotation of its own; an empty unit stays empty.
    @Test func attributePrependsAboveTheUnit() {
        let declarationLine = EvolutionLine(
            content: "func bar()",
            indentLevel: 1,
            annotation: annotation([false, true, true], [LineageEvent(versionIndex: 1, status: .added)])
        )
        let lines = EvolutionMarking.prependingAvailabilityAttribute("@available(macOS, introduced: 2.0)", to: [declarationLine], indentLevel: 1)
        #expect(lines.count == 2)
        #expect(lines[0].content.string == "@available(macOS, introduced: 2.0)")
        #expect(lines[0].indentLevel == 1)
        #expect(lines[0].annotation == nil)
        #expect(lines[1].content.string == "func bar()")

        #expect(EvolutionMarking.prependingAvailabilityAttribute(nil, to: [declarationLine], indentLevel: 1).count == 1)
        #expect(EvolutionMarking.prependingAvailabilityAttribute("@available(macOS, introduced: 2.0)", to: [], indentLevel: 1).isEmpty)
    }

    // MARK: - Legend & warnings

    @Test func legendNamesTheAxisAndMapsBitmapPositions() {
        let evolution = ABIEvolution(versions: versionAxis)
        let legend = EvolutionMarking.legendLines(for: evolution).string
        #expect(legend == """
        // Swift ABI evolution across 3 versions: 1.0 → 2.0 → 3.0
        // Bitmap positions: [1] 1.0  [2] 2.0  [3] 3.0
        """)
    }

    /// The availability semantic-resolution note appears exactly when
    /// attributes are enabled — the default legend stays byte-identical.
    @Test func legendGainsTheAvailabilityNoteOnlyWhenEnabled() {
        let evolution = ABIEvolution(versions: versionAxis)
        let defaultLegend = EvolutionMarking.legendLines(for: evolution).string
        #expect(!defaultLegend.contains("@available"))
        let annotatedLegend = EvolutionMarking.legendLines(for: evolution, availabilityAnnotationPlatform: "iOS").string
        #expect(annotatedLegend.hasPrefix(defaultLegend))
        #expect(annotatedLegend.contains("// @available(iOS, …) attributes are axis-resolution facts"))
    }

    @Test func legendNamesTheVersionsWithoutLocalSwiftSymbols() {
        let evolution = ABIEvolution(versions: versionAxis, versionIndicesWithoutLocalSwiftSymbols: [1])
        let legend = EvolutionMarking.legendLines(for: evolution).string
        #expect(legend.contains("\n// 2.0 carries no local Swift symbols, so its non-exported declarations cannot be seen: ◌ not observable, ◍ not observable but present in the versions on both sides (inferred)."))
        #expect(!EvolutionMarking.legendLines(for: ABIEvolution(versions: versionAxis)).string.contains("local Swift symbols"))
    }

    /// One line per set of facts, with the versions it is about (evolution
    /// proposal `legacy-swift-metadata`); a fact no comparison goes by names
    /// no version.
    @Test func legendNamesTheVersionsThatDoNotRecordFacts() {
        let evolution = ABIEvolution(versions: versionAxis, unrecordedFactsByVersion: [.genericRequirements, [.genericRequirements, .superclasses], .protocolConstraints])
        let lines = EvolutionMarking.legendLines(for: evolution).string.components(separatedBy: "\n")
        #expect(lines.dropFirst(2) == [
            "// The Swift metadata of 1.0–2.0 does not record the where clauses of generic types, so what these would show cannot be seen there: ◌ not observable, ◍ not observable but present in the versions on both sides (inferred).",
        ])
    }

    @Test func warningsAreNilWithoutDiagnostics() {
        #expect(EvolutionMarking.warningsLines(for: ABIEvolution(versions: versionAxis)) == nil)
    }

    @Test func warningsMirrorTheReporterSections() throws {
        let evolution = ABIEvolution(
            versions: versionAxis,
            keyCollisionsByVersion: [
                [],
                [ABIKeyCollision(key: .printed("k"), containerName: "Module.Foo", droppedSignatures: ["var x: Swift.Int"])],
                [],
            ],
            remangleFallbacksByVersion: [
                [],
                [],
                [ABIRemangleFallback(key: .printed("unmangled:f"), containerName: nil, signature: "func f()")],
            ]
        )
        let warnings = try #require(EvolutionMarking.warningsLines(for: evolution)).string
        #expect(warnings.contains("// Warnings — identity-key collisions"))
        #expect(warnings.contains("//   2.0 · Module.Foo · dropped: var x: Swift.Int"))
        #expect(warnings.contains("// Warnings — remangle-fallback keys"))
        #expect(warnings.contains("//   3.0 · func f()"))
    }

    // MARK: - Container assembly

    @Test func emptyBodyRendersInlineBraces() {
        let headerAnnotation = annotation([false, true, true], [LineageEvent(versionIndex: 1, status: .added)])
        let lines = EvolutionContainerAssembler.assemble(
            header: "public struct Foo",
            annotation: headerAnnotation,
            bodyUnits: [],
            level: 1
        )
        #expect(lines.count == 1)
        #expect(lines[0].content.string == "public struct Foo {}")
        #expect(lines[0].indentLevel == 0)
        #expect(lines[0].annotation == headerAnnotation)
    }

    @Test func bodyAndClosingBraceFollowTheHeader() {
        let headerAnnotation = annotation([true, false, false], [LineageEvent(versionIndex: 1, status: .removed)])
        let bodyLine = EvolutionLine(content: "var x: Swift.Int", indentLevel: 1, annotation: nil)
        let lines = EvolutionContainerAssembler.assemble(
            header: "public struct Foo",
            annotation: headerAnnotation,
            bodyUnits: [[bodyLine]],
            level: 1
        )
        #expect(lines.map(\.content.string) == ["public struct Foo {", "var x: Swift.Int", "}"])
        #expect(lines[0].annotation == headerAnnotation)
        #expect(lines[2].annotation == nil)
    }
}

/// Unit tests for the lineage → annotation join: a lookup hit yields an
/// annotation, a miss is the "present throughout, never changed" verdict, and
/// a container whose lineage exists only because of member events keeps its
/// header bare.
@Suite
struct EvolutionAnnotationIndexTests {
    private let versionAxis: [ABIVersionDescriptor] = [
        ABIVersionDescriptor(label: "1.0"),
        ABIVersionDescriptor(label: "2.0"),
    ]

    private var memberLineage: MemberLineage {
        MemberLineage(
            key: .printed("member"),
            kind: .function,
            presence: [true, false],
            events: [LineageEvent(versionIndex: 1, status: .removed)]
        )
    }

    @Test func containerWithPresenceEventsAnnotates() {
        let lineage = ContainerLineage(
            key: .printed("container"),
            name: "Module.Foo",
            containerKind: .type,
            presence: [true, false],
            events: [LineageEvent(versionIndex: 1, status: .removed)],
            memberLineages: []
        )
        let index = EvolutionAnnotationIndex(evolution: ABIEvolution(versions: versionAxis, types: [lineage]))
        let annotation = index.containerAnnotation(forKey: .printed("container"))
        #expect(annotation == EvolutionAnnotation(presence: [true, false], events: lineage.events))
        #expect(index.containerAnnotation(forKey: .printed("absent")) == nil)
    }

    /// A container that exists on every version but has member events still
    /// materializes a lineage — with empty container events. Its header must
    /// stay bare: the signal belongs on the member lines.
    @Test func memberOnlyLineageKeepsTheContainerHeaderBare() {
        let lineage = ContainerLineage(
            key: .printed("container"),
            name: "Module.Foo",
            containerKind: .type,
            presence: [true, true],
            events: [],
            memberLineages: [memberLineage]
        )
        let index = EvolutionAnnotationIndex(evolution: ABIEvolution(versions: versionAxis, types: [lineage]))
        #expect(index.containerAnnotation(forKey: .printed("container")) == nil)
        let annotation = index.memberAnnotation(forContainerKey: .printed("container"), memberKey: .printed("member"))
        #expect(annotation == EvolutionAnnotation(presence: [true, false], events: memberLineage.events))
        #expect(index.memberAnnotation(forContainerKey: .printed("container"), memberKey: .printed("absent")) == nil)
    }

    /// `Tea.(CodingKeys in $1a2b3c)`, and `Tea.Seal.(CodingKeys in _0123…)`.
    private static let codingKeysByPosition = ABIKey.mangled("3Tea10CodingKeys7$1a2b3cLLO")
    private static let codingKeysOfSeal = ABIKey.mangled("3Tea4SealV10CodingKeys33_0123456789ABCDEF0123456789ABCDEFLLO")
    private static let seal = ABIKey.mangled("3Tea4SealV")

    /// The key of the type's conformance to `Equatable`.
    private static func conformanceKey(of typeKey: ABIKey, kindToken: String = "enum") -> ABIKey {
        ABIDiffer.extensionContainerKey(
            kindToken: kindToken,
            targetSortKey: typeKey.sortKey,
            protocolSortKey: ABIKey.mangled("SQ").sortKey,
            whereSortKey: nil,
            isRetroactive: false
        )
    }

    /// A version with `Tea.Seal`, a private type and a conformance of each.
    private static func version(privateType: ABIKey, unrecordedFacts: ABIUnrecordedFacts = []) -> ABISnapshot {
        func conformance(of typeKey: ABIKey, kindToken: String) -> ContainerSnapshot {
            ContainerSnapshot(key: conformanceKey(of: typeKey, kindToken: kindToken), name: typeKey.sortKey, kind: .conformanceExtension, members: [])
        }
        return ABISnapshot(
            types: [seal, privateType].map { ContainerSnapshot(key: $0, name: $0.sortKey, kind: .type, members: []) },
            conformanceExtensions: [conformance(of: seal, kindToken: "struct"), conformance(of: privateType, kindToken: "enum")],
            unrecordedFacts: unrecordedFacts
        )
    }

    /// The evolution says nothing of such an extension: its type does.
    @Test func extensionUnseenWithItsTypeHasTheAnnotationOfTheType() throws {
        let evolution = try ABIEvolutionBuilder().evolution(
            of: [
                Self.version(privateType: Self.codingKeysByPosition, unrecordedFacts: [.enclosingTypes]),
                Self.version(privateType: Self.codingKeysOfSeal),
                Self.version(privateType: Self.codingKeysOfSeal),
            ],
            versions: ["1.0", "2.0", "3.0"].map { ABIVersionDescriptor(label: $0) }
        )
        try #require(evolution.types.count == 2)
        #expect(evolution.conformanceExtensions.isEmpty)

        let index = EvolutionAnnotationIndex(evolution: evolution)
        let unplaced = EvolutionAnnotation(presence: [true, false, false], events: [], presenceStates: [.present, .unobservable, .unobservable])
        #expect(index.containerAnnotation(forKey: Self.codingKeysByPosition) == unplaced)
        #expect(index.containerAnnotation(forKey: Self.conformanceKey(of: Self.codingKeysByPosition)) == unplaced)
        let placed = EvolutionAnnotation(presence: [false, true, true], events: [], presenceStates: [.unobservable, .present, .present])
        #expect(index.containerAnnotation(forKey: Self.codingKeysOfSeal) == placed)
        #expect(index.containerAnnotation(forKey: Self.conformanceKey(of: Self.codingKeysOfSeal)) == placed)

        // One of a type every version shows is present throughout.
        #expect(index.containerAnnotation(forKey: Self.conformanceKey(of: Self.seal, kindToken: "struct")) == nil)
    }

    @Test func extensionTakesOnlyWhatConcernsItFromItsType() {
        func index(of typeLineage: ContainerLineage) -> EvolutionAnnotationIndex {
            EvolutionAnnotationIndex(evolution: ABIEvolution(versions: versionAxis, types: [typeLineage]))
        }
        func lineage(presence: [Bool], presenceStates: [LineagePresenceState]?) -> ContainerLineage {
            ContainerLineage(
                key: Self.codingKeysOfSeal,
                name: "Tea.Seal.CodingKeys",
                containerKind: .type,
                presence: presence,
                events: [],
                memberLineages: [memberLineage],
                presenceStates: presenceStates,
                imageMoves: [ImageMove(versionIndex: 1, oldImageNames: ["Tea"], newImageNames: ["TeaCore"])]
            )
        }
        let extensionKey = Self.conformanceKey(of: Self.codingKeysOfSeal)
        // Neither that the type moved nor that a member of it changed.
        #expect(index(of: lineage(presence: [true, true], presenceStates: nil)).containerAnnotation(forKey: extensionKey) == nil)
        #expect(
            index(of: lineage(presence: [false, true], presenceStates: [.unobservable, .present])).containerAnnotation(forKey: extensionKey)
                == EvolutionAnnotation(presence: [false, true], events: [], presenceStates: [.unobservable, .present])
        )
    }

    @Test func globalLineagesResolveByKey() {
        let index = EvolutionAnnotationIndex(evolution: ABIEvolution(versions: versionAxis, globalFunctions: [memberLineage]))
        #expect(index.globalAnnotation(forKey: .printed("member")) != nil)
        #expect(index.globalAnnotation(forKey: .printed("absent")) == nil)
    }
}
