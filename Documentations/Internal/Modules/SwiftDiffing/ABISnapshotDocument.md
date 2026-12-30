# `ABISnapshotDocument`

> 类型参考文档（type reference），属于 [SwiftDiffing 模块](../SwiftDiffing.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftDiffing/ABISnapshotDocument.swift`；配套 `ABISnapshot.swift`、`ABIProvenance.swift`。

## 它是什么

`ABISnapshotDocument` 是落盘的 ABI 基线格式：一份 `ABISnapshot` 外面包一层信封，加上**格式版本**（`formatVersion`）和可选的**来源信息**（`ABIProvenance`：标签、二进制路径、生成工具版本、创建时间）。`swift-section snapshot` 写的就是它，`diff` 与 `evolution` 的任何一个输入都可以是它，比较时不需要原来的二进制。

分两层是有意的：`ABISnapshot` 只装 ABI 数据，它的 `Equatable` 就是「同一个 ABI」；持久化需要的版本号与来源都放在信封上。来源信息只是描述，永远不参与比较：两份来源不同、快照相同的文件比出来是空的。`ABIDiffer.diff(old:new:)` 的文档重载只把两边的来源盖到 `ABIDiff` 上给报告用，`ABIEvolutionBuilder` 拿 `provenance.label` 当没有显式标签时的版本名。

## 用法与生命周期

```swift
let document = ABISnapshotDocument(
    provenance: ABIProvenance(label: "26.0", binaryPath: binaryPath),
    snapshot: builder.snapshot()   // SwiftDiffableInterfaceBuilder, after prepare()
)
let data = try document.encoded()

// Later, without the binary:
let baseline = try ABISnapshotDocument.decode(from: data)
let diff = ABIDiffer().diff(old: baseline, new: document)
```

`init(provenance:snapshot:)` 总是写入当前的 `currentFormatVersion`。`SwiftSectionKit` 的 `ABISnapshotLoading.loadDocument` 是三个命令共用的输入管道：输入是文档就解码（给了标签就覆盖 `provenance.label`），是二进制就索引、冻结并盖上来源信息。

## 格式版本

解码先读 `formatVersion`：没有这个键抛 `ABISnapshotDocumentError.missingFormatVersion`；**不等于** `currentFormatVersion` 抛 `unsupportedFormatVersion(found:supported:)`，提示用当前工具重新生成。只认相等，不做迁移、不向后兼容：旧基线按新规则比，会把规则变化报成 ABI 变化，宁可直接拒绝。当前是 16。

每一版在 `currentFormatVersion` 的文档注释里有一条记录，下面是导读：

| 版本 | 变了什么 | 出处 |
|---|---|---|
| 16 | 快照记下元数据没有记录哪几类信息（`unrecordedFacts`），以及四样比较时要用的事实：哪些字段没有类型（`hasUnrecordedType`）、哪些类型没有列出字段（`hasUnrecordedFields`）、哪些成员只有方法描述符的名字（`isNamedOnlyByMethodDescriptor`）、有名字的协议要求占哪几格（`namedRequirements`） | [LegacySwiftMetadata.md](../LegacySwiftMetadata.md) |
| 15 | 约束 extension 里的类型，它的 extension 变量按自己的约束归容器；`init(rawValue:)` 等的重载、与存储属性同名的私有计算属性被收录；泛型上下文里的类型不再把 `==` 在类型体里多列一次 | [0124-members-of-types-in-constrained-extensions](../../../Evolutions/0124-members-of-types-in-constrained-extensions.md) |
| 14 | 真机 dyld shared cache 的镜像用上 `.symbols` 里的本地符号名：私有类型带上区分标记，非导出协议的 `pwtslot:` 变成具名要求 | MachOKitExtensions 提案 `device-cache-local-symbols` |
| 13 | 属性的 SE-0400 init accessor 进 `\|acc:` 标记 | [0094-init-accessor-recovery](../../../Evolutions/0094-init-accessor-recovery.md) |
| 12 | 字段里的带约束 existential 按它代表的类型记录，不再是指向 shape 的 symbolic reference | [0092-existential-any](../../../Evolutions/0092-existential-any.md) |
| 11 | 优化镜像里只剩 function signature specialization 的类初始化器被收录 | [ThunkOnlyObjCMembers.md](../../ThunkOnlyObjCMembers.md)（提案 0077 的后续） |
| 10 | extension 容器收进本模块类型上、mangling 不带 extension 上下文的成员 | [0082-image-group-evolution](../../../Evolutions/0082-image-group-evolution.md) |
| 9 | `hasLocalSwiftSymbols` 与 `MemberRecord.isExported` | [0081-evolution-unobservable-presence](../../../Evolutions/0081-evolution-unobservable-presence.md) |
| 8 | 只剩 `@objc` thunk 的成员、只剩初始化入口的初始化器被收录 | [0077-thunk-only-objc-members](../../../Evolutions/0077-thunk-only-objc-members.md) |
| 7 | 函数或闭包里声明的类型按编译器给它的名字做键 | [0062-local-type-context-names](../../../Evolutions/0062-local-type-context-names.md) |
| 6 | 被剥镜像的类容器收进只剩 `Tq` 方法描述符的 vtable 成员 | [0054-interface-descriptor-only-vtable-members](../../../Evolutions/0054-interface-descriptor-only-vtable-members.md) |
| 5 | `MemberRecord.hasDefaultImplementation` | [DefaultImplementationAwareCompatibility.md](../../DefaultImplementationAwareCompatibility.md) |
| 4 | 协议容器的 `pwtslot:` 记录；回退键加 `unmangled:` 前缀 | [ProtocolRequirementProjection.md](../../ProtocolRequirementProjection.md) |
| 3 | extension 按 (目标, 协议, `where`, retroactive) 拆容器，`extbucket:` 新键；`assocwitness:` 记录 | [PerConformanceAttribution.md](../../PerConformanceAttribution.md) |
| 2 | enum case 的 payload 键折入 `indirect` | [ABIDiffDesignAndLimitations.md](../../ABIDiffDesignAndLimitations.md) 局限 4 |
| 1 | 第一个带版本的格式 | [ABIEvolutionDesign.md](../../ABIEvolutionDesign.md) Phase 0 |

## 什么时候升格式版本

从上表能看出规则比注释字面说的宽：**任何会让旧基线在新代码下被误报的改动都要升**，不只是键的拼法。

- **键的拼法变了**（2、3、4、13）：`MemberRecord` 的命名空间与组合方式（`field:`、`case:`、`tag:N|`、`|acc:`、`pwtslot:`）、`ABIDiffer.extensionContainerKey` 的 `extbucket:` 格式、`ABIKey` 的回退前缀。键字符串就是事实上的序列化格式。
- **快照的字段变了**（5、9、16）：新增的判定元数据即使不进键，旧文件里没有它，判定就会悄悄退化（9 之前的基线读起来是「有 local 符号、没有导出判定」，被剥版本的非导出成员又会全报删除）。
- **索引收进来的东西变了，键不变**（6、8、10、11、15）：新代码收录了旧代码丢掉的成员，旧基线里没有它们，比较时全部报成 added。
- **同一个声明的身份或文本换了算法**（7、12）：旧基线里它是另一个键或另一段类型文本，会报一删一增或 modified。

16 的键没有变，仍然要升：5.x 文件的旧基线里没有后两样事实，拿去与 10.14.3 及更早的文件比，只有方法描述符的成员会报成新增，协议要求会报成被删。**所以 5.x 文件的旧快照也要重新生成**，不只是旧系统的。

漏升的后果不是报错，而是一次看起来正常、实际满是假变化的 diff。所以改了冻结路径（`ABIDiffer` 的投影、`MemberRecord`），或者改了 `SwiftIndexing` / `SwiftDeclaration` 收录成员的范围，都要回来判断一次要不要升，并在注释的 History 里加一条。

## 编码

`encoded()` 与 `decode(from:)` 都走 `ABIJSON`：键排序、pretty print、ISO-8601 日期。同一份文档编码两次逐字节相同，基线放进 git 能干净地 diff。`ABIJSON` 也是 CLI 各个 `--json` 输出用的同一套方言，不要在调用处另建 `JSONEncoder`。

快照与结果里后加的字段都是可选的，`nil` 时 synthesized `Codable` 不写这个键：没有被剥版本、不是 image 组的输入，输出与加字段之前逐字节相同。

## 契约与陷阱

- `ABISnapshot` 本身没有版本号，直接 `Codable` 存一份快照绕过了版本检查；落盘一律存 `ABISnapshotDocument`。`ABISnapshot.swift` 里「需要一个带版本的头」的 TODO 指的就是这个信封，已经有了。
- 版本号检查只在信封上：`ABIDiff`、`ABIEvolution` 的 JSON（`diff --json`、`evolution --json`）是输出，不是输入，没有版本号。
- 来源信息不参与比较，也不进 `ABIDiff.isEmpty`。CLI 从 dyld shared cache 取出的镜像，`binaryPath` 是 cache 路径加镜像名，推不出单独的 image 名，所以 image 组的 image 名由调用方另给（`ABIImageSnapshot.imageName`）。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `ABISnapshotDocumentTests`（`Tests/SwiftDiffingTests/`） | 往返、`symbolTableFactsRoundTrip`（版本 9 的两条事实）、`byteStableEncoding`、`missingFormatVersion` 与 `unsupportedFormatVersion` 的类型化错误、`diffCarriesProvenance` |
| `ABIUnrecordedFactsPersistenceTests`（同目录） | 没有记录的类别按名字往返、每一类都有名字、格式 15 的基线被拒绝 |
| `ABISnapshotTests.snapshotRoundTrip`（同目录） | 一份有内容的 `ABISnapshot` 的 JSON 往返 |
| `ABIRequestTests`（`Tests/SwiftSectionKitTests/`） | `snapshotRelabelsADocument`（文档输入只改标签、不重新索引）、`diffAgainstOwnSnapshot`（二进制与自己的快照比没有变化） |

## 相关文档

- [SwiftDiffing.md](../SwiftDiffing.md)：所属模块的总结。
- [ABIEvolutionDesign.md](../../ABIEvolutionDesign.md) Phase 0：信封、来源信息与 CLI `snapshot` 的设计。
- [ABIDiffer.md](ABIDiffer.md#身份键与-payload-键)：键的拼法。
- [SwiftSectionKit.md](../SwiftSectionKit.md)：`snapshot` / `diff` / `evolution` 请求。
