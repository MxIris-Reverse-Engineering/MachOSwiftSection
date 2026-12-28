import Semantic

extension Keyword {
    package enum Swift: String {
        case `associatedtype`
        case `extension`
        case `typealias`
        case `class`
        case `actor`
        case `struct`
        case `enum`
        case distributed
        case `public`
        case `internal`
        case `fileprivate`
        case final
        case `lazy`
        case `weak`
        case `unowned`
        case `unsafe`
        case `override`
        case `static`
        case `dynamic`
        case `optional`
        case `func`
        case `case`
        case `let`
        case `var`
        case `deinit`
        case `where`
        case `indirect`
        case `protocol`
        case `Self`
        case `each`
        case `repeat`
        case convenience
        case atObjc = "@objc"
        case atNSCopying = "@NSCopying"
        case atObjCRuntimeName = "@_objcRuntimeName"
        case atImplementation = "@implementation"
        case atNonobjc = "@nonobjc"
        case atPropertyWrapper = "@propertyWrapper"
        case atResultBuilder = "@resultBuilder"
        case atDynamicMemberLookup = "@dynamicMemberLookup"
        case atDynamicCallable = "@dynamicCallable"
        case atRetroactive = "@retroactive"
        case atGlobalActor = "@globalActor"
    }

    package init(_ keyword: Swift) {
        self.init(keyword.rawValue)
    }
}
