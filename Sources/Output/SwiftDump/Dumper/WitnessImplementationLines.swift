import Foundation
import MachOKit
import MachOSwiftSection
import Semantic
import Demangling
@_spi(Internals) import SwiftDeclarationRendering

/// The comment lines the dump prints under a protocol witness: where its slot
/// or record leads, the function it runs, and — when nothing names that
/// function — what the function references (evolution proposal
/// `witness-implementation-references`).
package enum WitnessImplementationLines {
    /// What a provider answered for one witness.
    package enum Answer: Hashable, Sendable {
        /// The witness runs this code.
        case implementation(WitnessImplementation)
        /// The slot binds to a symbol of another image.
        case boundSymbol(name: String)
        /// The slot or record leads to `address`, where no function of the
        /// image starts.
        case notAFunction(address: UInt64)
        /// The provider could not decode the slot.
        case undecodedSlot
    }

    /// Asks `provider` about the witness read from `site`: decodes a slot
    /// first, then tries each entry candidate until one starts a function.
    package static func answer(for site: WitnessSite, provider: any WitnessImplementationProviding, in machO: some MachOSwiftSectionRepresentableWithCache) -> Answer {
        let targetAddress: UInt64
        switch site.location {
        case .slot(let slotAddress):
            switch provider.content(ofWitnessTableSlotAt: slotAddress) {
            case .boundSymbol(let name)?:
                return .boundSymbol(name: name)
            case .address(let slotTarget)?:
                targetAddress = slotTarget
            case nil:
                return .undecodedSlot
            }
        case .record(let recordAddress):
            targetAddress = recordAddress
        }
        for candidate in ConformanceWitnessSites.entryCandidates(forWitnessAt: targetAddress, recordKind: site.recordKind, in: machO) {
            if let implementation = provider.implementation(ofWitnessAt: candidate) {
                return .implementation(implementation)
            }
        }
        return .notAFunction(address: targetAddress)
    }

    /// `answer` as indented comment lines, each followed by a line break.
    @SemanticStringBuilder
    package static func lines(for answer: Answer, configuration: DumperConfiguration) async -> SemanticString {
        let texts = await commentTexts(for: answer, demangleResolver: configuration.demangleResolver)
        for text in texts {
            configuration.indentString
            Comment(text)
            BreakLine()
        }
    }

    /// The text of each comment line for `answer`, without the `//` marker.
    package static func commentTexts(for answer: Answer, demangleResolver: DemangleResolver) async -> [String] {
        switch answer {
        case .implementation(let implementation):
            if let name = implementation.name, isDeletedMethodError(name) {
                return [deletedMethodErrorText]
            }
            let nameText: String
            if let name = implementation.name {
                nameText = await displayName(ofFunction: name, demangleResolver: demangleResolver)
            } else {
                nameText = "(no symbol)"
            }
            // Identical code folding can put over a thousand symbols on one
            // witness address in a framework the size of SwiftUI: listing
            // them printed millions of lines. The count says the name may be
            // another function's.
            let foldingNote = foldingNote(otherSymbolCount: implementation.foldedSymbolNames.count)
            var texts: [String] = []
            if implementation.isReachedThroughTailCall {
                texts.append("Witness: \(hexadecimal(implementation.entryAddress)) tail-calls \(hexadecimal(implementation.address)) \(nameText)\(foldingNote)")
            } else {
                texts.append("Witness: \(hexadecimal(implementation.entryAddress)) \(nameText)\(foldingNote)")
            }
            if implementation.name == nil, !implementation.references.isEmpty {
                texts.append("\(hexadecimal(implementation.address)) references:")
                for reference in implementation.references {
                    texts.append("  \(await displayText(of: reference, demangleResolver: demangleResolver))")
                }
            }
            return texts
        case .boundSymbol(let name):
            if isDeletedMethodError(name) {
                return [deletedMethodErrorText]
            }
            return ["Witness: bound to \(await displayName(ofFunction: name, demangleResolver: demangleResolver))"]
        case .notAFunction(let address):
            return ["Witness: \(hexadecimal(address)) (not the start of a function)"]
        case .undecodedSlot:
            return ["Witness: the slot's content could not be decoded"]
        }
    }

    // MARK: - Spelling

    /// IRGen fills the slot of a requirement that dead function elimination
    /// removed with this runtime function (`swift/lib/IRGen/GenProto.cpp`).
    private static let deletedMethodErrorText = "Witness: swift_deletedMethodError (the optimizer removed this requirement's witness because nothing calls it; calling it traps)"

    private static func isDeletedMethodError(_ name: String) -> Bool {
        name == "_swift_deletedMethodError" || name == "swift_deletedMethodError"
    }

    private static func foldingNote(otherSymbolCount: Int) -> String {
        switch otherSymbolCount {
        case 0: ""
        case 1: " (identical code folding put 1 other symbol at this address)"
        default: " (identical code folding put \(otherSymbolCount) other symbols at this address)"
        }
    }

    private static func hexadecimal(_ address: UInt64) -> String {
        "0x" + String(address, radix: 16, uppercase: true)
    }

    /// A function name as a reader wants it: a Swift name demangled through
    /// the dump's resolver, a C name without the leading underscore every
    /// Mach-O symbol carries, an Objective-C method as it is.
    private static func displayName(ofFunction name: String, demangleResolver: DemangleResolver) async -> String {
        if name.hasPrefix("$s") || name.hasPrefix("_$s") {
            let mangledName = name.hasPrefix("_") ? String(name.dropFirst()) : name
            if let node = try? demangleAsNodeTransient(mangledName),
               let printed = try? await demangleResolver.resolve(for: node).string {
                return printed
            }
            return name
        }
        if name.hasPrefix("-[") || name.hasPrefix("+[") {
            return name
        }
        if name.hasPrefix("_") {
            return String(name.dropFirst())
        }
        return name
    }

    private static func displayText(of reference: WitnessImplementation.Reference, demangleResolver: DemangleResolver) async -> String {
        switch reference {
        case .namedFunction(let name):
            return await displayName(ofFunction: name, demangleResolver: demangleResolver)
        case .unnamedFunction(let address):
            return "sub_" + String(address, radix: 16, uppercase: true)
        case .swiftType(let mangledName):
            if let node = try? demangleAsNodeTransient(mangledName, isType: true),
               let printed = try? await demangleResolver.resolve(for: node).string {
                return "type \(printed)"
            }
            return "type \(mangledName)"
        case .objectiveCClass(let name):
            return "class \(name)"
        case .objectiveCInstanceVariable(let className, let name):
            return "ivar \(className).\(name)"
        case .selector(let selector):
            return "selector \(selector)"
        case .string(let string):
            return quoted(string)
        }
    }

    /// A string literal as one line: escaped, and cut after 120 characters.
    private static func quoted(_ string: String) -> String {
        let limit = 120
        var escaped = ""
        for character in string.prefix(limit) {
            switch character {
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            case "\"": escaped += "\\\""
            case "\\": escaped += "\\\\"
            default: escaped.append(character)
            }
        }
        return "\"" + escaped + "\"" + (string.count > limit ? "..." : "")
    }
}
