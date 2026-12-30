@_spi(Internals) import Demangling

/// What the types imported from C are called in C.
///
/// Until 4.0 Swift mangled such a type with the name it goes by in Swift, and
/// as the kind of type it is there. Since 4.2 a mangling has the C declaration:
/// its own name, and whether that is a class, a protocol, a tag or a typedef.
/// The old files do not say it, so it is looked up here. A type nobody has
/// looked up keeps its name.
///
/// The types are those the images of macOS 10.12.6 and 10.13.6 name, in their
/// symbols or in their records, and what each became was read in the symbols
/// and descriptors of 10.14.3, 10.14.4 and 10.15.7. Where a group has another
/// source as well, it says so.
struct Swift3ImportedTypeNames {
    /// A C declaration as Swift 5 mangles it.
    enum Declaration: Hashable {
        /// `So13NSFileManagerC`.
        case objectiveCClass(String)
        /// `So8NSObjectP`.
        case objectiveCProtocol(String)
        /// A struct or an enum: `So18NSComparisonResultV`.
        case tag(String)
        /// Also one of a struct or an enum without a name of its own:
        /// `So9NSDecimala`.
        case typedef(String)
        /// The struct the importer makes for an error enum, which is the
        /// entity `e` of that: `SC11CKErrorCodeLeV`.
        case errorStructure(codes: String)

        fileprivate var node: Node {
            switch self {
            case .objectiveCClass(let name): Self.node(.class, named: name)
            case .objectiveCProtocol(let name): Self.node(.protocol, named: name)
            case .tag(let name): Self.node(.structure, named: name)
            case .typedef(let name): Self.node(.typeAlias, named: name)
            case .errorStructure(let codes):
                .createTransient(kind: .structure, children: [
                    // The one declaration that is still in this module.
                    .createTransient(kind: .module, text: cModule),
                    .createTransient(kind: .relatedEntityDeclName, children: [
                        .createTransient(kind: .identifier, text: "e"),
                        .createTransient(kind: .identifier, text: codes),
                    ]),
                ])
            }
        }

        private static func node(_ kind: Node.Kind, named name: String) -> Node {
            .createTransient(kind: kind, children: [
                .createTransient(kind: .module, text: objcModule),
                .createTransient(kind: .identifier, text: name),
            ])
        }
    }

    private static let classPrefix = "NS"

    /// The Objective-C classes the image refers to or defines, by the names
    /// the runtime has for them. Swift classes are not among them.
    private let objectiveCClassNames: Set<String>

    init(objectiveCClassNames: Set<String> = []) {
        self.objectiveCClassNames = objectiveCClassNames
    }

    /// Reads which classes the image refers to or defines. `symbolTable` still
    /// has the symbols where the file has them.
    init(image: LegacyImage, symbolTable: SymbolTableRewriter) throws {
        let symbolPrefix = "_OBJC_CLASS_$_"
        let symbolNames = image.boundSymbolNames(withPrefix: symbolPrefix) + symbolTable.definedSymbols(withPrefix: symbolPrefix).map(\.name)
        var classNames = Set(symbolNames.map { String($0.dropFirst(symbolPrefix.count)) })
        // Those without a symbol too. A Swift class can have the name of one in
        // C for the runtime, and is another type than that.
        for slot in try image.recordAddresses(inSection: Swift3TypeFinder.classSection, stride: MemoryLayout<UInt64>.size) {
            guard case .address(let classAddress)? = try? image.pointerSlot(at: slot),
                  let isSwiftClass = try? image.isSwiftClass(at: classAddress),
                  let className = try? image.objectiveCClassName(at: classAddress)
            else { continue }
            if isSwiftClass {
                classNames.remove(className)
            } else {
                classNames.insert(className)
            }
        }
        self.init(objectiveCClassNames: classNames)
    }

    // MARK: - Asking

    /// The declaration of a type imported from C as Swift 5 has it. `node` is
    /// the old one, but for what it is declared in, which has been through here
    /// before.
    func currentNode(for node: Node) -> Node {
        if let currentDeclaration = declaration(of: node) {
            return currentDeclaration.node
        }
        // An enum of C need not be one in Swift, so every tag is mangled alike.
        return node.kind == .enum ? .createTransient(kind: .structure, children: Array(node.children)) : node
    }

    private func declaration(of node: Node) -> Declaration? {
        guard let contextNode = node.children.at(0), let nameNode = node.children.at(1), nameNode.kind == .identifier, let name = nameNode.text else { return nil }
        guard contextNode.kind != .module else {
            switch node.kind {
            case .class:
                return classDeclaration(named: name)
            case .protocol:
                return Self.protocols[name]
            case .structure:
                return Self.errorStructures[name] ?? Self.valueTypes[name]
            case .enum:
                return Self.valueTypes[name]
            default:
                return nil
            }
        }

        // A member of another type in Swift, which nothing is in C.
        guard node.kind == .structure || node.kind == .enum,
              contextNode.children.at(0)?.kind == .module, let contextNameNode = contextNode.children.at(1)
        else { return nil }
        if contextNameNode.kind == .relatedEntityDeclName {
            guard name == Self.errorCodeName, let codesName = contextNameNode.children.at(1)?.text else { return nil }
            return .tag(codesName)
        }
        guard contextNode.kind == .class, let className = contextNameNode.text else { return nil }
        return Self.memberTypes["\(className).\(name)"]
    }

    /// An image that has a class of the name means that one. Otherwise, one
    /// that has it with the prefix of Foundation and AppKit means that.
    private func classDeclaration(named name: String) -> Declaration? {
        guard !objectiveCClassNames.contains(name) else { return nil }
        if let declaration = Self.classes[name] {
            return declaration
        }
        let prefixedName = Self.classPrefix + name
        return objectiveCClassNames.contains(prefixedName) ? .objectiveCClass(prefixedName) : nil
    }

    // MARK: - Classes and protocols

    private static let classes: [String: Declaration] = {
        // Named in `dispatch/object.h` and `os/log.h` by macros.
        var declarations: [String: Declaration] = [
            "DispatchGroup": .objectiveCClass("OS_dispatch_group"),
            "DispatchIO": .objectiveCClass("OS_dispatch_io"),
            "DispatchObject": .objectiveCClass("OS_dispatch_object"),
            "DispatchQueue": .objectiveCClass("OS_dispatch_queue"),
            "DispatchSemaphore": .objectiveCClass("OS_dispatch_semaphore"),
            "DispatchSource": .objectiveCClass("OS_dispatch_source"),
            "OSLog": .objectiveCClass("OS_os_log"),
            "__DispatchData": .objectiveCClass("OS_dispatch_data"),
            "__OS_dispatch_queue_attr": .objectiveCClass("OS_dispatch_queue_attr"),
        ]
        // Classes of Foundation, for the images that refer to them by name
        // alone.
        for name in [
            "Bundle", "DateFormatter", "Dimension", "DirectoryEnumerator", "FileManager", "Formatter", "ISO8601DateFormatter", "InputStream",
            "JSONSerialization", "MeasurementFormatter", "NotificationCenter", "Progress", "PropertyListSerialization", "Timer", "UndoManager",
            "Unit", "UnitConverterLinear", "UserDefaults",
        ] {
            declarations[name] = .objectiveCClass(classPrefix + name)
        }
        // Core Foundation's, which are pointers in C.
        for name in [
            "CFCharacterSet", "CFDictionary", "CFError", "CFMutableCharacterSet", "CFString", "CGColor", "CGColorSpace", "CGContext", "CGImage",
            "CGLayer", "CGMutablePath", "CGPath", "SCNetworkReachability", "SecTrust",
        ] {
            declarations[name] = .typedef(name + "Ref")
        }
        return declarations
    }()

    private static let protocols: [String: Declaration] = [
        // There is a class of that name too.
        "NSObjectProtocol": .objectiveCProtocol("NSObject"),
        // From `dispatch/source.h` and `dispatch/object.h`.
        "DispatchSourceFileSystemObject": .objectiveCProtocol("OS_dispatch_source_vnode"),
        "DispatchSourceMachReceive": .objectiveCProtocol("OS_dispatch_source_mach_recv"),
        "DispatchSourceMachSend": .objectiveCProtocol("OS_dispatch_source_mach_send"),
        "DispatchSourceMemoryPressure": .objectiveCProtocol("OS_dispatch_source_memorypressure"),
        "DispatchSourceProcess": .objectiveCProtocol("OS_dispatch_source_proc"),
        "DispatchSourceProtocol": .objectiveCProtocol("OS_dispatch_source"),
        "DispatchSourceRead": .objectiveCProtocol("OS_dispatch_source_read"),
        "DispatchSourceSignal": .objectiveCProtocol("OS_dispatch_source_signal"),
        "DispatchSourceTimer": .objectiveCProtocol("OS_dispatch_source_timer"),
        "DispatchSourceUserDataAdd": .objectiveCProtocol("OS_dispatch_source_data_add"),
        "DispatchSourceUserDataOr": .objectiveCProtocol("OS_dispatch_source_data_or"),
        "DispatchSourceUserDataReplace": .objectiveCProtocol("OS_dispatch_source_data_replace"),
        "DispatchSourceWrite": .objectiveCProtocol("OS_dispatch_source_write"),
    ]

    // MARK: - Structs and enums

    private static let valueTypes: [String: Declaration] = {
        var declarations: [String: Declaration] = [
            "ComparisonResult": .tag("NSComparisonResult"),
            "Decimal": .typedef("NSDecimal"),
            "OSLogType": .typedef("os_log_type_t"),
            "__dispatch_autorelease_frequency_t": .typedef("dispatch_autorelease_frequency_t"),
        ]
        // Strings with a type of their own.
        for name in [
            "RunLoopMode", "StringTransform", "URLFileResourceType", "URLResourceKey", "URLThumbnailDictionaryItem",
            "URLUbiquitousItemDownloadingStatus", "URLUbiquitousSharedItemPermissions", "URLUbiquitousSharedItemRole",
        ] {
            declarations[name] = .typedef(classPrefix + name)
        }
        for name in ["BCLoggingEventName", "NSKeyValueChangeKey", "PKContactField", "PKPaymentErrorKey", "PKPaymentNetwork"] {
            declarations[name] = .typedef(name)
        }
        // `typedef struct {…} CMTime`, and enums declared like that.
        for name in [
            "BNNSActivation", "BNNSActivationFunction", "BNNSConvolutionLayerParameters", "BNNSDataType", "BNNSFlags",
            "BNNSFullyConnectedLayerParameters", "BNNSImageStackDescriptor", "BNNSLayerData", "BNNSPoolingFunction",
            "BNNSPoolingLayerParameters", "BNNSVectorDescriptor", "CMTime", "CMTimeMapping", "CMTimeRange", "MKCoordinateSpan",
            "NSFastEnumerationState", "_SwiftNSFastEnumerationState", "_SwiftNSOperatingSystemVersion", "_SwiftNSRange", "qos_class_t",
            "simd_quatd", "simd_quatf",
        ] {
            declarations[name] = .typedef(name)
        }
        // So are the matrices. Those of macOS 10.12 are in no later system: the
        // header of its SDK, `simd/matrix_types.h`, declares them alike.
        for library in ["simd", "matrix"] {
            for scalar in ["double", "float"] {
                for columnCount in 2 ... 4 {
                    for rowCount in 2 ... 4 {
                        let name = "\(library)_\(scalar)\(columnCount)x\(rowCount)"
                        declarations[name] = .typedef(name)
                    }
                }
            }
        }
        return declarations
    }()

    private static let errorCodeName = "Code"

    /// By the name of the struct, which has the codes as a member called
    /// ``errorCodeName``.
    private static let errorStructures: [String: Declaration] = [
        "AVError": .errorStructure(codes: "AVError"),
        "CKError": .errorStructure(codes: "CKErrorCode"),
        "CNError": .errorStructure(codes: "CNErrorCode"),
        // `PassKit/PKError.h`: no later image names the struct.
        "PKPaymentError": .errorStructure(codes: "PKPaymentErrorCode"),
        // No image has these structs. macOS 10.12.6 has the enums, from before
        // there were any, and the API notes of Swift 4.0 say what is one for
        // errors; the importer takes `Code` off the end for the struct's name.
        "CBATTError": .errorStructure(codes: "CBATTError"),
        "CBError": .errorStructure(codes: "CBError"),
        "CLError": .errorStructure(codes: "CLError"),
        "EKError": .errorStructure(codes: "EKErrorCode"),
        "GKError": .errorStructure(codes: "GKErrorCode"),
        "LAError": .errorStructure(codes: "LAError"),
        "MCError": .errorStructure(codes: "MCErrorCode"),
        "WKError": .errorStructure(codes: "WKErrorCode"),
    ]

    /// By the name in C of the class they are a member of in Swift, and their
    /// own there.
    private static let memberTypes: [String: Declaration] = [
        "NSApplication.ModalResponse": .typedef("NSModalResponse"),
        "NSCalendar.Identifier": .typedef("NSCalendarIdentifier"),
        "NSCalendar.Options": .tag("NSCalendarOptions"),
        "NSCalendar.Unit": .tag("NSCalendarUnit"),
        "NSData.Base64DecodingOptions": .tag("NSDataBase64DecodingOptions"),
        "NSData.Base64EncodingOptions": .tag("NSDataBase64EncodingOptions"),
        "NSData.ReadingOptions": .tag("NSDataReadingOptions"),
        "NSData.SearchOptions": .tag("NSDataSearchOptions"),
        "NSData.WritingOptions": .tag("NSDataWritingOptions"),
        "NSFileManager.DirectoryEnumerationOptions": .tag("NSDirectoryEnumerationOptions"),
        "NSFileManager.ItemReplacementOptions": .tag("NSFileManagerItemReplacementOptions"),
        "NSFont.Weight": .typedef("NSFontWeight"),
        "NSImage.Name": .typedef("NSImageName"),
        "NSJSONSerialization.ReadingOptions": .tag("NSJSONReadingOptions"),
        "NSJSONSerialization.WritingOptions": .tag("NSJSONWritingOptions"),
        "NSLinguisticTagger.Options": .tag("NSLinguisticTaggerOptions"),
        "NSLocale.Key": .typedef("NSLocaleKey"),
        "NSLocale.LanguageDirection": .tag("NSLocaleLanguageDirection"),
        "NSNotification.Name": .typedef("NSNotificationName"),
        "NSPropertyListSerialization.MutabilityOptions": .tag("NSPropertyListMutabilityOptions"),
        "NSPropertyListSerialization.PropertyListFormat": .tag("NSPropertyListFormat"),
        "NSString.CompareOptions": .tag("NSStringCompareOptions"),
        "NSString.EncodingConversionOptions": .tag("NSStringEncodingConversionOptions"),
        "NSString.EnumerationOptions": .tag("NSStringEnumerationOptions"),
        "NSTextCheckingResult.CheckingType": .tag("NSTextCheckingType"),
        "NSTimeZone.NameStyle": .tag("NSTimeZoneNameStyle"),
        "NSTouchBarItem.Identifier": .typedef("NSTouchBarItemIdentifier"),
        "NSURL.BookmarkCreationOptions": .tag("NSURLBookmarkCreationOptions"),
        "NSURL.BookmarkResolutionOptions": .tag("NSURLBookmarkResolutionOptions"),
        "NSURLRequest.CachePolicy": .tag("NSURLRequestCachePolicy"),
        "NSURLRequest.NetworkServiceType": .tag("NSURLRequestNetworkServiceType"),
        "NSWindow.Depth": .tag("NSWindowDepth"),
    ]
}
