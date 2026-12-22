import Foundation
import MachOKit
import MachOBase
import MemberwiseInit
import SwiftSectionUtilities

public typealias GenericContext = TargetGenericContext<GenericContextDescriptorHeader>

public typealias TypeGenericContext = TargetGenericContext<TypeGenericContextDescriptorHeader>

@MemberwiseInit(.private)
public struct TargetGenericContext<Header: GenericContextDescriptorHeaderProtocol>: Sendable {
    public let offset: Int
    public private(set) var size: Int = 0
    public private(set) var header: Header

    public private(set) var parameters: [GenericParamDescriptor] = []
    public private(set) var requirements: [GenericRequirementDescriptor] = []
    public private(set) var typePackHeader: GenericPackShapeHeader?
    public private(set) var typePacks: [GenericPackShapeDescriptor] = []
    public private(set) var valueHeader: GenericValueHeader?
    public private(set) var values: [GenericValueDescriptor] = []

    public private(set) var parentParameters: [[GenericParamDescriptor]] = []
    public private(set) var parentRequirements: [[GenericRequirementDescriptor]] = []
    public private(set) var parentTypePacks: [[GenericPackShapeDescriptor]] = []
    public private(set) var parentValues: [[GenericValueDescriptor]] = []

    public private(set) var conditionalInvertibleProtocolSet: InvertibleProtocolSet?
    public private(set) var conditionalInvertibleProtocolsRequirementsCount: InvertibleProtocolsRequirementCount?
    public private(set) var conditionalInvertibleProtocolsRequirements: [GenericRequirementDescriptor] = []

    public private(set) var depth: Int = 0

    /// The generic parameters introduced by this level of the type context.
    ///
    /// The raw `parameters` array emitted by the Swift compiler is cumulative:
    /// a nested type descriptor stores every parameter visible in its scope
    /// (both inherited from enclosing contexts and newly declared). Each
    /// parent descriptor's `parameters` array is similarly cumulative, so the
    /// count of the *nearest* parent's `parameters` already equals the total
    /// number of inherited parameters. Using `parentParameters.last?.count`
    /// correctly drops exactly the inherited prefix to leave only the params
    /// this context itself introduces.
    public var currentParameters: [GenericParamDescriptor] {
        let inheritedCount = parentParameters.last?.count ?? 0
        return .init(parameters.dropFirst(inheritedCount))
    }

    /// Requirements newly introduced at this scope (excludes those inherited
    /// from parent generic contexts).
    ///
    /// `requirements` is cumulative across the entire parent chain — the
    /// Swift compiler emits `sig->getRequirementsWithInverses` for the full
    /// canonical signature in scope (see `swift/lib/IRGen/GenMeta.cpp:7342`).
    /// Each entry of `parentRequirements` is similarly cumulative for its
    /// level, so the immediate parent's count (`parentRequirements.last?.count`)
    /// is exactly the number of inherited requirements to drop. Using
    /// `parentRequirements.flatMap { $0 }.count` instead would double-count
    /// inherited entries at depth ≥ 2 and silently drop the requirements
    /// introduced at this level. This mirrors the formula used by
    /// `currentParameters`.
    public var currentRequirements: [GenericRequirementDescriptor] {
        .init(requirements.dropFirst(parentRequirements.last?.count ?? 0))
    }

    public var currentTypePacks: [GenericPackShapeDescriptor] {
        let inheritedCount = parentTypePacks.last?.count ?? 0
        return .init(typePacks.dropFirst(inheritedCount))
    }

    public var currentValues: [GenericValueDescriptor] {
        let inheritedCount = parentValues.last?.count ?? 0
        return .init(values.dropFirst(inheritedCount))
    }

    public var allParameters: [[GenericParamDescriptor]] {
        currentParameters.isEmpty ? parentParameters : parentParameters.appending(currentParameters)
    }

    public var allRequirements: [[GenericRequirementDescriptor]] {
        currentRequirements.isEmpty ? parentRequirements : parentRequirements.appending(currentRequirements)
    }

    public var allTypePacks: [[GenericPackShapeDescriptor]] {
        currentTypePacks.isEmpty ? parentTypePacks : parentTypePacks.appending(currentTypePacks)
    }

    public var allValues: [[GenericValueDescriptor]] {
        currentValues.isEmpty ? parentValues : parentValues.appending(currentValues)
    }

    public func asGenericContext() -> GenericContext {
        .init(
            offset: offset,
            size: size,
            header: .init(
                layout: .init(
                    numParams: header.numParams,
                    numRequirements: header.numRequirements,
                    numKeyArguments: header.numKeyArguments,
                    flags: header.flags
                ),
                offset: header.offset
            ),
            parameters: parameters,
            requirements: requirements,
            typePackHeader: typePackHeader,
            typePacks: typePacks,
            valueHeader: valueHeader,
            values: values,
            parentParameters: parentParameters,
            parentRequirements: parentRequirements,
            parentTypePacks: parentTypePacks,
            parentValues: parentValues,
            conditionalInvertibleProtocolSet: conditionalInvertibleProtocolSet,
            conditionalInvertibleProtocolsRequirementsCount: conditionalInvertibleProtocolsRequirementsCount,
            conditionalInvertibleProtocolsRequirements: conditionalInvertibleProtocolsRequirements,
            depth: depth
        )
    }

    public init(contextDescriptor: some ContextDescriptorProtocol, in context: some ReadingContext) throws {
        try self.init(contextDescriptor: contextDescriptor, readingParents: true, in: context)
    }

    /// `readingParents`: whether to read the generic contexts of the
    /// descriptor's parents too. A parent's own are read without theirs —
    /// all that is taken from it is what it declares — so a chain is walked
    /// once, not once per generic parent.
    private init(contextDescriptor: some ContextDescriptorProtocol, readingParents: Bool, in context: some ReadingContext) throws {
        var currentOffset = contextDescriptor.offset + contextDescriptor.layoutSize
        let genericContextOffset = currentOffset
        self.offset = genericContextOffset

        let headerAddress = try context.addressFromOffset(currentOffset)
        let header: Header = try context.readWrapperElement(at: headerAddress)
        currentOffset.offset(of: Header.self)
        self.header = header

        try initializeWithContext(contextDescriptor: contextDescriptor, currentOffset: &currentOffset, in: context)

        var depth = 0
        var parent = readingParents ? try contextDescriptor.parent(in: context)?.resolved : nil
        var parentParameters: [[GenericParamDescriptor]] = []
        var parentRequirements: [[GenericRequirementDescriptor]] = []
        var parentTypePacks: [[GenericPackShapeDescriptor]] = []
        var parentValues: [[GenericValueDescriptor]] = []
        var walkedParentCount = 0
        while let currentParent = parent {
            walkedParentCount += 1
            guard walkedParentCount <= ContextDescriptorParentChain.maximumLength else {
                throw MachOSwiftSectionError.parentChainTooLong(contextDescriptorOffset: contextDescriptor.offset)
            }
            if let parentDescriptor = currentParent.validParentGenericContextDescriptor, parentDescriptor.layout.flags.isGeneric {
                // A type's generic context has a header of its own, as
                // `TypeContextDescriptorProtocol.genericContext(in:)` reads it.
                let genericContext: GenericContext = if let typeDescriptor = parentDescriptor as? any TypeContextDescriptorProtocol {
                    try TypeGenericContext(contextDescriptor: typeDescriptor, readingParents: false, in: context).asGenericContext()
                } else {
                    try GenericContext(contextDescriptor: parentDescriptor, readingParents: false, in: context)
                }
                parentParameters.append(genericContext.parameters)
                parentRequirements.append(genericContext.requirements)
                parentTypePacks.append(genericContext.typePacks)
                parentValues.append(genericContext.values)
                depth += 1
            }
            parent = try currentParent.parent(in: context)?.resolved
        }
        self.parentParameters = parentParameters.reversed()
        self.parentRequirements = parentRequirements.reversed()
        self.parentTypePacks = parentTypePacks.reversed()
        self.parentValues = parentValues.reversed()
        self.depth = depth
    }

    private mutating func initializeWithContext(contextDescriptor: some ContextDescriptorProtocol, currentOffset: inout Int, in context: some ReadingContext) throws {
        if header.numParams > 0 {
            let parametersAddress = try context.addressFromOffset(currentOffset)
            let parameters: [GenericParamDescriptor] = try context.readWrapperElements(at: parametersAddress, numberOfElements: .init(header.numParams))
            
            currentOffset.offset(of: GenericParamDescriptor.self, numbersOfElements: Int(header.numParams))
            currentOffset.align(to: 4)
            self.parameters = parameters
        } else {
            parameters = []
        }

        if header.numRequirements > 0 {
            let requirementsAddress = try context.addressFromOffset(currentOffset)
            let requirements: [GenericRequirementDescriptor] = try context.readWrapperElements(at: requirementsAddress, numberOfElements: .init(header.numRequirements))
            currentOffset.offset(of: GenericRequirementDescriptor.self, numbersOfElements: Int(header.numRequirements))
            self.requirements = requirements
        } else {
            requirements = []
        }

        if header.flags.contains(.hasTypePacks) {
            let typePackHeaderAddress = try context.addressFromOffset(currentOffset)
            let typePackHeader: GenericPackShapeHeader = try context.readWrapperElement(at: typePackHeaderAddress)
            currentOffset.offset(of: GenericPackShapeHeader.self)
            self.typePackHeader = typePackHeader

            let typePacksAddress = try context.addressFromOffset(currentOffset)
            let typePacks: [GenericPackShapeDescriptor] = try context.readWrapperElements(at: typePacksAddress, numberOfElements: .init(typePackHeader.numPacks))
            currentOffset.offset(of: GenericPackShapeDescriptor.self, numbersOfElements: Int(typePackHeader.numPacks))
            self.typePacks = typePacks
        } else {
            typePackHeader = nil
            typePacks = []
        }

        if header.flags.contains(.hasConditionalInvertedProtocols) {
            let setAddress = try context.addressFromOffset(currentOffset)
            let conditionalInvertibleProtocolSet: InvertibleProtocolSet = try context.readElement(at: setAddress)
            currentOffset.offset(of: InvertibleProtocolSet.self)
            self.conditionalInvertibleProtocolSet = conditionalInvertibleProtocolSet

            // See the matching comment in the `Readable` init: counts are a
            // `popcount(set)`-length cumulative UInt16 array, not a single
            // UInt16, and the trailing `GenericRequirementDescriptor` array
            // must be 4-byte aligned.
            let numberOfCountEntries = conditionalInvertibleProtocolSet.rawValue.nonzeroBitCount
            var cumulativeCount: UInt16 = 0
            for _ in 0..<numberOfCountEntries {
                let countAddress = try context.addressFromOffset(currentOffset)
                let countEntry: InvertibleProtocolsRequirementCount = try context.readElement(at: countAddress)
                currentOffset.offset(of: InvertibleProtocolsRequirementCount.self)
                cumulativeCount = countEntry.rawValue
            }
            self.conditionalInvertibleProtocolsRequirementsCount = .init(rawValue: cumulativeCount)

            currentOffset.align(to: 4)
            let reqsAddress = try context.addressFromOffset(currentOffset)
            let conditionalInvertibleProtocolsRequirements: [GenericRequirementDescriptor] = try context.readWrapperElements(at: reqsAddress, numberOfElements: .init(cumulativeCount))
            currentOffset.offset(of: GenericRequirementDescriptor.self, numbersOfElements: Int(cumulativeCount))
            self.conditionalInvertibleProtocolsRequirements = conditionalInvertibleProtocolsRequirements
        } else {
            conditionalInvertibleProtocolSet = nil
            conditionalInvertibleProtocolsRequirementsCount = nil
            conditionalInvertibleProtocolsRequirements = []
        }

        if header.flags.contains(.hasValues) {
            let valueHeaderAddress = try context.addressFromOffset(currentOffset)
            let valueHeader: GenericValueHeader = try context.readWrapperElement(at: valueHeaderAddress)
            currentOffset.offset(of: GenericValueHeader.self)
            self.valueHeader = valueHeader

            let valuesAddress = try context.addressFromOffset(currentOffset)
            let values: [GenericValueDescriptor] = try context.readWrapperElements(at: valuesAddress, numberOfElements: .init(valueHeader.numValues))
            currentOffset.offset(of: GenericValueDescriptor.self, numbersOfElements: Int(valueHeader.numValues))
            self.values = values
        } else {
            valueHeader = nil
            values = []
        }
        size = currentOffset - offset
    }
}

extension ContextDescriptorWrapper {
    fileprivate var validParentGenericContextDescriptor: (any ContextDescriptorProtocol)? {
        switch self {
        case .type:
            return typeContextDescriptor
        case .extension(let extensionContextDescriptor):
            return extensionContextDescriptor
        default:
            return nil
        }
    }
}

extension Array {
    func appending(_ element: Element) -> Self {
        var copy = self
        copy.append(element)
        return copy
    }
}

// MARK: - ReadingContext Support

extension TargetGenericContext {
    public func uniqueCurrentRequirements(in context: some ReadingContext) -> [GenericRequirementDescriptor] {
        let parentRequirements = parentRequirements.flatMap { $0 }
        var currentRequirements: [GenericRequirementDescriptor] = []
        for requirement in requirements {
            if !parentRequirements.contains(where: { $0.isContentEqual(to: requirement, in: context) }) {
                currentRequirements.append(requirement)
            }
        }
        return currentRequirements
    }
}
