import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
import Semantic
import SwiftDeclaration
import SwiftDeclarationRendering
@_spi(Support) import SwiftIndexing
@_spi(Support) import SwiftPrinting
@_spi(Support) import SwiftInterface
@testable import SwiftSectionTestingSupport

/// Recovered access levels in the interface (evolution proposal
/// `access-level-recovery`). What each level is, `AccessLevelRecoveryTests`
/// checks; these check where it is written.
@Suite(.serialized, ExclusiveImageAccess(AccessLevelFixture.moduleName))
struct AccessLevelInterfaceTests {
    private static func interface(
        of machO: MachOFile,
        printsAccessLevels: Bool = true,
        marksOptionalContent: Bool = false,
        header: InterfaceHeaderInfo? = nil
    ) async throws -> SemanticString {
        var printConfiguration = SwiftDeclarationPrintConfiguration()
        printConfiguration.printAccessLevel = printsAccessLevels
        printConfiguration.marksOptionalContent = marksOptionalContent
        let builder = try SwiftInterfaceBuilder(
            configuration: .init(printConfiguration: printConfiguration, interfaceHeaderInfo: header),
            eventHandlers: [],
            in: machO
        )
        try await builder.prepare()
        return try await builder.printRoot()
    }

    /// The lines of the block that `header` opens, trimmed.
    private static func block(openedBy header: String, in interface: String) throws -> [String] {
        let lines = interface.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let start = try #require(lines.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix(header) }, "no line starts with \(header)")
        let indentation = lines[start].prefix { $0 == " " }
        let end = lines[start...].firstIndex { $0 == indentation + "}" } ?? lines.endIndex
        return lines[start ..< end].map { $0.trimmingCharacters(in: .whitespaces) }
    }

    @Test func aDeclarationIsWrittenAfterItsLevel() async throws {
        let interface = try await Self.interface(of: AccessLevelFixture.machOFile(.resilient)).string
        let lines = Set(interface.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
        for line in [
            "public struct PublicStruct {",
            "internal struct InternalStruct {",
            "fileprivate struct PrivateStruct {",
            "public protocol PublicProtocol {",
            "internal protocol InternalProtocol {",
            "fileprivate protocol PrivateProtocol {",
            "public var publicStored: Swift.Int",
            "internal var internalStored: Swift.Int",
            "fileprivate var privateStored: Swift.Int",
            "public let publicConstant: Swift.Int",
            "public func publicFunction() -> ()",
            "internal func internalFunction() -> ()",
            "fileprivate func privateFunction() -> ()",
        ] {
            #expect(lines.contains(line) || lines.contains(line.replacingOccurrences(of: " -> ()", with: "")), "missing: \(line)")
        }
    }

    @Test func theLevelStandsBeforeEveryOtherModifier() async throws {
        let interface = try await Self.interface(of: AccessLevelFixture.machOFile(.resilient)).string
        let finalClass = try Self.block(openedBy: "public class PublicFinalClass", in: interface)
        #expect(finalClass.contains { $0.hasPrefix("public static func publicStaticMethod()") })
        #expect(finalClass.contains { $0.hasPrefix("internal static func internalStaticMethod()") })
        let openClass = try Self.block(openedBy: "public class OpenClass", in: interface)
        #expect(openClass.contains { $0.hasPrefix("public func publicMethod()") })
        // A level never follows another modifier.
        for level in ["public", "internal", "fileprivate"] {
            #expect(!interface.contains("static \(level) "))
            #expect(!interface.contains("final \(level) "))
            #expect(!interface.contains("override \(level) "))
        }
    }

    @Test func aNonpublicDeclarationIsCommentedInsteadOfSpelled() async throws {
        let interface = try await Self.interface(of: AccessLevelFixture.machOFile(.optimized)).string
        let publicStruct = try Self.block(openedBy: "public struct PublicStruct", in: interface)
        let index = try #require(publicStruct.firstIndex(of: "var internalStored: Swift.Int"))
        #expect(publicStruct[index - 1] == "// access: not public (exact level unknown)")
        let publicIndex = try #require(publicStruct.firstIndex(of: "public var publicStored: Swift.Int"))
        #expect(!publicStruct[publicIndex - 1].hasPrefix("//"))
    }

    @Test func aNarrowedSetterIsCommented() async throws {
        let interface = try await Self.interface(of: AccessLevelFixture.machOFile(.resilient)).string
        for header in ["public struct PublicStruct", "public class OpenClass", "public class PublicFinalClass"] {
            let block = try Self.block(openedBy: header, in: interface)
            for property in ["publicPrivateSetStored", "publicInternalSetStored", "publicInternalSetComputed"] {
                let index = try #require(block.firstIndex { $0.contains("var \(property): ") }, "\(header) \(property)")
                #expect(block[index - 1] == "// setter: not public", "\(header) \(property)")
            }
        }
    }

    @Test func requirementsCasesAndExtensionHeadersTakeNoKeyword() async throws {
        let interface = try await Self.interface(of: AccessLevelFixture.machOFile(.resilient)).string
        let requirements = try Self.block(openedBy: "public protocol PublicProtocol", in: interface)
        #expect(requirements.contains { $0.hasPrefix("func unjudgedRequirementMethod()") })
        #expect(requirements.contains { $0.hasPrefix("var unjudgedRequirement: ") })
        let enumeration = try Self.block(openedBy: "public enum PublicEnum", in: interface)
        #expect(enumeration.contains("case unjudgedCase"))
        for level in ["public", "internal", "fileprivate"] {
            #expect(!interface.contains("\(level) extension"))
            #expect(!interface.contains("\(level) case"))
            #expect(!interface.contains("\(level) deinit"))
        }
        // Nothing is said of a private type's members.
        let privateStruct = try Self.block(openedBy: "fileprivate struct PrivateStruct", in: interface)
        #expect(privateStruct.contains("var unjudged: Swift.Int"))
        #expect(!privateStruct.contains { $0.hasPrefix("// access") })
    }

    @Test func theOptionOffPrintsWhatTheLevelsWereAddedTo() async throws {
        for build in AccessLevelFixture.Build.allCases {
            let machO = try AccessLevelFixture.machOFile(build)
            let plain = try await Self.interface(of: machO, printsAccessLevels: false).string
            #expect(!plain.contains("// access:") && !plain.contains("// setter:"), "\(build)")
            #expect(!plain.contains("public ") && !plain.contains("internal ") && !plain.contains("fileprivate "), "\(build)")
            // Taking the levels out again gives the plain print.
            let stripped = try await Self.interface(of: machO).string
                .split(separator: "\n", omittingEmptySubsequences: false)
                .filter { line in
                    let content = line.trimmingCharacters(in: .whitespaces)
                    return !content.hasPrefix("// access:") && !content.hasPrefix("// setter:")
                }
                .joined(separator: "\n")
                .replacing(#/\b(public|internal|fileprivate) /#, with: "")
            #expect(stripped == plain, "\(build)")
        }
    }

    @Test func aMarkedPrintProjectsToBothSettings() async throws {
        let machO = try AccessLevelFixture.machOFile(.optimized)
        let separated = try await Self.interface(of: machO, printsAccessLevels: false, marksOptionalContent: true).frozen().separatingVisibilityRegions()
        for printsAccessLevels in [false, true] {
            var configuration = SwiftDeclarationPrintConfiguration()
            configuration.printAccessLevel = printsAccessLevels
            let expected = try await Self.interface(of: machO, printsAccessLevels: printsAccessLevels).frozen()
            let projected = separated.regions.projection(of: separated.text) {
                configuration.isVisibilityOptionEnabled($0, resolvesOpaqueTypes: false)
            }.text
            #expect(projected == expected, "printAccessLevel \(printsAccessLevels)")
        }
    }

    /// A category prints the Swift members that answer to its methods on a
    /// path of its own.
    @Test func aCategoryKeepsTheCommentsOfItsSwiftMembers() async throws {
        var printConfiguration = SwiftDeclarationPrintConfiguration()
        printConfiguration.printAccessLevel = true
        let builder = try SwiftInterfaceBuilder(configuration: .init(printConfiguration: printConfiguration), eventHandlers: [], in: AccessLevelFixture.machOFile(.resilient))
        try await builder.prepare()
        let uniqueName = try #require(builder.indexer.objcImportedCategoryUniqueNames.first { $0.hasPrefix("NSProcessInfo(") })
        let definition = try #require(builder.indexer.objcImportedCategoryDefinition(uniqueName: uniqueName))
        let lines = try await builder.printer.printObjCImportedCategoryDefinition(definition).string.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let index = try #require(lines.firstIndex { $0.contains("var publicPrivateSetComputed: ") }, "\(lines.joined(separator: "\n"))")
        #expect(lines[index].contains("public "))
        #expect(lines[index - 1] == "// setter: not public")
    }

    @Test func theHeaderSaysWhatPublicMeans() async throws {
        let machO = try AccessLevelFixture.machOFile(.resilient)
        func header(explainsAccessLevels: Bool) -> String {
            InterfaceHeaderBlock(InterfaceHeaderInfo(machO: machO, generatorName: "swift-section", generatorVersion: "0", explainsAccessLevels: explainsAccessLevels)).buildComponents().map(\.string).joined()
        }
        #expect(header(explainsAccessLevels: true).contains("public: visible outside the module"))
        #expect(!header(explainsAccessLevels: false).contains("visible outside the module"))
        for explainsAccessLevels in [true, false] {
            #expect(!header(explainsAccessLevels: explainsAccessLevels).contains("internal vs fileprivate"))
        }
    }
}
