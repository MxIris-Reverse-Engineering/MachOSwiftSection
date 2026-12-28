import Foundation
import Testing
import ArgumentParser
import SwiftSectionKit
@testable import swift_section

/// The library words its errors without naming options; the command line has
/// always named them, and reported a usage mistake as a `ValidationError`
/// (usage text, exit code 64) rather than a plain failure (exit code 1). The
/// translation keeps every message and exit code as it was.
@Suite
struct CommandLineErrorTranslationTests {
    @Test("A fat binary without -a names the option, and the slices")
    func fatBinary() {
        let translated = CommandLineErrorTranslation.translated(MachOSourceError.fatBinaryRequiresArchitecture(availableArchitectures: ["arm64", "x86_64"]))
        #expect((translated as? (any LocalizedError))?.errorDescription == "The file is a fat (universal) binary. You must specify an architecture using --architecture (-a). Available architectures: arm64, x86_64")
    }

    @Test("The other loading errors keep their historical wording", arguments: [
        (MachOSourceError.architectureNotFound(.arm64e), "The specified architecture is not found or supported."),
        (.dyldSharedCacheImageNotFound(.name("Foundation")), "The specified image was not found in the dyld shared cache."),
    ])
    func loadingErrors(error: MachOSourceError, expectedDescription: String) {
        #expect((CommandLineErrorTranslation.translated(error) as? (any LocalizedError))?.errorDescription == expectedDescription)
    }

    @Test("A type without a Swift declaration names the command that prints its header, when there is one", arguments: [
        (["NSView"], "This image has no Swift declaration of NSView; `swift-section objc interface NSView` prints its header."),
        (["NSView(Printing)"], "This image has no Swift declaration of NSView; `swift-section objc interface 'NSView(Printing)'` prints its header."),
        ([], "This image has no Swift declaration of NSView."),
    ])
    func noSwiftDeclaration(objcDeclarationNames: [String], expectedDescription: String) {
        let error = InterfaceRequestError.noSwiftDeclaration(typeName: "NSView", imagePath: "/tmp/Sample", objcDeclarationNames: objcDeclarationNames)
        #expect((CommandLineErrorTranslation.translated(error) as? (any LocalizedError))?.errorDescription == expectedDescription)
    }

    @Test("A snapshot document given to diff --interface is a usage error in diff's words")
    func diffAnnotatedInterface() {
        let translated = CommandLineErrorTranslation.translated(SnapshotSourceError.binaryRequired(path: "old.json"), annotatedInterfaceRequiresBinaries: { _ in
            "--interface needs two binaries; snapshot JSON inputs only support the change-list report."
        })
        #expect((translated as? ValidationError)?.message == "--interface needs two binaries; snapshot JSON inputs only support the change-list report.")
    }

    @Test("Without a wording for it, the snapshot-document error passes through")
    func snapshotErrorWithoutWording() {
        let translated = CommandLineErrorTranslation.translated(SnapshotSourceError.binaryRequired(path: "old.json"))
        #expect(translated as? SnapshotSourceError == .binaryRequired(path: "old.json"))
    }

    @Test("A platform --emit-available cannot infer is a usage error that points at --platform", arguments: [
        (
            AvailabilityPlatformInferenceError.noPlatform(path: "driver.dylib"),
            "--emit-available could not infer an @available platform from driver.dylib (no LC_BUILD_VERSION, or a platform with no @available spelling); pass --platform explicitly."
        ),
        (
            .conflictingPlatforms(["iOS", "macOS"]),
            "--emit-available found conflicting platforms across the inputs (iOS, macOS); pass --platform explicitly."
        ),
    ])
    func availabilityPlatformInference(error: AvailabilityPlatformInferenceError, expectedMessage: String) {
        #expect((CommandLineErrorTranslation.translated(error) as? ValidationError)?.message == expectedMessage)
    }

    @Test("A platform objc evolution --emit-available cannot infer is a usage error that points at --platform", arguments: [
        (
            ObjCAvailabilityPlatformInferenceError.noPlatform(path: "bridge.dylib"),
            "--emit-available could not infer an availability-macro platform from bridge.dylib (no LC_BUILD_VERSION, or a platform the availability macros have no name for); pass --platform explicitly."
        ),
        (
            .conflictingPlatforms(["ios", "macos"]),
            "--emit-available found conflicting platforms across the inputs (ios, macos); pass --platform explicitly."
        ),
    ])
    func objcAvailabilityPlatformInference(error: ObjCAvailabilityPlatformInferenceError, expectedMessage: String) {
        #expect((CommandLineErrorTranslation.translated(error) as? ValidationError)?.message == expectedMessage)
    }

    @Test("A type hierarchy cannot find is a plain failure whose message lists the images searched")
    func typeNotFound() {
        let translated = CommandLineErrorTranslation.translated(TypeRelationshipsRequestError.typeNotFound(name: "Missing", searchedImagePaths: ["/usr/lib/libobjc.A.dylib"]))
        #expect(SwiftSectionCommand.exitCode(for: translated) == .failure)
        #expect(SwiftSectionCommand.message(for: translated) == "No class, protocol, struct or enum named 'Missing' in the image searched: /usr/lib/libobjc.A.dylib")
    }

    @Test("An image to search that cannot be read is a plain failure whose message says which")
    func searchImageNotReadable() {
        let source = MachOSource.systemDyldSharedCache(image: .name("Missing"))
        let translated = CommandLineErrorTranslation.translated(TypeRelationshipsRequestError.searchImageNotReadable(source, reason: "There is none."))
        #expect(SwiftSectionCommand.exitCode(for: translated) == .failure)
        #expect(SwiftSectionCommand.message(for: translated) == "The image to search 'Missing' could not be read: There is none.")
    }

    @Test("Errors the command line never reworded pass through unchanged")
    func unrelatedErrorsPassThrough() {
        let translated = CommandLineErrorTranslation.translated(ObjCDeclarationLookupError.declarationNotFound("NSString"))
        #expect(translated as? ObjCDeclarationLookupError == .declarationNotFound("NSString"))
    }
}
