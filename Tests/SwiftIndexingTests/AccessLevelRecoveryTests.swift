import Foundation
import Testing
import MachOKit
import MachOFoundation
@_spi(Internals) import Demangling
@_spi(Internals) @testable import SwiftSymbols
import MachOSwiftSection
import OrderedCollections
import SwiftInspection
@_spi(Support) @testable import SwiftDeclaration
@_spi(Support) @testable import SwiftIndexing
@testable import SwiftSectionTestingSupport

/// Access levels read off the binary (evolution proposal
/// `access-level-recovery`), against a module whose declarations are named
/// after the level their source gives them.
@Suite(.serialized, ExclusiveImageAccess(AccessLevelFixture.moduleName))
struct AccessLevelRecoveryTests {
    /// The levels of one build, by `Type.member`; a member with a narrower
    /// setter is also listed as `Type.member.set`.
    private struct Levels {
        private(set) var byName: [String: RecoveredAccessLevel?] = [:]

        mutating func record(_ name: String, _ level: RecoveredAccessLevel?, setter: RecoveredAccessLevel? = nil) {
            byName[name] = .some(level)
            if let setter { byName[name + ".set"] = .some(setter) }
        }

        mutating func record(_ definition: some Definition, named typeName: String) {
            for function in definition.functions + definition.staticFunctions {
                record("\(typeName).\(function.name)", function.accessLevel)
            }
            for variable in definition.variables + definition.staticVariables {
                record("\(typeName).\(variable.name)", variable.accessLevel, setter: variable.setterAccessLevel)
            }
            for (kind, functions) in [("init", definition.allocators)] {
                for function in functions {
                    let label = function.node.first(of: .labelList)?.first(of: .identifier)?.text ?? ""
                    record("\(typeName).\(kind)(\(label))", function.accessLevel)
                }
            }
            for subscriptDefinition in definition.subscripts {
                let label = subscriptDefinition.node.first(of: .labelList)?.first(of: .identifier)?.text ?? ""
                record("\(typeName).subscript(\(label))", subscriptDefinition.accessLevel, setter: subscriptDefinition.setterAccessLevel)
            }
        }

        subscript(name: String) -> RecoveredAccessLevel?? { byName[name] }
    }

    private static func levels(of build: AccessLevelFixture.Build) async throws -> Levels {
        let machO = try AccessLevelFixture.machOFile(build)
        let indexer = SwiftDeclarationIndexer(in: machO)
        try await indexer.prepare()
        var levels = Levels()
        for definition in indexer.allTypeDefinitions.values {
            try definition.index(in: machO)
            let name = definition.typeName.declaredNameForTesting
            levels.record(name, definition.accessLevel)
            levels.record(definition, named: name)
            for field in definition.fields {
                levels.record("\(name).\(field.name)", field.accessLevel, setter: field.setterAccessLevel)
            }
        }
        for definition in indexer.allProtocolDefinitions.values {
            try definition.index(in: machO)
            let name = definition.protocolName.declaredNameForTesting
            levels.record(name, definition.accessLevel)
            levels.record(definition, named: name)
            for extensionDefinition in definition.defaultImplementationExtensions {
                levels.record(extensionDefinition, named: "extension \(name)")
            }
        }
        for definition in indexer.objcProtocolDefinitions.values {
            levels.record(definition.protocolName.declaredNameForTesting, definition.accessLevel)
        }
        for (extensionName, definitions) in indexer.conformanceExtensionDefinitions {
            for definition in definitions {
                try definition.index(in: machO)
                levels.record(definition, named: "conformance \(extensionName.name.split(separator: ".").last ?? "")")
            }
        }
        for (extensionName, definitions) in indexer.typeExtensionDefinitions {
            for definition in definitions {
                try definition.index(in: machO)
                levels.record(definition, named: "extension \(extensionName.name.split(separator: ".").last ?? "")")
            }
        }
        for variable in indexer.globalVariableDefinitions { levels.record(variable.name, variable.accessLevel, setter: variable.setterAccessLevel) }
        for function in indexer.globalFunctionDefinitions { levels.record(function.name, function.accessLevel) }
        return levels
    }

    /// The level a declaration's name says it has, `nil` for a name that says
    /// it is not judged.
    private static func namedLevel(_ name: String) -> RecoveredAccessLevel?? {
        let member = name.split(separator: ".").last.map(String.init)?.lowercased() ?? ""
        if member.hasPrefix("unjudged") { return .some(nil) }
        if member.hasPrefix("undetermined") { return .undetermined }
        if member.hasPrefix("limited") { return .limitedByEnclosingDeclaration }
        if member.hasPrefix("public") || member.hasPrefix("package") || member.hasPrefix("usable") || member.hasPrefix("open") { return .public }
        if member.hasPrefix("internal") || member == "subscript(internal)" || member == "init(internal)" { return .internal }
        if member.hasPrefix("fileprivate") || member.hasPrefix("private") { return .fileprivate }
        if member == "subscript(public)" { return .public }
        return nil
    }

    /// The levels of members whose names do not say them: initializers, and
    /// the implementations of protocol requirements, which share the
    /// requirement's name.
    private static let levelsOfOtherNames: [String: RecoveredAccessLevel] = [
        "PublicStruct.init()": .public,
        "OpenClass.init()": .public,
        "PublicFinalClass.init()": .public,
        "BaseClass.init()": .public,
        "HoldsMoveOnly.init()": .public,
        // Implicit, and never wider than `internal`.
        "InternalStruct.init()": .internal,
        "MoveOnly.init()": .internal,
        "PublicStruct.unjudgedRequirement": .public,
        "PublicStruct.unjudgedRequirementMethod": .public,
        "InternalStruct.unjudgedRequirementMethod": .internal,
        "InternalDefaultedStruct.propertyWithDefault": .internal,
        // Its symbol names the requirement.
        "conformance InternalStruct.description": .undetermined,
        "conformance PrivateStruct.description": .limitedByEnclosingDeclaration,
        "PrivateStruct.description": .limitedByEnclosingDeclaration,
        "extension DefaultedProtocol.propertyWithDefault": .public,
    ]

    /// Every declaration of `levels` but `exceptions` has the level its name
    /// says. Reports them together.
    private static func expectNamedLevels(_ levels: Levels, except exceptions: Set<String> = [], sourceLocation: SourceLocation = #_sourceLocation) {
        var mismatches: [String] = []
        for (name, level) in levels.byName.sorted(by: { $0.key < $1.key }) where !name.hasSuffix(".set") && !exceptions.contains(name) {
            guard let expected = levelsOfOtherNames[name].map(Optional.some) ?? namedLevel(name) else { continue }
            if level != expected {
                mismatches.append("\(name): \(level.map { "\($0)" } ?? "no answer")")
            }
        }
        #expect(mismatches.isEmpty, "\(mismatches.joined(separator: "\n"))", sourceLocation: sourceLocation)
    }

    /// The overrides: their own symbols not being exported proves nothing,
    /// and neither does a body exported by a class that exports them all.
    private static let undeterminedOverrides: Set<String> = ["DerivedClass.openMethod", "DerivedClass.internalMethod", "OverridingClass.internalMethod"]

    private static let shapes = ["PublicStruct", "OpenClass", "PublicFinalClass"]

    // MARK: Library evolution, every symbol kept

    @Test func everyDeclarationHasTheLevelItsSourceGivesIt() async throws {
        let levels = try await Self.levels(of: .resilient)
        // `DerivedClass.internalMethod` overrides: its own symbols not being
        // exported proves nothing, and neither does `openMethod`'s.
        Self.expectNamedLevels(levels, except: Self.undeterminedOverrides)
        #expect(levels["DerivedClass.openMethod"] == .some(.undetermined))
        #expect(levels["DerivedClass.internalMethod"] == .some(.undetermined))
        // The assertion above is empty for a name nothing recorded.
        for shape in Self.shapes {
            for member in ["publicStored", "publicConstant", "packageStored", "usableStored", "internalStored", "internalConstant", "fileprivateStored", "privateStored", "publicComputed", "internalComputed", "privateComputed", "publicMethod", "packageMethod", "usableMethod", "internalMethod", "fileprivateMethod", "privateMethod", "publicStaticMethod", "internalStaticMethod", "subscript(public)", "subscript(internal)", "init()", "init(internal)"] {
                #expect(levels["\(shape).\(member)"] != nil, "\(shape).\(member) was not indexed")
            }
        }
        for name in ["InternalStruct", "PrivateStruct", "PrivateStruct.limited", "PrivateStruct.limitedMethod", "LimitedNested", "LimitedNested.limited", "UnjudgedLocal.limited", "UndeterminedObjCProtocol", "ObjCClass.undeterminedObjCMethod", "InternalProtocol", "PrivateProtocol", "PublicEnum.unjudgedCase", "PublicProtocol.unjudgedRequirement", "extension PublicProtocol.internalExtensionMethod", "extension Int.privateExtensionMethod", "publicGlobal", "internalGlobal", "privateFunction", "MoveOnlyOwner.publicToken", "MoveOnlyOwner.internalToken", "NoncopyableBox.publicWrappedStored", "NoncopyableBox.publicWrappedConstant", "NoncopyableBox.internalWrappedStored", "NoncopyableOwner.internalWrappedStored", "OpenClass.internalAsyncMethod", "UnjudgedLocal"] {
            #expect(levels[name] != nil, "\(name) was not indexed")
        }
    }

    /// Whatever was done to the image, no level contradicts the source: a
    /// missing answer is no mistake, an undetermined level included, and
    /// neither is the level that only says nothing shows the declaration
    /// public.
    @Test func noBuildContradictsTheSource() async throws {
        for build in AccessLevelFixture.Build.allCases {
            let levels = try await Self.levels(of: build)
            var mismatches: [String] = []
            for (name, level) in levels.byName.sorted(by: { $0.key < $1.key }) where !name.hasSuffix(".set") {
                guard let level, level != .undetermined, let expected = Self.levelsOfOtherNames[name].map(Optional.some) ?? Self.namedLevel(name), level != expected else { continue }
                // Only a linker that hides exports makes a public one look so.
                if level == .nonpublic, expected != .public || build == .hidingExports { continue }
                mismatches.append("\(name): \(level)")
            }
            #expect(mismatches.isEmpty, "\(build):\n\(mismatches.joined(separator: "\n"))")
        }
    }

    @Test func aNarrowerSetterIsTold() async throws {
        for build in [AccessLevelFixture.Build.resilient, .nonresilient, .optimized] {
            let levels = try await Self.levels(of: build)
            for shape in Self.shapes {
                #expect(levels["\(shape).publicPrivateSetStored.set"] == .some(.nonpublic), "\(build) \(shape)")
                #expect(levels["\(shape).publicInternalSetStored.set"] == .some(.nonpublic), "\(build) \(shape)")
                #expect(levels["\(shape).publicInternalSetComputed.set"] == .some(.nonpublic), "\(build) \(shape)")
            }
        }
    }

    /// Read through a `read` accessor, or without a property descriptor.
    @Test func aNarrowerSetterOfANoncopyablePropertyIsTold() async throws {
        for build in [AccessLevelFixture.Build.resilient, .nonresilient] {
            let levels = try await Self.levels(of: build)
            for name in ["MoveOnly.publicPrivateSetValue", "MoveOnlyOwner.publicPrivateSetToken", "NoncopyableBox.publicPrivateSetWrappedStored", "NoncopyableBox.publicPrivateSetCountStored"] {
                #expect(levels[name] == .some(.public), "\(build) \(name)")
                #expect(levels["\(name).set"] == .some(.nonpublic), "\(build) \(name)")
            }
            #expect(levels["NoncopyableBox.publicWrappedStored.set"] == nil, "\(build)")
        }
        // The optimizer leaves its `read` accessor alone.
        let levels = try await Self.levels(of: .optimized)
        #expect(levels["NoncopyableBox.publicPrivateSetWrappedStored.set"] == .some(.nonpublic))
        #expect(levels["NoncopyableBox.publicWrappedStored.set"] == nil)
        #expect(levels["NoncopyableBox.publicWrappedConstant.set"] == nil)
    }

    @Test func aPropertyWithoutANarrowerSetterHasNoSetterLevel() async throws {
        for build in AccessLevelFixture.Build.allCases {
            let levels = try await Self.levels(of: build)
            for shape in Self.shapes {
                for member in ["publicStored", "publicConstant", "publicComputed", "publicReadOnly", "internalStored", "privateStored"] {
                    #expect(levels["\(shape).\(member).set"] == nil, "\(build) \(shape).\(member)")
                }
            }
            #expect(levels["publicGlobal.set"] == nil, "\(build)")
            #expect(levels["HoldsMoveOnly.publicMoveOnly.set"] == nil, "\(build)")
        }
    }

    /// An array literal calls `Swift._finalizeUninitializedArray`, which the
    /// compiler copies into the image that uses it: public, and not exported.
    @Test func aFunctionCopiedFromAnotherModuleIsNotCalledInternal() async throws {
        let machO = try AccessLevelFixture.machOFile(.resilient)
        let copy = try #require(SwiftSymbolIndexStore.shared.symbols(of: .function, in: machO).first { $0.demangledNode.first(of: .identifier)?.text == "_finalizeUninitializedArray" })
        #expect(SwiftSymbolIndexStore.shared.isExported(name: copy.name, in: machO) == false)
        let levels = try await Self.levels(of: .resilient)
        #expect(levels["_finalizeUninitializedArray"] == .some(.undetermined))
    }

    // MARK: Without library evolution

    /// An `open` class of such a module exports every method body, so only
    /// the method descriptors tell its members apart.
    @Test func membersOfAnOpenClassAreJudgedByTheirMethodDescriptors() async throws {
        let machO = try AccessLevelFixture.machOFile(.nonresilient)
        let internalMethodSymbol = "_$s18AccessLevelFixture9OpenClassC14internalMethodyyF"
        #expect(SwiftSymbolIndexStore.shared.isExported(name: internalMethodSymbol, in: machO) == true)

        let levels = try await Self.levels(of: .nonresilient)
        Self.expectNamedLevels(levels, except: Self.undeterminedOverrides)
        #expect(levels["OpenClass.internalMethod"] == .some(.internal))
        #expect(levels["OpenClass.privateMethod"] == .some(.fileprivate))
        // `internalOwnMethod` shows that `DerivedClass` exports every body.
        #expect(levels["DerivedClass.internalMethod"] == .some(.undetermined))
        // Nothing shows it of `OverridingClass`, whose only method it is.
        #expect(levels["OverridingClass.internalMethod"] == .some(.undetermined))
        #expect(SwiftSymbolIndexStore.shared.isExported(name: "_$s18AccessLevelFixture15OverridingClassC14internalMethodyyF", in: machO) == true)
        // Exported as well, and without a method descriptor to go by.
        let objcMethodSymbol = try #require(SwiftSymbolIndexStore.shared.symbols(of: .function, in: machO).first { $0.demangledNode.first(of: .function)?.identifier == "undeterminedObjCMethod" })
        #expect(SwiftSymbolIndexStore.shared.isExported(name: objcMethodSymbol.name, in: machO) == true)
        #expect(!SwiftSymbolIndexStore.shared.containsSymbol(named: objcMethodSymbol.name + "Tq", in: machO))
        #expect(levels["ObjCClass.undeterminedObjCMethod"] == .some(.undetermined))
        #expect(levels["ObjCClass.undeterminedObjCStored"] == .some(.undetermined))
        #expect(levels["ObjCClass.publicObjCStored"] == .some(.public))
    }

    /// The dispatch thunk of a module linked into the image does not say that
    /// the class's own module was built with library evolution.
    @Test func aModuleIsNotJudgedByTheOneLinkedIntoItsImage() async throws {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: "AccessLevelMixedModules",
            language: .swift,
            source: """
            import Foundation
            open class ObjCClass: NSObject {
                @objc dynamic func undeterminedMethod() { print("internal") }
            }
            @_silgen_name("$s14ResilientLinked4BaseC6methodyyFTj") public func thunkOfTheLinkedModule() {}
            """,
            arguments: ["-Onone"]
        )
        let machO = try HostSlice.machOFile(at: libraryURL)
        let indexer = SwiftDeclarationIndexer(in: machO)
        try await indexer.prepare()
        let definition = try #require(indexer.allTypeDefinitions.values.first { $0.typeName.declaredNameForTesting == "ObjCClass" })
        try definition.index(in: machO)
        let method = try #require(definition.functions.first { $0.name == "undeterminedMethod" })
        #expect(SwiftSymbolIndexStore.shared.isExported(name: method.symbol.name, in: machO) == true)
        #expect(method.accessLevel == .undetermined)
    }

    // MARK: Optimized

    @Test func aStoredPropertyWithoutAccessorsIsOnlyKnownNotToBePublic() async throws {
        let levels = try await Self.levels(of: .optimized)
        let stored = ["internalStored", "internalConstant", "fileprivateStored", "privateStored", "fileprivateInitialized"]
        Self.expectNamedLevels(levels, except: Set(stored.map { "PublicStruct.\($0)" } + ["InternalStruct.internalByNesting", "HoldsMoveOnly.internalMoveOnly", "DerivedClass.openMethod", "DerivedClass.internalMethod", "OverridingClass.internalMethod", "PublicBox.internalValue", "NoncopyableBox.internalWrappedStored", "NoncopyableBox.internalCountStored", "NoncopyableBox.fileprivateCountStored"]))
        for name in stored {
            #expect(levels["PublicStruct.\(name)"] == .some(.nonpublic), "\(name)")
        }
        // A class keeps the field offset's symbol, private discriminator and all.
        for shape in ["OpenClass", "PublicFinalClass"] {
            #expect(levels["\(shape).internalStored"] == .some(.internal), "\(shape)")
            #expect(levels["\(shape).fileprivateStored"] == .some(.fileprivate), "\(shape)")
        }
    }

    /// What is left of it is a thunk named after the requirement, whose
    /// descriptor is exported with the protocol.
    @Test func aDefaultImplementationKnownByItsThunkAloneIsUndetermined() async throws {
        let machO = try AccessLevelFixture.machOFile(.optimized)
        #expect(!SwiftSymbolIndexStore.shared.containsSymbol(named: "_$s18AccessLevelFixture17DefaultedProtocolPAAE17methodWithDefaultyyF", in: machO))
        #expect(SwiftSymbolIndexStore.shared.isExported(name: "_$s18AccessLevelFixture17DefaultedProtocolP17methodWithDefaultyyFTq", in: machO) == true)
        // A private type's witness is at its address too: the type is not
        // what the implementation belongs to.
        let implementationOffset = try #require(SwiftSymbolIndexStore.shared.offset(ofSymbolNamed: "_$s18AccessLevelFixture17DefaultedProtocolP17methodWithDefaultyyF", in: machO))
        let foldedNames = SwiftSymbolIndexStore.shared.symbols(for: implementationOffset, in: machO)?.map(\.name) ?? []
        #expect(foldedNames.contains { $0.contains("PrivateDefaultedStruct") && $0.hasSuffix("TW") }, "\(foldedNames)")
        let levels = try await Self.levels(of: .optimized)
        #expect(levels["extension DefaultedProtocol.methodWithDefault"] == .some(.undetermined))
    }

    /// Its getter is gone like the method, and the property descriptor of the
    /// property the protocol's extension declares is not.
    @Test func aDefaultImplementationPropertyIsJudgedByItsOwnPropertyDescriptor() async throws {
        let machO = try AccessLevelFixture.machOFile(.optimized)
        let propertyName = "_$s18AccessLevelFixture17DefaultedProtocolPAAE19propertyWithDefaultSivp"
        #expect(!SwiftSymbolIndexStore.shared.containsSymbol(named: String(propertyName.dropLast()) + "g", in: machO))
        #expect(SwiftSymbolIndexStore.shared.isExported(name: propertyName + "MV", in: machO) == true)
        #expect(try await Self.levels(of: .optimized)["extension DefaultedProtocol.propertyWithDefault"] == .some(.public))
        for build in AccessLevelFixture.Build.allCases {
            let levels = try await Self.levels(of: build)
            // A strip may take every symbol the member is found by.
            #expect(levels["extension DefaultedProtocol.propertyWithDefault"] ?? .public == .public, "\(build)")
            // It says nothing of another implementation of the requirement.
            #expect(levels["InternalDefaultedStruct.propertyWithDefault"] ?? .internal != .public, "\(build)")
        }
    }

    // MARK: No level of its own

    @Test func whatIsInsideAPrivateTypeIsLimitedByIt() async throws {
        // The optimizer leaves nothing of the type.
        for build in AccessLevelFixture.Build.allCases where build != .optimized {
            let levels = try await Self.levels(of: build)
            #expect(levels["PrivateStruct"] == .some(.fileprivate), "\(build)")
            for name in ["PrivateStruct.limited", "LimitedNested", "LimitedNested.limited"] {
                #expect(levels[name] == .some(.limitedByEnclosingDeclaration), "\(build) \(name)")
            }
            // A strip takes its symbol, and the member with it.
            #expect(levels["PrivateStruct.limitedMethod"] ?? .limitedByEnclosingDeclaration == .limitedByEnclosingDeclaration, "\(build)")
        }
    }

    @Test func whatHasNoEvidenceIsUndetermined() async throws {
        for build in AccessLevelFixture.Build.allCases {
            let levels = try await Self.levels(of: build)
            #expect(levels["UndeterminedObjCProtocol"] == .some(.undetermined), "\(build)")
        }
        let levels = try await Self.levels(of: .resilient)
        #expect(levels["conformance InternalStruct.description"] == .some(.undetermined))
        #expect(levels["conformance PrivateStruct.description"] == .some(.limitedByEnclosingDeclaration))
    }

    @Test func whatTakesNoLevelHasNone() async throws {
        for build in AccessLevelFixture.Build.allCases {
            let levels = try await Self.levels(of: build)
            for name in ["PublicProtocol.unjudgedRequirement", "PublicProtocol.unjudgedRequirementMethod", "PublicEnum.unjudgedCase", "PublicEnum.unjudgedPayload"] {
                #expect(levels[name] ?? nil == nil, "\(build) \(name)")
            }
        }
        // The function around a local type is its scope, whatever it is.
        let levels = try await Self.levels(of: .resilient)
        #expect(levels["UnjudgedLocal"] == .some(nil))
        #expect(levels["UnjudgedLocal.limited"] == .some(.limitedByEnclosingDeclaration))
    }

    /// The premise of the rule for a stored property without a getter symbol.
    @Test func aPublicStoredPropertyAlwaysHasAnExportedGetter() async throws {
        for build in [AccessLevelFixture.Build.resilient, .nonresilient, .optimized] {
            let machO = try AccessLevelFixture.machOFile(build)
            for getter in ["_$s18AccessLevelFixture12PublicStructV12publicStoredSivg", "_$s18AccessLevelFixture12PublicStructV14publicConstantSivg", "_$s18AccessLevelFixture16PublicFinalClassC14publicConstantSivg"] {
                #expect(SwiftSymbolIndexStore.shared.isExported(name: getter, in: machO) == true, "\(build) \(getter)")
            }
        }
    }

    // MARK: A linker that hides exports

    @Test func aHiddenPropertyDescriptorStillMeansPublic() async throws {
        let machO = try AccessLevelFixture.machOFile(.hidingExports)
        let lookup = try #require(SwiftSymbolIndexStore.shared.exportLookup(in: machO))
        #expect(lookup.hidesVisibleDeclarations)
        #expect(lookup.presence(ofSymbolNamed: "_$s18AccessLevelFixture12PublicStructV12publicStoredSivpMV") == .unexported)

        let levels = try await Self.levels(of: .hidingExports)
        for shape in Self.shapes {
            #expect(levels["\(shape).publicStored"] == .some(.public), "\(shape)")
            #expect(levels["\(shape).publicComputed"] == .some(.public), "\(shape)")
            // Only a slot in the vtable would have left a dispatch thunk.
            #expect(levels["\(shape).internalStored"] == .some(shape == "OpenClass" ? .internal : .nonpublic), "\(shape)")
            #expect(levels["\(shape).privateMethod"] == .some(.fileprivate), "\(shape)")
        }
        // As these two are: neither a `~Copyable` type's properties nor a
        // property of one has a descriptor.
        #expect(levels["MoveOnly.publicValue"] == .some(.nonpublic))
        #expect(levels["HoldsMoveOnly.publicMoveOnly"] == .some(.nonpublic))
        // A dispatch thunk is emitted for a visible method alone.
        #expect(levels["OpenClass.publicMethod"] == .some(.public))
        #expect(levels["OpenClass.internalMethod"] == .some(.internal))
    }

    @Test func aFunctionOrTypeOfAnImageHidingExportsIsNotCalledInternal() async throws {
        let levels = try await Self.levels(of: .hidingExports)
        #expect(levels["publicFunction"] == .some(.public))
        for name in ["internalFunction", "publicKeepsGlobals", "PublicStruct", "InternalStruct", "PublicStruct.publicMethod", "PublicStruct.internalMethod", "publicGlobal", "internalGlobal"] {
            #expect(levels[name] == .some(.nonpublic), "\(name)")
        }
        #expect(levels["PrivateStruct"] == .some(.fileprivate))
    }

    @Test func anImageThatExportsItsPublicDeclarationsHidesNothing() async throws {
        for build in [AccessLevelFixture.Build.resilient, .nonresilient, .optimized] {
            let lookup = try #require(SwiftSymbolIndexStore.shared.exportLookup(in: AccessLevelFixture.machOFile(build)))
            #expect(lookup.hasExportInformation, "\(build)")
            #expect(!lookup.hidesVisibleDeclarations, "\(build)")
        }
    }

    // MARK: Stripped

    /// Only what is exported has a name. A class's stored property still has
    /// its method descriptors, and a private type its anonymous context.
    @Test func aStrippedImageIsNotJudgedByWhatTheStripRemoved() async throws {
        let levels = try await Self.levels(of: .stripped)
        for shape in Self.shapes {
            for member in ["publicStored", "publicConstant", "packageStored", "usableStored", "publicPrivateSetStored", "publicComputed", "publicMethod"] {
                #expect(levels["\(shape).\(member)"] == .some(.public), "\(shape).\(member)")
            }
            #expect(levels["\(shape).publicPrivateSetStored.set"] == .some(.nonpublic), "\(shape)")
            #expect(levels["\(shape).publicStored.set"] == nil, "\(shape)")
            for member in ["internalStored", "internalConstant", "fileprivateStored", "privateStored"] {
                #expect(levels["\(shape).\(member)"] == .some(.nonpublic), "\(shape).\(member)")
            }
        }
        // Its property descriptor is all the strip left of it.
        #expect(levels["ObjCClass.publicObjCStored"] == .some(.public))
        #expect(levels["PublicStruct"] == .some(.public))
        #expect(levels["InternalStruct"] == .some(.internal))
        #expect(levels["PrivateStruct"] == .some(.fileprivate))
        #expect(levels["PrivateStruct.limited"] == .some(.limitedByEnclosingDeclaration))
        #expect(levels["LimitedNested"] == .some(.limitedByEnclosingDeclaration))
        #expect(levels["LimitedNested.limited"] == .some(.limitedByEnclosingDeclaration))
    }

    /// The getter of an `open` class's internal property is exported, and the
    /// name of its method descriptor gone: its slot still says to go by it.
    @Test func aStrippedOpenClassIsJudgedByItsVTableSlots() async throws {
        let machO = try AccessLevelFixture.machOFile(.strippedNonresilient)
        #expect(SwiftSymbolIndexStore.shared.isExported(name: "_$s18AccessLevelFixture9OpenClassC14internalStoredSivg", in: machO) == true)
        let levels = try await Self.levels(of: .strippedNonresilient)
        for member in ["OpenClass.internalStored", "OpenClass.internalComputed", "OpenClass.internalMethod", "OpenClass.internalAsyncMethod", "MoveOnlyOwner.internalToken", "NoncopyableOwner.internalWrappedStored"] {
            #expect(levels[member] == .some(.internal), "\(member)")
        }
        for member in ["publicStored", "publicComputed", "publicMethod"] {
            #expect(levels["OpenClass.\(member)"] == .some(.public), "\(member)")
        }
    }

    // MARK: An image without types

    /// The image declares no type to know its own module by; what it exports
    /// tells it.
    @Test func aLibraryOfFunctionsTellsItsOwnFromCopiedOnes() async throws {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: "AccessLevelFunctions",
            language: .swift,
            source: """
            public func publicFunction() { internalFunction(); print([1, 2]) }
            @inline(never) func internalFunction() { print("internal") }
            """,
            arguments: ["-Onone"]
        )
        let indexer = SwiftDeclarationIndexer(in: try HostSlice.machOFile(at: libraryURL))
        try await indexer.prepare()
        #expect(indexer.allTypeDefinitions.isEmpty)
        let levels = Dictionary(indexer.globalFunctionDefinitions.map { ($0.name, $0.accessLevel) }) { first, _ in first }
        #expect(levels["publicFunction"] == .some(.public))
        #expect(levels["internalFunction"] == .some(.internal))
        #expect(levels["_finalizeUninitializedArray"] == .some(.undetermined))
    }

    // MARK: The loaded image

    /// Every type's functions and stored properties with their levels.
    private static func memberLevels(in machO: some MachOSwiftSectionRepresentableWithCache) async throws -> [String: [String]] {
        let indexer = SwiftDeclarationIndexer(in: machO)
        try await indexer.prepare()
        var result: [String: [String]] = [:]
        for definition in indexer.allTypeDefinitions.values {
            try definition.index(in: machO)
            let functions = definition.functions.map { "\($0.name) \(String(describing: $0.accessLevel))" }.sorted()
            let fields = definition.fields.map { "\($0.name) \(String(describing: $0.accessLevel)) \(String(describing: $0.setterAccessLevel))" }
            result[definition.typeName.name] = functions + fields
        }
        return result
    }

    @Test func aLoadedImageTellsTheSameLevels() async throws {
        let file = try AccessLevelFixture.machOFile(.resilient)
        let path = try #require(file.url?.path)
        try #require(dlopen(path, RTLD_NOW | RTLD_LOCAL) != nil)
        let image = try #require(MachOImage(name: "lib\(AccessLevelFixture.moduleName)"))
        let levelsInImage = try await Self.memberLevels(in: image)
        #expect(!levelsInImage.isEmpty)
        #expect(try await levelsInImage == Self.memberLevels(in: file))
    }
}
