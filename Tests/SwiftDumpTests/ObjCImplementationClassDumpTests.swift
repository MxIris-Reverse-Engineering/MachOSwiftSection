import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import SwiftDump
import SwiftInspection
import SwiftObjCInterop
import SwiftDeclarationRendering
@testable import SwiftSectionTestingSupport
import Semantic
import SwiftSectionFixtureSupport

/// The dump path's rendering of an `@objc @implementation` class (evolution
/// proposal `objc-implementation-class-recognition`): everything the binary
/// says, ObjC side first, nothing guessed.
@Suite(.serialized, ExclusiveImageAccess(ObjCImplementationFixture.moduleName))
struct ObjCImplementationClassDumpTests {
    private func dump(_ variant: ObjCImplementationFixture.Variant, configure: (inout DumperConfiguration) -> Void = { _ in }) async throws -> String {
        let machOFile = try ObjCImplementationFixture.machOFile(variant)
        var configuration = DumperConfiguration.demangleOptions(.test)
        configure(&configuration)
        let classes = ObjCImplementationClass.all(in: machOFile)
        var output = ""
        for objcImplementationClass in classes {
            output += try await objcImplementationClass.dump(using: configuration, in: machOFile).string
            output += "\n"
        }
        return output
    }

    @Test func fullFixtureDumpsBothSides() async throws {
        let output = try await dump(.full)
        #expect(output.contains("@objc @implementation extension Widget {"))
        #expect(output.contains("// ObjC class Widget: NSObject, class_ro_t flags 0x184, instanceStart 8, instanceSize 64"))
        #expect(output.contains("// Evidence: metadata accessor _$sSo6WidgetCMa, 5 field-offset globals, Swift symbols at 9 method implementations"))
        #expect(output.contains("// Implemented in Swift module \(ObjCImplementationFixture.moduleName)"))
        #expect(output.contains("/* Stored properties (ObjC ivars) */"))
        #expect(output.contains("var title: Swift.String // offset 0x8, size 16, alignment 8, encoding \"?\", "))
        // `.test` demangle options print sugared types.
        #expect(output.contains("var swiftOnlyCache: [Swift.Int] // offset 0x20, size 8, alignment 8, encoding \"\", "))
        // Field-offset symbols naming the variable through a `privateDeclName`:
        // a `private` property, and a `lazy var`'s storage, which prints under
        // the property's name with its storage type, as a Swift type's own
        // lazy field does.
        #expect(output.contains("var hiddenTally: Swift.Int // offset 0x28, size 8, alignment 8, encoding \"\", "))
        #expect(output.contains("lazy var summary: Swift.String? // offset 0x30, size 16, alignment 8, encoding \"\", "))
        #expect(output.contains("not exposed to ObjC"))
        #expect(output.contains("/* ObjC instance methods */"))
        #expect(output.contains("-[Widget initWithTitle:] // types \"@24@0:8@16\", imp 0x"))
        #expect(output.contains("-[Widget .cxx_destruct] // types \"v16@0:8\", imp 0x"))
        #expect(output.contains("/* ObjC properties */"))
        #expect(output.contains("title // T@\"NSString\",N,C"))
        #expect(output.contains("/* Swift Function (In Extension) */"))
        #expect(output.contains("Widget.refresh() -> ()"))
        // One class only: the clang class and the Swift class are not candidates.
        #expect(!output.contains("extension ClangWidget"))
        #expect(!output.contains("PlainSwiftSibling"))
    }

    @Test func fieldOffsetAndAddressCommentsFollowTheDumpFlags() async throws {
        let output = try await dump(.full) { configuration in
            configuration.printFieldOffset = true
            configuration.printMemberAddress = true
        }
        #expect(output.contains("    // Field offset: 0x18\n    var count: Swift.Int // offset 0x18"))
        #expect(output.contains("    // Address: 0x"))
    }

    /// `hiddenTally` is private, which its symbols say until a strip takes
    /// them (evolution proposal `access-level-recovery`).
    @Test func everyStoredPropertyIsMarkedWithItsAccessLevel() async throws {
        for (variant, hiddenTallyComment) in [(ObjCImplementationFixture.Variant.full, "// access: fileprivate (private discriminator)"), (.strippedEverything, "// access: unknown")] {
            let lines = try await dump(variant) { $0.printAccessLevel = true }.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            let storedPropertyIndices = lines.indices.filter { lines[$0].contains(" // offset 0x") }
            #expect(storedPropertyIndices.count > 3, "\(variant)")
            for index in storedPropertyIndices {
                #expect(lines[index - 1].hasPrefix("// access: "), "\(variant): \(lines[index])")
            }
            let hiddenTallyIndex = try #require(storedPropertyIndices.first { lines[$0].contains("hiddenTally") })
            #expect(lines[hiddenTallyIndex - 1] == hiddenTallyComment, "\(variant)")
        }
    }

    /// By the symbol of its field offset alone, as an optimized build leaves
    /// it (evolution proposal `access-level-recovery`).
    @Test func aStoredPropertyWithoutAccessorsIsJudgedByItsFieldOffset() async throws {
        let machOFile = try ObjCImplementationFixture.machOFile(.full)
        let recovery = try #require(AccessLevelRecovery(in: machOFile))
        let instanceVariables = ObjCImplementationClass.all(in: machOFile).flatMap(\.facts.instanceVariables)
        func accessLevel(ofPropertyNamed name: String) throws -> RecoveredAccessLevel {
            let instanceVariable = try #require(instanceVariables.first { ($0.lazyPropertyName ?? $0.swiftPropertyName) == name }, "\(name)")
            #expect(instanceVariable.swiftFieldOffsetSymbolName != nil, "\(name)")
            return recovery.accessLevel(ofPropertyStoredIn: instanceVariable, in: machOFile).level
        }
        #expect(try accessLevel(ofPropertyNamed: "hiddenTally") == .fileprivate)
        #expect(try accessLevel(ofPropertyNamed: "title") == .undetermined)
        // The storage of a `lazy var` is private, whatever the property is.
        #expect(try accessLevel(ofPropertyNamed: "summary") == .undetermined)
    }

    @Test func fullyStrippedDumpIsHonestAboutWhatIsMissing() async throws {
        let output = try await dump(.strippedEverything)
        #expect(output.hasPrefix("@objc @implementation /* inferred from ObjC class data: 4 ivars carry Swift-style type encodings */ extension Widget {"))
        #expect(output.contains("// Evidence: inferred from ObjC class data: 4 ivars carry Swift-style type encodings"))
        // The Objective-C side still gives the `@objc` ivars' types, and the
        // comment says which part did (evolution proposal
        // `objc-ivar-type-recovery`).
        #expect(output.contains("var title: Swift.String! // offset 0x8, size 16, alignment 8, encoding \"?\", Swift type from the ObjC property"), "\(output)")
        #expect(output.contains("var count: Swift.Int // offset 0x18, size 8, alignment 8, encoding \"q\", Swift type from the ObjC type encoding"), "\(output)")
        #expect(output.contains("swiftOnlyCache // offset 0x20, size 8, alignment 8, encoding \"\", Swift type not recoverable, not exposed to ObjC"), "\(output)")
        // IMPs with no symbol print as addresses only.
        #expect(output.contains("-[Widget refresh] // types \"v16@0:8\", imp 0x"))
        #expect(!output.contains("To\n"))
        #expect(!output.contains("/* Swift "))
    }
}
