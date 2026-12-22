import Foundation
import SwiftSyntax
import SwiftParser

/// The public members of the ABI models the walk reads, found by reading the
/// walker's source rather than by running it.
///
/// A member counts as covered for type `T` when a function named `describe…`
/// whose first parameter is of type `T` (`some T`, `any T` and `T?` too)
/// reads it inside its body:
///
/// - `value.member` / `value.member(…)` on that parameter — the parameter
///   itself, never an alias of it — or a chain starting there
///   (`value.layout.numFields` covers `layout`);
/// - `T.member` — a static member;
/// - `T(label:…)` / `T.init(label:…)` — an initializer, keyed as the models
///   scanner keys it (`init(label:)`, `_` for an unlabeled argument);
/// - `value[label: …]` — a subscript.
///
/// Keys follow `PublicMemberScanner`: a function or property by its base
/// name, so the overloads of one member are one key.
package struct WalkerCoverageScanner {
    package let walkerSourceRoot: URL

    package init(walkerSourceRoot: URL) {
        self.walkerSourceRoot = walkerSourceRoot
    }

    package func coveredKeys() throws -> Set<MethodKey> {
        var covered: Set<MethodKey> = []
        for fileURL in try CoverageSourceFiles.swiftFiles(under: walkerSourceRoot) {
            let tree = Parser.parse(source: try String(contentsOf: fileURL, encoding: .utf8))
            let visitor = DescriberVisitor(viewMode: .sourceAccurate)
            visitor.walk(tree)
            covered.formUnion(visitor.covered)
        }
        return covered
    }
}

/// A hand-written suite that tests some members of one ABI model type the
/// walk cannot reach — runtime-only metadata, a fixture the suite compiles
/// itself. The coverage check counts the members it names, after checking
/// the suite's source reads each of them.
///
/// Spell both as literals; the scanner reads them from source:
///
///     static let testedTypeName = "TupleTypeMetadata"
///     static let coveredMemberNames: Set<String> = ["layout", "offset", "elements"]
package protocol HandWrittenCoverage {
    static var testedTypeName: String { get }
    static var coveredMemberNames: Set<String> { get }
}

/// Reads the `HandWrittenCoverage` declarations of the test sources.
package struct HandWrittenCoverageScanner {
    package struct Declaration: Equatable {
        package let suiteName: String
        package let testedTypeName: String
        package let coveredMemberNames: Set<String>
        /// Declared members the suite's body never reads as `.member`.
        package let unreadMemberNames: Set<String>
    }

    package let testSourceRoot: URL

    package init(testSourceRoot: URL) {
        self.testSourceRoot = testSourceRoot
    }

    package func declarations() throws -> [Declaration] {
        var declarations: [Declaration] = []
        for fileURL in try CoverageSourceFiles.swiftFiles(under: testSourceRoot) {
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            guard source.contains("HandWrittenCoverage") else { continue }
            let visitor = HandWrittenCoverageVisitor(viewMode: .sourceAccurate)
            visitor.walk(Parser.parse(source: source))
            declarations.append(contentsOf: visitor.declarations)
        }
        return declarations
    }
}

enum CoverageSourceFiles {
    static func swiftFiles(under root: URL) throws -> [URL] {
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        var files: [URL] = []
        while let url = enumerator?.nextObject() as? URL {
            if url.pathExtension == "swift" { files.append(url) }
        }
        return files.sorted { $0.path < $1.path }
    }

    static func stripBackticks(_ identifier: String) -> String {
        var stripped = identifier
        if stripped.hasPrefix("`") { stripped.removeFirst() }
        if stripped.hasSuffix("`") { stripped.removeLast() }
        return stripped
    }

    static func labelSignature(_ arguments: LabeledExprListSyntax) -> String {
        arguments.map { $0.label.map { stripBackticks($0.text) } ?? "_" }.joined(separator: ":")
    }
}

private final class DescriberVisitor: SyntaxVisitor {
    private(set) var covered: Set<MethodKey> = []

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        guard node.name.text.hasPrefix("describe"),
              let parameter = node.signature.parameterClause.parameters.first,
              let body = node.body
        else { return .visitChildren }
        let typeName = Self.describedTypeName(parameter.type)
        let parameterName = CoverageSourceFiles.stripBackticks((parameter.secondName ?? parameter.firstName).text)
        let bodyVisitor = DescriberBodyVisitor(typeName: typeName, parameterName: parameterName)
        bodyVisitor.walk(body)
        covered.formUnion(bodyVisitor.covered)
        return .skipChildren
    }

    /// `some T`, `any T`, `T?`, `T<…>` and `(T)` all name `T`.
    private static func describedTypeName(_ type: TypeSyntax) -> String {
        if let some = type.as(SomeOrAnyTypeSyntax.self) { return describedTypeName(some.constraint) }
        if let optional = type.as(OptionalTypeSyntax.self) { return describedTypeName(optional.wrappedType) }
        if let identifier = type.as(IdentifierTypeSyntax.self) { return CoverageSourceFiles.stripBackticks(identifier.name.text) }
        if let member = type.as(MemberTypeSyntax.self) { return CoverageSourceFiles.stripBackticks(member.name.text) }
        if let tuple = type.as(TupleTypeSyntax.self), tuple.elements.count == 1, let element = tuple.elements.first {
            return describedTypeName(element.type)
        }
        return type.trimmedDescription
    }
}

private final class DescriberBodyVisitor: SyntaxVisitor {
    private let typeName: String
    private let parameterName: String
    private(set) var covered: Set<MethodKey> = []

    init(typeName: String, parameterName: String) {
        self.typeName = typeName
        self.parameterName = parameterName
        super.init(viewMode: .sourceAccurate)
    }

    private func cover(_ memberName: String) {
        covered.insert(MethodKey(typeName: typeName, memberName: memberName))
    }

    override func visit(_ node: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
        if let base = node.base?.as(DeclReferenceExprSyntax.self) {
            let baseName = CoverageSourceFiles.stripBackticks(base.baseName.text)
            let memberName = CoverageSourceFiles.stripBackticks(node.declName.baseName.text)
            if baseName == parameterName || baseName == typeName, memberName != "init" {
                cover(memberName)
            }
        }
        return .visitChildren
    }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        let signature = CoverageSourceFiles.labelSignature(node.arguments)
        let initializerName = signature.isEmpty ? "init" : "init(\(signature):)"
        if let reference = node.calledExpression.as(DeclReferenceExprSyntax.self),
           CoverageSourceFiles.stripBackticks(reference.baseName.text) == typeName {
            cover(initializerName)
        }
        if let member = node.calledExpression.as(MemberAccessExprSyntax.self),
           member.declName.baseName.text == "init",
           let base = member.base?.as(DeclReferenceExprSyntax.self),
           CoverageSourceFiles.stripBackticks(base.baseName.text) == typeName {
            cover(initializerName)
        }
        return .visitChildren
    }

    override func visit(_ node: SubscriptCallExprSyntax) -> SyntaxVisitorContinueKind {
        if let base = node.calledExpression.as(DeclReferenceExprSyntax.self),
           CoverageSourceFiles.stripBackticks(base.baseName.text) == parameterName {
            let signature = CoverageSourceFiles.labelSignature(node.arguments)
            cover(signature.isEmpty ? "subscript" : "subscript(\(signature):)")
        }
        return .visitChildren
    }
}

private final class HandWrittenCoverageVisitor: SyntaxVisitor {
    private(set) var declarations: [HandWrittenCoverageScanner.Declaration] = []

    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        record(name: node.name.text, inheritance: node.inheritanceClause, members: node.memberBlock)
        return .visitChildren
    }

    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        record(name: node.name.text, inheritance: node.inheritanceClause, members: node.memberBlock)
        return .visitChildren
    }

    private func record(name: String, inheritance: InheritanceClauseSyntax?, members: MemberBlockSyntax) {
        guard let inheritance,
              inheritance.inheritedTypes.contains(where: { $0.type.trimmedDescription == "HandWrittenCoverage" })
        else { return }
        var testedTypeName: String?
        var coveredMemberNames: Set<String> = []
        var accessedNames: Set<String> = []
        for member in members.members {
            if let variable = member.decl.as(VariableDeclSyntax.self),
               let binding = variable.bindings.first,
               let identifier = binding.pattern.as(IdentifierPatternSyntax.self) {
                switch identifier.identifier.text {
                case "testedTypeName":
                    testedTypeName = Self.stringLiterals(in: binding).first
                    continue
                case "coveredMemberNames":
                    coveredMemberNames = Set(Self.stringLiterals(in: binding))
                    continue
                default:
                    break
                }
            }
            let accessVisitor = MemberNameVisitor(viewMode: .sourceAccurate)
            accessVisitor.walk(member)
            accessedNames.formUnion(accessVisitor.names)
        }
        guard let testedTypeName else { return }
        let unread = coveredMemberNames.filter { memberName in
            let baseName = String(memberName.prefix { $0 != "(" })
            if baseName == "init" || baseName == "subscript" { return false }
            return !accessedNames.contains(baseName)
        }
        declarations.append(.init(
            suiteName: name,
            testedTypeName: testedTypeName,
            coveredMemberNames: coveredMemberNames,
            unreadMemberNames: unread
        ))
    }

    private static func stringLiterals(in binding: PatternBindingSyntax) -> [String] {
        let visitor = StringLiteralVisitor(viewMode: .sourceAccurate)
        visitor.walk(binding)
        return visitor.literals
    }
}

private final class MemberNameVisitor: SyntaxVisitor {
    private(set) var names: Set<String> = []

    override func visit(_ node: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
        names.insert(CoverageSourceFiles.stripBackticks(node.declName.baseName.text))
        return .visitChildren
    }
}

private final class StringLiteralVisitor: SyntaxVisitor {
    private(set) var literals: [String] = []

    override func visit(_ node: StringLiteralExprSyntax) -> SyntaxVisitorContinueKind {
        literals.append(node.segments.compactMap { $0.as(StringSegmentSyntax.self)?.content.text }.joined())
        return .skipChildren
    }
}
