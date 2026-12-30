import Foundation
import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import OrderedCollections
import Semantic
import SwiftDeclaration
@_spi(Support) import SwiftIndexing
import SwiftInterface
import Testing

/// Swift 4.2 does not record what a method overrides, and a member without a
/// slot in the method table was taken for a `final` one.
@Suite(.enabled(if: ArchivedSystem.isArchiveAvailable, "needs the archived macOS 10.12 to 10.15 files"))
struct ArchivedSwift4_2FinalMemberTests {
    private static let foundationInstallPaths = (
        beforeSwift5: "/System/Library/PrivateFrameworks/Swift/libswiftFoundation.dylib",
        sinceSwift5: "/usr/lib/swift/libswiftFoundation.dylib"
    )

    private static func finalMemberNames(of typeDefinition: TypeDefinition) -> [String] {
        var names = typeDefinition.functions.filter(\.isFinal).map(\.name)
        names += typeDefinition.variables.filter(\.isFinal).map(\.name)
        names += typeDefinition.subscripts.filter(\.isFinal).map { _ in "subscript" }
        names += typeDefinition.fields.filter(\.isFinal).map(\.name)
        return names
    }

    @Test("No member of a class with a superclass is final in macOS 10.14.3", arguments: [
        // Has no symbols for its members, so few could be taken for final in
        // the first place.
        "/System/Library/PrivateFrameworks/CoreKnowledge.framework/Versions/A/CoreKnowledge",
        "/System/Library/PrivateFrameworks/Swift/libswiftCore.dylib",
        ArchivedSwift4_2FinalMemberTests.foundationInstallPaths.beforeSwift5,
    ])
    func membersOfSubclasses(installPath: String) async throws {
        let machOFile = try ArchivedSystem(version: "10.14.3").machOFile(installedAt: installPath).upgradingSwiftMetadata()
        let indexer = SwiftDeclarationIndexer(in: machOFile)
        try await indexer.prepare()
        var subclassCount = 0
        for typeDefinition in indexer.allTypeDefinitions.values {
            guard case .class(let descriptor) = typeDefinition.typeContextDescriptorWrapper,
                  try descriptor.hasResilientSuperclass || descriptor.superclassTypeMangledName(in: machOFile.context) != nil
            else { continue }
            subclassCount += 1
            try typeDefinition.index(in: machOFile)
            #expect(Self.finalMemberNames(of: typeDefinition) == [], "\(typeDefinition.typeName.name)")
        }
        #expect(subclassCount > 0)
    }

    private static func interface(of machOFile: MachOFile) async throws -> String {
        let builder = try SwiftInterfaceBuilder(in: machOFile)
        try await builder.prepare()
        return try await builder.printRoot().string
    }

    /// The line that declares `member` in the class `className`.
    private static func line(declaring member: String, inClass className: String, of interface: String) throws -> String {
        let lines = interface.split(separator: "\n").map(String.init)
        let header = lines.firstIndex { $0.contains("class \(className):") }
        let headerIndex = try #require(header, "no class \(className)")
        let bodyLines = lines[headerIndex...].prefix { $0 != "}" }
        return try #require(bodyLines.first { $0.contains(member) }, "no \(member) in:\n\(bodyLines.joined(separator: "\n"))")
    }

    /// The two encoders got an underscore more in Swift 5.0 and are the same
    /// otherwise. They override the property to look through their references.
    @Test("A property macOS 10.14.4 knows for an override is not final in 10.14.3", arguments: ["JSONReferencingEncoder", "PlistReferencingEncoder"])
    func overriddenProperty(encoderName: String) async throws {
        let property = "var canEncodeNewValue: Swift.Bool"
        let currentFile = try ArchivedSystem(version: "10.14.4").machOFile(installedAt: Self.foundationInstallPaths.sinceSwift5)
        let currentLine = try await Self.line(declaring: property, inClass: "__\(encoderName)", of: Self.interface(of: currentFile))
        #expect(currentLine.contains("override \(property)"), "\(currentLine)")

        let upgradedFile = try ArchivedSystem(version: "10.14.3").machOFile(installedAt: Self.foundationInstallPaths.beforeSwift5).upgradingSwiftMetadata()
        let upgradedLine = try await Self.line(declaring: property, inClass: "_\(encoderName)", of: Self.interface(of: upgradedFile))
        #expect(!upgradedLine.contains("final"), "\(upgradedLine)")
        #expect(!upgradedLine.contains("override"), "\(upgradedLine)")
    }
}
