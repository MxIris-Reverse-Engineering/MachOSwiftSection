@_spi(Internals) import MachOCodeReferences
@_spi(Internals) import ObjCCodeReferences
@_spi(Internals) import MachODisassembly
import CrossReferenceAnalysis

extension CrossReferenceAnalyzer {
    /// Why a function could not be disassembled.
    public struct DisassemblyError: Error, Hashable, Sendable, CustomStringConvertible {
        /// What went wrong. More codes may come.
        public struct Code: Hashable, Sendable {
            private let name: String

            /// No function of the image starts where the function asked
            /// about does: it was not one of the analyzer's functions.
            public static let noFunctionStart = Code(name: "noFunctionStart")
            /// The function's machine code is not mapped where the image
            /// says it lies.
            public static let unreadableInstructions = Code(name: "unreadableInstructions")
            /// The disassembler could not be created.
            public static let decoderUnavailable = Code(name: "decoderUnavailable")
        }

        public let code: Code
        /// The first instruction of the function asked about.
        public let function: CodeLocation
        public let description: String
    }

    /// `function`'s machine code, decoded instruction by instruction with
    /// Capstone: each instruction with the address its operands make — a
    /// call's or a branch's target, an address built by `adr` or `adrp`, the
    /// address a load reads or a store writes — symbolicated, the function
    /// it lands in named from the four sources ``functions(inImageAt:)``
    /// names functions from, and what ``references(madeBy:)`` recorded at
    /// the instruction.
    ///
    /// A word Capstone cannot decode, or one of a data-in-code range, is a
    /// `.long`, not an error. Throws ``DisassemblyError`` when `function`
    /// is none of the analyzer's functions or its code cannot be read.
    public func disassembly(of function: CodeFunction) throws -> FunctionDisassembly {
        // A function of an image the analyzer does not have is none of its
        // functions either; its table would be read out of bounds.
        guard imageSet.images.indices.contains(function.location.imageIndex) else {
            throw DisassemblyError(
                code: .noFunctionStart,
                function: function.location,
                description: "image \(function.location.imageIndex) is not one of the analyzer's \(imageCount) images"
            )
        }
        let table = functionTable(ofImageAt: function.location.imageIndex)
        // The slot sections symbolication names to the core, so that an
        // address in `__objc_selrefs` lies on the same slot either way.
        let disassembler = FunctionDisassembler(images: imageSet, slotSectionNames: Self.objectiveCSlotSectionNames)
        let decodedInstructions: [DecodedInstruction]
        do {
            decodedInstructions = try disassembler.instructions(ofFunctionAt: function.location.address, in: table)
        } catch let error as FunctionDisassemblyError {
            throw DisassemblyError(error, function: function.location)
        }

        let referencesByInstruction = Dictionary(grouping: references(madeBy: function), by: \.instructionAddress)
        // Several instructions often make one address: a loop's branches,
        // calls to one function.
        var symbolicationsByAddress: [UInt64: (symbolication: AddressSymbolication, function: CodeFunction?)] = [:]
        let instructions = decodedInstructions.map { decodedInstruction in
            DisassembledInstruction(
                address: decodedInstruction.address,
                word: decodedInstruction.word,
                mnemonic: decodedInstruction.mnemonic,
                operandText: decodedInstruction.operandText,
                operandAddress: decodedInstruction.operandAddress.map { decodedAddress in
                    let symbolicated = symbolicationsByAddress[decodedAddress.address] ?? symbolication(of: decodedAddress.address, at: decodedAddress.place)
                    symbolicationsByAddress[decodedAddress.address] = symbolicated
                    let role = OperandAddress.Role(decodedAddress.role)
                    return OperandAddress(
                        address: decodedAddress.address,
                        role: role,
                        symbolication: symbolicated.symbolication,
                        function: role.landsInAFunction ? symbolicated.function : nil
                    )
                },
                references: referencesByInstruction[decodedInstruction.address] ?? []
            )
        }
        return FunctionDisassembly(
            function: function,
            imagePath: imagePaths[function.location.imageIndex],
            instructions: instructions,
            referencedFunctions: functions(containing: Self.functionLocations(namedBy: instructions)),
            referencedSwiftTypeKeys: swiftTypeKeys(of: Self.swiftTypeTargets(namedBy: instructions))
        )
    }

    /// The targets the instructions' references name, and the targets of
    /// the stubs and pointer slots their operand addresses lie on.
    private static func targets(namedBy instructions: [DisassembledInstruction]) -> [CodeReferenceTarget] {
        instructions.flatMap { instruction in
            var targets = instruction.references.map(\.target)
            switch instruction.operandAddress?.symbolication.meaning {
            case .stub(_, let target)?, .pointerSlot(_, let target)?:
                targets.append(target)
            default:
                break
            }
            return targets
        }
    }

    private static func functionLocations(namedBy instructions: [DisassembledInstruction]) -> Set<CodeLocation> {
        Set(targets(namedBy: instructions).compactMap { target in
            if case .function(let location) = target { location } else { nil }
        })
    }

    private static func swiftTypeTargets(namedBy instructions: [DisassembledInstruction]) -> Set<CodeReferenceTarget> {
        Set(targets(namedBy: instructions).filter { target in
            switch target {
            case .swiftType, .swiftTypeName: true
            default: false
            }
        })
    }

    /// The nominal manglings of the types each Swift type target names.
    private func swiftTypeKeys(of targets: Set<CodeReferenceTarget>) -> [CodeReferenceTarget: [String]] {
        var keysByTarget: [CodeReferenceTarget: [String]] = [:]
        for target in targets {
            let keys: [String] = switch target {
            case .swiftType(let descriptor): swiftTypeIdentity(ofDescriptorAt: descriptor).map { [$0.key] } ?? []
            case .swiftTypeName(let name): swiftTypeKeys(in: name)
            default: []
            }
            if !keys.isEmpty { keysByTarget[target] = keys }
        }
        return keysByTarget
    }
}

extension CrossReferenceAnalyzer.DisassemblyError {
    init(_ error: FunctionDisassemblyError, function: CodeLocation) {
        let code: Code = switch error {
        case .noFunctionStart: .noFunctionStart
        // The analyzer hands the disassembler a table of its own image set,
        // so this names a function that is none of the analyzer's.
        case .functionTableOfAnotherImageSet: .noFunctionStart
        case .unreadableInstructions: .unreadableInstructions
        case .decoderUnavailable: .decoderUnavailable
        }
        self.init(code: code, function: function, description: error.description)
    }
}

extension OperandAddress.Role {
    init(_ role: MachODisassembly.OperandAddress.Role) {
        self = switch role {
        case .branchTarget: .branchTarget
        case .callTarget: .callTarget
        case .materialized: .materialized
        case .load: .load
        case .store: .store
        case .literalLoad: .literalLoad
        }
    }

    /// Whether the address is code the instruction goes to or takes the
    /// address of — what ``OperandAddress/function`` names — rather than
    /// memory it reads or writes.
    var landsInAFunction: Bool {
        switch self {
        case .branchTarget, .callTarget, .materialized: true
        case .load, .store, .literalLoad: false
        }
    }
}
