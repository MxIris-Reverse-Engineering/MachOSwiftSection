import Testing
import CrossReferenceAnalysis

/// The types the layers below the facade define stay part of
/// `CrossReferenceAnalysis`'s public face: a host that imports only it —
/// RuntimeViewer — spells them as before the split, `SwiftTypeName` from
/// the Swift layer included. A plain import, not a
/// testable one, so that this file fails to compile when one goes missing.
@Suite
struct PublicNameTests {
    @Test func publicNamesStillResolveThroughCrossReferenceAnalysis() {
        let location = CodeLocation(imageIndex: 1, address: 0x1000)
        let kind: CodeReference.Kind = .call
        let route: CodeReference.Route = .imageStub
        let receiver: ReceiverClassHint = .methodReceiver
        let evidence = IndirectCallEvidence(tableOffset: 8, pointerAuthenticationConstant: nil, isAddressBlended: false)
        let reference = CodeReference(function: location, instructionAddress: 0x1004, kind: kind, target: .messageSend(selector: "init", receiver: receiver), route: route, isRuntimeHelperCall: false)
        #expect(reference.kind == .call)
        #expect(reference.route == .imageStub)
        #expect(reference.target.tableKey == .selector("init"))
        #expect(CodeReferenceTarget.indirect(evidence).tableKey == nil)
        let typeName: SwiftTypeName = .accessorSymbol("$sSNy10Foundation4DateVGMa")
        guard case .swiftTypeName(.accessorSymbol(let symbol)) = CodeReferenceTarget.swiftTypeName(typeName) else {
            Issue.record("a Swift type name did not round-trip through CodeReferenceTarget")
            return
        }
        #expect(symbol == "$sSNy10Foundation4DateVGMa")
    }
}
