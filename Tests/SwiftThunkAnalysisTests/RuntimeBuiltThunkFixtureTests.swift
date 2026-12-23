import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
import Demangling
@_spi(Internals) import SwiftInspection
import SwiftDeclarationRendering
import SwiftSectionFixtureSupport
import SwiftSectionTestingSupport
@_spi(Internals) @testable import SwiftSymbols
import SwiftThunkAnalysis

/// The probe the runtime-built-thunk-types proposal is measured on: a
/// library compiled at test time with `-O` for macOS 15, whose stored
/// properties wrap in `Mutex` types the compiler cannot name in a mangled
/// name — `Mutex` is noncopyable and the macOS 15 runtime predates
/// noncopyable generic arguments in mangled names — so every field record
/// carries a kind-9 accessor-function reference, and each thunk builds its
/// type at run time.
///
/// The concrete fields go through the image's own copy of
/// `__swift_instantiateConcreteTypeFromMangledNameV2`, which the reader
/// recognizes by its local symbol; the stripped copy (`strip -x`, what a
/// shipped app is) loses that symbol, and the reader recognizes the helper
/// by its shape instead. The generic fields call the runtime's
/// type builders directly: function types, tuples, associated types, the
/// metadata of `()` bound by name, and Objective-C class metadata (through
/// the image's own `$sSo8NSObjectCMa`, whose symbol the stripped copy loses
/// too).
enum RuntimeBuiltProbe {
    static let moduleName = "RuntimeBuiltProbe"

    static let concreteSource = """
    import Synchronization

    public final class ClosureHolder: @unchecked Sendable {
        let closures = Mutex<[String: @Sendable () -> Void]>([:])
        let asyncClosure = Mutex<(@Sendable () async -> Void)?>(nil)
        let mainActorClosure = Mutex<(@MainActor () -> Void)?>(nil)
        let pair = Mutex<(Int, String)>((0, ""))
        let unit = Mutex<()>(())
        let flag = Mutex<Bool>(false)
        public init() {}
    }

    public final class SequenceHolder<Sequence: AsyncSequence>: @unchecked Sendable {
        let handler = Mutex<((Sequence.Element) -> Void)?>(nil)
        public init() {}
    }
    """

    static let genericSource = """
    import Synchronization
    import Foundation

    public final class GenericHolder<Element>: @unchecked Sendable {
        let pair = Mutex<(Element, Int)?>(nil)
        let tupleOfThree = Mutex<(Element, Int, String)?>(nil)
        let unitAndElement = Mutex<(Element, ())?>(nil)
        let objectClosure = Mutex<((Element, NSObject) -> Void)?>(nil)
        let asyncHandler = Mutex<(@Sendable (Element) async throws -> Bool)?>(nil)
        let mainActorHandler = Mutex<(@MainActor (Element) -> Void)?>(nil)
        public init() {}
    }
    """

    /// An Objective-C class as a generic argument and nothing else the
    /// reader lacks: the thunk calls the image's `$sSo8NSObjectCMa`, which
    /// is `objc_opt_self` and `swift_getObjCClassMetadata`, then
    /// `Dictionary`'s and `Mutex`'s metadata accessors. Beside it, a Swift
    /// class the Objective-C runtime knows by another name
    /// (`@objc(RenamedProbeClass)`), which the reader names by its runtime
    /// name.
    static let objectSource = """
    import Synchronization
    import Foundation

    public final class ObjectHolder<Element: Hashable>: @unchecked Sendable {
        let objectsByElement = Mutex<[Element: NSObject]>([:])
        public init() {}
    }

    @objc(RenamedProbeClass)
    public final class RenamedProbeObject: NSObject {}
    """

    /// Associated types of the image's own protocols, which a thunk hands
    /// `swift_getAssociatedTypeWitness` by address. The protocols are
    /// internal — as a statically linked library's are to the app that
    /// strips them (swift-sharing's `SharedReaderKey` and `Reference` in
    /// Ducky and Context) — so the symbols of their descriptors are local,
    /// and the stripped copy has none: there the reader recognizes each
    /// descriptor as a requirement of a protocol descriptor.
    static let keySource = """
    import Synchronization

    protocol ProbeKey {
        associatedtype Identifier: Hashable
        var identifier: Identifier { get }
        associatedtype Value
        func load() -> Value
    }

    protocol ProbeReference: AnyObject {
        associatedtype Value
        var wrappedValue: Value { get }
    }

    final class KeyDefault<Base: ProbeKey>: @unchecked Sendable {
        let defaultValue = Mutex<(@Sendable () -> Base.Value)?>(nil)
        let identifiedValue = Mutex<(@Sendable (Base.Identifier) -> Base.Value)?>(nil)
        init() {}
    }

    final class ReadClosureReference<Base: ProbeReference, Value>: @unchecked Sendable {
        let body = Mutex<(@Sendable (Base.Value) -> Value)?>(nil)
        init() {}
    }

    struct StringKey: ProbeKey {
        var identifier: String { "" }
        func load() -> Int { 0 }
    }

    final class IntegerReference: ProbeReference {
        var wrappedValue: Int { 0 }
    }

    public func makeKeyedHolders() -> [AnyObject] {
        [KeyDefault<StringKey>(), ReadClosureReference<IntegerReference, String>()]
    }
    """

    static let compilerArguments = ["-O", "-target", "arm64-apple-macosx15.0"]

    enum Variant: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// As compiled: the local symbols of the image's runtime helper
        /// copies are there.
        case unstripped
        /// `strip -x`: the helper copies have no name.
        case stripped

        var testDescription: String { rawValue }
    }

    private static let libraryResult: Result<URL, any Error> = Result {
        try FixtureCompiler.shared.dynamicLibrary(
            named: moduleName,
            language: .swift,
            sourceFiles: [
                FixtureSourceFile(name: "Concrete.swift", contents: concreteSource),
                FixtureSourceFile(name: "Generic.swift", contents: genericSource),
                FixtureSourceFile(name: "Objects.swift", contents: objectSource),
                FixtureSourceFile(name: "Keys.swift", contents: keySource),
            ],
            arguments: compilerArguments
        )
    }

    private static let strippedLibraryResult: Result<URL, any Error> = Result {
        try CompiledFixtureCopies.strippedCopy(of: try libraryResult.get())
    }

    static func libraryURL(_ variant: Variant) throws -> URL {
        switch variant {
        case .unstripped: try libraryResult.get()
        case .stripped: try strippedLibraryResult.get()
        }
    }

    static func machOFile(_ variant: Variant) throws -> MachOFile {
        try HostSlice.machOFile(at: try libraryURL(variant))
    }

    /// The unstripped library loaded into the test process — only that one:
    /// both define the same classes.
    static func loadedImage() throws -> MachOImage {
        let libraryURL = try libraryURL(.unstripped)
        _ = libraryURL.path.withCString { dlopen($0, RTLD_NOW) }
        return try #require(MachOImage(name: libraryURL.deletingPathExtension().lastPathComponent), "the probe library did not load in-process")
    }
}

/// One stored property of the probe and the type its source declares, as
/// the default demangle options print it.
struct RuntimeBuiltProbeField: Hashable, Sendable, CustomTestStringConvertible {
    let owner: String
    let name: String
    let expectedType: String

    var testDescription: String { "\(owner).\(name)" }

    static let closures = Self(owner: "ClosureHolder", name: "closures", expectedType: "Synchronization.Mutex<Swift.Dictionary<Swift.String, @Sendable () -> ()>>")
    static let asyncClosure = Self(owner: "ClosureHolder", name: "asyncClosure", expectedType: "Synchronization.Mutex<Swift.Optional<@Sendable () async -> ()>>")
    static let mainActorClosure = Self(owner: "ClosureHolder", name: "mainActorClosure", expectedType: "Synchronization.Mutex<Swift.Optional<@Swift.MainActor () -> ()>>")
    static let concretePair = Self(owner: "ClosureHolder", name: "pair", expectedType: "Synchronization.Mutex<(Swift.Int, Swift.String)>")
    static let unit = Self(owner: "ClosureHolder", name: "unit", expectedType: "Synchronization.Mutex<()>")
    static let flag = Self(owner: "ClosureHolder", name: "flag", expectedType: "Synchronization.Mutex<Swift.Bool>")
    static let sequenceHolderHandler = Self(owner: "SequenceHolder", name: "handler", expectedType: "Synchronization.Mutex<Swift.Optional<(A.Element) -> ()>>")
    static let pair = Self(owner: "GenericHolder", name: "pair", expectedType: "Synchronization.Mutex<Swift.Optional<(A, Swift.Int)>>")
    static let tupleOfThree = Self(owner: "GenericHolder", name: "tupleOfThree", expectedType: "Synchronization.Mutex<Swift.Optional<(A, Swift.Int, Swift.String)>>")
    static let unitAndElement = Self(owner: "GenericHolder", name: "unitAndElement", expectedType: "Synchronization.Mutex<Swift.Optional<(A, ())>>")
    static let objectClosure = Self(owner: "GenericHolder", name: "objectClosure", expectedType: "Synchronization.Mutex<Swift.Optional<(A, __C.NSObject) -> ()>>")
    static let asyncHandler = Self(owner: "GenericHolder", name: "asyncHandler", expectedType: "Synchronization.Mutex<Swift.Optional<@Sendable (A) async throws -> Swift.Bool>>")
    static let mainActorHandler = Self(owner: "GenericHolder", name: "mainActorHandler", expectedType: "Synchronization.Mutex<Swift.Optional<@Swift.MainActor (A) -> ()>>")
    static let objectsByElement = Self(owner: "ObjectHolder", name: "objectsByElement", expectedType: "Synchronization.Mutex<Swift.Dictionary<A, __C.NSObject>>")
    static let keyDefaultValue = Self(owner: "KeyDefault", name: "defaultValue", expectedType: "Synchronization.Mutex<Swift.Optional<@Sendable () -> A.Value>>")
    static let keyIdentifiedValue = Self(owner: "KeyDefault", name: "identifiedValue", expectedType: "Synchronization.Mutex<Swift.Optional<@Sendable (A.Identifier) -> A.Value>>")
    static let readClosureReferenceBody = Self(owner: "ReadClosureReference", name: "body", expectedType: "Synchronization.Mutex<Swift.Optional<@Sendable (A.Value) -> B>>")

    /// The fields of the non-generic `ClosureHolder`.
    static let concreteFields: [Self] = [.closures, .asyncClosure, .mainActorClosure, .concretePair, .unit, .flag]

    static let allFields: [Self] = concreteFields + [.sequenceHolderHandler, .pair, .tupleOfThree, .unitAndElement, .objectClosure, .asyncHandler, .mainActorHandler, .objectsByElement, .keyDefaultValue, .keyIdentifiedValue, .readClosureReferenceBody]
}

/// The reproduction loop of the runtime-built-thunk-types proposal: every
/// field of ``RuntimeBuiltProbe`` read offline, in the library as compiled
/// and in its stripped copy.
///
/// Each step of the proposal that taught the reader a shape took the
/// fields it reads out of a `withKnownIssue` wrapping; since the
/// Objective-C class step every field of both variants reads. A field
/// that reads is checked against the runtime too, which executes the
/// thunk.
///
/// Measured before the proposal (release CLI on `next`, macOS 27.2): the
/// unstripped library read the six concrete fields and none of the others;
/// the stripped copy read none.
@Suite(.serialized, ExclusiveImageAccess(RuntimeBuiltProbe.moduleName))
struct RuntimeBuiltThunkFixtureTests {
    /// The field `field` as the field record walk prints it after the offline
    /// reader replaced its accessor-function references; `nil` when the
    /// probe has no such field.
    private func readType(of field: RuntimeBuiltProbeField, in machOFile: MachOFile) throws -> String? {
        let context = machOFile.context
        for wrapper in try machOFile.swift.typeContextDescriptors {
            let ownerName = try SymbolicDemangler.demangleContext(for: wrapper.asContextDescriptorWrapper, in: context).print(using: .default)
            guard ownerName == "\(RuntimeBuiltProbe.moduleName).\(field.owner)" else { continue }
            let descriptor = wrapper.typeContextDescriptor
            let genericContext = try descriptor.genericContext(in: context)
            let ownerLayout = if let depthLayout = try GenericParameterDepthLayout.make(for: wrapper.asContextDescriptorWrapper, in: context) {
                AccessorThunkOwnerLayout(genericContext: genericContext, depthLayout: depthLayout)
            } else {
                AccessorThunkOwnerLayout(genericContext: genericContext)
            }
            for record in try descriptor.fieldDescriptor(in: context).records(in: context) where try record.fieldName(in: context) == field.name {
                let typeNode = try SymbolicDemangler.demangleType(for: try record.mangledTypeName(in: context), in: context)
                return typeNode.resolvingAccessorFunctionReferences(in: machOFile, ownerLayout: ownerLayout).print(using: .default)
            }
        }
        return nil
    }

    /// Asserts that `field` reads as its declared type in `variant`.
    private func expectReads(_ field: RuntimeBuiltProbeField, in variant: RuntimeBuiltProbe.Variant, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let machOFile = try RuntimeBuiltProbe.machOFile(variant)
        let readText = try #require(try readType(of: field, in: machOFile), "\(variant.rawValue): the probe has no field \(field.testDescription)", sourceLocation: sourceLocation)
        #expect(readText == field.expectedType, "\(variant.rawValue) \(field.testDescription)", sourceLocation: sourceLocation)
    }

    // MARK: - The probe itself

    /// The premise of every other test: the library is built for macOS 15,
    /// and every one of its fields is a kind-9 accessor-function reference —
    /// a type built at run time.
    @Test func probeBuildsForMacOS15WithOptimization() throws {
        let machOFile = try RuntimeBuiltProbe.machOFile(.unstripped)
        let buildVersion = try #require(machOFile.loadCommands.lazy.compactMap { loadCommand -> BuildVersionCommand? in
            if case .buildVersion(let command) = loadCommand { command } else { nil }
        }.first, "the probe carries no LC_BUILD_VERSION")
        #expect(buildVersion.platform == .macOS)
        #expect(buildVersion.minos.major == 15 && buildVersion.minos.minor == 0, "minimum OS \(buildVersion.minos.major).\(buildVersion.minos.minor)")

        let context = machOFile.context
        var fieldsCarryingAnAccessorReference: Set<String> = []
        for wrapper in try machOFile.swift.typeContextDescriptors {
            let ownerName = try SymbolicDemangler.demangleContext(for: wrapper.asContextDescriptorWrapper, in: context).print(using: .default)
            guard let fieldDescriptor = try? wrapper.typeContextDescriptor.fieldDescriptor(in: context) else { continue }
            for record in try fieldDescriptor.records(in: context) {
                let typeNode = try SymbolicDemangler.demangleType(for: try record.mangledTypeName(in: context), in: context)
                if typeNode.contains(Node.Kind.accessorFunctionReference) {
                    fieldsCarryingAnAccessorReference.insert("\(ownerName).\(try record.fieldName(in: context))")
                }
            }
        }
        let expectedFields = Set(RuntimeBuiltProbeField.allFields.map { "\(RuntimeBuiltProbe.moduleName).\($0.owner).\($0.name)" })
        #expect(fieldsCarryingAnAccessorReference == expectedFields)
    }

    /// The stripped copy is what tells the two variants apart: the image's
    /// copy of the mangled-name helper and its `NSObject` metadata accessor
    /// are named in the library as compiled and nameless in the copy.
    @Test func strippedCopyCarriesNoLocalRuntimeHelperSymbol() throws {
        func helperSymbolNames(in variant: RuntimeBuiltProbe.Variant) throws -> Set<String> {
            Set(try RuntimeBuiltProbe.machOFile(variant).symbols.map(\.name).filter { name in
                name.contains("swift_instantiateConcreteTypeFromMangledName") || name.hasSuffix("So8NSObjectCMa")
            })
        }
        #expect(try helperSymbolNames(in: .unstripped) == ["___swift_instantiateConcreteTypeFromMangledNameV2", "_$sSo8NSObjectCMa"])
        #expect(try helperSymbolNames(in: .stripped).isEmpty)
    }

    /// The expected types are the compiler's own: each is the type the
    /// compiler mangled into the property's initializer symbol
    /// (`…vpfi`), which the unstripped library keeps.
    @Test(arguments: RuntimeBuiltProbeField.allFields)
    func expectedTypeIsTheTypeTheCompilerMangled(field: RuntimeBuiltProbeField) async throws {
        let machOFile = try RuntimeBuiltProbe.machOFile(.unstripped)
        // The property's name cannot be searched for in the symbol: the
        // mangling spells `asyncClosure` with a substitution of the
        // `Closure` of `ClosureHolder`.
        let ownerPrefix = "\(field.owner.count)\(field.owner)C"
        var mangledTypes: [String] = []
        for symbolName in machOFile.symbols.map(\.name) where symbolName.contains(ownerPrefix) && symbolName.hasSuffix("vpfi") {
            let initializerNode = try await demangleAsNode(String(symbolName.dropFirst()))
            // A variable's children: its context, its name, its type.
            guard let variableNode = initializerNode.first(of: Node.Kind.variable),
                  variableNode[safeChild: 1]?.text == field.name,
                  let typeNode = variableNode[safeChild: 2]
            else { continue }
            mangledTypes.append(await typeNode.print(using: .default))
        }
        #expect(mangledTypes == [field.expectedType])
    }

    /// Naming what a thunk calls or returns by a symbol takes that one name.
    /// Asked of the image's demangled index instead, the first question
    /// demangled every name of the image: two seconds for SwiftUI, which an
    /// in-process read would spend on a file it reads a dozen thunks of
    /// (evolution proposal `in-process-accessor-thunks-from-file`).
    @Test func readingEveryThunkDemanglesNoOtherSymbol() throws {
        let machOFile = try RuntimeBuiltProbe.machOFile(.unstripped)
        SwiftSymbolIndexStore.shared.remove(for: machOFile)
        for field in RuntimeBuiltProbeField.allFields {
            #expect(try readType(of: field, in: machOFile) == field.expectedType)
        }
        let storage = try #require(SwiftSymbolIndexStore.shared.storage(in: machOFile))
        #expect(!storage.hasBuiltDemangledIndex)
    }

    // MARK: - What reads today

    /// The library as compiled reads the six fields of the non-generic
    /// `ClosureHolder`: each thunk only calls the image's named copy of
    /// `__swift_instantiateConcreteTypeFromMangledNameV2`.
    @Test func unstrippedProbeReadsTheSixConcreteFieldsToday() throws {
        for field in RuntimeBuiltProbeField.concreteFields {
            try expectReads(field, in: .unstripped)
        }
    }

    /// Each field that reads offline reads as the runtime builds it: the
    /// unstripped library loaded into the process, the field's mangled name
    /// handed to `swift_getTypeByMangledNameInContext` — which calls the
    /// thunk — and the answer demangled back. Only the non-generic fields:
    /// a generic one has no answer without arguments.
    @Test func concreteFieldsMatchTheRuntime() throws {
        let machOImage = try RuntimeBuiltProbe.loadedImage()
        let machOFile = try RuntimeBuiltProbe.machOFile(.unstripped)
        let context = machOImage.context
        var compared = 0
        for wrapper in try machOImage.swift.typeContextDescriptors {
            let ownerName = try SymbolicDemangler.demangleContext(for: wrapper.asContextDescriptorWrapper, in: context).print(using: .default)
            guard ownerName == "\(RuntimeBuiltProbe.moduleName).ClosureHolder" else { continue }
            for record in try wrapper.typeContextDescriptor.fieldDescriptor(in: context).records(in: context) {
                let fieldName = try record.fieldName(in: context)
                let field = try #require(RuntimeBuiltProbeField.concreteFields.first { $0.name == fieldName }, "ClosureHolder has an unexpected field \(fieldName)")
                guard let offlineText = try readType(of: field, in: machOFile), !offlineText.contains("accessor function at") else { continue }
                let runtimeType = try #require(try RuntimeFunctions.getTypeByMangledNameInContext(try record.mangledTypeName(in: context), in: machOImage), "the runtime built no type for \(field.testDescription)")
                let runtimeNode = try #require(RuntimeTypeNameDemangling.node(forMetatype: runtimeType), "the runtime's type for \(field.testDescription) has no name")
                #expect(offlineText == runtimeNode.print(using: .default), "\(field.testDescription)")
                compared += 1
            }
        }
        #expect(compared == RuntimeBuiltProbeField.concreteFields.count, "compared \(compared) fields with the runtime")
    }

    // MARK: - What the proposal's steps teach the reader

    /// MANGLED: the stripped copy's thunks call a nameless copy of the
    /// mangled-name helper, which the reader recognizes by its shape.
    @Test func strippedProbeReadsWhatTheUnstrippedProbeReads() throws {
        for field in RuntimeBuiltProbeField.concreteFields {
            try expectReads(field, in: .stripped)
        }
    }

    /// ASSOC + FUNC: `swift_getAssociatedTypeWitness` with the owner's
    /// argument, `$sSciTL` and `$s7ElementSciTl` yields `A.Element`, which
    /// `swift_getFunctionTypeMetadata1` takes as the parameter.
    @Test(arguments: RuntimeBuiltProbe.Variant.allCases)
    func sequenceHolderHandlerField(variant: RuntimeBuiltProbe.Variant) throws {
        try expectReads(.sequenceHolderHandler, in: variant)
    }

    /// TUPLE: `swift_getTupleTypeMetadata2`.
    @Test(arguments: RuntimeBuiltProbe.Variant.allCases)
    func pairField(variant: RuntimeBuiltProbe.Variant) throws {
        try expectReads(.pair, in: variant)
    }

    /// TUPLE: `swift_getTupleTypeMetadata3`.
    @Test(arguments: RuntimeBuiltProbe.Variant.allCases)
    func tupleOfThreeField(variant: RuntimeBuiltProbe.Variant) throws {
        try expectReads(.tupleOfThree, in: variant)
    }

    /// TUPLE + BINDMETA: `()` is the bound `$sytN` plus 8.
    @Test(arguments: RuntimeBuiltProbe.Variant.allCases)
    func unitAndElementField(variant: RuntimeBuiltProbe.Variant) throws {
        try expectReads(.unitAndElement, in: variant)
    }

    /// FUNC + OBJC: a function type whose parameters are the argument and
    /// `NSObject`.
    @Test(arguments: RuntimeBuiltProbe.Variant.allCases)
    func objectClosureField(variant: RuntimeBuiltProbe.Variant) throws {
        try expectReads(.objectClosure, in: variant)
    }

    /// FUNC: an `@Sendable` function type that is `async` and `throws`,
    /// built by `swift_getFunctionTypeMetadata1` from the argument and
    /// `Bool`.
    @Test(arguments: RuntimeBuiltProbe.Variant.allCases)
    func asyncHandlerField(variant: RuntimeBuiltProbe.Variant) throws {
        try expectReads(.asyncHandler, in: variant)
    }

    /// FUNC: a `@MainActor` function type, built by
    /// `swift_getFunctionTypeMetadataGlobalActor` from the argument, `()`
    /// and `MainActor`'s metadata.
    @Test(arguments: RuntimeBuiltProbe.Variant.allCases)
    func mainActorHandlerField(variant: RuntimeBuiltProbe.Variant) throws {
        try expectReads(.mainActorHandler, in: variant)
    }

    /// OBJC: `NSObject`'s metadata through `objc_opt_self` and
    /// `swift_getObjCClassMetadata`.
    @Test(arguments: RuntimeBuiltProbe.Variant.allCases)
    func objectsByElementField(variant: RuntimeBuiltProbe.Variant) throws {
        try expectReads(.objectsByElement, in: variant)
    }

    /// ASSOC + FUNC with the image's own protocol: `swift_getAssociatedTypeWitness`
    /// takes `ProbeKey`'s requirements base and `Value`'s descriptor by
    /// address, and `swift_getFunctionTypeMetadata0` builds the `@Sendable`
    /// closure — the shape of Ducky's `_SharedKeyDefault.defaultValue`. In
    /// the stripped copy no symbol names either descriptor.
    @Test(arguments: RuntimeBuiltProbe.Variant.allCases)
    func keyDefaultValueField(variant: RuntimeBuiltProbe.Variant) throws {
        try expectReads(.keyDefaultValue, in: variant)
    }

    /// Two associated types of one protocol, with an associated
    /// conformance and a getter among its requirements: each descriptor is
    /// named by its own place in the requirement table.
    @Test(arguments: RuntimeBuiltProbe.Variant.allCases)
    func keyIdentifiedValueField(variant: RuntimeBuiltProbe.Variant) throws {
        try expectReads(.keyIdentifiedValue, in: variant)
    }

    /// An associated type of a class-bound protocol as a parameter and the
    /// owner's second argument as the result — the shape of Context's
    /// `_ReadClosureReference.body`.
    @Test(arguments: RuntimeBuiltProbe.Variant.allCases)
    func readClosureReferenceBodyField(variant: RuntimeBuiltProbe.Variant) throws {
        try expectReads(.readClosureReferenceBody, in: variant)
    }
}
