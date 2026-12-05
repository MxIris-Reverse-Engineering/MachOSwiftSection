import Foundation
import MachOFoundation

/// A value a describer can put in a field without spelling its
/// ``ABIRecordValue`` case.
package protocol ABIRecordValueConvertible {
    var abiRecordValue: ABIRecordValue { get }
}

extension ABIRecordValue: ABIRecordValueConvertible {
    package var abiRecordValue: ABIRecordValue { self }
}

extension ABIRecord: ABIRecordValueConvertible {
    package var abiRecordValue: ABIRecordValue { .record(self) }
}

extension Int: ABIRecordValueConvertible { package var abiRecordValue: ABIRecordValue { .signed(Int64(self)) } }
extension Int8: ABIRecordValueConvertible { package var abiRecordValue: ABIRecordValue { .signed(Int64(self)) } }
extension Int16: ABIRecordValueConvertible { package var abiRecordValue: ABIRecordValue { .signed(Int64(self)) } }
extension Int32: ABIRecordValueConvertible { package var abiRecordValue: ABIRecordValue { .signed(Int64(self)) } }
extension Int64: ABIRecordValueConvertible { package var abiRecordValue: ABIRecordValue { .signed(self) } }
extension UInt: ABIRecordValueConvertible { package var abiRecordValue: ABIRecordValue { .unsigned(UInt64(self)) } }
extension UInt8: ABIRecordValueConvertible { package var abiRecordValue: ABIRecordValue { .unsigned(UInt64(self)) } }
extension UInt16: ABIRecordValueConvertible { package var abiRecordValue: ABIRecordValue { .unsigned(UInt64(self)) } }
extension UInt32: ABIRecordValueConvertible { package var abiRecordValue: ABIRecordValue { .unsigned(UInt64(self)) } }
extension UInt64: ABIRecordValueConvertible { package var abiRecordValue: ABIRecordValue { .unsigned(self) } }
extension Bool: ABIRecordValueConvertible { package var abiRecordValue: ABIRecordValue { .boolean(self) } }
extension String: ABIRecordValueConvertible { package var abiRecordValue: ABIRecordValue { .text(self) } }

extension Optional: ABIRecordValueConvertible where Wrapped: ABIRecordValueConvertible {
    package var abiRecordValue: ABIRecordValue { map(\.abiRecordValue) ?? .absent }
}

extension Array: ABIRecordValueConvertible where Element: ABIRecordValueConvertible {
    package var abiRecordValue: ABIRecordValue { .list(map(\.abiRecordValue)) }
}

/// Collects one record's fields and children, turning a member that throws
/// into a ``ABIRecordValue/failure(_:)`` so the rest of the record is still read.
///
/// Every describer reads each public member of its model type through one of
/// these calls; the coverage check reads the describer's source to see which
/// members it reads, so a member is read on the describer's own parameter
/// (`descriptor.numberOfFields`), never through a local alias.
package struct ABIRecordBuilder {
    package private(set) var fields: [ABIRecordField] = []
    package private(set) var children: [ABIRecord] = []

    package init() {}

    /// A field whose value the describer spells itself.
    package mutating func field(_ name: String, _ read: () throws -> ABIRecordValue) {
        fields.append(ABIRecordField(name: name, value: Self.capture(read)))
    }

    /// A field from any convertible value: integers, strings, booleans,
    /// optionals and arrays of them, records.
    package mutating func value<Value: ABIRecordValueConvertible>(_ name: String, _ read: () throws -> Value) {
        fields.append(ABIRecordField(name: name, value: Self.capture { try read().abiRecordValue }))
    }

    /// A position in the image; the renderer spells it as a symbol.
    package mutating func position(_ name: String, _ read: () throws -> Int) {
        fields.append(ABIRecordField(name: name, value: Self.capture { .position(try read()) }))
    }

    /// A position that may be absent.
    package mutating func position(_ name: String, _ read: () throws -> Int?) {
        fields.append(ABIRecordField(name: name, value: Self.capture { try read().map(ABIRecordValue.position) ?? .absent }))
    }

    /// A flag word or another raw value whose bits mean something, in hex.
    package mutating func bits(_ name: String, _ read: () throws -> some BinaryInteger) {
        fields.append(ABIRecordField(name: name, value: Self.capture { .bits(UInt64(truncatingIfNeeded: try read())) }))
    }

    /// A value whose description is stable and names it, such as an enum
    /// case: `String(describing:)` of it. Never use it for a struct that
    /// carries raw relative offsets — those move with the compiler.
    package mutating func described(_ name: String, _ read: () throws -> Any?) {
        fields.append(ABIRecordField(name: name, value: Self.capture {
            guard let value = try read() else { return .absent }
            return .text(String(describing: value))
        }))
    }

    /// The scalar fields of a layout struct, one field each under
    /// `name.<field>`: integers as numbers, flag words and raw-valued enums
    /// as their raw value. Relative and absolute pointers are left out —
    /// their raw values move with the compiler; the describer reads what
    /// they lead to through the model's resolving members instead.
    package mutating func layout(_ name: String = "layout", _ read: () throws -> Any) {
        do {
            let layout = try read()
            fields.append(contentsOf: ABIRecordLayoutMirror.fields(of: layout, prefix: name))
        } catch {
            fields.append(ABIRecordField(name: name, value: .failure(String(describing: error))))
        }
    }

    /// A record this record holds, described in order.
    package mutating func child(_ read: () throws -> ABIRecord?) {
        do {
            if let record = try read() { children.append(record) }
        } catch {
            children.append(ABIRecord(kind: "failure", position: nil, fields: [ABIRecordField(name: "error", value: .failure(String(describing: error)))]))
        }
    }

    /// Records this record holds, described in order.
    package mutating func children(_ read: () throws -> [ABIRecord]) {
        do {
            children.append(contentsOf: try read())
        } catch {
            children.append(ABIRecord(kind: "failure", position: nil, fields: [ABIRecordField(name: "error", value: .failure(String(describing: error)))]))
        }
    }

    package func record(kind: String, position: Int?, label: String? = nil) -> ABIRecord {
        ABIRecord(kind: kind, position: position, label: label, fields: fields, children: children)
    }

    private static func capture(_ read: () throws -> ABIRecordValue) -> ABIRecordValue {
        do {
            return try read()
        } catch {
            return .failure(String(describing: error))
        }
    }
}

/// Builds a record in one expression:
///
///     makeRecord("StructDescriptor", at: descriptor.offset) { record in
///         record.position("offset") { descriptor.offset }
///         record.layout { descriptor.layout }
///     }
package func makeRecord(
    _ kind: String,
    at position: Int?,
    label: String? = nil,
    _ build: (inout ABIRecordBuilder) -> Void
) -> ABIRecord {
    var builder = ABIRecordBuilder()
    build(&builder)
    return builder.record(kind: kind, position: position, label: label)
}

/// Reads a layout struct's scalar fields through `Mirror`.
package enum ABIRecordLayoutMirror {
    package static func fields(of value: Any, prefix: String) -> [ABIRecordField] {
        if value is any RelativePointerProtocol || value is any PointerProtocol {
            return []
        }
        if let scalar = scalarValue(of: value) {
            return [ABIRecordField(name: prefix, value: scalar)]
        }
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            guard let wrapped = mirror.children.first?.value else {
                return [ABIRecordField(name: prefix, value: .absent)]
            }
            return fields(of: wrapped, prefix: prefix)
        }
        guard !mirror.children.isEmpty else {
            return [ABIRecordField(name: prefix, value: .text(String(describing: value)))]
        }
        var result: [ABIRecordField] = []
        for (index, child) in mirror.children.enumerated() {
            let childName = child.label.map { $0.hasPrefix(".") ? String($0.dropFirst()) : $0 } ?? String(index)
            result.append(contentsOf: fields(of: child.value, prefix: "\(prefix).\(childName)"))
        }
        return result
    }

    private static func scalarValue(of value: Any) -> ABIRecordValue? {
        switch value {
        case let value as Bool: return .boolean(value)
        case let value as any SignedInteger: return .signed(Int64(truncatingIfNeeded: value))
        case let value as any UnsignedInteger: return .unsigned(UInt64(truncatingIfNeeded: value))
        case let value as any RawRepresentable:
            return rawIntegerValue(of: value)
        default:
            return nil
        }
    }

    private static func rawIntegerValue(of value: some RawRepresentable) -> ABIRecordValue? {
        switch value.rawValue {
        case let raw as any SignedInteger: return .bits(UInt64(truncatingIfNeeded: Int64(truncatingIfNeeded: raw)))
        case let raw as any UnsignedInteger: return .bits(UInt64(truncatingIfNeeded: raw))
        default: return nil
        }
    }
}
