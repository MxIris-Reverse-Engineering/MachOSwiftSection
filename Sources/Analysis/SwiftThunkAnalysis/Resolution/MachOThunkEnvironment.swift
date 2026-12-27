import Foundation
import FoundationToolbox
import MachOKit
@_spi(Internals) import MachOAddressResolution
@_spi(Internals) import MachOSymbols
import MachOFoundation
import SwiftSymbols
import MachOSwiftSection
import Demangling
@_spi(Internals) import SwiftInspection
@_spi(Internals) import MachOCaches
import SwiftObjCInterop

@Loggable(.fileprivate, subsystem: "com.machoswiftsection.swift-thunk-analysis", category: "MachOThunkEnvironment")
fileprivate protocol MachOThunkEnvironmentLogging {}

/// The evaluator's view of one Mach-O: what each call target is, and what a
/// pointer-sized word holds.
///
/// ## Naming a call target
///
/// A thunk's calls go one of four ways, and the order below is the order
/// they are tried:
///
/// 1. **A metadata accessor in this image** — `MetadataAccessorIndex` maps
///    the address to the descriptor whose accessor it is.
/// 2. **A local symbol.** An unstripped image names two kinds of function
///    the index does not: the compiler's per-image copy of a runtime helper
///    (`__swift_instantiateConcreteTypeFromMangledNameV2`), and a lazily
///    specialized accessor emitted for one concrete instantiation
///    (`$s15Synchronization5MutexVyShySSGGMa`, `Mutex<Set<String>>`), whose
///    symbol spells the whole type and which takes no arguments. A stripped
///    image's helper copy has no symbol left and is recognized by its shape
///    instead (``RuntimeHelperShapes``): it loads a cache word from `[x0]`
///    and makes one call, to one of the runtime's mangled-name entry points.
/// 3. **A stub.** Inside a shared cache every cross-image call goes through
///    a four-instruction stub (`adrp x17` / `add x17` / `ldr x16, [x17]` /
///    `braa x16, x17`; a standalone binary's is `adrp` / `ldr` / `br`) whose
///    load names a GOT slot — or, when the cache is too large for a `bl` to
///    reach across its subcaches, through a **stub island**: `adrp x16` /
///    `add x16` / `br x16`, a trampoline the cache builder places *between*
///    images that computes its target outright and loads nothing (iOS
///    device caches; islands may chain). An island is recognized by that
///    shape and its target classified again, up to a fixed number of hops. The slot is either a **bind** — a symbol name,
///    the standalone case — or, inside a cache where dyld already resolved
///    every bind, a **rebase** to the callee's address in some other image.
///    A bound name is classified directly when it is a runtime entry point
///    (`_swift_getWitnessTable`, `___swift_instantiateConcreteTypeFromMangledNameV2`),
///    and otherwise looked for in the export tries of the images the root
///    links, located through the search paths (``DependencyImageResolver``)
///    — a third-party app's `Mutex<…>` field calls
///    `libswiftSynchronization/_$s15Synchronization5MutexVMa` this way. A
///    rebase target is located through the cache's image table, and the
///    image it lands in answers through its own accessor index or its
///    export trie.
/// 4. Anything else is ``ThunkCallee/unknown``. The availability check is
///    one such: `__isPlatformVersionAtLeast` is compiler-rt's, statically
///    linked and unnamed, and the shape recognizer identifies it by its four
///    immediates, not by name. So is a compiler-merged accessor (`…MaTm`),
///    whose body the evaluator then asks for through
///    ``instructions(ofFunctionAt:)`` and runs itself.
///
/// A call through a register goes the same way once the register's value
/// is known: a GOT slot that *binds* to a name answers through
/// ``callee(boundInSlotAt:)`` (the standalone case — the file holds no
/// address for the callee), a slot that rebases to an address in another
/// cache image answers through ``callee(at:)`` with that address, which
/// falls to the foreign-image lookup when it lies outside this image.
///
/// A metadata accessor's argument slots come from its descriptor's generic
/// context, in the order IRGen's `enumerateGenericSignatureRequirements`
/// emits and the runtime's generic-argument layout stores: shape classes,
/// then every key type parameter, then every key witness table.
package final class MachOThunkEnvironment: ThunkEvaluationEnvironment, MachOThunkEnvironmentLogging {
    /// Where an accessor the evaluator met lives, for the node builder.
    package struct AccessorOrigin {
        package let machO: MachOFile
        package let descriptorOffset: Int
    }

    /// Where an opaque type descriptor a `swift_getOpaqueTypeMetadata2` call
    /// names lives — the image and the descriptor's offset in it — for the
    /// node builder, which reads its depth layout and names it from there.
    package struct OpaqueTypeDescriptorOrigin {
        package let machO: MachOFile
        package let descriptorOffset: Int
        /// The name the image exports the descriptor under, for a descriptor
        /// met at an address in another image of the cache: a symbolic
        /// reference names a descriptor only within the image it is read
        /// in, so the node builder names this one by its export, as it does
        /// a descriptor a slot binds to by name. `nil` for a descriptor in
        /// this image or bound by name.
        package let exportedSymbolName: String?

        package init(machO: MachOFile, descriptorOffset: Int, exportedSymbolName: String? = nil) {
            self.machO = machO
            self.descriptorOffset = descriptorOffset
            self.exportedSymbolName = exportedSymbolName
        }
    }

    package let machO: MachOFile
    package let addressSpace: ImageAddressSpace
    private let accessorIndex: MetadataAccessorIndex
    private let searchPathsOverride: [DependencySearchPath]?
    /// The file's pointer slots and trampolines, read through the shared
    /// resolvers (MachOKitExtensions' `MachOAddressResolution`, which the cross-reference analysis
    /// reads files through as well).
    private let slots: SlotResolver
    private let stubs: StubChainResolver
    private lazy var cacheImages: CacheImageLocator? = Self.cacheImageLocator(cacheOf: machO)
    private lazy var dependencyImages: DependencyImageResolver = DependencyImageResolver.resolver(for: machO)
    private var calleesByAddress: [UInt64: ThunkCallee] = [:]
    private var calleesBySlotAddress: [UInt64: ThunkCallee] = [:]
    private var opaqueTypeDescriptorNamesBySlotAddress: [UInt64: String?] = [:]
    private var dataSymbolsBySlotAddress: [UInt64: ThunkBoundDataSymbol?] = [:]
    private var dataSymbolsByAddress: [UInt64: ThunkBoundDataSymbol?] = [:]
    private var instructionsByFunctionAddress: [UInt64: [ThunkInstruction]?] = [:]
    private var opaqueTypeDescriptorOriginsByReference: [ThunkTypeExpression.OpaqueTypeDescriptorReference: OpaqueTypeDescriptorOrigin?] = [:]
    /// Which functions are being recognized as runtime helper copies, so a
    /// copy-shaped function whose call comes back to it is not recognized
    /// inside its own recognition.
    private let runtimeHelperRecognition = RuntimeHelperRecognition()
    /// Keyed by the address a callee was met at: a `bl`'s target, or — for
    /// a callee reached through a GOT bind — the slot's address, which lies
    /// in a data segment and cannot collide with code.
    package private(set) var accessorOriginsByAddress: [UInt64: AccessorOrigin] = [:]
    /// Bind names no search path could place, in the order they were met.
    package private(set) var unlocatedBindNames: [String] = []

    /// `searchPaths` says where the images this file's binds name may be
    /// found; `nil` means ``defaultSearchPaths(for:)``.
    package init(machO: MachOFile, searchPaths: [DependencySearchPath]? = nil) {
        self.machO = machO
        let addressSpace = ImageAddressSpace(of: machO)
        self.addressSpace = addressSpace
        self.slots = SlotResolver(machO: machO, addressSpace: addressSpace)
        self.stubs = StubChainResolver(machO: machO, addressSpace: addressSpace)
        self.accessorIndex = MetadataAccessorIndex.index(for: machO)
        self.searchPathsOverride = searchPaths
    }

    /// The search paths in force: the caller's, else what the file's own
    /// location on disk implies followed by the host's shared cache.
    package private(set) lazy var searchPaths: [DependencySearchPath] = searchPathsOverride ?? Self.defaultSearchPaths(for: machO)

    /// What is looked through when a caller names no search paths: the
    /// caches or system root the file's location implies (an older
    /// simulator runtime's `RuntimeRoot`, a runtime's `dyld_sim_shared_cache`),
    /// then the running system's cache — which is where a macOS third-party
    /// app's dependencies live.
    package static func defaultSearchPaths(for machO: MachOFile) -> [DependencySearchPath] {
        DependencySearchPath.inferred(forRoot: machO) + [.systemDyldSharedCache]
    }

    /// The runtime entry points a type-construction thunk calls, by the
    /// symbol name a bind or an export trie spells them with.
    private static let runtimeEntryPointsByName: [String: ThunkCallee] = [
        "_swift_getWitnessTable": .witnessTableLookup,
        "_swift_checkMetadataState": .metadataStateCheck,
        "___swift_instantiateConcreteTypeFromMangledNameV2": .mangledNameInstantiation,
        "___swift_instantiateConcreteTypeFromMangledName": .mangledNameInstantiation,
        "___swift_instantiateConcreteTypeFromMangledNameAbstract": .mangledNameInstantiation,
        // The V2 helper's copy for a request of abstract metadata — a
        // generic argument of another accessor — takes the same cache and
        // mangled name reference (`MetadataRequest.cpp` emits both from one
        // generator), so it names the same type.
        "___swift_instantiateConcreteTypeFromMangledNameAbstractV2": .mangledNameInstantiation,
        "___isPlatformVersionAtLeast": .availabilityCheck,
        "_swift_getOpaqueTypeMetadata2": .opaqueTypeMetadata,
        "_swift_getOpaqueTypeMetadata": .opaqueTypeMetadata,
        // What the per-image copies of the mangled-name helper call. Known
        // so a copy whose symbol was stripped is recognized by its call
        // (`RuntimeHelperShapes`); the evaluator itself does not model them.
        "_swift_getTypeByMangledNameInContext": .typeByMangledNameInContext(.inContext),
        "_swift_getTypeByMangledNameInContext2": .typeByMangledNameInContext(.inContext),
        "_swift_getTypeByMangledNameInContextInMetadataState": .typeByMangledNameInContext(.inMetadataState),
        "_swift_getTypeByMangledNameInContextInMetadataState2": .typeByMangledNameInContext(.inMetadataState),
        "_swift_getFunctionTypeMetadata0": .functionTypeMetadata(.parametersInRegisters(count: 0)),
        "_swift_getFunctionTypeMetadata1": .functionTypeMetadata(.parametersInRegisters(count: 1)),
        "_swift_getFunctionTypeMetadata2": .functionTypeMetadata(.parametersInRegisters(count: 2)),
        "_swift_getFunctionTypeMetadata3": .functionTypeMetadata(.parametersInRegisters(count: 3)),
        "_swift_getFunctionTypeMetadata": .functionTypeMetadata(.parameterBuffer),
        "_swift_getFunctionTypeMetadataGlobalActor": .functionTypeMetadata(.globalActor),
        // The entry point a back-deployed concurrency runtime exports, and
        // the compatibility library's shim that picks between the two — a
        // local symbol while the app is unstripped; stripped, the shim is
        // recognized by its shape (`RuntimeHelperShapes`). Both take the
        // global actor entry point's arguments.
        "_swift_getFunctionTypeMetadataGlobalActorStandalone": .functionTypeMetadata(.globalActor),
        "_swift_getFunctionTypeMetadataGlobalActorBackDeploy": .functionTypeMetadata(.globalActor),
        "_swift_getExtendedFunctionTypeMetadata": .functionTypeMetadata(.extended),
        "_swift_getAssociatedTypeWitness": .associatedTypeWitness,
        "_swift_getAssociatedConformanceWitness": .associatedConformanceWitness,
        "_swift_getTupleTypeMetadata2": .tupleTypeMetadata(.elementsInRegisters(count: 2)),
        "_swift_getTupleTypeMetadata3": .tupleTypeMetadata(.elementsInRegisters(count: 3)),
        "_swift_getTupleTypeMetadata": .tupleTypeMetadata(.elementBuffer),
        // An Objective-C class's metadata: `objc_opt_self` realizes the
        // class a class reference holds and returns it — as
        // `swift_getInitializedObjCClass` does where the compiler targets a
        // runtime without it — and `swift_getObjCClassMetadata` wraps it.
        "_objc_opt_self": .objCClassObject,
        "_swift_getInitializedObjCClass": .objCClassObject,
        "_swift_getObjCClassMetadata": .objCClassMetadata,
    ]

    /// The image's own symbols among ``namedRuntimeSymbols``, by address —
    /// from the raw symbol table, because the Swift symbol index deliberately
    /// carries no C symbol, and the compiler's per-image copy of
    /// `__swift_instantiateConcreteTypeFromMangledName` is exactly that (a
    /// local symbol, present while the image is unstripped).
    ///
    /// Read once per image and shared by every environment of it:
    /// `AccessorThunkReader.read` makes a new environment for each thunk, and
    /// reading walks the whole symbol table. Read per environment, SwiftUI's
    /// table was walked again for every opaque-type thunk its conformances
    /// name — about a sixth of reading its interface offline.
    private lazy var ownRuntimeSymbolNamesByAddress: [UInt64: String] =
        Self.ownRuntimeSymbolNamesCache.storage(in: machO) { machO in
            Self.ownRuntimeSymbolNamesByAddress(in: machO)
        } ?? [:]

    private static let ownRuntimeSymbolNamesCache = SharedCache<[UInt64: String]>(evictionGroup: .thunkResolution)

    static func ownRuntimeSymbolNamesByAddress(in machO: MachOFile) -> [UInt64: String] {
        let addressSpace = ImageAddressSpace(of: machO)
        var namesByAddress: [UInt64: String] = [:]
        let wanted = Set(namedRuntimeSymbols)
        // A symbol table entry's value is already the address the thunk's
        // instructions name. Debug-map entries share the names and are skipped.
        if let symbols = machO.symbols64 {
            for symbol in symbols where wanted.contains(symbol.name) && !symbol.nlist.isDebuggingEntry {
                if let address = addressSpace.address(forSymbolValue: symbol.offset) { namesByAddress[address] = symbol.name }
            }
        } else if let symbols = machO.symbols32 {
            for symbol in symbols where wanted.contains(symbol.name) && !symbol.nlist.isDebuggingEntry {
                if let address = addressSpace.address(forSymbolValue: symbol.offset) { namesByAddress[address] = symbol.name }
            }
        }
        // A device's dyld cache lists the image's local symbols as
        // `<redacted>` there and keeps their names apart.
        for symbol in machO.unmappedLocalSymbols where wanted.contains(symbol.name) {
            namesByAddress[symbol.address] = symbol.name
        }
        return namesByAddress
    }

    /// The locator for the cache `machO` was read from, one per image and
    /// shared by every environment of it; `nil` for a file not read out of a
    /// cache. `AccessorThunkReader.read` makes a new environment for each
    /// thunk, and a locator per environment read the paths of all the
    /// cache's images and opened the target image again for every thunk.
    private static func cacheImageLocator(cacheOf machO: MachOFile) -> CacheImageLocator? {
        guard machO.isLoadedFromDyldCache else { return nil }
        return cacheImageLocators.storage(in: machO) { machO in CacheImageLocator(cacheOf: machO) }
    }

    private static let cacheImageLocators = SharedCache<CacheImageLocator>(evictionGroup: .thunkResolution)

    // MARK: - ThunkEvaluationEnvironment

    package func callee(at address: UInt64) -> ThunkCallee {
        if let known = calleesByAddress[address] { return known }
        let callee = resolveCallee(at: address, islandHops: 0)
        calleesByAddress[address] = callee
        return callee
    }

    package func callee(boundInSlotAt slotAddress: UInt64) -> ThunkCallee {
        if let known = calleesBySlotAddress[slotAddress] { return known }
        let callee = resolveBoundCallee(inSlotAt: slotAddress)
        calleesBySlotAddress[slotAddress] = callee
        return callee
    }

    package func opaqueTypeDescriptorName(boundInSlotAt slotAddress: UInt64) -> String? {
        if let known = opaqueTypeDescriptorNamesBySlotAddress[slotAddress] { return known }
        let name = slots.boundSymbolName(ofSlotAt: slotAddress).flatMap { bindName in
            Self.isOpaqueTypeDescriptorSymbol(named: bindName) ? bindName : nil
        }
        opaqueTypeDescriptorNamesBySlotAddress[slotAddress] = name
        return name
    }

    package func dataSymbol(boundInSlotAt slotAddress: UInt64) -> ThunkBoundDataSymbol? {
        if let known = dataSymbolsBySlotAddress[slotAddress] { return known }
        let symbol = slots.boundSymbolName(ofSlotAt: slotAddress).flatMap(Self.dataSymbol(named:))
        dataSymbolsBySlotAddress[slotAddress] = symbol
        return symbol
    }

    /// The image's own symbol at `address`, among those the Swift symbol
    /// index holds — or, where the image has none, a protocol requirement
    /// descriptor the image's own protocol descriptors place there (see
    /// ``protocolRequirementDescriptorSymbol(atOffset:)``); in another image
    /// of the cache, the name that image exports at the address. Any other
    /// address is not looked at.
    package func dataSymbol(at address: UInt64) -> ThunkBoundDataSymbol? {
        if let known = dataSymbolsByAddress[address] { return known }
        var symbol: ThunkBoundDataSymbol?
        if addressSpace.containsAddress(address) {
            if let offset = addressSpace.offset(forAddress: address) {
                if let symbols = machO.symbols(offset: offset) {
                    symbol = symbols.lazy.compactMap { Self.dataSymbol(named: $0.name) }.first
                }
                if symbol == nil {
                    symbol = protocolRequirementDescriptorSymbol(atOffset: offset)
                }
            }
        } else if let foreignImage = foreignCacheImage(holding: address) {
            // By the segments holding the address, data included: a data
            // symbol — `$sytN`, an ObjC class — lies in another image's
            // data, which `foreignCacheImage(containing:)` cannot place.
            symbol = Self.exportedSymbolNames(atAddress: address, in: foreignImage).lazy.compactMap(Self.dataSymbol(named:)).first
        }
        dataSymbolsByAddress[address] = symbol
        return symbol
    }

    /// The requirements base or associated type descriptor at `offset` in
    /// the image, as the data symbol the compiler names it with — read from
    /// the protocol descriptor whose requirement it is, for an image that
    /// no longer has the symbol: the protocol's context names the protocol,
    /// its associated type name list the member. `nil` for any offset that
    /// is not one of the two (``ProtocolRequirementDescriptorIndex``), and
    /// when the protocol cannot be named.
    ///
    /// Spelled as a symbol so the evaluator's own rules apply unchanged:
    /// the two descriptors `swift_getAssociatedTypeWitness` takes must
    /// demangle to one protocol, so a requirements base of another protocol
    /// leaves the call unread.
    private func protocolRequirementDescriptorSymbol(atOffset offset: Int) -> ThunkBoundDataSymbol? {
        guard let descriptor = protocolRequirementDescriptors.descriptor(atOffset: offset) else { return nil }
        switch descriptor {
        case .requirementsBase(let protocolDescriptorOffset):
            return protocolType(ofDescriptorAt: protocolDescriptorOffset)
                .flatMap(ProtocolDescriptorSymbols.requirementsBaseDescriptorSymbolName(ofProtocol:))
                .map { ThunkBoundDataSymbol(name: $0, kind: .protocolRequirementsBaseDescriptor) }
        case .associatedType(let protocolDescriptorOffset, let memberName):
            return protocolType(ofDescriptorAt: protocolDescriptorOffset)
                .flatMap { ProtocolDescriptorSymbols.associatedTypeDescriptorSymbolName(memberNamed: memberName, ofProtocol: $0) }
                .map { ThunkBoundDataSymbol(name: $0, kind: .associatedTypeDescriptor) }
        }
    }

    /// The `type(protocol)` node the protocol descriptor at
    /// `protocolDescriptorOffset` names, read from its context chain.
    private func protocolType(ofDescriptorAt protocolDescriptorOffset: Int) -> Node? {
        do {
            // Annotated because `ContextDescriptorWrapper` vends both a
            // `Self`- and a `Self?`-returning `resolve(at:in:)`.
            let wrapper: ContextDescriptorWrapper = try ContextDescriptorWrapper.resolve(at: protocolDescriptorOffset, in: machO.context)
            guard case .protocol = wrapper else { return nil }
            return try SymbolicDemangler.demangleContext(for: wrapper, in: machO.context)
        } catch {
            return nil
        }
    }

    /// The image's protocol requirement descriptors, read once per image
    /// and shared by every environment of it, and only when an address in
    /// the image carries no symbol.
    private lazy var protocolRequirementDescriptors = ProtocolRequirementDescriptorIndex.index(for: machO)

    /// What the data symbol `symbolName` is — with or without the leading
    /// underscore a bind spells — told from its demangling: a `…N` is type
    /// metadata, at its address point when a compiler emitted it for a
    /// nominal type and 8 bytes in when it is one of the runtime's own full
    /// records (the empty tuple, `Any`, `AnyObject`, a builtin type); a
    /// `…Tl` an associated type descriptor; a `…TL` a protocol's
    /// requirements base; `_OBJC_CLASS_$_<name>` an Objective-C class.
    /// `nil` for anything else — a function, any other descriptor, the
    /// compiler's full metadata (`…Mf`, whose address point depends on the
    /// kind of type), a C global — so a slot binding to it stays a value
    /// nobody knows.
    package static func dataSymbol(named symbolName: String) -> ThunkBoundDataSymbol? {
        for prefix in ThunkBoundDataSymbol.objCClassSymbolPrefixes where symbolName.hasPrefix(prefix) {
            return symbolName.count > prefix.count ? ThunkBoundDataSymbol(name: symbolName, kind: .objCClass) : nil
        }
        guard let symbolNode = try? demangleAsNodeTransient(symbolName),
              symbolNode.kind == .global, symbolNode.children.count == 1,
              let entityNode = symbolNode.firstChild
        else { return nil }
        let kind: ThunkBoundDataSymbol.Kind
        switch entityNode.kind {
        case .typeMetadata:
            guard let typeNode = entityNode.firstChild, typeNode.kind == .type, let namedNode = typeNode.firstChild else { return nil }
            if isRuntimeFullMetadataType(namedNode) {
                kind = .fullTypeMetadata
            } else if nominalMetadataKinds.contains(namedNode.kind) {
                kind = .typeMetadata
            } else {
                return nil
            }
        case .associatedTypeDescriptor:
            kind = .associatedTypeDescriptor
        case .protocolRequirementsBaseDescriptor:
            kind = .protocolRequirementsBaseDescriptor
        default:
            return nil
        }
        return ThunkBoundDataSymbol(name: symbolName, kind: kind)
    }

    /// The types a compiler emits a `…N` address-point symbol for.
    private static let nominalMetadataKinds: Set<Node.Kind> = [
        .structure, .enum, .class, .otherNominalType,
        .boundGenericStructure, .boundGenericEnum, .boundGenericClass, .boundGenericOtherNominalType,
    ]

    /// Whether `namedNode` — the type under a `typeMetadata` node — is one
    /// the runtime defines a full metadata record for (`KnownMetadata.cpp`,
    /// `Metadata.cpp`): the empty tuple, `Any`, `AnyObject`, and the builtin
    /// types.
    private static func isRuntimeFullMetadataType(_ namedNode: Node) -> Bool {
        switch namedNode.kind {
        case .tuple:
            return namedNode.children.isEmpty
        case .protocolList:
            return isEmptyProtocolList(namedNode)
        case .protocolListWithAnyObject:
            guard namedNode.children.count == 1, let protocolList = namedNode.firstChild, protocolList.kind == .protocolList else { return false }
            return isEmptyProtocolList(protocolList)
        case .builtinTypeName:
            return true
        default:
            return false
        }
    }

    private static func isEmptyProtocolList(_ protocolList: Node) -> Bool {
        guard protocolList.children.count == 1, let typeList = protocolList.firstChild else { return false }
        return typeList.kind == .typeList && typeList.children.isEmpty
    }

    /// Whether `symbolName` — with or without the leading underscore a
    /// bind spells — names an opaque type descriptor: the symbol's entity
    /// is an `opaqueTypeDescriptor` node. Demangled transiently; the tree is
    /// read once and dropped.
    package static func isOpaqueTypeDescriptorSymbol(named symbolName: String) -> Bool {
        guard let symbolNode = try? demangleAsNodeTransient(symbolName) else { return false }
        let entityNode = symbolNode.kind == .global ? symbolNode.children.last : symbolNode
        return entityNode?.kind == .opaqueTypeDescriptor
    }

    /// How many bytes to read before decoding a followed function — the
    /// reader's window, for the same reason: the decoder's instruction cap
    /// is the real bound.
    private static let functionWindowSize = 1024

    package func instructions(ofFunctionAt address: UInt64) -> [ThunkInstruction]? {
        if let known = instructionsByFunctionAddress[address] { return known }
        let decoded = decodeFunction(at: address)
        instructionsByFunctionAddress[address] = decoded
        return decoded
    }

    /// The function at `address` decoded the way the reader decodes the
    /// thunk itself, when the address is in this image's `__TEXT`.
    private func decodeFunction(at address: UInt64) -> [ThunkInstruction]? {
        guard addressSpace.isInTextSegment(address),
              let offset = addressSpace.offset(forAddress: address),
              let bytes: [UInt8] = try? machO.readElements(offset: offset, numberOfElements: Self.functionWindowSize)
        else { return nil }
        return try? CapstoneThunkDecoder.decodeFunction(
            machineCode: Data(bytes),
            startAddress: address,
            maximumInstructionCount: CapstoneThunkDecoder.constructionMaximumInstructionCount,
            isKnownFunction: { [self] target in
                if case .unknown = callee(at: target) { return false }
                return true
            }
        )
    }

    /// The words at `address`, when all of them lie in this image: a
    /// function type's parameter flags array is a constant the compiler
    /// emits beside the thunk.
    package func uint32Values(at address: UInt64, count: Int) -> [UInt32]? {
        guard count >= 0 else { return nil }
        guard count > 0 else { return [] }
        let lastByteAddress = address &+ UInt64(count * MemoryLayout<UInt32>.size - 1)
        guard lastByteAddress >= address,
              addressSpace.containsAddress(address),
              addressSpace.containsAddress(lastByteAddress),
              let offset = addressSpace.offset(forAddress: address),
              let words: [UInt32] = try? machO.readElements(offset: offset, numberOfElements: count),
              words.count == count
        else { return nil }
        return words
    }

    /// The NUL-terminated string at `address`, when it lies in this image.
    package func cString(at address: UInt64) -> String? {
        guard addressSpace.containsAddress(address), let offset = addressSpace.offset(forAddress: address) else { return nil }
        return try? machO.readString(offset: offset)
    }

    /// The runtime name of the class object at `address`, when it is one
    /// the image's `__objc_classlist` lists — a class reference that
    /// rebases onto one of the image's own classes. An address outside the
    /// image is not looked at.
    package func objCClassRuntimeName(at address: UInt64) -> String? {
        guard addressSpace.containsAddress(address), let offset = addressSpace.offset(forAddress: address) else { return nil }
        return classRuntimeNamesByClassObjectOffset[offset]
    }

    /// The runtime names of the image's class objects, by offset: read once
    /// per image and shared by every environment of it, and only when a
    /// thunk hands `swift_getObjCClassMetadata` an address in the image.
    private lazy var classRuntimeNamesByClassObjectOffset: [Int: String] =
        Self.classRuntimeNamesCache.storage(in: machO) { machO in
            ObjCRuntimeNames.classRuntimeNamesByClassObjectOffset(in: machO)
        } ?? [:]

    private static let classRuntimeNamesCache = SharedCache<[Int: String]>(evictionGroup: .thunkResolution)

    /// The name the slot of the stub at `address` binds to, through the
    /// islands on the way to it — the image's own `__stubs` in a standalone
    /// file. A stub whose slot rebases onto an address, and any address no
    /// trampoline is at, answer `nil`.
    package func importedFunctionName(calledAt address: UInt64) -> String? {
        var current = address
        for _ in 0 ..< StubChainResolver.maximumHops {
            switch stubs.hop(at: current) {
            case .slotLoad(_, let slotAddress)?:
                return slots.boundSymbolName(ofSlotAt: slotAddress)
            case .island(_, let target)?:
                current = target
            case .registerSettingStub?, nil:
                return nil
            }
        }
        return nil
    }

    package func pointer(at address: UInt64) -> UInt64? {
        slots.rebaseTarget(ofSlotAt: address)
    }

    package func slotSymbolName(at address: UInt64) -> String? {
        switch slots.content(ofSlotAt: address) {
        case .boundSymbol(let bindName)?:
            return bindName
        case .address(let targetAddress)?:
            return symbolName(atAddress: targetAddress)
        case nil:
            return nil
        }
    }

    package func argumentSlots(ofOpaqueTypeDescriptor descriptor: ThunkTypeExpression.OpaqueTypeDescriptorReference) -> [ThunkArgumentSlot]? {
        guard let origin = opaqueTypeDescriptorOrigin(of: descriptor) else { return nil }
        return opaqueTypeArgumentSlots(ofDescriptorAt: origin.descriptorOffset, in: origin.machO)
    }

    /// The slots of the buffer `swift_getOpaqueTypeMetadata2` is handed for
    /// the opaque type descriptor at `descriptorOffset`.
    ///
    /// Not the descriptor's key arguments: its generic context is the opaque
    /// type's *interface* signature — the declaration's parameters and
    /// requirements, then the opaque result types themselves at the innermost
    /// depth with the requirements rooted there (IRGen's
    /// `OpaqueTypeDescriptorBuilder`) — while the caller fills the buffer from
    /// the declaration's signature alone (`withOpaqueTypeGenericArgs`). A
    /// struct's `body` therefore takes no arguments although its descriptor
    /// lists a type and a witness table. The opaque parameters are the depth
    /// layout's last depth; the key requirements rooted at them come last in
    /// canonical order, and `numUnderlyingTypeArguments` counts them together
    /// with the parameters. Both are left out. `nil` when the depths cannot be
    /// told, which would otherwise misplace every witness table.
    private func opaqueTypeArgumentSlots(ofDescriptorAt descriptorOffset: Int, in image: MachOFile) -> [ThunkArgumentSlot]? {
        do {
            let wrapper: ContextDescriptorWrapper = try ContextDescriptorWrapper.resolve(at: descriptorOffset, in: image.context)
            guard let descriptor = wrapper.opaqueTypeDescriptor else { return nil }
            guard let genericContext = try wrapper.genericContext(in: image.context) else { return [] }
            guard let depthLayout = GenericParameterDepthLayout.make(forOpaqueType: descriptor, genericContext: genericContext, in: image.context),
                  let opaqueParameterCount = depthLayout.parameterCountsByDepth.last
            else {
                #log(.info, "the depths of the opaque type descriptor at \(descriptorOffset, privacy: .public) in \(image.imagePath, privacy: .public) cannot be told")
                return nil
            }
            let keyRequirementCount = genericContext.requirements.count(where: { $0.flags.contains(.hasKeyArgument) })
            let opaqueRequirementCount = descriptor.numUnderlyingTypeArguments - opaqueParameterCount
            guard opaqueParameterCount <= genericContext.parameters.count,
                  (0 ... keyRequirementCount).contains(opaqueRequirementCount)
            else {
                #log(.info, "the opaque type descriptor at \(descriptorOffset, privacy: .public) in \(image.imagePath, privacy: .public) counts more opaque arguments than its generic context holds")
                return nil
            }
            var slots: [ThunkArgumentSlot] = Array(repeating: .other, count: Int(genericContext.typePackHeader?.layout.numShapeClasses ?? 0))
            for parameter in genericContext.parameters.dropLast(opaqueParameterCount) where parameter.hasKeyArgument {
                slots.append(parameter.kind == .type ? .type : .other)
            }
            slots.append(contentsOf: repeatElement(.witnessTable, count: keyRequirementCount - opaqueRequirementCount))
            return slots
        } catch {
            #log(.info, "could not read the generic context of the opaque type descriptor at \(descriptorOffset, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// The image and offset of the opaque type descriptor `descriptor`
    /// refers to, when it is one: an address in this image; an address in
    /// another image of the cache — what a cache image's GOT slot holds,
    /// dyld having bound it — when that image exports the descriptor under
    /// a name, which the origin carries (`nil` when it does not: nothing
    /// else could name it); or a name a GOT slot binds to, located among the
    /// root's dependencies the way an accessor bind is — a name no search
    /// path places is remembered in ``unlocatedBindNames``.
    package func opaqueTypeDescriptorOrigin(of descriptor: ThunkTypeExpression.OpaqueTypeDescriptorReference) -> OpaqueTypeDescriptorOrigin? {
        if let known = opaqueTypeDescriptorOriginsByReference[descriptor] { return known }
        let origin = resolveOpaqueTypeDescriptorOrigin(of: descriptor)
        opaqueTypeDescriptorOriginsByReference[descriptor] = origin
        return origin
    }

    private func resolveOpaqueTypeDescriptorOrigin(of descriptor: ThunkTypeExpression.OpaqueTypeDescriptorReference) -> OpaqueTypeDescriptorOrigin? {
        let image: MachOFile
        let descriptorOffset: Int
        var exportedSymbolName: String?
        switch descriptor {
        case .address(let address) where addressSpace.containsAddress(address):
            guard let offset = addressSpace.offset(forAddress: address) else { return nil }
            image = machO
            descriptorOffset = offset
        case .address(let address):
            guard let foreignImage = foreignCacheImage(containing: address),
                  let offset = ImageAddressSpace(of: foreignImage).offset(forAddress: address)
            else { return nil }
            guard let name = Self.exportedSymbolNames(atAddress: address, in: foreignImage).first(where: Self.isOpaqueTypeDescriptorSymbol(named:)) else {
                #log(.info, "\(foreignImage.imagePath, privacy: .public) exports no opaque type descriptor at \(address, privacy: .public)")
                return nil
            }
            image = foreignImage
            descriptorOffset = offset
            exportedSymbolName = name
        case .boundSymbol(let bindName):
            guard let location = dependencyImages.location(ofExportedSymbol: bindName, searchPaths: searchPaths) else {
                if !unlocatedBindNames.contains(bindName) { unlocatedBindNames.append(bindName) }
                #log(.info, "no search path located an image exporting \(bindName, privacy: .public)")
                return nil
            }
            let imageAddressSpace = ImageAddressSpace(of: location.image)
            guard let exportedAddress = imageAddressSpace.address(forExportedSymbolOffset: location.exportedSymbolOffset),
                  let exportedOffset = imageAddressSpace.offset(forAddress: exportedAddress)
            else { return nil }
            image = location.image
            descriptorOffset = exportedOffset
        }
        // Whatever the thunk loaded into `x2` must really be an opaque type
        // descriptor before its generic context is read as one. Read into a
        // non-optional: a generic read inferred at an Optional reads one byte
        // past the record.
        let wrapper: ContextDescriptorWrapper
        do {
            wrapper = try ContextDescriptorWrapper.resolve(at: descriptorOffset, in: image.context)
        } catch {
            #log(.info, "could not read a context descriptor at \(descriptorOffset, privacy: .public) in \(image.imagePath, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
        guard wrapper.opaqueTypeDescriptor != nil else {
            #log(.info, "the opaque type metadata call names no opaque type descriptor at \(descriptorOffset, privacy: .public) in \(image.imagePath, privacy: .public)")
            return nil
        }
        return OpaqueTypeDescriptorOrigin(machO: image, descriptorOffset: descriptorOffset, exportedSymbolName: exportedSymbolName)
    }

    /// The image of the cache `address` lies in, when it is not this one;
    /// `nil` outside a cache or outside every image's segments.
    private func foreignCacheImage(containing address: UInt64) -> MachOFile? {
        guard let cacheImages, let foreignImage = cacheImages.image(containing: address),
              ImageAddressSpace(of: foreignImage).containsAddress(address)
        else { return nil }
        return foreignImage
    }

    /// The image of the cache whose segments hold `address`, when it is not
    /// this one — for an address in any segment, data included; `nil`
    /// outside a cache or when no image is found.
    ///
    /// `CacheImageLocator` goes by `__TEXT` alone: a cache lays every image's
    /// `__TEXT` out in one run and every image's data in another, so for a
    /// data address — a metadata record — the image whose `__TEXT` precedes
    /// it is merely the last one of the run, and its segments say so. The
    /// address came out of one of this image's GOT slots, which dyld binds
    /// to what a library it links exports, directly or re-exported: those
    /// are searched next, by their segments — the ones read from this
    /// image's cache alone, since another cache the search paths reach lays
    /// its images over the same addresses.
    package func foreignCacheImage(holding address: UInt64) -> MachOFile? {
        guard cacheImages != nil, !addressSpace.containsAddress(address) else { return nil }
        if let image = foreignCacheImage(containing: address) { return image }
        return dependencyImages.image(holding: address, searchPaths: searchPaths)
    }

    /// The names `image` exports at `address`, among those that can name a
    /// descriptor or a data symbol: opaque type descriptors (`…MQ`), type
    /// metadata (`…N`), associated type and requirements base descriptors
    /// (`…Tl`, `…TL`) and Objective-C classes. A cache image keeps only the
    /// names it exports, so they are all a reference into it from another
    /// image can be named by.
    package static func exportedSymbolNames(atAddress address: UInt64, in image: MachOFile) -> [String] {
        let namesByAddress = exportedSymbolNamesCache.storage(in: image) { image in
            Self.exportedSymbolNamesByAddress(in: image)
        }
        return namesByAddress?[address] ?? []
    }

    /// Built once per image and shared by every environment that reaches
    /// into it: SwiftUI's export trie is walked once however many framework
    /// thunks name its descriptors.
    private static let exportedSymbolNamesCache = SharedCache<[UInt64: [String]]>(evictionGroup: .thunkResolution)

    private static func exportedSymbolNamesByAddress(in image: MachOFile) -> [UInt64: [String]] {
        let addressSpace = ImageAddressSpace(of: image)
        var namesByAddress: [UInt64: [String]] = [:]
        for exportedSymbol in image.exportedSymbols where isDescriptorOrDataSymbolCandidate(exportedSymbol.name) {
            // An export's offset is from the image's header, not a file offset.
            guard let offset = exportedSymbol.offset,
                  let exportedAddress = addressSpace.address(forExportedSymbolOffset: offset)
            else { continue }
            namesByAddress[exportedAddress, default: []].append(exportedSymbol.name)
        }
        return namesByAddress
    }

    /// A cheap test on the spelling, before anything is demangled: the
    /// suffixes of the symbol kinds the table answers for.
    private static func isDescriptorOrDataSymbolCandidate(_ name: String) -> Bool {
        if ThunkBoundDataSymbol.objCClassSymbolPrefixes.contains(where: { name.hasPrefix($0) }) { return true }
        return name.hasSuffix("MQ") || name.hasSuffix("N") || name.hasSuffix("Tl") || name.hasSuffix("TL")
    }

    /// The name of the symbol at `address` — in this image through its
    /// symbol index, in another cache image through its export trie (the
    /// runtime's entry points and capability flags are exported). The other
    /// image is found by the segments holding the address, data included,
    /// as ``dataSymbol(at:)`` finds it: by `__TEXT` alone a data address
    /// would be placed in whichever image's `__TEXT` precedes the data run.
    private func symbolName(atAddress address: UInt64) -> String? {
        if let ownName = ownRuntimeSymbolNamesByAddress[address] { return ownName }
        guard let cacheImages, let foreignImage = foreignCacheImage(holding: address) else { return nil }
        return cacheImages.exportedName(atAddress: address, in: foreignImage, among: Self.namedRuntimeSymbols)
    }

    /// The runtime symbols this analysis recognizes by name: entry points a
    /// thunk calls, and the capability flag it tests.
    private static let namedRuntimeSymbols: [String] = Array(runtimeEntryPointsByName.keys) + Array(ThunkTypeEvaluator.runtimeCapabilityFlagNames)

    // MARK: - Resolution

    private func resolveCallee(at address: UInt64, islandHops: Int) -> ThunkCallee {
        if addressSpace.containsAddress(address), let offset = addressSpace.offset(forAddress: address) {
            if let descriptorOffset = accessorIndex.descriptorOffset(forAccessorOffset: offset) {
                return metadataAccessor(at: address, descriptorOffset: descriptorOffset, in: machO)
            }
            // A runtime helper the compiler emits into the image itself
            // (`__swift_instantiateConcreteTypeFromMangledNameV2` is one) carries
            // a local symbol in an unstripped image.
            if let ownName = ownRuntimeSymbolNamesByAddress[address], let runtimeEntryPoint = Self.runtimeEntryPoint(named: ownName) {
                return runtimeEntryPoint
            }
            if let symbolName = concreteTypeAccessorSymbolName(atOffset: offset) {
                return .concreteTypeAccessor(symbolName: symbolName)
            }
            // The same helper copy after a strip removed its local symbol,
            // or the global actor shim a compatibility library links in,
            // recognized by its shape.
            if let recognized = recognizedRuntimeHelperCopy(at: address) {
                return recognized
            }
        } else {
            // An address outside this image's segments: another image's
            // function reached through a rebased pointer, or a trampoline on
            // the way to one. The segment test is deliberate — a cache
            // image's offset conversion answers for the whole cache (see
            // `ImageAddressSpace.containsAddress`).
            let foreign = foreignCallee(at: address, targetAddress: address)
            if case .unknown = foreign {} else { return foreign }
        }
        // A trampoline, wherever it sits — inside the image's `__stubs`, or
        // between images in a device cache, whose stubs and islands live in
        // regions no image's segments cover. A GOT-loading stub names a
        // slot; an island computes its target. Either way the target is
        // classified again, up to a fixed number of hops.
        guard islandHops < StubChainResolver.maximumHops else { return .unknown }
        switch stubs.hop(at: address) {
        case .slotLoad(_, let slotAddress)?:
            switch slots.content(ofSlotAt: slotAddress) {
            case .boundSymbol(let bindName)?:
                if let runtimeEntryPoint = Self.runtimeEntryPoint(named: bindName) { return runtimeEntryPoint }
                return dependencyCallee(at: address, bindName: bindName)
            case .address(let targetAddress)?:
                return hopping(from: address, to: targetAddress, islandHops: islandHops)
            case nil:
                return .unknown
            }
        case .island(_, let target)?:
            return hopping(from: address, to: target, islandHops: islandHops)
        case .registerSettingStub?, nil:
            // A cache-shared selector stub sends a message; no thunk calls one.
            return .unknown
        }
    }

    /// What a GOT slot that binds by name refers to: a runtime entry point,
    /// or another image's accessor located through the search paths.
    private func resolveBoundCallee(inSlotAt slotAddress: UInt64) -> ThunkCallee {
        guard let bindName = slots.boundSymbolName(ofSlotAt: slotAddress) else { return .unknown }
        if let runtimeEntryPoint = Self.runtimeEntryPoint(named: bindName) { return runtimeEntryPoint }
        return dependencyCallee(at: slotAddress, bindName: bindName)
    }

    /// Classifies a trampoline's target, and files an accessor found that
    /// way under the address the thunk called — the stub or island — so the
    /// node builder finds it where the expression names it.
    private func hopping(from trampolineAddress: UInt64, to target: UInt64, islandHops: Int) -> ThunkCallee {
        let callee = resolveCallee(at: target, islandHops: islandHops + 1)
        if case .metadataAccessor(_, let argumentSlots) = callee, let origin = accessorOriginsByAddress[target] {
            accessorOriginsByAddress[trampolineAddress] = origin
            return .metadataAccessor(address: trampolineAddress, argumentSlots: argumentSlots)
        }
        return callee
    }

    /// The symbol at `offset` when it is a lazily specialized metadata
    /// accessor: `type metadata accessor for <a bound generic type>`, with
    /// nothing left unbound in the type — see ``isConcreteTypeAccessorSymbol(_:)``.
    private func concreteTypeAccessorSymbolName(atOffset offset: Int) -> String? {
        guard let symbols = machO.symbols(offset: offset) else { return nil }
        for symbol in symbols {
            // The one name, without the image's demangled index (see
            // `MetadataNaming.typeNodeFromMetadataSymbol`).
            guard let symbolNode = try? demangleAsNodeTransient(symbol.name),
                  Self.isConcreteTypeAccessorSymbol(symbolNode)
            else { continue }
            return symbol.name
        }
        return nil
    }

    /// Whether a demangled symbol names a lazily specialized metadata
    /// accessor whose name IS the answer.
    ///
    /// Three refusals, each of which would otherwise print a real, wrong
    /// type. **Unbound** (`type metadata accessor for Mutex`): a
    /// descriptor's own accessor, whose arguments come from the call, is the
    /// accessor index's business — one this image does not own never carries
    /// a local symbol — so only a name spelling every argument (a
    /// `boundGeneric…` node) is taken. **Merged** (`merged type metadata
    /// accessor for Any?`, `…MaTm`): the compiler folded several accessor
    /// bodies into one and the symbol keeps the name of *one* of them, while
    /// the callee it actually reaches arrives as a function-pointer argument
    /// — SwiftUICore's `PlatformAccessibilitySettingsDefinition.cache`
    /// printed `Array<LayoutDirection>` for a `Mutex<Storage>` the moment
    /// this predicate forgot to look for the `mergedFunction` node. And a
    /// type still mentioning a **generic parameter** is not concrete.
    package static func isConcreteTypeAccessorSymbol(_ symbolNode: Node) -> Bool {
        guard !symbolNode.contains(Node.Kind.mergedFunction),
              let accessorNode = symbolNode.first(of: Node.Kind.typeMetadataAccessFunction),
              let typeNode = accessorNode.firstChild
        else { return false }
        return boundGenericKinds.contains(where: { typeNode.contains($0) })
            && !typeNode.contains(Node.Kind.dependentGenericParamType)
    }

    private static let boundGenericKinds: [Node.Kind] = [
        .boundGenericStructure, .boundGenericEnum, .boundGenericClass, .boundGenericOtherNominalType, .boundGenericTypeAlias,
    ]

    /// The callee the function at `address` is when it is a runtime helper
    /// the strip left nameless (``RuntimeHelperShapes``): a copy of the
    /// mangled-name helper, or the global actor function type shim.
    ///
    /// Only a function whose first few instructions could begin one is
    /// decoded whole and asked about — a load from `[x0]` after at most a
    /// frame set up, or the shim's token test or saved arguments
    /// (``RuntimeHelperShapes/mayBeGlobalActorFunctionTypeShim(_:)``):
    /// those few words rule out almost every other
    /// function, and decoding a function whole asks what each of its
    /// forward branches reaches, which would recognize the functions there
    /// in turn.
    private func recognizedRuntimeHelperCopy(at address: UInt64) -> ThunkCallee? {
        guard addressSpace.isInTextSegment(address),
              let offset = addressSpace.offset(forAddress: address),
              let leadingBytes: [UInt8] = try? machO.readElements(offset: offset, numberOfElements: Self.leadingInstructionCount * 4),
              let leadingInstructions = try? CapstoneThunkDecoder.decode(
                  machineCode: Data(leadingBytes),
                  startAddress: address,
                  maximumInstructionCount: Self.leadingInstructionCount
              ),
              RuntimeHelperShapes.loadsTheCacheWordFirst(leadingInstructions)
                || RuntimeHelperShapes.mayBeGlobalActorFunctionTypeShim(leadingInstructions)
        else { return nil }
        return runtimeHelperRecognition.callee(ofFunctionAt: address, in: self)
    }

    /// How many instructions ``recognizedRuntimeHelperCopy(at:)`` decodes
    /// before deciding to decode a function whole: the most either
    /// prefilter looks at.
    private static let leadingInstructionCount = max(
        RuntimeHelperShapes.maximumFrameSetupCount + 1,
        RuntimeHelperShapes.globalActorShimLeadingInstructionCount
    )

    /// A bind to another image: the image exporting `bindName` among the
    /// root's located dependencies, and that image's accessor index for the
    /// descriptor. A name no image exports is remembered for the reader's
    /// limitations — the missing image is the fact worth reporting.
    private func dependencyCallee(at address: UInt64, bindName: String) -> ThunkCallee {
        guard let location = dependencyImages.location(ofExportedSymbol: bindName, searchPaths: searchPaths) else {
            if !unlocatedBindNames.contains(bindName) { unlocatedBindNames.append(bindName) }
            #log(.info, "no search path located an image exporting \(bindName, privacy: .public)")
            return .unknown
        }
        let image = location.image
        let imageAddressSpace = ImageAddressSpace(of: image)
        guard let exportedAddress = imageAddressSpace.address(forExportedSymbolOffset: location.exportedSymbolOffset),
              let exportedOffset = imageAddressSpace.offset(forAddress: exportedAddress)
        else { return .unknown }
        if let descriptorOffset = MetadataAccessorIndex.index(for: image).descriptorOffset(forAccessorOffset: exportedOffset) {
            return metadataAccessor(at: address, descriptorOffset: descriptorOffset, in: image)
        }
        #log(.info, "\(bindName, privacy: .public) is exported by \(image.imagePath, privacy: .public) but is not one of its metadata accessors")
        return .unknown
    }

    private func foreignCallee(at address: UInt64, targetAddress: UInt64) -> ThunkCallee {
        guard let cacheImages, let foreignImage = cacheImages.image(containing: targetAddress) else { return .unknown }
        let foreignAddressSpace = ImageAddressSpace(of: foreignImage)
        guard let foreignOffset = foreignAddressSpace.offset(forAddress: targetAddress) else { return .unknown }
        if let descriptorOffset = MetadataAccessorIndex.index(for: foreignImage).descriptorOffset(forAccessorOffset: foreignOffset) {
            return metadataAccessor(at: address, descriptorOffset: descriptorOffset, in: foreignImage)
        }
        if let name = cacheImages.exportedName(atAddress: targetAddress, in: foreignImage, among: Self.namedRuntimeSymbols) {
            return Self.runtimeEntryPointsByName[name] ?? .unknown
        }
        return .unknown
    }

    private static func runtimeEntryPoint(named name: String) -> ThunkCallee? {
        if let callee = runtimeEntryPointsByName[name] { return callee }
        // A bind may spell the name without the leading underscore.
        return runtimeEntryPointsByName["_" + name]
    }

    private func metadataAccessor(at address: UInt64, descriptorOffset: Int, in image: MachOFile) -> ThunkCallee {
        guard let argumentSlots = accessorArgumentSlots(ofDescriptorAt: descriptorOffset, in: image) else { return .unknown }
        accessorOriginsByAddress[address] = AccessorOrigin(machO: image, descriptorOffset: descriptorOffset)
        return .metadataAccessor(address: address, argumentSlots: argumentSlots)
    }

    /// The accessor's key arguments, in generic-argument-layout order.
    func accessorArgumentSlots(ofDescriptorAt descriptorOffset: Int, in image: MachOFile) -> [ThunkArgumentSlot]? {
        do {
            let descriptor: ContextDescriptorWrapper = try ContextDescriptorWrapper.resolve(at: descriptorOffset, in: image.context)
            guard let genericContext = try descriptor.genericContext(in: image.context) else { return [] }
            var slots: [ThunkArgumentSlot] = []
            // One length word per pack shape class leads — not one per pack:
            // `each T: P` is a pack of metadata and a pack of witness tables
            // of one shape (2026-12-04 codebase audit, finding 6).
            slots.append(contentsOf: repeatElement(.other, count: Int(genericContext.typePackHeader?.layout.numShapeClasses ?? 0)))
            for parameter in genericContext.parameters where parameter.hasKeyArgument {
                slots.append(parameter.kind == .type ? .type : .other)
            }
            for requirement in genericContext.requirements where requirement.flags.contains(.hasKeyArgument) {
                slots.append(.witnessTable)
            }
            return slots
        } catch {
            #log(.info, "could not read the generic context of the descriptor at \(descriptorOffset, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
