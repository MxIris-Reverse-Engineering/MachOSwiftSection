import Foundation
import MachOKit
import MachOFoundation

/// An on-the-fly fixture for access-level recovery (evolution proposal
/// `access-level-recovery`). Every declaration's name starts with the level
/// its source gives it, so a test compares a recovered level with the name:
/// `limited…` for one inside a private or local type, `undetermined…` for one
/// no build leaves evidence of, `unjudged…` for one that takes no level.
///
/// The same source is built in the six ways that leave different traces:
/// see ``Build``.
package enum AccessLevelFixture {
    package static let moduleName = "AccessLevelFixture"

    package enum Build: CaseIterable, Sendable {
        /// `-enable-library-evolution`, unoptimized: an OS framework's shape,
        /// with every symbol kept.
        case resilient

        /// Without library evolution: an `open` class exports the body of
        /// every method in its vtable, the private ones included.
        case nonresilient

        /// Library evolution and `-O`: the accessors of a stored property
        /// nothing outside can reach are gone.
        case optimized

        /// Library evolution, linked with an export list that names only one
        /// function: what the compiler made visible is hidden again.
        case hidingExports

        /// ``resilient`` without its local symbols, as many OS frameworks
        /// ship: nothing that is not exported has a name any more.
        case stripped

        /// ``nonresilient`` without its local symbols: an `open` class still
        /// exports the body of an internal method, and the descriptor that
        /// tells it is internal has no name.
        case strippedNonresilient

        fileprivate var arguments: [String] {
            switch self {
            case .resilient, .stripped: ["-enable-library-evolution", "-Onone"]
            case .nonresilient, .strippedNonresilient: ["-Onone"]
            case .optimized: ["-enable-library-evolution", "-O", "-wmo"]
            case .hidingExports: ["-enable-library-evolution", "-Onone", "-Xlinker", "-exported_symbol", "-Xlinker", "_$s18AccessLevelFixture14publicFunctionyyF"]
            }
        }
    }

    package static func machOFile(_ build: Build) throws -> MachOFile {
        try HostSlice.machOFile(at: strippedLibraries[build]?.get() ?? libraryURL(build))
    }

    private static func libraryURL(_ build: Build) throws -> URL {
        try FixtureCompiler.shared.dynamicLibrary(
            named: moduleName,
            language: .swift,
            source: source,
            arguments: ["-package-name", "AccessLevelFixturePackage"] + build.arguments
        )
    }

    /// Made once: every copy has a UUID of its own, and with it caches of its
    /// own.
    private static let strippedLibraries: [Build: Result<URL, any Error>] = Dictionary(
        uniqueKeysWithValues: [Build.stripped, .strippedNonresilient].map { build in
            (build, Result { try CompiledFixtureCopies.strippedCopy(of: libraryURL(build)) })
        }
    )

    /// The members every value and class shape repeats. `@inline(never)`
    /// keeps an unused internal method in the optimized build, and the
    /// `_ = …` uses at the end of the module keep the private ones.
    private static func members(isClass: Bool) -> String {
        """
            public var publicStored: Int = Int.random(in: 0 ... 9)
            public let publicConstant: Int = Int.random(in: 0 ... 9)
            package var packageStored: Int = Int.random(in: 0 ... 9)
            @usableFromInline var usableStored: Int = Int.random(in: 0 ... 9)
            var internalStored: Int = Int.random(in: 0 ... 9)
            let internalConstant: Int = Int.random(in: 0 ... 9)
            fileprivate var fileprivateStored: Int = Int.random(in: 0 ... 9)
            private var privateStored: Int = Int.random(in: 0 ... 9)
            public private(set) var publicPrivateSetStored: Int = Int.random(in: 0 ... 9)
            public internal(set) var publicInternalSetStored: Int = Int.random(in: 0 ... 9)
            fileprivate var fileprivateInitialized: Int

            public var publicComputed: Int { get { publicStored + 1 } set { publicStored = newValue } }
            public var publicReadOnly: Int { publicStored + 2 }
            public internal(set) var publicInternalSetComputed: Int {
                get { publicStored + 3 }
                @inline(never) set { publicStored = newValue + 3 }
            }
            @inline(never) var internalComputed: Int { internalStored + internalConstant + 4 }
            var internalInitialized: Int {
                @storageRestrictions(initializes: fileprivateInitialized) init { fileprivateInitialized = newValue }
                get { fileprivateInitialized }
                set { fileprivateInitialized = newValue }
            }
            @inline(never) fileprivate var fileprivateComputed: Int { fileprivateStored + 5 }
            @inline(never) private var privateComputed: Int { privateStored + 6 }

            public func publicMethod() { print("public", publicStored) }
            package func packageMethod() { print("package", packageStored) }
            @usableFromInline func usableMethod() { print("usable", usableStored) }
            @inline(never) func internalMethod() { print("internal", internalStored) }
            @inline(never) fileprivate func fileprivateMethod() { print("fileprivate", fileprivateStored) }
            @inline(never) private func privateMethod() { print("private", privateStored) }
            public func publicAsyncMethod() async { await internalAsyncMethod() }
            @inline(never) func internalAsyncMethod() async { print("internal async", internalStored) }
            public static func publicStaticMethod() { print("public static") }
            @inline(never) static func internalStaticMethod() { print("internal static") }

            public subscript(public index: Int) -> Int { publicStored + index }
            @inline(never) subscript(internal index: Int) -> Int { internalStored + index }

            public init() { internalInitialized = 1 }
            @inline(never) init(internal value: Int) { \(isClass ? "internalInitialized = 2" : "self.init()"); internalStored = value }

            @inline(never) public \(isClass ? "" : "mutating ")func publicKeepsEverything() {
                print(internalComputed, fileprivateComputed, privateComputed, self[internal: 1])
                internalMethod(); fileprivateMethod(); privateMethod(); Self.internalStaticMethod()
                publicPrivateSetStored += internalStored; publicInternalSetStored += 1; publicInternalSetComputed = 3
                fileprivateStored += 1; privateStored += 1
            }
        """
    }

    package static var source: String {
        """
        import Foundation
        public struct PublicStruct {
        \(members(isClass: false))
        }
        open class OpenClass {
        \(members(isClass: true))
        }
        public final class PublicFinalClass {
        \(members(isClass: true))
        }
        struct InternalStruct {
            public var internalByNesting: Int = Int.random(in: 0 ... 9)
            @inline(never) func internalMethod() { print("internal", internalByNesting) }
        }
        private struct PrivateStruct {
            var limited: Int = Int.random(in: 0 ... 9)
            @inline(never) func limitedMethod() { print("in a private type", limited) }
            struct LimitedNested { var limited: Int = Int.random(in: 0 ... 9) }
        }
        public protocol PublicProtocol {
            var unjudgedRequirement: Int { get }
            func unjudgedRequirementMethod()
        }
        /// The optimizer leaves the thunk that enters the default
        /// implementation alone, which is named after the requirement. The
        /// property keeps its own property descriptor as well.
        public protocol DefaultedProtocol {
            func methodWithDefault()
            var propertyWithDefault: Int { get }
        }
        extension DefaultedProtocol {
            @_alwaysEmitIntoClient public func methodWithDefault() {}
            @_alwaysEmitIntoClient public var propertyWithDefault: Int { 1 }
        }
        /// Implements the requirement itself, of which the default
        /// implementation's property descriptor says nothing.
        struct InternalDefaultedStruct: DefaultedProtocol {
            @inline(never) var propertyWithDefault: Int { Int.random(in: 0 ... 9) }
        }
        /// Takes both default implementations: the linker folds its witnesses
        /// with their thunks, and the witnesses name this private type.
        private struct PrivateDefaultedStruct: DefaultedProtocol {}
        /// It has a record of its own and no symbol.
        @objc public protocol UndeterminedObjCProtocol {
            func unjudgedRequirementMethod()
        }
        protocol InternalProtocol {
            func unjudgedRequirementMethod()
        }
        private protocol PrivateProtocol {
            func unjudgedRequirementMethod()
        }
        extension PublicProtocol {
            public func publicExtensionMethod() { print("public", unjudgedRequirement) }
            @inline(never) func internalExtensionMethod() { print("internal", unjudgedRequirement) }
        }
        extension PublicStruct: PublicProtocol {
            public var unjudgedRequirement: Int { publicStored }
            public func unjudgedRequirementMethod() { print(1) }
        }
        extension InternalStruct: InternalProtocol, PrivateProtocol {
            func unjudgedRequirementMethod() { print(2) }
        }
        /// Only a conformance to another module's protocol records what its
        /// witnesses answer to, and is printed with them.
        extension InternalStruct: CustomStringConvertible {
            var description: String { "internal" }
        }
        extension PrivateStruct: CustomStringConvertible {
            var description: String { "private" }
        }
        public enum PublicEnum {
            case unjudgedCase
            case unjudgedPayload(Int)
            public var publicComputed: Int { 1 }
            @inline(never) var internalComputed: Int { 2 }
        }
        extension Int {
            public func publicExtensionMethod() { print("public", self) }
            @inline(never) func internalExtensionMethod() { print("internal", self) }
            @inline(never) private func privateExtensionMethod() { print("private", self) }
            @inline(never) public func publicKeepsExtensionMethods() { internalExtensionMethod(); privateExtensionMethod() }
        }
        open class BaseClass {
            public init() {}
            open func openMethod() { print("base") }
            @inline(never) func internalMethod() { print("base internal") }
        }
        open class DerivedClass: BaseClass {
            open override func openMethod() { print("derived") }
            @inline(never) override func internalMethod() { print("derived internal") }
            @inline(never) func internalOwnMethod() { print("own internal") }
        }
        /// Overrides an internal method and declares no other.
        open class OverridingClass: BaseClass {
            @inline(never) override func internalMethod() { print("overriding internal") }
        }
        /// A method sent through its selector has no slot in the vtable.
        open class ObjCClass: NSObject {
            @objc public dynamic var publicObjCStored: Int = Int.random(in: 0 ... 9)
            @objc dynamic var undeterminedObjCStored: Int = Int.random(in: 0 ... 9)
            @objc public private(set) var publicObjCPrivateSetStored: Int = Int.random(in: 0 ... 9)
            @objc dynamic func undeterminedObjCMethod() { print("internal objc", undeterminedObjCStored) }
            @inline(never) func internalMethod() { print("internal") }
        }
        /// A category, for Objective-C: the class is another image's.
        extension ProcessInfo {
            @objc public private(set) var publicPrivateSetComputed: Int { get { 1 } set { print(newValue) } }
            public func publicCategoryMethod() { publicPrivateSetComputed = 2 }
        }
        public struct PublicBox<Element> {
            public var publicValue: Element
            var internalValue: Element
            public internal(set) var publicInternalSetValue: Element
            public init(_ value: Element) { publicValue = value; internalValue = value; publicInternalSetValue = value }
        }
        /// No property of a `~Copyable` type has a property descriptor.
        public struct MoveOnly: ~Copyable {
            public var publicValue: Int = 1
            public private(set) var publicPrivateSetValue: Int = 2
            public mutating func publicIncrement() { publicPrivateSetValue += 1 }
        }
        public struct HoldsMoveOnly: ~Copyable {
            public var publicMoveOnly = MoveOnly()
            var internalMoveOnly = MoveOnly()
            public init() {}
        }
        /// A getter written for a `~Copyable` value has no slot in the vtable:
        /// the `read` accessor made from it has.
        open class MoveOnlyOwner {
            public init() {}
            public var publicToken: MoveOnly { MoveOnly() }
            @inline(never) var internalToken: MoveOnly { MoveOnly() }
            public private(set) var publicPrivateSetToken: MoveOnly {
                get { MoveOnly() }
                set { print(newValue.publicValue) }
            }
            public func publicMethod() { publicPrivateSetToken = MoveOnly() }
        }
        /// The mangling puts the members of a type whose parameter may be
        /// `~Copyable` in an extension constrained by nothing but that.
        public struct NoncopyableBox<Wrapped: ~Copyable>: ~Copyable {
            public var publicWrappedStored: Wrapped
            public let publicWrappedConstant: Wrapped
            public private(set) var publicPrivateSetWrappedStored: Wrapped
            var internalWrappedStored: Wrapped
            public var publicCountStored: Int = 1
            public private(set) var publicPrivateSetCountStored: Int = 2
            var internalCountStored: Int = 3
            fileprivate var fileprivateCountStored: Int = 4
            public init(_ first: consuming Wrapped, _ second: consuming Wrapped, _ third: consuming Wrapped, _ fourth: consuming Wrapped) {
                publicWrappedStored = first; publicWrappedConstant = second
                publicPrivateSetWrappedStored = third; internalWrappedStored = fourth
            }
            public mutating func publicMethod(_ wrapped: consuming Wrapped) {
                publicPrivateSetWrappedStored = wrapped
                publicPrivateSetCountStored += fileprivateCountStored
                internalMethod()
            }
            @inline(never) mutating func internalMethod() { internalCountStored += 1 }
        }
        open class NoncopyableOwner<Wrapped: ~Copyable> {
            public var publicWrappedStored: Wrapped
            var internalWrappedStored: Wrapped
            public var publicCountStored: Int = 1
            var internalCountStored: Int = 2
            public init(_ first: consuming Wrapped, _ second: consuming Wrapped) { publicWrappedStored = first; internalWrappedStored = second }
            open func publicMethod() { internalMethod() }
            @inline(never) func internalMethod() { print(internalCountStored) }
        }
        /// The image gets a descriptor of the C struct.
        public struct HoldsImported {
            public var publicInsets = NSEdgeInsets()
            public init() {}
        }
        public var publicGlobal: Int = Int.random(in: 0 ... 9)
        var internalGlobal: Int = Int.random(in: 0 ... 9)
        public func publicFunction() { print("public") }
        @inline(never) func internalFunction() { print("internal") }
        @inline(never) private func privateFunction() { print("private") }
        /// What a local type's symbols name first is the function around it.
        @inline(never) func internalFunctionWithLocalClass() -> AnyObject {
            class UnjudgedLocal { var limited: Int = Int.random(in: 0 ... 9) }
            return UnjudgedLocal()
        }
        @inline(never) public func publicKeepsGlobals() {
            internalFunction(); privateFunction(); internalGlobal += 1; print(internalGlobal)
            InternalStruct().internalMethod(); InternalStruct().unjudgedRequirementMethod()
            print(PublicEnum.unjudgedCase.internalComputed); DerivedClass().internalOwnMethod(); DerivedClass().internalMethod()
            PrivateStruct().limitedMethod(); print(PrivateStruct.LimitedNested().limited)
            print(PublicStruct(internal: 1), OpenClass(internal: 1), PublicFinalClass(internal: 1))
            PublicStruct().internalExtensionMethod(); print(internalFunctionWithLocalClass())
            let defaulted: [any DefaultedProtocol] = [InternalDefaultedStruct(), PrivateDefaultedStruct()]
            defaulted.forEach { print($0.propertyWithDefault); $0.methodWithDefault() }
            let requirements: [any InternalProtocol] = [InternalStruct()]
            requirements.forEach { $0.unjudgedRequirementMethod() }
            let privateRequirements: [any PrivateProtocol] = [InternalStruct()]
            privateRequirements.forEach { $0.unjudgedRequirementMethod() }
        }
        """
    }
}
