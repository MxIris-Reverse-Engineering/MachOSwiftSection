# `ABIDiffer`

> 类型参考文档（type reference），属于 [SwiftDiffing 模块](../SwiftDiffing.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftDiffing/ABIDiffer.swift`；配套 `MemberRecord.swift`、`ABIKey.swift`、`Keying.swift`、`ABIModule.swift`、`ABISnapshot.swift`、`ABIDiff.swift`、`Compatibility.swift`。

## 它是什么

`ABIDiffer` 是一个无状态的 `Sendable` struct，做两件事：

- **冻结**：`snapshot(of: ABIModule) -> ABISnapshot`，把活的声明模型投影成纯值记录。模型知识全在这一步。
- **比较**：`diff(old:new:) -> ABIDiff`，对两份快照做递归的三路集合差分。这一步只是值运算，不需要模型，也不需要 Mach-O。

`diff(old: ABIModule, new: ABIModule)` 就是「两边各冻结一次，再比快照」；`diff(old: ABISnapshotDocument, new: ABISnapshotDocument)` 只是多把两个文件的 `ABIProvenance` 盖到结果上。三个入口共用一套算法，所以 live diff 与基线 diff 在构造上不会给出不同结论。

## 用法与生命周期

```swift
let oldBuilder = SwiftDiffableInterfaceBuilder(in: oldMachOFile)
let newBuilder = SwiftDiffableInterfaceBuilder(in: newMachOFile)
try await oldBuilder.prepare()   // indexes the image and every definition
try await newBuilder.prepare()

let differ = ABIDiffer()
let diff = differ.diff(old: oldBuilder.abiModule(), new: newBuilder.abiModule())

let isBreaking = diff.hasBreakingChange
let report = ABIDiffReporter().report(diff)   // "+" added, "-" removed, "~" modified
```

`ABIModule` 是 indexer 输出的一比一直通（`root…` 只留给调用方做报告分组，比较走 `all…`，否则嵌套类型会数两遍），外加几条只有镜像答得出的事实：符号表的 `hasLocalSwiftSymbols`、`memberExportVerdict` 与 `isNamedOnlyByMethodDescriptor` 闭包，以及元数据没有记录哪几类信息的 `unrecordedFacts`。它们由 `SwiftDiffableInterfaceBuilder.abiModule()` 取来交进来，`ABIDiffer` 自己仍不碰 Mach-O。符号索引不可用时 `hasLocalSwiftSymbols` 按 `true` 处理：不知道镜像被剥过，就不声称看不见。

## 冻结：从模型到记录

容器分六个轴，与 indexer 的分桶一一对应：

- **类型、协议**：每个定义一个 `ContainerSnapshot`，键是 `ABIKey.makeUnwrappingType(for:)` 作用在名字节点上（先剥掉一层 `.type`，否则有的树 remangle 会失败）。
- **四个 extension 桶**：indexer 一个 `ExtensionName` 下挂着多个 `ExtensionDefinition`（不同的 conformance、条件块、合成的嵌套类型块）。冻结时按 **(被扩展的目标, 协议, `where` 子句, 是否 retroactive)** 再分组，每组一个容器，键是 `extensionContainerKey(for:of:)` 拼出的 `extbucket:<kind>|<target>|proto:…|where:…|retro:…`。于是新增一个 conformance 是干净的容器级 added；`where` 子句或 `@retroactive` 变了，容器身份翻转，报成一删一增。这个键函数是 `public` 的，注解接口的 `InterfaceUnionWalker` 用同一个函数匹配 extension，保证数据视图和渲染视图的匹配不分叉。设计见 [PerConformanceAttribution.md](../../PerConformanceAttribution.md)。
- **全局变量、全局函数**：没有容器，直接是成员记录。

每个容器的成员：

- 所有定义共有的八类成员（实例与 static 的变量、函数、下标，allocator，constructor）走 `sharedMemberRecords(of:)`。
- **类型**另加存储属性（或 enum case）与 `deinit`。enum case 的 tag 就是它在 `fields` 里的位置。`@_rawLayout(like:)` 结构体的人造 `_rawLayout` 记录被排除：它不是存储属性，老编译器也不产出它，留着就会把工具链差异报成 ABI 变化。
- **协议**另加 associated type 要求与 `strippedSymbolicRequirements`（符号被剥掉、只剩 witness table 槽位的要求，见 [ProtocolRequirementProjection.md](../../ProtocolRequirementProjection.md)）。协议的每个已解析成员都是要求，所以还带上 `hasDefaultImplementation`：它的每个 PWT 槽偏移都在 `defaultedRequirementPWTOffsets` 里为 `true`，有一个不在为 `false`，有偏移拿不到为 `nil`（`requirementDefaultImplementationFlag(slotOffsets:defaultedOffsets:)`）。
- **extension** 另加 associated type witness，读的是索引时已经冻成文本的 `resolvedAssociatedTypeWitnesses`：原始 associated type 记录的名字要读 Mach-O，这里读不了；冻文本前先展开 opaque type 的原因见 [SwiftDeclarationIndexer](../SwiftIndexing/SwiftDeclarationIndexer.md#遵循indexconformances)。
- **有名字的协议要求占哪一格**另记在 `ContainerSnapshot.namedRequirements`，给与 5.0 之前的文件比较时按槽位去对用，见 [SwiftDiffing](../SwiftDiffing.md#没有记录的信息怎样参与比较)。
- 有符号的成员冻结时问一次 `memberExportVerdict`，传它带的符号名（函数一个，属性和下标是全部 accessor 的），结果记进 `MemberRecord.isExported`。

## 身份键与 payload 键

`MemberRecord` 用两个 `ABIKey` 驱动比较：`identityKey` 决定两侧谁和谁是同一个成员，`payloadKey` 决定配上对的成员有没有改。`ABIKey` 有两种形态：`.mangled`（remangle 成功）与 `.printed`（文本键，带命名空间前缀）。

| 成员 | identity | payload | 后果 |
|---|---|---|---|
| 函数、allocator、constructor | remangle 的声明节点 | 同 identity | 改签名就是另一个符号，报一删一增，永远不会 modified |
| 变量、下标 | remangle 的节点（getter 的） | identity + `\|acc:` 排过序的 accessor 种类 | `let` → `var`、新增 init accessor 报 modified |
| 存储属性 | `field:<名字>` | 字段类型的 remangle | 同名换类型报 modified；字段顺序故意不算（resilient 结构体重排兼容） |
| enum case | `case:<名字>` | `tag:<序号>\|[indirect\|]<payload 类型>` | 重排或中间插入报 modified，末尾追加只有新 case 是 added |
| `deinit` | `deinit` | `deinit` | 只看有无 |
| associated type 要求 | `associatedType:<名字>` | 同 identity | 改名是一删一增 |
| associated type witness | `assocwitness:<名字>` | 加上 `\|<绑定的类型文本>` | 换绑报 modified |
| 被剥的协议要求 | `pwtslot:<偏移>` | 加上种类、instance、async、default 各一位 | 同槽位换标志报 modified；表中间插入让后面所有槽位平移，如实级联成一删一增 |

几个容易踩的点：

- **remangle 失败时退回文本键**，形如 `.printed("unmangled:<节点 kind>:<打印>")`，前缀让它能被认出来（`isRemangleFallback`）。`.mangled` 与 `.printed` 永不相等，所以两个工具链产出结构不同的树、一边能 remangle 一边不能时，同一个声明会变成一删一增。这条局限不修，只做可观测：见下面「诊断」。
- **accessor 种类的 token 与 extension kind 的 token 都是显式 `switch`**（`accessorKindToken(_:)`、`extensionKindToken(_:)`），不用 `String(describing:)`，单射性由代码保证，不依赖编译器的枚举描述格式。
- **`isExported`、`hasDefaultImplementation`、`isNamedOnlyByMethodDescriptor` 与 `hasUnrecordedType` 不进任何键**。它们是判定用的元数据：`hasDefaultImplementation` 给兼容性修正用，其余给「看不见」和「类型没有记录」用。
- **键的拼法就是持久化格式**。改其中任何一处都要升 `ABISnapshotDocument.currentFormatVersion`，见 [ABISnapshotDocument](ABISnapshotDocument.md#什么时候升格式版本)。

## 匹配

`threeWayMatch` 是唯一的匹配器：两侧各按 identity 建字典（`keyedFirstWins`，同键只留第一个），分出只在旧侧的（removed）、只在新侧的（added）、两侧都有的（成对的 common）。容器级对 common 递归比较成员；成员级对 common 比 `payloadKey`（经 `MemberRecord.isChange(from:to:ignoring:)`，略过某一侧没有记录的部分）。匹配之前，`ContainerKeyAlignment` 与 `MemberKeyAlignment` 先把因缺信息而键不同的同一个声明换成同一个键；两侧都记录齐全时它们什么也不做。

- **增删的容器不展开成员**：`ContainerChange` 的 `memberChanges` 为空，整个容器就是这条变化。只有 modified 的容器带成员变化，没有成员变化的 common 容器不出现在结果里。
- **结果确定性排序**：按 `(key.sortKey, status)` 排，`sortKey` 给 `.mangled` 加 `0:`、`.printed` 加 `1:` 前缀，两种键不会交错。同样的输入编码两次逐字节相同。
- `diffMembers(old:new:)` 是公开的测试缝：不用造 `Definition`（它的初始化要 Mach-O）就能测成员级算法，两侧都按「看得见」处理。

## 看不见的一侧

一侧快照的 `hasLocalSwiftSymbols == false`（例如 macOS 13.0–14.8 dyld shared cache 里的 SwiftUI），它就看不到只靠非导出符号才出现的成员。只在另一侧出现、且 `needsLocalSymbolsToBeSeen` 的成员或容器，不报 removed / added，而是进 `ABIDiff.unobservableDeclarations`：看不见的容器只列容器本身，不展开成员，和增删的容器一样。规则在 `UnobservablePresence.swift`，与 evolution 共用，详见 [ABIEvolutionBuilder](ABIEvolutionBuilder.md#看不见的版本)。

看不见的另一个来源是一侧的元数据在 Swift 5.0 之前的布局里，没有写下某类信息。这时 `UnobservableDeclaration.unrecordedFacts` 说明是哪一类，为 `nil` 表示原因是没有 local Swift 符号；两侧各缺什么在 `ABIDiff.oldUnrecordedFacts` 与 `newUnrecordedFacts` 里，报告即使没有看不见的声明也会写出来，因为有些缺口除了「少报一条变化」之外不留痕迹。类型本身看不见时，它的 extension 不再单列。

## 结果与判定

`ABIDiff` 是纯值，`Codable` + `Equatable`，八个桶与快照一一对应。`isEmpty` 只看变化：`diagnostics`、`unobservableDeclarations`、两侧没有记录的信息、两个 provenance 都不算。

兼容性（`Compatibility.swift`）先按状态：added 是 additive，removed 与 modified 是 breaking；modified 的容器只要有一个成员变化是 breaking 就是 breaking。在此之上有一条成员级修正 `MemberRecord.compatibilityOverride(old:new:)`，记在 `MemberChange.compatibilityOverride`：

- 新增的成员 `hasDefaultImplementation == false`（协议新增了没有默认实现的要求）改判 breaking；为 `true` 或 `nil` 仍是 additive。
- 被剥的协议要求，payload 唯一的变化是默认实现从无到有，改判 additive；从有到无保持 breaking。

这个函数 diff 与 evolution 都调用，N == 2 时两边的判定不会不同。语义（为什么看的是 resilient default witness 而不是源码里有没有默认实现）见 [DefaultImplementationAwareCompatibility.md](../../DefaultImplementationAwareCompatibility.md)。

## 诊断

比较前两侧各扫一遍：`ABISnapshot.keyCollisions()` 按同样的先到者胜规则，找出每个键作用域（一个容器的成员、一个全局桶、一个容器轴）里被丢掉的记录；`remangleFallbacks()` 找出所有 `unmangled:` 键，包括嵌在 `extbucket:` 组合键里的。都为空时 `diagnostics` 是 `nil`；否则 `ABIDiffReporter` 在报告末尾加 Warnings，变化为空的 diff 也照样警告，因为被丢掉的记录可能藏着一次删除。extension 按 `where` 子句拆容器之后，现实中的碰撞源已经没有了，诊断是兜底（[ABIDiffDesignAndLimitations.md](../../ABIDiffDesignAndLimitations.md) 局限 3）。

## 契约与陷阱

- 冻结前每个定义都要跑完 `index(in:)`。`SwiftDiffableInterfaceBuilder.prepare()` 会做；自己拼 `ABIModule` 的调用方要自己做，否则成员是空的，比较出一片 removed。
- 签名（`signature`）用 `.default` 打印，只给人看，不参与比较；不要拿它当键，也不要让显示用的改写（搬家模块、module selector）流进 `ABIKey`。
- 两侧符号化状态不同会出假差异：同一个协议要求，一侧是已解析成员、一侧是 `pwtslot:` 记录，报成一删一增。非导出成员那一半已经由「看不见」处理；`pwtslot:` 互换与 `diff --interface` 仍按结构直接比，不读 `ABIDiff`（[ABIDiffDesignAndLimitations.md](../../ABIDiffDesignAndLimitations.md) 局限 6）。
- `@frozen` 读不出来，追加存储属性一律判 additive，`isBackwardCompatible` 的含义因此是「假定所有类型 resilient 时向后兼容」。
- 两侧比较没有 image 组入口：一个版本由几个 image 组成的情况只有 `ABIEvolutionBuilder.evolution(ofImageGroups:versions:)` 处理。

## 测试

| 套件（`Tests/SwiftDiffingTests/`） | 钉住什么 |
|---|---|
| `ABIDifferAlgorithmTests` | 三路匹配的四种结果、改名是一删一增、输出排序、`exportVerdictIsNotCompared`（导出判定不进键） |
| `ABIDifferProjectionTests` | 各成员的键：`gainingSetterIsModified`、`gainingInitAccessorIsModified`、`enumCaseReorderIsModified` / `enumCaseAppendIsAdded` / `enumCaseIndirectToggleIsModified`、`keyDeterminism` |
| `ABIDifferClassificationTests` | associated type 的键、不同 kind 同名不碰撞、两种 token 的单射性 |
| `ABISnapshotTests`、`ABIDiffCodableTests` | 容器级增删改、没变的容器不出现、快照与 diff 的 JSON 往返 |
| `ABIExtensionAttributionTests` | `extbucket:` 键的组成、按 conformance 与 `where` 拆容器、`where` / retroactive 变化翻转身份、witness 换绑 |
| `ABIProtocolRequirementTests`、`ABIRemangleFallbackTests` | `pwtslot:` 的键与级联；回退键自带前缀、快照扫描、诊断随 diff 与报告带出 |
| `ABICompatibilityTests`、`CompatibilityTests` | 默认实现修正的三条规则、容器与整个 diff 的判定、evolution 用同一规则 |
| `ABIDiagnosticsTests` | 碰撞扫描、diff 上的逐侧诊断、空 diff 也出警告 |
| `ABIDifferUnobservablePresenceTests` | 看不见的成员与 extension 单列、不算 breaking；`pairwiseConsistencyWithAStrippedSide` |
| `ABIUnrecordedFactsDiffTests` | 每一类没有记录的信息各藏什么、不藏什么，配键的唯一性与子集判断，槽位，报告的措辞，两侧齐全时 JSON 不多字段 |
| `ABIDiffReporterTests` | `+` / `-` / `~` 报告格式 |

## 相关文档

- [SwiftDiffing.md](../SwiftDiffing.md)：所属模块的总结。
- [ABIDiffDesignAndLimitations.md](../../ABIDiffDesignAndLimitations.md)：设计取舍与六条局限。
- [PerConformanceAttribution.md](../../PerConformanceAttribution.md)、[ProtocolRequirementProjection.md](../../ProtocolRequirementProjection.md)、[DefaultImplementationAwareCompatibility.md](../../DefaultImplementationAwareCompatibility.md)。
- [SwiftInterface.md](../SwiftInterface.md)：`SwiftDiffableInterfaceBuilder` 与复用本类型键的注解接口。
