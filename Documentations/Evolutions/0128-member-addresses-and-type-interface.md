# 0128 - 成员地址与单类型接口下沉：一个类型印什么、有哪些成员只留一份规则

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-27
- **最后更新**: 2026-12-29
- **所属愿景**: 无
- **关联提案**:
  - [0126](0126-type-relationship-queries.md)（类型关系查询下沉；本提案排在它之后，是同一次拆分里的第二份，也是最后一份）
  - [0059](0059-dump-declaration-identity.md)、[0084](0084-comment-structure.md)、[0093](0093-observable-macro-folding.md)（把身份与注释结构交给宿主的三次先例，成员标记沿用它们的做法）
- **实现分支 / PR**: 三个仓库同名的 `feature/member-addresses-and-type-interface`，从各自的 `next` 切
- **配套文档**: 实现说明 [SwiftInterfaceEntryCatalog.md](../Internal/Modules/SwiftInterface/SwiftInterfaceEntryCatalog.md)、[SwiftDeclarationPrintConfiguration.md](../Internal/Modules/SwiftPrinting/SwiftDeclarationPrintConfiguration.md)、[TypeRelationships.md](../Internal/Modules/TypeRelationships.md)、[SwiftSectionKit.md](../Internal/Modules/SwiftSectionKit.md)；使用指南 [SwiftSectionKit.md](../SwiftSectionKit.md)。MOS 的在它的 `ObjCRenderingAndIndexingImplementation.md`
- **网页版**: 同目录同名的 `.html`

本提案涉及三个仓库，由本库维护唯一一份。下文简称：MOS = MachOObjCSection，MSS = MachOSwiftSection，RV = RuntimeViewer。

## 摘要

RV 能只看一个类型：把它的声明、extension 与协议遵守一起印出来，再列出每个成员的地址。`swift-section` 只能印整个镜像的 Swift interface，MSS 也没有对应的接口。本提案把这套规则移进库里，RV 改为调用库；`swift-section` 新增 `members` 命令与 `interface --type`。同时给只读离线文件的宿主补三样：成员在接口文本里的范围、一个镜像的类型列表、哪个镜像声明了某个类型。

## 动机

- **命令行做不到**：想看一个 Swift 类型，只能 `interface` 印出整个镜像再搜；SwiftUI 的一份有几十万行。Objective-C 一侧早就有 `objc interface <名字>`。
- **规则只在 RV 里，而且分成两半**：「镜像里有哪些条目」与「一个条目印哪些定义」是两段互不检查的代码（`RuntimeSwiftSection.swift` 的 `allObjects()` 与 `printedDefinitions(for:)`），对不上时某个 extension 会印两遍，或者一遍都没有。整份 interface 的分块又是第三份（`SwiftInterfaceBuilder.printRootContents()`）。
- **RV 的成员列表漏成员**：它没走归组规则，查类型时不含 extension 与协议遵守里的成员，查协议时不含默认实现，也没有 `deinit`，而接口里都印着。RV 的 MCP 与命令行拿到的都是这份缺了的列表。
- **另一个宿主在等**：一个只读离线文件的 App 要做「文件 → 类型 → 成员」的树，点成员看汇编、点接口里的一行跳到汇编，需要成员列表与文本能互相定位。

## 前期调研

- **条目怎么来的**（RV `next` 2b2fd63e，`RVS` = `RuntimeViewerCore/Sources/RuntimeViewerCore/Sections/Swift/RuntimeSwiftSection.swift`）
  - `allObjects()`（`RVS:268`）列出根类型、根协议、`@objc` 协议、四种 extension 条目与协议遵守条目；嵌套的类型与协议挂在父条目下。
  - 本镜像声明的类型，它的 extension 与协议遵守并进类型自己的条目。从 C 导入的类型例外：镜像里只有一份描述符拷贝，这个镜像给它写的 extension 与遵守另成条目，Clang importer 合成的遵守留在类型条目里（`typeEntryExtensionDefinitions(of:)`、`listedConformanceDefinitions(for:)`、`isSynthesizedByClangImporter(_:)`）。
  - 只用分类采纳 Objective-C 协议、又没有别的遵守记录的类，单独成条目。
- **一个条目印什么**：`printedDefinitions(for:)`（`RVS:958`）给出有序的五种定义（类型、协议、extension、`@objc` 协议、分类遵守）；协议的默认实现按 `printsDefaultImplementationExtensionsAfterDeclaration` 决定由打印器带出还是另外印。用户做的泛型特化不在索引器里，RV 按自己的缓存找。
- **两处不一致**（步骤 1 在 Foundation、AppKit、SwiftUI、SwiftUICore 与 libswiftCore 上录基准时确认，macOS 26B131，两种读取器结果相同）
  1. 协议的默认实现要等协议自己索引过才齐（`SwiftInterfaceBuilder.indexedDefaultImplementationExtensions(of:)` 的注释写明了原因），RV 取定义时没有先索引。顶层协议打印时由打印器先索引，文本不缺，打印之前列成员却缺；声明在 extension 里的协议连文本也缺一块。五个镜像里有两个协议的默认实现是后来才补上的，都在 SwiftUICore 的顶层：`TextRenderer` 与 `CAFilterProvider`；声明在 extension 里的那种只在 fixture 里造得出。
  2. 同一个嵌套类型有几条类型记录时，索引器把它挂到父类型下几次，父类型就印它几遍，整份 interface 也一样。只有 libswiftCore 有这样的类型，共 15 处，例如 `Dictionary.Iterator` 有五条记录。
  - 归组规则本身没有漏印：五个镜像里，整份 interface 印的每一块都有条目印它。
- **成员地址现在怎么算**：RV 的 `memberAddresses(for:)`（`RVS:1163`）逐类收 `functions`、`staticFunctions`、`constructors`、`allocators`、变量与下标的每个 accessor，地址写成十六进制字符串。`MachORepresentableWithCache.address(forOffset:)`（MachOKitExtensions）给的就是没有加 slide 的虚拟地址，cache 里的镜像已经加回 shared region 起点，库里直接交出数值即可。
- **Objective-C 一侧**：`RuntimeObjCSection.memberAddresses(for:)` 从 `classInfoChain` / `protocolInfo` / `categoryInfo` 取方法的 IMP，再按 getter、setter 的 selector 配属性；类方法与实例方法分两张表，因为 `-description` 与 `+description` 会重名。没有实现的方法（协议要求）不列。
- **`SwiftDefinedObjCProtocols`**：协议记录 `flags` 的 bit 0（`ProtocolDescriptorFlags::IsSwift`）或旧式名字 `_TtP…_`，任一成立就是 Swift 写的；同名协议可能有两条记录，所以每条都要看。MOS 的索引器只留最后一条，拿不到这个事实。
- **标记的先例**：`AnnotationRegion` 的种类可以带名字，`AnnotationRegion.Kind.attachedMacro(_:)` 已经这样标出宏属性那一行（`SwiftDeclarationPrinter+Headers.swift`）。相邻两个同种区域读回来仍是两个，`DefinitionRegion` 则会并成一个。
- **RV 现在靠猜定位成员**：全文搜索要知道每个成员在哪一行，`RuntimeMemberDeclarationLocator`（`Search/Matching/`）拿成员的种类、是否静态与名字，去印好的文本里逐行认，重载按印出的先后配对。打印器自己最清楚哪一段是哪个成员，却没有说出来。
- **成员都经过同一处打印**：`printMembersByOffset` 与 `printMembersByCategory` 最后都走 `renderMember(_:level:context:marksObservationIgnored:)`；字段、枚举 case、`deinit` 与关联类型各有自己的一处。
- **找声明镜像**：`RelationshipGraphLoader.dependencyImage(declaring:)`（`SwiftSectionKit`，私有）按类型拼出导出符号名，在依赖的导出表里找。Objective-C 协议没有这样的符号，每个用到它的镜像都有一份拷贝。
- **名字怎么找类型**：`RelationshipGraph.types(named:)` 已经支持 runtime 名、mangled 名、限定名与单独的类型名，两个新命令直接用它，与 `hierarchy`、`relationships` 一致。
- **下游**：RV 读成员地址的有它的命令行、MCP 与交叉引用（`MemberAddressMatching` 按 `kind` 字符串认行，新增的种类不能落进它的「变量」一支）。

## 提议方案

**一个镜像的 Swift 声明分成条目，规则只写一处。** MSS 新增条目目录：从索引好的 `SwiftDeclarationIndexer` 列出全部条目，并回答每个条目由哪些定义组成。`SwiftInterfaceBuilder` 的分块顺序不变，但用测试钉住：所有条目的定义合起来，恰好是整份 interface 印的那些，每个一次。

**RV 的归组规则原样搬。** 包括从 C 导入的类型的例外、`@objc` 协议带着自己的 extension、分类遵守的归属与导出过滤。宿主自己的东西不搬：显示名、图标、属性标记、用户做的泛型特化。特化出来的类型由宿主直接把定义交给库，照样能打印、能列成员。

**先等价搬迁，再修不一致。** RV 换上条目目录之后，条目列表与接口文本必须与基准逐字节相同；对上之后，再修「前期调研」列出的两处，每处先有变红的测试。

**成员列表从条目的定义算，直接算对。** 接口里印出来的成员，列表里都有；另外还列出默认折叠掉的宏生成成员，因为它们有真实的代码。每个成员带名字、种类、是否静态、所在的定义，以及一到多份实现：函数一份，变量与下标每个 accessor 一份，类的 `deinit` 两份（释放入口与用户写的函数体）。同一地址的几个成员都列出来，地址只是属性，不当身份。

**Objective-C 的成员归 MOS。** 索引器按类、协议、分类给出成员，方法一份实现，属性按 getter 与 setter 各一份。「协议是不是 Swift 写的」也由它回答，走查时每条记录都看。

**成员在文本里的范围用标记给出，默认关闭。** 两个打印器各加一个开关，打开后每个成员连同它上面的注释包进一个 `AnnotationRegion`，种类里带成员的键，与成员列表里的键是同一个字符串。不开时输出逐字节不变。

**键由所在的那块定义与符号名组成。** 同一块定义里，键取成员第一个函数符号的 mangled 名，Objective-C 取 `-[类 selector]` 或属性名；没有代码的字段与枚举 case 取名字。跨块比较时由宿主加上是哪一块：协议的一个默认实现满足两条要求时，类型的两块遵守都会列它。

**类型列表从关系图取。** 图里已经知道一个镜像声明了哪些 Objective-C 与 Swift 类型、哪两个是同一个。补上嵌套关系与分类归属，就能给出一份合并的列表；排序、分组、显示名、图标留给宿主。

**找声明镜像的那段代码公开出来。** 给一个 `RelatedType` 和一组候选镜像，按导出表回答是哪一个，不建索引；没有导出的类型与 Objective-C 协议答不出，返回空。

**命令行：**

- `swift-section members <类型>`：列出一个类型在指定镜像里的成员与地址，Swift 与 Objective-C 两面都列，按所在的定义分组；`--member <文字>` 只留名字里含它的，`--json` 与 `--output-path` 同其他命令。没有实现的成员（协议要求、字段）不列。一个类两种语言都认识时，两面各成一段。
- `swift-section interface --type <类型>`：只印这个类型的条目，不带 import 与全局量，其余选项照旧。它在这个镜像里只是 Objective-C 类、又没有 Swift extension 时报错，并指向 `objc interface`。`--type` 与 `--header` 这类整份选项可以同用。

### 非目标

- C++ 的成员与接口：RV 从 MachOKitExtensions 读，归宿不是这两个库。
- 不建索引就列出类型或成员：要另做一条轻量走查，是 0126 后续项里的事。
- 改整份 `interface` 的分块顺序：现有输出要逐字节不变。
- 行号、列号与 UTF-16 换算：标记读回来就是文本里的范围，换算留给宿主。
- RV 的全文搜索与界面改用成员标记：要改语料的存法，见「后续项」。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| RV `Tests/RuntimeViewerCoreTests/InterfaceEntryBaselineTests.swift` 与 `Snapshots/interface-entry-*` | 新增 | 录下固定镜像的条目、每个条目的定义与接口文本摘要、成员列表，两种读取器各一份 | 搬迁的对照基准 | 1 |
| MSS `Sources/Output/SwiftInterface/Entries/SwiftInterfaceEntry.swift` | 新增 | 条目：主体、种类、子条目 | 给宿主列一个镜像 | 2 |
| MSS `Sources/Output/SwiftInterface/Entries/SwiftInterfaceDefinition.swift` | 新增 | 一个条目印的一块：五种定义 | 打印与成员共用 | 2 |
| MSS `Sources/Output/SwiftInterface/Entries/SwiftInterfaceEntryCatalog.swift`、`+Definitions.swift` | 新增 | 从索引器列条目；条目到定义的规则 | 归组规则唯一一份 | 2、5 |
| MSS `Sources/Output/SwiftInterface/Entries/SwiftDeclarationPrinter+Entries.swift` | 新增 | 打印一块定义、打印一串定义（空的不占空行、分类遵守走导出过滤） | RV 与命令行共用 | 3 |
| MSS `SwiftInterfaceBuilder` | 修改 | 分类遵守的导出判断改用条目目录里的那份 | 同一规则不写两遍 | 3 |
| RV `RuntimeSwiftSection` | 修改 | `allObjects()` 把条目换成 `RuntimeObject`；删掉 `InterfaceDefinitionName`、`PrintedDefinition` 与归组的私有函数 | 改用库 | 4 |
| MSS `Sources/Output/SwiftInterface/Members/`：`SwiftInterfaceMember.swift`、`SwiftInterfaceDefinition+Members.swift`、`NodeReference+DeclaredParameterLabels.swift` | 新增 | 成员与它的实现；从一块定义收成员；带参数标签的名字 | 成员列表 | 6 |
| MSS `Sources/Declaration/SwiftDeclaration/Model/Members/MemberIdentifier.swift` | 新增 | 成员的键 | 打印器与成员列表共用 | 6、9 |
| MOS `Sources/ObjCIndexing/ObjCInterfaceMember.swift`、`Sources/ObjCDeclarationRendering/ObjCMemberIdentifier.swift` | 新增 | 类、协议、分类的成员与实现地址；成员的键 | Objective-C 的成员归这个库 | 7 |
| MOS `ObjCInterfaceIndexer` | 修改 | `isSwiftDefinedProtocol(named:)`：走查时每条协议记录都看 | 取代 RV 的 `SwiftDefinedObjCProtocols` | 7 |
| RV `RuntimeSwiftSection` / `RuntimeObjCSection` · `memberAddresses(for:memberName:)` | 修改 | 改查两个库，只留名字过滤与转换 | 列表与接口一致 | 8 |
| MSS `SwiftDeclarationIndexer` | 修改 | 一个类型的几条记录只挂到父类型下一次 | 重复印 | 5 |
| RV `SwiftDefinedObjCProtocols.swift` | 删除 | 由 MOS 回答 | 不留两份 | 8 |
| RV `MemberAddressMatching.swift` | 修改 | 认得 `deinit` 两种实现，不当成变量 | 新增的种类 | 8 |
| MSS `SwiftDeclarationPrintConfiguration.marksMembers`、`AnnotationRegionKind+Member.swift` | 新增 | 开关与 `AnnotationRegion.Kind.member(_:)` | 成员范围 | 9 |
| MSS `SwiftDeclarationPrinter.swift`、`+MemberRegions.swift`、`+Headers.swift`、`+ObjCImplementation.swift`、`+ObjCProtocols.swift` | 修改 / 新增 | 成员、字段、枚举 case、`deinit`、关联类型各包一层 | 同上 | 9 |
| MOS `ObjCInterfaceBuilder`、`ObjCDump+SemanticString.swift`、`AnnotationRegion+ObjCMembers.swift` | 修改 / 新增 | `marksMembers`，方法、属性与实例变量各包一层 | 同上 | 10 |
| MOS `ObjCRelationshipTable` | 修改 | 记下分类的名字与所属的类 | 类型列表要分类归属 | 11 |
| MSS `SwiftRelationshipTable`、`RelatedTypeCatalog`、`RelationshipGraph+Names.swift` | 修改 | 每个类型记父类型的位置；只被扩展的类型也记下、按名字找得到 | 类型列表要嵌套；`--type` 要找得到别的镜像的类型 | 11、13 |
| MSS `Sources/Declaration/TypeRelationships/DeclaredType.swift` | 新增 | 一个镜像声明的类型 | 合并的类型列表 | 11 |
| MSS `Sources/Declaration/TypeRelationships/RelatedType+DeclaringImage.swift` | 新增 | 按导出表找声明镜像 | 公开现成能力 | 12 |
| MSS `RelationshipGraphLoader` | 修改 | 删掉私有的那份，改用上一行 | 不留两份 | 12 |
| MSS `Sources/Commands/SwiftSectionKit/Swift/InterfaceRequest.swift`、`InterfaceRequestError.swift`，`SwiftInterfaceBuilder.printEntries(_:of:)` | 修改 / 新增 | `typeName: String?`；只印几个条目 | 单类型接口 | 13 |
| MSS `Sources/Commands/SwiftSectionKit/Members/ImageTypeLookup.swift` | 新增 | 按名字在一个镜像里找类型，对到 Swift 条目与 Objective-C 声明 | 两个命令共用 | 13、14 |
| MSS `Sources/Commands/SwiftSectionKit/Members/MembersRequest.swift`、`MembersReport.swift` | 新增 | 请求与文本、JSON 报告 | `members` 命令 | 14 |
| MSS `Sources/Executables/swift-section/Commands/InterfaceCommand.swift`、`MembersCommand.swift`、`SwiftSectionCommand.swift` | 修改 / 新增 | 选项、子命令 | 命令行 | 13、14 |
| MSS 测试：`SwiftInterfaceTests`、`TypeRelationshipsTests`、`SwiftSectionKitTests`、`SwiftSectionCommandTests` | 新增 / 修改 | 每条规则一条用例；整份与条目的一致性 | 回归 | 2–14 |
| MOS 测试：`ObjCIndexingTests`、`ObjCInterfaceTests` | 新增 / 修改 | 成员、标记、协议来源 | 回归 | 7、10、11 |
| 三个仓库的模块文档、`SwiftSectionKit` 指南、README、插件 skill、`AGENTS.md`、术语表 | 修改 | 新命令、新类型、条目与成员键两个术语 | 同批文档 | 各步、15 |

## 架构图

What moves, and where the one rule ends up:

```text
RuntimeViewer
  RuntimeSwiftSection
~   allObjects()                         entry -> RuntimeObject (names, icons, flags)
-   InterfaceDefinitionName, PrintedDefinition
-   printedDefinitions(for:) and its five grouping helpers
~   memberAddresses(for:memberName:)     filter + convert
  RuntimeObjCSection
~   memberAddresses(for:memberName:)     filter + convert
- SwiftDefinedObjCProtocols

MachOSwiftSection
  SwiftInterface
+   SwiftInterfaceEntryCatalog           which entries an image has, what each prints
+   SwiftInterfaceDefinition             one printed block
+   SwiftInterfaceMember                 one member and its implementations
~   SwiftInterfaceBuilder                whole image, same output
  SwiftPrinting
~   SwiftDeclarationPrinter              marksMembers (off by default)
  TypeRelationships
+   DeclaredType                         one image's types, both languages, once each
+   RelatedType.declaringImage(among:)   export tries only
  SwiftSectionKit
~   InterfaceRequest                     typeName
+   MembersRequest

MachOObjCSection
  ObjCIndexing
+   ObjCInterfaceMember                  methods, property accessors, addresses
~   ObjCInterfaceIndexer                 isSwiftDefinedProtocol(named:)
~   ObjCRelationshipTable                categories
  ObjCInterface
~   ObjCInterfaceBuilder                 marksMembers (off by default)
```

One type, from its name to its text and its members:

```text
type name --> RelationshipGraph.types(named:) --> SwiftInterfaceEntryCatalog.entries(for:)
                                                          |
                                                          v
                                            definitions(of: entry)   [ordered blocks]
                                               |                 |
                          SwiftDeclarationPrinter                SwiftInterfaceDefinition.members(in:)
                                               |                 |
                      text, .member(identifier) regions   <==>   identifier, implementations
                                               |                 |
                            interface --type / host view   members / host tree / disassembler
```

## 界面原型图

无：命令行与库的改动，RV 的界面不变。`members` 的输出样例在「详细设计」。

## 详细设计

### MachOSwiftSection · `SwiftInterface`

```swift
/// One item of the list a host shows for an image: a type or protocol the
/// image declares, or what it adds to one of another image.
public struct SwiftInterfaceEntry: Hashable, Sendable {
    public enum Subject: Hashable, Sendable {
        case type(TypeName)
        case `protocol`(ProtocolName)
        /// An `@objc` protocol declared in Swift, which has no descriptor.
        case objcProtocol(ProtocolName)
        case typeExtension(ExtensionName)
        case protocolExtension(ExtensionName)
        case typeAliasExtension(ExtensionName)
        case conformance(ExtensionName)
    }

    public let subject: Subject
    /// The types and protocols nested in it, each an entry of its own.
    public let children: [SwiftInterfaceEntry]
}

/// One block of an entry's interface.
public enum SwiftInterfaceDefinition: Sendable {
    case type(TypeDefinition)
    case `protocol`(ProtocolDefinition)
    case `extension`(ExtensionDefinition)
    case objcProtocol(ObjCProtocolDefinition)
    /// `isNotExported` when the exported-only filter leaves it out.
    case objcCategoryConformance(ObjCCategoryConformance, isNotExported: Bool)
}

/// Which entries an image has and which definitions each one prints.
///
/// Every definition a whole interface prints belongs to exactly one entry.
public struct SwiftInterfaceEntryCatalog<MachO: MachOSwiftSectionRepresentableWithCache>: Sendable {
    @_spi(Support) public init(indexer: SwiftDeclarationIndexer<MachO>)

    /// The image's top-level entries, in the order the image declares them.
    public let entries: [SwiftInterfaceEntry]

    /// The blocks of `entry`, in printing order: the declaration first, then
    /// its extensions and conformances. Empty for an entry of another image.
    public func definitions(of entry: SwiftInterfaceEntry) -> [SwiftInterfaceDefinition]

    /// The entries about the type or protocol `name`: its own, and the ones
    /// for what the image adds to it.
    public func entries(for name: TypeName) -> [SwiftInterfaceEntry]
    public func entries(for name: ProtocolName) -> [SwiftInterfaceEntry]
}

extension SwiftDeclarationPrinter {
    @_spi(Support) public func printDefinition(_ definition: SwiftInterfaceDefinition) async throws -> SemanticString
    /// The blocks one after another, a blank line between two. A block that
    /// prints nothing takes no blank line.
    @_spi(Support) public func printDefinitions(_ definitions: [SwiftInterfaceDefinition]) async throws -> SemanticString
}

extension SwiftInterfaceBuilder {
    /// The interface of `entries` alone, under the header when one is
    /// configured. A block that throws drops only itself.
    @_spi(Support) public func printEntries(_ entries: [SwiftInterfaceEntry], of catalog: SwiftInterfaceEntryCatalog<MachO>) async -> SemanticString
}
```

成员：

```swift
/// A member an entry's interface declares, with the code behind it.
public struct SwiftInterfaceMember: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable, Codable, CaseIterable {
        case function, initializer, allocator, variable, `subscript`, deinitializer
    }

    public struct Implementation: Hashable, Sendable {
        public enum Role: Hashable, Sendable {
            case body
            case accessor(AccessorKind)
            /// Where the value of a stored `static` property lies: data, not
            /// code.
            case storage
            /// The body of a class's `deinit`, beside the deallocator that
            /// calls it.
            case destructor
        }

        public let role: Role
        public let symbolName: String
        /// The unslid virtual address; for an image in a dyld shared cache,
        /// the shared region's start is part of it.
        public let address: UInt64
    }

    /// The key an `AnnotationRegion.Kind.member(_:)` region carries for this
    /// member. Unique within its block, not among the blocks of an entry.
    public let identifier: String
    /// Without parameter labels: `insert`, `init`, `subscript`.
    public let name: String
    /// With them: `insert(_:at:)`, `init(rootView:)`, `subscript(_:)`.
    public let fullName: String
    public let kind: Kind
    public let isStatic: Bool
    /// Whether it is a protocol's requirement, whose addresses are those of
    /// the requirement's records, where no code lies.
    public let isRequirement: Bool
    public let implementations: [Implementation]
}

extension SwiftInterfaceDefinition {
    /// The members the block declares, in declaration order, the ones a
    /// folded macro attribute stands for included. Members of a nested type
    /// belong to that type's entry.
    public func members<MachO: MachOSwiftSectionRepresentableWithCache>(in machO: MachO) throws -> [SwiftInterfaceMember]
}
```

- 键的算法只有一处（`MemberIdentifier`，`package`），打印器与成员列表都调它：有符号的取第一个 accessor 或函数的 mangled 名；字段与枚举 case 取 `field:<名字>`；`deinit` 取 `deinit`；关联类型与遵守里的 `typealias` 取 `associatedtype:<名字>`；`@objc` 协议的要求取 `requirement:-<selector>` 或 `requirement:+<selector>`。没有代码的只出现在标记里，不进成员列表；存储属性留有 accessor 的两边都在。
- 协议要求的地址是描述符里那条记录的，接口的地址注释印它，所以成员列表也有，用 `isRequirement` 标出来；`static` 存储属性的存储同理，role 是 `storage`。
- 不标记的：符号被剥掉的协议要求（印成注释，没有键可用）、全局函数与变量（不属于任何条目）、按 Objective-C 方法改写出来的导入声明。
- 取成员前先让定义完成索引（`index(in:)`），与打印器一样；这一步抛错时整块抛错，不返回半份。
- RV 的 `kind` 字符串由它自己从 `Kind`、`Role` 与 `isStatic` 拼回，线上消息不变；新增的行写成 `deinit`、`destructor`，存储写成 `storage` 与 `static storage`。

### MachOSwiftSection · `SwiftPrinting` 与 `SwiftDeclarationRendering`

```swift
extension AnnotationRegion.Kind {
    /// One member of a definition and the comments above it, named by the
    /// member's `identifier`.
    public static func member(_ identifier: String) -> Self
    /// The identifier of a `member(_:)` kind; `nil` for any other.
    public var memberIdentifier: String? { get }
}

extension SwiftDeclarationPrintConfiguration {
    /// Wraps each member in an `AnnotationRegion` of kind `member(_:)`. Off by
    /// default, and off the output is unchanged byte for byte.
    public var marksMembers: Bool
}
```

`member(_:)` 的原始值是 `member.` 加键，写法照 `attachedMacro.…`。键里出现控制字符时不标记，与 `DefinitionRegion` 的处理一致。声明放在 `SwiftDeclarationRendering`；MOS 不依赖 MSS，自己声明一份，名字叫 `objcMember(_:)`、前缀 `objcMember.`，宿主同时 import 两个库时才不会有歧义。两边的测试各钉住前缀。

### MachOObjCSection · `ObjCIndexing` 与 `ObjCInterface`

```swift
/// A method or property an Objective-C class, protocol or category declares.
public struct ObjCInterfaceMember: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable, Codable, CaseIterable {
        case method, property
    }

    public struct Implementation: Hashable, Sendable {
        public enum Role: String, Hashable, Sendable, Codable {
            case method, getter, setter
        }

        public let role: Role
        public let selector: String
        /// `-[NSView frame]`.
        public let symbolName: String
        /// The unslid virtual address.
        public let address: UInt64
    }

    public let identifier: String
    /// The selector, or the property's name.
    public let name: String
    public let kind: Kind
    public let isClassMember: Bool
    /// Empty for a requirement no code stands behind.
    public let implementations: [Implementation]
}

extension ObjCInterfaceIndexer {
    /// `nil` when the image has no such class. The class's own members only,
    /// not its superclasses'.
    public func members(ofClassNamed name: String) -> [ObjCInterfaceMember]?
    public func members(ofProtocolNamed name: String) -> [ObjCInterfaceMember]?
    /// `uniqueName` is `ClassName(CategoryName)`.
    public func members(ofCategoryNamed uniqueName: String) -> [ObjCInterfaceMember]?

    /// Whether Swift source declares the protocol, as far as the image tells:
    /// one renamed with `@objc(Name)` whose only record here was written by
    /// clang is not recognized.
    public func isSwiftDefinedProtocol(named name: String) -> Bool
}

extension AnnotationRegion.Kind {
    /// One member of a class, protocol or category and the comments above it.
    public static func objcMember(_ identifier: String) -> Self
    public var objcMemberIdentifier: String? { get }
}

extension ObjCRelationshipTable {
    /// The classes, whichever image declares them, this image's categories
    /// extend, and the unique names of the categories on one.
    public let categorizedClassNames: [String]
    public func categoryNames(ofClassNamed className: String) -> [String]
}
```

`ObjCInterfaceBuilder.init` 多一个带默认值的 `marksMembers: Bool = false`，放在 `marksCommentStructure` 之后。方法的键就是 `-[类 selector]`；属性的是 `@property -[类 名字]`，与同名方法分得开；实例变量的是 `@ivar [类 名字]`，只出现在标记里。链接器把分类并进同镜像的类，同一个 selector 会有两条，第二条的键带 ` #2`。

### MachOSwiftSection · `TypeRelationships`

```swift
/// A type one image declares, as a host's list shows it.
public struct DeclaredType: Hashable, Sendable {
    /// The face the graph answers for: a Swift class's Swift one, an `@objc`
    /// protocol's Objective-C one.
    public let type: RelatedType
    /// The same type's other face.
    public let counterpart: RelatedType?
    /// The image's categories on it, as `ClassName(CategoryName)`.
    public let categoryNames: [String]
    /// The types nested in it.
    public let children: [DeclaredType]
}

public struct DeclaredTypes: Hashable, Sendable {
    public let types: [DeclaredType]
    /// The image's categories on classes other images declare.
    public let categoryNamesOfOtherImagesClasses: [String]
}

extension RelationshipGraph {
    /// What the image at `imagePath` declares; `nil` when the graph has
    /// neither of its tables.
    public func declaredTypes(inImageAt imagePath: String) -> DeclaredTypes?
}

extension RelatedType {
    /// The first of `images` whose export trie has the type's declaration.
    ///
    /// Reads no metadata and indexes nothing. `nil` for a type no image
    /// exports, and for an Objective-C protocol, which every image naming it
    /// has a copy of.
    public func declaringImage(among images: some Sequence<MachOFile>) -> MachOFile?
}
```

列表里 Swift 的在前（按类型记录，再是协议），只有 Objective-C 知道的在后（按 `__objc_classlist`，再是协议），不承诺排序。声明在 extension 里的类型挂在被扩展的类型下，被扩展的是别的镜像的类型时放在顶层。只被本镜像扩展、没有任何关系的类型也记进关系表，按名字找得到。`declaringImage(among:)` 只重新导出的镜像不算，这条规则现在就有。

### MachOSwiftSection · `SwiftSectionKit` 与命令行

```swift
public struct MembersRequest: Sendable, Equatable {
    public var typeName: String
    public var source: MachOSource
    /// Only members whose name contains it, ignoring case; `nil` lists all.
    public var memberName: String?
    public var report: MembersReport
    public var destination: ProductDestination
}

public enum MembersReport: Sendable, Hashable {
    case text
    /// One object, which decodes as `MembersReportDocument`.
    case json
}

/// `formatVersion`, `searchedImagePaths` and `results`; a result has a `type`
/// and `groups`, a group a `title` (`nil` for the type's own declaration) and
/// `members`, a member its implementations with role, symbol name and address.
public struct MembersReportDocument: Hashable, Sendable, Codable

extension InterfaceRequest {
    /// Only the entries about this type or protocol, looked up as
    /// `TypeHierarchyRequest.typeName` is; `nil` prints the whole image.
    public var typeName: String?
}

public enum InterfaceRequestError: Error {
    case noSwiftDeclaration(typeName: String, imagePath: String, objcDeclarationNames: [String])
}
```

文本报告（地址仅为示意）：

```text
SwiftUI.NSHostingView (Swift class)
  0x1A2B3C4D0  init     init(rootView:)
  0x1A2B3C5E0  getter   rootView
  0x1A2B3C610  setter   rootView
  0x1A2B3C700  deinit   deinit

  extension SwiftUI.NSHostingView: AppKit.NSUserInterfaceValidations
  0x1A2B3D120  func     validateUserInterfaceItem(_:)

SwiftUI.NSHostingView<A> (Objective-C class)
  0x1A2B3E000  method   -[SwiftUI.NSHostingView<A> layout]
```

- JSON 的外层与 `relationships --json` 一致，有 `formatVersion` 与 `results`；每个结果有 `type` 与 `groups`，每组有标题与成员，成员带 `symbolName`。
- 名字没有命中：报错写明搜了哪个镜像，与 `hierarchy` 相同。命中了但没有任何带代码的成员：印出类型一行，退出码 0，stderr 说明没有成员。
- `interface --type` 命中的类型在本镜像没有任何条目：报错「This image has no Swift declaration of NSView; `swift-section objc interface NSView` prints its header.」，退出码 1。库里的错误只带名字，命令是包装层写的。
- 单类型接口仍要索引整个镜像，耗时与整份 `interface` 的索引阶段相同，只省打印。

## 影响

### 源码兼容性（source compatibility）

- **MOS、MSS：纯新增。** 两个打印配置各多一个默认关闭的字段，`ObjCInterfaceBuilder.init` 多一个带默认值的参数。
- **RV：内部重构。** 公开方法与线上消息的编码不变；成员列表会变长。

### 下游影响

- RV：步骤 4、8 改写，步骤 15 改钉。它的命令行与 MCP 的成员列表多出 extension、协议遵守、默认实现、`deinit` 与 `static` 存储的行；原有的行一条不少，次序改按声明的先后，initializer 的名字由空串变成 `init`。
- `swift-section` 用户：多一个子命令与一个选项。已有命令的输出只变两处：`interface` 不再把同一个嵌套类型印好几遍（系统镜像里只有 libswiftCore 有）；`hierarchy` 与 `relationships` 认得只被扩展的类型，原来报找不到。
- 等着用的宿主：成员列表、文本范围、类型列表、声明镜像四样随同一版发出。

### 文档与示例

Release note 要写：`swift-section members`；`interface --type`；成员标记与两个新的库入口。

## 落地步骤

1. **录基准** —— RV 的基准测试与快照
   - 依赖：无
   - 行为：
     - Foundation、AppKit、SwiftUI、SwiftUICore 与 libswiftCore 五个镜像，两种读取器各录一份：条目与嵌套、每个条目的定义序列、接口文本的摘要、成员列表
     - 对照整份 interface，列出印了两遍与一遍都没有的定义，以及印过之后才补齐的条目；「前期调研」里不成立的不一致删掉
   - 验收：连跑两次 `queued-build swift test --filter InterfaceEntryBaselineTests` → 退出码 0，两次写出的文件逐字节相同
   - 证据：在 MacBook（26B131）上跑两遍，都是「1 test in 1 suite passed」、退出码 0，每遍 10 分半；`diff -rq` 比两遍写出的 70 个文件，没有输出

2. **MSS：条目目录** —— `Entries/` 的前三个文件
   - 依赖：无
   - 行为：
     - 本镜像声明的类型，extension 与遵守都在它自己的条目里
     - 从 C 导入的类型，本镜像写的 extension 与遵守另成条目，importer 合成的留在类型条目
     - `@objc` 协议的 extension 不单独成条目
     - 只有分类遵守的外部类有自己的条目
     - 嵌套的类型与协议是子条目
     - 协议的默认实现只出现一次
   - 验收：`swift test --filter SwiftInterfaceEntryCatalogTests` 覆盖以上每条 → 退出码 0，每条规则改坏后变红
   - 证据：`SwiftInterfaceEntryCatalogTests` 全过，退出码 0。逐条改坏规则再跑：自己的 extension、C 类型的 extension 与遵守、importer 合成的遵守、`@objc` 协议的 extension、只有分类遵守的类、嵌套类型、默认实现只出现一次，都变红

3. **MSS：打印一个条目** —— `SwiftDeclarationPrinter+Entries.swift`、`SwiftInterfaceBuilder`
   - 依赖：步骤 2
   - 行为：
     - 空的定义不占空行
     - 开着只印导出时，不导出的分类遵守不印；标记可选内容时带可见条件
     - 整份 interface 的输出不变
   - 验收：渲染 A/B（`Scripts/run-rendering-ab-verification.py`）→ 退出码 0，逐字节相同
   - 证据：渲染 A/B 退出码 0，102 组 `dump` 与 `interface` 全部逐字节相同：两份系统缓存、五个 iOS 模拟器版本与进程内，基线 `39b43d2d` 对最终源码（公司那台，release）。空定义与导出过滤的两条有 `SwiftInterfaceEntryCatalogTests` 用例

4. **RV：改用条目目录** —— `RuntimeSwiftSection`
   - 依赖：步骤 1、3
   - 行为：
     - 每个条目换成的 `RuntimeObject` 与基准相同，显示名、种类、属性不变
     - 用户做的泛型特化仍能打印
     - 全文搜索的语料不变
   - 验收：基准测试与 `RuntimeViewerCore` 全量测试 → 退出码 0
   - 证据：改前改后各写出五个镜像、两种读取器的条目、定义与接口文本，`diff -rq` 没有差异（MacBook，26B131；改后对着步骤 5 之前的库 `bbab950`）；基准测试退出码 0。`RuntimeViewerCore` 全量 1,497 条全过，退出码 0（MacBook）

C1. **检查点：搬迁等价** —— 依赖：步骤 4
   - 验收：五个镜像的条目、定义序列与接口文本，对照步骤 1 的基准 → 没有差异；载入三个镜像的时间与内存与改前相差不超过 5%
   - 证据：五个镜像、两种读取器的条目、定义与接口文本，`diff -rq` 没有差异（MacBook，26B131）。载入 Foundation、AppKit、SwiftUI，改前改后各跑七次、交替着跑：CPU 14.9 秒对 14.9 秒，堆 123.9 MB 对 123.5 MB，进程占用 273.4 MB 对 274.2 MB

5. **修：漏印与重复印** —— `SwiftInterfaceEntryCatalog+Definitions.swift`、`SwiftDeclarationIndexer.swift`
   - 依赖：C1
   - 行为：
     - 步骤 1 确认的每处不一致各有一条先红后绿的用例
     - 所有条目的定义合起来，恰好是整份 interface 印的那些，每个一次
   - 验收：一致性测试在五个系统镜像上跑 → 漏 0 个、重复 0 个；RV 基准只在这几处变化，逐条列进决策日志
   - 证据：`InterfaceEntryContractTests` 在 libswiftCore、Foundation、AppKit、SwiftUICore、SwiftUI 上漏 0、重复 0，退出码 0。RV 基准对照步骤 1：libswiftCore 少 13 个条目，都是同一类型印多遍的；SwiftUICore 的 `TextRenderer` 与 `CAFilterProvider` 各多一块默认实现；其余逐字节相同

6. **MSS：Swift 成员** —— `SwiftInterfaceMember.swift`
   - 依赖：步骤 2
   - 行为：
     - 重载各是一个成员，键不同
     - getter 与 setter 是同一个成员的两份实现
     - 同一地址的几个成员都列出来
     - 默认实现、extension 与遵守里的成员都在
     - 类的 `deinit` 有两份实现，`~Copyable` 结构体有一份
     - 宏生成的成员也在
     - cache 里的镜像，地址含 shared region 起点；单独的文件，地址与 `nm` 一致
   - 验收：现编的 fixture 上，逐个成员的地址与 `nm` 对照 → 全部一致
   - 证据：`SwiftInterfaceMemberTests` 全过，退出码 0：现编的 fixture 上，每份实现的地址等于符号表里那个符号的值；系统缓存里的镜像对照导出表，地址含 shared region 起点

7. **MOS：Objective-C 成员与协议来源** —— `ObjCInterfaceMember.swift`、`ObjCInterfaceIndexer`
   - 依赖：无
   - 行为：
     - 同名的实例方法与类方法各有自己的地址
     - 自定义 getter、setter 的属性配得上
     - 没有实现的协议要求，实现为空
     - 不含父类的成员
     - `flags` 的 bit 0 或旧式名字，任一条记录成立就算 Swift 写的
   - 验收：AppKit 的 `NSView`，成员地址对照 `objc dump` 印的 IMP → 全部一致
   - 证据：`ObjCInterfaceMemberAddressTests` 对 AppKit 的每个类（含 `NSView`）与每个分类，拿成员地址对照接口印的 IMP，全部一致；`ObjCInterfaceMemberTests` 对照运行时给出的地址。退出码 0

8. **RV：成员与协议来源改查库** —— `RuntimeSwiftSection`、`RuntimeObjCSection`、`MemberAddressMatching`
   - 依赖：步骤 4、6、7
   - 行为：
     - 原有的行一条不少，种类字符串不变
     - 新增的 `deinit` 行不会被交叉引用当成变量
     - `SwiftDefinedObjCProtocols` 删除后，侧边栏的标记不变
   - 验收：成员列表对照步骤 1 的基准 → 只有新增，没有减少与改动；`RuntimeViewerCore` 全量测试退出码 0
   - 证据：对照同一份基准，十组成员列表共 88,782 行一行不少，新增 105,464 行（SwiftUI 15,380 → 34,800 行），Objective-C 的条目与成员逐字节相同。同一个条目里改按声明的先后排，原来按种类排。全量测试同步骤 4

C2. **检查点：成员列表与接口一致** —— 依赖：步骤 5、8
   - 验收：五个镜像的每个条目，接口里带 `Address:` 注释的地址集合，都在成员列表里 → 缺 0 个
   - 证据：同一个契约测试：五个镜像里，每块定义印出的地址都是它某个成员的地址，缺 0 个

9. **MSS：成员标记** —— `marksMembers` 与打印器
   - 依赖：步骤 6
   - 行为：
     - 每个印出来的成员恰好一个区域，含它上面的注释
     - 区域的键能在成员列表里找到，或属于没有代码的种类
     - 嵌套类型的成员落在嵌套类型的 `DefinitionRegion` 里
     - 折叠的宏成员不标，展开时标
     - 不开时输出逐字节不变
   - 验收：SwiftUI 的整份 interface，去掉标记后与不开时比较 → 逐字节相同；渲染 A/B 退出码 0
   - 证据：契约测试在五个镜像上逐块核对：每个印出来的成员恰好一个区域，去掉标记后与不开时逐字节相同；宏成员折叠时不标、展开时标，另有 fixture 用例。渲染 A/B 同步骤 3，102 组相同

10. **MOS：成员标记** —— `ObjCInterfaceBuilder` 与渲染
    - 依赖：步骤 7
    - 行为：
      - 方法、属性、实例变量各一个区域
      - 去掉合成 accessor 的选项下，属性的区域仍能对上 getter 与 setter
      - 不开时输出逐字节不变
    - 验收：AppKit 全部类的头文件，开与不开各印一遍，去掉标记后比较 → 逐字节相同
    - 证据：`ObjCMemberRegionTests` 对 AppKit 的全部类、分类与协议各印两遍，去掉标记后逐字节相同；去掉合成 accessor 时属性的区域仍对得上 getter 与 setter。退出码 0；平时只抽十六分之一的类，设 `OBJC_SECTION_EVERY_APPKIT_CLASS` 才跑全部

C3. **检查点：文本与成员互相找得到** —— 依赖：步骤 9、10
    - 验收：AppKit 与 SwiftUI 的每个条目，由区域的键查成员列表、再由成员查回区域 → 两边都没有落空的
    - 证据：AppKit 与 SwiftUI 的 Swift 部分由契约测试两个方向互查，没有落空；Objective-C 部分由 `ObjCMemberRegionTests` 核对 AppKit 的全部类

11. **合并的类型列表** —— MOS `ObjCRelationshipTable`、MSS `DeclaredType`
    - 依赖：无
    - 行为：
      - 注册给 Objective-C 的 Swift 类只出现一次，另一面写在 `counterpart`
      - 嵌套的类型在父类型下面
      - 本镜像的分类跟着类走，别的镜像的类单独列
      - 从 C 导入的类型也在列
    - 验收：AppKit 与 SwiftUI 的列表，对照 `__objc_classlist` 与 `__swift5_types` 的条数扣掉配对数 → 相等；关系表增加的内存不超过 5%
    - 证据：`DeclaredTypesTests` 全过，含 AppKit、SwiftUI 与 CoreTransferable 三个系统镜像：列表条数等于两张类型表的条数减去配对数，分类也一条不少不多。关系表随 RV 载入三个镜像一起量：堆 123.9 MB 对 123.5 MB，没有增加

12. **找声明镜像** —— `RelatedType+DeclaringImage.swift`、`RelationshipGraphLoader`
    - 依赖：无
    - 行为：
      - 由 AppKit 的依赖找到 `NSObject` 在 `libobjc.A.dylib`
      - 只是重新导出的镜像不算
      - Objective-C 协议与没有导出的类型返回空
      - `hierarchy` 的输出不变
    - 验收：在整个系统缓存里找 `NSObject`、`SwiftUI.View` 与 `CALayer` → 都答对，每个不超过 5 秒
    - 证据：`DeclaringImageTests` 全过。在 MacBook（26B131）的整个系统缓存里找：`NSObject` 在 `libobjc.A.dylib`，0.4 毫秒；`SwiftUI.View` 在 SwiftUICore，28 毫秒；`CALayer` 在 QuartzCore，18 毫秒。Foundation 重新导出的 `NSCachedURLResponse` 只答 CFNetwork

13. **`interface --type`** —— `InterfaceRequest`、`InterfaceCommand`
    - 依赖：步骤 5
    - 行为：
      - 限定名、单独的类型名与 mangled 名都能用
      - 同名的几个类型都印
      - 纯 Objective-C 的类报错并指向 `objc interface`
      - 外部类型只印本镜像给它写的 extension
      - 不给 `--type` 时输出不变
    - 验收：`swift-section interface --type NSHostingView -n SwiftUI --uses-system-dyld-shared-cache` 对照 RV 命令行的 `interface` → 文本相同
    - 证据：`interface --type NSHostingView -n SwiftUI --uses-system-dyld-shared-cache` 对照 RV 的接口文本，806 行逐字相同（MacBook，26B131）；`InterfaceTypeRequestTests` 全过，退出码 0

14. **`members`** —— `MembersRequest`、`MembersCommand`
    - 依赖：步骤 5、6、7
    - 行为：
      - 两种语言的成员都列，按定义分组
      - `--member` 不分大小写
      - `--json` 能解码回来
      - 输出路径写不进去时，索引之前就报错
    - 验收：`NSHostingView`、`NSView`、`SwiftUI.View` 三个类型对照 RV 命令行的 `members --json` → 成员与地址集合相同
    - 证据：对照 RV 录下的成员列表，按「符号名 + 地址」比较：`NSView` 1,505 份、SwiftUICore 的 `View` 430 份、SwiftUI 给 `View` 写的 1,336 份，全部相同。`NSHostingView` 的 Swift 部分 537 份相同，命令另列 Objective-C 一面的 147 份，RV 不列泛型类的这一面

15. **文档、skill、发版改钉** —— 各仓库的文档行与 `Package.swift`
    - 依赖：C2、C3、11–14
    - 行为：skill 里写到的 flag 都能在 `--help` 里找到；模块清单、索引与术语表有新内容
    - 验收：MSS 全量测试（跳过 IntegrationTests）与渲染 A/B 退出码 0；RV 改钉后全新解析依赖能编过
    - 证据：MSS 全量与渲染 A/B 见「实测结果」。skill 里写的 flag 逐个对过 `--help`，两条插件校验都通过（`claude-isolated plugin validate`）。RV 六份锁文件都改钉，`RuntimeViewerCore` 全新解析后编过并跑完全量；收尾时 MOS 先发 0.10.110，MSS 换回版本范围，RV 的两个库换回 `next`

## 实测结果

- **MSS 全量**（跳过 IntegrationTests，带五个大系统镜像的契约测试，MacBook，26B131）：除 `SymbolicDemanglerFileTests` 的 6 条外全过。那 6 条要读 iOS 26.5 模拟器 runtime，那台没有；在公司那台补跑全过。
- **MOS 全量**（与 CI 同一条命令，另加 `OBJC_SECTION_EVERY_APPKIT_CLASS`，MacBook）：514 条全过，退出码 0。没跑 `MachOObjCSectionTests`：它读仓库外的文件，CI 也跳过。
- **RV `RuntimeViewerCore` 全量**：1,497 条全过，退出码 0（MacBook，空闲时）。先在公司那台满载时跑过一遍，红了 17 条，16 条是满载下的等待与时序断言，单独跑全过；另一条钉死了行首没有访问级别，是改钉带进来的 0127 所致，测试已改。
- **渲染 A/B**：102 组逐字节相同，退出码 0。`interface` 少印的那 15 处重复只在 libswiftCore，不在 A/B 的框架里，由 RV 基准与契约测试核对。
- **改坏再跑**：归组规则、成员列表、关系表与两条警告共 18 处，逐处改坏后对应的测试都变红。
- **载入成本**：Foundation、AppKit、SwiftUI 三个镜像，改前改后各七次取平均：CPU 14.9 秒对 14.9 秒，堆 123.9 MB 对 123.5 MB，进程占用 273.4 MB 对 274.2 MB。
- **落地时**（Ultra，macOS 27.3.1）：MSS 用已发布的 MOS 0.10.110 全新解析依赖后，全量 3,210 条没有失败，退出码 0，其中 15 条因缺条件自动跳过：五个大系统镜像的契约测试没开，要 macOS 27.2.1 系统缓存的几条在这台不跑，实现完成时在 MacBook 上跑过。MOS 的 CI 只有两处原来就有的失败。
- **没做的**：RV 的 App 没有编译、启动，也没有看界面；编过的是 `RuntimeViewerCore`、命令行（带上 App 包）与 MCP 三处。

## 后续项

- **RV 的全文搜索改用成员标记**：`RuntimeMemberDeclarationLocator` 按名字猜行号的那几百行可以删掉，重载与同名成员也不会再配错。要改语料的存法并重量内存，单独做。
- **成员列表带上类的 initializer（`…fc`）**：声明模型的 `constructors` 从没有人填，子类调用的那个函数因此不在列表里，也不在 ABI 比较里。录基准时五个镜像都是 0 条。要先让索引收它，并想好 ABI 快照怎么变，单独做。
- **带约束的 extension 里声明的类型，它的 extension 归回自己的条目**：符号与描述符对这种类型的写法不同，条目目录按写法比较，本镜像给它写的 extension 因此另成一条（RV 一直如此，整份 interface 不漏也不重）。改成按「同一声明」比较会动侧边栏的条目，单独做。
- **RV 的 `callers` / `callees` 认带参数标签的目标**：文档以 `updateOutputs(at:)` 为例，实际按不带标签的名字比较，一律报找不到，改之前就这样。库现在给得出带标签的名字，线上消息要多带一个字段。
- **MOS 的「去掉合成 accessor」一条测试偶发红**：`stripSynthesizedMethodsRemovesSetters` 取索引器列出的第一个「有 `setX:` 方法」的类，而 `classNames` 来自字典，次序每次运行都不同；抽中只读属性旁边手写的 setter（`NSProcessInfo.arguments`）就红，那本来就不该去掉。改动前的提交上反复跑，第 7 次变红。测试该排除这类属性，单独修。
- **MOS 的「每个类的链」一条测试偶发红**：同一进程里第一次用到 `NSRegularExpression` 时，它读出的 `version` 从 0 变成 1，子类 `NSDataDetector` 的比较正好跨过那一刻就红。改动前的代码也这样，原因与改法登记在 MOS 的 `CodeReviewAdjudications.md`。
- **成员带上签名**：名字之外给出整行声明，宿主就不必先打印接口。先看等着用的宿主需不需要。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-27 | Created as Draft | 0126 已定的第二份提案；0126 落地并随 0.30.0 发版后起草 |
| 2026-12-27 | 可选工序 | 用了带验收，没用独立方案对比与小实验 |
| 2026-12-27 | 范围带上三样附加能力 | 成员在文本里的范围、合并的类型列表、找声明镜像，与核心部分同一版发出，等着用的宿主一次接完 |
| 2026-12-27 | `interface --type` 只印 Swift | 否了连 Objective-C 头文件一起印：两种语言混在一份输出里，选项也要各搬一套；纯 Objective-C 的类报错并指向 `objc interface` |
| 2026-12-27 | 归组规则先等价搬迁，成员列表直接算对 | 归组搬错了不容易看出来，要逐字节对照；成员列表漏的正是没走归组规则的那些，照搬等于把缺口一起搬走，改以「只增不减」验收 |
| 2026-12-27 | 条目目录放 `SwiftInterface` | 它要与整份 interface 的分块互相对照；否了放 `SwiftIndexing`，那一层不该知道打印成几块 |
| 2026-12-27 | 成员标记用 `AnnotationRegion` | 种类里带键已有宏属性的先例，相邻的区域不会并成一个；否了 `DefinitionRegion`，它已用来标嵌套类型，宿主分不开两者 |
| 2026-12-27 | Accepted | 用户批准；实现等 2026-12-29 晚上额度重置之后再开始 |
| 2026-12-29 | In Progress | 用户批准，开始实现。可选工序：用了带验收，没用每步交给 subagent、几步同时做 |
| 2026-12-29 | MSS 的功能分支从本地 `next` 切 | 它带着还没推送的访问级别恢复，两边改同几个打印器文件，叠在上面免得落地时再解一次冲突；落地顺序排在它之后 |
| 2026-12-29 | 基准只把摘要入库，全文写到环境变量指定的目录 | 一个 SwiftUI 的条目、接口与成员有几十 MB；入库的是条数、SHA-256 与「漏印、重复印」的清单，要看差在哪就把两版全文 `diff -r` |
| 2026-12-29 | 不一致从三处改成两处 | 录基准后，协议遵守条目漏列与分类遵守重复印在五个镜像里都不存在；新发现同一类型的几条记录让嵌套类型印好几遍，整份 interface 也有，一并修 |
| 2026-12-29 | 「改前」基准钉在功能分支起点的库版本上录 | RV 原来钉的 MSS 比起点旧，拿它当基准会把无关的改动算进来 |
| 2026-12-29 | Objective-C 的成员类型叫 `ObjCInterfaceMember`，查询不带 session | MSS 的 `SwiftObjCInterop` 已有 `ObjCMember`；成员只解析声明自己，没有父类与协议可共用，session 省不了什么 |
| 2026-12-29 | Objective-C 的成员区域叫 `objcMember(_:)` | 宿主会同时 import 两个库，都叫 `member(_:)` 时 `.member(…)` 有歧义 |
| 2026-12-29 | 成员列表带上协议要求与 `static` 存储，各有标识 | 接口的地址注释印它们，不列就对不上；`members` 命令仍不列协议要求 |
| 2026-12-29 | 成员另给一个带参数标签的名字 `fullName` | 文本报告要写 `init(rootView:)`，重载也要分得开；`name` 不变，RV 的消息用它 |
| 2026-12-29 | 成员的键只保证在一块定义里唯一 | 协议的一个默认实现满足两条要求时，类型的两块遵守列的是同一个符号 |
| 2026-12-29 | 只被扩展的类型也记进关系表 | `interface --type String -n SwiftUI` 要找得到它；`hierarchy` 与 `relationships` 因此也认得这样的名字，原来报找不到 |
| 2026-12-29 | 命令名写在包装层，库里的错误只带名字 | 库的错误措辞一向不提命令行选项 |
| 2026-12-29 | 三个仓库在功能分支上临时互相钉分支或提交 | 新接口还没发版；收尾时换回版本范围与 `next` |
| 2026-12-29 | 取协议的定义时一律先索引它 | 顶层协议也有等索引过才补上的默认实现，只在打印前替嵌套协议索引不够：`members TextRenderer` 一条都没列 |
| 2026-12-29 | initializer 的名字一律写 `init` | 模型里它没有名字，RV 的行原来是空串，按 `init` 过滤什么都找不到；这是原有行里唯一变了的字段 |
| 2026-12-29 | 被换掉、又换算不成本镜像地址的 Objective-C 方法不带实现 | 地址是给调用方拿去用的；RV 原来给一行 `<invalid …>`，五个镜像的基准里没有这种行 |
| 2026-12-29 | 别的镜像的 Swift 类只有分类在这里时，结果归它的 Swift 一面 | 单独的文件只认得它的符号名，那不是能给人看的类名 |
| 2026-12-29 | 登记只被扩展的类型时按「同一声明」去重，并去掉泛型参数 | 带约束的 extension 里声明的类型，符号与描述符写法不同；`extension Array where Element == Int` 的键又绑着参数。按名字登记会多出一个假类型，`interface --type` 印两遍 |
| 2026-12-29 | Swift 类里用 `@objc(…)` 给 accessor 改了名的属性，不带实现 | 编译器不把 accessor 的名字写进属性的 attributes（`GenClass.cpp` 的 `buildPropertyAttributes`），无从对上；那两个方法照样单独在列表里，有地址 |
| 2026-12-29 | 协议索引失败时 `members` 给警告 | 目录取定义时吞掉这个错误、留给打印时报，可 `members` 不打印 |
| 2026-12-29 | `interface --type` 印不出一条声明时给警告 | 类型找到了、但 `--exported-only` 把它全去掉时，输出是空的、退出码 0，用户分不清命令有没有生效；`members` 遇到同样的情形也是给警告 |
| 2026-12-29 | RV 改钉同时带进 0127 | 它在 RV 原来钉的版本之后落地。应用里的接口文本不变；不带选项的成员搜索读的是全部可选内容，那一行开头多了访问级别 |
| 2026-12-29 | 自审三轮收工 | 三轮共报 35 条（15、13、7），没有严重级。修了 32 条，其中代码问题都补了测试；三条不修：A137、带参数标签的目标记为后续项，换算不成地址的方法登记在 MOS。最后几处小修没有再审 |
| 2026-12-29 | 实现完成，待用户看过后收尾 | 三个功能分支都已推送，在本地合进各自的 `next`、没有推送；编号与改 Implemented 留给收尾 |
| 2026-12-29 | 状态改为 Implemented，编号取 0128 | 用户批准收尾。五个写坏的文件用修好的三个库重跑全过，然后只有 MOS 发版（0.10.110），MSS 与 RV 不发；三个仓库的临时钉法都换回来。实现说明、使用指南与术语已随实现写好，不另写 |
