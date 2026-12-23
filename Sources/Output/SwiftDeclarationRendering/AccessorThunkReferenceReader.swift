import Foundation
import MachOKit
import MachOFoundation
@_spi(Internals) import MachOCaches
import MachOSwiftSection
import Demangling
import SwiftThunkAnalysis

/// What the index of a kind-9 reference counts, which depends on how the
/// tree holding it was read.
enum AccessorThunkReferencePosition {
    /// The offset a reader of the image takes. Every tree read through an
    /// image's own context: a field record's type, and all of a file's.
    case imageOffset

    /// An address in this process. An opaque type's underlying type read in
    /// this process is demangled through `.inProcess`, because its descriptor
    /// may lie in another image than the reference to it, and so may the
    /// thunk.
    case processAddress
}

/// Tells the thunks one rewrite meets apart, and one thunk from no other,
/// however it is met.
///
/// A rewrite of a loaded image meets a thunk by its address in the process,
/// and the same one by its offset in a file once it goes on reading there. So
/// a thunk is where its code lies on disk: the file and the offset in it. In
/// a dyld cache that is the cache and not the image, because a reader of one
/// image follows a reference into another and reads the thunk there, at the
/// offset both images' readers count the same way.
struct AccessorThunkIdentity: Hashable, Sendable {
    private enum Place: Hashable, Sendable {
        case dyldCache(uuid: UUID)
        case file(uuid: UUID)
        /// A file without an `LC_UUID`.
        case identified(SharedCacheKey)
        /// This process: a thunk of a loaded image that has no file to read.
        case process
    }

    private let place: Place
    private let position: Int

    init(ofThunkAt offset: Int, in machOFile: MachOFile) {
        place = switch machOFile.identifier {
        case .dyldCacheImage(_, _, let cacheUUID): .dyldCache(uuid: cacheUUID)
        case .uuidFile(_, let uuid): .file(uuid: uuid)
        case let identifier: .identified(SharedCacheKey(identifier: identifier))
        }
        position = offset
    }

    init(ofThunkAtLoadedAddress loadedAddress: UInt) {
        place = .process
        position = Int(bitPattern: loadedAddress)
    }
}

/// What a kind-9 reference's thunk was read as.
struct AccessorThunkReading: Sendable {
    let thunk: AccessorThunkIdentity
    /// The types the thunk yields — the one for a system that passes its
    /// version check first — or none when it could not be read.
    let underlyingTypes: [ConditionalUnderlyingType]
}

/// One branch of a thunk, as a rewrite puts it in the reference's place.
struct AccessorThunkBranch: Sendable {
    let typeNode: Node
    /// Whether opaque types the thunk yielded were expanded already, before
    /// the rewrite binds the parameters of the thunk's owner. Whatever it
    /// does with an expansion once they are bound is then still to be done.
    let holdsExpansion: Bool
}

/// Reads the thunks the kind-9 references of one tree point at, from
/// whichever reader the tree came from: a file's are read there, a loaded
/// image's in the file the image was loaded from
/// (``LoadedImageThunkAnswers``).
struct AccessorThunkReferenceReader<MachO: MachOSwiftSectionRepresentableWithCache> {
    let machO: MachO
    let position: AccessorThunkReferencePosition
    /// Reads the thunk of a file. A loaded image's is read by the task's own
    /// resolver or the disassembling one, as `effectiveResolver` picks.
    let resolver: any AccessorThunkResolving

    init(machO: MachO, position: AccessorThunkReferencePosition, resolver: any AccessorThunkResolving = AccessorThunkResolution.effectiveResolver) {
        self.machO = machO
        self.position = position
        self.resolver = resolver
    }

    /// The thunk the reference points at, or `nil` when it points at none:
    /// the reader is neither a file nor a loaded image, or the index is no
    /// address.
    func reading(ofReferenceAt index: Int, ownerLayout: AccessorThunkOwnerLayout) -> AccessorThunkReading? {
        if let machOFile = machO.asMachOFile {
            return AccessorThunkReading(
                thunk: AccessorThunkIdentity(ofThunkAt: index, in: machOFile),
                underlyingTypes: resolver.underlyingTypes(forAccessorThunkAt: index, in: machOFile, ownerLayout: ownerLayout)
            )
        }
        guard let (answers, loadedAddress) = loadedThunk(ofReferenceAt: index) else { return nil }
        return answers.reading(ofThunkAtLoadedAddress: loadedAddress, ownerLayout: ownerLayout)
    }

    /// The types of `reading` as a caller of the rewrite is told them, with
    /// nothing left that only a reader of the thunk's image could follow: a
    /// file's refer to its own opaque types by their offsets, which are
    /// expanded here, where the file is at hand. What cannot be expanded stays.
    func candidates(of reading: AccessorThunkReading) -> [ConditionalUnderlyingType] {
        guard let machOFile = machO.asMachOFile else { return reading.underlyingTypes }
        return reading.underlyingTypes.map { underlyingType in
            ConditionalUnderlyingType(
                availability: underlyingType.availability,
                typeNode: underlyingType.typeNode.expandingNestedOpaqueTypes(in: machOFile, rewriteState: Node.OpaqueTypeRewriteState())
            )
        }
    }

    /// One branch of what ``reading(ofReferenceAt:ownerLayout:)`` gave, as a
    /// tree the rest of the rewrite can go on with, or `nil` when there is no
    /// such branch or it cannot be told.
    ///
    /// A file's branch may refer to opaque types of the same file, which the
    /// rewrite expands next. A loaded image's comes back expanded: its
    /// references count the file's offsets, which mean nothing to a rewrite
    /// that reads the process.
    func branch(
        at branchIndex: Int,
        of reading: AccessorThunkReading,
        ofReferenceAt index: Int,
        ownerLayout: AccessorThunkOwnerLayout,
        rewriteState: Node.OpaqueTypeRewriteState
    ) -> AccessorThunkBranch? {
        guard reading.underlyingTypes.indices.contains(branchIndex) else { return nil }
        guard machO.asMachOFile == nil, let (answers, loadedAddress) = loadedThunk(ofReferenceAt: index) else {
            return AccessorThunkBranch(typeNode: reading.underlyingTypes[branchIndex].typeNode, holdsExpansion: false)
        }
        return answers.branch(at: branchIndex, ofThunkAtLoadedAddress: loadedAddress, ownerLayout: ownerLayout, rewriteState: rewriteState)
    }

    private func loadedThunk(ofReferenceAt index: Int) -> (answers: LoadedImageThunkAnswers, loadedAddress: UInt)? {
        guard let machOImage = machO.asMachOImage, let unsignedIndex = UInt(exactly: index) else { return nil }
        let loadedAddress: UInt
        switch position {
        case .imageOffset:
            let (sum, overflow) = UInt(bitPattern: machOImage.ptr).addingReportingOverflow(unsignedIndex)
            guard !overflow else { return nil }
            loadedAddress = sum
        case .processAddress:
            loadedAddress = unsignedIndex
        }
        return (LoadedImageThunkAnswers.answers(for: machOImage), loadedAddress)
    }
}
