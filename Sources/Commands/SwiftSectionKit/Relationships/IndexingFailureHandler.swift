import MachOSwiftSection
import SwiftDeclaration

/// Hears what indexing one of many images dispatches, and passes on to the
/// host only what went wrong: a dozen lines on every image that went well would
/// bury it.
///
/// It also keeps what a relationship table comes out short for. Indexing goes
/// on without a list it cannot read, so nothing else tells such a table from
/// that of an image with fewer types. The Objective-C side dispatches nothing;
/// see ``ObjCIndexingFailureDetector``.
///
/// Not among these, since no event says so: the protocols a Swift protocol
/// refines when its requirements cannot be read, the superclass of a class when
/// the reference to it cannot, and a conformance whose protocol has no readable
/// name. Nor is `__swift5_types2`, which the indexer cannot tell from an empty
/// list either; ``RelationshipGraphLoader`` asks for that.
///
/// A conformance without a name for its type is no loss. It is of a type that
/// was linked weakly and that the system lacks, which the runtime passes over
/// as well, or that of `Error` to itself: three and one of the 868,768 in the
/// cache of macOS 27.2.
///
/// Without a lock of its own: events are delivered one at a time, and
/// `relationshipFailureDescriptions` is read once indexing is over.
final class IndexingFailureHandler: SwiftIndexEvents.Handler {
    /// Logs a failure when the host has no handler, as an indexer's own does.
    private let hostDispatcher = SwiftIndexEvents.Dispatcher()

    private(set) var relationshipFailureDescriptions: [String] = []

    init(hostHandlers: [any SwiftIndexEvents.Handler]) {
        hostDispatcher.addHandlers(hostHandlers)
    }

    func handle(event: SwiftIndexEvents.Payload) {
        // Not having a section is no failure: most images lack some.
        if case .extractionFailed(_, MachOSwiftSectionError.sectionNotFound) = event { return }
        guard let failureDescription = event.unhandledFailureDescription else { return }
        if event.leavesOutRelationships {
            relationshipFailureDescriptions.append(failureDescription)
        }
        hostDispatcher.dispatch(event)
    }
}

extension SwiftIndexEvents.Payload {
    /// Whether the event reports the loss of a type, a protocol or a
    /// conformance, rather than of something a relationship does not depend on.
    fileprivate var leavesOutRelationships: Bool {
        switch self {
        case .extractionFailed(.swiftTypes, _), .extractionFailed(.swiftProtocols, _), .extractionFailed(.protocolConformances, _),
             .typeProcessingFailed, .protocolProcessingFailed, .conformanceProcessingFailed:
            true
        case .renderingDegraded(let context, _):
            context.source == .subclassMap
        default:
            false
        }
    }
}
