import Foundation
import MachOFixtureSupport

/// A library whose internal protocols' witnesses lose every name to the
/// linker, as an OS framework's do, built beside a copy that keeps them
/// (evolution proposal `witness-implementation-references`).
///
/// The two arm64 builds compile one source with `-O`; the stripped one also
/// links with `-x`, dropping every local symbol — the witness thunks, the
/// internal implementations and the internal protocols' `…Tq` method
/// descriptors. Their module names have the same length, so the two lay
/// their code out at the same addresses and the copy with symbols says what
/// each address in the stripped one is.
package enum StrippedWitnessFixture {
    package enum Variant: CaseIterable, Sendable {
        /// `-O`, every symbol kept.
        case symbols
        /// `-O`, linked with `-x`.
        case stripped
        /// `-O` for x86_64: no arm64 code to read.
        case intel
        /// `-O -wmo`, every symbol kept: whole-module optimization is what
        /// lets dead function elimination remove an internal protocol's
        /// witness nothing calls.
        case wholeModule

        package var moduleName: String {
            switch self {
            case .symbols: "WitnessFixtureKeep"
            case .stripped: "WitnessFixtureDrop"
            case .intel: "WitnessFixtureIntel"
            case .wholeModule: "WitnessFixtureWhole"
            }
        }

        fileprivate var arguments: [String] {
            switch self {
            case .symbols: ["-O"]
            case .stripped: ["-O", "-Xlinker", "-x"]
            case .intel: ["-O", "-target", "x86_64-apple-macosx14.0"]
            case .wholeModule: ["-O", "-wmo"]
            }
        }
    }

    /// `WitnessFixtureUpdating`'s two witnesses forward to implementations
    /// the optimizer may not inline: a static method on a struct and an
    /// instance method of an empty struct, whose thunks need no conversion
    /// and so only tail-call. Both are called through an existential the
    /// optimizer cannot see into, which keeps their witnesses alive. The
    /// static one calls the public `witnessFixtureLog`, a name the stripped
    /// build keeps; the instance one makes a generic `WitnessFixtureBox` and
    /// lets it escape, so the allocation is not optimized away and the
    /// box's metadata is reached through the runtime, which the
    /// cross-reference analysis reports as a Swift type reference. (A
    /// non-generic class's metadata is loaded by its address, which the
    /// analysis does not report.)
    ///
    /// Nothing calls `WitnessFixturePartlyUsed.neverCalled()`, the second of
    /// its protocol's requirements: built with `-wmo`, dead function
    /// elimination removes its witness and the slot binds to
    /// `swift_deletedMethodError`. The class gives the library the `__DATA`
    /// segment every on-the-fly fixture here carries.
    package static let source = """
    public final class WitnessFixtureTarget {
        public var count = 0
        public init() {}
    }

    @inline(never)
    public func witnessFixtureLog(_ message: String) {
        print(message)
    }

    public var witnessFixtureKept: [AnyObject] = []

    public final class WitnessFixtureBox<Value> {
        public var value: Value
        public init(_ value: Value) {
            self.value = value
        }
    }

    protocol WitnessFixtureUpdating {
        static func update(_ target: WitnessFixtureTarget, by amount: Int)
        func describe(_ target: WitnessFixtureTarget) -> Int
    }

    struct WitnessFixtureUpdater: WitnessFixtureUpdating {
        @inline(never)
        static func update(_ target: WitnessFixtureTarget, by amount: Int) {
            target.count += amount
            witnessFixtureLog("updated")
        }

        @inline(never)
        func describe(_ target: WitnessFixtureTarget) -> Int {
            let box = WitnessFixtureBox(target.count)
            witnessFixtureKept.append(box)
            return box.value
        }
    }

    protocol WitnessFixturePartlyUsed {
        func used() -> Int
        func neverCalled() -> Int
    }

    struct WitnessFixturePartlyUsedConformer: WitnessFixturePartlyUsed {
        var seed: Int
        func used() -> Int { seed + 1 }
        func neverCalled() -> Int { seed + 2 }
    }

    @inline(never)
    func witnessFixtureUpdaters() -> [any WitnessFixtureUpdating] {
        [WitnessFixtureUpdater()]
    }

    @inline(never)
    func witnessFixtureValues(_ seed: Int) -> [any WitnessFixturePartlyUsed] {
        [WitnessFixturePartlyUsedConformer(seed: seed)]
    }

    public func runWitnessFixture(_ amount: Int) -> Int {
        let target = WitnessFixtureTarget()
        var total = 0
        for updater in witnessFixtureUpdaters() {
            type(of: updater).update(target, by: amount)
            total += updater.describe(target)
        }
        for value in witnessFixtureValues(amount) {
            total += value.used()
        }
        return total
    }
    """

    /// The library of `variant`, compiled once per process.
    package static func libraryURL(_ variant: Variant) throws -> URL {
        try FixtureCompiler.shared.dynamicLibrary(named: variant.moduleName, language: .swift, source: source, arguments: variant.arguments)
    }
}
