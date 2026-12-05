import Foundation

/// Renders walked records as the text a snapshot holds.
///
/// Top-level records are sorted by their rendered heading, so the text does
/// not depend on the order the sections list them in; a record's children
/// and list values keep their order, which is part of what they mean.
///
///     StructDescriptor @ $s15SymbolTestsCore7StructsO10StructTestVMn
///       offset: $s15SymbolTestsCore7StructsO10StructTestVMn
///       layout.numFields: 0
///       name: "StructTest"
///       GenericContext @ $s15SymbolTestsCore7StructsO10StructTestVMn + 0x1c
///         …
package struct ABIRecordRenderer {
    private let symbolizer: FixturePositionSymbolizer

    package init(symbolizer: FixturePositionSymbolizer) {
        self.symbolizer = symbolizer
    }

    package func render(_ records: [ABIRecord]) -> String {
        // Sorted by heading, then by the whole text, so that records sharing
        // a heading still render in one order.
        let blocks = records
            .map { record in
                let heading = heading(of: record)
                return (heading: heading, text: renderedLines(of: record, heading: heading, depth: 0).joined(separator: "\n"))
            }
            .sorted { ($0.heading, $0.text) < ($1.heading, $1.text) }
            .map(\.text)
        return blocks.joined(separator: "\n\n") + "\n"
    }

    /// The heading of a top-level record, which identifies it in a toolchain
    /// override file.
    package func heading(of record: ABIRecord) -> String {
        var heading = record.kind
        if let position = record.position {
            heading += " @ \(symbolizer.position(ofOffset: position))"
        }
        if let label = record.label {
            heading += " \"\(label)\""
        }
        return heading
    }

    private func renderedLines(of record: ABIRecord, heading: String, depth: Int) -> [String] {
        let indentation = String(repeating: "  ", count: depth)
        var lines = [indentation + heading]
        for field in record.fields {
            lines.append(contentsOf: renderedField(field, depth: depth + 1))
        }
        for child in record.children {
            lines.append(contentsOf: renderedLines(of: child, heading: self.heading(of: child), depth: depth + 1))
        }
        return lines
    }

    private func renderedField(_ field: ABIRecordField, depth: Int) -> [String] {
        let indentation = String(repeating: "  ", count: depth)
        switch field.value {
        case .record(let record):
            return ["\(indentation)\(field.name):"] + renderedLines(of: record, heading: heading(of: record), depth: depth + 1)
        case .list(let values) where values.contains(where: Self.isRecord):
            var lines = ["\(indentation)\(field.name): [\(values.count)]"]
            for value in values {
                if case .record(let record) = value {
                    lines.append(contentsOf: renderedLines(of: record, heading: heading(of: record), depth: depth + 1))
                } else {
                    lines.append(String(repeating: "  ", count: depth + 1) + inline(value))
                }
            }
            return lines
        default:
            return ["\(indentation)\(field.name): \(inline(field.value))"]
        }
    }

    private static func isRecord(_ value: ABIRecordValue) -> Bool {
        if case .record = value { return true }
        return false
    }

    private func inline(_ value: ABIRecordValue) -> String {
        switch value {
        case .position(let offset): return symbolizer.position(ofOffset: offset).description
        case .signed(let number): return String(number)
        case .unsigned(let number): return String(number)
        case .bits(let number): return "0x" + String(number, radix: 16)
        case .boolean(let flag): return flag ? "true" : "false"
        case .text(let text): return Self.quoted(text)
        case .list(let values): return "[" + values.map(inline).joined(separator: ", ") + "]"
        case .record(let record): return heading(of: record)
        case .absent: return "nil"
        case .failure(let message): return "<error: \(message)>"
        }
    }

    private static func quoted(_ text: String) -> String {
        var escaped = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": escaped += "\\\""
            case "\\": escaped += "\\\\"
            case "\n": escaped += "\\n"
            case "\t": escaped += "\\t"
            case _ where scalar.value < 0x20 || scalar.value == 0x7f:
                escaped += "\\u{\(String(scalar.value, radix: 16))}"
            default:
                escaped.unicodeScalars.append(scalar)
            }
        }
        return "\"\(escaped)\""
    }
}
