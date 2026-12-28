import SwiftDeclaration
import SwiftDeclarationRendering
import SwiftInspection
import Semantic

/// The access levels the declaration model recovered, as the source would
/// spell them (evolution proposal `access-level-recovery`). A marked print
/// has them in regions of their own, conditioned on `printAccessLevel`.
extension SwiftDeclarationPrinter {
    /// The keyword and the space after it; nothing for a level no keyword
    /// spells, which ``accessLevelComments(for:setter:)`` tells instead.
    @SemanticStringBuilder
    package func accessLevelKeyword(_ accessLevel: RecoveredAccessLevel?) -> SemanticString {
        if let keyword = accessLevel?.keyword {
            optionalContent(.printAccessLevel) {
                Keyword(keyword)
                Space()
            }
        }
    }

    /// The comments above a declaration, one a line: what the keyword cannot
    /// say. Each still goes through ``optionalContent(_:content:)``.
    package func accessLevelComments(for accessLevel: RecoveredAccessLevel?, setter setterAccessLevel: RecoveredAccessLevel? = nil) -> [SemanticString] {
        var comments: [StructuredComment] = []
        if let comment = accessLevel?.comment { comments.append(comment) }
        if setterAccessLevel == .nonpublic { comments.append(.nonpublicSetter) }
        return comments.map { structuredComment in
            optionalContent(.printAccessLevel) { comment(structuredComment, as: .accessLevel) }
        }
    }

    /// ``accessLevelComments(for:setter:)`` with the indentation and the line
    /// break of a line above a declaration at `indentationLevel`.
    @SemanticStringBuilder
    func accessLevelCommentLines(for accessLevel: RecoveredAccessLevel?, setter setterAccessLevel: RecoveredAccessLevel? = nil, indentationLevel: Int) -> SemanticString {
        for structuredComment in accessLevelComments(for: accessLevel, setter: setterAccessLevel) {
            optionalContent(.printAccessLevel) { Indent(level: indentationLevel) }
            structuredComment
            optionalContent(.printAccessLevel) { BreakLine() }
        }
    }
}
