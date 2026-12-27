#if os(macOS)

import Foundation
import MachOKit
import MachOObjCSection
import SwiftSectionFixtureSupport
import Testing

/// An Objective-C library with an entry in every list a relationship is read
/// from but `__objc_catlist2`, for the categories on classes with a stub, and copies of it with
/// one of them damaged.
///
/// The category is on a class of another image: the linker merges one on the
/// library's own class into that class and lists none. The `+load` methods put
/// the class and the category into the non-lazy lists as well.
enum ObjCRelationshipFixture {
    private static let source = """
    #import <Foundation/Foundation.h>

    @protocol Drawing
    @end
    @protocol Shading <Drawing>
    @end

    @interface Canvas : NSObject
    @end
    @implementation Canvas
    @end

    @interface Easel : Canvas <Shading>
    @end
    @implementation Easel
    + (void)load {}
    @end

    @interface NSString (Drawing) <Drawing>
    @end
    @implementation NSString (Drawing)
    + (void)load {}
    @end
    """

    static func libraryURL() throws -> URL {
        try FixtureCompiler.shared.dynamicLibrary(
            named: "ObjCRelationships",
            language: .c,
            sourceFiles: [FixtureSourceFile(name: "ObjCRelationships.m", contents: source)],
            arguments: ["-framework", "Foundation"]
        )
    }

    /// A copy whose `sectionName` has its contents beyond the end of the file.
    static func copyWithUnreadableList(in sectionName: String) throws -> URL {
        try CompiledFixtureCopies.patchedCopy(of: libraryURL()) { bytes, _ in
            // A section's header begins with its name; the offset of its
            // contents is 48 bytes in.
            let sectionHeader = try #require(bytes.range(of: Data(sectionName.utf8) + Data(count: 16 - sectionName.utf8.count) + Data("__DATA".utf8)))
            CompiledFixtureCopies.write(UInt32(Int32.max), at: sectionHeader.lowerBound + 48, in: &bytes)
        }
    }

    /// A copy in which the first pointer of `sectionName` leads nowhere.
    static func copyWithUnreadableEntry(in sectionName: String) throws -> URL {
        try CompiledFixtureCopies.patchedCopy(of: libraryURL()) { bytes, machOFile in
            let section = try #require(machOFile.sections64.first { $0.sectionName == sectionName })
            breakPointer(at: Int(section.offset), in: &bytes)
        }
    }

    /// The declarations read one by one from a list, each with the pointer it
    /// cannot be read without.
    enum Declaration: String, CaseIterable {
        case `class`
        case `protocol`
        case category
    }

    /// A copy in which one declaration is listed and cannot be read.
    static func copyWithUnreadableDeclaration(_ declaration: Declaration) throws -> URL {
        try CompiledFixtureCopies.patchedCopy(of: libraryURL()) { bytes, machOFile in
            switch declaration {
            case .class:
                let objcClass = try #require(machOFile.objc.classes64?.first)
                // The class's read-only data, after its class, superclass and
                // method cache.
                breakPointer(at: objcClass.offset + 32, in: &bytes)
            case .protocol:
                let objcProtocol = try #require(machOFile.objc.protocols64?.first)
                // The name, after a class pointer that is null in a file.
                breakPointer(at: objcProtocol.offset + 8, in: &bytes)
            case .category:
                let objcCategory = try #require(machOFile.objc.categories64?.first)
                // The name.
                breakPointer(at: objcCategory.offset, in: &bytes)
            }
        }
    }

    /// A copy whose category is on no class, as in a system without a class that
    /// was linked weakly.
    static func copyWithCategoryOfMissingClass() throws -> URL {
        try CompiledFixtureCopies.patchedCopy(of: libraryURL()) { bytes, machOFile in
            let nameOffset = try #require(machOFile.objc.categories64?.first).offset
            // The class comes after the name. Its fixup goes too, so the name's
            // leads to the one after it: bits 51 to 62 of a chained pointer are
            // the distance to the next.
            let classOffset = nameOffset + 8
            func pointer(at fileOffset: Int) -> UInt64 {
                bytes[fileOffset ..< fileOffset + 8].withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
            }
            let nextFixup: UInt64 = 0xFFF << 51
            let classDistance = pointer(at: nameOffset) & nextFixup
            let distanceBeyondClass = pointer(at: classOffset) & nextFixup
            try #require(classDistance >> 51 == 2, "the class has no fixup of its own after the name's")
            try #require(distanceBeyondClass != 0)
            CompiledFixtureCopies.write(pointer(at: nameOffset) & ~nextFixup | (classDistance + distanceBeyondClass), at: nameOffset, in: &bytes)
            CompiledFixtureCopies.write(0 as UInt64, at: classOffset, in: &bytes)
        }
    }

    /// Makes the chained rebase at `fileOffset` lead past every segment. The
    /// target is in the low bits; the high ones, where the next fixup of the
    /// chain is, stay.
    private static func breakPointer(at fileOffset: Int, in bytes: inout Data) {
        CompiledFixtureCopies.write(UInt32.max, at: fileOffset, in: &bytes)
    }
}

#endif
