import MachOKit
import MachOSwiftSection
@_spi(Internals) import SwiftInspection
import Demangling

/// The layout of `Optional<Wrapped>` and how it spells `nil`.
public struct StaticOptionalLayout: Sendable, Hashable {
    /// How `nil` is told from a value.
    public enum NoneEncoding: Sendable, Hashable {
        /// `Wrapped` has no extra inhabitant to lend: a tag byte follows it at
        /// `offset`, 1 for `nil` and 0 for a value, never anything else.
        case tagByte(offset: Int)
        /// `nil` is extra inhabitant number 0 of `Wrapped`.
        case extraInhabitant(FixedBytePattern)
        /// `nil` is extra inhabitant number 0 of `Wrapped`, whose bytes are not
        /// known. The layouts are: a type whose size is in doubt is not answered
        /// at all, its question throws.
        case unresolved(ExtraInhabitantError)
    }

    /// The size, stride and alignment are certain. `extraInhabitantCount` is the
    /// least there are: a field recorded as `OpaquePointer` counts as one, though it
    /// may be a C++ foreign reference, which has more. Ask for the layout of the
    /// outer `Optional` rather than work it out from this number.
    public let layout: StaticTypeLayout
    /// As for ``layout``.
    public let wrappedLayout: StaticTypeLayout
    public let noneEncoding: NoneEncoding

    public init(layout: StaticTypeLayout, wrappedLayout: StaticTypeLayout, noneEncoding: NoneEncoding) {
        self.layout = layout
        self.wrappedLayout = wrappedLayout
        self.noneEncoding = noneEncoding
    }

    /// The bytes compiled code looks at to tell `nil` from a value. A value
    /// other than `nil` never holds them, so bytes that differ mean a value.
    /// `nil` when they are not known.
    public var testedNonePattern: FixedBytePattern? {
        switch noneEncoding {
        case .tagByte(let offset): FixedBytePattern(bytes: [.init(offset: offset, value: 1)])
        case .extraInhabitant(let pattern): pattern
        case .unresolved: nil
        }
    }

    /// Every byte of the value after code that knows its layout stored `nil`:
    /// the tested bytes, and zero everywhere else.
    ///
    /// Generic code, and another module's code handling a resilient type, stores
    /// through a value witness instead. That writes the same bytes when `nil` is
    /// a tag byte, but the tested ones alone when it is an extra inhabitant.
    public var storedNoneBytes: [UInt8]? {
        guard let testedNonePattern else { return nil }
        var storedBytes = [UInt8](repeating: 0, count: layout.size)
        for byte in testedNonePattern.bytes {
            storedBytes[byte.offset] = byte.value
        }
        return storedBytes
    }
}

extension StaticLayoutCalculator {
    /// The layout of `Optional` around the type `wrappedTypeNode` names.
    ///
    /// - Parameters:
    ///   - wrappedTypeNode: The type inside the `Optional`, with or without its
    ///     `.type` wrapper.
    ///   - contextDescriptor: The type whose field or payload the `Optional` is.
    ///     Its requirement signature lays out a parameter `binding` leaves open:
    ///     the `Element` of `enum Content<Element: AnyObject>` is one reference.
    ///   - binding: The arguments for the generic parameters the node names.
    /// - Throws: The reason when the layout of the wrapped type is not known or in
    ///   doubt: ``ExtraInhabitantError/layoutUnknown(_:)``, one of the cases about
    ///   missing records, or ``ExtraInhabitantError/unsupportedArchitecture`` for a
    ///   32-bit image. Bytes alone that are not known leave
    ///   ``StaticOptionalLayout/noneEncoding`` unresolved.
    public func optionalLayout(
        forWrappedTypeNode wrappedTypeNode: Node,
        inContextOfDescriptor contextDescriptor: TypeContextDescriptorWrapper? = nil,
        genericArgumentBinding binding: GenericArgumentBinding? = nil
    ) throws(ExtraInhabitantError) -> StaticOptionalLayout {
        let environment = environment(inContextOfDescriptor: contextDescriptor, genericArgumentBinding: binding)
        return try optionalLayout(forSubstitutedWrappedTypeNode: environment.substitutingForLayout(in: wrappedTypeNode))
    }

    /// The layout of the type `mangledTypeName` names, as a field record spells
    /// it, or `nil` when that is no `Optional`.
    ///
    /// Takes its context and arguments, and throws, as
    /// ``optionalLayout(forWrappedTypeNode:inContextOfDescriptor:genericArgumentBinding:)``
    /// does.
    public func optionalLayout(
        forMangledTypeName mangledTypeName: MangledName,
        inContextOfDescriptor contextDescriptor: TypeContextDescriptorWrapper? = nil,
        genericArgumentBinding binding: GenericArgumentBinding? = nil
    ) throws(ExtraInhabitantError) -> StaticOptionalLayout? {
        let typeNode: Node
        do {
            typeNode = try SymbolicDemangler.demangleType(for: mangledTypeName, in: imageUniverse.rootImage.machO.context)
        } catch {
            throw .layoutUnknown(.demangleFailure)
        }
        let environment = environment(inContextOfDescriptor: contextDescriptor, genericArgumentBinding: binding)
        guard let wrappedTypeNode = resolver.wrappedTypeNode(ofOptional: environment.substitutingForLayout(in: typeNode)) else { return nil }
        return try optionalLayout(forSubstitutedWrappedTypeNode: wrappedTypeNode)
    }

    /// The bytes of extra inhabitant number `index`, counted from 0, of the type
    /// `typeNode` names: a bit pattern no value of the type has, which an
    /// enum around it uses for an empty case.
    ///
    /// The extra inhabitants of a type are consecutive little-endian integers in
    /// the same bytes, number `index` being number 0 plus `index`; the first and
    /// the last bound the range. A type whose are not, a multi-payload enum, is
    /// refused.
    ///
    /// Takes its context and arguments as
    /// ``optionalLayout(forWrappedTypeNode:inContextOfDescriptor:genericArgumentBinding:)``
    /// does.
    public func extraInhabitantPattern(
        at index: Int,
        ofTypeNode typeNode: Node,
        inContextOfDescriptor contextDescriptor: TypeContextDescriptorWrapper? = nil,
        genericArgumentBinding binding: GenericArgumentBinding? = nil
    ) throws(ExtraInhabitantError) -> FixedBytePattern {
        let typeNode = environment(inContextOfDescriptor: contextDescriptor, genericArgumentBinding: binding).substitutingForLayout(in: typeNode)
        let image = imageUniverse.rootImage
        let run: ExtraInhabitantRun?
        do {
            run = try resolver.answer(
                readingOpaquePointerFields: resolver.opaquePointerFields(storedIn: typeNode, in: image),
                isSettled: { (ownRun: ExtraInhabitantRun?, otherRun: ExtraInhabitantRun?) in ownRun == otherRun },
                isSame: { (ownRun: ExtraInhabitantRun?, otherRun: ExtraInhabitantRun?) in
                    guard let pattern = try? ownRun?.pattern(at: index) else { return false }
                    return pattern == (try? otherRun?.pattern(at: index))
                }
            ) {
                try $0.extraInhabitantRun(forTypeNode: typeNode, in: image)
            }
        } catch {
            throw ExtraInhabitantError(error)
        }
        guard let run else { throw .indexOutOfRange(count: 0) }
        return try run.pattern(at: index)
    }

    private func environment(
        inContextOfDescriptor contextDescriptor: TypeContextDescriptorWrapper?,
        genericArgumentBinding binding: GenericArgumentBinding?
    ) -> GenericArgumentEnvironment {
        let environment = binding.map { GenericArgumentEnvironment.make(forBinding: $0) } ?? .empty
        guard let contextDescriptor else { return environment }
        return environment.augmented(
            withRequirementFacts: ClassBoundGenericParameterAnalysis.layoutFacts(
                of: contextDescriptor.typeContextDescriptor,
                in: imageUniverse.rootImage,
                imageUniverse: imageUniverse
            )
        )
    }

    private func optionalLayout(forSubstitutedWrappedTypeNode wrappedTypeNode: Node) throws(ExtraInhabitantError) -> StaticOptionalLayout {
        let image = imageUniverse.rootImage
        guard StaticTypeLayoutResolver<MachO>.layoutEngineCovers(image.machO.header.cpuType) else { throw .unsupportedArchitecture }
        do {
            return try resolver.answer(
                readingOpaquePointerFields: resolver.opaquePointerFields(storedIn: wrappedTypeNode, in: image),
                isSettled: { (ownLayout: StaticOptionalLayout, otherLayout: StaticOptionalLayout) in ownLayout == otherLayout },
                isSame: { (ownLayout: StaticOptionalLayout, otherLayout: StaticOptionalLayout) in ownLayout.hasSameBytes(as: otherLayout) }
            ) {
                try $0.optionalLayout(forWrappedTypeNode: wrappedTypeNode, in: image)
            }
        } catch {
            throw ExtraInhabitantError(error)
        }
    }
}

extension StaticOptionalLayout {
    /// Whether both place and write `nil` alike, whatever number of extra
    /// inhabitants is left over.
    fileprivate func hasSameBytes(as other: Self) -> Bool {
        noneEncoding == other.noneEncoding
            && layout.size == other.layout.size && layout.alignmentMask == other.layout.alignmentMask
            && wrappedLayout.size == other.wrappedLayout.size
    }
}

extension StaticTypeLayoutResolver {
    /// The layout of `Optional` around a type whose records were checked.
    fileprivate func optionalLayout(forWrappedTypeNode wrappedTypeNode: Node, in image: ImageReference<MachO>) throws -> StaticOptionalLayout {
        let wrappedLayout = try layout(forTypeNode: wrappedTypeNode, in: image)
        let noneEncoding: StaticOptionalLayout.NoneEncoding
        do {
            if let run = try extraInhabitantRun(forTypeNode: wrappedTypeNode, in: image) {
                noneEncoding = .extraInhabitant(try run.pattern(at: 0))
            } else {
                noneEncoding = .tagByte(offset: wrappedLayout.size)
            }
        } catch {
            noneEncoding = .unresolved(ExtraInhabitantError(error))
        }
        return StaticOptionalLayout(
            layout: Self.singlePayloadEnumLayout(payload: wrappedLayout, emptyCaseCount: 1),
            wrappedLayout: wrappedLayout,
            noneEncoding: noneEncoding
        )
    }
}
