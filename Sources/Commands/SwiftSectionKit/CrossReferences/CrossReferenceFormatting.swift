import Foundation
import CrossReferenceAnalysis

/// A JSON value of a `refs` or `symbolicate` document. Addresses are always
/// hexadecimal strings, never numbers: a client parsing JSON numbers as
/// doubles loses the low bits of a 64-bit address.
enum CrossReferenceJSONValue: Encodable, Sendable, Hashable {
    case string(String)
    case integer(Int)
    case bool(Bool)
    case array([CrossReferenceJSONValue])
    case object([String: CrossReferenceJSONValue])
    case null

    static func address(_ value: UInt64) -> CrossReferenceJSONValue {
        .string(CrossReferenceFormatting.hexadecimal(value))
    }

    static func optionalString(_ value: String?) -> CrossReferenceJSONValue {
        value.map { .string($0) } ?? .null
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .array(let values): try container.encode(values)
        case .object(let members): try container.encode(members)
        case .null: try container.encodeNil()
        }
    }

    /// The document's bytes: indented, keys sorted, so that two runs over the
    /// same input print the same bytes.
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// How `refs` and `symbolicate` spell what they report, as text and as JSON.
/// The JSON names are a contract: renaming one is a breaking change of the
/// command line.
enum CrossReferenceFormatting {
    static func hexadecimal(_ value: UInt64) -> String {
        "0x" + String(value, radix: 16)
    }

    /// An image's file name, which the text rows show for its path.
    static func imageName(ofPath path: String) -> String {
        (path as NSString).lastPathComponent
    }

    static func name(of kind: CodeReferenceKind) -> String {
        switch kind {
        case .call: "call"
        case .tailCall: "tailCall"
        case .reference: "reference"
        }
    }

    static func name(of route: CodeReferenceRoute) -> String {
        switch route {
        case .direct: "direct"
        case .imageStub: "imageStub"
        case .stubIsland: "stubIsland"
        case .cacheSharedStub: "cacheSharedStub"
        case .pointerSlot: "pointerSlot"
        case .addressMaterialization: "addressMaterialization"
        case .literalLoad: "literalLoad"
        case .indirect: "indirect"
        }
    }

    static func name(of slotKind: AddressSymbolication.PointerSlotKind) -> String {
        switch slotKind {
        case .globalOffsetTable: "globalOffsetTable"
        case .selectorReference: "selectorReference"
        case .classReference: "classReference"
        case .superclassReference: "superclassReference"
        case .protocolReference: "protocolReference"
        case .instanceVariableOffset: "instanceVariableOffset"
        }
    }

    /// What a name came from, as `functions` and `disassemble` say it. The
    /// function model does not tell the symbol table from the export trie:
    /// both are `symbol`.
    static func nameSource(of name: CodeFunction.Name?) -> String? {
        switch name {
        case .symbol: "symbol"
        case .objectiveCMethod: "objc"
        case .swiftMetadata: "swift"
        case nil: nil
        }
    }

    /// `0x3f00 (libA.dylib), 0x3f80 (libA.dylib)`: the functions a name did
    /// not pick alone.
    static func candidateList(_ candidates: [CrossReferenceRequestError.FunctionCandidate]) -> String {
        candidates.map { "\(hexadecimal($0.address)) (\(imageName(ofPath: $0.imagePath)))" }.joined(separator: ", ")
    }

    /// A function as `functions` lists it and `disassemble` heads it: where
    /// it is, its size, its name as the image spells it and as printed,
    /// where the name came from, and — for a function nothing names — its
    /// context, `null` for a named one.
    static func functionJSON(
        _ function: CodeFunction,
        imagePath: String,
        displayName: String?,
        context: UnnamedFunctionContext?,
        swiftSymbols spelling: SwiftSymbolSpelling
    ) -> CrossReferenceJSONValue {
        .object([
            "image": .string(imagePath),
            "address": .address(function.location.address),
            "size": .integer(function.size),
            "name": .optionalString(function.name?.spelling),
            "nameSource": .optionalString(nameSource(of: function.name)),
            "displayName": .optionalString(displayName),
            "context": context.map { context in
                .object([
                    "summary": .string(context.summary(swiftSymbols: spelling)),
                    "callers": .array(context.callers.map { functionReferenceJSON($0, swiftSymbols: spelling) }),
                    "addressTakers": .array(context.addressTakers.map { functionReferenceJSON($0, swiftSymbols: spelling) }),
                ])
            } ?? .null,
        ])
    }

    /// A caller or an address taker: where it starts, and its name as the
    /// image spells it and as printed — as a function row has them, both
    /// `null` for a function nothing names.
    private static func functionReferenceJSON(_ function: CodeFunction, swiftSymbols spelling: SwiftSymbolSpelling) -> CrossReferenceJSONValue {
        .object([
            "address": .address(function.location.address),
            "name": .optionalString(function.name?.spelling),
            "displayName": .optionalString(function.name?.displayName(swiftSymbols: spelling)),
        ])
    }

    /// `characters` in double quotes, with the characters that would break a
    /// line escaped.
    static func quoted(_ characters: String) -> String {
        var quoted = "\""
        for character in characters.unicodeScalars {
            switch character {
            case "\"": quoted += "\\\""
            case "\\": quoted += "\\\\"
            case "\n": quoted += "\\n"
            case "\r": quoted += "\\r"
            case "\t": quoted += "\\t"
            default: quoted.unicodeScalars.append(character)
            }
        }
        return quoted + "\""
    }
}

/// Names what references point at, for one request: the functions are looked
/// up in one pass over their images (``prepareFunctions(at:)``), the Swift
/// types as they come.
final class CrossReferenceTargetNaming {
    let analyzer: CrossReferenceAnalyzer
    private var functionsByLocation: [CodeLocation: CodeFunction] = [:]
    private var swiftTypeKeysByLocation: [CodeLocation: String?] = [:]

    init(analyzer: CrossReferenceAnalyzer) {
        self.analyzer = analyzer
    }

    /// Looks up the functions at `locations` together, each image's function
    /// table built for the lookup and dropped.
    func prepareFunctions(at locations: some Sequence<CodeLocation>) {
        let missing = Set(locations).subtracting(functionsByLocation.keys)
        guard !missing.isEmpty else { return }
        functionsByLocation.merge(analyzer.functions(containing: missing)) { existing, _ in existing }
    }

    func function(at location: CodeLocation) -> CodeFunction? {
        if let function = functionsByLocation[location] { return function }
        prepareFunctions(at: [location])
        return functionsByLocation[location]
    }

    func imagePath(of location: CodeLocation) -> String {
        analyzer.imagePaths[location.imageIndex]
    }

    /// The name of the function at `location`, or its address when nothing
    /// names it — with the offset of `address` into it, when that is not its
    /// first instruction.
    func functionText(at location: CodeLocation, address: UInt64? = nil) -> String {
        let base = function(at: location)?.name?.spelling ?? CrossReferenceFormatting.hexadecimal(location.address)
        guard let address, address > location.address else { return base }
        return base + "+" + CrossReferenceFormatting.hexadecimal(address - location.address)
    }

    private func swiftTypeKey(at location: CodeLocation) -> String? {
        if let key = swiftTypeKeysByLocation[location] { return key }
        let key = analyzer.swiftTypeIdentity(ofDescriptorAt: location)?.key
        swiftTypeKeysByLocation[location] = key
        return key
    }

    private func locationJSON(_ location: CodeLocation) -> [String: CrossReferenceJSONValue] {
        ["image": .string(imagePath(of: location)), "address": .address(location.address)]
    }

    func json(_ target: CodeReferenceTarget) -> CrossReferenceJSONValue {
        switch target {
        case .function(let location):
            var members = locationJSON(location)
            members["name"] = .optionalString(function(at: location)?.name?.spelling)
            return .object(["function": .object(members)])
        case .importedSymbol(let name):
            return .object(["importedSymbol": .string(name)])
        case .messageSend(let selector, let receiver):
            var members: [String: CrossReferenceJSONValue] = ["selector": .string(selector)]
            switch receiver {
            case .methodReceiver: members["receiver"] = .string("methodReceiver")
            case .classLiteral(let className):
                members["receiver"] = .string("classLiteral")
                members["receiverClass"] = .string(className)
            case .unknown: members["receiver"] = .string("unknown")
            }
            return .object(["messageSend": .object(members)])
        case .superMessageSend(let selector, let className):
            return .object(["superMessageSend": .object(["selector": .string(selector), "class": .optionalString(className)])])
        case .swiftType(let descriptor):
            var members = locationJSON(descriptor)
            members["key"] = .optionalString(swiftTypeKey(at: descriptor))
            return .object(["swiftType": .object(members)])
        case .swiftTypeName(.mangledName(let location, let length)):
            var members = locationJSON(location)
            members["length"] = .integer(length)
            return .object(["swiftTypeName": .object(members)])
        case .swiftTypeName(.accessorSymbol(let symbol)):
            return .object(["swiftTypeName": .object(["accessorSymbol": .string(symbol)])])
        case .objectiveCClass(let name, let location):
            var members = locationJSON(location)
            members["name"] = .string(name)
            return .object(["objectiveCClass": .object(members)])
        case .objectiveCInstanceVariable(let className, let name):
            return .object(["instanceVariable": .object(["class": .string(className), "name": .string(name)])])
        case .selector(let selector):
            return .object(["selector": .string(selector)])
        case .cString(let characters):
            return .object(["cString": .string(characters)])
        case .constantString(let characters):
            return .object(["constantString": .string(characters)])
        case .indirect(let evidence):
            return .object(["indirect": .object([
                "tableOffset": evidence.tableOffset.map { .integer(Int($0)) } ?? .null,
                "pointerAuthenticationConstant": evidence.pointerAuthenticationConstant.map { .address(UInt64($0)) } ?? .null,
                "isAddressBlended": .bool(evidence.isAddressBlended),
            ])])
        case .unrecognized(let address):
            return .object(["unrecognized": .address(address)])
        }
    }

    /// A reference as `refs --json` reports it, and `disassemble --json`
    /// for each instruction: the referencing function — `functionName` as
    /// the image spells it — the instruction, the kind and route, and the
    /// target.
    func json(of reference: CodeReference, functionName: String?) -> CrossReferenceJSONValue {
        .object([
            "image": .string(imagePath(of: reference.function)),
            "function": .object(["address": .address(reference.function.address), "name": .optionalString(functionName)]),
            "site": .address(reference.instructionAddress),
            "kind": .string(CrossReferenceFormatting.name(of: reference.kind)),
            "route": .string(CrossReferenceFormatting.name(of: reference.route)),
            "target": json(reference.target),
            "isRuntimeHelperCall": .bool(reference.isRuntimeHelperCall),
        ])
    }

    /// What an address is, as `symbolicate --json` reports it, and
    /// `disassemble --json` for an operand address.
    func json(_ meaning: AddressSymbolication.Meaning) -> CrossReferenceJSONValue {
        switch meaning {
        case .function(let start, let name, let offset):
            return .object(["function": .object(["start": .address(start.address), "name": .optionalString(name), "offset": .address(offset)])])
        case .stub(let hops, let target):
            return .object(["stub": .object(["hops": .array(hops.map { .address($0) }), "target": json(target)])])
        case .pointerSlot(let kind, let target):
            return .object(["pointerSlot": .object(["kind": .string(CrossReferenceFormatting.name(of: kind)), "target": json(target)])])
        case .cString(let characters):
            return .object(["cString": .string(characters)])
        case .constantString(let characters):
            return .object(["constantString": .string(characters)])
        case .symbol(let name, let offset):
            return .object(["symbol": .object(["name": .string(name), "offset": .address(offset)])])
        case .data:
            return .object(["data": .object([:])])
        case .unmapped:
            return .object(["unmapped": .object([:])])
        }
    }

    func text(_ target: CodeReferenceTarget) -> String {
        switch target {
        case .function(let location):
            return "\(functionText(at: location)) (\(CrossReferenceFormatting.imageName(ofPath: imagePath(of: location))))"
        case .importedSymbol(let name):
            return "\(name) (imported)"
        case .messageSend(let selector, let receiver):
            switch receiver {
            case .methodReceiver: return "send \(selector) to self"
            case .classLiteral(let className): return "send \(selector) to \(className)"
            case .unknown: return "send \(selector)"
            }
        case .superMessageSend(let selector, let className):
            return "send super \(selector)" + (className.map { " above \($0)" } ?? "")
        case .swiftType(let descriptor):
            let name = swiftTypeKey(at: descriptor) ?? CrossReferenceFormatting.hexadecimal(descriptor.address)
            return "type \(name) (\(CrossReferenceFormatting.imageName(ofPath: imagePath(of: descriptor))))"
        case .swiftTypeName(.mangledName(let location, let length)):
            return "type name at \(CrossReferenceFormatting.hexadecimal(location.address)), \(length) bytes (\(CrossReferenceFormatting.imageName(ofPath: imagePath(of: location))))"
        case .swiftTypeName(.accessorSymbol(let symbol)):
            return "type accessor \(symbol)"
        case .objectiveCClass(let name, let location):
            return "class \(name) (\(CrossReferenceFormatting.imageName(ofPath: imagePath(of: location))))"
        case .objectiveCInstanceVariable(let className, let name):
            return "ivar \(className).\(name)"
        case .selector(let selector):
            return "selector \(selector)"
        case .cString(let characters):
            return "C string \(CrossReferenceFormatting.quoted(characters))"
        case .constantString(let characters):
            return "CFString @\(CrossReferenceFormatting.quoted(characters))"
        case .indirect(let evidence):
            var text = "indirect"
            if let tableOffset = evidence.tableOffset { text += " at offset \(tableOffset)" }
            return text
        case .unrecognized(let address):
            return "unrecognized \(CrossReferenceFormatting.hexadecimal(address))"
        }
    }
}
