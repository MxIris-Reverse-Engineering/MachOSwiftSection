import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
@_spi(Internals) import Demangling
import SwiftDeclarationRendering
import SwiftSectionFixtureSupport
import SwiftSectionTestingSupport
@testable import SwiftThunkAnalysis

/// A function type the runtime builds, from the words a thunk would hand
/// `swift_getFunctionTypeMetadata*`, and the mangling it must match.
enum RuntimeBuiltFunctionTypeSample: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case plain = "() -> ()"
    case sendable = "@Sendable () -> ()"
    case sendableAsync = "@Sendable () async -> ()"
    case genericAsyncThrowing = "@Sendable (A) async throws -> Swift.Bool"
    case mainActor = "@Swift.MainActor @Sendable () -> ()"
    case inoutParameter = "(inout Swift.String) -> ()"
    case block = "@convention(block) () -> ()"

    var testDescription: String { rawValue }

    static let unit = ThunkTypeExpression.namedByMetadataSymbol(symbolName: "_$sytN")
    static let bool = ThunkTypeExpression.namedByMetadataSymbol(symbolName: "_$sSbN")
    static let string = ThunkTypeExpression.namedByMetadataSymbol(symbolName: "_$sSSN")
    static let mainActorType = ThunkTypeExpression.namedByMetadataSymbol(symbolName: "_$sScMN")

    /// The flags word IRGen emits for the type: the parameter count, the
    /// convention, and the throws, parameter-flags, escaping, global-actor,
    /// async and Sendable bits.
    var flags: UInt32 {
        switch self {
        case .plain: 0x0400_0000
        case .sendable: 0x4400_0000
        case .sendableAsync: 0x6400_0000
        case .genericAsyncThrowing: 0x6500_0001
        case .mainActor: 0x5400_0000
        case .inoutParameter: 0x0600_0001
        case .block: 0x0401_0000
        }
    }

    var parameterFlags: [UInt32]? {
        self == .inoutParameter ? [1] : nil
    }

    var parameters: [ThunkTypeExpression] {
        switch self {
        case .genericAsyncThrowing: [.argument(index: 0)]
        case .inoutParameter: [Self.string]
        default: []
        }
    }

    var result: ThunkTypeExpression {
        self == .genericAsyncThrowing ? Self.bool : Self.unit
    }

    var globalActor: ThunkTypeExpression? {
        self == .mainActor ? Self.mainActorType : nil
    }

    /// The type as a demangled mangling, in a `.type` envelope: the
    /// runtime's own mangling of the metatype for a concrete type, and for
    /// the generic one the type the compiler mangled into the probe's
    /// `GenericHolder.asyncHandler` initializer symbol (`…vpfi`).
    func demangledNode() async throws -> Node {
        let metatype: Any.Type
        switch self {
        case .plain: metatype = (() -> Void).self
        case .sendable: metatype = (@Sendable () -> Void).self
        case .sendableAsync: metatype = (@Sendable () async -> Void).self
        case .genericAsyncThrowing: return try await Self.probeAsyncHandlerFunctionNode()
        // Swift 6 makes a global-actor-isolated function type Sendable
        // (SE-0434), and its metadata says so.
        case .mainActor: metatype = (@MainActor @Sendable () -> Void).self
        case .inoutParameter: metatype = ((inout String) -> Void).self
        case .block: metatype = (@convention(block) () -> Void).self
        }
        return try RuntimeBuiltTypeNodeTests.demangledNode(of: metatype)
    }

    private static func probeAsyncHandlerFunctionNode() async throws -> Node {
        let machOFile = try RuntimeBuiltProbe.machOFile(.unstripped)
        for symbolName in machOFile.symbols.map(\.name) where symbolName.contains("13GenericHolderC") && symbolName.hasSuffix("vpfi") {
            let initializerNode = try await demangleAsNode(String(symbolName.dropFirst()))
            guard let variableNode = initializerNode.first(of: Node.Kind.variable),
                  variableNode[safeChild: 1]?.text == "asyncHandler",
                  let functionNode = variableNode.first(of: Node.Kind.functionType)
            else { continue }
            return Node.createTransient(kind: .type, children: [functionNode])
        }
        throw RuntimeBuiltTypeNodeTests.MissingSample(description: "no GenericHolder.asyncHandler initializer in the probe")
    }
}

/// A tuple type the runtime builds, from the elements and labels a thunk
/// would hand `swift_getTupleTypeMetadata*`, and the mangling it must match.
enum RuntimeBuiltTupleTypeSample: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case pair = "(Swift.Int, Swift.String)"
    case firstLabelled = "(first: Swift.Int, Swift.String)"
    case secondLabelled = "(Swift.Int, second: Swift.String)"
    case bothLabelled = "(first: Swift.Int, second: Swift.String)"
    case unitElement = "(Swift.Int, ())"
    case fourElements = "(Swift.Int, Swift.String, Swift.Bool, Swift.Int)"
    case nestedTuple = "(Swift.Int, (Swift.String, Swift.Bool))"
    case genericPair = "(A, Swift.Int)"

    var testDescription: String { rawValue }

    static let int = ThunkTypeExpression.namedByMetadataSymbol(symbolName: "_$sSiN")

    var elements: [ThunkTypeExpression.TupleElement] {
        let int = Self.int
        let string = RuntimeBuiltFunctionTypeSample.string
        let bool = RuntimeBuiltFunctionTypeSample.bool
        switch self {
        case .pair: return [.init(type: int), .init(type: string)]
        case .firstLabelled: return [.init(label: "first", type: int), .init(type: string)]
        case .secondLabelled: return [.init(type: int), .init(label: "second", type: string)]
        case .bothLabelled: return [.init(label: "first", type: int), .init(label: "second", type: string)]
        case .unitElement: return [.init(type: int), .init(type: RuntimeBuiltFunctionTypeSample.unit)]
        case .fourElements: return [.init(type: int), .init(type: string), .init(type: bool), .init(type: int)]
        case .nestedTuple: return [.init(type: int), .init(type: .tuple([.init(type: string), .init(type: bool)]))]
        case .genericPair: return [.init(type: .argument(index: 0)), .init(type: int)]
        }
    }

    /// The type as a demangled mangling, in a `.type` envelope: the
    /// runtime's own mangling of the metatype for a concrete type, and for
    /// the generic one the type the compiler mangled into the probe's
    /// `GenericHolder.pair` initializer symbol (`…vpfi`).
    func demangledNode() async throws -> Node {
        let metatype: Any.Type
        switch self {
        case .pair: metatype = (Int, String).self
        case .firstLabelled: metatype = (first: Int, String).self
        case .secondLabelled: metatype = (Int, second: String).self
        case .bothLabelled: metatype = (first: Int, second: String).self
        case .unitElement: metatype = (Int, Void).self
        case .fourElements: metatype = (Int, String, Bool, Int).self
        case .nestedTuple: metatype = (Int, (String, Bool)).self
        case .genericPair: return try await Self.probePairTupleNode()
        }
        return try RuntimeBuiltTypeNodeTests.demangledNode(of: metatype)
    }

    private static func probePairTupleNode() async throws -> Node {
        let machOFile = try RuntimeBuiltProbe.machOFile(.unstripped)
        for symbolName in machOFile.symbols.map(\.name) where symbolName.contains("13GenericHolderC") && symbolName.hasSuffix("vpfi") {
            let initializerNode = try await demangleAsNode(String(symbolName.dropFirst()))
            guard let variableNode = initializerNode.first(of: Node.Kind.variable),
                  variableNode[safeChild: 1]?.text == "pair",
                  let tupleNode = variableNode.first(of: Node.Kind.tuple)
            else { continue }
            return Node.createTransient(kind: .type, children: [tupleNode])
        }
        throw RuntimeBuiltTypeNodeTests.MissingSample(description: "no GenericHolder.pair initializer in the probe")
    }
}

/// The nodes built for the types the runtime builds — function types,
/// tuple types and associated types — against the demangler's reading of real manglings, compared
/// node by node rather than by eye; and the flag words the function type
/// decoding refuses.
@Suite(ExclusiveImageAccess(RuntimeBuiltProbe.moduleName))
struct RuntimeBuiltTypeNodeTests {
    struct MissingSample: Error, CustomStringConvertible {
        let description: String
    }

    /// Names the leaves the samples use: metadata symbols, and the owner's
    /// first generic parameter for `.argument(index: 0)`; a test-supplied
    /// table for anything else.
    private static func typeNode(for expression: ThunkTypeExpression, table: [ThunkTypeExpression: Node] = [:]) -> Node? {
        if let node = table[expression] { return node }
        switch expression {
        case .namedByMetadataSymbol(let symbolName):
            return ThunkTypeNodeBuilder.typeNode(forMetadataSymbolNamed: symbolName)
        case .argument(let index):
            return Node.createTransient(kind: .type, children: [
                Node.createTransient(kind: .dependentGenericParamType, children: [
                    Node.createTransient(kind: .index, index: 0),
                    Node.createTransient(kind: .index, index: UInt64(index)),
                ]),
            ])
        case .associatedType(let base, let descriptor):
            return ThunkTypeNodeBuilder.associatedTypeNode(memberOf: base, descriptor: descriptor, typeNode: { Self.typeNode(for: $0, table: table) })
        case .tuple(let elements):
            return ThunkTypeNodeBuilder.tupleTypeNode(for: elements, typeNode: { Self.typeNode(for: $0, table: table) })
        default:
            return nil
        }
    }

    /// The runtime's mangling of `metatype`, demangled into a `.type`
    /// envelope.
    static func demangledNode(of metatype: Any.Type) throws -> Node {
        let node = try #require(RuntimeTypeNameDemangling.node(forMetatype: metatype), "the runtime has no mangling for \(metatype)")
        return node.kind == .type ? node : Node.createTransient(kind: .type, children: [node])
    }

    private func builtNode(
        flags: UInt32,
        parameterFlags: [UInt32]? = nil,
        parameters: [ThunkTypeExpression],
        result: ThunkTypeExpression,
        globalActor: ThunkTypeExpression? = nil,
        table: [ThunkTypeExpression: Node] = [:]
    ) throws -> Node {
        let functionType = try #require(ThunkFunctionTypeDecoding.functionType(
            flags: flags,
            parameterFlags: parameterFlags,
            parameters: parameters,
            result: result,
            globalActor: globalActor
        ), "the flags 0x\(String(flags, radix: 16)) did not decode")
        return try #require(ThunkTypeNodeBuilder.functionTypeNode(for: functionType, typeNode: { Self.typeNode(for: $0, table: table) }))
    }

    // MARK: - Function types

    /// Each sample's flag words decode, and the node built from them is the
    /// node the demangler reads from the type's real mangling — the same
    /// tree, not only the same text.
    @Test(arguments: RuntimeBuiltFunctionTypeSample.allCases)
    func functionNodeMatchesTheDemangledMangling(sample: RuntimeBuiltFunctionTypeSample) async throws {
        let built = try builtNode(
            flags: sample.flags,
            parameterFlags: sample.parameterFlags,
            parameters: sample.parameters,
            result: sample.result,
            globalActor: sample.globalActor
        )
        let demangled = try await sample.demangledNode()
        #expect(await demangled.print(using: .default) == sample.rawValue, "the mangling is the sample's type")
        #expect(await built.print(using: .default) == sample.rawValue)
        #expect(built == demangled, "\(built)\nis not\n\(demangled)")
    }

    /// A single parameter that is not itself a tuple is the parameter list
    /// on its own; a single tuple parameter is wrapped in a tuple of one,
    /// so it does not read as two parameters.
    @Test func singleNonTupleParameterIsNotWrapped() async throws {
        let int = ThunkTypeExpression.namedByMetadataSymbol(symbolName: "_$sSiN")
        let single = try builtNode(flags: 0x0400_0001, parameters: [int], result: RuntimeBuiltFunctionTypeSample.bool)
        let singleDemangled = try Self.demangledNode(of: ((Int) -> Bool).self)
        #expect(single == singleDemangled)
        let argumentTuple = try #require(single.firstChild?.children.first(where: { $0.kind == .argumentTuple }))
        #expect(argumentTuple.firstChild?.firstChild?.kind == .structure)

        // A tuple a test names: the tuple metadata is not this step's.
        let pairExpression = ThunkTypeExpression.constantMetadata(address: 0x10)
        let pairNode = try Self.demangledNode(of: (Int, String).self)
        let tupleParameter = try builtNode(
            flags: 0x0400_0001,
            parameters: [pairExpression],
            result: RuntimeBuiltFunctionTypeSample.unit,
            table: [pairExpression: pairNode]
        )
        let tupleParameterDemangled = try Self.demangledNode(of: (((Int, String)) -> Void).self)
        #expect(tupleParameter == tupleParameterDemangled)
        #expect(await tupleParameter.print(using: .default) == "((Swift.Int, Swift.String)) -> ()")
    }

    // MARK: - What the decoding refuses

    /// A bit the decoding does not model answers `nil`, never a function
    /// type with the bit dropped: a convention past the four, an unassigned
    /// extended flag, an isolation kind past the two named, a parameter
    /// flag past the defined ones, an ownership past the four. Each next
    /// to the same words without the bit, which decode.
    @Test func unknownFlagBitAnswersNil() {
        let unit = RuntimeBuiltFunctionTypeSample.unit
        let string = RuntimeBuiltFunctionTypeSample.string
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x0403_0000, parameters: [], result: unit)?.representation == .cFunctionPointer, "convention 3")
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x0404_0000, parameters: [], result: unit) == nil, "convention 4")

        let sendingResult = ThunkFunctionTypeDecoding.functionType(flags: 0x8400_0000, extendedFlags: 0x10, parameters: [], result: unit)
        #expect(sendingResult?.hasSendingResult == true)
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x8400_0000, extendedFlags: 0x30, parameters: [], result: unit) == nil, "extended bit 5")
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x8400_0000, extendedFlags: 0x8000, parameters: [], result: unit) == nil, "extended bit 15")

        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x8400_0000, extendedFlags: 0x2, parameters: [], result: unit)?.isolation == .isolatedAny)
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x8400_0000, extendedFlags: 0x4, parameters: [], result: unit)?.isolation == .nonisolatedNonsending)
        for unknownIsolationKind: UInt32 in [0x6, 0x8, 0xE] {
            #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x8400_0000, extendedFlags: unknownIsolationKind, parameters: [], result: unit) == nil, "isolation 0x\(String(unknownIsolationKind, radix: 16))")
        }

        let owned = ThunkFunctionTypeDecoding.functionType(flags: 0x0600_0001, parameterFlags: [0x803], parameters: [string], result: unit)
        #expect(owned?.parameters.first?.ownership == .owned)
        #expect(owned?.parameters.first?.isSending == true)
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x0600_0001, parameterFlags: [0x1000], parameters: [string], result: unit) == nil, "parameter bit 12")
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x0600_0001, parameterFlags: [0x4], parameters: [string], result: unit) == nil, "ownership 4")
    }

    /// A differentiable function type is not modelled: its flag answers
    /// `nil`.
    @Test func differentiableAnswersNil() {
        let unit = RuntimeBuiltFunctionTypeSample.unit
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x0400_0000, parameters: [], result: unit) != nil)
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x0C00_0000, parameters: [], result: unit) == nil)
    }

    /// Nor is a `@noDerivative` parameter, which only a differentiable
    /// function has.
    @Test func noDerivativeParameterAnswersNil() {
        let unit = RuntimeBuiltFunctionTypeSample.unit
        let string = RuntimeBuiltFunctionTypeSample.string
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x0600_0001, parameterFlags: [0], parameters: [string], result: unit) != nil)
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x0600_0001, parameterFlags: [0x200], parameters: [string], result: unit) == nil)
    }

    /// Nor a function type that suppresses invertible protocols
    /// (`~Copyable`, `~Escapable`), carried in the extended flags' high
    /// half.
    @Test func invertedProtocolsAnswerNil() {
        let unit = RuntimeBuiltFunctionTypeSample.unit
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x8400_0000, extendedFlags: 0, parameters: [], result: unit) != nil)
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x8400_0000, extendedFlags: 0x1_0000, parameters: [], result: unit) == nil, "~Copyable")
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x8400_0000, extendedFlags: 0x2_0000, parameters: [], result: unit) == nil, "~Escapable")
    }

    /// Flags that disagree with what was passed answer `nil`: a parameter
    /// count other than the parameters', parameter flags without the flag
    /// or the flag without them, a global actor without its flag or the
    /// flag without one, extended flags the flags word does not announce,
    /// and typed throws on a function that does not throw.
    @Test func flagsThatDisagreeWithTheArgumentsAnswerNil() {
        let unit = RuntimeBuiltFunctionTypeSample.unit
        let string = RuntimeBuiltFunctionTypeSample.string
        let mainActor = RuntimeBuiltFunctionTypeSample.mainActorType
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x0400_0002, parameters: [string], result: unit) == nil, "count")
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x0400_0001, parameterFlags: [0], parameters: [string], result: unit) == nil, "parameter flags without the flag")
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x0600_0001, parameters: [string], result: unit) == nil, "the flag without parameter flags")
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x0600_0001, parameterFlags: [0, 0], parameters: [string], result: unit) == nil, "parameter flags count")
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x0400_0000, parameters: [], result: unit, globalActor: mainActor) == nil, "a global actor without the flag")
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x1400_0000, parameters: [], result: unit) == nil, "the flag without a global actor")
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x9400_0000, extendedFlags: 0x2, parameters: [], result: unit, globalActor: mainActor) == nil, "a global actor and @isolated(any)")
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x0400_0000, extendedFlags: 0x10, parameters: [], result: unit) == nil, "extended flags not announced")
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x8400_0000, extendedFlags: 0x1, parameters: [], result: unit, thrownError: string) == nil, "typed throws on a non-throwing function")
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x8500_0000, extendedFlags: 0x1, parameters: [], result: unit) == nil, "typed throws without the type")
        #expect(ThunkFunctionTypeDecoding.functionType(flags: 0x8500_0000, extendedFlags: 0x1, parameters: [], result: unit, thrownError: string)?.throwing == .typed(string))
    }

    /// An extended function type's isolation, typed throws and `sending`
    /// result land where the demangler puts them.
    @Test func extendedFunctionNodeMatchesTheDemangledMangling() async throws {
        // The runtime builds these two only from macOS 15 on.
        guard #available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *) else { return }
        let unit = RuntimeBuiltFunctionTypeSample.unit
        let int = ThunkTypeExpression.namedByMetadataSymbol(symbolName: "_$sSiN")

        // `@isolated(any) () -> ()`
        let isolatedAny = try #require(ThunkFunctionTypeDecoding.functionType(flags: 0x8400_0000, extendedFlags: 0x2, parameters: [], result: unit))
        let isolatedAnyNode = try #require(ThunkTypeNodeBuilder.functionTypeNode(for: isolatedAny, typeNode: { Self.typeNode(for: $0) }))
        let isolatedAnyDemangled = try Self.demangledNode(of: (@isolated(any) () -> Void).self)
        #expect(isolatedAnyNode == isolatedAnyDemangled)

        // `() throws(CancellationError) -> Int`, the error type named
        // through a table.
        let failureExpression = ThunkTypeExpression.constantMetadata(address: 0x20)
        let failureNode = try Self.demangledNode(of: CancellationError.self)
        let typedThrows = try #require(ThunkFunctionTypeDecoding.functionType(flags: 0x8500_0000, extendedFlags: 0x1, parameters: [], result: int, thrownError: failureExpression))
        let typedThrowsNode = try #require(ThunkTypeNodeBuilder.functionTypeNode(for: typedThrows, typeNode: { Self.typeNode(for: $0, table: [failureExpression: failureNode]) }))
        let typedThrowsDemangled = try Self.demangledNode(of: (() throws(CancellationError) -> Int).self)
        #expect(typedThrowsNode == typedThrowsDemangled)
        #expect(await typedThrowsNode.print(using: .default) == "() throws(Swift.CancellationError) -> Swift.Int")
    }

    // MARK: - Associated types

    /// The initializer symbol of a stored property typed `Owner.Inner.Leaf?`,
    /// as the Swift 6.4 compiler (Xcode 27.2) mangles it for
    ///
    ///     public protocol OuterProtocol { associatedtype Inner: InnerProtocol }
    ///     public protocol InnerProtocol { associatedtype Leaf }
    ///     public struct NestedHolder<Owner: OuterProtocol> {
    ///         public var leaf: Owner.Inner.Leaf? = nil
    ///     }
    ///
    /// in a module `RuntimeBuiltProbe`; the two associated type
    /// descriptors are that compiler's symbols for `Inner` and `Leaf`.
    private static let nestedLeafInitializerSymbol = "$s17RuntimeBuiltProbe12NestedHolderV4leaf5Inner_4LeafQZSgvpfi"
    private static let outerInnerDescriptorSymbol = "_$s5Inner17RuntimeBuiltProbe13OuterProtocolPTl"
    private static let innerLeafDescriptorSymbol = "_$s4Leaf17RuntimeBuiltProbe13InnerProtocolPTl"

    /// The first `dependentMemberType` — the outermost — in `symbolNode`,
    /// in a `.type` envelope.
    private static func dependentMemberTypeNode(in symbolNode: Node) throws -> Node {
        let memberNode = try #require(symbolNode.first(of: Node.Kind.dependentMemberType), "no associated type in \(symbolNode)")
        return Node.createTransient(kind: .type, children: [memberNode])
    }

    /// The probe's `SequenceHolder<Sequence: AsyncSequence>.handler` holds a
    /// `(Sequence.Element) -> Void`; its initializer symbol carries the
    /// compiler's own mangling of `Sequence.Element`.
    private static func probeSequenceElementNode() async throws -> Node {
        let machOFile = try RuntimeBuiltProbe.machOFile(.unstripped)
        for symbolName in machOFile.symbols.map(\.name) where symbolName.contains("14SequenceHolderC") && symbolName.hasSuffix("vpfi") {
            let initializerNode = try await demangleAsNode(String(symbolName.dropFirst()))
            guard let variableNode = initializerNode.first(of: Node.Kind.variable), variableNode[safeChild: 1]?.text == "handler" else { continue }
            return try dependentMemberTypeNode(in: variableNode)
        }
        throw MissingSample(description: "no SequenceHolder.handler initializer in the probe")
    }

    /// The member `swift_getAssociatedTypeWitness` yields is the node the
    /// demangler reads from the compiler's mangling of the same member — the
    /// same tree, not only the same text: `A.Element` from the probe, and
    /// a member of a member from a real mangling. The compiler leaves the
    /// protocol out of the reference when the base conforms to one protocol
    /// declaring the name, and so does the node.
    @Test func associatedTypeNodeMatchesTheDemangledMangling() async throws {
        let element = ThunkTypeExpression.associatedType(of: .argument(index: 0), descriptor: .boundSymbol(name: "_$s7ElementSciTl"))
        let elementNode = try #require(Self.typeNode(for: element))
        let elementDemangled = try await Self.probeSequenceElementNode()
        #expect(await elementDemangled.print(using: .default) == "A.Element", "the mangling is the sample's type")
        #expect(await elementNode.print(using: .default) == "A.Element")
        #expect(elementNode == elementDemangled, "\(elementNode)\nis not\n\(elementDemangled)")

        // A descriptor in the image, named by its symbol without the
        // underscore a bind spells: the same member.
        let inImage = ThunkTypeExpression.associatedType(of: .argument(index: 0), descriptor: .address(0x1000, symbolName: "$s7ElementSciTl"))
        #expect(Self.typeNode(for: inImage) == elementDemangled)

        let leaf = ThunkTypeExpression.associatedType(
            of: .associatedType(of: .argument(index: 0), descriptor: .boundSymbol(name: Self.outerInnerDescriptorSymbol)),
            descriptor: .boundSymbol(name: Self.innerLeafDescriptorSymbol)
        )
        let leafNode = try #require(Self.typeNode(for: leaf))
        let leafDemangled = try Self.dependentMemberTypeNode(in: try await demangleAsNode(Self.nestedLeafInitializerSymbol))
        #expect(await leafDemangled.print(using: .default) == "A.Inner.Leaf", "the mangling is the sample's type")
        #expect(await leafNode.print(using: .default) == "A.Inner.Leaf")
        #expect(leafNode == leafDemangled, "\(leafNode)\nis not\n\(leafDemangled)")
    }

    /// A descriptor symbol that is no associated type descriptor, or a base
    /// nobody can name, names no member.
    @Test func associatedTypeNodeOfAnUnreadablePartIsNil() {
        for descriptorName in ["_$sSciTL", "_$sSiN", "_$s7ElementSciTlXX", "_OBJC_CLASS_$_NSObject", ""] {
            let expression = ThunkTypeExpression.associatedType(of: .argument(index: 0), descriptor: .boundSymbol(name: descriptorName))
            #expect(Self.typeNode(for: expression) == nil, "\(descriptorName)")
        }
        let unnameableBase = ThunkTypeExpression.associatedType(of: .constantMetadata(address: 0x10), descriptor: .boundSymbol(name: "_$s7ElementSciTl"))
        #expect(Self.typeNode(for: unnameableBase) == nil)
    }

    // MARK: - Tuple types

    /// Each sample's elements and labels build the node the demangler reads
    /// from the tuple's real mangling — the same tree, not only the same
    /// text.
    @Test(arguments: RuntimeBuiltTupleTypeSample.allCases)
    func tupleNodeMatchesTheDemangledMangling(sample: RuntimeBuiltTupleTypeSample) async throws {
        let built = try #require(Self.typeNode(for: .tuple(sample.elements)))
        let demangled = try await sample.demangledNode()
        #expect(await demangled.print(using: .default) == sample.rawValue, "the mangling is the sample's type")
        #expect(await built.print(using: .default) == sample.rawValue)
        #expect(built == demangled, "\(built)\nis not\n\(demangled)")
    }

    /// An element nobody can name names no tuple.
    @Test func tupleNodeOfAnUnnameableElementIsNil() {
        let tuple = ThunkTypeExpression.tuple([.init(type: RuntimeBuiltTupleTypeSample.int), .init(type: .constantMetadata(address: 0x10))])
        #expect(Self.typeNode(for: tuple) == nil)
    }

    // MARK: - Objective-C classes

    /// The class `swift_getObjCClassMetadata` wraps is named by its runtime
    /// name: a Swift class's `_TtC…` mangling through
    /// `NodeTypeNaming.swiftClassNode(fromRuntimeName:)` — the probe's own
    /// `ClosureHolder`, and a class nested in another — and a Swift class
    /// renamed with `@objc(Name)` through the descriptor the image pairs
    /// with that name — the probe's `RenamedProbeObject`, known to the
    /// Objective-C runtime as `RenamedProbeClass` — never as a `__C` class
    /// of that spelling; any other name is the `__C` class the compiler
    /// mangles an imported class as. Each node is the tree the class's
    /// metadata symbol demangles to.
    @Test func swiftClassRuntimeNameGoesThroughSwiftClassNode() async throws {
        let machOFile = try RuntimeBuiltProbe.machOFile(.unstripped)
        // The renamed class's metadata symbol, as the compiler spelled it.
        let renamedMetadataSymbol = try #require(
            machOFile.symbols.first { $0.name.hasPrefix("_$s17RuntimeBuiltProbe") && $0.name.contains("Renamed") && $0.name.hasSuffix("CN") },
            "the probe has no metadata symbol for RenamedProbeObject"
        ).name.dropFirst()
        let expectations: [(runtimeName: String, metadataSymbol: String, printed: String)] = [
            ("_TtC17RuntimeBuiltProbe13ClosureHolder", "$s17RuntimeBuiltProbe13ClosureHolderCN", "RuntimeBuiltProbe.ClosureHolder"),
            ("_TtCC4Main5Outer5Inner", "$s4Main5OuterC5InnerCN", "Main.Outer.Inner"),
            ("RenamedProbeClass", String(renamedMetadataSymbol), "RuntimeBuiltProbe.RenamedProbeObject"),
            ("NSObject", "$sSo8NSObjectCN", "__C.NSObject"),
            ("OS_dispatch_queue", "$sSo17OS_dispatch_queueCN", "__C.OS_dispatch_queue"),
        ]
        for expectation in expectations {
            let built = try #require(ThunkTypeNodeBuilder.objCClassTypeNode(forRuntimeName: expectation.runtimeName, in: machOFile), "\(expectation.runtimeName)")
            let demangled = try #require(ThunkTypeNodeBuilder.typeNode(forMetadataSymbolNamed: expectation.metadataSymbol), "\(expectation.metadataSymbol)")
            #expect(await demangled.print(using: .default) == expectation.printed, "the mangling is the sample's type")
            #expect(await built.print(using: .default) == expectation.printed)
            #expect(built == demangled, "\(built)\nis not\n\(demangled)")
        }
        #expect(ThunkTypeNodeBuilder.objCClassTypeNode(forRuntimeName: "", in: machOFile) == nil)
    }
}
