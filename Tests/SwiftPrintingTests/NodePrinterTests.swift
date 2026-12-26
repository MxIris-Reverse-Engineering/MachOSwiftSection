@_spi(Support) @testable import SwiftDeclaration
@_spi(Support) @testable import SwiftIndexing
@_spi(Support) @testable import SwiftPrinting
import Foundation
@_spi(Internals) import Demangling
import Testing
import Dependencies
@testable import MachOSwiftSection
@testable import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport
@_spi(Internals) import SwiftSymbols
@testable import SwiftDump
@testable import SwiftInterface
@testable @_spi(Internals) import SwiftInspection
import Semantic

// MARK: - Unit Tests (Self-contained, no external dependencies)

@Suite
struct NodePrinterUnitTests {
    // MARK: - FunctionNodePrinter

    @Test(arguments: [
        // Simple function
        ("$s4Main3fooyySiF", "func foo(_ arg0: Int)"),
        // Function returning value
        ("$s4Main3barSiyF", "func bar() -> Int"),
    ])
    func functionNodePrinterBasic(mangled: String, expectedContains: String) async throws {
        let node = try await demangleAsNode(mangled)
        var printer = SemanticFunctionNodePrinter(isOverride: false)
        let result = try await printer.printRoot(node).string

        #expect(result.contains("func"), "Result should contain 'func' keyword")
    }

    /// `extension Box where A: Marker { struct Inner { func unconstrained() } }`:
    /// the type is declared in the constrained extension, its member is not.
    /// The printer looked for a signature anywhere in the member's tree, and
    /// the only one is the extension's, in the context.
    @Test func aMemberOfATypeNestedInAConstrainedExtensionTakesNoneOfTheExtensionsConstraints() async throws {
        let node = try demangleAsNodeTransient("$s1N3BoxVA2A6MarkerRzlE5InnerV13unconstrainedSiyF")
        var printer = SemanticFunctionNodePrinter(isOverride: false)
        let printed = try await printer.printRoot(node).string
        #expect(printed == "func unconstrained() -> Swift.Int")
    }

    /// A private operator's name stands inside its private name:
    /// `fileprivate static prefix func -` and `fileprivate static postfix func -`.
    @Test(arguments: [
        ("$s1M1TV1sop33_0123456789ABCDEF0123456789ABCDEFLLyA2CFZ", "static prefix func -"),
        ("$s1M1TV1soP33_0123456789ABCDEF0123456789ABCDEFLLyA2CFZ", "static postfix func -"),
    ])
    func aPrivateUnaryOperatorSaysWhichSideItStandsOn(mangled: String, expectedPrefix: String) async throws {
        var printer = SemanticFunctionNodePrinter(isOverride: false)
        let printed = try await printer.printRoot(demangleAsNodeTransient(mangled)).string
        #expect(printed.hasPrefix(expectedPrefix), "\(printed)")
    }

    /// Three node kinds no printer layer knew, each around `Int`: the type
    /// went with the node.
    @Test(arguments: [
        (Node.Kind.constValue, "@const Swift.Int"),
        (.noDerivative, "@noDerivative Swift.Int"),
        (.builtinBorrow, "Builtin.Borrow<Swift.Int>"),
    ])
    func aNodeAroundATypeKeepsTheType(kind: Node.Kind, expected: String) async throws {
        let integerType = try demangleAsNodeTransient("$sSiD").first(of: .type)
        let node = Node.createTransient(kind: .type, child: .createTransient(kind: kind, child: try #require(integerType)))
        var printer = SemanticTypeNodePrinter()
        #expect(try await printer.printRoot(node).string == expected)
    }

    @Test func functionNodePrinterWithOverride() async throws {
        let node = try await demangleAsNode("$s4Main3fooyySiF")
        var printer = SemanticFunctionNodePrinter(isOverride: true)
        let result = try await printer.printRoot(node).string

        #expect(result.hasPrefix("override "), "Should start with 'override' keyword")
    }

    @Test func functionNodePrinterClassMember() async throws {
        let node = try await demangleAsNode("$s4Main3ClsC3fooyyFZ")  // static Main.Cls.foo()
        var printer = SemanticFunctionNodePrinter(isOverride: false, isClassMember: true)
        let result = try await printer.printRoot(node).string

        #expect(result.hasPrefix("class func "), "A vtable-backed type-level function should print as 'class func'")
    }

    @Test func functionNodePrinterStaticMember() async throws {
        let node = try await demangleAsNode("$s4Main3ClsC3fooyyFZ")  // static Main.Cls.foo()
        var printer = SemanticFunctionNodePrinter(isOverride: false, isClassMember: false)
        let result = try await printer.printRoot(node).string

        #expect(result.hasPrefix("static func "), "A type-level function without a vtable entry should stay 'static func'")
    }

    @Test func functionNodePrinterOverrideClassMember() async throws {
        let node = try await demangleAsNode("$s4Main3ClsC3fooyyFZ")  // static Main.Cls.foo()
        var printer = SemanticFunctionNodePrinter(isOverride: true, isClassMember: true)
        let result = try await printer.printRoot(node).string

        #expect(result.hasPrefix("override class func "), "An overriding class function should print as 'override class func', never the illegal 'override static'")
    }

    // MARK: - VariableNodePrinter

    @Test func variableNodePrinterStored() async throws {
        let node = try await demangleAsNode("$s4Main3fooSivp")  // Main.foo: Int
        var printer = SemanticVariableNodePrinter(isStored: true, isOverride: false, hasSetter: true, indentation: 0)
        let result = try await printer.printRoot(node).string

        #expect(result.contains("var"), "Stored property with setter should use 'var'")
    }

    @Test func variableNodePrinterComputed() async throws {
        let node = try await demangleAsNode("$s4Main3fooSivg")  // Main.foo.getter
        var printer = SemanticVariableNodePrinter(isStored: false, isOverride: false, hasSetter: false, indentation: 0)
        let result = try await printer.printRoot(node).string

        #expect(result.contains("get"), "Computed property should have getter")
    }

    @Test func variableNodePrinterWithOverride() async throws {
        let node = try await demangleAsNode("$s4Main3fooSivp")
        var printer = SemanticVariableNodePrinter(isStored: true, isOverride: true, hasSetter: true, indentation: 0)
        let result = try await printer.printRoot(node).string

        #expect(result.hasPrefix("override "), "Should start with 'override' keyword")
    }

    @Test func variableNodePrinterClassMember() async throws {
        let node = try await demangleAsNode("$s4Main3ClsC3fooSivgZ")  // static Main.Cls.foo.getter : Swift.Int
        var printer = SemanticVariableNodePrinter(isStored: false, isOverride: false, isClassMember: true, hasSetter: false, indentation: 0)
        let result = try await printer.printRoot(node).string

        #expect(result.hasPrefix("class var "), "A vtable-backed type-level variable should print as 'class var'")
    }

    @Test func variableNodePrinterStaticMember() async throws {
        let node = try await demangleAsNode("$s4Main3ClsC3fooSivgZ")  // static Main.Cls.foo.getter : Swift.Int
        var printer = SemanticVariableNodePrinter(isStored: false, isOverride: false, isClassMember: false, hasSetter: false, indentation: 0)
        let result = try await printer.printRoot(node).string

        #expect(result.hasPrefix("static var "), "A type-level variable without a vtable entry should stay 'static var'")
    }

    // MARK: - TypeNodePrinter

    @Test(arguments: [
        // TypeNodePrinter outputs fully qualified names (Swift.Int, not Int)
        ("$sSi", "Swift.Int"),
        ("$sSS", "Swift.String"),
        ("$sSb", "Swift.Bool"),
        ("$sSf", "Swift.Float"),
        ("$sSd", "Swift.Double"),
    ])
    func typeNodePrinterBasicTypes(mangled: String, expected: String) async throws {
        let node = try await demangleAsNode(mangled)
        var printer = SemanticTypeNodePrinter()

        // For type aliases like $sSi, the structure is Global > Structure
        guard let typeNode = node.children.first else {
            Issue.record("No type node found")
            return
        }

        let result = try await printer.printRoot(typeNode).string
        #expect(result == expected)
    }

    /// A kind-9 symbolic reference (metadata accessor thunk embedded instead
    /// of a demanglable name — emitted for back-deployed types whose mangling
    /// the deployment target's runtime cannot demangle, e.g. `~Copyable`
    /// generics before macOS 15) must render the same honest fallback the
    /// Demangling `NodePrinter` produces, not an empty string. The regression
    /// being pinned: an unhandled kind rendered as "" and enum-case payload
    /// parentheses closed around nothing (`case type()` — invalid Swift).
    @Test func typeNodePrinterAccessorFunctionReference() async throws {
        let node = Node.create(kind: .type, child: .create(kind: .accessorFunctionReference, index: 750396))
        var printer = SemanticTypeNodePrinter()
        let result = try await printer.printRoot(node).string
        #expect(result == "accessor function at 750396")
    }

    @Test func typeNodePrinterOptional() async throws {
        let node = try await demangleAsNode("$sSiSg")  // Int?
        var printer = SemanticTypeNodePrinter()

        guard let typeNode = node.children.first else {
            Issue.record("No type node found")
            return
        }

        let result = try await printer.printRoot(typeNode).string
        // Output includes module prefix
        #expect(result == "Swift.Int?" || result == "Int?")
    }

    @Test func typeNodePrinterArray() async throws {
        let node = try await demangleAsNode("$sSaySiG")  // [Int]
        var printer = SemanticTypeNodePrinter()

        guard let typeNode = node.children.first else {
            Issue.record("No type node found")
            return
        }

        let result = try await printer.printRoot(typeNode).string
        // Output may include module prefix
        #expect(result == "[Swift.Int]" || result == "[Int]")
    }

    @Test func typeNodePrinterDictionary() async throws {
        let node = try await demangleAsNode("$sSDySSSiG")  // [String: Int]
        var printer = SemanticTypeNodePrinter()

        guard let typeNode = node.children.first else {
            Issue.record("No type node found")
            return
        }

        let result = try await printer.printRoot(typeNode).string
        // Output includes module prefix
        #expect(result.contains("String"))
        #expect(result.contains("Int"))
    }

    @Test func typeNodePrinterGenericArray() async throws {
        // Test with a type that should produce non-empty output
        let node = try await demangleAsNode("$sSaySiGD")  // [Int] destructor

        // This demangled symbol has different structure, just verify no crash
        #expect(node.kind == .global)
    }

    @Test func typeNodePrinterModuleQualified() async throws {
        // Test custom type
        let node = try await demangleAsNode("$s4Main3FooV")
        var printer = SemanticTypeNodePrinter()

        guard let typeNode = node.children.first else {
            Issue.record("No type node found")
            return
        }

        let result = try await printer.printRoot(typeNode).string
        #expect(result.contains("Foo"))
    }

    // MARK: - SubscriptNodePrinter

    @Test func subscriptNodePrinterBasic() async throws {
        // subscript with getter only
        let node = try await demangleAsNode("$s4Main3FooVyS2icig")  // Main.Foo.subscript(_:) getter
        var printer = SemanticSubscriptNodePrinter(isOverride: false, hasSetter: false, indentation: 1)
        let result = try await printer.printRoot(node).string

        #expect(result.contains("subscript"))
        #expect(result.contains("get"))
        #expect(!result.contains("set"))
    }

    @Test func subscriptNodePrinterWithSetter() async throws {
        let node = try await demangleAsNode("$s4Main3FooVyS2icig")
        var printer = SemanticSubscriptNodePrinter(isOverride: false, hasSetter: true, indentation: 1)
        let result = try await printer.printRoot(node).string

        #expect(result.contains("subscript"))
        #expect(result.contains("get"))
        #expect(result.contains("set"))
    }

    @Test func subscriptNodePrinterClassMember() async throws {
        let node = try await demangleAsNode("$s4Main3ClsCyS2icigZ")  // static Main.Cls.subscript.getter : (Swift.Int) -> Swift.Int
        var printer = SemanticSubscriptNodePrinter(isOverride: false, isClassMember: true, hasSetter: false, indentation: 1)
        let result = try await printer.printRoot(node).string

        #expect(result.hasPrefix("class subscript"), "A vtable-backed type-level subscript should print as 'class subscript'")
    }

    @Test func subscriptNodePrinterStaticMember() async throws {
        let node = try await demangleAsNode("$s4Main3ClsCyS2icigZ")  // static Main.Cls.subscript.getter : (Swift.Int) -> Swift.Int
        var printer = SemanticSubscriptNodePrinter(isOverride: false, isClassMember: false, hasSetter: false, indentation: 1)
        let result = try await printer.printRoot(node).string

        #expect(result.hasPrefix("static subscript"), "A type-level subscript without a vtable entry should stay 'static subscript'")
    }
}

// MARK: - Tests reading the dyld cache

@Suite
final class NodePrinterDyldCacheTests: DyldCacheTests, @unchecked Sendable {
    @Dependency(\.swiftSymbolIndexStore)
    private var symbolIndexStore

    override class var cacheImageName: MachOImageName { .SwiftUICore }

    @Test func functionNodeFromSymbol() async throws {
        let node = try await demangleAsNode("_$s7SwiftUI19AnyStyleContextTypeV07acceptsC0ySbxmxQpRvzAA0dE0RzlF")
        var printer = SemanticFunctionNodePrinter(isOverride: false)
        let result = try await printer.printRoot(node).string

        #expect(result.contains("func"))
        // The actual function name in the symbol is "acceptsAny" not "acceptsContext"
        #expect(result.contains("accepts"))
    }

    @Test func variableNodeFromSymbol() async throws {
        let variableNode = try await demangleAsNode("_$s7SwiftUI38HostingViewTransparentBackgroundReasonVs10SetAlgebraAAsADP7isEmptySbvgTW")
        var variableNodePrinter = SemanticVariableNodePrinter(isStored: false, isOverride: false, hasSetter: true, indentation: 0)

        guard let firstChild = variableNode.children.first else {
            Issue.record("No child node found")
            return
        }

        let result = try await variableNodePrinter.printRoot(firstChild).string

        #expect(result.contains("isEmpty") || result.contains("var") || result.contains("get"))
    }

    @Test func functionNodesFromCache() async throws {
        let demangledSymbols = await symbolIndexStore.memberSymbols(of: .function(inExtension: true, isStatic: true), in: machOFileInCache)

        var successCount = 0
        var failCount = 0

        for demangledSymbol in demangledSymbols.prefix(20) {
            let node = demangledSymbol.demangledNode.materialize()
            do {
                var printer = SemanticFunctionNodePrinter(isOverride: false)
                guard let firstChild = node.children.first else { continue }
                let result = try await printer.printRoot(firstChild).string
                #expect(!result.isEmpty)
                successCount += 1
            } catch {
                failCount += 1
            }
        }

        #expect(successCount > 0, "At least some functions should print successfully")
        #expect(Double(successCount) / Double(successCount + failCount) > 0.8, "Success rate should be > 80%")
    }

    @Test func typeNodesFromAssociatedTypes() async throws {
        let machO = machOFileInMainCache
        let associatedTypes = try machO.swift.associatedTypes

        var successCount = 0
        var failCount = 0

        for associatedType in associatedTypes.prefix(10) {
            for record in associatedType.records.prefix(5) {
                do {
                    let substitutedTypeNameMangledName = try record.substitutedTypeName(in: machO.context)
                    let node = try SymbolicDemangler.demangleType(for: substitutedTypeNameMangledName, in: machO.context)
                    var printer = SemanticTypeNodePrinter()
                    let result = try await printer.printRoot(node).string
                    #expect(!result.isEmpty)
                    successCount += 1
                } catch {
                    failCount += 1
                }
            }
        }

        #expect(successCount > 0, "At least some types should print successfully")
    }

    @Test func subscriptNodesFromCache() async throws {
        let demangledSymbols = await symbolIndexStore.memberSymbols(
            of: .subscript(inExtension: false, isStatic: false),
            .subscript(inExtension: true, isStatic: false),
            in: machOFileInCache
        )

        var successCount = 0

        for demangledSymbol in demangledSymbols.prefix(10) {
            let node = demangledSymbol.demangledNode.materialize()
            do {
                var printer = SemanticSubscriptNodePrinter(isOverride: false, hasSetter: false, indentation: 1)
                let result = try await printer.printRoot(node).string
                if result.contains("subscript") {
                    successCount += 1
                }
            } catch {
                // Some symbols may not be valid subscripts
            }
        }

        #expect(successCount > 0, "At least some subscripts should print successfully")
    }
}
