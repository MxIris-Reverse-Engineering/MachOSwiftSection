import SwiftSectionFixtureSupport

extension Swift3Release {
    /// The one of two spellings this compiler has.
    func spelling(_ swift3Spelling: String, _ swift4Spelling: String) -> String {
        switch self {
        case .swift3: swift3Spelling
        case .swift4: swift4Spelling
        }
    }
}
