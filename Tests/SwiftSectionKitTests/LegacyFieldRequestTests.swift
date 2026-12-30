#if os(macOS)

import Foundation
import SwiftSectionFixtureSupport
@testable import SwiftSectionKit
import Testing

/// The fields and cases of a Swift 3 file through the requests, layouts
/// included (evolution proposal `legacy-swift-metadata`).
@Suite
struct LegacyFieldRequestTests {
    private static let unrecordedType = "/* type not recorded */"

    /// The module `Drawing` of Swift 3: `struct Point { let x: Int; var y: ? }`
    /// and `enum Shape { case circle(?), square(?), empty }`.
    private static func libraryPath() throws -> String {
        try LegacyMetadataFixture(
            swift3Library: "LegacyFieldRequests",
            release: .swift3,
            types: ["Point", "Shape"].map { Swift3Assembly.typeRecord(.descriptor($0)) },
            records: [
                Swift3Assembly.type("Point", kind: .structure, mangledName: "V7Drawing5Point", layout: (2, 2), fieldNames: ["x", "y"]),
                Swift3Assembly.type("Shape", kind: .enumeration, mangledName: "O7Drawing5Shape", layout: (2, 1), fieldNames: ["circle", "square", "empty"]),
                Swift3Assembly.symbols("_TFV7Drawing5Pointg1xSi"),
            ]
        ).libraryURL().path
    }

    private static func dump(emitsEnumLayout: Bool) async throws -> String {
        let output = RecordingOutput()
        try await DumpRequest(source: .file(path: libraryPath(), architecture: nil), emitsEnumLayout: emitsEnumLayout).run(output: output, environment: .testing)
        #expect(output.messages(of: .error).isEmpty, "\(output.messages(of: .error))")
        return output.printedProduct
    }

    @Test("A type is dumped whole although some of its fields have no type")
    func dumpedFields() async throws {
        let product = try await Self.dump(emitsEnumLayout: false)
        for declaration in ["let x: Swift.Int", "var y: \(Self.unrecordedType)", "case circle(\(Self.unrecordedType))", "case square(\(Self.unrecordedType))", "case empty"] {
            #expect(product.contains(declaration), "no \(declaration) in:\n\(product)")
        }
        #expect(!product.contains("case empty("), "\(product)")
    }

    @Test("A type is in the interface whole although some of its fields have no type")
    func printedFields() async throws {
        let output = RecordingOutput()
        try await InterfaceRequest(source: .file(path: Self.libraryPath(), architecture: nil)).run(output: output, environment: .testing)
        #expect(output.messages(of: .error).isEmpty)
        for declaration in ["let x: Swift.Int", "var y: \(Self.unrecordedType)", "case circle(\(Self.unrecordedType))"] {
            #expect(output.printedProduct.contains(declaration), "no \(declaration) in:\n\(output.printedProduct)")
        }
    }

    /// Payloads of an unknown size were taken for cases without one, which
    /// made up a layout.
    @Test("An enum with payloads of unknown types has no layout")
    func enumLayout() async throws {
        let withLayouts = try await Self.dump(emitsEnumLayout: true)
        let withoutLayouts = try await Self.dump(emitsEnumLayout: false)
        #expect(withLayouts == withoutLayouts)
    }
}

#endif
