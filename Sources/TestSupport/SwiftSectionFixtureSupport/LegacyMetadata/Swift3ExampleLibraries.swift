#if os(macOS)

import Foundation

private typealias Assembly = Swift3Assembly

/// Two libraries of Swift 3.0 or 4.0, the second linking the first: what it
/// takes to follow a type from one image into another.
package enum Swift3ExampleLibraries {
    /// The module `Other`:
    ///
    ///     protocol Base {}
    ///     protocol Element: Base {}
    ///     struct Marker {}
    ///
    /// The protocols are exported under the names of the release, which are
    /// also all that leads to them: metadata of the time has no list of them.
    package static func other(release: LegacyMetadataFixture.Swift3Release) -> LegacyMetadataFixture {
        LegacyMetadataFixture(
            swift3Library: "Swift3OtherLibrary",
            release: release,
            types: [Assembly.typeRecord(.descriptor("Marker"))],
            records: [structure("Marker", in: "Other", release: release)],
            data: [
                exportedProtocol("Base", release: release),
                exportedProtocol("Element", refining: [descriptorSymbol(ofProtocol: "Base", release: release)], release: release),
            ]
        )
    }

    /// The module `Drawing`:
    ///
    ///     struct Point: Other.Element {}
    package static func drawing(release: LegacyMetadataFixture.Swift3Release) throws -> LegacyMetadataFixture {
        try LegacyMetadataFixture(
            swift3Library: "Swift3DrawingLibrary",
            release: release,
            types: [Assembly.typeRecord(.descriptor("Point"))],
            conformances: [Assembly.conformance(of: .descriptor("Point"), to: Swift4_2Assembly.reference(to: "Element_slot", flags: 1))],
            records: [structure("Point", in: "Drawing", release: release)],
            data: [Swift4_2Assembly.slot("Element_slot", target: descriptorSymbol(ofProtocol: "Element", release: release))],
            linkerArguments: [other(release: release).libraryURL().path]
        )
    }

    // MARK: - Names of the release

    private static func structure(_ name: String, in moduleName: String, release: LegacyMetadataFixture.Swift3Release) -> String {
        let qualifiedName = "\(moduleName.utf8.count)\(moduleName)\(name.utf8.count)\(name)"
        let mangledName = switch release {
        case .swift3: "V\(qualifiedName)"
        case .swift4: "\(qualifiedName)V"
        }
        return Assembly.type(name, kind: .structure, mangledName: mangledName)
    }

    private static func exportedProtocol(_ name: String, refining inheritedProtocols: [String?] = [], release: LegacyMetadataFixture.Swift3Release) -> String {
        let qualifiedName = "5Other\(name.utf8.count)\(name)"
        let mangledName = switch release {
        case .swift3: "_TtP\(qualifiedName)_"
        case .swift4: "_T0\(qualifiedName)_pD"
        }
        return Assembly.protocol(
            descriptorSymbol(ofProtocol: name, release: release),
            mangledName: mangledName,
            inheritedProtocols: inheritedProtocols,
            isExported: true
        )
    }

    /// Of a protocol of `Other`.
    private static func descriptorSymbol(ofProtocol name: String, release: LegacyMetadataFixture.Swift3Release) -> String {
        let qualifiedName = "5Other\(name.utf8.count)\(name)"
        return switch release {
        case .swift3: "_TMp\(qualifiedName)"
        case .swift4: "_T0\(qualifiedName)Mp"
        }
    }
}

#endif
