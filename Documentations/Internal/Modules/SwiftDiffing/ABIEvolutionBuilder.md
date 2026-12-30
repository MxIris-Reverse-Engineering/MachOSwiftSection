# `ABIEvolutionBuilder`

> 类型参考文档（type reference），属于 [SwiftDiffing 模块](../SwiftDiffing.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftDiffing/ABIEvolutionBuilder.swift`；结果模型在 `ABIEvolution.swift`，配套 `UnobservablePresence.swift`、`ImageGroups.swift`、`Compatibility.swift`、`ABIEvolutionReporter.swift`。

## 它是什么

`ABIEvolutionBuilder` 把一个模块按顺序排好的 N ≥ 2 个版本（最旧的在前）变成 `ABIEvolution`：每个声明一条 lineage，记它在每个版本在不在、在哪几步增删改。它不是把 N−1 次两两 diff 拼起来，而是直接建「键 × 版本」矩阵，所以「2 版删掉、4 版又加回来」这种跨版本的故事是矩阵的自然产物，不需要拼接时特殊处理。每一步的比较用的仍是两侧比较的语义：按 `identityKey` 匹配、比 `payloadKey`、同键先到者胜、同一个兼容性修正函数。

**N == 2 时，`versionIndex == 1` 的事件与 `ABIDiffer.diff(old:new:)` 的变化一一对应**，包括看不见的那部分。两条路径不能给出不同结论，测试钉住这一点。

## 用法与生命周期

```swift
let builder = ABIEvolutionBuilder()

// Persisted baselines, oldest first. Labels: explicit, else provenance, else "v<n>".
let evolution = try builder.evolution(of: documents, labels: ["15.0", "26.0", "27.0"])

// Each version made up of a group of images, the primary image first.
let groupedEvolution = try builder.evolution(
    ofImageGroups: [
        [ABIImageSnapshot(imageName: "SwiftUI", snapshot: swiftUI14)],
        [
            ABIImageSnapshot(imageName: "SwiftUI", snapshot: swiftUI15),
            ABIImageSnapshot(imageName: "SwiftUICore", snapshot: swiftUICore15),
        ],
    ],
    versions: [ABIVersionDescriptor(label: "14.0"), ABIVersionDescriptor(label: "15.0")]
)

let report = ABIEvolutionReporter().report(evolution)
```

三个入口：`evolution(of: [ABISnapshotDocument], labels:)`、`evolution(of: [ABISnapshot], versions:)`、`evolution(ofImageGroups:versions:)`。版本少于两个、标签数与版本数不等都抛 `ABIEvolutionError`。builder 无状态、同步；各版本的索引与冻结在调用方并行（`ABIEvolutionRequest`、`AnySwiftEvolutionInterfaceBuilder`），交进来的已经是快照。命令行的 `evolution` 目前只走一个版本一个 image 的入口，image 组只有 `AnySwiftEvolutionInterfaceBuilder(…, imageGroups:labels:…)` 用。

## 结果模型

`ABIEvolution` 是纯值（`Codable` + `Equatable`、确定性排序），八个桶与 `ABIDiff` 一一对应：

- `versions: [ABIVersionDescriptor]`：轴。每个 `presence` 数组与 `versionIndex` 都指向它。
- `ContainerLineage`：容器的 `presence`、容器级事件（只有 added / removed；「在第 i 版被修改」等价于「第 i 版有成员事件」，不重复存）、成员 lineage。名字和 kind 取最后一次出现的版本。
- `MemberLineage`：成员的 `presence` 与事件。成员的「在」意味着「容器在，并且成员在」，容器消失时成员的位一起变 0。
- `LineageEvent`：`versionIndex` 永远 ≥ 1，第 i 个事件描述 `versions[i-1] → versions[i]` 这一步；第一版在不在不是事件，是 `presence[0]`。
- 四个可选的诊断与事实字段：`keyCollisionsByVersion`、`remangleFallbacksByVersion`、`versionIndicesWithoutLocalSwiftSymbols`、`unrecordedFactsByVersion`，为空时是 `nil`。`unrecordedFactsPhrases` 把最后一个按「缺的东西相同」归并成报告与接口图例用的句子。

**只物化有话可说的 lineage**：有事件的、有版本看不见它且那段有话可说的、或者在 image 之间搬过家的。从头到尾在场、从未变化的声明不出现，和 `ABIDiff`「只列变化」一致。注解接口依赖这一点：按键查不到，就判为「全程在场、从未变化」（[SwiftInterface.md](../SwiftInterface.md)）。

## 矩阵

对每个容器轴（类型、协议、四个 extension 桶）：

1. 每个版本的容器按 `key` 建字典（`keyedFirstWins`，碰撞语义与 diff 相同）；取所有版本键的并集，按 `sortKey` 排序。
2. 每个键得到逐版本的观测，交给 `PresenceResolution` 推出 `presence`、状态与容器事件。
3. 成员矩阵只在**相邻两版容器都观测在场**时比较：容器出现或消失那一步，容器自己的事件就是变化，不再枚举成员。这和 `ABIDiff` 里增删的容器不带 `memberChanges` 是同一条规则，N == 2 一致性靠它保住。

全局变量与全局函数没有容器，按「容器每版都在」走同一个成员矩阵。

## 看不见的版本

看不见有两个来源：镜像没有 local Swift 符号，和元数据在 Swift 5.0 之前的布局里、没有记录某类信息。前者先说：没有 local Swift 符号的版本（macOS 13.0–14.8 dyld shared cache 里的 SwiftUI）看不到只靠非导出符号才出现的成员。不区分的话，一个一直存在的内部方法会被报成「在 13.0 删掉、15.0 加回」。规则在 `UnobservablePresence.swift`，两侧比较也用同一套（提案 [0081-evolution-unobservable-presence](../../../Evolutions/0081-evolution-unobservable-presence.md)）。

**谁会看不见**：`MemberRecord.needsLocalSymbolsToBeSeen` 是「只靠符号出现（函数、属性、下标、初始化器、`deinit`、全局）且没有判定说它导出」；`ContainerSnapshot.needsLocalSymbolsToBeSeen` 是「不是 conformance 的 extension，成员非空且全是上面这种」。类型、协议、conformance、存储属性、enum case、associated type 与 witness、`pwtslot:` 记录靠元数据出现，被剥的镜像也看得见，它们的缺席永远是观测。

**一次缺席算不算观测**（`PresenceObservation.observations`）：在没有 local Swift 符号的版本里缺席时，取它前后最近一次出现的记录，**任一侧**需要 local 符号才看得见，这次缺席就记 `hidden`。一侧的 `hidden` 不会说假话，错判成 `absent` 才会。

**推断**（`PresenceResolution`）：一段连续的 `hidden`，两侧都有观测时取两侧的共同状态——都在记 `inferredPresent`，都不在记 `unobservable`、什么都不断言；两侧不同就记一个跨段事件，`versionIndex` 是段后第一个观测到新状态的版本，`earliestVersionIndex` 是段首，报告写成 `removed between 12.7 and 15.0`。挨着轴端的段只有一侧，保持 `unobservable`。`presence` 的含义因此是「观测到或推断为在」，细分状态在 `presenceStates` 里，全部观测到时为 `nil`。

**收录**：成员只在**它自己**看不见、而容器在那个版本观测在场，并且那段有话可说（推断存在，或让边界不确定）时，才因看不见而单独收录；只因容器看不见而看不见的成员归容器交代，两侧都不在的段不收录。没有事件的 lineage 没有签名可带，另带 `latestSignature`。推断存在的依据（真实轴上中间真缺席的比例在 0.6% 以内）与这两条收录规则的来历见 [ABIEvolutionDesign.md](../../ABIEvolutionDesign.md) 第六批。

**没有记录的信息**（提案 [draft-legacy-swift-metadata](../../../Evolutions/draft-legacy-swift-metadata.md)）走同一套推断，只是「能不能看见」问的是 `ContainerVisibility` 与 `MemberVisibility`，匹配之前多一步配键，见 [SwiftDiffing](../SwiftDiffing.md#没有记录的信息怎样参与比较)。evolution 特有的两点：

- **配键用原始的键去找**，与版本次序无关：缺信息的版本从记录得更全的版本里取键，先由近到远找后面的版本，再由近到远找前面的；那个版本自己也缺时再往下找一个。
- **类型变化可以跨版本**：成员每一版都在，中间几版没有记录它的类型，相邻两版比不出变化，由 `typeChangeEvents` 拿缺口两侧记录了类型的版本去比，不同就记一个带 `earliestVersionIndex` 的 `modified`。

## image 组

Apple 拆框架时声明在 image 之间搬家，mangled name 不变（macOS 15 起 SwiftUI 的大批类型挪进 SwiftUICore，带 `@_originallyDefinedIn(module: "SwiftUI")`）。一个版本只读一个 image，搬走的报 removed、搬来的报 added。`evolution(ofImageGroups:versions:)` 先把每个版本的一组 `ABIImageSnapshot` 合成一份快照（`MergedImageGroup`），再走同一个矩阵（提案 [0082-image-group-evolution](../../../Evolutions/0082-image-group-evolution.md)）：

- **合并**：类型、协议、全局按组顺序直接拼接，两个 image 都有的同键记录是真重复，先到者胜，走 key collision，被丢的那份带上来源 image（`ABIKeyCollision.droppedImageNames`）；四个 extension 桶里同键的容器合成一个，成员按组顺序拼接。
- **并回类型**：组里有 image 定义了的类型，它的普通 extension 容器（没有协议、没有 `where`、不是 retroactive，三种 kind 都试）并进类型容器。单 image 里这些成员本来就算类型自己的，跨 image 才分出去；不并回，类型搬家那一版就报成「类型里删掉、extension 里新增」。并回用的是 `ABIDiffer.extensionContainerKey(kindToken:targetSortKey:protocolSortKey:whereSortKey:isRetroactive:)` 这同一个拼键函数，注解接口的 `foldedExtensionDefinitions(of:)` 判据与它逐条一致，两边不一致注解就查不到。
- **看不见**：组里任一 image 没有 local Swift 符号，整个版本按没有处理，宁可多标看不见，不误报删除；任一 image 没有记录的信息，整个版本也算没有记录。
- **搬家**（`ImageMove.moves`）：两次观测在场、中间只隔着看不见的版本，两侧的 image **集合**不同就记一条，所以调用方换个顺序列同一组 image 不算搬家。中间有一次观测到的缺席就不比，那是删掉再加回来。成员的搬家与所属容器的搬家相同时不再记，整个类型搬走时不给每个成员各记一遍。
- **搬家只报告、不判定**：旧 image 有没有 re-export 新 image，快照里没有这个事实，所以搬家不影响 `transitionCompatibilities`，报告的逐步摘要只计数。

## 兼容性与报告

`ABIEvolution.transitionCompatibilities` 有 N−1 项，第 i 项对应 `versions[i] → versions[i+1]`：这一步有任何 lineage 的事件是 breaking，这一步就是 breaking。事件的判定与 `MemberChange` 相同（状态规则加 `compatibilityOverride`），跨段事件计入它的 `versionIndex` 那一步。`firstBreakingVersionIndex` 给出第一次破坏落在哪个版本。

`ABIEvolutionReporter` 是纯 `ABIEvolution -> String`：表头写轴（image 组时多一段 `Image group:` 与每个 image 的在场位图），逐步摘要写判定与计数，然后每个桶一节，每条 lineage 前面是位图——`●` 在、`○` 不在、`◍` 看不见但推断存在、`◌` 看不见。`summary(_:)` 只出表头与逐步摘要。

## 契约与陷阱

- 修改矩阵时守住 N == 2 一致性：任何「成员事件在什么条件下产生」的改动，`ABIDiffer` 那边要同步，否则 `pairwiseConsistency` 会红。
- 新加的结果字段要做成可选、为空时为 `nil`：synthesized `Codable` 对 `nil` 不编码，轴上没有被剥版本、不是 image 组时 `evolution --json` 才能逐字节不变（`symbolRichAxisEncodingIsUnchanged`、`oneImagePerVersionKeepsItsJSON`）。
- 「有没有 local Swift 符号」是整个镜像一个布尔值：只剥了一部分 local 符号的镜像被当成完整的，它的缺席照常算观测。
- 身份变了的声明仍是一删一增：协议要求在被剥的版本里变成 `pwtslot:` 记录、私有类型丢了 discriminator，都不是「看不见」能救的。
- 搬家只在组内看得见：搬到组外 image 的仍是 removed。

## 测试

| 套件（`Tests/SwiftDiffingTests/`） | 钉住什么 |
|---|---|
| `ABIEvolutionBuilderTests` | 成员中途出现、payload 变化、enum tag 重排、容器删了又加回时跨缺口不出成员事件、`pairwiseConsistency`（N == 2 与 diff 一致）、标签优先级、两种 `ABIEvolutionError`、逐步判定、`Codable` 往返 |
| `ABIEvolutionReporterTests` | 时间线报告的确定性、`summary` 只含表头与逐步摘要 |
| `ABIUnobservablePresenceTests` | 推断存在、跨段的增删改放在两次观测之间、导出成员与元数据成员的缺席是观测、挨着轴端不断言、两侧都不在不收录、看不见的 extension、容器看不见时成员不单独收录、conformance 看得见、跨段事件计入哪一步、`symbolRichAxisEncodingIsUnchanged` |
| `ABIDifferUnobservablePresenceTests`、`UnobservablePresenceReportTests` | `pairwiseConsistencyWithAStrippedSide`（diff 的看不见清单 = 两版 evolution 里带 `unobservable` 的 lineage）；两种报告的措辞 |
| `ABIUnrecordedFactsEvolutionTests`、`ABIUnrecordedFactsPersistenceTests` | 缺信息的版本在轴的中间、两端、任意次序时的配键与推断，类型变化放在哪两版之间，报告的句子；快照按名字存类别、旧格式被拒绝 |
| `ABIImageGroupEvolutionTests` | 类型搬家不算删除、成员随类型搬不另记、普通 extension 并回类型、成员单独搬家、两个 image 的 extension 合并、换顺序不算搬家、重复记录带 image 名、跨看不见版本的搬家、任一 image 被剥整版看不见、`oneImagePerVersionKeepsItsJSON` |
| `ABIImageGroupEvolutionReportTests` | 表头的 image 组、搬家行、摘要计数不影响判定 |

在 fixture 上走完整条链的是 `SwiftInterfaceTests` 的 `UnobservablePresenceTests`（`snapshotsRecordLocalSwiftSymbols`、`snapshotsRecordExportVerdicts`）与 `ImageGroupEvolutionTests`。

## 相关文档

- [SwiftDiffing.md](../SwiftDiffing.md)：所属模块的总结。
- [ABIEvolutionDesign.md](../../ABIEvolutionDesign.md)：模型、算法与各批增量的决策记录。
- [ABIDiffer.md](ABIDiffer.md)：键与两侧比较。
- [SwiftInterface.md](../SwiftInterface.md)：`evolution --interface` 的注解渲染（只画，事实全部来自 `ABIEvolution`）。
- 术语 image group（image 组）、move（搬家）、unobservable（看不见）见 [Glossary.md](../../../Glossary.md)。
