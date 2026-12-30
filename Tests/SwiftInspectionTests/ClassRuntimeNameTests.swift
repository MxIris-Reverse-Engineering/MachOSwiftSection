import SwiftInspection
import Testing

@Suite
struct ClassRuntimeNameTests {
    /// A category in a file knows another image's Swift class by the symbol of
    /// its metadata, and compilers before Swift 5.0 begin that with `$S`.
    @Test("A Swift class is read off every name the Objective-C side has for it", arguments: [
        ("_TtC5Other4Base", "Other.Base"),
        ("$s5Other4BaseC", "Other.Base"),
        ("$S5Other4BaseC", "Other.Base"),
        ("_$s5Other4BaseCN", "Other.Base"),
        ("_$S5Other4BaseCN", "Other.Base"),
        ("_$S5Other5OuterV4BaseCN", "Other.Outer.Base"),
        ("NSObject", nil),
        ("_OBJC_CLASS_$_NSObject", nil),
        ("_$S5Other5OuterVN", nil),
    ] as [(String, String?)])
    func swiftClass(runtimeName: String, qualifiedName: String?) {
        #expect(NodeTypeNaming.swiftClassQualifiedName(fromRuntimeName: runtimeName) == qualifiedName)
    }
}
