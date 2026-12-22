import Foundation
import MachOFoundation
import BinaryParseSupport
import MachOKit
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A mangled name as the value of a field: its raw spelling, with each
    /// symbolic reference's target spelled as a position.
    ///
    /// `elements` lists the name's pieces in order: a string as itself, a
    /// symbolic reference as `[kind, target]`. An indirect context reference
    /// (kind 0x02) leads through a pointer slot, so its target is what the
    /// slot holds — a record of this image, or the symbol another image's
    /// record is bound through; an Objective-C protocol reference (kind 0x0c)
    /// is spelled by the protocol's name; every other kind's target is where
    /// its relative offset points.
    func describe(_ mangledName: MangledName) -> ABIRecord {
        makeRecord("MangledName", at: nil) { record in
            record.field("elements") { .list(mangledName.elements.map { describeElement($0) }) }
            record.value("isEmpty") { mangledName.isEmpty }
            record.value("rawString") { mangledName.rawString }
            record.value("symbolString") { mangledName.symbolString }
            record.value("typeString") { mangledName.typeString }
            // The description spells each reference's raw relative offset,
            // which moves with the layout; its line count does not.
            record.value("descriptionLineCount") { mangledName.description.split(separator: "\n").count }
            record.value("resolvesAgainAtItsStart") {
                guard !mangledName.isEmpty else { return true }
                let resolvedAgain = try MangledName.resolve(at: context.addressFromOffset(mangledName.startOffset), in: context)
                return resolvedAgain == mangledName
            }
        }
    }

    private func describeElement(_ element: MangledName.Element) -> ABIRecordValue {
        switch element {
        case .string(let string):
            return .text(string)
        case .lookup(let lookup):
            switch lookup.reference {
            case .relative(let reference):
                if reference.kind == Self.indirectContextReferenceKind {
                    do {
                        let slotPointer = RelativeIndirectSymbolOrElementPointer<ContextDescriptorWrapper?>(relativeOffset: reference.relativeOffset)
                        let resolved = try slotPointer.resolve(at: context.addressFromOffset(lookup.offset), in: context).asOptional
                        return .list([.bits(UInt64(reference.kind)), referenceValue(resolved) { $0.contextDescriptor.offset }])
                    } catch {
                        return .list([.bits(UInt64(reference.kind)), .failure(String(describing: error))])
                    }
                }
                if reference.kind == Self.objectiveCProtocolReferenceKind {
                    do {
                        let prefixPointer = RelativeDirectPointer<RelativeObjCProtocolPrefix>(relativeOffset: reference.relativeOffset)
                        let prefix = try prefixPointer.resolve(at: context.addressFromOffset(lookup.offset), in: context)
                        return .list([.bits(UInt64(reference.kind)), .record(describe(prefix))])
                    } catch {
                        return .list([.bits(UInt64(reference.kind)), .failure(String(describing: error))])
                    }
                }
                return .list([.bits(UInt64(reference.kind)), .position(lookup.offset + Int(reference.relativeOffset))])
            case .absolute(let reference):
                // An absolute reference holds an address of the running
                // process; only its kind is stable.
                return .list([.bits(UInt64(reference.kind)), .text("absolute")])
            }
        }
    }

    /// The prefix an Objective-C protocol reference leads to: the protocol's
    /// name, and the layout's scalar fields. The prefix lies under an
    /// assembler-local label, so it has no symbol to spell its position by;
    /// it is checked by reading it again at its own offset instead.
    func describe(_ prefix: RelativeObjCProtocolPrefix) -> ABIRecord {
        makeRecord("RelativeObjCProtocolPrefix", at: nil) { record in
            record.layout { prefix.layout }
            record.value("mangledName") { try prefix.mangledName(in: context).rawString }
            record.value("resolvesAgainAtItsOffset") {
                let resolvedAgain = try RelativeObjCProtocolPrefix.resolve(at: context.addressFromOffset(prefix.offset), in: context)
                return try resolvedAgain.mangledName(in: context) == prefix.mangledName(in: context)
            }
        }
    }

    /// `swift::Demangle::SymbolicReferenceKind::Context`, indirect.
    private static var indirectContextReferenceKind: UInt8 { 0x02 }

    /// `swift::Demangle::SymbolicReferenceKind::ObjectiveCProtocol`, whose
    /// target — a prefix the compiler emits under an assembler-local label —
    /// has no symbol to spell its position by, so it is spelled by the
    /// protocol's mangled name.
    private static var objectiveCProtocolReferenceKind: UInt8 { 0x0C }
}
