import Foundation
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    // MARK: - Generic instantiation

    /// A generic type's context header: where the runtime caches its
    /// instantiations, and the pattern it instantiates them from — a class
    /// pattern for a class, a value pattern for a struct or an enum.
    func describe(_ header: TypeGenericContextDescriptorHeader, of wrapper: TypeContextDescriptorWrapper) -> ABIRecord {
        makeRecord("TypeGenericContextDescriptorHeader", at: header.offset) { record in
            record.position("offset") { header.offset }
            record.layout { header.layout }
            record.position("instantiationCache") { header.resolvedDirectOffset(from: \.instantiationCache) }
            record.position("defaultInstantiationPattern") { header.resolvedDirectOffset(from: \.defaultInstantiationPattern) }
            record.child {
                guard let patternOffset = header.resolvedDirectOffset(from: \.defaultInstantiationPattern) else { return nil }
                let patternAddress = try context.addressFromOffset(patternOffset)
                if wrapper.isClass {
                    let pattern: GenericClassMetadataPattern = try context.readWrapperElement(at: patternAddress)
                    return describe(pattern)
                }
                let pattern: GenericValueMetadataPattern = try context.readWrapperElement(at: patternAddress)
                return describe(pattern)
            }
        }
    }

    /// The members every instantiation pattern shares
    /// (`GenericMetadataPatternProtocol`), with its trailing partial patterns.
    func describeGenericMetadataPattern(_ pattern: some GenericMetadataPatternProtocol) -> ABIRecord {
        makeRecord("GenericMetadataPatternProtocol", at: pattern.offset) { record in
            record.value("hasExtraDataPattern") { pattern.hasExtraDataPattern }
            record.value("hasTrailingFlags") { pattern.hasTrailingFlags }
            // Where partial patterns would start; with none it is the end of
            // the pattern, which names whatever record follows.
            record.position("partialPatternsOffset") { () -> Int? in
                pattern.numberOfTrailingPartialPatterns > 0 ? pattern.partialPatternsOffset : nil
            }
            record.value("size") { pattern.size }
            record.position("extraDataPattern") { try pattern.extraDataPattern(in: context)?.offset }
            record.value("partialPatterns") { try pattern.partialPatterns(in: context).map { describe($0) } }
        }
    }

    func describe(_ pattern: GenericValueMetadataPattern) -> ABIRecord {
        makeRecord("GenericValueMetadataPattern", at: pattern.offset) { record in
            record.position("offset") { pattern.offset }
            record.layout { pattern.layout }
            record.position("instantiationFunction") { pattern.resolvedDirectOffset(from: \.instantiationFunction) }
            record.position("completionFunction") { pattern.resolvedDirectOffset(from: \.completionFunction) }
            record.value("numberOfTrailingPartialPatterns") { pattern.numberOfTrailingPartialPatterns }
            record.described("metadataKind") { pattern.metadataKind }
            record.value("valueWitnessesIsIndirect") { pattern.valueWitnessesIsIndirect }
            record.position("valueWitnessesOffset") { pattern.valueWitnessesOffset }
            record.position("valueWitnessesAddress") { try pattern.valueWitnessesAddress(in: context) }
            record.child { describeGenericMetadataPattern(pattern) }
        }
    }

    func describe(_ pattern: GenericClassMetadataPattern) -> ABIRecord {
        makeRecord("GenericClassMetadataPattern", at: pattern.offset) { record in
            record.position("offset") { pattern.offset }
            record.layout { pattern.layout }
            record.position("instantiationFunction") { pattern.resolvedDirectOffset(from: \.instantiationFunction) }
            record.position("completionFunction") { pattern.resolvedDirectOffset(from: \.completionFunction) }
            record.position("destroy") { pattern.resolvedDirectOffset(from: \.destroy) }
            record.position("instanceVariableDestroyer") { pattern.resolvedDirectOffset(from: \.instanceVariableDestroyer) }
            record.value("hasImmediateMembersPattern") { pattern.hasImmediateMembersPattern }
            record.value("numberOfTrailingPartialPatterns") { pattern.numberOfTrailingPartialPatterns }
            record.position("immediateMembersPattern") { try pattern.immediateMembersPattern(in: context)?.offset }
            record.child { describeGenericMetadataPattern(pattern) }
        }
    }

    func describe(_ partialPattern: GenericMetadataPartialPattern) -> ABIRecord {
        makeRecord("GenericMetadataPartialPattern", at: partialPattern.offset) { record in
            record.position("offset") { partialPattern.offset }
            record.layout { partialPattern.layout }
            record.position("pattern") { partialPattern.resolvedDirectOffset(from: \.pattern) }
        }
    }

    func describe(_ pattern: ResilientClassMetadataPattern) -> ABIRecord {
        makeRecord("ResilientClassMetadataPattern", at: pattern.offset) { record in
            record.position("offset") { pattern.offset }
            record.layout { pattern.layout }
            record.position("relocationFunction") { pattern.resolvedDirectOffset(from: \.relocationFunction) }
            record.position("destroy") { pattern.resolvedDirectOffset(from: \.destroy) }
            record.position("instanceVariableDestroyer") { pattern.resolvedDirectOffset(from: \.instanceVariableDestroyer) }
            record.position("data") { pattern.resolvedDirectOffset(from: \.data) }
            record.position("metaclass") { pattern.resolvedDirectOffset(from: \.metaclass) }
        }
    }

    // MARK: - Metadata initialization

    /// A singleton metadata initialization record. Its middle field leads to
    /// the incomplete metadata, or — for a class with a resilient
    /// superclass — to a ``ResilientClassMetadataPattern``.
    func describe(_ initialization: SingletonMetadataInitialization, resilientClassPatternIfResilient isResilientClass: Bool) -> ABIRecord {
        makeRecord("SingletonMetadataInitialization", at: initialization.offset) { record in
            record.position("offset") { initialization.offset }
            record.layout { initialization.layout }
            record.position("initializationCacheOffset") { initialization.resolvedDirectOffset(from: \.initializationCacheOffset) }
            record.position("incompleteMetadata") { initialization.resolvedDirectOffset(from: \.incompleteMetadata) }
            record.position("completionFunction") { initialization.resolvedDirectOffset(from: \.completionFunction) }
            record.child {
                guard isResilientClass, let patternOffset = initialization.resolvedDirectOffset(from: \.incompleteMetadata) else { return nil }
                let pattern: ResilientClassMetadataPattern = try context.readWrapperElement(at: try context.addressFromOffset(patternOffset))
                return describe(pattern)
            }
        }
    }

    func describe(_ initialization: ForeignMetadataInitialization) -> ABIRecord {
        makeRecord("ForeignMetadataInitialization", at: initialization.offset) { record in
            record.position("offset") { initialization.offset }
            record.layout { initialization.layout }
            record.position("completionFunction") { initialization.resolvedDirectOffset(from: \.completionFunction) }
        }
    }

    // MARK: - Canonical prespecializations

    func describe(_ count: CanonicalSpecializedMetadatasListCount) -> ABIRecord {
        makeRecord("CanonicalSpecializedMetadatasListCount", at: nil) { record in
            record.value("rawValue") { count.rawValue }
            record.value("init(rawValue:) round-trips") { CanonicalSpecializedMetadatasListCount(rawValue: count.rawValue).rawValue == count.rawValue }
        }
    }

    func describe(_ entry: CanonicalSpecializedMetadatasListEntry) -> ABIRecord {
        makeRecord("CanonicalSpecializedMetadatasListEntry", at: entry.offset) { record in
            record.position("offset") { entry.offset }
            record.position("metadata") { entry.resolvedDirectOffset(from: \.metadata) }
        }
    }

    func describe(_ entry: CanonicalSpecializedMetadataAccessorsListEntry) -> ABIRecord {
        makeRecord("CanonicalSpecializedMetadataAccessorsListEntry", at: entry.offset) { record in
            record.position("offset") { entry.offset }
            record.position("accessor") { entry.resolvedDirectOffset(from: \.accessor) }
        }
    }

    func describe(_ token: CanonicalSpecializedMetadatasCachingOnceToken) -> ABIRecord {
        makeRecord("CanonicalSpecializedMetadatasCachingOnceToken", at: token.offset) { record in
            record.position("offset") { token.offset }
            record.position("token") { token.resolvedDirectOffset(from: \.token) }
        }
    }

    func describe(_ pointer: SingletonMetadataPointer) -> ABIRecord {
        makeRecord("SingletonMetadataPointer", at: pointer.offset) { record in
            record.position("offset") { pointer.offset }
            record.position("metadata") { pointer.resolvedDirectOffset(from: \.metadata) }
        }
    }
}
