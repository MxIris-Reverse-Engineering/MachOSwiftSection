import Foundation
import Demangling
@_spi(Internals) import MachOCodeReferences
@_spi(Internals) import ObjCCodeReferences

/// How ``FunctionDisassembly/annotatedText(swiftSymbols:)`` spells a Swift
/// name.
public enum SwiftSymbolSpelling: Sendable, Hashable {
    /// `Calculator.Engine.reset()`: demangled with `DemangleOptions.simplified`
    /// plus module names — but not the standard library's, so `Int`, not
    /// `Swift.Int`. Argument types are left out.
    case demangled
    /// `$s10Calculator6EngineC5resetyyF`, as the symbol table spells it.
    case mangled
}

extension FunctionDisassembly {
    /// The function as text an agent or a person reads: a header naming the
    /// function, its image, start and size, then one line per instruction.
    ///
    /// Names go where they read best. A branch's or a call's target is
    /// replaced in Capstone's operand text: by an offset into this function
    /// (`+0x48`), by the name of the function it lands in (`name+0x10` past
    /// its first instruction), by where a stub's chain ends, or by the
    /// address of a function nothing names. Every other address an
    /// instruction makes — a class, a slot, a selector, a string, a
    /// variable — is explained in a comment at the end of the line, and so
    /// is what the cross-reference scan recorded there, which knows the
    /// language: a message send names its method. A target is replaced only
    /// where the operand text ends with its immediate; otherwise the text is
    /// left as Capstone printed it and the name goes into the comment.
    ///
    /// Demangling runs on the calling thread.
    public func annotatedText(swiftSymbols spelling: SwiftSymbolSpelling = .demangled) -> String {
        let renderer = AnnotatedDisassemblyRenderer(disassembly: self, spelling: spelling)
        return renderer.text()
    }
}

/// Renders one ``FunctionDisassembly`` as annotated text, remembering the
/// names it demangled.
private final class AnnotatedDisassemblyRenderer {
    /// Where a line's comment starts, counted from its mnemonic.
    private static let commentColumn = 32
    /// Where a line's operands start, counted from its mnemonic.
    private static let operandColumn = 6
    /// How many characters of a string a comment quotes before cutting it.
    private static let maximumQuotedCharacterCount = 80

    /// `DemangleOptions.simplified` with module names: a call into
    /// another framework names the framework, and two frameworks' types of
    /// one name read apart. The standard library's names go without
    /// `Swift.`: `.simplified` keeps `.displayStdlibModule` from the default
    /// options, which shows nothing until module names are shown, and then
    /// would spell `Swift.Int`.
    private static let demangleOptions = DemangleOptions.simplified.union(.displayModuleNames).subtracting(.displayStdlibModule)

    private let disassembly: FunctionDisassembly
    private let spelling: SwiftSymbolSpelling
    private var displayNamesBySymbol: [String: String] = [:]

    init(disassembly: FunctionDisassembly, spelling: SwiftSymbolSpelling) {
        self.disassembly = disassembly
        self.spelling = spelling
    }

    func text() -> String {
        var text = headerLine() + "\n"
        for instruction in disassembly.instructions {
            text += line(for: instruction) + "\n"
        }
        return text
    }

    // MARK: - Lines

    private func headerLine() -> String {
        let function = disassembly.function
        let imageName = (disassembly.imagePath as NSString).lastPathComponent
        let start = Self.hexadecimal(function.location.address)
        let size = "\(function.size) bytes"
        guard let name = function.name else {
            return "\(start)  \(imageName)  \(size)  (no name)"
        }
        let source = switch name {
        case .symbol: "symbol"
        case .objectiveCMethod: "ObjC method table"
        case .swiftMetadata: "Swift metadata"
        }
        return "\(displayName(of: name))  \(imageName)  \(start)  \(size)  (\(source))"
    }

    private func line(for instruction: DisassembledInstruction) -> String {
        var operandText = instruction.operandText
        var comments: [String] = []
        // Whether the operand text or a comment already names where the
        // branch or call goes, so that a reference saying the same is left out.
        var namesTarget = false

        if let operandAddress = instruction.operandAddress, operandAddress.role.goesToTarget,
           let replacement = targetReplacement(for: operandAddress) {
            if let replaced = Self.replacingTrailingImmediate(of: operandText, address: operandAddress.address, with: replacement) {
                operandText = replaced
            } else {
                comments.append(replacement)
            }
            namesTarget = true
        }

        let referenceComments = instruction.references.compactMap { comment(for: $0, on: instruction, namesTarget: namesTarget) }
        comments += referenceComments
        if referenceComments.isEmpty, !namesTarget, let operandAddress = instruction.operandAddress,
           let comment = symbolicationComment(for: operandAddress) {
            comments.append(comment)
        }

        var instructionText = instruction.mnemonic
        if !operandText.isEmpty {
            instructionText = instructionText.padding(toLength: max(Self.operandColumn, instructionText.count + 1), withPad: " ", startingAt: 0) + operandText
        }
        var uniqueComments: [String] = []
        for comment in comments where !uniqueComments.contains(comment) {
            uniqueComments.append(comment)
        }
        if !uniqueComments.isEmpty {
            instructionText = instructionText.padding(toLength: max(Self.commentColumn, instructionText.count + 1), withPad: " ", startingAt: 0)
                + "; " + uniqueComments.joined(separator: "; ")
        }
        return Self.hexadecimal(instruction.address) + "  " + instructionText
    }

    /// `operandText` with the target immediate at its end — `#0x1234`, or a
    /// bare `0x1234` after a space — replaced; `nil` when it does not end
    /// with the target, so that a replacement never prints a wrong operand.
    private static func replacingTrailingImmediate(of operandText: String, address: UInt64, with replacement: String) -> String? {
        let immediate = hexadecimal(address)
        for writtenImmediate in ["#" + immediate, immediate] {
            if operandText == writtenImmediate { return replacement }
            if operandText.hasSuffix(" " + writtenImmediate) { return operandText.dropLast(writtenImmediate.count) + replacement }
        }
        return nil
    }

    // MARK: - Targets

    /// What a branch's or a call's target is printed as; `nil` when the
    /// address says nothing a name would: a target no image maps, a selector
    /// stub's send, a trampoline nobody recognized.
    private func targetReplacement(for operandAddress: OperandAddress) -> String? {
        if let target = operandAddress.function {
            let offset = operandAddress.address - target.location.address
            if target.location == disassembly.function.location {
                return "+" + Self.hexadecimal(offset)
            }
            guard let name = target.name else { return Self.hexadecimal(operandAddress.address) }
            return displayName(of: name) + Self.offsetSuffix(offset)
        }
        switch operandAddress.symbolication.meaning {
        case .function(let start, let name, let offset):
            return name.map { displaySymbolName($0) + Self.offsetSuffix(offset) } ?? Self.hexadecimal(start.address + offset)
        case .stub(_, .function(let location)):
            return functionName(at: location)
        case .stub(_, .importedSymbol(let name)):
            return name
        case .stub(_, .messageSend(let selector, _)):
            // A selector stub, named as the linker names it.
            return "_objc_msgSend$" + selector
        case .symbol(let name, let offset):
            return displaySymbolName(name) + Self.offsetSuffix(offset)
        default:
            return nil
        }
    }

    /// The name of the function holding `location`, with the offset into
    /// it; the address when nothing names it.
    private func functionName(at location: CodeLocation) -> String {
        guard let function = disassembly.referencedFunctions[location], let name = function.name else {
            return Self.hexadecimal(location.address)
        }
        return displayName(of: name) + Self.offsetSuffix(location.address - function.location.address)
    }

    // MARK: - Comments

    /// A reference's comment; `nil` for one that adds nothing — a call the
    /// operand text already names, a target nothing recognized.
    private func comment(for reference: CodeReference, on instruction: DisassembledInstruction, namesTarget: Bool) -> String? {
        switch reference.target {
        case .function(let location):
            return comment(forReferenceNamed: functionName(at: location), reference: reference, namesTarget: namesTarget)
        case .importedSymbol(let name):
            return comment(forReferenceNamed: name, reference: reference, namesTarget: namesTarget)
        case .messageSend(let selector, let receiver):
            switch receiver {
            case .classLiteral(let className):
                return "+[\(className) \(selector)]"
            case .methodReceiver:
                if let method = sendingMethod() {
                    return "\(method.isClassMethod ? "+" : "-")[\(method.className) \(selector)]"
                }
                return "-[? \(selector)]"
            case .unknown:
                return "-[? \(selector)]"
            }
        case .superMessageSend(let selector, let className):
            let sign = sendingMethod()?.isClassMethod == true ? "+" : "-"
            return "\(sign)[super \(selector)]" + (className.map { " above \($0)" } ?? "")
        case .indirect(let evidence):
            return Self.comment(for: evidence)
        case .unrecognized:
            return nil
        default:
            return comment(for: reference.target, slotKind: slotKind(of: instruction.operandAddress))
        }
    }

    /// A reference to a function or an imported symbol: nothing for a call
    /// the operand text names, the name for one it does not — a call
    /// through a register — and the name of what is held for a slot read,
    /// `&` and the name for an address taken.
    private func comment(forReferenceNamed name: String, reference: CodeReference, namesTarget: Bool) -> String? {
        switch reference.kind {
        case .call, .tailCall:
            return namesTarget ? nil : name
        case .reference:
            return reference.route == .pointerSlot ? "slot -> " + name : "&" + name
        }
    }

    /// The comment for what a target is, where the target itself says it:
    /// a selector, a class, an instance variable, a Swift type, a string.
    /// `slotKind` is the kind of slot the instruction read it from, if any.
    private func comment(for target: CodeReferenceTarget, slotKind: AddressSymbolication.PointerSlotKind?) -> String? {
        switch target {
        case .function(let location):
            return functionName(at: location)
        case .importedSymbol(let name):
            return name
        case .messageSend(let selector, _):
            return "-[? \(selector)]"
        case .superMessageSend(let selector, let className):
            return "-[super \(selector)]" + (className.map { " above \($0)" } ?? "")
        case .selector(let selector):
            return "selector " + Self.quoted(selector)
        case .objectiveCClass(let name, _):
            return "class \(name)" + (slotKind == .globalOffsetTable ? " (GOT slot)" : "")
        case .objectiveCInstanceVariable(let className, let name):
            return "ivar \(className).\(name)"
        case .swiftType, .swiftTypeName:
            return "type " + swiftTypeNames(of: target)
        case .cString(let characters):
            return Self.quoted(characters)
        case .constantString(let characters):
            return "@" + Self.quoted(characters)
        case .indirect(let evidence):
            return Self.comment(for: evidence)
        case .unrecognized:
            return nil
        }
    }

    /// The comment an operand address earns from its symbolication alone,
    /// when no reference explained it.
    private func symbolicationComment(for operandAddress: OperandAddress) -> String? {
        let comment: String?
        switch operandAddress.symbolication.meaning {
        case .function(let start, let name, let offset):
            let functionName = operandAddress.function?.name.map { displayName(of: $0) + Self.offsetSuffix(offset) }
                ?? name.map { displaySymbolName($0) + Self.offsetSuffix(offset) }
                ?? Self.hexadecimal(start.address + offset)
            comment = operandAddress.role == .materialized ? "&" + functionName : functionName
        case .stub(_, let target):
            comment = self.comment(for: target, slotKind: nil).map { "stub -> " + $0 }
        case .pointerSlot(let kind, let target):
            switch target {
            case .function, .importedSymbol:
                comment = self.comment(for: target, slotKind: kind).map { "slot -> " + $0 }
            case .cString(let name) where kind == .protocolReference:
                comment = "protocol " + name
            case .unrecognized(let address):
                comment = "slot -> " + Self.hexadecimal(address)
            default:
                comment = self.comment(for: target, slotKind: kind)
            }
        case .cString(let characters):
            comment = operandAddress.symbolication.sectionName == "__objc_methname" ? "selector " + Self.quoted(characters) : Self.quoted(characters)
        case .constantString(let characters):
            comment = "@" + Self.quoted(characters)
        case .symbol(let name, let offset):
            comment = displaySymbolName(name) + Self.offsetSuffix(offset)
        case .data:
            comment = nil
        case .unmapped:
            comment = "unmapped"
        }
        guard operandAddress.role == .store else { return comment }
        return "store " + (comment ?? Self.hexadecimal(operandAddress.address))
    }

    private func slotKind(of operandAddress: OperandAddress?) -> AddressSymbolication.PointerSlotKind? {
        if case .pointerSlot(let kind, _)? = operandAddress?.symbolication.meaning { kind } else { nil }
    }

    private static func comment(for evidence: IndirectCallEvidence) -> String {
        var facts: [String] = []
        if let tableOffset = evidence.tableOffset {
            facts.append("offset " + (tableOffset < 0 ? "-" + hexadecimal(tableOffset.magnitude) : hexadecimal(UInt64(tableOffset))))
        }
        if let constant = evidence.pointerAuthenticationConstant {
            facts.append("discriminator " + hexadecimal(UInt64(constant)))
        }
        if evidence.isAddressBlended {
            facts.append("address-blended")
        }
        return facts.isEmpty ? "indirect" : "indirect: " + facts.joined(separator: ", ")
    }

    /// The Objective-C method this function is — by its method-list name or
    /// its symbol — for naming what a send to its own receiver reaches.
    private func sendingMethod() -> (className: String, isClassMethod: Bool)? {
        switch disassembly.function.name {
        case .objectiveCMethod(let className, _, let isClassMethod)?:
            return (className, isClassMethod)
        case .symbol(let symbol)?:
            guard let sign = symbol.first, sign == "-" || sign == "+",
                  symbol.dropFirst().first == "[",
                  let classEnd = symbol.firstIndex(where: { $0 == " " || $0 == "(" })
            else { return nil }
            let className = symbol[symbol.index(symbol.startIndex, offsetBy: 2)..<classEnd]
            return className.isEmpty ? nil : (String(className), sign == "+")
        default:
            return nil
        }
    }

    // MARK: - Names

    private func displayName(of name: CodeFunction.Name) -> String {
        switch name {
        case .symbol(let symbol): displaySymbolName(symbol)
        case .objectiveCMethod: name.spelling
        case .swiftMetadata(let mangledName): displaySymbolName(mangledName)
        }
    }

    /// A symbol as the text spells it: a Swift name demangled — unless the
    /// mangled spelling was asked for, or it does not demangle — and any
    /// other name as it is.
    private func displaySymbolName(_ symbol: String) -> String {
        guard spelling == .demangled, symbol.hasPrefix("$s") || symbol.hasPrefix("_$s") else { return symbol }
        if let displayName = displayNamesBySymbol[symbol] { return displayName }
        let displayName = (try? demangleAsNodeTransient(symbol))?.print(using: Self.demangleOptions) ?? symbol
        displayNamesBySymbol[symbol] = displayName
        return displayName
    }

    /// The types a Swift type target names, demangled or as their nominal
    /// manglings; where the target is when they are not known.
    private func swiftTypeNames(of target: CodeReferenceTarget) -> String {
        if let keys = disassembly.referencedSwiftTypeKeys[target] {
            return keys.map { key in
                guard spelling == .demangled else { return key }
                let displayName = displaySymbolName("$s" + key + "D")
                return displayName == "$s" + key + "D" ? key : displayName
            }.joined(separator: ", ")
        }
        switch target {
        case .swiftType(let descriptor):
            return "at " + Self.hexadecimal(descriptor.address)
        case .swiftTypeName(.mangledName(let location, _)):
            return "name at " + Self.hexadecimal(location.address)
        case .swiftTypeName(.accessorSymbol(let symbol)):
            return displaySymbolName(symbol)
        default:
            return "?"
        }
    }

    // MARK: - Spelling

    private static func hexadecimal(_ value: UInt64) -> String {
        "0x" + String(value, radix: 16)
    }

    private static func offsetSuffix(_ offset: UInt64) -> String {
        offset == 0 ? "" : "+" + hexadecimal(offset)
    }

    /// `characters` in double quotes, the quotes, backslashes and control
    /// characters in them escaped, cut after the first
    /// ``maximumQuotedCharacterCount`` characters with `…`.
    private static func quoted(_ characters: String) -> String {
        let isCut = characters.count > maximumQuotedCharacterCount
        var quoted = "\""
        for character in characters.prefix(maximumQuotedCharacterCount).unicodeScalars {
            switch character {
            case "\"": quoted += "\\\""
            case "\\": quoted += "\\\\"
            case "\n": quoted += "\\n"
            case "\r": quoted += "\\r"
            case "\t": quoted += "\\t"
            case _ where character.properties.generalCategory == .control:
                quoted += "\\u{" + String(character.value, radix: 16) + "}"
            default:
                quoted.unicodeScalars.append(character)
            }
        }
        return quoted + (isCut ? "…" : "") + "\""
    }
}

extension OperandAddress.Role {
    /// Whether the instruction goes to the address — a branch or a call —
    /// rather than reading, writing or building it.
    fileprivate var goesToTarget: Bool {
        switch self {
        case .branchTarget, .callTarget: true
        case .materialized, .load, .store, .literalLoad: false
        }
    }
}
