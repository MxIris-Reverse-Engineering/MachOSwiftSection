# ABI Evolution —— 多版本二进制 ABI 演化追踪（设计与实现）

> 面向维护者的设计说明。记录 `SwiftDiffing` 模块中 evolution（N ≥ 2 个版本的
> ABI 生命线追踪）能力的动机、模型、算法与 CLI 接线，以及作为其地基一并落地的
> snapshot 持久化设施（版本头 + provenance + `snapshot` 子命令 + JSON 输出）。
>
> 配套文档：双侧 diff 引擎见 [`ABIDiffDesignAndLimitations.md`](ABIDiffDesignAndLimitations.md)。
> evolution 完整继承那份文档记录的全部局限（`@frozen` 不可恢复、`ABIKey`
> 跨侧不对称、`keyed` 碰撞丢弃、extension bucket 粒度等），本文不重复展开。

## 动机

`ABIDiffer` 只能回答"两个版本之间变了什么"。对同一模块的一串版本
（例如 iOS 17 / 18 / 26 三份 dyld shared cache 里的同一框架），更有价值的问题是
**每个声明的生命线（lineage）**：它在哪个版本出现、在哪个版本被改、在哪个版本
消失、有没有消失后又回归。这正好落在 diff 引擎两个既有性质的延长线上：

1. **diff 是 Mach-O-free 的纯值计算** —— N 个二进制只需各索引一次、冻结成 N 个
   `ABISnapshot`，之后的演化分析完全在值数据层进行，天然支持"历史版本给存档
   JSON、新版本给二进制"的混合输入；
2. **`ABIKey` 身份体系直接推广** —— 一条 lineage 就是一个 `identityKey` 在有序
   快照序列中的 出现 / 缺席 / payload 变化 序列。

## 落点

放在 `SwiftDiffing` 模块内（不新建模块）：lineage 聚合需要复用
`MemberRecord` / `ABIKey` / keyed 索引的内部细节，独立模块会被迫公开这些内部
API。CLI 命令名为 `evolution`。

---

## Phase 0 —— snapshot 持久化地基

evolution 的使用方式依赖 baseline 存档（N 次索引是瓶颈，演化计算是毫秒级），
所以先补齐三件挂账（同时清掉三条 TODO(P2)）：

### 0-1. `ABISnapshotDocument` —— 带版本头的持久化信封

`ABISnapshot` 保持纯 ABI 数据不动（`Equatable` 语义仍是"同 ABI"）。新增：

```swift
public struct ABIProvenance: Sendable, Codable, Equatable {
    public var label: String?             // 用户可读的版本标签（"17.0"）
    public var binaryPath: String?        // 来源二进制路径（cache 场景含 image 名）
    public var generatorVersion: String?  // 生成工具版本（BundledVersion）
    public var createdAt: Date?
}

public struct ABISnapshotDocument: Sendable, Codable, Equatable {
    public static let currentFormatVersion = 1
    public let formatVersion: Int
    public var provenance: ABIProvenance?
    public var snapshot: ABISnapshot
}
```

- **版本头语义**：`MemberRecord` 的键字符串（`"field:"`、`"tag:N|"`、`"|acc:"`、
  `"extbucket:"` 等）是事实上的持久化格式。**任何 key scheme 变更都必须 bump
  `currentFormatVersion`**，让旧 baseline 显式失效而不是被静默误读。
- 自定义 `init(from:)`：先读 `formatVersion`（缺失 → `missingFormatVersion`，
  不等于当前值 → `unsupportedFormatVersion(found:supported:)`），再解其余字段，
  错误信息可直接面向 CLI 用户。
- 编解码统一走 `ABIJSON`（`.iso8601` 日期 + `.sortedKeys` + `.prettyPrinted`），
  同一快照编码两次字节一致，baseline 可以进 git。

### 0-2. `ABIDiff` provenance 头

`ABIDiff` 增加 `oldProvenance` / `newProvenance: ABIProvenance?`（默认 nil，
既有调用点不受影响）；`ABIDiffer.diff(old:new:)` 增加对应默认参数，并新增
`diff(old: ABISnapshotDocument, new: ABISnapshotDocument)` 便捷入口。

### 0-3. CLI

- 新增 `swift-section snapshot <binary> [--label 17.0] [-o baseline.json]`：
  索引一个二进制并写出 `ABISnapshotDocument` JSON（缺省 stdout）。
- `swift-section diff` 接受快照文件作为任一侧输入（嗅探：首个非空白字节为
  `{` → 按 document 解码，否则按 Mach-O 加载）。`--interface` 需要 live
  builder，故两侧必须都是二进制（validate 报错）。
- `swift-section diff --json`：输出 `ABIDiff` 的 JSON（含 provenance），供 CI
  与后续工具消费。与 `--interface` / `--summary-only` 互斥。

## Phase 1 —— evolution 模型与算法

### 模型（全部 `Sendable + Codable + Equatable` 纯值）

```swift
public struct ABIEvolution {
    public let versions: [ABIVersionDescriptor]     // 有序版本轴，count == N ≥ 2
    public let types: [ContainerLineage]
    public let protocols: [ContainerLineage]
    public let typeExtensions: [ContainerLineage]
    public let protocolExtensions: [ContainerLineage]
    public let typeAliasExtensions: [ContainerLineage]
    public let conformanceExtensions: [ContainerLineage]
    public let globalVariables: [MemberLineage]
    public let globalFunctions: [MemberLineage]
}

public struct ABIVersionDescriptor { label: String; provenance: ABIProvenance? }

public struct LineageEvent {
    public let versionIndex: Int        // 事件落在 versions[versionIndex]，∈ 1...N-1
    public let status: ChangeStatus     // added / removed / modified（复用 diff 的词汇）
    public let oldSignature: String?
    public let newSignature: String?
}

public struct MemberLineage {
    public let key: ABIKey
    public let kind: MemberKind
    public let presence: [Bool]         // N 项，逐版本"是否存在"
    public let events: [LineageEvent]   // 非空（空事件的 lineage 不收录）
}

public struct ContainerLineage {
    public let key: ABIKey
    public let name: String
    public let containerKind: ContainerKind
    public let presence: [Bool]
    public let events: [LineageEvent]           // 仅容器级 added / removed
    public let memberLineages: [MemberLineage]
}
```

语义约定（与双侧 diff 保持一致，全部有测试锁定）：

- **事件 = 相邻转换**。`versionIndex == i` 的事件描述 `versions[i-1] → versions[i]`
  这一步。`presence` 是逐版本的权威存在位图（含"移除后回归"），事件是变化清单。
- **收录规则与 diff 相同**：member lineage 仅在 `events` 非空时收录；container
  lineage 在自身有事件或有成员 lineage 时收录。全程无变化的 API 不出现在结果里
  （全量矩阵视图属于后续可选项）。
- **容器缺席的转换不枚举成员**：与 `ABIDiff` "added/removed 容器的
  `memberChanges` 为空（整个容器就是变更）" 一致，成员级事件只在**相邻两个版本
  容器都存在**时计算。容器在 v2 消失、v3 回归时：容器有 removed@2 + added@3
  两条事件，其成员即使跨缺口发生了 retype 也不单独报事件（双侧 diff 同样看不见，
  一致性优先）。成员的 `presence` 定义为"容器存在 ∧ 成员存在"。
- **签名变更 = 断链**。function 换签名 = 换 symbol = 一条 lineage 终结 +
  一条开始（继承自 identity 设计）。同容器内的 rename 关联启发式属于后续项。
- **modified 容器不设容器级事件**：由成员事件派生（reporter 侧汇总），避免模型
  内冗余两份。

### 算法（`ABIEvolutionBuilder`）

不做 N−1 次 pairwise diff 再 join，而是直接建 **key → 逐版本记录** 矩阵：

```
每个容器轴（types / protocols / 4 个 extension bucket）：
  1. 每个版本的 [ContainerSnapshot] 按 key 建索引（keyedFirstWins，
     碰撞语义与 diff 完全一致）
  2. 对 key 全集（按 sortKey 排序）：
     presence[i] = 该版本存在该容器
     容器事件：presence 的相邻翻转（absent→present = added，反之 removed）
     成员矩阵：对相邻两版本容器都存在的转换，按 identityKey 比对
       （缺→有 = added；有→缺 = removed；都在且 payloadKey 不同 = modified，
        签名取自对应侧的 MemberRecord.signature）
  3. name/kind 取最后一次出现的版本（最新命名）
globals：同成员矩阵，视作容器恒存在。
```

- 入口：`evolution(of documents: [ABISnapshotDocument], labels: [String]? = nil)`。
  标签解析优先级：显式 `labels` > `provenance.label` > `"v\(index+1)"`。
  `labels` 数量不匹配或 document 数 < 2 抛 `ABIEvolutionError`。
- `keyedFirstWins` 从 `ABIDiffer` 的私有 `keyed` 提为模块内共享函数（首个保留、
  其余丢弃的已知局限原样继承，文档注释随迁）。
- **一致性保证**：N == 2 时，evolution 的事件集与 `ABIDiffer.diff` 的变更集
  一一对应（测试锁定），两条路径不可能给出不同结论。

### 兼容性推广（`Compatibility.swift` 扩展）

- `ABIEvolution.transitionCompatibilities: [Compatibility]`（N−1 项）：某一步
  存在 removed / modified 事件 → `.breaking`，否则 `.additive`。
- `hasBreakingChange` / `firstBreakingTransitionIndex` 供 CLI `--fail-on-breaking`
  与报告使用。`@frozen` 附加说明与双侧 diff 相同。

### 报告（`ABIEvolutionReporter`）

纯 `ABIEvolution -> String`。版式：

```
ABI evolution across 3 versions: 17.0 → 18.0 → 26.0

Transitions:
  17.0 → 18.0: 2 added · 1 removed · 1 modified · ABI-breaking
  18.0 → 26.0: no changes

Types:
  [●●○] SwiftUI.Foo
      - removed in 26.0
      [●○○] func bar() -> ()
          - removed in 18.0
      [●●○] x: Swift.Int
          ~ modified in 18.0: x: Swift.Int → x: Swift.String
```

`●`/`○` 为逐版本存在位图；成员行缩进在所属容器下。

## Phase 2 —— CLI `evolution` 命令

```
swift-section evolution <path>... \
    [--labels 17.0,18.0,26.0] [--architecture arm64e] \
    [--dyld-shared-cache --cache-image-name SwiftUICore | --cache-image-path …] \
    [--json] [--summary-only] [--fail-on-breaking] [--output-path report.txt]
```

- `<path>...` ≥ 2 个，按时间序排列；每个可以是 Mach-O / fat 二进制、dyld shared
  cache（`--dyld-shared-cache` 时统一从每份 cache 提取同一 image —— 跨 OS 版本
  追踪系统框架正是首要用例），或 Phase 0 的快照 JSON（嗅探规则同 diff）。
- `--labels` 逗号分隔，数量须等于路径数；缺省时二进制取路径 basename、快照取
  provenance label。
- 输出：文本 timeline 报告（默认）/ `--json`（`ABIEvolution` JSON）/
  `--summary-only`（仅 Transitions 段 + 结论行）。
- `--fail-on-breaking`：任一转换 breaking 时以非零码退出。
- 加载 + 索引 + 冻结的逐输入流程与 diff 共享 `ABISnapshotInputLoader`
  （swift-section Utilities），避免两个命令漂移。提案 `swift-section-kit` 之后它是
  `SwiftSectionKit` 的 `ABISnapshotLoading`，`evolution` 本身是 `ABIEvolutionRequest`。

## 测试计划（`Tests/SwiftDiffingTests/`）

沿用现有 ABIDifferTests 的手工构造 `MemberRecord` / `ContainerSnapshot` 风格
（纯值、无 Mach-O）：

1. **document 编解码**：round-trip、缺版本头报 `missingFormatVersion`、版本不符
   报 `unsupportedFormatVersion`、编码字节稳定（sortedKeys）。
2. **lineage 基本形**：introduced / removed / modified / 移除后回归
   （presence 位图 + 事件序列逐项断言）。
3. **N == 2 与 ABIDiff 一致**：同输入下事件集与 `diff(old:new:)` 变更集一致。
4. **容器缺口语义**：容器消失期间成员不产生事件；回归时只报容器 added。
5. **enum case tag 演化**：中插 case 在插入版本报 modified（tag 折入 payload）。
6. **收录规则**：全程无变化的容器/成员不出现在结果中；`isEmpty` 正确。
7. **标签解析**：显式 labels > provenance > 序号；数量不匹配抛错。
8. **兼容性推广**：逐转换 additive/breaking 与 `firstBreakingTransitionIndex`。
9. **reporter**：小型 evolution 的整段文本断言（确定性输出）。

另有**维护者手检集成套件**，在 `Tests/IntegrationTests/InspectionDumps/`（遵循 IntegrationTests 约定：只打印/写文件、无断言、agent 不运行；Swift 与 ObjC 的报告和联合接口共用这一套，见提案 [0110-unify-evolution-integration-suites](../Evolutions/0110-unify-evolution-integration-suites.md)；与单版本接口、两版本 diff 的手检套件同在一个目录、共用版本轴，见提案 [0111-unify-diff-and-interface-integration-suites](../Evolutions/0111-unify-diff-and-interface-integration-suites.md)）：每种版本来源一个套件，挂在 `Evolution` 下（`Caches`、`ArchivedCaches`、`ArchivedSystems`、`SimulatorFiles`），读哪些镜像由套件指向的具名配置决定（`CacheImagesConfiguration.swiftUIGroup`、`.appKit` 等，要看别的框架就加一份配置），各按读的元数据筛版本。报告的 `swiftReportFile` / `swiftReportString` 跑完整 pipeline——逐版本索引 → 冻结 → **经持久化 JSON 往返**（codec + 版本头在真实数据上过一遍）→ lineage 矩阵 → timeline 报告（`-Evolution.txt` / `-Evolution.json` 落盘）。`Evolution.Caches` 默认对三份 macOS dyld cache（15.5 → 26.5.2 → 27.0）提取 SwiftUI 与 SwiftUICore；`Evolution.SimulatorFiles`（iOS 18.5 → 26.5 模拟器运行时）覆盖 N == 2 情形并打印与双侧 diff 的 verdict 交叉核对行；`Evolution.ArchivedSystems` 从 10.14 起，把 macOS 11 之前解包出来的框架文件与之后的归档 cache 接成一条轴，默认读 Mac Catalyst 的 UIKitCore（`CacheImagesConfiguration.catalystUIKitCore`）。

## 后续项（不在首轮范围）

- rename / re-sign 启发式关联（同容器内 add+remove 配对提示）。
- 全量矩阵视图（含未变化 API 的 API × 版本表）。
- per-conformance 归属等 diff 侧挂账 —— evolution 会自动受益，无需
  evolution 侧改动。
- ~~注释接口的时间线版（每行标注 introduced-in）~~ —— 已由第五批落地
  （`SwiftEvolutionInterfaceBuilder` 的并集注解接口，见下）。

## 首轮落地后的增量（第八批）—— 旧布局没有记录的信息

提案：[draft-legacy-swift-metadata](../Evolutions/draft-legacy-swift-metadata.md)；旧文件怎样读进来见 [LegacySwiftMetadata](Modules/LegacySwiftMetadata.md)。macOS 10.12–10.14.3 的框架用 Swift 3.0–4.2 编译，元数据没有地方写某些信息：4.2 没有 override table，3.0–4.0 连协议的要求都没有。直接比，第一个有记录的版本会把它们全报成新增，或者因为键不同而报成一删一增。

**看不见因此有两个来源**，推断与收录规则共用第六批的：

1. 镜像没有 local Swift 符号（第六批），只影响靠非导出符号出现的成员；
2. 元数据在旧布局里、没有记录某类信息（本批），按类别影响不同的东西。

两者可以同时成立，先问前者。原因记在 `ConcealmentReason` 里：`.noLocalSwiftSymbols`、`.unrecorded(…)`，以及 `.extendsConcealedType`——类型本身看不见时，它的 extension 跟着看不见，但不单独收录，由类型的 lineage 交代。

**每一类影响什么**（类别的含义与什么时候登记见[模块文档](Modules/LegacySwiftMetadata.md#没有记录的信息)）：

| `ABIUnrecordedFacts` | 比较时怎样处理 |
|---|---|
| `conformanceWitnesses` | conformance 容器的全部成员看不见；conformance 本身有记录，增删照报 |
| `associatedTypeWitnesses` | conformance 容器里只有关联类型那几条（`assocwitness:`）看不见，方法照常比 |
| `protocolRequirements` | 协议容器的全部成员看不见；协议本身照报 |
| `requirementNames` | 没有名字的要求按见证表的槽位去对有名字的那条，同一格就是同一条 |
| `fieldTypes` | 类型没有记录的字段只比名字，case 只比次序；连字段都没列出的类型，字段与 case 看不见 |
| `genericRequirements` | 只差 `where` 子句的容器与类型按约束的子集关系配成一个；分不清时看不见 |
| `retroactiveConformances` | 遵循容器的追溯标志、类型名里拼出的追溯遵循都不算差异 |
| `escapingClosures` | 成员名与字段类型里「闭包能不能逃逸」不算差异 |
| `enclosingTypes` | 按位置起名的私有类型，与另一版同模块、同名、同种类的类型互相看不见 |
| `virtualMethods`、`methodOverrides` | 只靠方法描述符留下名字的类成员看不见：5.0 起才给方法描述符写符号，之前的文件一个都没有 |
| `superclasses`、`protocolConstraints` | 不参与比较 |

**不参与比较的有三样**，因为快照里本来就没有它们，缺了也不会造成假变化：方法的重写关系（`override` 与 `final` 都不进快照，`methodOverrides` 只借来判断上表那一行）、类的父类、协议的父类约束与关联类型的 `where` 约束。它们照样登记，只是报告里不提（`ABIUnrecordedFacts.missingFromComparisons`）。

维护时会踩的决策：

- **按位置起名的类型不配对，只互相遮住。** `Tea.(CodingKeys in $1a2b3c)` 可以是同模块几十个 `CodingKeys` 里的任何一个，名字里的地址每版都不同，配谁都是猜。规则是：另一版有同模块、同名、同种类的类型，就算看不见；没有，才是真的增删。每一版都记录了外层时不启用这条，那时按位置起的名字是局部类型。类型的扩展随它一起看不见，lineage 只记类型那一条，`evolution --interface` 给扩展写上类型的注解。
- **只差 `where` 的容器要双方互为唯一候选、且约束是子集才配成一个**，配成后换上记录更全的版本的键与名字。只看「去掉子句后同名」会把真正新增的扩展也藏起来；子句真改了的（两边各有对方没有的约束）仍是一删一增。
- **只差闭包逃逸或追溯遵循的成员同理**（`MemberKeyAlignment`）：旧版的一个 `f(_:)`，对上后来的两个重载时分不清是哪个，三者都不报增删。
- **类型变化可以跨版本。** 成员每一版都在，中间几版没有记录它的类型，相邻两版比不出变化。`typeChangeEvents` 拿缺口两侧记录了类型的版本去比，不同就记一个 `modified`，带 `earliestVersionIndex`，写成 `modified between … and …`，与跨看不见版本的增删同一种写法。
- **结果带上依据**：`ABIEvolution.unrecordedFactsByVersion` 与轴对齐，全部记录齐全时为 `nil`。报告表头与 `evolution --interface` 的图例按「缺的东西相同」归并成一句（`unrecordedFactsPhrases`），即使没有一条 lineage 是看不见的也写：有些缺口除了少报一条变化之外不留痕迹。
- **快照格式升到 16，5.x 文件的旧快照也要重新生成**：和旧文件比较要用的两样事实（`isNamedOnlyByMethodDescriptor`、`namedRequirements`）记在 5.x 那一侧。
- **5.x 之间的比较不变**：没有任何版本缺信息时，配键的类型都是空的。
- **登记错了，比较就错。** 多登记一类，那一类的真实变化就报不出来；少登记，会成片报假变化。核对办法是把同一个库跨到有记录的下一代去比，看有没有成片的一删一增。

仍会报成假变化的几种情况列在 [LegacySwiftMetadata 的已知不足](Modules/LegacySwiftMetadata.md#已知的不足)。

## 首轮落地后的增量（第七批）—— 一个版本由一组 image 组成

提案：[0082-image-group-evolution](../Evolutions/0082-image-group-evolution.md)。Apple 拆框架时声明在 image 之间搬家：AppKit 的类挪进 UIFoundation、CollectionViewCore，macOS 15 起 SwiftUI 的大批类型挪进 SwiftUICore（带 `@_originallyDefinedIn(module: "SwiftUI")`，mangled name 不变）。一个版本只读一个 image 时，搬走的报成 removed、搬来的报成 added。维护时会踩的决策：

- **入口与输入**：`ABIEvolutionBuilder.evolution(ofImageGroups:versions:)`，每个版本一个有序的 `ABIImageSnapshot` 列表，主 image 在前。单 image 快照与文档格式不变，image 名由调用方给出——CLI 写进 provenance 的 `binaryPath` 是 `<cache 路径> (AppKit)`，推不出 image 名。空组就是这个版本什么都没有。
- **合并**（`MergedImageGroup`）：types、protocols、globals 直接拼接，同 key 的只比较组里第一个 image 的，其余走 key collision，`ABIKeyCollision.droppedImageNames` 写出被丢的那份来自哪个 image，`droppedRecordDescriptions` 把它拼成 `Shared (UIFoundation)`（两者数量对不上时只列签名），报告与联合接口末尾的警告都用这一处；四个 extension 桶里同 key 的容器合成一个，成员按组顺序拼接。
- **并回类型本体**：组里定义了的类型，它的普通 extension 容器（没有协议、没有 `where`、不是 retroactive）并进类型容器。单 image 里这些成员本来就算在类型本体（mangling 不带 extension 上下文），跨 image 才分出去；不并回，类型搬家那一版就报成「类型里删掉、extension 里新增」。并回只影响成员列在哪个容器下，不影响身份，所以带 extension 上下文的跨模块 extension 也照此并回。
- **看不见的版本**（第六批）：组里任一 image 没有 local Swift 符号，这个版本就按没有处理，宁可多标看不见，不误报删除。
- **搬家**（`ImageMove`）：一个声明两次观测在场、中间只隔着看不见的版本，两侧的 image 集合不同就记一条（按集合比，调用方换个顺序列同一组 image 不算搬家；报出来的仍按各版本的组顺序列）；隔着看不见的版本时用 `earliestVersionIndex` 标出起点，措辞与区间事件一致。中间有一次观测到的缺席就不比，那是删掉再加回来。成员只在旧集合 ≠ 新集合、并且 (旧, 新) 与所属容器的不同时才记：整个类型搬走时不给每个成员再记一遍，同名 extension 跨 image 合并后，没挪的成员也不会记成「A → A」。只有搬家的 lineage 也收录，成员的签名放在 `latestSignature`。搬家不进兼容性判定：旧 image 有没有 re-export 新 image，快照里没有这个事实。
- **报告与 JSON**：`ABIVersionDescriptor.imageNames` 和两种 lineage 的 `imageMoves` 都是可选的，为空不编码，单 image 的 `evolution --json` 逐字节不变。报告头部那行下面紧跟 `Image group:` 和每个 image 的在场位图（按在轴上首次出现的顺序）；搬家行写成 `> moved in 15.0: SwiftUI → SwiftUICore`，同一版本里排在事件之后；跳变摘要多一项 `N moved`。
- **联合接口**：`AnySwiftEvolutionInterfaceBuilder(…, imageGroups:labels:…)`。一个版本是一个 `InterfaceVersionGroupUnit`，里面每个 image 一个 `InterfaceVersionUnit`；walker 渲染一个定义前先用 `renderingUnit(for:)` 取它所在 image 的单元——打印器从建它的那个 image 读事实，用错 image 会丢属性、地址与 opaque 解析——成员跟着所属定义走，全局声明按 image 逐个列。并回的 extension 由 `foldedExtensionDefinitions(of:)` 交给类型体渲染，判据与 evolution 的并回逐条一致；两边不一致，注解就查不到。图例在位图位置那行之后列出 image 组。
- **单 image 索引的配套修复**：SwiftUI 给 SwiftUICore 类型加的、mangling 不带 extension 上下文的成员，原来只有类型所在 image 的定义会收，于是两边都不收。`indexExtensions()` 现在把这类成员当作所在类型的 extension 成员收进 `extension <类型>`，三条判据同时成立才收：上下文是「模块 → struct、class、enum 一路下来」；那个模块是本 image 自己的类型或协议所在的 Swift 模块（`__C` 除外）；名字不在本 image 的类型与协议定义里。前两条都是踩出来的：只按类型名排除时，误收了嵌在带约束 extension 里的类型的访问器和协议自己的符号（上下文与定义对不上名字），SwiftFixture 的 interface 快照抓到；不看模块时，image 里带着的别的模块的成员——标准库内联进来的代码、ClangImporter 给 C 枚举合成的 `init?(rawValue:)`——被印成 `extension Swift.Array`、`extension __C.UIButtonType`，渲染 A/B 抓到。同一模块里没有类型描述符的内部命名空间、定义按名字收不到的成员，在单 image 里与拆分出去的类型的成员分不开，也一并收进来；它们是本模块真实的成员，原先同样被丢掉。dump 不经这条路径，不变。快照格式随之升到 10。
- **局限**：搬家只在组内看得见，搬到组外 image 的仍是 removed；两版本的 `ABIDiffer.diff` 没有组入口；命令行不接；`@available` 的规则不看搬家。

## 首轮落地后的增量（第六批）—— 看不见的版本

提案：[0081-evolution-unobservable-presence](../Evolutions/0081-evolution-unobservable-presence.md)。镜像没有 local Swift 符号的版本——macOS 13.0–14.8 dyld shared cache 里的 SwiftUI——看不到只靠非导出符号才出现的成员。原来的 `presence: [Bool]` 分不出「不在」和「看不见」，macOS 27.0 SwiftUI 的 51 版 evolution 因此有 5,189 条两端都在、中间缺席的假缺口。维护时会踩的决策：

- **事实从快照来，格式版本 9**：`ABISnapshot.hasLocalSwiftSymbols`（`SwiftSymbolIndexStore.hasLocalSwiftSymbols(in:)`，读符号表条目的 `N_EXT` 位——本库的 `isExternal` 只指未定义的导入，不能拿来判断）与 `MemberRecord.isExported`（`isExportedIncludingDerivedSymbols(names:in:)`，与 interface 的 `// not exported` 注释同一条规则）。两者都只是判定用的元数据，不进 key。冻结时由 `SwiftDiffableInterfaceBuilder` 经 `ABIModule` 交进来，`ABIDiffer` 仍不碰 Mach-O。
- **谁会看不见**（`UnobservablePresence.swift`，evolution 与 diff 共用）：`MemberRecord.needsLocalSymbolsToBeSeen` 是「只靠符号出现（函数、计算属性和下标、初始化器、`deinit`、全局）且没有判定说它导出」；`ContainerSnapshot.needsLocalSymbolsToBeSeen` 是「不是 conformance 的 extension，成员全是上面这种」。类型、协议、conformance 靠元数据，永远看得见。某个没有 local Swift 符号的版本里缺席时，取它前后最近一次出现的记录，**任一侧**需要 local 符号才看得见，这次缺席就记为 hidden——一侧的 hidden 不说假话，错判成 absent 才会。
- **推断**（`PresenceResolution`）：一段连续 hidden 两侧观测相同——都在记 `inferredPresent`，都不在记 `unobservable`、什么都不断言；两侧不同记一个跨段事件，`versionIndex` 是段后第一个观测到新状态的版本，`earliestVersionIndex` 是段首。挨着轴端的段保持 `unobservable`。容器看不见的地方成员跟着看不见；成员的跨段事件只在段两侧容器都观测在场时产生，沿用「容器缺席的转换不枚举成员」。推断的依据：都带符号的年份里，两端都在、中间某版真缺的声明只占 0.15%–0.6%（上限，见提案）。
- **收录规则改了**：lineage 有事件，**或者**有版本没观测到它，就收录；后一种没有事件可带签名，另带 `latestSignature`。成员只在**它自己**看不见、而容器在那个版本观测在场，并且那段看不见的区段有话可说（推断存在，或让边界变得不确定）时才因此收录：只因容器看不见而看不见的成员归容器的 lineage 交代，与增删容器的成员一样不单独收录；两侧都不在的区段没什么可说，位图之外不会多一个字（两条都是实数据核对时发现的，否则 SwiftUI 那条轴上会平白多出数千条成员注解，其中 169 条只有位图、没有一个短语）。接口侧「查不到 = 全程在场、从未变化」的裁决因此仍然成立。`presence` 的含义扩成「观测到或推断为存在」。
- **兼容性**：跨段事件计入 `versionIndex` 那一步；报告的 Transitions 段在那一步下面注明其中几条只知道发生在哪两个版本之间。
- **N == 2 一致性保住了**：diff 用同一套规则，一侧看不见的成员和容器（看不见的容器只列容器本身，成员不展开）进 `ABIDiff.unobservableDeclarations`，不进变更、不算 breaking。`ABIUnobservablePresenceTests` 钉住「diff 的看不见清单 = 两版本 evolution 里带 `unobservable` 状态的 lineage」。
- **JSON**：新字段全部可选，为空时不编码，所以轴上没有被剥版本时 `evolution --json` 与 `diff --json` 逐字节不变（测试钉住）。
- **局限**：`diff --interface` 按两侧结构渲染，不走这套规则（第八批的配键它用，「看不见」它仍不用）；被剥前后身份变了的声明——协议要求在被剥的版本里变成 `pwtslot:` 记录、私有类型丢了 discriminator——仍是一删一增；「有没有 local Swift 符号」是整个镜像一个布尔值，只剥了一部分 local 符号的镜像会被当成完整的，它的缺席照常算观测。

## 首轮落地后的增量（第五批）—— 并集注解接口（`evolution --interface`）

提案：`Evolutions/0013-swift-evolution-interface-builder.md`。把 N 版本演进渲染成
**一份带生命周期注解的 Swift 接口**，取代 lineage 清单成为主要人读视图。落点在
`SwiftInterface`（不是本模块——渲染需要活模型与 printer），但设计与本模块强耦合，
维护时会踩的决策记录在这里：

- **注解事实唯一来源是 `ABIEvolution`**（`EvolutionAnnotationIndex` 按 `ABIKey`
  查表）：渲染器不自己推导事件。查不到 lineage **就是**「全程存在未变」的裁决——
  这依赖本模块「只物化有事件的 lineage」的 changes-only 契约；若那条契约变了
  （比如开始物化全量 lineage），接口侧的「没注解 = 未变」立即失真，必须同步改。
- **join 的另一半是 key 构造**：渲染器对活模型算 key 用的是与 `ABIDiffer.snapshot`
  完全相同的构造（容器 `ABIKey.makeUnwrappingType` / `extensionContainerKey`，
  成员 `MemberRecord.make*` 的 identityKey）。任何 key scheme 变更（历次
  `formatVersion` bump 的那类改动）都会同时改变 join 的两侧，天然同步；但**新增**
  一类成员记录（如 pwtslot 当年那样）时要显式决定接口侧渲不渲——pwtslot 首轮
  决定不渲（无 declaration 形态，与 `diff --interface` 先例一致）。
- **容器 lineage 只有 added/removed 事件**（modified 不存储、由成员事件可导出）——
  接口侧据此规定：全程存在但成员有事件的容器 header **不注解**（信号在成员行上），
  空事件的 lineage 命中也返回 nil 注解。
- **modified 事件的短语用 `oldSignature`/`newSignature`**；两者相同（payload 变了
  但签名文本不可见：accessor 集、符号身份）时省略箭头段，只写 `modified in X`——
  与两侧 renderer 的「渲染串相同折叠为 unchanged」同一条降噪理由。
- N 路并集排序、逐版本擦除、parameter-pack 门控等接口侧决策见提案的「详细设计」
  与 AGENTS.md 的 `SwiftEvolutionInterfaceBuilder` 条目，不在此重复。

## 首轮落地后的增量（第四批）

- **stripped protocol requirement（PWT slot）投影（已落地）**：协议容器新增
  `pwtslot:<offset>` 成员记录（flags 指纹入 payload），evolution **零改动**获得
  slot 级 lineage。key scheme 变更 ⇒ `currentFormatVersion` bump 到 4。设计见
  [`ProtocolRequirementProjection.md`](ProtocolRequirementProjection.md)。
- **remangle 回退审计（已落地）**：回退键自识别（`unmangled:` 前缀，同一次
  formatVersion bump 搭车），`ABIEvolution.remangleFallbacksByVersion` 与
  `keyCollisionsByVersion` 同构上浮，reporter 增第二段 Warnings。

## 首轮落地后的增量（第三批）

- **per-conformance / per-`where`-block 归属（已落地）**：extension 容器按
  (target, protocol, where 指纹, retroactive) 拆分，evolution **零改动**自动获得
  per-conformance lineage（一个 conformance 的出现/消失就是一条容器 lineage）。
  key scheme 变更 ⇒ `currentFormatVersion` bump 到 3。设计见
  [`PerConformanceAttribution.md`](PerConformanceAttribution.md)。

## 首轮落地后的增量（第二批）

- **`keyed` 碰撞诊断通道（已落地）**：`ABISnapshot.keyCollisions()` 独立扫描
  每个 keying 作用域，`ABIDiff.diagnostics`（逐侧）与
  `ABIEvolution.keyCollisionsByVersion`（逐版本）上浮结果，两个 reporter 渲染
  Warnings 段。first-wins 比较行为不变，丢弃不再静默。
- **enum case `indirect` 折入 payload key（已落地）**：同名同 tag 同类型的
  `indirect` 切换现在报 `.modified`。key scheme 变更 ⇒
  `currentFormatVersion` bump 到 2，版本 1 baseline 显式失效（版本头首次按
  设计发挥作用）。
