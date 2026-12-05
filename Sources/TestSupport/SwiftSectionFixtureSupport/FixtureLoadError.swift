import Foundation

package enum FixtureLoadError: Error, CustomStringConvertible {
    case fixtureFileMissing(path: String)
    case imageNotFoundAfterDlopen(path: String, dlerror: String?)

    package var description: String {
        switch self {
        case .fixtureFileMissing(let path):
            if case .failure(let error) = SymbolTestsFixtureBuild.standardProducts {
                return """
                The SymbolTests fixture could not be built, so \(path) does not exist:
                \(error)
                """
            }
            return """
            Fixture binary not found at \(path). The SymbolTests fixtures are \
            built at test time by SymbolTestsFixtureBuild; a path outside its \
            cache was not produced by it.
            """
        case .imageNotFoundAfterDlopen(let path, let dlerror):
            return """
            dlopen succeeded but MachOImage(name:) returned nil for \(path).
            dlerror: \(dlerror ?? "<none>")
            """
        }
    }
}
