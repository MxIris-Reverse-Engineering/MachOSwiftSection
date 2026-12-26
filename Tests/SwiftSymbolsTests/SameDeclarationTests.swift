@_spi(Internals) @testable import SwiftSymbols
import Demangling
import Testing

/// `namesSameDeclaration(as:)` decides whether a symbol and a context
/// descriptor speak of one type (evolution proposal
/// `members-of-types-in-constrained-extensions`). The symbols here are what
/// the compiler emitted for three small libraries, the descriptor side is built
/// the way `SymbolicDemangler` reads the same type's descriptor.
@Suite
struct SameDeclarationTests {
    // MARK: - Building a name

    private static func module(_ name: String) -> Node {
        Node.create(kind: .module, text: name)
    }

    private static func declaration(_ name: String, kind: Node.Kind = .structure, in context: Node) -> Node {
        Node.create(kind: kind, children: [context, Node.create(kind: .identifier, text: name)])
    }

    /// `extension(<module>, <type>, <signature>?)`.
    private static func extended(_ type: Node, in moduleName: String, where requirements: [Node] = []) -> Node {
        let signature = requirements.isEmpty ? [] : [Node.create(kind: .dependentGenericSignature, children: requirements)]
        return Node.create(kind: .extension, children: [module(moduleName), type] + signature)
    }

    private static func parameter(_ index: UInt64) -> Node {
        Node.create(kind: .type, child: Node.create(kind: .dependentGenericParamType, children: [
            Node.create(kind: .index, contents: .index(0)),
            Node.create(kind: .index, contents: .index(index)),
        ]))
    }

    private static func conformance(ofParameter index: UInt64, to protocolName: String, in moduleName: String) -> Node {
        Node.create(kind: .dependentGenericConformanceRequirement, children: [
            parameter(index),
            Node.create(kind: .type, child: declaration(protocolName, kind: .protocol, in: module(moduleName))),
        ])
    }

    private static func equality(ofParameter index: UInt64, to type: Node) -> Node {
        Node.create(kind: .dependentGenericSameTypeRequirement, children: [parameter(index), type])
    }

    private static func bound(_ type: Node, to arguments: [Node]) -> Node {
        Node.create(kind: .boundGenericStructure, children: [
            Node.create(kind: .type, child: type),
            Node.create(kind: .typeList, children: arguments),
        ])
    }

    private static func declaringType(ofFunctionSymbol mangledName: String) async throws -> Node {
        let symbolNode = try await demangleAsNode(mangledName)
        let functionNode = try #require(symbolNode.first(of: .function), "\(mangledName) is no function")
        return try #require(functionNode.children.first)
    }

    /// Both ways round, against a node and against a reference of another store.
    private static func nameSameDeclaration(_ left: Node, _ right: Node) -> [Bool] {
        let leftReference = NodeReference(interning: left)
        let rightReference = NodeReference(interning: right)
        return [
            leftReference.namesSameDeclaration(as: right),
            leftReference.namesSameDeclaration(as: rightReference),
            rightReference.namesSameDeclaration(as: left),
            rightReference.namesSameDeclaration(as: leftReference),
        ]
    }

    // MARK: - One declaration, two spellings

    struct Spelling: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let functionSymbol: String
        let descriptorNode: Node
    }

    private static let free = declaration("Free", in: module("Causes"))
    private static let bounded = declaration("Bounded", in: module("Causes"))
    private static let tied = declaration("Tied", in: module("Inverse"))
    private static let owner = declaration("Owner", in: module("Inverse"))
    private static let outer = declaration("Outer", in: module("Nested"))
    private static let integer = Node.create(kind: .type, child: declaration("Int", in: module("Swift")))

    static let spellings = [
        Spelling(
            testDescription: "the symbol writes the whole signature, its parameter count included",
            functionSymbol: "$s6Causes4FreeVA2A6MarkerRzlE14WholeSignatureV7presentyyF",
            descriptorNode: declaration("WholeSignature", in: extended(free, in: "Causes", where: [conformance(ofParameter: 0, to: "Marker", in: "Causes")]))
        ),
        Spelling(
            testDescription: "the symbol leaves out what the type's own signature says",
            functionSymbol: "$s6Causes7BoundedVAASQRzrlE9ShortenedV7presentyyF",
            descriptorNode: declaration("Shortened", in: extended(bounded, in: "Causes", where: [
                conformance(ofParameter: 0, to: "Marker", in: "Causes"),
                conformance(ofParameter: 0, to: "Equatable", in: "Swift"),
            ]))
        ),
        Spelling(
            testDescription: "the descriptor does not record a marker protocol",
            functionSymbol: "$s6Causes4FreeVAAs8SendableRzlE14MarkerProtocolV7presentyyF",
            descriptorNode: declaration("MarkerProtocol", in: extended(free, in: "Causes"))
        ),
        Spelling(
            testDescription: "the descriptor binds the arguments of the type around the extended one",
            functionSymbol: "$s6Nested5OuterV6MiddleVAASiRszlE7InBoundV7presentyyF",
            descriptorNode: declaration("InBound", in: extended(declaration("Middle", in: bound(outer, to: [integer])), in: "Nested", where: [equality(ofParameter: 0, to: integer)]))
        ),
        Spelling(
            testDescription: "the constraints are on associated types",
            functionSymbol: "$s7Inverse4TiedVA2A7HoldingR_SH4ItemRp_Si4Rest_AERT_rlE4DeepV7presentyyF",
            descriptorNode: declaration("Deep", in: extended(tied, in: "Inverse", where: [conformance(ofParameter: 1, to: "Holding", in: "Inverse")]))
        ),
        Spelling(
            testDescription: "the symbol has an extension, the descriptor the type itself",
            functionSymbol: "$s7Inverse5OwnerVAARi_zrlE11InExtensionV7presentyyF",
            descriptorNode: declaration("InExtension", in: owner)
        ),
        Spelling(
            testDescription: "the descriptor has an extension, the symbol the type itself",
            functionSymbol: "$s7Inverse5OwnerV19InCopyableExtensionV7presentyyF",
            descriptorNode: declaration("InCopyableExtension", in: extended(owner, in: "Inverse", where: [conformance(ofParameter: 0, to: "Copyable", in: "Swift")]))
        ),
    ]

    @Test(arguments: spellings)
    func theTwoSpellingsNameOneDeclaration(spelling: Spelling) async throws {
        let symbolNode = try await Self.declaringType(ofFunctionSymbol: spelling.functionSymbol)
        // The premise: compared as they stand, the two are different types.
        #expect(!NodeReference(interning: symbolNode).structurallyEquals(spelling.descriptorNode))
        #expect(Self.nameSameDeclaration(symbolNode, spelling.descriptorNode) == [true, true, true, true])
    }

    /// `Array` is another module's, `Cursor` this module's, declared in an
    /// extension of it: an extension of `Cursor` in the same module adds
    /// nothing to its name.
    @Test func anExtensionByTheModuleDeclaringTheExtendedTypeIsTheTypeItself() {
        let array = Self.declaration("Array", in: Self.module("Swift"))
        let cursor = Self.declaration("Cursor", in: Self.extended(array, in: "Client"))
        let constrained = Self.extended(cursor, in: "Client", where: [Self.conformance(ofParameter: 0, to: "Hashable", in: "Swift")])
        #expect(Self.nameSameDeclaration(Self.declaration("Mark", in: cursor), Self.declaration("Mark", in: constrained)) == [true, true, true, true])
    }

    // MARK: - Types with arguments

    /// A field record's type and an accessor's, compared with what the type
    /// is made of: a container alone says nothing about its element.
    @Test func typesOfTheSameArgumentsAreOne() async throws {
        let symbolNode = try await Self.declaringType(ofFunctionSymbol: "$s6Causes4FreeVA2A6MarkerRzlE14WholeSignatureV7presentyyF")
        let descriptorNode = Self.declaration("WholeSignature", in: Self.extended(Self.free, in: "Causes", where: [Self.conformance(ofParameter: 0, to: "Marker", in: "Causes")]))
        let array = Self.declaration("Array", in: Self.module("Swift"))
        let string = Node.create(kind: .type, child: Self.declaration("String", in: Self.module("Swift")))
        func isSameType(_ left: Node, _ right: Node) -> [Bool] {
            [
                NodeReference(interning: left).namesSameType(as: NodeReference(interning: right)),
                NodeReference(interning: right).namesSameType(as: NodeReference(interning: left)),
            ]
        }
        func arrayOf(_ element: Node) -> Node {
            Self.bound(array, to: [Node.create(kind: .type, child: element)])
        }
        func pair(_ first: Node, _ second: Node) -> Node {
            Node.create(kind: .tuple, children: [first, second].map { Node.create(kind: .tupleElement, child: Node.create(kind: .type, child: $0)) })
        }
        #expect(isSameType(symbolNode, descriptorNode) == [true, true])
        #expect(isSameType(arrayOf(symbolNode), arrayOf(descriptorNode)) == [true, true])
        #expect(isSameType(arrayOf(arrayOf(symbolNode)), arrayOf(arrayOf(descriptorNode))) == [true, true])
        #expect(isSameType(pair(symbolNode, string), pair(descriptorNode, string)) == [true, true])
        #expect(isSameType(arrayOf(symbolNode), Self.bound(array, to: [string])) == [false, false])
        #expect(isSameType(arrayOf(symbolNode), descriptorNode) == [false, false])
        #expect(isSameType(pair(symbolNode, string), pair(string, descriptorNode)) == [false, false])
        #expect(isSameType(Self.bound(array, to: [string]), Self.bound(array, to: [Self.integer])) == [false, false])
    }

    // MARK: - Different declarations

    /// Two modules may each declare `Cursor` in an extension of `Array`, and
    /// `Array` may declare one itself.
    @Test func theExtendingModuleTellsTypesApart() {
        let array = Self.declaration("Array", in: Self.module("Swift"))
        let first = Self.declaration("Cursor", in: Self.extended(array, in: "First"))
        let second = Self.declaration("Cursor", in: Self.extended(array, in: "Second"))
        let own = Self.declaration("Cursor", in: array)
        #expect(Self.nameSameDeclaration(first, second) == [false, false, false, false])
        #expect(Self.nameSameDeclaration(first, own) == [false, false, false, false])
    }

    @Test func thePrivateDiscriminatorTellsTypesApart() {
        func helper(inFileWithDiscriminator discriminator: String) -> Node {
            Node.create(kind: .structure, children: [
                Self.extended(Self.free, in: "Causes", where: [Self.conformance(ofParameter: 0, to: "Marker", in: "Causes")]),
                Node.create(kind: .privateDeclName, children: [
                    Node.create(kind: .identifier, text: discriminator),
                    Node.create(kind: .identifier, text: "Helper"),
                ]),
            ])
        }
        let first = helper(inFileWithDiscriminator: "_06A6507743DD19F65029D173FCD9AE58")
        let second = helper(inFileWithDiscriminator: "_33E8C2D1B2D64E5E9D2A1F1E8A6E5B10")
        #expect(Self.nameSameDeclaration(first, second) == [false, false, false, false])
        #expect(Self.nameSameDeclaration(first, helper(inFileWithDiscriminator: "_06A6507743DD19F65029D173FCD9AE58")) == [true, true, true, true])
    }

    @Test func theNameTheKindAndTheEnclosingTypeTellTypesApart() {
        let inner = Self.declaration("Inner", in: Self.free)
        #expect(Self.nameSameDeclaration(inner, Self.declaration("Outer", in: Self.free)) == [false, false, false, false])
        #expect(Self.nameSameDeclaration(inner, Self.declaration("Inner", kind: .enum, in: Self.free)) == [false, false, false, false])
        #expect(Self.nameSameDeclaration(inner, Self.declaration("Inner", in: Self.bounded)) == [false, false, false, false])
        #expect(Self.nameSameDeclaration(inner, Self.free) == [false, false, false, false])
    }

    /// Two methods of one type may each declare a local `Visitor`.
    @Test func theDeclaringFunctionTellsLocalTypesApart() async throws {
        let present = try #require(try await demangleAsNode("$s6Causes4FreeV7presentyyF").first(of: .function))
        let dismiss = try #require(try await demangleAsNode("$s6Causes4FreeV7dismissyyF").first(of: .function))
        let visitor = Self.declaration("Visitor", in: present)
        #expect(Self.nameSameDeclaration(visitor, Self.declaration("Visitor", in: dismiss)) == [false, false, false, false])
        #expect(Self.nameSameDeclaration(visitor, Self.declaration("Visitor", in: present)) == [true, true, true, true])
    }
}
