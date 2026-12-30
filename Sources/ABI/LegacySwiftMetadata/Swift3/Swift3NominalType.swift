@_spi(Internals) import Demangling
import MachOBase

/// The descriptor of a struct, enum or class of a Swift 3.0 to 4.0 image,
/// checked and with every reference resolved to an address.
struct Swift3NominalType {
    enum Kind {
        case structure(fieldCount: UInt32, fieldOffsetVectorOffset: UInt32)
        case enumeration(payloadCaseCountAndPayloadSizeOffset: UInt32, emptyCaseCount: UInt32)
        case `class`(fieldCount: UInt32, fieldOffsetVectorOffset: UInt32)
    }

    /// The most type parameters a type is taken to have. Far more than anyone
    /// writes: a damaged number would have megabytes written for it.
    private static let largestParameterCount: UInt32 = 1 << 10

    let address: UInt64
    /// The type's name as the image spells it, which is also what its field
    /// descriptor goes by.
    let mangledName: String
    let declaration: Swift3Declaration
    /// The name the type is declared with in Swift, which for one imported from
    /// C need not be the one in ``declaration``.
    let swiftName: String
    let kind: Kind
    /// Where the reference to the names of the fields or cases is, the one
    /// that is not followed here: a damaged one costs the type its fields
    /// alone. It leads to as many zero-terminated strings as there are of them,
    /// the cases with a payload first, and is null where nothing has the names.
    let fieldNamesReference: UInt64
    let accessFunction: UInt64?
    /// What the metadata of a generic type is made from.
    let genericPatternAddress: UInt64?
    /// In words from the metadata's address.
    let genericArgumentOffset: UInt32
    /// The type parameters it declares itself, without those a same-type
    /// constraint fixes, which are recorded nowhere.
    let ownParameterCount: UInt32
    /// The words of generic arguments these make, witness tables included.
    let ownArgumentCount: UInt32
    let hasGenericEnclosingType: Bool

    init(at address: UInt64, in image: LegacyImage, mangling: Swift3Mangling) throws {
        guard address.isMultiple(of: 4) else {
            throw UnreadableRecordError(reason: "its address is not aligned")
        }
        self.address = address
        let fields = RecordFields<Swift3Layout.NominalTypeDescriptor>(at: address)

        guard let nameAddress = try image.relativeTarget(at: fields.address(of: \.name)) else {
            throw UnreadableRecordError(reason: "it has no name")
        }
        mangledName = try image.string(at: nameAddress)
        guard !mangledName.isEmpty else {
            throw UnreadableRecordError(reason: "it has no name")
        }
        let declarationNode = try mangling.typeDeclarationNode(mangledAs: mangledName)
        declaration = try Swift3Declaration(declarationNode)
        swiftName = try declaration.isImportedFromC ? mangling.swiftName(ofTypeMangledAs: mangledName) : declaration.name

        let patternAndKind = Swift3GenericPatternAndKind(rawValue: try image.uint32(at: fields.address(of: \.genericPatternAndKind)))
        let firstLayoutWord = try image.uint32(at: fields.address(of: \.firstLayoutWord))
        let secondLayoutWord = try image.uint32(at: fields.address(of: \.secondLayoutWord))
        kind = switch patternAndKind.kind {
        case .class: .class(fieldCount: firstLayoutWord, fieldOffsetVectorOffset: secondLayoutWord)
        case .structure: .structure(fieldCount: firstLayoutWord, fieldOffsetVectorOffset: secondLayoutWord)
        case .enumeration, .optional: .enumeration(payloadCaseCountAndPayloadSizeOffset: firstLayoutWord, emptyCaseCount: secondLayoutWord)
        case nil: throw UnreadableRecordError(reason: "it is of no kind")
        }
        // An enum of C is mangled as a struct, so these two are not told apart,
        // and a typedef does not say which of the three it is.
        guard declarationNode.kind == .typeAlias || (patternAndKind.kind == .class) == (declarationNode.kind == .class) else {
            throw UnreadableRecordError(reason: "its kind is not the one in its name, '\(mangledName)'")
        }
        genericPatternAddress = try patternAndKind.hasPattern
            ? image.relativeTarget(at: fields.address(of: \.genericPatternAndKind), flagMask: Swift3GenericPatternAndKind.kindMask)
            : nil

        fieldNamesReference = fields.address(of: \.fieldNames)
        accessFunction = try image.relativeTarget(at: fields.address(of: \.accessFunction))

        genericArgumentOffset = try image.uint32(at: fields.address(of: \.genericArgumentOffset))
        guard genericArgumentOffset <= UInt32(Int32.max) else {
            throw UnreadableRecordError(reason: "its generic arguments are \(genericArgumentOffset) words into its metadata")
        }
        ownArgumentCount = try image.uint32(at: fields.address(of: \.genericArgumentCount))
        ownParameterCount = try image.uint32(at: fields.address(of: \.genericParameterCount))
        guard ownParameterCount <= Self.largestParameterCount, ownParameterCount <= ownArgumentCount, ownArgumentCount <= UInt32(UInt16.max) else {
            throw UnreadableRecordError(reason: "it has \(ownParameterCount) type parameters and \(ownArgumentCount) generic arguments")
        }
        hasGenericEnclosingType = Swift3GenericParameterFlags(rawValue: try image.uint32(at: fields.address(of: \.genericParameterFlags))).hasGenericEnclosingType
    }

    var isClass: Bool {
        if case .class = kind { true } else { false }
    }

    /// How many names ``fieldNamesReference`` leads to: one for each stored
    /// property, or for each case.
    var fieldNameCount: Int {
        switch kind {
        case .structure(let fieldCount, _), .class(let fieldCount, _): Int(fieldCount)
        case .enumeration(_, let emptyCaseCount): payloadCaseCount + Int(emptyCaseCount)
        }
    }

    /// How many of its cases have a payload, the first ones; zero for what is
    /// no enum.
    var payloadCaseCount: Int {
        switch kind {
        case .enumeration(let payloadCaseCountAndPayloadSizeOffset, _): Int(payloadCaseCountAndPayloadSizeOffset & 0xFF_FFFF)
        case .structure, .class: 0
        }
    }
}
