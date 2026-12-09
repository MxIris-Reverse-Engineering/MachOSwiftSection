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
    /// `Dictionary`'s and `Mutex`'s metadata accessors.
    static let objectSource = """
    import Synchronization
    import Foundation

    public final class ObjectHolder<Element: Hashable>: @unchecked Sendable {
        let objectsByElement = Mutex<[Element: NSObject]>([:])
        public init() {}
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

    /// The fields of the non-generic `ClosureHolder`.
    static let concreteFields: [Self] = [.closures, .asyncClosure, .mainActorClosure, .concretePair, .unit, .flag]

    static let allFields: [Self] = concreteFields + [.sequenceHolderHandler, .pair, .tupleOfThree, .unitAndElement, .objectClosure, .asyncHandler, .mainActorHandler, .objectsByElement]
}

/// The reproduction loop of the runtime-built-thunk-types proposal: every
/// field of ``RuntimeBuiltProbe`` read offline, in the library as compiled
/// and in its stripped copy.
///
/// A field the reader cannot read yet is asserted inside `withKnownIssue`,
/// so the suite stays green while the count of known issues equals the
/// count of unread fields; each step of the proposal that teaches the
/// reader a shape removes the wrapping of the fields it reads, and a field
/// that starts reading while still wrapped fails the suite. A field that
/// reads is checked against the runtime too, which executes the thunk.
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

    /// Asserts as ``expectReads(_:in:sourceLocation:)`` inside
    /// `withKnownIssue`: the reader cannot read `field` yet, and the suite
    /// fails once it does.
    private func expectReadsOnceSupported(_ field: RuntimeBuiltProbeField, in variant: RuntimeBuiltProbe.Variant, missing shape: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        // Loading the file is no part of the known issue.
        _ = try RuntimeBuiltProbe.machOFile(variant)
        withKnownIssue("\(variant.rawValue) \(field.testDescription): the reader does not model \(shape) yet", sourceLocation: sourceLocation) {
            try expectReads(field, in: variant, sourceLocation: sourceLocation)
        }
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
        try expectReadsOnceSupported(.pair, in: variant, missing: "tuple types")
    }

    /// TUPLE: `swift_getTupleTypeMetadata3`.
    @Test(arguments: RuntimeBuiltProbe.Variant.allCases)
    func tupleOfThreeField(variant: RuntimeBuiltProbe.Variant) throws {
        try expectReadsOnceSupported(.tupleOfThree, in: variant, missing: "tuple types")
    }

    /// TUPLE + BINDMETA: `()` is the bound `$sytN` plus 8.
    @Test(arguments: RuntimeBuiltProbe.Variant.allCases)
    func unitAndElementField(variant: RuntimeBuiltProbe.Variant) throws {
        try expectReadsOnceSupported(.unitAndElement, in: variant, missing: "tuple types and bound metadata symbols")
    }

    /// FUNC + OBJC: a function type whose parameters are the argument and
    /// `NSObject`.
    @Test(arguments: RuntimeBuiltProbe.Variant.allCases)
    func objectClosureField(variant: RuntimeBuiltProbe.Variant) throws {
        try expectReadsOnceSupported(.objectClosure, in: variant, missing: "function types and Objective-C classes")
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
        try expectReadsOnceSupported(.objectsByElement, in: variant, missing: "Objective-C classes")
    }
}
