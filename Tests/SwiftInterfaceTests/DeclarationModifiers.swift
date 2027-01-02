import Foundation
import Testing

/// The keywords in front of the one declaration that `member` starts in the
/// body of the class `className`, as `interface` prints it.
func declarationModifiers(of member: String, inClass className: String, of interface: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> [String] {
    let lines = interface.split(separator: "\n", omittingEmptySubsequences: false)
    let start = try #require(lines.firstIndex { $0.hasPrefix("class \(className):") || $0.hasPrefix("class \(className)<") || $0.hasPrefix("class \(className) ") }, "\(interface)", sourceLocation: sourceLocation)
    let end = try #require(lines[start...].firstIndex { $0 == "}" }, "\(interface)", sourceLocation: sourceLocation)
    let declarations = lines[start ... end].filter { " \($0)".contains(" \(member)") }
    try #require(declarations.count == 1, "\(declarations.count) declarations of \(member) in \(className):\n\(interface)", sourceLocation: sourceLocation)
    let declaration = try #require(declarations.first)
    let memberStart = try #require(declaration.range(of: member)).lowerBound
    return declaration[..<memberStart].split(separator: " ").map(String.init)
}
