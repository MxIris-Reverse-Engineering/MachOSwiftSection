import Foundation
import MachOKit
@_spi(Internals) import MachOCodeReferences
@_spi(Internals) import ObjCCodeReferences
@_spi(Internals) import SwiftCodeReferences

extension CrossReferenceAnalyzer {
    /// What the unslid `address` is: inside which function, a stub and
    /// where it leads, a pointer slot and what it holds, a string, the
    /// nearest symbol — or nothing any image maps.
    ///
    /// The images of one shared cache share their unslid addresses; a set
    /// of standalone files each keep their own, so an address two of them
    /// both hold is read in the first. ``symbolication(of:inImageAt:)``
    /// names the image.
    public func symbolication(of address: UInt64) -> AddressSymbolication {
        symbolication(of: address, inImageAt: nil)
    }

    /// What the unslid `address` of the image at `imageIndex` is.
    public func symbolication(of address: UInt64, inImageAt imageIndex: Int?) -> AddressSymbolication {
        let place = imageSet.place(ofUnslid: address, inImageAt: imageIndex, slotSectionNames: Self.objectiveCSlotSectionNames)
        return symbolication(of: address, at: place).symbolication
    }

    /// What the unslid `address`, lying at `place`, is — and the function
    /// whose body holds it, when one does. The core says where the address
    /// lies (`CodeImageSet.place(ofUnslid:inImageAt:slotSectionNames:)`,
    /// asked with ``objectiveCSlotSectionNames``); what the Objective-C and
    /// Swift layers know — a selector, a class, an instance variable, a
    /// type, a function's name — is added here.
    package func symbolication(of address: UInt64, at place: AddressPlace) -> (symbolication: AddressSymbolication, function: CodeFunction?) {
        let meaning: AddressSymbolication.Meaning
        var containingFunction: CodeFunction?
        switch place.content {
        case .function(let index):
            let placeImageIndex = place.imageIndex!
            // Builds and keeps the table of the image the address lies in,
            // which need not be the image asked about or disassembled: a
            // `bl` straight into another cache image keeps that image's.
            let table = functionTable(ofImageAt: placeImageIndex)
            let function = codeFunction(at: index, in: table)
            containingFunction = function
            meaning = .function(start: function.location, name: function.name.map(Self.spelling(of:)), offset: address - function.location.address)
        case .trampoline(let hops, let target):
            meaning = .stub(hops: hops, target: publicTarget(of: target, lastHop: hops.last ?? address))
        case .otherCode:
            meaning = otherCodeMeaning(at: address, inImageAt: place.imageIndex!)
        case .slot(let content):
            if place.sectionName == "__objc_ivar", let imageIndex = place.imageIndex {
                meaning = instanceVariableOffsetMeaning(at: address, inImageAt: imageIndex)
            } else {
                let kind = Self.slotKind(ofSectionNamed: place.sectionName)
                meaning = .pointerSlot(kind, target: slotTarget(content, kind: kind))
            }
        case .string(.cString(let characters)):
            meaning = .cString(characters)
        case .string(.constantString(let characters)):
            meaning = .constantString(characters)
        case .data(let nearestSymbol):
            if let nearestSymbol {
                meaning = .symbol(name: nearestSymbol.name, offset: nearestSymbol.offset)
            } else if place.sectionName == nil, place.segmentName == AddressSymbolication.sharedCacheObjectiveCStringSegmentName,
                      let imageIndex = place.imageIndex,
                      let characters = sharedCacheObjectiveCString(at: address, inImageAt: imageIndex) {
                meaning = .cString(characters)
            } else {
                meaning = .data
            }
        case .unmapped:
            meaning = .unmapped
        }
        let symbolication = AddressSymbolication(
            address: address,
            imagePath: place.imageIndex.map { imagePaths[$0] },
            segmentName: place.segmentName,
            sectionName: place.sectionName,
            meaning: meaning
        )
        return (symbolication, containingFunction)
    }

    /// The Objective-C sections whose words are pointer slots: the core
    /// reads them, the Objective-C layer says what they hold.
    package static let objectiveCSlotSectionNames: Set<String> = ["__objc_selrefs", "__objc_classrefs", "__objc_superrefs", "__objc_protorefs", "__objc_ivar"]

    private static func slotKind(ofSectionNamed sectionName: String?) -> AddressSymbolication.PointerSlotKind {
        switch sectionName {
        case "__objc_selrefs": .selectorReference
        case "__objc_classrefs": .classReference
        case "__objc_superrefs": .superclassReference
        case "__objc_protorefs": .protocolReference
        case "__objc_ivar": .instanceVariableOffset
        default: .globalOffsetTable
        }
    }

    static func spelling(of name: CodeFunction.Name) -> String {
        name.spelling
    }

    /// A call target the core resolved, as a reference target: a selector
    /// a cache-shared stub puts in `x1` is the message it sends.
    private func publicTarget(of target: ResolvedCallTarget, lastHop: UInt64) -> CodeReferenceTarget {
        switch target {
        case .function(let location):
            return .function(location)
        case .importedSymbol(let name):
            return .importedSymbol(name: String(cString: name))
        case .registerSettingTrampoline(register: 1, let value):
            if let selector = cString(atRuntimeAddress: UInt(value)) { return .messageSend(selector: selector, receiver: .unknown) }
            return .unrecognized(address: lastHop)
        case .registerSettingTrampoline, .unrecognized:
            return .unrecognized(address: lastHop)
        }
    }

    /// Code in a section that is no `__text` and no symbol stub section:
    /// an image's own selector stub, which names the message it sends.
    private func otherCodeMeaning(at address: UInt64, inImageAt imageIndex: Int) -> AddressSymbolication.Meaning {
        let table = functionTable(ofImageAt: imageIndex)
        let sections = ObjCImageSections.of(table)
        if let stubRange = sections.stubRange, stubRange.contains(address) {
            let stubAddress = sections.stubSelectors.keys.filter { $0 <= address }.max() ?? address
            if let selector = sections.stubSelectors[stubAddress] {
                return .stub(hops: [stubAddress], target: .messageSend(selector: String(cString: selector), receiver: .unknown))
            }
        }
        if let nearestSymbol = imageSet.nearestSymbol(toUnslid: address, inImageAt: imageIndex) {
            return .symbol(name: nearestSymbol.name, offset: nearestSymbol.offset)
        }
        return .data
    }

    /// The string starting at the unslid `address` among the Objective-C
    /// strings a shared cache keeps in libobjc's `__OBJC_RO`: selectors,
    /// class names, method types, property attributes. The segment also
    /// holds the tables that find them, so a string is taken only where one
    /// starts — after a terminator — and only shaped as those are, printable
    /// and without a space, as the Objective-C layer reads a selector a
    /// rewritten load builds.
    private func sharedCacheObjectiveCString(at address: UInt64, inImageAt imageIndex: Int) -> String? {
        let image = imageSet.images[imageIndex]
        let runtimeAddress = image.runtimeAddress(ofUnslid: address)
        let segmentStart = image.reader.segments64.first { $0.segmentName == AddressSymbolication.sharedCacheObjectiveCStringSegmentName }.map { UInt64($0.layout.vmaddr) }
        if address != segmentStart {
            guard isMapped(runtimeAddress: runtimeAddress &- 1, length: 1), memory.load(UInt8.self, at: runtimeAddress &- 1) == 0 else { return nil }
        }
        guard let characters = cString(atRuntimeAddress: runtimeAddress),
              !characters.isEmpty, characters.utf8.count <= Self.maximumSelectorLength,
              characters.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F })
        else { return nil }
        return characters
    }

    /// The longest string read as a selector: the Objective-C layer's bound
    /// for a selector a rewritten load builds.
    private static let maximumSelectorLength = 1024

    private func instanceVariableOffsetMeaning(at address: UInt64, inImageAt imageIndex: Int) -> AddressSymbolication.Meaning {
        let table = functionTable(ofImageAt: imageIndex)
        let slot = address & ~UInt64(3)
        if let variable = ObjCInstanceVariableNames.of(table).instanceVariablesBySlot[slot] {
            return .pointerSlot(.instanceVariableOffset, target: .objectiveCInstanceVariable(className: variable.className, name: variable.name))
        }
        return .pointerSlot(.instanceVariableOffset, target: .unrecognized(address: slot))
    }

    /// What a slot holds, as a reference target: a function, a class, a
    /// Swift type, a selector a selector reference names, a protocol by its
    /// name, an imported symbol — or an address the layers know nothing of.
    private func slotTarget(_ content: SlotContent?, kind: AddressSymbolication.PointerSlotKind) -> CodeReferenceTarget {
        switch content {
        case .importedSymbol(let name)?:
            return .importedSymbol(name: name)
        case .address(let value)?:
            switch kind {
            case .selectorReference:
                if let selector = cString(atRuntimeAddress: value) { return .selector(selector) }
            case .protocolReference:
                // `protocol_t`: `isa`, then the name. A slot of a malformed
                // or half-initialized image may hold anything, and a read the
                // process cannot make takes it down.
                if isMapped(runtimeAddress: value &+ 8, length: 8),
                   let nameAddress = memory.pointer(at: value &+ 8),
                   let name = cString(atRuntimeAddress: nameAddress) {
                    return .cString(name)
                }
            default:
                break
            }
            if let location = imageSet.location(ofRuntimeAddress: value) {
                if swiftTypeIndex(ofImageAt: location.imageIndex).describesType(descriptorAt: value) { return .swiftType(descriptor: location) }
                // `__TEXT` holds more than code: a protocol or method
                // descriptor, a constant, a string — no function.
                if function(containing: location) != nil { return .function(location) }
                if let symbol = imageSet.symbol(atRuntimeAddress: value) { return .importedSymbol(name: symbol.name) }
                return .unrecognized(address: location.address)
            }
            if let descriptor = SwiftTypeIndex.descriptorLocation(ofValueMetadataAt: value, in: imageSet, typeIndex: swiftTypeIndex(ofImageAt:)) {
                return .swiftType(descriptor: descriptor)
            }
            if let imageIndex = imageSet.imageIndex(containingDataAddress: value),
               let classObject = objectiveCClassIndex(ofImageAt: imageIndex).classObject(atRuntimeAddress: value) {
                return .objectiveCClass(name: classObject.name, location: classObject.location)
            }
            // A data symbol's address, which the cache builder bound the slot
            // to: named as a standalone file's slot binding by name is.
            if let symbol = imageSet.symbol(atRuntimeAddress: value) { return .importedSymbol(name: symbol.name) }
            return .unrecognized(address: imageSet.imageIndex(containingDataAddress: value).map { imageSet.images[$0].unslidAddress(ofRuntime: value) } ?? UInt64(value))
        case nil:
            return .unrecognized(address: 0)
        }
    }

    /// Every name the image's export trie gives the function at `location`.
    func exportedNames(at location: CodeLocation) -> [String] {
        ExportedFunctionNames.of(functionTable(ofImageAt: location.imageIndex)).namesByAddress[location.address] ?? []
    }

    /// The longest C string symbolication reads: a selector, a protocol's
    /// name, a string literal's first characters. A longer run of non-zero
    /// bytes is read up to here.
    static let maximumCStringLength = 4096

    /// The C string at the runtime `address`, read only as far as the
    /// mapping holding it goes — at most `maximumCStringLength` bytes — and
    /// `nil` when no terminator comes before that: a value of a malformed
    /// slot is no string, and reading past what is mapped faults.
    private func cString(atRuntimeAddress address: UInt) -> String? {
        guard address != 0, isMapped(runtimeAddress: address, length: 1) else { return nil }
        let readableLength = mappedLength(fromRuntimeAddress: address, upTo: UInt(Self.maximumCStringLength))
        guard let characters = memory.typedPointer(to: CChar.self, at: address, length: Int(readableLength)) else { return nil }
        guard strnlen(characters, Int(readableLength)) < Int(readableLength) else { return nil }
        return String(cString: characters)
    }

    /// How many bytes from the runtime `address` on are mapped, up to
    /// `maximumLength`; at least the one byte the caller confirmed.
    private func mappedLength(fromRuntimeAddress address: UInt, upTo maximumLength: UInt) -> UInt {
        var mappedLength: UInt = 1
        var unmappedLength: UInt?
        while mappedLength < maximumLength {
            let candidateLength = min(mappedLength * 2, maximumLength)
            guard isMapped(runtimeAddress: address, length: candidateLength) else {
                unmappedLength = candidateLength
                break
            }
            mappedLength = candidateLength
        }
        // The mapping ends between the two: find where.
        if var upperLength = unmappedLength {
            while upperLength - mappedLength > 1 {
                let middleLength = mappedLength + (upperLength - mappedLength) / 2
                if isMapped(runtimeAddress: address, length: middleLength) {
                    mappedLength = middleLength
                } else {
                    upperLength = middleLength
                }
            }
        }
        return mappedLength
    }
}
