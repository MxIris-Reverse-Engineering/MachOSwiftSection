import MachOFixtureSupport

extension MachOImageName {
    /// The SwiftFixture fixtures as this process knows them once loaded: the
    /// bare image name `MachOImage(name:)` matches. Their files are the
    /// `MachOFileName` members of the same names.
    package static let SwiftFixture: MachOImageName = "SwiftFixture"
}
