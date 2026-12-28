import MachOSwiftSection
@_spi(Internals) import SwiftInspection
import SwiftObjCInterop
import Demangling
import BinaryParseSupport

/// Resolves a Swift type (given by its mangled name or demangled `Node`) to its
/// `StaticTypeLayout`, recursing into struct/tuple fields and stopping class
/// references at a single pointer.
///
/// Dispatch is by `Node.Kind`. Results are memoized per fully-qualified name,
/// and an in-progress set guards against cycles (which can only occur through a
/// class reference — and those are not recursed — so the guard is a backstop).
///
/// The resolver carries an `ImageReference` ("the image the current type is
/// defined in") so that, in a later phase, a field whose type lives in another
/// image can switch context without changing this code.
final class StaticTypeLayoutResolver<MachO: MachOSwiftSectionRepresentableWithCache> {
    let imageUniverse: ImageUniverse<MachO>
    private var memoizationCache: [String: StaticTypeLayout] = [:]
    private var inProgressKeys: Set<String> = []
    /// What `opaquePointerFields(storedIn:in:)` found in a type.
    var opaquePointerFieldsByTypeKey: [StoredTypeKey: Set<OpaquePointerField>] = [:]
    /// The types it is walking through.
    var storedTypeKeysInProgress: Set<StoredTypeKey> = []
    /// The classes whose layouts are being computed, each by the image and
    /// offset of its descriptor: a class's layout is no memoized value
    /// layout, so the value guard above never saw it, and a superclass chain
    /// leading back into itself — a malformed binary's — recursed until the
    /// stack ran out (2026-11-29 codebase audit, finding 9).
    private var inProgressClassDescriptors: Set<ClassDescriptorIdentity> = []

    private struct ClassDescriptorIdentity: Hashable {
        let image: ObjectIdentifier
        let descriptorOffset: Int
    }

    /// How many associated-type witnesses deep the layout being computed is
    /// (`dependentMemberTypeLayout(forNode:in:)`). A witness naming another
    /// conformance's associated type goes one deeper; one naming itself — a
    /// malformed `__swift5_assocty` record's `S.Element` — went on until the
    /// stack ran out (2026-11-29 codebase audit, finding 10).
    var dependentMemberTypeDepth = 0

    /// Deeper than any chain of witnesses a compiler emits.
    static var maximumDependentMemberTypeDepth: Int { 64 }

    /// Whether a field recorded as `OpaquePointer` is laid out as the C++ foreign
    /// reference the compiler also records so (`StoredFieldRecords.swift`).
    let readsOpaquePointerFieldsAsReferences: Bool

    /// This resolver, reading those fields the other way.
    lazy var referenceReadingResolver = StaticTypeLayoutResolver(imageUniverse: imageUniverse, readsOpaquePointerFieldsAsReferences: true)

    init(imageUniverse: ImageUniverse<MachO>, readsOpaquePointerFieldsAsReferences: Bool = false) {
        self.imageUniverse = imageUniverse
        self.readsOpaquePointerFieldsAsReferences = readsOpaquePointerFieldsAsReferences
    }

    /// Resolves the layout of a field given its mangled type name.
    func layout(
        forMangledTypeName mangledTypeName: MangledName,
        in originImage: ImageReference<MachO>
    ) throws -> StaticTypeLayout {
        let typeNode: Node
        do {
            typeNode = try SymbolicDemangler.demangleType(for: mangledTypeName, in: originImage.machO.context)
        } catch {
            throw LayoutResolutionError.unknown(.demangleFailure)
        }
        return try layout(forTypeNode: typeNode, in: originImage)
    }

    /// Resolves the layout of a (possibly `.type`-wrapped) demangled type node.
    func layout(
        forTypeNode typeNode: Node,
        in originImage: ImageReference<MachO>
    ) throws -> StaticTypeLayout {
        let node = unwrappedType(typeNode)
        switch node.kind {
        case .builtinTypeName:
            return try builtinLayout(forNode: node, in: originImage)
        case .builtinFixedArray:
            guard let countNode = node.firstChild, let elementTypeNode = node.children.at(1) else {
                throw LayoutResolutionError.unknown(.unsupportedTypeKind(nodeKindName: "builtinFixedArray(malformed)"))
            }
            return try fixedArrayLayout(countNode: countNode, elementTypeNode: elementTypeNode, in: originImage)
        case .builtinBorrow:
            guard let referentTypeNode = node.firstChild else {
                throw LayoutResolutionError.unknown(.unsupportedTypeKind(nodeKindName: "builtinBorrow(malformed)"))
            }
            return try borrowLayout(referentTypeNode: referentTypeNode, in: originImage)
        case .class, .boundGenericClass:
            // A class field is a single reference; do not recurse (this is also
            // what breaks any potential layout cycle).
            return .pointerSized
        case .structure, .boundGenericStructure:
            return try structureLayout(forNode: node, in: originImage)
        case .enum, .boundGenericEnum:
            return try enumLayout(forNode: node, in: originImage)
        case .typeAlias:
            return try cImportedTypeAliasLayout(forNode: node, in: originImage)
        case .tuple:
            return try tupleLayout(forNode: node, in: originImage)
        case .functionType:
            // A thick function value is a (function pointer, context pointer)
            // pair; its extra inhabitants come from the function-pointer word
            // (saturated on 64-bit Darwin), so `Optional<() -> Void>` stays 16
            // bytes instead of spilling into a tag byte.
            guard !node.children.contains(where: { $0.kind == .differentiableFunctionType }) else {
                // The function and its derivatives, three values or two.
                throw LayoutResolutionError.unknown(.unsupportedTypeKind(nodeKindName: String(describing: Node.Kind.differentiableFunctionType)))
            }
            return .thickFunction
        case .cFunctionPointer, .objCBlock, .escapingObjCBlock:
            // A C function pointer (`@convention(c)`/`@convention(thin)`) and an
            // Objective-C block (`@convention(block)`) are a single word — unlike
            // the thick Swift `.functionType` (function + context = 16 bytes).
            // Both carry the saturated managed-pointer extra-inhabitant count
            // (code addresses share the reserved low 4 GiB; a block is an ObjC
            // object reference).
            return .pointerSized
        case .weak:
            // `weak` storage: the referent's reference representation, whose
            // reference word has zero extra inhabitants (null is a legal live
            // value) and is not bitwise-takable (side-table registration).
            return try referenceStorageLayout(forNode: node, storage: .weak, in: originImage)
        case .unowned:
            // `unowned` (safe) storage: the reference word carries exactly one
            // extra inhabitant (null) — the ObjC-interop-conservative IRGen
            // lowering.
            return try referenceStorageLayout(forNode: node, storage: .unownedSafe, in: originImage)
        case .unmanaged:
            // `unowned(unsafe)` storage: a bare pointer with "the same spare
            // bits as managed heap objects" (IRGen `UNCHECKED_REF_STORAGE`) —
            // the full saturated heap-reference count.
            return try referenceStorageLayout(forNode: node, storage: .unmanaged, in: originImage)
        case .metatype:
            return try metatypeLayout(forNode: node)
        case .protocolList, .protocolListWithAnyObject, .protocolListWithClass, .constrainedExistential:
            // A constrained existential (`any P<Int>`) has the container of
            // its protocols; `SymbolicDemangler` hands a field's one over in
            // this form, its shape already resolved.
            return try existentialLayout(forNode: node, in: originImage)
        case .symbolicExtendedExistentialType:
            return try extendedExistentialLayout(forNode: node, in: originImage)
        case .existentialMetatype:
            return try existentialMetatypeLayout(forNode: node, in: originImage)
        case .dependentGenericParamType:
            throw LayoutResolutionError.unknown(.genericParameterUnsubstituted)
        case .dependentMemberType:
            return try dependentMemberTypeLayout(forNode: node, in: originImage)
        default:
            throw LayoutResolutionError.unknown(.unsupportedTypeKind(nodeKindName: String(describing: node.kind)))
        }
    }

    func unwrappedType(_ node: Node) -> Node {
        if node.kind == .type, let inner = node.firstChild { return inner }
        return node
    }

    /// The layout of a metatype value, decided by the instance type's kind —
    /// and, crucially, the *syntactic* kind in the field record, which
    /// substitution deliberately leaves intact (see
    /// `GenericArgumentEnvironment.substitute`).
    ///
    /// A metatype is **thin** (zero-sized, no runtime storage) only when its
    /// instance is a statically-known concrete value type
    /// (struct/enum/tuple/builtin) — IRGen references its metadata directly,
    /// with no field storage. A metatype is **thick** (a single metadata
    /// pointer, `PointerPointerBox` with the heap-object extra-inhabitant count
    /// = `.pointerSized`) when its instance is a class (dynamic type carried at
    /// runtime) **or** a generic parameter / dependent member (an archetype
    /// whose metadata is only known once substituted). The archetype case is
    /// fixed across every instantiation — `T.Type` occupies 8 bytes in
    /// `Foo<Int>` and `Foo<Int8>` alike (empirically verified) — so a field
    /// typed by an unsubstituted parameter's metatype resolves exactly even
    /// unspecialized.
    private func metatypeLayout(forNode node: Node) throws -> StaticTypeLayout {
        guard let instanceType = node.firstChild else {
            throw LayoutResolutionError.unknown(.unsupportedTypeKind(nodeKindName: "metatype(no-instance)"))
        }
        // A generic argument's: thick whatever its instance
        // (`GenericArgumentEnvironment.substitutingForLayout(in:)`).
        if instanceType.kind == .metatypeRepresentation, instanceType.text == GenericArgumentEnvironment.thickMetatypeRepresentation {
            return .pointerSized
        }
        let instance = unwrappedType(instanceType)
        switch instance.kind {
        case .class, .boundGenericClass,
             .dependentGenericParamType, .dependentMemberType:
            return .pointerSized
        case .structure, .boundGenericStructure,
             .enum, .boundGenericEnum,
             .tuple, .builtinTypeName, .builtinFixedArray, .builtinBorrow:
            return .empty
        case .typeAlias:
            // A C typedef promoted to a nominal type: thick for a CF class,
            // thin for a struct or enum, decided by its descriptor.
            switch try cImportedTypeAliasDescriptor(forNode: instance).descriptor {
            case .class:
                return .pointerSized
            case .struct, .enum:
                return .empty
            }
        default:
            throw LayoutResolutionError.unknown(.unsupportedTypeKind(nodeKindName: "metatype(\(instance.kind))"))
        }
    }

    // MARK: - C typedefs promoted to nominal types

    /// The layout of a `.typeAlias` node.
    ///
    /// In a mangling a `typeAlias` in `__C` is not an alias at all: it is how
    /// the compiler spells a C typedef the importer promoted to its own
    /// nominal type — a typedef of an anonymous struct (`__C.CMTime`,
    /// `__C.NSDecimal`), a `swift_wrapper` typedef, or a CF class
    /// (`__C.CGColorRef`) — and the descriptor-derived tree spells it the same
    /// way since evolution proposal `type-import-info-identity`. The node kind
    /// says nothing about the layout; the descriptor's kind does. An imported
    /// C value type is first looked up in the image's `__swift5_builtin`
    /// whole-type records, exactly like a `.structure` node.
    private func cImportedTypeAliasLayout(forNode node: Node, in originImage: ImageReference<MachO>) throws -> StaticTypeLayout {
        guard let qualifiedTypeName = LayoutTypeNaming.nominalQualifiedName(of: node) else {
            throw LayoutResolutionError.unknown(.demangleFailure)
        }
        if let builtinLayout = originImage.builtinLayoutIndex.layout(forTypeName: qualifiedTypeName) {
            return builtinLayout
        }
        switch try cImportedTypeAliasDescriptor(forNode: node).descriptor {
        case .class:
            // A CF class reference is a single object pointer.
            return .pointerSized
        case .struct:
            return try structureLayout(forNode: node, in: originImage)
        case .enum:
            return try enumLayout(forNode: node, in: originImage)
        }
    }

    /// The descriptor behind a `.typeAlias` node, resolved by qualified name
    /// through the universe. Throws `typeDescriptorNotFound` when no image in
    /// scope declares it.
    private func cImportedTypeAliasDescriptor(forNode node: Node) throws -> (image: ImageReference<MachO>, descriptor: TypeContextDescriptorWrapper) {
        guard let qualifiedTypeName = LayoutTypeNaming.nominalQualifiedName(of: node) else {
            throw LayoutResolutionError.unknown(.demangleFailure)
        }
        guard let resolved = imageUniverse.resolveType(byQualifiedTypeName: qualifiedTypeName) else {
            throw LayoutResolutionError.unknown(imageUniverse.unresolvedTypeReason(forQualifiedTypeName: qualifiedTypeName))
        }
        return resolved
    }

    // MARK: - Reference storage (weak / unowned / unowned(unsafe))

    /// Which reference-storage qualifier a field carries. The qualifier only
    /// changes the **reference word** — its extra inhabitants and whether the
    /// storage can be moved bitwise; every other word of the referent's
    /// representation (an existential's witness tables) stays an ordinary
    /// pointer.
    private enum ReferenceStorageKind {
        case weak
        case unownedSafe
        case unmanaged

        /// The layout of the single reference word under this qualifier.
        var referenceWordLayout: StaticTypeLayout {
            switch self {
            case .weak: .weakReference
            case .unownedSafe: .unownedReference
            case .unmanaged: .pointerSized
            }
        }

        /// Whether storage under this qualifier is bitwise-takable when the
        /// referent's refcounting is **unknown** — which every existential
        /// referent is, since it may hold an Objective-C object. `unowned`
        /// (safe) then lowers to the unknown-refcounting representation, whose
        /// move must go through the runtime (IRGen
        /// `UnknownUnownedReferenceStorageTypeInfo`), unlike the native form
        /// the single-class case gets. `weak` is never takable; an
        /// `unowned(unsafe)` bare pointer always is (it does no refcounting at
        /// all).
        var isBitwiseTakableOverUnknownRefcounting: Bool {
            switch self {
            case .weak, .unownedSafe: false
            case .unmanaged: true
            }
        }
    }

    /// The layout of a `weak` / `unowned` / `unowned(unsafe)` field.
    ///
    /// The qualifier does not shrink the referent to one word: a **class-bound
    /// existential** referent (`weak var delegate: (any SomeProtocol)?`) keeps
    /// its full container — one object word plus one word per Swift witness
    /// table — because the qualifier applies to the object word only. So
    /// `weak var x: (any P)?` is 16 bytes, `any P & Q` 24, while `AnyObject`
    /// and an `@objc`-protocol existential (neither carries a Swift witness
    /// table) stay at 8. Measured against live metadata for all four shapes.
    ///
    /// Extra inhabitants follow the same split: the reference word contributes
    /// the qualifier's count (`weak` 0, `unowned` 1, `unowned(unsafe)`
    /// saturated) and each witness-table word the saturated pointer count. The
    /// container takes a witness table's where the reference word has no more
    /// than null — so a multi-word `weak` existential still has extra
    /// inhabitants (`Optional` of it does not grow), while a single-word one
    /// has none.
    ///
    /// Bitwise-takability, in contrast, is decided by the *referent*: an
    /// existential may hold an Objective-C object, so its refcounting is
    /// unknown and `unowned` (safe) storage over it is **not** takable — unlike
    /// `unowned` over a single Swift class, which gets the native takable form.
    ///
    /// An existential referent whose witness-table count cannot be determined
    /// (an unresolvable protocol) propagates `unknown` rather than guessing a
    /// width, since a wrong width silently shifts every following field.
    private func referenceStorageLayout(
        forNode node: Node,
        storage: ReferenceStorageKind,
        in originImage: ImageReference<MachO>
    ) throws -> StaticTypeLayout {
        var referenceWord = storage.referenceWordLayout
        guard let (referent, isOptional) = referentType(of: node) else { return referenceWord }
        if isOptional, storage != .weak {
            // `Optional` spells `nil` with one of the word's extra
            // inhabitants. `weak` storage has none to give: null is a value of
            // its own.
            referenceWord = StaticTypeLayout(
                size: referenceWord.size,
                stride: referenceWord.stride,
                alignmentMask: referenceWord.alignmentMask,
                extraInhabitantCount: referenceWord.extraInhabitantCount - 1,
                isBitwiseTakable: referenceWord.isBitwiseTakable
            )
        }
        let containerSize: Int
        switch referent.kind {
        case .protocolList, .protocolListWithAnyObject, .protocolListWithClass, .constrainedExistential:
            containerSize = try existentialLayout(forNode: referent, in: originImage).size
        case .symbolicExtendedExistentialType:
            containerSize = try extendedExistentialLayout(forNode: referent, in: originImage).size
        default:
            // A plain class reference, a class-bound generic parameter, or a
            // dependent member: one word, exactly the qualifier's own layout.
            return referenceWord
        }
        // Only the leading word is the reference; any trailing witness-table
        // word is an ordinary pointer and supplies the saturated count —
        // except under `unowned(unsafe)`, whose reference word has more than
        // null to give and is the one IRGen counts
        // (`shouldStoreExtraInhabitantsInRef`).
        let takesWitnessTableCount = containerSize > referenceWord.size && storage != .unmanaged
        return StaticTypeLayout(
            size: containerSize,
            stride: max(1, containerSize),
            alignmentMask: referenceWord.alignmentMask,
            extraInhabitantCount: takesWitnessTableCount
                ? max(referenceWord.extraInhabitantCount, StaticTypeLayout.pointerSized.extraInhabitantCount)
                : referenceWord.extraInhabitantCount,
            isBitwiseTakable: storage.isBitwiseTakableOverUnknownRefcounting
        )
    }

    /// The referent type of a reference-storage node, with the `Optional`
    /// wrapper stripped, so `weak var x: (any P)?` and `unowned var x: any P`
    /// both reach the bare existential node, and whether there was one.
    private func referentType(of node: Node) -> (type: Node, isOptional: Bool)? {
        guard let child = node.firstChild else { return nil }
        let referent = unwrappedType(child)
        guard
            referent.kind == .boundGenericEnum,
            LayoutTypeNaming.nominalQualifiedName(of: referent) == "Swift.Optional",
            let typeList = referent.first(of: .typeList),
            let payloadType = typeList.first(of: .type)
        else {
            return (referent, false)
        }
        return (unwrappedType(payloadType), true)
    }

    // MARK: - Builtin

    private func builtinLayout(forNode node: Node, in originImage: ImageReference<MachO>) throws -> StaticTypeLayout {
        if let builtinName = node.text {
            if let known = KnownLayoutTable.layout(forFullyQualifiedTypeName: builtinName) { return known }
            if let fromImage = originImage.builtinLayoutIndex.layout(forTypeName: builtinName) { return fromImage }
            if let primitive = Self.builtinPrimitiveLayout(forName: builtinName) { return primitive }
        }
        throw LayoutResolutionError.unknown(.unsupportedTypeKind(nodeKindName: "builtin:\(node.text ?? "?")"))
    }

    /// Fallback layouts for the compiler's builtin leaf types, used when the
    /// origin image records none. The compiler records builtin leaves for the
    /// standard library alone, so a libswiftCore field is answered from
    /// libswiftCore's own `__swift5_builtin` section, and every other image
    /// that declares builtin-typed fields (`_Concurrency`'s `Builtin.Job` and
    /// `Builtin.Executor`, an actor's artificial storage field) is answered
    /// here. Every entry libswiftCore also records matches its record, and the
    /// rest match IRGen's lowering (`GenType.cpp`, `GenConcurrency.cpp`) —
    /// `StandardLibraryLeafLayoutTests` checks both.
    private static func builtinPrimitiveLayout(forName builtinName: String) -> StaticTypeLayout? {
        switch builtinName {
        case "Builtin.NativeObject",
             "Builtin.BridgeObject",
             "Builtin.UnknownObject":
            // Managed references: the saturated heap-object count.
            return .pointerSized
        case "Builtin.RawUnsafeContinuation",
             "Builtin.Job":
            // A task or job pointer — IRGen's `AlignedRawPointerTypeInfo`: never
            // null and never below `LeastValidPointerValue`, so it saturates
            // like a managed reference, unlike a raw pointer.
            return .pointerSized
        case "Builtin.RawPointer":
            // Raw pointers: null is the only invalid representation.
            return .rawPointer
        case "Builtin.Executor":
            // An executor reference: an identity word whose extra inhabitants
            // are a heap object's, then an implementation word, trivially
            // copyable (IRGen's `ExecutorTypeInfo`).
            return StaticTypeLayout(
                size: 16,
                stride: 16,
                alignmentMask: 7,
                extraInhabitantCount: StaticTypeLayout.pointerSized.extraInhabitantCount,
                isBitwiseTakable: true
            )
        case "Builtin.Word":
            // A pointer-*sized* integer, not a pointer: every bit pattern is a
            // valid value, so no extra inhabitants.
            return .fixedWidthScalar(byteCount: 8)
        case "Builtin.Int1":
            // One byte holding `0` or `1` — `Swift.Bool`'s storage — so the
            // other 254 patterns are extra inhabitants.
            return .bool
        case "Builtin.Int8":
            return .fixedWidthScalar(byteCount: 1)
        case "Builtin.Int16", "Builtin.FPIEEE16":
            return .fixedWidthScalar(byteCount: 2)
        case "Builtin.Int32", "Builtin.FPIEEE32":
            return .fixedWidthScalar(byteCount: 4)
        case "Builtin.Int64", "Builtin.FPIEEE64":
            return .fixedWidthScalar(byteCount: 8)
        case "Builtin.Int128":
            return .fixedWidthScalar(byteCount: 16)
        case "Builtin.DefaultActorStorage",
             "Builtin.NonDefaultDistributedActorStorage":
            // An actor's opaque inline storage — a default actor's, or a
            // distributed actor's with a custom executor:
            // NumWords_DefaultActor / NumWords_NonDefaultDistributedActor (both
            // 12) machine words, aligned to twice the pointer alignment (16).
            // Ported from the runtime reflection lowering's
            // `getDefaultActorStorageTypeInfo()` and IRGen's `GenType.cpp`; no
            // image records either, so it is answered here.
            let defaultActorWordCount = 12
            let size = 8 * defaultActorWordCount
            return StaticTypeLayout(
                size: size,
                stride: size,
                alignmentMask: 15,
                extraInhabitantCount: 0,
                isBitwiseTakable: true
            )
        default:
            return nil
        }
    }

    // MARK: - Fixed array

    /// The layout of `Builtin.FixedArray<count, Element>` (and of
    /// `Swift.InlineArray`, which wraps it as its only stored field). Ported
    /// from the runtime's `swift_getFixedArrayTypeMetadata` /
    /// `FixedArrayCacheEntry::tryInitialize` and cross-checked against IRGen's
    /// `convertBuiltinFixedArrayType` and RemoteInspection's `ArrayTypeInfo`: a
    /// zero or negative count is the empty layout; otherwise
    /// `size == stride == element.stride × count` (no tail-padding
    /// reclamation, even for a count of 1), alignment and bitwise-takability
    /// follow the element, and extra inhabitants come from the first element.
    private func fixedArrayLayout(
        countNode: Node,
        elementTypeNode: Node,
        in originImage: ImageReference<MachO>
    ) throws -> StaticTypeLayout {
        let count = unwrappedType(countNode)
        switch count.kind {
        case .negativeInteger:
            return .empty
        case .integer:
            guard let rawCount = count.index, let elementCount = Int(exactly: rawCount) else {
                throw LayoutResolutionError.unknown(.unsupportedTypeKind(nodeKindName: "fixedArrayCount(no-value)"))
            }
            guard elementCount > 0 else { return .empty }
            let elementLayout = try layout(forTypeNode: elementTypeNode, in: originImage)
            let (byteCount, didOverflow) = elementLayout.stride.multipliedReportingOverflow(by: elementCount)
            guard !didOverflow else {
                throw LayoutResolutionError.unknown(.unsupportedTypeKind(nodeKindName: "fixedArrayCount(overflow)"))
            }
            // More than an address space holds is a malformed count, and
            // left in, the next field's offset overflowed.
            guard byteCount <= BasicLayout.maximumValueSize else {
                throw LayoutResolutionError.unknown(.sizeOverflow)
            }
            // A fixed array is addressable-for-dependencies regardless of its
            // element (IRGen's `FixedArrayTypeInfo`; the Swift 6.4 runtime sets
            // the same flag in `FixedArrayCacheEntry::tryInitialize`), so a
            // borrow of one always takes the pointer representation.
            return StaticTypeLayout(
                size: byteCount,
                stride: byteCount,
                alignmentMask: elementLayout.alignmentMask,
                extraInhabitantCount: elementLayout.extraInhabitantCount,
                isBitwiseTakable: elementLayout.isBitwiseTakable,
                isBitwiseBorrowable: elementLayout.isBitwiseBorrowable,
                isAddressableForDependencies: true
            )
        case .dependentGenericParamType:
            throw LayoutResolutionError.unknown(.genericParameterUnsubstituted)
        default:
            throw LayoutResolutionError.unknown(.unsupportedTypeKind(nodeKindName: "fixedArrayCount(\(count.kind))"))
        }
    }

    // MARK: - Borrow

    /// The layout of `Builtin.Borrow<Referent>` (Swift 6.4), the storage
    /// behind `Swift.Ref` / `Swift.MutableRef`. Ported from the runtime's
    /// `swift_getBorrowRepresentation` (`stdlib/public/runtime/Borrow.cpp`)
    /// and cross-checked against RemoteInspection's `BorrowTypeInfo`: the
    /// borrow is laid out **inline** — same size, stride, alignment and extra
    /// inhabitants as the referent — unless the referent is larger than four
    /// pointers, addressable-for-dependencies, or not bitwise-borrowable, in
    /// which case it is a single `Builtin.RawPointer`. The borrow itself is
    /// always bitwise-takable and -borrowable, and never
    /// addressable-for-dependencies.
    ///
    /// The referent's two flags come from the layout engine's own
    /// propagation (`StaticTypeLayout.isBitwiseBorrowable` /
    /// `isAddressableForDependencies`); a referent whose `@_rawLayout` or
    /// `@_addressableForDependencies` attribute the binary does not record
    /// is answered as inline, which is the same limit the RemoteInspection
    /// port has.
    private func borrowLayout(referentTypeNode: Node, in originImage: ImageReference<MachO>) throws -> StaticTypeLayout {
        let referentLayout = try layout(forTypeNode: referentTypeNode, in: originImage)
        let pointerLayout = StaticTypeLayout.rawPointer
        let usesPointerRepresentation = referentLayout.size > 4 * pointerLayout.size
            || referentLayout.isAddressableForDependencies
            || !referentLayout.isBitwiseBorrowable
        let representation = usesPointerRepresentation ? pointerLayout : referentLayout
        return StaticTypeLayout(
            size: representation.size,
            stride: representation.stride,
            alignmentMask: representation.alignmentMask,
            extraInhabitantCount: representation.extraInhabitantCount,
            isBitwiseTakable: true,
            isBitwiseBorrowable: true,
            isAddressableForDependencies: false
        )
    }

    // MARK: - Structure

    private func structureLayout(forNode node: Node, in originImage: ImageReference<MachO>) throws -> StaticTypeLayout {
        guard let qualifiedTypeName = LayoutTypeNaming.nominalQualifiedName(of: node) else {
            throw LayoutResolutionError.unknown(.demangleFailure)
        }
        // A frozen stdlib type whose layout is argument-independent (Array,
        // UnsafePointer, …) resolves by its bare name through the frozen table.
        // Checked first so a generic instantiation cache key (below) never
        // bypasses it and tries to expand the stdlib type's internal storage
        // structurally — which would fail or compute garbage.
        if let known = KnownLayoutTable.layout(forFullyQualifiedTypeName: qualifiedTypeName) {
            return known
        }
        // `Swift.InlineArray<count, Element>` is guaranteed layout-identical to
        // its only stored field, `Builtin.FixedArray<count, Element>`. Computed
        // directly so single-image scopes work (its descriptor lives in the
        // standard library, like `Optional`'s); a dependency closure that can
        // reach the stdlib would resolve it structurally to the same result.
        if qualifiedTypeName == "Swift.InlineArray",
           node.kind == .boundGenericStructure,
           let typeList = node.children.first(where: { $0.kind == .typeList }),
           let countNode = typeList.firstChild,
           let elementTypeNode = typeList.children.at(1) {
            return try fixedArrayLayout(
                countNode: countNode,
                elementTypeNode: GenericArgumentEnvironment.markingMetatypesThick(in: elementTypeNode),
                in: originImage
            )
        }
        // For a concrete generic instantiation (`Foo<Int>`, or a nested
        // `Parent<Int>.Inner` whose arguments ride the parent chain) capture
        // the per-level arguments; the base descriptor's field records
        // reference these by `dependentGenericParamType` and are substituted
        // during field reading. A plain non-instantiated `.structure` node
        // yields `.empty`.
        let environment = GenericArgumentEnvironment.make(forInstantiatedTypeNode: node)
        // An imported C value type (e.g. `__C.CGRect`) has no Swift type
        // descriptor, but the using image carries its whole-type layout in a
        // `__swift5_builtin` descriptor. So does the declaring image that of a
        // Swift struct whose layout its attributes decide (`@_alignment`,
        // `@_rawLayout`); a generic one only when no argument matters to it, so
        // the generic-argument-free key holds for every instantiation, as for an
        // enum — once the descriptor resolves, which it does not when two types
        // share the name. Any other struct has no record and falls through to the
        // structural path below.
        if environment.isEmpty || imageUniverse.resolveType(byQualifiedTypeName: qualifiedTypeName) != nil,
           let builtinLayout = originImage.builtinLayoutIndex.layout(forTypeName: qualifiedTypeName) {
            return builtinLayout
        }
        let compute: () throws -> StaticTypeLayout = {
            guard let resolved = self.imageUniverse.resolveType(byQualifiedTypeName: qualifiedTypeName) else {
                throw LayoutResolutionError.unknown(self.imageUniverse.unresolvedTypeReason(forQualifiedTypeName: qualifiedTypeName))
            }
            guard let structDescriptor = resolved.descriptor.struct else {
                throw LayoutResolutionError.unknown(.unsupportedTypeKind(nodeKindName: "non-struct:\(qualifiedTypeName)"))
            }
            // The record of a Swift struct lies in the image declaring it, not in
            // one using it, and that of a C struct a generic type of another image
            // stores lies in the image that names the argument.
            if let definingBuiltinLayout = resolved.image.builtinLayoutIndex.layout(forTypeName: qualifiedTypeName) {
                return definingBuiltinLayout
            }
            if structDescriptor.hasForeignMetadataInitialization,
               let importedTypeLayout = self.imageUniverse.recordedLayout(ofImportedTypeNamed: qualifiedTypeName) {
                return importedTypeLayout
            }
            return try self.computeStructLayout(structDescriptor, in: resolved.image, environment: environment).asStaticTypeLayout()
        }
        if environment.isEmpty {
            return try memoizedNominalLayout(forQualifiedTypeName: qualifiedTypeName, compute: compute)
        }
        return try memoizedInstantiationLayout(
            forInstantiationKey: Self.instantiationKey(of: node, qualifiedTypeName: qualifiedTypeName),
            compute: compute
        )
    }

    /// Resolves a nominal type's layout through the frozen table, the memo
    /// cache, and the in-progress (cycle) guard, invoking `compute` only on a
    /// genuine cache miss. Shared by struct and enum resolution.
    func memoizedNominalLayout(
        forQualifiedTypeName qualifiedTypeName: String,
        compute: () throws -> StaticTypeLayout
    ) throws -> StaticTypeLayout {
        // Frozen stdlib types (Int/String/Array/…) short-circuit before any
        // descriptor recursion — critical for the reference-backed containers.
        if let known = KnownLayoutTable.layout(forFullyQualifiedTypeName: qualifiedTypeName) { return known }
        if let cached = memoizationCache[qualifiedTypeName] { return cached }
        guard !inProgressKeys.contains(qualifiedTypeName) else {
            throw LayoutResolutionError.unknown(.cyclicLayout)
        }
        inProgressKeys.insert(qualifiedTypeName)
        defer { inProgressKeys.remove(qualifiedTypeName) }
        let layout = try compute()
        memoizationCache[qualifiedTypeName] = layout
        return layout
    }

    /// Memoizes a *generic instantiation* keyed by its remangled name, so
    /// `Foo<Int>` and `Foo<String>` are distinct cache and cycle-guard entries.
    /// Unlike `memoizedNominalLayout`, it skips the frozen-table probe — that
    /// table is keyed by bare names only, never by instantiation keys.
    ///
    /// The cycle guard keys by instantiation, so a pathological self-embedding
    /// value-type generic would recurse (a distinct key per level) rather than
    /// trip `cyclicLayout`; a well-formed binary cannot contain an
    /// infinitely-sized value type (the compiler rejects it), so this is safe.
    func memoizedInstantiationLayout(
        forInstantiationKey key: String,
        compute: () throws -> StaticTypeLayout
    ) throws -> StaticTypeLayout {
        if let cached = memoizationCache[key] { return cached }
        guard !inProgressKeys.contains(key) else {
            throw LayoutResolutionError.unknown(.cyclicLayout)
        }
        inProgressKeys.insert(key)
        defer { inProgressKeys.remove(key) }
        let layout = try compute()
        memoizationCache[key] = layout
        return layout
    }

    /// A stable, instantiation-unique cache key for a bound-generic node: its
    /// remangled name (the inverse of demangling, canonical per instantiation),
    /// falling back to a structural description if remangling fails.
    static func instantiationKey(of node: Node, qualifiedTypeName: String) -> String {
        if let mangled = try? mangleAsString(node) { return mangled }
        return qualifiedTypeName + "|" + String(describing: node)
    }

    /// Resolves a field/payload type from its mangled name, first substituting
    /// the enclosing type's generic arguments (`dependentGenericParamType` →
    /// concrete) so a field typed `A` in `Foo<Int>` resolves as `Int`.
    func layout(
        forMangledTypeName mangledTypeName: MangledName,
        in originImage: ImageReference<MachO>,
        environment: GenericArgumentEnvironment
    ) throws -> StaticTypeLayout {
        let typeNode = try recordedTypeNode(forMangledTypeName: mangledTypeName, in: originImage)
        return try layout(forTypeNode: environment.substitutingForLayout(in: typeNode), in: originImage)
    }

    /// Computes the full aggregate layout (field offsets + size/stride) of a
    /// struct from its field descriptor. Also the entry point used by the
    /// top-level calculator. `environment` substitutes generic arguments when
    /// the struct is reached as a concrete bound-generic instantiation.
    func computeStructLayout(
        _ descriptor: StructDescriptor,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment = .empty
    ) throws -> AggregateLayout {
        // Class-bound parameters lay out as one object reference even without
        // a substitution (relevant when a bare generic reference reaches the
        // whole-type path with no argument list).
        let environment = environment.augmented(
            withRequirementFacts: ClassBoundGenericParameterAnalysis.layoutFacts(of: descriptor, in: image, imageUniverse: imageUniverse)
        )
        let fieldLayouts = try fieldLayouts(of: .struct(descriptor), in: image, environment: environment)
        return try BasicLayout.computeOrUnknown(startOffset: 0, startAlignmentMask: 0, fieldLayouts: fieldLayouts)
    }

    // MARK: - Class

    /// Computes the full aggregate layout of a class, starting the accumulator
    /// at the superclass instance size (16 for a root class) and recursing
    /// through Swift superclasses.
    func computeClassLayout(
        _ descriptor: ClassDescriptor,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment = .empty
    ) throws -> AggregateLayout {
        let classIdentity = ClassDescriptorIdentity(image: ObjectIdentifier(image), descriptorOffset: descriptor.offset)
        guard !inProgressClassDescriptors.contains(classIdentity) else {
            throw LayoutResolutionError.unknown(.cyclicLayout)
        }
        inProgressClassDescriptors.insert(classIdentity)
        defer { inProgressClassDescriptors.remove(classIdentity) }
        // Class-bound parameters lay out as one object reference even without
        // a substitution — applied before the superclass computation so
        // `class Sub<Element: AnyObject>: Base<Element>` resolves its start.
        let environment = environment.augmented(
            withRequirementFacts: ClassBoundGenericParameterAnalysis.layoutFacts(of: descriptor, in: image, imageUniverse: imageUniverse)
        )
        let start = try superclassStartLayout(of: descriptor, in: image, environment: environment)
        let fieldLayouts: [StaticTypeLayout]
        do {
            fieldLayouts = try self.fieldLayouts(of: .class(descriptor), in: image, environment: environment)
        } catch let error as LayoutResolutionError {
            // Where the instance ends, which is all a subclass asks for, the
            // class object tells without the fields.
            guard case .unknown(.fieldRecordsUnavailable) = error,
                  let instanceSize = instanceSizeInClassObject(of: descriptor, in: image)
            else { throw error }
            return try BasicLayout.computeOrUnknown(startOffset: instanceSize, startAlignmentMask: start.alignmentMask, fieldLayouts: [])
        }
        let startOffset = classFieldStartOffset(
            of: descriptor,
            in: image,
            superclassInstanceSize: start.instanceSize,
            ownFieldAlignmentMask: fieldLayouts.map(\.alignmentMask).max() ?? 0
        )
        return try BasicLayout.computeOrUnknown(
            startOffset: startOffset,
            startAlignmentMask: start.alignmentMask,
            fieldLayouts: fieldLayouts
        )
    }

    /// The instance size in the class object of a class, or `nil` for a class
    /// that has none in `__objc_classlist`: a generic one, one with generic
    /// ancestry or one with a resilient superclass.
    private func instanceSizeInClassObject(of descriptor: ClassDescriptor, in image: ImageReference<MachO>) -> Int? {
        SwiftClassObjectIndex.shared.runtimeNamesByClassDescriptorOffset(in: image.machO)[descriptor.offset]
            .flatMap { image.objCClassInstanceSizesByBareName[$0]?.instanceSize }
    }

    /// The start offset of a class's own field block, following the runtime's
    /// two authorities.
    ///
    /// A **statically-emitted non-generic** class carries its own
    /// `class_ro_t.instanceStart` in `__objc_classlist` — the compile-time base
    /// its ivars were laid from. When the actual superclass outgrows it (an OS
    /// framework ancestor larger than the compiler assumed), the ObjC runtime
    /// slides the ivars *en masse* by the difference rounded up to the class's
    /// **maximum own-ivar alignment** (objc4 `moveIvars`), preserving the
    /// compile-time relative layout — so the field block does *not* start at
    /// the raw superclass size the Swift value-layout rule would use. A
    /// dyld-cache-resident image carries the pre-slid final `instanceStart`
    /// (the cache builder has realized the class), where the superclass never
    /// outgrows it and the value is used as-is.
    ///
    /// A class **absent from the classlist** — generic (instantiated from a
    /// pattern) or singleton-initialized (resilient superclass) — is laid out
    /// by the Swift runtime instead (`initClassFieldOffsetVector`, which
    /// starts at the exact superclass instance size with per-field alignment
    /// only), so the existing rule stands.
    ///
    /// The classlist table is keyed by the qualified name its `_TtC…` runtime
    /// name demangles to. A class the source renamed (`@objc(MyController)`,
    /// routine in app binaries) demangles to nothing there, so a miss asks
    /// the renamed-class index by descriptor (evolution proposal
    /// `objc-custom-class-name`).
    func classFieldStartOffset(
        of descriptor: ClassDescriptor,
        in image: ImageReference<MachO>,
        superclassInstanceSize: Int,
        ownFieldAlignmentMask: Int
    ) -> Int {
        guard !descriptor.layout.flags.isGeneric else { return superclassInstanceSize }
        let classListInstanceStart = (try? SymbolicDemangler.demangleContext(
            for: TypeContextDescriptorWrapper.class(descriptor).asContextDescriptorWrapper,
            in: image.machO.context
        ))
            .flatMap { LayoutTypeNaming.nominalQualifiedName(of: $0) }
            // A name the image's descriptors share — same-named private
            // classes a stripped image no longer tells apart — finds no
            // class of its own.
            .flatMap { image.ambiguousQualifiedTypeNames.contains($0) ? nil : image.swiftClassInstanceStartsByQualifiedName[$0] }
        guard let ownInstanceStart = classListInstanceStart
            ?? SwiftClassObjectIndex.shared.renamedClassInstanceStart(forClassDescriptorOffset: descriptor.offset, in: image.machO)
        else { return superclassInstanceSize }
        guard superclassInstanceSize > ownInstanceStart else { return ownInstanceStart }
        let slide = (superclassInstanceSize - ownInstanceStart + ownFieldAlignmentMask) & ~ownFieldAlignmentMask
        return ownInstanceStart + slide
    }

    func superclassStartLayout(
        of descriptor: ClassDescriptor,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment = .empty
    ) throws -> (instanceSize: Int, alignmentMask: Int) {
        guard
            let superclassMangledName = try descriptor.superclassTypeMangledName(in: image.machO.context),
            !superclassMangledName.isEmpty
        else {
            // Root class: sizeof(HeapObject) == isa + refcount == 16, 8-aligned.
            return (16, 7)
        }
        let demangledSuperclassNode: Node
        do {
            demangledSuperclassNode = try SymbolicDemangler.demangleType(for: superclassMangledName, in: image.machO.context)
        } catch {
            throw LayoutResolutionError.unknown(.demangleFailure)
        }
        // Substitute this class's generic arguments into the superclass
        // reference first, so `class Sub<T>: Base<T>` instantiated as `Sub<Int>`
        // resolves its superclass as `Base<Int>` (and then binds Base's own
        // parameter to `Int` below).
        let superclassNode = environment.substituting(in: demangledSuperclassNode)
        // An Objective-C ancestor (e.g. `NSObject`) has no Swift descriptor; its
        // mangled name demangles to `__C.<Name>`. Start this class's own fields
        // at the ObjC class's instance size, read from the ObjC class index.
        // Checked *before* the Swift lookup below, which would otherwise fold the
        // entire dependency closure on a name it can never define.
        if let objCClassBareName = NodeTypeNaming.objCClassBareName(of: superclassNode) {
            guard let objCStartLayout = imageUniverse.resolveObjCClassInstanceSize(byBareName: objCClassBareName) else {
                throw LayoutResolutionError.unknown(.objCAncestorUnresolved(className: objCClassBareName))
            }
            return objCStartLayout
        }
        guard
            let qualifiedTypeName = LayoutTypeNaming.nominalQualifiedName(of: superclassNode),
            let resolved = imageUniverse.resolveType(byQualifiedTypeName: qualifiedTypeName),
            let superclassDescriptor = resolved.descriptor.class
        else {
            // Two of the image's classes the name does not tell apart.
            if let qualifiedTypeName = LayoutTypeNaming.nominalQualifiedName(of: superclassNode),
               case .ambiguousTypeName = imageUniverse.unresolvedTypeReason(forQualifiedTypeName: qualifiedTypeName) {
                throw LayoutResolutionError.unknown(.ambiguousTypeName(qualifiedTypeName: qualifiedTypeName))
            }
            // A cross-module resilient Swift superclass not reachable in the
            // current scope (resolved by the dependency closure).
            throw LayoutResolutionError.unknown(.resilientFieldUnresolved)
        }
        // The superclass's own generic arguments come from the (substituted)
        // superclass node: `Base<Int>` binds Base's parameters to `Int`.
        let superclassEnvironment = GenericArgumentEnvironment.make(forInstantiatedTypeNode: superclassNode)
        let superclassAggregate = try computeClassLayout(superclassDescriptor, in: resolved.image, environment: superclassEnvironment)
        // A subclass starts where the superclass instance ends (its size, not
        // its stride: classes carry no trailing value padding).
        return (superclassAggregate.size, superclassAggregate.alignmentMask)
    }

    // MARK: - Tuple

    private func tupleLayout(forNode node: Node, in originImage: ImageReference<MachO>) throws -> StaticTypeLayout {
        var elementLayouts: [StaticTypeLayout] = []
        for element in node.children {
            guard let elementTypeNode = element.first(of: .type) else { continue }
            // A pack expansion that survived substitution means its count was
            // never concretely bound (a bare generic context, a depth > 0
            // parameter): the tuple's very arity is unknown.
            if elementTypeNode.firstChild?.kind == .packExpansion {
                throw LayoutResolutionError.unknown(.genericParameterUnsubstituted)
            }
            elementLayouts.append(try layout(forTypeNode: elementTypeNode, in: originImage))
        }
        // A tuple takes its extra inhabitants from the element with the most
        // (runtime `swift_getTupleTypeMetadata`), which `BasicLayout.compute`
        // now derives for every value aggregate; size/stride/alignment fold
        // through `performBasicLayout` as usual.
        return try BasicLayout.computeOrUnknown(startOffset: 0, startAlignmentMask: 0, fieldLayouts: elementLayouts)
            .asStaticTypeLayout()
    }

    // MARK: - Shared field reading

    /// Throws `unknown` for a type whose fields or cases its image does not
    /// record (`-disable-reflection-metadata`).
    ///
    /// The descriptor's pointer to the records is null then, and following it
    /// all the same lands in the descriptor itself, which reads like a type
    /// without fields: a struct took no room and the fields behind it were
    /// placed too low, with nothing to tell.
    func requireFieldRecords(of typeDescriptor: TypeContextDescriptorWrapper, in image: ImageReference<MachO>) throws {
        let descriptor = typeDescriptor.typeContextDescriptor
        guard descriptor.layout.fieldDescriptor.relativeOffset == 0 else { return }
        // A struct or class still counts its fields, and none are none — but for
        // a `@_rawLayout` struct, which has storage and no field, and a C type,
        // whose storage Swift need not see.
        let declaredFieldCount = typeDescriptor.struct?.numFields ?? typeDescriptor.class?.numFields
        if declaredFieldCount == 0, !descriptor.layout.flags.hasInvertibleProtocols, !descriptor.hasForeignMetadataInitialization { return }
        guard
            let node = try? SymbolicDemangler.demangleContext(for: typeDescriptor.asContextDescriptorWrapper, in: image.machO.context),
            let qualifiedTypeName = LayoutTypeNaming.nominalQualifiedName(of: node)
        else {
            throw LayoutResolutionError.unknown(.demangleFailure)
        }
        throw LayoutResolutionError.unknown(.fieldRecordsUnavailable(qualifiedTypeName: qualifiedTypeName))
    }

    /// The records of a type's fields or cases, in declaration order. Throws
    /// `unknown` when its image has none (``requireFieldRecords(of:in:)``).
    func fieldRecords(of typeDescriptor: TypeContextDescriptorWrapper, in image: ImageReference<MachO>) throws -> [FieldRecord] {
        try requireFieldRecords(of: typeDescriptor, in: image)
        let context = image.machO.context
        return try typeDescriptor.typeContextDescriptor.fieldDescriptor(in: context).records(in: context)
    }

    /// Resolves the layout of every field of a struct or class, in declaration
    /// order.
    private func fieldLayouts(
        of typeDescriptor: TypeContextDescriptorWrapper,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment = .empty
    ) throws -> [StaticTypeLayout] {
        let records = try fieldRecords(of: typeDescriptor, in: image)
        var fieldLayouts: [StaticTypeLayout] = []
        fieldLayouts.reserveCapacity(records.count)
        for record in records {
            let mangledTypeName = try record.mangledTypeName(in: image.machO.context)
            let fieldLayout = try layout(forMangledTypeName: mangledTypeName, in: image, environment: environment)
            fieldLayouts.append(try Self.isRawLayoutStorageRecord(record, in: image) ? Self.rawLayoutStorage(likeTypeLayout: fieldLayout) : fieldLayout)
        }
        return fieldLayouts
    }

    /// The storage a `@_rawLayout(like: T)` struct describes through its
    /// **artificial** field record (Swift 6.4 emits one, named `_rawLayout`,
    /// so offline tools can size the type; the struct has no stored
    /// properties). It takes the like type's size, stride and alignment
    /// but none of its extra inhabitants — raw storage is opaque, so
    /// `Optional<_Cell<UnsafePointer<Int>>>` needs a tag byte (RemoteInspection
    /// fixed the same mistake in 6.4). Raw-layout types are never
    /// bitwise-borrowable and are always addressable-for-dependencies
    /// (SIL `TypeLowering` sets it unconditionally for `RawLayoutAttr`).
    /// Whether the value moves as its like type (`movesAsLike`) is not
    /// recorded in the binary, so bitwise-takability follows the like type — a
    /// flag-only divergence that moves no offset.
    /// The name a Swift 6.4 compiler gives the artificial record (the same
    /// literal `SwiftDeclarationRendering.FieldRecordRendering` uses; this
    /// module sits below it). The artificial flag alone is not enough: an
    /// actor's `$defaultActor` storage is artificial too and is a real field.
    static var rawLayoutStorageFieldName: String { "_rawLayout" }

    static func isRawLayoutStorageRecord(_ record: FieldRecord, in image: ImageReference<MachO>) throws -> Bool {
        guard record.flags.contains(.isArtificial) else { return false }
        return try record.fieldName(in: image.machO.context) == rawLayoutStorageFieldName
    }

    static func rawLayoutStorage(likeTypeLayout: StaticTypeLayout) -> StaticTypeLayout {
        StaticTypeLayout(
            size: likeTypeLayout.size,
            stride: likeTypeLayout.stride,
            alignmentMask: likeTypeLayout.alignmentMask,
            extraInhabitantCount: 0,
            isBitwiseTakable: likeTypeLayout.isBitwiseTakable,
            isBitwiseBorrowable: false,
            isAddressableForDependencies: true
        )
    }
}
