# SwiftSectionKit —— `swift-section` 的全部功能，以库的形式提供

`SwiftSectionKit` 是 `swift-section` 命令行背后的库。每个子命令对应一个请求类型：构造请求、运行它，产物和诊断通过你提供的输出端交回来。命令行本身只是它的一层包装，所以在你自己的代码里运行一个请求，得到的就是对应命令行打印的内容。

English: [SwiftSectionKit.md](SwiftSectionKit.md)

## 引入

```swift
.product(name: "SwiftSectionKit", package: "MachOSwiftSection"),
```

用到其他模块的类型时，把对应的 product 也声明上——`Transformer.SwiftConfiguration` 来自 `SwiftOutputTransformer`，`ABIDiff` 与 `ABISnapshotDocument` 来自 `SwiftDiffing`，`SwiftIndexEvents.Handler` 来自 `SwiftDeclaration`，依此类推。

## 快速上手

```swift
import SwiftSectionKit

final class CollectingOutput: SwiftSectionOutput, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var text = ""

    func write(_ product: SwiftSectionProduct) {
        lock.withLock {
            if case .text(let line) = product {
                text += line + "\n"
            }
        }
    }

    func report(_ diagnostic: SwiftSectionDiagnostic) {}
}

let output = CollectingOutput()
let outcome = try await ABIDiffRequest(
    old: .path("Old.framework/Old"),
    new: .path("New.framework/New"),
    report: .changeList
).run(
    output: output,
    environment: SwiftSectionEnvironment(generator: GeneratorIdentity(name: "MyTool", version: "1.0"))
)
if outcome.hasBreakingChange == true {
    // 让构建失败
}
```

## 请求一览

| 请求 | 对应命令行 | 返回 |
|---|---|---|
| `DumpRequest` | `swift-section dump` | — |
| `InterfaceRequest` | `swift-section interface` | — |
| `ABISnapshotRequest` | `swift-section snapshot` | `ABISnapshotDocument` |
| `ABIDiffRequest` | `swift-section diff` | `ABIDiffOutcome`（diff 本身与 `hasBreakingChange`） |
| `ABIEvolutionRequest` | `swift-section evolution` | `ABIEvolutionOutcome`（evolution 本身与 `hasBreakingChange`） |
| `TypeHierarchyRequest` | `swift-section hierarchy` | — |
| `TypeRelationshipsRequest` | `swift-section relationships` | — |
| `MembersRequest` | `swift-section members` | — |
| `TransformerTokensRequest`、`TransformerTemplatesRequest`、`TransformerConfigurationRequest` | `swift-section transformer tokens / templates / config` | — |
| `ObjCDumpRequest` | `swift-section objc dump` | `ObjCDumpRequest.Outcome`（找到了什么） |
| `ObjCInterfaceRequest` | `swift-section objc interface` | — |
| `ObjCAPISnapshotRequest`、`ObjCAPIDiffRequest`、`ObjCAPIEvolutionRequest` | `swift-section objc snapshot / diff / evolution` | 文档 / outcome |

互斥的选项是一个 enum 而不是几个开关：`ABIDiffRequest.Report` 只能是 change list、summary、JSON、annotated interface 之一，不会同时是两个。命令行上一个 flag 隐含另一个的（`--emit-expanded-field-offsets` 隐含字段偏移），请求里是一个值同时表达两者（`FieldOffsetComments.expanded`）。

`DumpRequest` 与 `InterfaceRequest` 收 `multilineTypeFormatting: MultilineTypeFormatting?`（命令行的 `--multiline-types` 与 `--maximum-line-width`）。给了它，超过行宽的类型——首先是 SwiftUI 视图的 `Body`——在交出产物之前按括号拆成多行：interface 整份做一次，dump 每个声明做一次。`MultilineTypeFormatting` 在 `SwiftDeclarationRendering` 里，构造它要导入这个模块。自己打印声明的宿主用同样的办法，对打印完成的结果调用 `format(_:)`：

```swift
import SwiftDeclarationRendering

let formatting = MultilineTypeFormatting(maximumLineWidth: 100)
let interface = formatting.format(try await printer.printTypeDefinition(definition))
```

格式化只加换行和缩进；文字、semantic type、identifier 以及各种 visibility / definition / annotation region 都和打印时一样，从格式化过的父定义里取出的嵌套定义，等于这个定义单独打印再格式化。

`DumpRequest` 收 `witnessImplementationProviderFactory`：宿主经它在每个函数类 protocol witness 下面加几行，写出它的 witness table 槽位或 resilient 记录通向哪里。工厂收请求的 `MachOSource` 与加载出的 `MachOFile`，在打印第一个声明之前调用一次；它返回的 provider 每个 witness 问一次，所以此前就该读完整个镜像。本库不带工厂，命令行也不设；不设时不读任何槽位，dump 不变。工厂抛错时报一条 warning，dump 照常打印、不带 witness 行；它抛 `CancellationError` 时 dump 随之停下。

`TypeHierarchyRequest` 报告一个类型从哪来：类的父类链（给了 `includesAdoptedProtocols` 时每一层也列出采纳的协议）、协议细化的协议、struct 或 enum 遵守的协议。它索引给定的镜像，之后只索引声明了某一层的那些依赖，靠导出表找到它们；找不到镜像的那一层仍留在报告里、不带镜像，并有一条警告点名。`RelationshipReport` 选输出形式。JSON 是一个对象，有 `formatVersion`、`searchedImagePaths`（索引过的全部镜像）与 `results`；每个结果的 `type` 与 `nodes` 可以解码成 `TypeRelationships` 这个 product 的 `RelatedType` 与 `RelationshipNode`：

```swift
import TypeRelationships

struct RelationshipDocument: Decodable {
    struct Result: Decodable {
        let type: RelatedType
        let nodes: [RelationshipNode]
    }

    let formatVersion: Int
    let searchedImagePaths: [String]
    let results: [Result]
}
```

`TypeRelationshipsRequest` 问的是反方向：一个类的直接子类，或遵守一个协议的类型；给了 `isRecursive` 就是下面的整棵树，协议的树里是细化它的协议，各自带着自己的遵守者。任何镜像都可能给这个答案添一条，所以由 `searchScope` 说明搜哪些：请求自己的镜像，加上 `.images(additional:)` 里的。「没有」只对搜过的镜像成立：不会去看它们的依赖，报告里写明搜过的每个镜像。被查的类型本身可以声明在别处，例如在 AppKit 里查 `NSObject`。遵守子协议不算遵守它细化的协议。追加的镜像读不出来就是错误，在开始索引之前抛出；只读得到一部分的照样搜，至多有一条警告，报告里看不出来。输出形式同样由 `RelationshipReport` 选，JSON 用上面的声明就能解码：

```swift
let request = TypeRelationshipsRequest(
    typeName: "NSView",
    source: .systemDyldSharedCache(image: .name("AppKit")),
    searchScope: .images(additional: [.systemDyldSharedCache(image: .name("SwiftUI"))]),
    isRecursive: true
)
try await request.run(output: output)
```

`.entireDyldSharedCache` 搜 `source` 所在 cache 的全部镜像；`source` 是文件时，搜这个文件加上运行系统 cache 的全部镜像。镜像一次读一个，放掉索引才打开下一个，所以一个镜像留在内存里的是它的类型名与关系。为别的镜像所链接的镜像建的缓存也会留着，直到宿主调用 `SharedCacheRegistry.shared.evictImagesWithoutLiveOwners()`（`@_spi(Internals) import MachOCaches`）。macOS 27.2 的 4,115 个镜像在 M3 Ultra 上要 7 到 9 分钟、600 MB 内存。每一百个镜像报一条进度；取消 task 时抛 `CancellationError`。这个范围里某个镜像读不出来或只读到一部分都不算错误，`source` 是文件而只读到一部分时也一样：警告里点名，文本报告的头一行计数，JSON 里列出。JSON 多一个键 `searchedDyldSharedCache`，含 cache 的 `path` 与 `incompletelyReadImagePaths`；列在那里的不在 `searchedImagePaths` 里。索引事件的处理器在这个范围里只收到出错的事件，不收每个镜像的小结。

`InterfaceRequest.typeName` 只印一个类型，不印整个镜像：它的声明，再是这个镜像给它写的 extension 与遵守，不带 import 与镜像的全局量。`MembersRequest` 列出一个类型的成员背后的函数与地址，按所在的声明分组。两者按名字找类型的规则与 `TypeHierarchyRequest` 相同，只在这一个镜像里找；别的镜像的类型，给出的是这个镜像给它加的东西。镜像在 Swift 里没有声明任何东西的类型，`InterfaceRequest` 抛 `InterfaceRequestError.noSwiftDeclaration(typeName:imagePath:objcDeclarationNames:)`，里面的名字可以交给 `ObjCInterfaceRequest`。没有成员可列时 `MembersRequest` 不算出错：报告里只有类型，另有一条警告说明。它的 JSON 解码成 `MembersReportDocument`；两种语言都认识的类在里面是两个结果，Swift 一面在前。

```swift
let request = MembersRequest(
    typeName: "SwiftUI.NSHostingView",
    source: .systemDyldSharedCache(image: .name("SwiftUI")),
    memberName: "layout",
    report: .json
)
try await request.run(output: output)
```

宿主若一直留着索引好的镜像，就不必一个类型发一次请求：`SwiftInterface` product 的 `SwiftInterfaceEntryCatalog` 与 `SwiftInterfaceDefinition.members(in:)` 用手上的索引就能回答。

二进制用 `MachOSource` 指明：瘦或胖的文件、dyld shared cache 文件里的一个镜像、或运行系统 cache 里的一个镜像。`snapshot`、`diff`、`evolution` 收 `SnapshotSource.path`，它可以指向二进制，也可以指向 snapshot 文档；和命令行一样，按文件第一个非空白字节区分。

## 输出端契约

实现 `SwiftSectionOutput` 必须遵守下面几条，它们都不在协议签名里。

- **会被并发调用。** `diff` 和 `evolution` 并行索引多个输入，每个进行中的输入都通过同一个输出端汇报。内部状态要加锁。
- **三路分开。** `write(_:)` 只收产物；`report(_:)` 收进度、警告、提示和单个声明的错误；`indexEventHandlers(forInputLabeled:)` 返回接收索引降级事件的 handler，默认一个都不返回，这些事件就落到 `os_log`。请求索引多个输入时，label 指明是哪一个（`"old"`、`"new"`、版本标签）。
- **每块产物打印时后面跟一个换行。** 要逐字节复现 `swift-section` 的 stdout，就把每个 `.declarations(_:)`（取 `.string`，或按语义类型着色）、`.text(_:)`、`.annotatedInterface(_:style:)`、`.data(_:)` 后面各补一个 `"\n"` 打印出来。
- **文件目的地不经过输出端。** `destination: .file(path:)` 时由请求自己写文件，写法和命令行的 `-o` 一样，输出端只收诊断。唯一例外：`.summary` 报告的结论行即使在这种情况下也写给输出端，命令行一直如此。`TypeHierarchyRequest`、`TypeRelationshipsRequest` 与 `MembersRequest` 在开始索引之前就抛出写这个文件会抛的错误。
- **`.annotatedInterface` 自带着色规则。** `InterfaceAnnotationStyle.lineKinds(of:)` 把每一行归为 added、removed、modified、header、plain 之一，`swift-section` 就按这个着色。
- **`dump` 和 `objc dump` 会说明每个声明是什么。** 它们交出的每个顶层声明都经 `write(_:declaring:)` 到达，附一个 `DumpedDeclaration`：来自哪个 Swift section 或哪种 Objective-C 声明，以及名字。conformance 和 associated type 以它们所扩展的类型命名，拼法与那个类型自己的名字相同，所以同一个类型的几块可以归到一起；解析不出名字的 Swift 声明，名字为 `nil`。默认实现转给 `write(_:)`，只管打印的输出端什么都不用加。其余的产物——header、每个 Objective-C 声明后面的空行、`interface` 的那一整块——照旧经 `write(_:)` 到达。

## 诊断

`SwiftSectionDiagnostic` 是一个级别加一条消息。消息就是 `swift-section` 打印的那一行原文，所以有些消息里带命令行选项名（`warning: --supplementary-apinotes path does not exist: …`）。宿主可以按级别过滤：显示警告、丢掉进度。

诊断写到哪里由命令行自己决定：它把 `interface` 的进度行和 `dump` 的单个声明错误写到 stdout，其余写到 stderr。宿主自己决定自己的去处。

## 错误

抛出的错误不提命令行选项：`MachOSourceError`（胖二进制没给架构、没有那个切片、cache 里没有那个镜像）、`SnapshotSourceError.binaryRequired(path:)`（把 snapshot 文档交给了 annotated interface）、`AvailabilityPlatformInferenceError`（让 annotated evolution 从输入推断 `@available` 平台，可某个输入的平台在 `@available` 里没有名字，或者输入之间平台不一致）、`ObjCDeclarationLookupError`、`TypeRelationshipsRequestError`（搜过的镜像里没有哪个声明或引用这个名字的类型时是 `typeNotFound(name:searchedImagePaths:)`，`.images(additional:)` 里的某个镜像读不出来时是 `searchImageNotReadable(_:reason:)`）、`InterfaceRequestError`（见上文）。来自下层的错误原样透传——文件不存在、snapshot 文档格式版本不支持、`ABIEvolutionError.labelCountMismatch`。

`UnreadableSwiftMetadataError` 说的是 Swift 5.0 之前的编译器写的文件：`path` 是哪个输入，`reason` 是 `SwiftMetadataUpgradeError`（在模块 `LegacySwiftMetadata` 里），说明为什么读不了。其中 Swift 3.0–4.0 与 4.2 的 x86_64 文件，`dump`、`interface`、`snapshot`、`diff`、`evolution` 都读得了：读的是在内存里转写过的副本，并用一条进度诊断说明，读不出的记录以警告报告；别的旧文件抛这个错误。`MembersRequest`、`TypeHierarchyRequest`、`TypeRelationshipsRequest` 改为给一条警告，只从 Objective-C 一侧回答。自己打开文件的宿主，用 `machOFile.upgradingSwiftMetadata()` 得到同样的副本。

`swift-section` 把第一类错误翻译回它一直打印的文案，并把用法错误报成 validation error（退出码 64）。宿主想用自己的措辞，也照这样做。

## 环境

`SwiftSectionEnvironment` 装的是请求会盖进产物、但不由它自己计算的东西：生成器的名字和版本（interface header、snapshot provenance），以及当前时间（snapshot provenance 的 `createdAt`）。传你自己工具的身份；测试里传固定时间，每次运行就能得到相同的字节。

## 源码兼容性

`SwiftSectionKit` 和包里其他模块一样以源码分发。请求的新字段一律带默认值，已有的调用照常编译。调用方构造的 enum——`ABIDiffRequest.Report`、`RelationshipReport`、`DumpSection`、`ObjCDeclarationKind` 之类——以后的版本可能加 case；可以构造它们，但不要依赖对它们做穷举 `switch`。宿主只接收不构造的 `DumpedDeclaration` 也一样。
