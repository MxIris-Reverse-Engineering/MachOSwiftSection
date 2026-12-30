import Foundation
import MachOBase
import MachOKit
import SwiftSectionFixtureSupport

/// Libraries carrying metadata of compilers that no longer run here: the
/// records are written in assembly, inside a C file the current clang compiles
/// and links.
///
/// The library is linked for macOS 10.14, whose fixups are `LC_DYLD_INFO`
/// opcodes as in the frameworks of the time.
struct LegacyMetadataFixture {
    enum Architecture {
        case x86_64
        case arm64
        /// A fat file of both.
        case universal

        fileprivate var compilerArguments: [String] {
            switch self {
            case .x86_64: ["-target", "x86_64-apple-macosx10.14"]
            case .arm64: ["-target", "arm64-apple-macosx11.0"]
            case .universal: ["-arch", "x86_64", "-arch", "arm64", "-mmacosx-version-min=10.14"]
            }
        }
    }

    /// One section, written in assembly.
    struct Section {
        /// The segment and the section, as in `__TEXT,__swift4_types`.
        let name: String
        /// The directives after the section is entered, 4-byte aligned.
        ///
        /// A relative reference is `.long _target - .`, a pointer
        /// `.quad _target`. The target needs a symbol of its own, one starting
        /// with an underscore (quoted when it holds a `$`); an `L` label serves
        /// within one symbol's data only.
        let assembly: String

        init(_ name: String, _ assembly: String) {
            self.name = name
            self.assembly = assembly
        }
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// A function, a pointer to it, and a pointer to a function of another
    /// library: one rebased and one bound slot.
    static let defaultDeclarations = """
    extern void free(void *);
    int legacy_fixture_function(void) { return 42; }
    void *legacy_fixture_rebased_pointer = (void *)&legacy_fixture_function;
    void *legacy_fixture_bound_pointer = (void *)&free;
    """

    let name: String
    var sections: [Section]
    /// The version byte of `__objc_imageinfo`: 3 for Swift 2.x, 4 for 3.0, 5
    /// for 4.0, 6 for 4.1 and 4.2, 7 from 5.0 on. No such section when `nil`.
    var compilerABIVersion: UInt8?
    /// C declarations compiled along with the sections.
    var declarations = LegacyMetadataFixture.defaultDeclarations
    var architecture = Architecture.x86_64
    var linkerArguments: [String] = []

    /// Compiles the library and returns where it is. The same fixture is
    /// compiled once per process.
    func libraryURL() throws -> URL {
        try FixtureCompiler.shared.dynamicLibrary(
            named: name,
            language: .c,
            source: source,
            arguments: architecture.compilerArguments + linkerArguments
        )
    }

    /// The compiled library, for one architecture.
    func machOFile() throws -> MachOFile {
        let machOFile = try MachOFile(url: libraryURL())
        try checkImageInfo(of: machOFile)
        return machOFile
    }

    /// The slices of a universal library.
    func slice(for cpuType: CPUType) throws -> MachOFile {
        guard case .fat(let fatFile) = try File.loadFromFile(url: libraryURL()),
              let slice = try fatFile.machOFiles().first(where: { $0.header.cpuType == cpuType })
        else {
            throw Failure(description: "\(name) has no \(cpuType) slice")
        }
        return slice
    }

    private var source: String {
        var assembly = ""
        if let compilerABIVersion {
            assembly += """
            .section __DATA,__objc_imageinfo,regular,no_dead_strip
            .p2align 2
            _legacy_fixture_image_info:
            .long 0
            .long \(UInt32(compilerABIVersion) << 8 | 0x40)

            """
        }
        for (index, section) in sections.enumerated() {
            assembly += """
            .section \(section.name),regular,no_dead_strip
            .p2align 2
            _legacy_fixture_section_\(index):
            \(section.assembly)

            """
        }
        guard !assembly.isEmpty else { return declarations }
        let literals = assembly
            .split(separator: "\n")
            .map { line in
                let escapedLine = line.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                return "\"\(escapedLine)\\n\""
            }
            .joined(separator: "\n")
        return "\(declarations)\n__asm__(\n\(literals)\n);\n"
    }

    /// The linker writes the image info of the library itself, out of what the
    /// object files say. Tells when it does not hand the version on.
    private func checkImageInfo(of machOFile: MachOFile) throws {
        guard let compilerABIVersion else { return }
        guard let section = machOFile.sections.first(where: { $0.sectionName == "__objc_imageinfo" }) else {
            throw Failure(description: "the linker left the image info out of \(name)")
        }
        let flags: UInt32 = try machOFile.readElement(offset: section.offset + 4)
        guard UInt8(truncatingIfNeeded: flags >> 8) == compilerABIVersion else {
            throw Failure(description: "the linker wrote 0x\(String(flags, radix: 16)) as the image info flags of \(name)")
        }
    }
}

extension LegacyMetadataFixture {
    /// A library with one section of four zero bytes, which is all it takes to
    /// tell a layout by.
    init(name: String, sectionName: String, compilerABIVersion: UInt8?, architecture: Architecture = .x86_64) {
        self.init(
            name: name,
            sections: [Section(sectionName, ".long 0")],
            compilerABIVersion: compilerABIVersion,
            architecture: architecture
        )
    }
}

extension MachOFile {
    /// The unslid address of the symbol `name`.
    func symbolAddress(_ name: String) throws -> UInt64 {
        guard let symbol = symbols.first(where: { $0.name == name }) else {
            throw LegacyMetadataFixture.Failure(description: "no symbol \(name)")
        }
        return symbol.rawValue
    }

    var uuid: UUID? {
        loadCommands.info(of: LoadCommand.uuid)?.uuid
    }
}
