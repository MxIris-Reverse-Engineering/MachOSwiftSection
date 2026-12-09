import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
@_spi(Internals) import MachOAddressResolution
@_spi(Internals) import Demangling
@_spi(Internals) import SwiftInspection
import SwiftSectionFixtureSupport
@testable import SwiftThunkAnalysis

/// How ``ThunkTypeNodeBuilder`` names the opaque type a
/// `swift_getOpaqueTypeMetadata2` call yields: as the very `opaqueType` node
/// the demangler reads when the compiler writes a reference to the same opaque
/// type into a mangled name, because the argument substitution, the by-name
/// expansion and the printer all read that shape.
///
/// The oracle is the compiler's own reference: each view's `body` returns
/// another declaration's opaque type, so the underlying type its opaque type
/// descriptor records is a mangled reference to that opaque type, with the
/// view's arguments bound — by name for `onChange` (SwiftUICore's), through a
/// direct symbolic reference for the probe's own declarations. The builder is
/// handed the same descriptor and arguments and must produce the same tree,
/// node for node.
///
/// The fixture is compiled on the fly and links SwiftUI alone.
@Suite(.serialized)
struct OpaqueTypeNodeBuilderTests {
    /// The declarations whose opaque results the views refer to, in a file
    /// of their own: compiled file by file, the compiler substitutes an
    /// opaque result's underlying type into a reference only inside the
    /// file declaring it, so the views' references stay references.
    private static let declarationSource = """
    import SwiftUI

    extension View {
        public func probeModifier() -> some View {
            padding()
        }

        public func probeTinted<Style: ShapeStyle>(_ style: Style) -> some View {
            foregroundStyle(style)
        }
    }

    public struct ProbeBox<Content: View>: View {
        public let content: Content
        public init(content: Content) { self.content = content }
        public var body: some View {
            content.padding()
        }
    }
    """

    private static let viewSource = """
    import SwiftUI

    public struct LocalModifierView: View {
        public init() {}
        public var body: some View {
            Text("local").probeModifier()
        }
    }

    public struct LocalGenericFunctionView: View {
        public init() {}
        public var body: some View {
            Text("tinted").probeTinted(Color.red)
        }
    }

    public struct NestedBodyView: View {
        public init() {}
        public var body: some View {
            ProbeBox(content: Text("boxed")).body
        }
    }

    public struct ChangeObservingView: View {
        public let value: Int
        public init(value: Int) { self.value = value }
        public var body: some View {
            Text("change").onChange(of: value) { _, _ in }
        }
    }
    """

    private static let fixtureCompilationResult: Result<URL, any Error> = {
        Result {
            try FixtureCompiler.shared.dynamicLibrary(
                named: "OpaqueNodeProbe",
                language: .swift,
                sourceFiles: [
                    FixtureSourceFile(name: "Declarations.swift", contents: declarationSource),
                    FixtureSourceFile(name: "Views.swift", contents: viewSource),
                ],
                arguments: ["-O", "-target", "arm64-apple-macosx15.0"]
            )
        }
    }()

    /// Type arguments the builder names without reading the probe: a type
    /// metadata accessor's symbol names its type.
    private static let textArgument = ThunkTypeExpression.namedByAccessorSymbol(symbolName: "$s7SwiftUI4TextVMa")
    private static let colorArgument = ThunkTypeExpression.namedByAccessorSymbol(symbolName: "$s7SwiftUI5ColorVMa")
    private static let intArgument = ThunkTypeExpression.namedByAccessorSymbol(symbolName: "$sSiMa")

    private struct Probe {
        let machOFile: MachOFile
        let environment: MachOThunkEnvironment
        let builder: ThunkTypeNodeBuilder
    }

    private func loadProbe(searchPaths: [DependencySearchPath]? = nil) throws -> Probe {
        let machOFile = try HostSlice.machOFile(at: try Self.fixtureCompilationResult.get())
        let environment = MachOThunkEnvironment(machO: machOFile, searchPaths: searchPaths)
        let builder = ThunkTypeNodeBuilder(machO: machOFile, environment: environment, ownerLayout: .unknown)
        return Probe(machOFile: machOFile, environment: environment, builder: builder)
    }

    /// The address of the opaque type descriptor the probe defines for
    /// `declarationName`.
    private func localDescriptorAddress(of declarationName: String, in probe: Probe) throws -> UInt64 {
        let symbol = try #require(probe.machOFile.symbols.first { symbol in
            symbol.nlist.sectionNumber != nil && symbol.name.contains(declarationName) && symbol.name.hasSuffix("QOMQ")
        }, "the probe defines no opaque type descriptor for \(declarationName)")
        return try #require(probe.environment.addressSpace.address(forSymbolValue: symbol.offset))
    }

    /// The name the probe binds `onChange`'s opaque type descriptor by: an
    /// undefined symbol, since SwiftUICore defines it.
    private func boundOnChangeDescriptorName(in probe: Probe) throws -> String {
        try #require(probe.machOFile.symbols.first { symbol in
            symbol.nlist.sectionNumber == nil && symbol.name.contains("onChange") && symbol.name.hasSuffix("QOMQ")
        }?.name, "the probe binds no onChange opaque type descriptor")
    }

    /// What the opaque type descriptor of `viewName.body` records as the
    /// body's underlying type — the compiler's reference to another opaque
    /// type — read by the demangler.
    private func demangledUnderlyingTypeOfBody(of viewName: String, in probe: Probe) throws -> Node {
        let descriptorAddress = try localDescriptorAddress(of: "\(viewName.count)\(viewName)V4body", in: probe)
        let descriptorOffset = try #require(probe.environment.addressSpace.offset(forAddress: descriptorAddress))
        let wrapper: ContextDescriptorWrapper = try ContextDescriptorWrapper.resolve(at: descriptorOffset, in: probe.machOFile.context)
        let descriptor = try #require(wrapper.opaqueTypeDescriptor, "\(viewName).body has no opaque type descriptor")
        let opaqueType = try OpaqueType(descriptor: descriptor, in: probe.machOFile.context)
        let mangledName = try #require(opaqueType.underlyingTypeArgumentMangledNames.first)
        return enveloped(try SymbolicDemangler.demangleType(for: mangledName, in: probe.machOFile.context))
    }

    private func enveloped(_ node: Node) -> Node {
        node.kind == .type ? node : Node.createTransient(kind: .type, children: [node])
    }

    /// The `opaqueType` node inside `typeNode`, required to name its opaque
    /// type the way `nameKind` says.
    private func opaqueTypeNode(in typeNode: Node, namedBy nameKind: Node.Kind) throws -> Node {
        let opaqueTypeNode = try #require(typeNode.firstChild, "\(typeNode)")
        try #require(opaqueTypeNode.kind == .opaqueType, "\(typeNode)")
        try #require(opaqueTypeNode.firstChild?.kind == nameKind, "\(typeNode)")
        return opaqueTypeNode
    }

    /// How many arguments each argument list of an `opaqueType` node holds,
    /// outermost first.
    private func argumentCountsByList(of opaqueTypeNode: Node) -> [Int] {
        guard let rootTypeList = opaqueTypeNode[safeChild: 2] else { return [] }
        return rootTypeList.children.map(\.children.count)
    }

    /// `onChange(of:initial:_:)` is SwiftUICore's: the reference reads its
    /// opaque type by the descriptor's mangling, `opaqueReturnTypeOf` the
    /// function, with `Self` and `V` in two lists. The thunk's GOT slot binds
    /// to that same descriptor by name, and the builder names it alike.
    @Test(.enabled(if: FullDyldCache.cachedHost != nil, "needs the host's dyld shared cache, where SwiftUICore lives"))
    func boundOpaqueDescriptorBuildsTheSameNodeTheDemanglerReadsByName() throws {
        let probe = try loadProbe()
        let expected = try demangledUnderlyingTypeOfBody(of: "ChangeObservingView", in: probe)
        let expectedOpaqueTypeNode = try opaqueTypeNode(in: expected, namedBy: .opaqueReturnTypeOf)
        #expect(argumentCountsByList(of: expectedOpaqueTypeNode) == [1, 1], "\(expected)")

        let descriptorName = try boundOnChangeDescriptorName(in: probe)
        let built = try #require(probe.builder.typeNode(for: .opaqueType(
            descriptor: .boundSymbol(name: descriptorName),
            ordinal: 0,
            typeArguments: [Self.textArgument, Self.intArgument]
        )))
        #expect(built == expected, "built:\n\(built)\nexpected:\n\(expected)")

        // The bind name may come with or without the symbol table's
        // leading underscore; both name the same declaration.
        let otherSpelling = descriptorName.hasPrefix("_") ? String(descriptorName.dropFirst()) : "_" + descriptorName
        let builtFromOtherSpelling = probe.builder.typeNode(for: .opaqueType(
            descriptor: .boundSymbol(name: otherSpelling),
            ordinal: 0,
            typeArguments: [Self.textArgument, Self.intArgument]
        ))
        #expect(builtFromOtherSpelling == expected, "\(String(describing: builtFromOtherSpelling))")
    }

    /// `probeModifier()` is the probe's own: the reference is a direct
    /// symbolic reference to its descriptor, which the demangler reads as an
    /// `opaqueTypeDescriptorSymbolicReference`. The descriptor's address in
    /// the thunk names the same.
    @Test func localOpaqueDescriptorBuildsTheSameNodeAsItsSymbolicReference() throws {
        let probe = try loadProbe(searchPaths: [])
        let expected = try demangledUnderlyingTypeOfBody(of: "LocalModifierView", in: probe)
        let expectedOpaqueTypeNode = try opaqueTypeNode(in: expected, namedBy: .opaqueTypeDescriptorSymbolicReference)
        // `Self` in the protocol's list; `probeModifier` declares no
        // parameter, and its list is there all the same, empty.
        #expect(argumentCountsByList(of: expectedOpaqueTypeNode) == [1, 0], "\(expected)")

        let descriptorAddress = try localDescriptorAddress(of: "probeModifier", in: probe)
        let built = try #require(probe.builder.typeNode(for: .opaqueType(
            descriptor: .address(descriptorAddress),
            ordinal: 0,
            typeArguments: [Self.textArgument]
        )))
        #expect(built == expected, "built:\n\(built)\nexpected:\n\(expected)")
    }

    /// The thunk passes the arguments flat; the node holds one list per
    /// declaration around the opaque result, a declaration without
    /// parameters keeping an empty one. `probeTinted<Style>` takes `Self`
    /// and `Style` in two lists; `ProbeBox<Content>.body` takes `Content` in
    /// the struct's list and nothing in the property's. A count that does
    /// not match the descriptor's depths names nothing.
    @Test func typeArgumentsAreSplitByTheDescriptorsDepths() throws {
        let probe = try loadProbe(searchPaths: [])

        let tintedExpected = try demangledUnderlyingTypeOfBody(of: "LocalGenericFunctionView", in: probe)
        let tintedOpaqueTypeNode = try opaqueTypeNode(in: tintedExpected, namedBy: .opaqueTypeDescriptorSymbolicReference)
        #expect(argumentCountsByList(of: tintedOpaqueTypeNode) == [1, 1], "\(tintedExpected)")
        let tintedAddress = try localDescriptorAddress(of: "probeTinted", in: probe)
        let tintedBuilt = try #require(probe.builder.typeNode(for: .opaqueType(
            descriptor: .address(tintedAddress),
            ordinal: 0,
            typeArguments: [Self.textArgument, Self.colorArgument]
        )))
        #expect(tintedBuilt == tintedExpected, "built:\n\(tintedBuilt)\nexpected:\n\(tintedExpected)")

        let boxExpected = try demangledUnderlyingTypeOfBody(of: "NestedBodyView", in: probe)
        let boxOpaqueTypeNode = try opaqueTypeNode(in: boxExpected, namedBy: .opaqueTypeDescriptorSymbolicReference)
        #expect(argumentCountsByList(of: boxOpaqueTypeNode) == [1, 0], "\(boxExpected)")
        // `ProbeBox` mangles as `0B3Box`, the module name lending it `Probe`.
        let boxAddress = try localDescriptorAddress(of: "BoxV4body", in: probe)
        let boxBuilt = try #require(probe.builder.typeNode(for: .opaqueType(
            descriptor: .address(boxAddress),
            ordinal: 0,
            typeArguments: [Self.textArgument]
        )))
        #expect(boxBuilt == boxExpected, "built:\n\(boxBuilt)\nexpected:\n\(boxExpected)")

        #expect(probe.builder.typeNode(for: .opaqueType(descriptor: .address(tintedAddress), ordinal: 0, typeArguments: [Self.textArgument])) == nil)
        #expect(probe.builder.typeNode(for: .opaqueType(descriptor: .address(boxAddress), ordinal: 0, typeArguments: [Self.textArgument, Self.colorArgument])) == nil)
    }

    /// The environment and builder of SwiftUI read out of the host's cache:
    /// an image of the cache other than SwiftUICore, so a descriptor of
    /// SwiftUICore lies in another image of the same cache, the way a
    /// framework's thunk reaches SwiftUI's descriptors through a GOT slot
    /// that rebases into it.
    private func loadCacheNeighborOfSwiftUICore() throws -> (environment: MachOThunkEnvironment, builder: ThunkTypeNodeBuilder) {
        let cache = try #require(FullDyldCache.cachedHost, "no host dyld shared cache").mainCache
        let swiftUI = try #require(cache.machOFile(named: .SwiftUI), "the running system's cache has no SwiftUI")
        let environment = MachOThunkEnvironment(machO: swiftUI)
        return (environment, ThunkTypeNodeBuilder(machO: swiftUI, environment: environment, ownerLayout: .unknown))
    }

    /// A descriptor address in another image of the cache is named by the
    /// name that image exports the descriptor under, exactly as the same
    /// descriptor bound by that name is: the cache's GOT slot holds the
    /// address dyld bound, not the name, and SwiftUI's descriptors for
    /// `popover` and `popoverCore` reach every framework thunk that way.
    @Test(.enabled(if: FullDyldCache.cachedHost != nil, "needs the host's dyld shared cache, where SwiftUICore lives"))
    func foreignCacheDescriptorIsNamedByItsExport() throws {
        let probe = try loadProbe()
        let descriptorName = try boundOnChangeDescriptorName(in: probe)
        let origin = try #require(probe.environment.opaqueTypeDescriptorOrigin(of: .boundSymbol(name: descriptorName)))
        let cacheAddress = try #require(ImageAddressSpace(of: origin.machO).address(forOffset: origin.descriptorOffset))
        let expected = try #require(probe.builder.typeNode(for: .opaqueType(
            descriptor: .boundSymbol(name: descriptorName),
            ordinal: 0,
            typeArguments: [Self.textArgument, Self.intArgument]
        )))

        let neighbor = try loadCacheNeighborOfSwiftUICore()
        #expect(!neighbor.environment.addressSpace.containsAddress(cacheAddress))
        let foreignOrigin = try #require(neighbor.environment.opaqueTypeDescriptorOrigin(of: .address(cacheAddress)))
        #expect(foreignOrigin.machO.imagePath == origin.machO.imagePath)
        #expect(foreignOrigin.descriptorOffset == origin.descriptorOffset)
        let boundArgumentSlots = try #require(probe.environment.argumentSlots(ofOpaqueTypeDescriptor: .boundSymbol(name: descriptorName)))
        #expect(neighbor.environment.argumentSlots(ofOpaqueTypeDescriptor: .address(cacheAddress)) == boundArgumentSlots)

        let built = try #require(neighbor.builder.typeNode(for: .opaqueType(
            descriptor: .address(cacheAddress),
            ordinal: 0,
            typeArguments: [Self.textArgument, Self.intArgument]
        )))
        #expect(built == expected, "built:\n\(built)\nexpected:\n\(expected)")
        // The arguments still have to match the descriptor's depths.
        #expect(neighbor.builder.typeNode(for: .opaqueType(
            descriptor: .address(cacheAddress),
            ordinal: 0,
            typeArguments: [Self.textArgument]
        )) == nil)
    }

    /// A descriptor in another image that the image does not export — an
    /// internal view's `body`, kept opaque in its witness because the
    /// underlying type depends on the OS version — has no name a reference
    /// could carry: the symbolic reference a descriptor of this image reads
    /// as is an index into this image alone. It names nothing, and the
    /// reader keeps the placeholder rather than guess.
    @Test(.enabled(if: FullDyldCache.cachedHost != nil, "needs the host's dyld shared cache, where SwiftUI lives"))
    func foreignDescriptorWithoutExportAnswersNil() throws {
        let cache = try #require(FullDyldCache.cachedHost, "no host dyld shared cache").mainCache
        var found: UInt64?
        for imageName in [MachOImageName.SwiftUI, .SwiftUICore] {
            guard let image = cache.machOFile(named: imageName) else { continue }
            if let address = try unexportedDescriptorAddress(namedByWitnessesOf: image) {
                found = address
                break
            }
        }
        let address = try #require(found, "neither SwiftUI nor SwiftUICore names an unexported opaque type descriptor of its own in a witness")

        let swiftCore = try #require(cache.machOFile(by: .path("/usr/lib/swift/libswiftCore.dylib")), "the running system's cache has no libswiftCore")
        let environment = MachOThunkEnvironment(machO: swiftCore)
        let builder = ThunkTypeNodeBuilder(machO: swiftCore, environment: environment, ownerLayout: .unknown)
        #expect(!environment.addressSpace.containsAddress(address))
        let origin = environment.opaqueTypeDescriptorOrigin(of: .address(address))
        #expect(origin == nil, "\(String(address, radix: 16)): \(origin?.machO.imagePath ?? "") exports \(origin?.exportedSymbolName ?? "")")
        #expect(environment.argumentSlots(ofOpaqueTypeDescriptor: .address(address)) == nil)
        #expect(builder.typeNode(for: .opaqueType(descriptor: .address(address), ordinal: 0, typeArguments: [])) == nil)
        #expect(builder.typeNode(for: .opaqueType(descriptor: .address(address), ordinal: 0, typeArguments: [Self.textArgument])) == nil)
    }

    /// The address of an opaque type descriptor a witness of `image` names,
    /// lying in `image` itself and exported under no name. A witness of a
    /// cache image can name another image's descriptor directly —
    /// SwiftUICore's name Gestures' — and such a one is exported.
    private func unexportedDescriptorAddress(namedByWitnessesOf image: MachOFile) throws -> UInt64? {
        let addressSpace = ImageAddressSpace(of: image)
        var exportedAddresses: Set<UInt64> = []
        for exportedSymbol in image.exportedSymbols {
            guard let offset = exportedSymbol.offset, let address = addressSpace.address(forExportedSymbolOffset: offset) else { continue }
            exportedAddresses.insert(address)
        }
        for associatedType in try image.swift.associatedTypes {
            for record in associatedType.records {
                guard let node = try? SymbolicDemangler.demangleType(for: record.substitutedTypeName(in: image.context), in: image.context) else { continue }
                // A whole-tree search on purpose: the opaque type may be a
                // generic argument as well as the witness itself.
                for opaqueTypeNode in node.all(of: Node.Kind.opaqueType) {
                    guard let descriptorReference = opaqueTypeNode.firstChild,
                          descriptorReference.isKind(of: .opaqueTypeDescriptorSymbolicReference),
                          let descriptorOffset: Int = descriptorReference.index?.cast(),
                          let address = addressSpace.address(forOffset: descriptorOffset),
                          addressSpace.containsAddress(address),
                          !exportedAddresses.contains(address),
                          (try? OpaqueTypeDescriptor.resolve(at: descriptorOffset, in: image.context)) != nil
                    else { continue }
                    return address
                }
            }
        }
        return nil
    }
}
