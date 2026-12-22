import Foundation
import Testing
import MachOKit
import MachOFoundation
import Demangling
@testable import MachOSwiftSection
@_spi(Internals) import SwiftInspection
@testable import SwiftLayout
import SwiftSectionFixtureSupport

/// Inputs only a malformed binary carries, which made the static layout
/// engine trap, recurse until the stack ran out, or build without bound —
/// taking a host that reads untrusted binaries with it (2026-11-29 codebase
/// audit, findings 7–9). The binaries are a compiled library with a few bytes
/// rewritten; the ones that used to crash run in a child process.
@Suite
struct MalformedBinaryLayoutTests {
    private static let moduleName = "MalformedBinaryLayoutFixture"

    /// `FixtureAnchor` is ballast: a fixture dylib with no class has no
    /// `__DATA` segment, which older MachOKit releases mis-walked.
    private static let source = """
    public final class FixtureAnchor {}

    public class Base {
        public var base: Int = 0
    }

    public final class Derived: Base {
        public var derived: Int8 = 0
    }

    public enum Choice {
        case first(Int)
        case second(String)
        case third
        case fourth
    }

    public protocol Shape {
        associatedtype Element
    }

    public struct Circle: Shape {
        public typealias Element = Int
    }

    public struct Holder<Item: Shape> {
        public var element: Item.Element
    }

    // Room for a mangled name the test writes into the image.
    public let witnessFiller = "\(String(repeating: "W", count: 160))"
    """

    private static func compiledLibrary() throws -> URL {
        try FixtureCompiler.shared.dynamicLibrary(
            named: moduleName,
            language: .swift,
            source: source,
            arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
        )
    }

    private static func typeDescriptor(named name: String, in machOFile: MachOFile) throws -> TypeContextDescriptorWrapper {
        try #require(try machOFile.swift.typeContextDescriptors.first { try $0.namedContextDescriptor.name(in: machOFile.context) == name }, "no \(name) in the fixture")
    }

    private static func int32(at fileOffset: Int, in bytes: Data) -> Int32 {
        bytes[fileOffset ..< fileOffset + 4].withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(as: Int32.self)) }
    }

    // MARK: - Cases (finding 7)

    /// `Choice`'s empty-case count, raised past any enum a compiler emits.
    /// A multi-payload enum's count sits at offset 24 of its descriptor
    /// (flags, parent, name, accessor, fields, payload cases).
    @Test func anEnumClaimingMoreCasesThanAnyCompilerEmitsIsNotProjected() throws {
        let library = try Self.compiledLibrary()
        let original = try HostSlice.machOFile(at: library)
        let originalChoice = try Self.typeDescriptor(named: "Choice", in: original)
        let originalCalculator = StaticLayoutCalculator(imageUniverse: try ImageUniverse.singleImage(original))
        try #require(originalCalculator.enumCaseLayoutResult(forDescriptor: originalChoice) != nil, "the unpatched enum projects no layout")

        let claimedEmptyCaseCount: UInt32 = 1 << 17
        let patched = try HostSlice.machOFile(at: try CompiledFixtureCopies.patchedCopy(of: library) { bytes, file in
            let choice = try Self.typeDescriptor(named: "Choice", in: file)
            CompiledFixtureCopies.write(claimedEmptyCaseCount, at: choice.typeContextDescriptor.offset + 24, in: &bytes)
        })
        let choice = try Self.typeDescriptor(named: "Choice", in: patched)
        try #require(choice.enum?.numberOfEmptyCases == Int(claimedEmptyCaseCount), "the patch missed the empty-case count")
        let calculator = StaticLayoutCalculator(imageUniverse: try ImageUniverse.singleImage(patched))
        #expect(calculator.enumCaseLayoutResult(forDescriptor: choice) == nil)
    }

    /// `getEnumTagCounts` does `unsigned` arithmetic, as the runtime's does,
    /// and wraps where the Swift port trapped.
    @Test func tagCountsOfAnEnumClaimingEveryEmptyCaseDoNotTrap() async {
        await #expect(processExitsWith: .success) {
            let counts = getEnumTagCounts(payloadSize: 1, emptyCases: .max, payloadCases: 1)
            exit(counts.numTagBytes >= 0 ? EXIT_SUCCESS : 2)
        }
    }

    // MARK: - Sizes (finding 8)

    /// `(InlineArray<9223372036854775807, Int8>, Int8)`: the array's bytes
    /// fit an `Int`, the next element's offset does not. The demangler reads
    /// no number past `Int32.max`, as upstream's does, so the mangling carries
    /// a count of 1 and `InlineArrayCountRewriter` puts the real one in.
    private static let overflowingTupleMangling = "s11InlineArrayVy$0_s4Int8VG_s4Int8Vt"

    private static let overflowingInlineArrayCount = UInt64(Int.max)

    /// Replaces the count of every `InlineArray` in a type with `count`.
    private final class InlineArrayCountRewriter: Node.Rewriter {
        private let count: UInt64

        init(count: UInt64) {
            self.count = count
        }

        override func visit(_ node: Node) -> Node {
            node.kind == .integer ? Node.create(kind: .integer, contents: .index(count)) : node
        }
    }

    @Test func aTupleWhoseElementOffsetOverflowsReadsAsUnknown() async {
        await #expect(processExitsWith: .success) {
            exit(Self.layOutTheOverflowingTuple())
        }
    }

    /// The tuple the test lays out: one `InlineArray` count, and it is the
    /// overflowing one.
    @Test func theOverflowingTupleCarriesTheOverflowingCount() throws {
        let typeNode = InlineArrayCountRewriter(count: Self.overflowingInlineArrayCount).rewrite(try demangleAsNode(Self.overflowingTupleMangling, isType: true))
        #expect(typeNode.all(of: .integer).map(\.index) == [Self.overflowingInlineArrayCount])
    }

    private static func layOutTheOverflowingTuple() -> Int32 {
        guard let libswiftCore = MachOImage(name: "libswiftCore"),
              let universe = try? ImageUniverse.singleImage(libswiftCore),
              let demangledNode = try? demangleAsNode(overflowingTupleMangling, isType: true)
        else { return EXIT_FAILURE }
        let typeNode = InlineArrayCountRewriter(count: overflowingInlineArrayCount).rewrite(demangledNode)
        let resolver = StaticTypeLayoutResolver(imageUniverse: universe)
        do {
            _ = try resolver.layout(forTypeNode: typeNode, in: universe.rootImage)
            // A layout no value can have.
            return 2
        } catch {
            return EXIT_SUCCESS
        }
    }

    @Test func foldingAFieldPastIntMaxDoesNotTrap() async {
        await #expect(processExitsWith: .success) {
            let huge = StaticTypeLayout(size: .max, stride: .max, alignmentMask: 0, extraInhabitantCount: 0, isBitwiseTakable: true)
            let byte = StaticTypeLayout(size: 1, stride: 1, alignmentMask: 0, extraInhabitantCount: 0, isBitwiseTakable: true)
            let folded = try? BasicLayout.compute(startOffset: 0, startAlignmentMask: 0, fieldLayouts: [huge, byte])
            exit(folded == nil ? EXIT_SUCCESS : 2)
        }
    }

    // MARK: - Superclasses (finding 9)

    /// `Derived`'s superclass name pointed at the name its own field
    /// descriptor starts with — itself. A class descriptor's superclass
    /// pointer sits at offset 20 (flags, parent, name, accessor, fields), its
    /// field-descriptor pointer at 16; a field descriptor starts with the
    /// pointer to its type's name.
    @Test func aClassThatIsItsOwnSuperclassReadsAsCyclic() async {
        await #expect(processExitsWith: .success) {
            exit(Self.layOutTheClassThatIsItsOwnSuperclass())
        }
    }

    private static func layOutTheClassThatIsItsOwnSuperclass() -> Int32 {
        do {
            let patchedLibrary = try CompiledFixtureCopies.patchedCopy(of: try compiledLibrary()) { bytes, file in
                let derived = try typeDescriptor(named: "Derived", in: file).typeContextDescriptor.offset
                let fieldDescriptor = derived + 16 + Int(int32(at: derived + 16, in: bytes))
                let ownName = fieldDescriptor + Int(int32(at: fieldDescriptor, in: bytes))
                CompiledFixtureCopies.write(Int32(ownName - (derived + 20)), at: derived + 20, in: &bytes)
            }
            let patched = try HostSlice.machOFile(at: patchedLibrary)
            guard case .class(let derived) = try typeDescriptor(named: "Derived", in: patched) else { return EXIT_FAILURE }
            let calculator = StaticLayoutCalculator(imageUniverse: try ImageUniverse.singleImage(patched))
            // The superclass start is unknown, and every field with it.
            let layout = try calculator.fieldLayout(of: .class(derived))
            let isCyclic = !layout.fields.isEmpty && layout.fields.allSatisfy { $0.resolution == .unknown(reason: .cyclicLayout) }
            return isCyclic ? EXIT_SUCCESS : 2
        } catch {
            return EXIT_FAILURE
        }
    }

    // MARK: - Associated types (finding 10)

    /// `Circle.Element`, spelled with `Circle` and `Shape` by name: an
    /// associated type relative to a base type (`Qx`), `AA` the module.
    private static let selfReferentialWitnessMangling = "\(moduleName.count)\(moduleName)6CircleV7ElementAA5ShapePQx"

    /// `Circle`'s witness for `Shape.Element` names `Circle.Element` — itself
    /// — instead of `Int`. The image's one associated-type descriptor (two
    /// names, a count, a record size) is followed by its record (a name, the
    /// witness); the witness name is written over the filler string.
    @Test func anAssociatedTypeWitnessNamingItselfReadsAsCyclic() async {
        await #expect(processExitsWith: .success) {
            exit(Self.layOutTheHolderOfTheSelfReferentialWitness())
        }
    }

    private static func layOutTheHolderOfTheSelfReferentialWitness() -> Int32 {
        do {
            let witnessBytes = Data(selfReferentialWitnessMangling.utf8) + [0]
            let patchedLibrary = try CompiledFixtureCopies.patchedCopy(of: try compiledLibrary()) { bytes, file in
                guard let associatedTypes = file.sections64.first(where: { $0.sectionName == "__swift5_assocty" }),
                      let filler = bytes.range(of: Data(String(repeating: "W", count: 160).utf8))
                else { throw CompiledFixtureCopies.Failure(description: "no associated-type section or filler") }
                bytes.replaceSubrange(filler.lowerBound ..< filler.lowerBound + witnessBytes.count, with: witnessBytes)
                let witnessPointer = Int(associatedTypes.offset) + 16 + 4
                CompiledFixtureCopies.write(Int32(filler.lowerBound - witnessPointer), at: witnessPointer, in: &bytes)
            }
            let patched = try HostSlice.machOFile(at: patchedLibrary)
            guard let witnessNode = try? demangleAsNode(selfReferentialWitnessMangling, isType: true),
                  witnessNode.first(of: .dependentMemberType) != nil,
                  let circle = try? demangleAsNode("\(moduleName.count)\(moduleName)6CircleV", isType: true)
            else { return 4 }
            let calculator = StaticLayoutCalculator(imageUniverse: try ImageUniverse.singleImage(patched))
            let layout = try fieldLayout(ofGenericQualifiedTypeName: "\(moduleName).Holder", genericArguments: [circle], with: calculator, in: patched)
            guard let element = layout.fields.first(where: { $0.fieldName == "element" }) else { return 5 }
            return element.resolution == .unknown(reason: .cyclicLayout) ? EXIT_SUCCESS : 2
        } catch {
            return EXIT_FAILURE
        }
    }
}
