# SwiftDiffing 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftDiffing/`](SwiftDiffing/) 目录下。

## 模块定位

SwiftDiffing 比较 Swift ABI：两个版本（`ABIDiffer`）、N 个版本（`ABIEvolutionBuilder`），以及把一个版本的 ABI 存成文件、以后不用原二进制也能比（`ABISnapshotDocument`）。它不碰 Mach-O：输入是已经索引好的声明模型，先冻结成纯值的 `ABISnapshot`，之后的比较全是值运算，同步、单线程、可以离开二进制单测。依赖是 `Demangling`、`SwiftDeclaration` 与 `SwiftInspection`（只用它对名字的几个查询，例如一个类型是不是按位置起的名）。

所有比较都建立在一件事上：每个声明按它的 mangled name 做身份。remangle 声明节点得到的字符串编码了模块、上下文、名字、参数与返回类型、泛型签名，两个版本里键相同就是同一个 ABI 入口。没有符号的东西（存储属性、enum case、associated type、被剥掉符号的协议 requirement）用带命名空间前缀的文本键补上。

上游：`SwiftInterface` 的 `SwiftDiffableInterfaceBuilder` 索引一个镜像、对每个定义跑完 `index(in:)`，产出 `ABIModule` 和 `snapshot()`。下游：`SwiftSectionKit` 的 `ABISnapshotRequest` / `ABIDiffRequest` / `ABIEvolutionRequest`（`swift-section snapshot` / `diff` / `evolution` 的数据路径，输入可以是二进制也可以是快照文件，见 `ABISnapshotLoading`）；`SwiftInterface` 的注解接口（`diff --interface`、`evolution --interface`）复用本模块的键与 `ABIEvolution`，渲染部分归 [SwiftInterface.md](SwiftInterface.md)，本文不重复。

## 从哪读起

1. 读 [`ABIDiffer`](SwiftDiffing/ABIDiffer.md) 的「冻结」与「身份键与 payload 键」：每种成员怎么变成 `MemberRecord`，决定了什么算「同一个声明」、什么算「改了」。
2. 多版本读 [`ABIEvolutionBuilder`](SwiftDiffing/ABIEvolutionBuilder.md)：同一套键，换成 key × 版本的矩阵，再加上看不见的版本与 image 组两层。
3. 改了键的拼法或索引收进来的东西，读 [`ABISnapshotDocument`](SwiftDiffing/ABISnapshotDocument.md) 的「什么时候升格式版本」。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 键与成员记录 | `ABIKey.swift`、`Keying.swift`、`MemberRecord.swift` | 声明节点 remangle 成身份键；每个成员投影成 identity + payload 两个键；同键先到者胜 |
| 冻结与两侧比较 | `ABIModule.swift`、`ABISnapshot.swift`、`ABIDiffer.swift`、`ABIDiff.swift` | 声明模型冻结成快照，两份快照三路匹配出 `ABIDiff` |
| 持久化 | `ABISnapshotDocument.swift`、`ABIProvenance.swift` | 带格式版本与来源信息的 JSON 信封 |
| N 版本演化 | `ABIEvolution.swift`、`ABIEvolutionBuilder.swift` | key × 版本矩阵，产出每个声明的 lineage |
| 看不见的版本 | `UnobservablePresence.swift`、`ContainerVisibility.swift` | 「不在」与「看不见」分开，diff 与 evolution 共用；看不见有两个来源：镜像没有 local Swift 符号，或元数据是 5.0 之前的布局 |
| 没有记录的信息 | `ABIUnrecordedFacts.swift`、`UnrecordedFactsInTypes.swift`、`ContainerKeyAlignment.swift`、`MemberKeyAlignment.swift`、`DeclarationKeyAlignment.swift` | 旧布局没有写下哪几类信息；键里因此缺了一块的同一个声明怎样配成一个 |
| image 组 | `ImageGroups.swift` | 一个版本由几个 image 组成时合并成一份快照，记录声明在 image 之间的搬家 |
| 兼容性判定 | `Compatibility.swift` | additive / breaking 规则，以及协议 requirement 的默认实现修正 |
| 诊断 | `ABIDiagnostics.swift` | 同键碰撞与 remangle 回退键的扫描，随结果带出 |
| 文本报告 | `ABIDiffReporter.swift`、`ABIEvolutionReporter.swift` | 纯 `值 -> String`：`+`/`-`/`~` 变更清单与带位图的时间线 |

## 重要类型

- [`ABIDiffer`](SwiftDiffing/ABIDiffer.md)：冻结（`snapshot(of:)`）与两侧比较（`diff(old:new:)`）。live 比较就是「两边各冻结一次再比快照」，所以 live diff 与基线 diff 不会给出不同结论。
- [`ABIEvolutionBuilder`](SwiftDiffing/ABIEvolutionBuilder.md)：N ≥ 2 个版本的 lineage 矩阵，结果是 `ABIEvolution`；N == 2 时事件与 `ABIDiff` 一一对应。
- [`ABISnapshotDocument`](SwiftDiffing/ABISnapshotDocument.md)：落盘的基线格式。`currentFormatVersion` 只认相等，旧文件解码直接报错，不会悄悄比错。
- `MemberRecord`：一个成员的比较投影（identity 键、payload 键、签名、两个只用于判定的元数据），讲解在 `ABIDiffer` 文档里。
- `ABIDiffReporter` / `ABIEvolutionReporter`：只读结果值里已有的名字和签名，不需要模型。`ABIEvolutionReporter.summary(_:)` 只出表头与逐步判定。

## 关键契约

- **身份只来自 mangling，不来自显示文本**：键是 remangle 出来的，签名用 `.default` 打印、只给人看。显示层的改写（搬家模块 `--resolve-moved-type-modules`、module selector）绝不能进键，见 [0107-moved-swift-type-modules](../../Evolutions/0107-moved-swift-type-modules.md)。
- **冻结前每个定义都已 `index(in:)`**：`ABIModule` 只是索引结果的直通，成员是逐定义索引补上的（[SwiftDeclarationIndexer](SwiftIndexing/SwiftDeclarationIndexer.md)）。
- **函数改签名是一删一增，不是 modified**：函数的 identity 与 payload 是同一个键，见 [`ABIDiffer`](SwiftDiffing/ABIDiffer.md#身份键与-payload-键)。
- **判定用的元数据不进键**：`isExported`、`hasDefaultImplementation` 只影响「看不看得见」与兼容性修正。
- **看不见的声明不进变更、不算 breaking**；image 之间的搬家只报告、不判定。见 [`ABIEvolutionBuilder`](SwiftDiffing/ABIEvolutionBuilder.md#看不见的版本)。
- **键的拼法或索引收进来的东西一变，就升格式版本**，见 [`ABISnapshotDocument`](SwiftDiffing/ABISnapshotDocument.md#什么时候升格式版本)。
- **`@frozen` 读不出来，所有类型按 resilient 判**：追加存储属性一律 additive（[ABIDiffDesignAndLimitations.md](../ABIDiffDesignAndLimitations.md) 局限 1）。
- **版本之间的并行在调用方**：本模块同步，`ABIModule` 不是 `Sendable`；`SwiftSectionKit` 的请求与 `AnySwiftEvolutionInterfaceBuilder` 让每个版本在自己的任务里索引、冻结，再把快照交进来。

## 没有记录的信息怎样参与比较

Swift 5.0 之前的布局没有地方写某些信息（来历与逐类含义见 [LegacySwiftMetadata](LegacySwiftMetadata.md#没有记录的信息)）。快照把一个版本缺哪几类记在 `ABISnapshot.unrecordedFacts` 里，类型是本模块自己的 `ABIUnrecordedFacts`：本模块不依赖读旧文件的模块，两组类别只在 `SwiftInterface` 的 `ABIUnrecordedFacts+UnrecordedSwiftFacts.swift` 换算一次。它按名字存进 JSON，类别重排不影响旧快照。

缺一类信息有三种后果，各由一处处理：

- **整个成员看不到**（遵循的成员、协议的要求、没有字段表的类型的字段等）：`MemberVisibility` 与 `ContainerVisibility` 判断那次缺席是不是「看不见」，之后走与「没有 local Swift 符号」相同的推断。
- **类型看不到，成员还在**：`MemberRecord.hasUnrecordedType` 标着的字段只比名字，case 只比次序，不比类型。
- **键里少了一块**：同一个声明在两个版本里键不同，要先配成一个再比。

配键分两层：

| 类型 | 管什么 | 键里会少的 |
|---|---|---|
| `ContainerKeyAlignment` | extension 容器，以及声明在受约束扩展里的类型 | `where` 子句或其中几条约束；遵循的追溯标志 |
| `MemberKeyAlignment` | 一个容器里的成员，与全局声明 | 类型拼写里的追溯遵循；闭包能不能逃逸 |
| `DeclarationKeyAlignment` | 把上面两个包起来给 `diff --interface` 与 `evolution --interface` 用，它们走活的模型而不是快照 | 同上 |

- **只有互为唯一候选时才当成同一个**，并换上记录得更全的那个版本的键。候选有几个时分不清是哪一个，两边都算看不见，不报增删。
- **`where` 子句按子集判断**：缺信息的那一侧，已有的约束必须全都在另一侧里。有对方没有的约束，就是另一个声明，或者子句真的改了。只看「去掉子句后同名」会把真正新增的扩展也藏起来。
- **所有版本都记录齐全时，这些类型是空的、不做任何事**，5.x 之间的比较结果与速度不变。

协议要求没有名字时不看键，看**槽位**：`ContainerSnapshot.namedRequirements` 记着有名字的要求占见证表的哪一格，`RequirementSlots` 据此认出「一侧有名字、另一侧没有、又在同一格」的两条是同一条，不报一删一增。每份快照的协议都带这份清单，因为冻结时不知道将来会和谁比。

## 测试锚点

`Tests/SwiftDiffingTests/` 全部是不读 Mach-O 的值测试，手写 `MemberRecord` / `ContainerSnapshot` 即可：`ABIDifferTests.swift`（匹配、投影、`Codable`、报告、判定）、`ABIExtensionAttributionTests`、`ABIProtocolRequirementTests` 与 `ABIRemangleFallbackTests`、`ABICompatibilityTests`、`ABIDiagnosticsTests`、`ABISnapshotDocumentTests`、`ABIEvolutionTests.swift`、`ABIUnobservablePresenceTests.swift`、`ABIUnrecordedFactsTests.swift`、`ABIImageGroupEvolutionTests.swift`。各套件钉住什么列在三篇类型文档的「测试」一节。在真实 fixture 上走完整条链的是 `SwiftInterfaceTests` 的 `UnobservablePresenceTests`、`ImageGroupEvolutionTests` 与 `SwiftSectionKitTests` 的 `ABIRequestTests`（`diffAgainstOwnSnapshot`：二进制与它自己的快照比，没有变化）。

## 相关文档

- [ABIDiffDesignAndLimitations.md](../ABIDiffDesignAndLimitations.md)：两侧比较的设计与六条已知局限，局限到代码位置的对照表。
- [ABIEvolutionDesign.md](../ABIEvolutionDesign.md)：evolution 模型、算法与后续各批增量（第六批看不见的版本、第七批 image 组、第八批旧布局没有记录的信息）。
- [PerConformanceAttribution.md](../PerConformanceAttribution.md)、[ProtocolRequirementProjection.md](../ProtocolRequirementProjection.md)、[DefaultImplementationAwareCompatibility.md](../DefaultImplementationAwareCompatibility.md)：extension 容器拆分、`pwtslot:` 记录与 remangle 回退审计、默认实现修正。
- [DiffableInterfacePlan.md](../DiffableInterfacePlan.md)、[SwiftInterface.md](SwiftInterface.md)：注解接口一侧。
- 提案 [0081-evolution-unobservable-presence](../../Evolutions/0081-evolution-unobservable-presence.md)、[0082-image-group-evolution](../../Evolutions/0082-image-group-evolution.md)；术语见 [Glossary.md](../../Glossary.md)。
