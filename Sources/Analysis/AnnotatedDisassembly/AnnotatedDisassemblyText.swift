import Foundation
@_spi(Internals) import MachOCodeReferences
@_spi(Internals) import ObjCCodeReferences
import CrossReferenceAnalysis

extension FunctionDisassembly {
    /// The function as text an agent or a person reads: a header naming the
    /// function, its image, start and size, then one line per instruction.
    ///
    /// Capstone's operand text is printed as it is, every address in it
    /// included; names go into a comment at the end of the line. A branch's
    /// or a call's target is named first: the function it lands in
    /// (`name+0x10` past its first instruction), or where a stub's chain
    /// ends. A target in this function, or in a function nothing names, has
    /// nothing to add to its address. Every other address an instruction
    /// makes — a class, a slot, a selector, a string, a variable — is
    /// explained in the comment too, and so is what the cross-reference scan
    /// recorded there, which knows the language: a message send names its
    /// method.
    ///
    /// The header of a function nothing names says so; given `context` —
    /// what ``CrossReferenceAnalyzer/unnamedFunctionContexts(inImageAt:)``
    /// found for it — it also says who calls it and where its address is
    /// taken, as ``UnnamedFunctionContext/summary(swiftSymbols:)`` spells it.
    /// Finding that takes a scan of the whole image, so the disassembly does
    /// not carry it.
    ///
    /// `style` lays the lines out: in aligned columns, each starting with
    /// its instruction's address (``AnnotatedTextStyle/aligned``), or
    /// compactly, each starting with its offset into the function
    /// (``AnnotatedTextStyle/compact``). The header is the same in both,
    /// and so is every name but a selector stub's, which the compact style
    /// leaves to the method the stub sends to.
    ///
    /// Demangling runs on the calling thread.
    public func annotatedText(
        swiftSymbols spelling: SwiftSymbolSpelling = .demangled,
        style: AnnotatedTextStyle = .aligned,
        context: UnnamedFunctionContext? = nil
    ) -> String {
        let renderer = AnnotatedDisassemblyRenderer(disassembly: self, spelling: spelling, style: style, context: context)
        return renderer.text()
    }

    /// How ``annotatedText(swiftSymbols:style:context:)`` lays out a line.
    public enum AnnotatedTextStyle: Sendable, Hashable {
        /// Every line starts with its instruction's address, the mnemonic,
        /// the operands and the comment start in aligned columns, and the
        /// operand text is Capstone's, unchanged.
        case aligned
        /// Every line starts with its instruction's offset into the function
        /// (`+0x1c`), one space between the fields. A branch to an
        /// instruction of this function goes to that offset; a target
        /// outside it keeps its address. A message send's comment names the
        /// method alone, without the `_objc_msgSend$<selector>` stub that
        /// sends it. Every other name the aligned style prints is still there.
        case compact
    }
}

/// Renders one ``FunctionDisassembly`` as annotated text, remembering the
/// names it demangled.
private final class AnnotatedDisassemblyRenderer {
    /// Where a line's comment starts, counted from its mnemonic.
    private static let commentColumn = 32
    /// Where a line's operands start, counted from its mnemonic.
    private static let operandColumn = 6
    /// The longest string a comment quotes whole.
    private static let maximumWholeQuotedCharacterCount = 120
    /// How many characters of a longer string a comment keeps before the
    /// cut, and after it: the head says what the string is, the tail is
    /// where a path keeps its file name.
    private static let quotedHeadCharacterCount = 80
    private static let quotedTailCharacterCount = 40

    private let disassembly: FunctionDisassembly
    private let spelling: SwiftSymbolSpelling
    private let style: FunctionDisassembly.AnnotatedTextStyle
    private let context: UnnamedFunctionContext?
    private let speller: DisplayNameSpeller

    init(disassembly: FunctionDisassembly, spelling: SwiftSymbolSpelling, style: FunctionDisassembly.AnnotatedTextStyle, context: UnnamedFunctionContext?) {
        self.disassembly = disassembly
        self.spelling = spelling
        self.style = style
        self.context = context
        self.speller = DisplayNameSpeller(spelling: spelling)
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
            let summary = context.map { "; " + $0.summary(spelledBy: speller) } ?? ""
            return "\(start)  \(imageName)  \(size)  (no name\(summary))"
        }
        let source = switch name {
        case .symbol: "symbol"
        case .objectiveCMethod: "ObjC method table"
        case .swiftMetadata: "Swift metadata"
        }
        return "\(displayName(of: name))  \(imageName)  \(start)  \(size)  (\(source))"
    }

    private func line(for instruction: DisassembledInstruction) -> String {
        let operandText = instruction.operandText
        var comments: [String] = []
        // Whether the line already says where the branch or call goes — its
        // address in the operand text, its name in a comment — so that a
        // reference saying the same is left out.
        var namesTarget = false

        if let operandAddress = instruction.operandAddress, operandAddress.role.goesToTarget {
            switch targetNaming(for: operandAddress) {
            case .shownByAddress:
                namesTarget = true
            case .named(let name):
                comments.append(name)
                namesTarget = true
            case .unexplained:
                break
            }
        }

        let referenceComments = instruction.references.compactMap { comment(for: $0, on: instruction, namesTarget: namesTarget) }
        comments += referenceComments
        if referenceComments.isEmpty, !namesTarget, let operandAddress = instruction.operandAddress,
           let comment = symbolicationComment(for: operandAddress) {
            comments.append(comment)
        }

        if style == .compact {
            comments = Self.droppingRepeatedSendStub(comments)
        }
        comments += positionNotes(for: instruction)
        var uniqueComments: [String] = []
        for comment in comments where !uniqueComments.contains(comment) {
            uniqueComments.append(comment)
        }

        switch style {
        case .aligned:
            var instructionText = instruction.mnemonic
            if !operandText.isEmpty {
                instructionText = instructionText.padding(toLength: max(Self.operandColumn, instructionText.count + 1), withPad: " ", startingAt: 0) + operandText
            }
            if !uniqueComments.isEmpty {
                instructionText = instructionText.padding(toLength: max(Self.commentColumn, instructionText.count + 1), withPad: " ", startingAt: 0)
                    + "; " + uniqueComments.joined(separator: "; ")
            }
            return Self.hexadecimal(instruction.address) + "  " + instructionText
        case .compact:
            var compactLine = position(of: instruction.address) + " " + instruction.mnemonic
            if !operandText.isEmpty {
                compactLine += " " + inFunctionBranchOperand(of: instruction)
            }
            if !uniqueComments.isEmpty {
                compactLine += " ; " + uniqueComments.joined(separator: "; ")
            }
            return compactLine
        }
    }

    // MARK: - Where a line is reached from

    /// The in-function branches reaching each instruction, by target, in
    /// address order: a `b`, `b.cond`, `cbz` / `cbnz` or `tbz` / `tbnz`
    /// whose target lies in this function. A call is no branch, and falling
    /// through from the line before reaches no line by a branch.
    private lazy var branchSourcesByTarget: [UInt64: [UInt64]] = {
        var sources: [UInt64: [UInt64]] = [:]
        for instruction in disassembly.instructions {
            guard let operandAddress = instruction.operandAddress, operandAddress.role == .branchTarget, liesInFunction(operandAddress.address) else { continue }
            sources[operandAddress.address, default: []].append(instruction.address)
        }
        return sources
    }()

    private lazy var exceptionRangesByStart: [UInt64: [ExceptionRange]] = Dictionary(grouping: disassembly.exceptionRanges, by: \.addresses.lowerBound)
    private lazy var exceptionRangesByLandingPad: [UInt64: [ExceptionRange]] = Dictionary(grouping: disassembly.exceptionRanges, by: \.landingPad)

    /// What the line's position says, after what its operands say: the
    /// exception ranges landing at it, the range it starts, and the
    /// branches reaching it.
    private func positionNotes(for instruction: DisassembledInstruction) -> [String] {
        var notes: [String] = []
        if let ranges = exceptionRangesByLandingPad[instruction.address] {
            notes += landingPadNotes(for: ranges)
        }
        for range in exceptionRangesByStart[instruction.address] ?? [] {
            notes.append("try until " + spell(rangeEnd: range.addresses.upperBound) + " -> landing pad " + spell(address: range.landingPad))
        }
        if let sources = branchSourcesByTarget[instruction.address] {
            notes.append("from " + sources.map { spell(address: $0) }.joined(separator: ", "))
        }
        return notes
    }

    /// `landing pad for A..<B, C..<D: catch all` — one note for each run of
    /// ranges, in table order, that the pad handles alike.
    private func landingPadNotes(for ranges: [ExceptionRange]) -> [String] {
        var groups: [(ranges: [ExceptionRange], handlers: [ExceptionHandler])] = []
        for range in ranges {
            if let last = groups.indices.last, groups[last].handlers == range.handlers {
                groups[last].ranges.append(range)
            } else {
                groups.append(([range], range.handlers))
            }
        }
        return groups.map { group in
            let spelledRanges = group.ranges.map { spell(address: $0.addresses.lowerBound) + "..<" + spell(rangeEnd: $0.addresses.upperBound) }
            return "landing pad for " + spelledRanges.joined(separator: ", ") + ": " + group.handlers.map(handlerName(of:)).joined(separator: ", ")
        }
    }

    private func handlerName(of handler: ExceptionHandler) -> String {
        switch handler {
        case .cleanup: "cleanup"
        case .catchAll: "catch all"
        case .catching(let type): "catch " + typeName(of: type)
        case .exceptionSpecification: "exception specification"
        }
    }

    /// The name of the type a handler catches: an Objective-C class's
    /// exception record (`_OBJC_EHTYPE_$_NSException`) by the class, `id`'s
    /// by `id`, anything else by its symbol as this text spells symbols —
    /// C++ type information stays mangled, like every C++ name here — and
    /// an address nothing names by that address.
    private func typeName(of type: ExceptionType) -> String {
        let symbol: String? = switch type.symbolication.meaning {
        case .pointerSlot(_, .importedSymbol(let name)): name
        case .symbol(let name, 0): name
        default: nil
        }
        guard let symbol else { return Self.hexadecimal(type.address) }
        let classRecordPrefix = "_OBJC_EHTYPE_$_"
        if symbol.hasPrefix(classRecordPrefix) { return String(symbol.dropFirst(classRecordPrefix.count)) }
        if symbol == "_OBJC_EHTYPE_id" { return "id" }
        return displaySymbolName(symbol)
    }

    /// An instruction's address a note names — a landing pad, a branch, a
    /// range's start: in this function as the style spells a position
    /// there; anywhere else — the address the function ends at included,
    /// the next function's first instruction — as the address, with the
    /// function holding it when one is known.
    private func spell(address: UInt64) -> String {
        guard liesInFunction(address) else { return spell(outsideAddress: address) }
        return style == .compact ? position(of: address) : Self.hexadecimal(address)
    }

    /// A range's end, which may be the address the function ends at: there
    /// it is the end of this function, spelled as a position.
    private func spell(rangeEnd address: UInt64) -> String {
        let start = disassembly.function.location.address
        guard address >= start, address - start <= UInt64(max(disassembly.function.size, 0)) else { return spell(outsideAddress: address) }
        return style == .compact ? position(of: address) : Self.hexadecimal(address)
    }

    private func spell(outsideAddress address: UInt64) -> String {
        let location = CodeLocation(imageIndex: disassembly.function.location.imageIndex, address: address)
        guard disassembly.referencedFunctions[location] != nil else { return Self.hexadecimal(address) }
        return Self.hexadecimal(address) + " (" + functionName(at: location) + ")"
    }

    // MARK: - Compact style

    /// Where an instruction of this function is, as the compact style
    /// spells it: its offset from the function's start, `+0x1c`. An address
    /// before the start — which only a model built by hand can hold — keeps
    /// its address.
    private func position(of address: UInt64) -> String {
        let start = disassembly.function.location.address
        guard address >= start else { return Self.hexadecimal(address) }
        return "+" + Self.hexadecimal(address - start)
    }

    /// Whether `address` lies in this function: `[start, start + size)`.
    private func liesInFunction(_ address: UInt64) -> Bool {
        let start = disassembly.function.location.address
        return address >= start && address - start < UInt64(max(disassembly.function.size, 0))
    }

    /// The operand text of a branch or a call to an instruction of this
    /// function, the target's address in it rewritten to the target's
    /// offset (`cbz x0, +0x40`). Any other operand text — a target outside
    /// the function, a page `adrp` builds, an immediate — is Capstone's,
    /// unchanged, and so is a text in which no `0x…` token spells the
    /// target's address.
    private func inFunctionBranchOperand(of instruction: DisassembledInstruction) -> String {
        let operandText = instruction.operandText
        guard let operandAddress = instruction.operandAddress, operandAddress.role.goesToTarget,
              liesInFunction(operandAddress.address)
        else { return operandText }
        guard let tokenRange = Self.hexadecimalTokenRange(spelling: operandAddress.address, in: operandText) else { return operandText }
        return operandText.replacingCharacters(in: tokenRange, with: position(of: operandAddress.address))
    }

    /// The range of the first `0x…` token in `text` whose value is `value`;
    /// a token is the whole run of hexadecimal digits after `0x`, not
    /// preceded by a letter, a digit or `_`.
    private static func hexadecimalTokenRange(spelling value: UInt64, in text: String) -> Range<String.Index>? {
        var searchStart = text.startIndex
        while let prefixRange = text.range(of: "0x", range: searchStart..<text.endIndex) {
            searchStart = prefixRange.upperBound
            if prefixRange.lowerBound > text.startIndex {
                let preceding = text[text.index(before: prefixRange.lowerBound)]
                if preceding.isLetter || preceding.isNumber || preceding == "_" { continue }
            }
            let digitsEnd = text[prefixRange.upperBound...].firstIndex { !$0.isHexDigit } ?? text.endIndex
            guard digitsEnd > prefixRange.upperBound else { continue }
            if UInt64(text[prefixRange.upperBound..<digitsEnd], radix: 16) == value {
                return prefixRange.lowerBound..<digitsEnd
            }
            searchStart = digitsEnd
        }
        return nil
    }

    /// `comments` without a leading `_objc_msgSend$<selector>` stub name
    /// when a later comment names a method of that selector — `-[X sel]`,
    /// `+[X sel]`, `-[? sel]` — which says everything the stub's name does.
    /// A send nothing recognized keeps the stub's name.
    private static func droppingRepeatedSendStub(_ comments: [String]) -> [String] {
        let stubPrefix = "_objc_msgSend$"
        guard let first = comments.first, first.hasPrefix(stubPrefix) else { return comments }
        let selector = first.dropFirst(stubPrefix.count)
        guard !selector.isEmpty else { return comments }
        let methodSuffix = " " + selector + "]"
        let namesTheMethod = comments.dropFirst().contains { comment in
            (comment.hasPrefix("-[") || comment.hasPrefix("+[")) && comment.hasSuffix(methodSuffix)
        }
        return namesTheMethod ? Array(comments.dropFirst()) : comments
    }

    // MARK: - Targets

    /// What a branch's or a call's line says of its target, besides the
    /// address the operand text prints.
    private enum TargetNaming {
        /// The address is all there is to say: a target in this function, or
        /// in a function nothing names — an address `functions` and
        /// `refs --function` take.
        case shownByAddress
        /// The name the comment gives the target.
        case named(String)
        /// Nothing names it: a target no image maps, a trampoline nobody
        /// recognized. What the address is goes into the comment, as for any
        /// other address.
        case unexplained
    }

    /// The comment naming a branch's or a call's target: the function it
    /// lands in (`name+0x10` past its first instruction), or where a stub's
    /// chain ends.
    private func targetNaming(for operandAddress: OperandAddress) -> TargetNaming {
        // A model built by hand may name a function starting past the
        // target: the target is in no function then.
        if let target = operandAddress.function, operandAddress.address >= target.location.address {
            guard target.location != disassembly.function.location, let name = target.name else { return .shownByAddress }
            return .named(displayName(of: name) + Self.offsetSuffix(operandAddress.address - target.location.address))
        }
        switch operandAddress.symbolication.meaning {
        case .function(_, let name, let offset):
            return name.map { .named(displaySymbolName($0) + Self.offsetSuffix(offset)) } ?? .shownByAddress
        case .stub(_, .function(let location)):
            // A stub's address is in the operand text; where it leads is not,
            // named or not.
            return .named(functionName(at: location))
        case .stub(_, .importedSymbol(let name)):
            return .named(displaySymbolName(name))
        case .stub(_, .messageSend(let selector, _)):
            // A selector stub, named as the linker names it.
            return .named("_objc_msgSend$" + selector)
        case .symbol(let name, let offset):
            return .named(displaySymbolName(name) + Self.offsetSuffix(offset))
        default:
            return .unexplained
        }
    }

    /// The name of the function holding `location`, with the offset into
    /// it; the address when nothing names it.
    private func functionName(at location: CodeLocation) -> String {
        guard let function = disassembly.referencedFunctions[location], let name = function.name, location.address >= function.location.address else {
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
            return comment(forReferenceNamed: displaySymbolName(name), reference: reference, namesTarget: namesTarget)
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
            if namesTarget, callsMetadataAccessor(ofTheOneTypeOf: reference.target, on: instruction) { return nil }
            return comment(for: reference.target, slotKind: slotKind(of: instruction.operandAddress))
        }
    }

    /// Whether the instruction calls the metadata accessor of the one Swift
    /// type `target` names — `$s<type>Ma`, which the line already names as
    /// `type metadata accessor for <type>`. A reference naming more than
    /// that type still adds something, as does one at a call to the runtime
    /// (`swift_getTypeByMangledNameInContext`).
    private func callsMetadataAccessor(ofTheOneTypeOf target: CodeReferenceTarget, on instruction: DisassembledInstruction) -> Bool {
        guard let keys = disassembly.referencedSwiftTypeKeys[target], keys.count == 1,
              let operandAddress = instruction.operandAddress,
              let calleeSymbol = calleeSymbol(of: operandAddress)
        else { return false }
        let accessorSymbol = "$s" + keys[0] + "Ma"
        return calleeSymbol == accessorSymbol || calleeSymbol == "_" + accessorSymbol
    }

    /// The symbol a call lands on, as the binary spells it: the function
    /// starting at the target, or where a stub's chain ends.
    private func calleeSymbol(of operandAddress: OperandAddress) -> String? {
        func symbol(of name: CodeFunction.Name?) -> String? {
            switch name {
            case .symbol(let symbol)?: symbol
            case .swiftMetadata(let mangledName)?: mangledName
            default: nil
            }
        }
        if let target = operandAddress.function {
            return operandAddress.address == target.location.address ? symbol(of: target.name) : nil
        }
        switch operandAddress.symbolication.meaning {
        case .function(_, let name, let offset) where offset == 0:
            return name
        case .stub(_, .function(let location)):
            guard let function = disassembly.referencedFunctions[location], function.location == location else { return nil }
            return symbol(of: function.name)
        case .stub(_, .importedSymbol(let name)):
            return name
        case .symbol(let name, let offset) where offset == 0:
            return name
        default:
            return nil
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
            return displaySymbolName(name)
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
            comment = operandAddress.symbolication.liesAmongSelectorStrings ? "selector " + Self.quoted(characters) : Self.quoted(characters)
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
        speller.displayName(of: name)
    }

    private func displaySymbolName(_ symbol: String) -> String {
        speller.displayName(ofSymbol: symbol)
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
    /// characters in them escaped: whole up to
    /// ``maximumWholeQuotedCharacterCount`` characters, and longer ones cut
    /// to their first ``quotedHeadCharacterCount`` and last
    /// ``quotedTailCharacterCount`` around a `…`.
    private static func quoted(_ characters: String) -> String {
        guard characters.count > maximumWholeQuotedCharacterCount else {
            return "\"" + escaped(Substring(characters)) + "\""
        }
        return "\"" + escaped(characters.prefix(quotedHeadCharacterCount)) + "…" + escaped(characters.suffix(quotedTailCharacterCount)) + "\""
    }

    private static func escaped(_ characters: Substring) -> String {
        var escaped = ""
        for character in characters.unicodeScalars {
            switch character {
            case "\"": escaped += "\\\""
            case "\\": escaped += "\\\\"
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            case _ where character.properties.generalCategory == .control:
                escaped += "\\u{" + String(character.value, radix: 16) + "}"
            default:
                escaped.unicodeScalars.append(character)
            }
        }
        return escaped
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
