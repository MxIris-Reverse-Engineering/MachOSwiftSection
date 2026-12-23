import MachOKit
import MachOSwiftSection
import Demangling
import SwiftThunkAnalysis

/// What the index of a kind-9 reference counts, which depends on how the
/// tree holding it was read.
enum AccessorThunkReferencePosition: Hashable {
    /// The offset a reader of the image takes. Every tree read through an
    /// image's own context: a field record's type, and all of a file's.
    case imageOffset

    /// An address in this process. An opaque type's underlying type read in
    /// this process is demangled through `.inProcess`, because its descriptor
    /// may lie in another image than the reference to it, and so may the
    /// thunk.
    case processAddress
}

/// Tells the thunks one rewrite meets apart.
///
/// The position is part of it: reading the thunk of a loaded image goes on in
/// that image's file, whose own thunks are met by offset, and an offset in a
/// file and an address in the process can be the same number.
struct AccessorThunkIdentity: Hashable {
    let position: AccessorThunkReferencePosition
    let index: Int
}

/// One branch of a thunk, as a rewrite puts it in the reference's place.
struct AccessorThunkBranch {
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

    func identity(ofReferenceAt index: Int) -> AccessorThunkIdentity {
        AccessorThunkIdentity(position: position, index: index)
    }

    /// The types the thunk yields, the current platform's first, or none when
    /// it could not be read.
    func underlyingTypes(ofReferenceAt index: Int, ownerLayout: AccessorThunkOwnerLayout) -> [ConditionalUnderlyingType] {
        if let machOFile = machO.asMachOFile {
            return resolver.underlyingTypes(forAccessorThunkAt: index, in: machOFile, ownerLayout: ownerLayout)
        }
        guard let (answers, loadedAddress) = loadedThunk(ofReferenceAt: index) else { return [] }
        return answers.underlyingTypes(ofThunkAtLoadedAddress: loadedAddress, ownerLayout: ownerLayout)
    }

    /// One branch, as a tree the rest of the rewrite can go on with, or `nil`
    /// when there is no such branch or it cannot be told. `underlyingTypes`
    /// is what the thunk was read as.
    ///
    /// A file's branch may refer to opaque types of the same file, which the
    /// rewrite expands next. A loaded image's comes back expanded: its
    /// references count the file's offsets, which mean nothing to a rewrite
    /// that reads the process.
    func branch(
        at branchIndex: Int,
        among underlyingTypes: [ConditionalUnderlyingType],
        ofReferenceAt index: Int,
        ownerLayout: AccessorThunkOwnerLayout,
        rewriteState: Node.OpaqueTypeRewriteState
    ) -> AccessorThunkBranch? {
        guard underlyingTypes.indices.contains(branchIndex) else { return nil }
        guard machO.asMachOFile == nil, let (answers, loadedAddress) = loadedThunk(ofReferenceAt: index) else {
            return AccessorThunkBranch(typeNode: underlyingTypes[branchIndex].typeNode, holdsExpansion: false)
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
