# SwiftInterface 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftInterface/`](SwiftInterface/) 目录下。

## 模块定位

SwiftInterface 是接口生成的**编排层**（thin orchestrator）：它自己不索引、不打印、不算 diff，而是把下层的 `SwiftIndexing`（建声明模型）、`SwiftPrinting`（渲染声明）、`SwiftDiffing`（ABI 键与 lineage 事实）组合成三种**给人读的输出**：

1. **单版本完整 interface**：`SwiftInterfaceBuilder.printRoot()`，`swift-section interface` 与 RuntimeViewer 的主路径。
2. **两版本 diff interface**：`SwiftDiffableInterfaceRenderer`，整份接口逐行标 `+` / `-` / ` `，`swift-section diff --interface`。
3. **N 版本 evolution interface**：`AnySwiftEvolutionInterfaceBuilder`，并集接口加生命周期注解（`// [●●○] removed in 26.0`），`swift-section evolution --interface`。

宿主要一个类型一个类型地看时，走 [`SwiftInterfaceEntryCatalog`](SwiftInterface/SwiftInterfaceEntryCatalog.md)：镜像有哪些条目、一个条目印哪些定义、有哪些成员、代码在什么地址。`swift-section interface --type` 与 `members` 也从这里走。

2 与 3 共用同一套结构走查 `InterfaceUnionWalker`（提案 [0014](../../Evolutions/0014-unify-interface-renderers.md)），只在呈现策略上分叉。另有一个不渲染的旁支：`SwiftDiffableInterfaceBuilder` 把索引结果**冻结**成 `ABIModule` / `ABISnapshot`，是 `SwiftDiffing` 数据管线（change list、JSON、lineage 报告）的输入；渲染路径和纯数据路径吃同一份冻结事实，所以两边永不打架。

下游：SwiftSectionKit 的 `InterfaceRequest`、`ABISnapshotRequest`、`ABIDiffRequest`、`ABIEvolutionRequest`（CLI 经它们进来）；`SwiftTypeNameResolution` 的 `SwiftInterfaceBuilderTypeNameProvider`（实现本模块的注入协议）；RuntimeViewer 等宿主（走 `@_spi(Support)` 的 indexer、printer 与结构化行流）。

## 从哪读起

1. 读 [`SwiftInterfaceBuilder`](SwiftInterface/SwiftInterfaceBuilder.md) 的「用法与生命周期」与「`printRoot()` 的段落与 catch 契约」：`prepare()` → `printRoot()` 是单版本接口的全部骨架。
2. 比较渲染从 [`SwiftDiffableInterfaceBuilder`](SwiftInterface/SwiftDiffableInterfaceBuilder.md) 的 `prepare()` 进，经 `SwiftDiffableInterfaceRenderer.annotatedDiffBlocks()` 到 [`InterfaceUnionWalker.blocks()`](SwiftInterface/InterfaceUnionWalker.md)；evolution 换成 [`AnySwiftEvolutionInterfaceBuilder`](SwiftInterface/AnySwiftEvolutionInterfaceBuilder.md) 的 `prepare(maximumConcurrentPreparations:)` 与 `printAnnotatedInterface()`。
3. 改一个声明打印出来的样子去 `SwiftPrinting`；改某个段落有没有、在哪印、失败怎么处理才来这里。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 单版本接口生成 | `SwiftInterfaceBuilder`、`SwiftInterfaceBuilderConfiguration`、`SwiftInterfaceBuilderExtraDataProvider`、`SwiftInterfaceBuilderDependencies`、`DependencyPath`（已废弃） | `prepare()` 加 `printRoot()`，外挂数据源的注入缝，provider 用的直接依赖镜像 |
| 条目与成员 | `Entries/`：`SwiftInterfaceEntry`、`SwiftInterfaceDefinition`、`SwiftInterfaceEntryCatalog`、`SwiftDeclarationPrinter+Entries`；`Members/`：`SwiftInterfaceMember`、`SwiftInterfaceDefinition+Members` | 镜像的声明怎么分成条目，一个条目印哪些定义、有哪些成员 |
| Opaque 返回类型解析 | `SwiftInterfaceBuilderOpaqueTypeProvider`、`ProtocolFactsResolver`、`BuiltinStandardLibraryProtocolFacts`、`OpaqueSameTypeConstraint` | 把 `some P` 还原成带 primary associated type 实参的拼写 |
| 共享 union 走查 | `InterfaceUnionWalker`、`InterfaceVersionRendering` | N 个版本按 `ABIKey` 匹配、排出并集，呈现交给策略 |
| 两侧 diff 渲染 | `SwiftDiffableInterfaceBuilder`、`SwiftDiffableInterfaceRenderer`（含 `DiffUnionStrategy`）、`DiffMarking`、`DiffContainerAssembler`、`DiffFormat`、`UnifiedDiffFormatter`、`SwiftDeclarationPrinter+DiffRendering` | 冻结成 `ABIModule`；渲染成分类行流，再由格式层符号化 |
| N 路 evolution 渲染 | `AnySwiftEvolutionInterfaceBuilder`、`SwiftEvolutionInterfaceBuilder`（pack façade）、`SwiftEvolutionInterfaceRenderer`、`EvolutionAnnotationIndex`、`EvolutionLine`、`EvolutionMarking` | 并集接口，注解事实只来自 `ABIEvolution` |

## 重要类型

- [`SwiftInterfaceBuilder`](SwiftInterface/SwiftInterfaceBuilder.md)：单版本入口。`printRoot()` 的段落顺序、逐定义 catch、exported-only 与注释标记的接线、宏折叠的效果、外挂数据源与 opaque provider、依赖镜像都在这一篇。
- [`SwiftInterfaceEntryCatalog`](SwiftInterface/SwiftInterfaceEntryCatalog.md)：归组规则唯一的一份，以及条目的成员、成员的键与打印标记怎么对应。
- [`InterfaceUnionWalker`](SwiftInterface/InterfaceUnionWalker.md)：diff 与 evolution 共用的结构走查。结构归 walker、呈现归策略；版本抽象缝与一组 image 的路由；成员一律在 level 0 渲染。
- [`SwiftDiffableInterfaceBuilder`](SwiftInterface/SwiftDiffableInterfaceBuilder.md)：冻结成 `ABIModule` / `ABISnapshot`，以及两侧 diff 渲染（`DiffUnionStrategy`、`HeaderOutcome`、`DiffFormat`）。
- [`AnySwiftEvolutionInterfaceBuilder`](SwiftInterface/AnySwiftEvolutionInterfaceBuilder.md)：N 版本渲染。事实与文本的分工、并行准备、pack façade、`@available` 属性、看不见的版本、一组 image。

## 关键契约

- **顶层逐定义 catch**：一个定义打印抛错只丢它自己，不空掉整块（[`SwiftInterfaceBuilder`](SwiftInterface/SwiftInterfaceBuilder.md#printroot-的段落与-catch-契约)）。
- **条目合起来恰好是整份 interface**：哪个 extension、哪条遵守归谁，只在条目目录里定；`printRoot` 的分块是同一批定义的另一种排法，`InterfaceEntryContractTests` 核对两边（[`SwiftInterfaceEntryCatalog`](SwiftInterface/SwiftInterfaceEntryCatalog.md#契约)）。
- **绕过 `printRoot` 的宿主自己装 export filter scope**，否则 extension 一腿 fail-open（[同上](SwiftInterface/SwiftInterfaceBuilder.md#exported-only-过滤的接线)）。
- **provider 是否回答 printer 查询看它声明的角色协议**，`SwiftInterfaceBuilderExtraDataProvider` 本身只是生命周期钩子（[同上](SwiftInterface/SwiftInterfaceBuilder.md#外挂数据源swiftinterfacebuilderextradataprovider)）。
- **比较渲染与数据视图用同一套键**：`ABIKey`、`extensionContainerKey`、`MemberRecord` 投影都取自 `ABIDiffer`（[`InterfaceUnionWalker`](SwiftInterface/InterfaceUnionWalker.md#结构归-walker呈现归策略)）。
- **differ 不打印，所以 `SwiftDiffableInterfaceBuilder.prepare()` 自己驱动逐定义索引**（[`SwiftDiffableInterfaceBuilder`](SwiftInterface/SwiftDiffableInterfaceBuilder.md#冻结prepareabimodulesnapshot)）。
- **evolution 的注解事实只来自 `ABIEvolution`，查不到即全程在场、从未变化**（[`AnySwiftEvolutionInterfaceBuilder`](SwiftInterface/AnySwiftEvolutionInterfaceBuilder.md#承重决策事实与文本分工)）。
- **diff 与 evolution 只渲染 binary**，不印特化变体、Swift 声明的 `@objc` 协议与 category 遵循，始终印宏展开。
- **入口都跑在大栈执行器上**：builder 的 `prepare` / `printRoot`、diff renderer 的两个入口、evolution 的 `prepare` 与渲染入口都包在 `LargeStackTaskExecution.run` 里（[LargeStackTaskExecutorAdoption.md](../LargeStackTaskExecutorAdoption.md)）。

## 测试锚点

`Tests/SwiftInterfaceTests/` 是这个模块与打印器的主要测试目标，各类型直接相关的套件列在各自类型文档的「测试」一节：单版本见 [`SwiftInterfaceBuilder`](SwiftInterface/SwiftInterfaceBuilder.md#测试)，diff 见 [`SwiftDiffableInterfaceBuilder`](SwiftInterface/SwiftDiffableInterfaceBuilder.md#测试)，evolution 见 [`AnySwiftEvolutionInterfaceBuilder`](SwiftInterface/AnySwiftEvolutionInterfaceBuilder.md#测试)。同目录的大多数其余套件（`FinalMemberRecoveryTests`、`ModuleSelectorInterfaceTests`、`ObjCMemberRecoveryTests` 等）经 builder 端到端地测打印器与索引的行为。SwiftSectionKit 一侧的 `DumpAndInterfaceRequestTests`、`ABIRequestTests` 测请求层的接线。

## 相关文档

- 提案 [0013](../../Evolutions/0013-swift-evolution-interface-builder.md)（evolution 渲染）、[0014](../../Evolutions/0014-unify-interface-renderers.md)（union walker 统一）、[0011](../../Evolutions/0011-opaque-primary-associated-type-attribution.md)（opaque primary associated type 归属）。
- [OpaquePrimaryAssociatedTypeAttribution.md](../OpaquePrimaryAssociatedTypeAttribution.md)、[OpaqueReturnTypeResolution.md](../OpaqueReturnTypeResolution.md)：opaque 子系统。
- [InterfaceHeaderAndExportStatusAnnotations.md](../InterfaceHeaderAndExportStatusAnnotations.md)：接口头部与导出状态标注，header 组件在本模块消费。
- [ExportedOnlyInterfaceFiltering.md](../ExportedOnlyInterfaceFiltering.md)：exported-only 过滤，`printRoot` 装 `ExportFilterScope`。
- [DiffableInterfacePlan.md](../DiffableInterfacePlan.md)：diff 接口的原始实现计划（历史文档，统一前的形态）。
- [ABIDiffDesignAndLimitations.md](../ABIDiffDesignAndLimitations.md)、[ABIEvolutionDesign.md](../ABIEvolutionDesign.md)：下层 SwiftDiffing 的键方案与 lineage 模型。
- [LeafMigrationRegressionFixes.md](../LeafMigrationRegressionFixes.md)：`printRoot` 逐定义 catch 契约的来历。
- [SwiftModularizationMigration.md](../SwiftModularizationMigration.md)：SwiftInterface 单体拆成分层对等模块的迁移记录。
- [SwiftPrinting.md](SwiftPrinting.md)、[SwiftIndexing.md](SwiftIndexing.md)、[SwiftDiffing.md](SwiftDiffing.md)、[SwiftSectionKit.md](SwiftSectionKit.md)：上下游模块。
