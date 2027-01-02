# 项目演进记录（Project Evolution Log）

> 本库自身的编年演进账本：按工作弧（epoch）记录每一段的时间范围、动机、关键决策与取舍、
> 落地模块、关联文档与对应版本。**这是面向维护者的单一编年入口**——设计细节住在各自的
> 设计文档里，本文只负责"什么时候、为什么、做了什么、记在哪"。
>
> 与其他文档载体的分工：[`Changelogs/`](../../Changelogs/)（面向用户的 per-release，英文）、
> [`Roadmaps/`](../../Roadmaps/)（前瞻规划）、[`TaskReports/`](TaskReports/)（单任务事后复盘）、
> `Internal/` 各设计文档（按主题的深度设计）。本文按时间轴把它们串起来。
>
> 维护约定见文末——**每个非平凡批次结束时必须追加/更新一节**。

---

## 1. Foundation：Mach-O Swift section 解析 + dumpers

- **时间**：2025-04 → 2025-05（`0.1.0`–`0.2.0`）
- **动机**：从 Mach-O 二进制直接读取 Swift 元数据（`__swift5_types` / `__swift5_proto` /
  `__swift5_protos` / `__swift5_assocty` 等），无需运行时配合，为逆向工程提供地基。
- **落地**：`MachOSwiftSection`（descriptor 模型 + relative pointer 解析）、`SwiftDump`
  （`Struct`/`Enum`/`Class`/`Protocol`/`ProtocolConformance` 高层包装）、`swift-section` CLI 雏形。
  基于 MachOKit。
- **关键决策**：descriptor → 类型包装的两层结构；relative pointer 统一走 `RelativeDirectPointer`
  一族抽象。
- **文档**：无当期设计文档（早于文档纪律建立；现状以 [AGENTS.md](../../AGENTS.md) 架构章节为准）。

## 2. 自研 Demangler / Remangler / NodePrinter

- **时间**：2025-06 起多轮（2025-06、2025-10、2026-02 各有一波；`0.3.0`–`0.7.x`）
- **动机**：系统 demangler 无法处理 Swift 元数据里的 **symbolic reference**（指向 descriptor 的
  内嵌指针），必须自研才能把 mangled name 还原成完整类型；同时需要 remangle 能力做身份键。
- **落地**：`Demangling`（后拆为外部包 `swift-demangling`）：`Demangler`（~200 种 Node kind）、
  `Remangler`、`NodePrinter`、leaf `NodeCache` interning。对齐上游 Swift 的 demangler 语义。
- **关键决策**：Node 树作为全库通用的类型表示（demangle → 加工 → print/remangle 的管线贯穿
  SwiftDump / SwiftInterface / SwiftLayout / SwiftDiffing）。
- **文档**：无当期设计文档（最大的历史缺口之一；行为以上游 `swift/lib/Demangling` 为对齐基准）。

## 3. 早期模块拆分：TypeIndexing + SwiftInterfaceBuilder

- **时间**：2025-11（`0.7.0`–`0.7.1`）
- **动机**：dump 输出向「完整 Swift interface 文件」演进，需要索引 + 构建器分层。
- **落地**：`TypeIndexing`、`SwiftInterfaceBuilder` 首版。
- **后续**：该结构被 epoch 10 的正式模块化（SwiftDeclaration/SwiftIndexing/SwiftPrinting 分层）
  取代；`TypeIndexing` 的 `.swiftinterface` 解析能力保留。
- **文档**：无当期设计文档（已被取代，现状见
  [SwiftModularizationMigration.md](SwiftModularizationMigration.md)）。

## 4. EnumLayoutCalculator + 枚举布局注释（第一版）

- **时间**：2025-12 → 2026-02（`0.7.1`–`0.8.0`）
- **动机**：从运行时公式预测枚举内存布局（single-payload XI/overflow、multi-payload
  spare-bits/tagged），为 RuntimeViewer 式的布局注释供数据。
- **落地**：`SwiftInspection.EnumLayoutCalculator`、`SpareBitAnalyzer`、首版布局注释渲染。
- **文档**：对外指南 [SwiftEnumLayout.md](../SwiftEnumLayout.md)（后在 epoch 13 重写）；
  内部审计记录见 [EnumLayoutAuditFixes.md](EnumLayoutAuditFixes.md)（epoch 13 补）。

## 5. GenericSpecializer（运行时泛型特化）

- **时间**：2026-01（`0.8.0` 前后；清理与 bug 修复延续到 2026-05/06）
- **动机**：交互式地在运行时特化泛型类型（拿到 metadata / field offsets / VWT），补足
  「无实参 dump 看不到的布局」。
- **落地**：`SwiftSpecialization`：`GenericSpecializer` 两步 API（`makeRequest` →
  `specialize`）、`ConformanceProvider`、PWT 按 requirement 顺序传递的关键不变量。
  后续加入 `Argument.boundGeneric` 嵌套绑定（Roadmap 2026-05-11 的 Approach 2）。
- **文档**：[Reviews/2026-05-06-generic-specializer-bug-review.md](Reviews/2026-05-06-generic-specializer-bug-review.md)
  （含同期 cleanup 六项的提交面记录；cleanup 的原始设计 spec 在 git 历史的 `docs/superpowers/`）、
  [../../Roadmaps/2026-05-11-bound-generic-candidates.md](../../Roadmaps/2026-05-11-bound-generic-candidates.md)、
  TaskReports [2026-06-10-pr88-nested-generic-specialization-followups.md](TaskReports/2026-06-10-pr88-nested-generic-specialization-followups.md)
  / [2026-06-10-pr88-nested-recursion-depth-limit.md](TaskReports/2026-06-10-pr88-nested-recursion-depth-limit.md)。
  原始设计（phase 1-3）无当期文档，现状见 [AGENTS.md](../../AGENTS.md) 的 Work In Progress 章节。

## 6. Snapshot 测试基础设施

- **时间**：2026-03-12 → 2026-04-18（`0.8.x`–`0.9.x`）
- **动机**：dump / interface 输出需要可回归的快照测试，且要能在 CI 上跑。
- **落地**：snapshot 测试管线 + CI 设计。
- **文档**：[FixtureTestingAndContinuousIntegration.md](FixtureTestingAndContinuousIntegration.md)
  （整合原快照测试与 CI 过滤两份 spec；原文在 git 历史的 `docs/superpowers/`）。

## 7. SymbolTestsCore fixtures / 覆盖率体系

- **时间**：2026-04 → 2026-05（`0.9.0`–`0.11.0`）
- **动机**：用受控的 fixture framework（`Tests/Projects/SymbolTests`）替代对系统框架的依赖，
  并对 `MachOSwiftSection/Models` 建立「每个 public 方法必有测试或 allowlist」的覆盖不变量。
- **落地**：`MachOFixtureSupport`、`baseline-generator` + `RegenerateBaselinesPlugin`、
  `MachOSwiftSectionCoverageInvariantTests` 四不变量、`SuiteBehaviorScanner`。
- **文档**：[FixtureTestingAndContinuousIntegration.md](FixtureTestingAndContinuousIntegration.md)
  （整合原集成测试、fixture 扩展、ABI 覆盖体系、覆盖收紧四份 spec；原文在 git 历史的
  `docs/superpowers/`）。测试约定见 [AGENTS.md](../../AGENTS.md)。

## 8. ReadingContext 读取抽象

- **时间**：2026-05 → 2026-06（发布于 `0.12.0`）
- **动机**：统一 `MachOFile` / `MachOImage` / InProcess 三种读取方式的 API 面，让上层代码
  对 reader 泛化。
- **落地**：`MachOReading.ReadingContext` 一族 + 全库适配。
- **文档**：[ReadingContextAbstraction.md](ReadingContextAbstraction.md)
  （其「Model Coverage Completion Pass」一节整合了原覆盖补全 spec；原文在 git 历史的
  `docs/superpowers/`）。

## 9. SwiftInterface ABI 解析 / 打印路径修复

- **时间**：2026-05（发布于 `0.12.0`）
- **动机**：conditional invertible protocols 区域的 ABI 解析错误；print 路径在共享子树上的
  DAG 爆炸。
- **文档**：TaskReports
  [2026-05-14-fix-conditional-invertible-protocols-region-abi-parsing.md](TaskReports/2026-05-14-fix-conditional-invertible-protocols-region-abi-parsing.md)、
  [2026-05-16-fix-swiftinterface-print-path-dag-explosion.md](TaskReports/2026-05-16-fix-swiftinterface-print-path-dag-explosion.md)。
  另有 dump 质量路线图 [../../Roadmaps/2026-04-13-swiftinterface-dump-improvements.md](../../Roadmaps/2026-04-13-swiftinterface-dump-improvements.md)
  （P0/P1/P2 分级，绝大部分已落地）与 PR 审查挂账
  [../../Roadmaps/2026-04-16-pr61-review-findings.md](../../Roadmaps/2026-04-16-pr61-review-findings.md)（未清）。

## 10. SwiftInterface 正式模块化（SwiftDeclaration 分层）

- **时间**：2026-06-15 → 2026-06-18（发布于 `0.12.0`）
- **动机**：单体 `SwiftInterface` 拆成共享声明模型上的对等分层，索引与打印互不依赖；
  `SwiftDump` 降为 leaf。
- **落地**：`SwiftDeclaration`（共享模型）、`SwiftIndexing`、`SwiftPrinting`、
  `SwiftAttributeInference`、`SwiftDeclarationRendering`（dumper + printer 共享的字段渲染）、
  `SwiftInterface` 缩为编排器。
- **文档**：[SwiftModularizationMigration.md](SwiftModularizationMigration.md)、
  [LeafMigrationPlan.md](LeafMigrationPlan.md)、
  [FieldMetadataRenderingMigration.md](FieldMetadataRenderingMigration.md)、
  [MetadataReaderRefactoring.md](MetadataReaderRefactoring.md)、
  [GenericArgumentSubstitution.md](GenericArgumentSubstitution.md)。

## 11. SwiftDiffing：ABI diff + 可比对接口

- **时间**：2026-06-15 → 2026-06-21（发布于 `0.12.0`；源自
  [../../Roadmaps/2026-04-10-feature-candidates.md](../../Roadmaps/2026-04-10-feature-candidates.md) 的候选 A）
- **动机**：在**二进制 ABI** 层面比对同一模块的两个版本——字段 retype、enum case tag 重编号、
  accessor 变化——`.swiftinterface` 文本 diff 看不到的信息。
- **落地**：`SwiftDiffing`（`ABIKey` remangle 身份 + `MemberRecord` 双键 + 三路集合差分 +
  `Compatibility` 判定）、`SwiftDiffableInterfaceBuilder/Renderer`、CLI `swift-section diff`
  （inline/unified/markdown 三格式）。
- **关键决策**：diff 本身 Mach-O-free（纯值计算）；function 签名变更 = add+remove（不同
  mangled symbol = 不同 ABI 入口点）；`@frozen` 不可恢复 ⇒ 兼容性判定一律按 resilient。
- **文档**：[ABIDiffDesignAndLimitations.md](ABIDiffDesignAndLimitations.md)、
  [DiffableInterfacePlan.md](DiffableInterfacePlan.md)。

## 12. SwiftLayout 静态布局引擎 phases 3-9

- **时间**：2026-06-18 → 2026-07-19（phase 3-7 发布于 `0.12.0`，phase 7-9 于 `0.13.0`）
- **动机**：离线（不加载进程、不调 metadata accessor）算出真实字段偏移，让
  `swift-section dump/interface` 的文件模式输出实打实的布局注释。
- **落地**：`SwiftLayout`：`StaticLayoutCalculator` / `StaticTypeLayoutResolver` /
  `BasicLayout`（`performBasicLayout` 离线移植）→ 依赖闭包（phase 3）→ ObjC 祖先（4）→
  具体 bound-generic 字段（5-6，值实参 + parameter packs）→ 关联类型 / 扩展 existential /
  嵌套类型（7）→ 父链实参 + `@objc` protocol 回退（8，非泛型字段降级 0%）→
  无实参泛型的 requirement-signature 挖掘（9：class-bound 参数、same-type/same-value pin、
  参数 metatype 恒 thick）。leaf XI 全部对齐运行时精确值。
- **关键决策**：per-field 降级而非整类型失败；五个 resolution seam 汇于
  `ImageUniverse`；官方 RemoteInspection 拒绝的 packs/spare-bits XI 这里直接对着运行时
  语义实现并以 VWT 对拍验证。
- **文档**：[StaticFieldOffsetComputation.md](StaticFieldOffsetComputation.md)（研究）、
  [StaticLayoutEngine.md](StaticLayoutEngine.md)（主文档）、
  [StaticLayoutDependencyClosure.md](StaticLayoutDependencyClosure.md)、
  [FieldLayoutRendererReaderSpecialization.md](FieldLayoutRendererReaderSpecialization.md)。

## 13. 枚举布局审计 + 运行时 case 投影

- **时间**：2026-07-18 → 2026-07-19（发布于 `0.13.0`）
- **动机**：`Text.Style.LineStyle` 反馈案例暴露「只知道 XI 个数推不出具体判别字节」；对
  `EnumImpl.h`/`Enum.cpp`/`GenEnum.cpp`/`TypeLowering.cpp` 逐行审计修正五处布局保真问题。
- **落地**：`RuntimeEnumCaseProjector`（双基线注入 + `getEnumTag` 回读校验）、
  `EnumCaseProjection` 模型（`patternResolution` 精确/诚实降级）、audit 五修复
  （indirect 单 payload 的 heap XI、VWT size 交叉校验、位级 `fixedBitMasks`、empty case
  全判别区、no-payload XI 封顶）。
- **文档**：[RuntimeEnumCaseProjection.md](RuntimeEnumCaseProjection.md)、
  [EnumLayoutAuditFixes.md](EnumLayoutAuditFixes.md)、对外指南重写
  [SwiftEnumLayout.md](../SwiftEnumLayout.md)（+[中文版](../SwiftEnumLayout_zh.md)）。

## 14. OutputTransformer 迁移（注释 token 模板库侧化）

- **时间**：2026-07-19 → 2026-07-21（发布于 `0.13.0`）
- **动机**：RuntimeViewer 的 `Transformer` 注释模板机制（字段偏移 / 类型布局 / 枚举布局等
  注释的 token 模板 + 预设）迁入库侧，RuntimeViewer 只留 UI。
- **落地**：`OutputTransformer` 模块（五个 Swift 注释模块 + 宽容 `Codable` 持久化契约）、
  `applyTransformers` 接线、CLI `--enum-layout-style` 五预设（detailed/explained/standard/
  inline/compact）。模块曾名 `SemanticTransformer`，发布前更名。ObjC 侧模块暂留
  RuntimeViewerCore（待库侧 ObjC 渲染管线，见挂账）。
- **文档**：[OutputTransformerMigration.md](OutputTransformerMigration.md)。

## 15. ABI Evolution：多版本演化追踪 + snapshot 持久化 + 诊断通道

- **时间**：2026-07-21 → 2026-07-22（发布于 `0.14.0`）
- **动机**：把双侧 diff 推广到 N ≥ 2 个有序版本——每个声明的生命线（introduced / modified /
  removed / re-added）；同时补齐 baseline 持久化（N 次索引是瓶颈，演化计算是毫秒级）。
- **落地**：
  - 第一批：`ABISnapshotDocument`（formatVersion 版本头 + `ABIProvenance`）、`ABIJSON`
    字节稳定编码、`ABIEvolution`/`ABIEvolutionBuilder`（key → 逐版本 presence/payload
    矩阵，非 N−1 次 pairwise join；N=2 与 `ABIDiffer.diff` 逐事件一致由测试锁定）、
    `ABIEvolutionReporter` timeline 报告、CLI `snapshot`/`evolution` 命令 + `diff` 的
    快照输入与 `--json`。
  - 第二批：`keyed` 碰撞诊断通道（`ABISnapshot.keyCollisions()` → `ABIDiff.diagnostics` /
    `ABIEvolution.keyCollisionsByVersion` + reporter Warnings，first-wins 不再静默）、
    enum case `indirect` 折入 payload key（key scheme 变更 ⇒ formatVersion 2，版本头
    首次实战拒绝旧 baseline）、`differentKeysParallelViaAsyncLet` 计时测试加固。
- **关键决策**：evolution 放进 `SwiftDiffing` 不另立模块（复用 `MemberRecord`/`ABIKey`
  内部细节）；成员事件只在容器于相邻两版本都存在时计算（与双侧 diff 的
  「added/removed 容器不枚举成员」一致）。
- **文档**：[ABIEvolutionDesign.md](ABIEvolutionDesign.md)、TaskReports
  [2026-07-21-abi-evolution-and-snapshot-persistence.md](TaskReports/2026-07-21-abi-evolution-and-snapshot-persistence.md)、
  [2026-07-22-key-collision-diagnostics-and-indirect-case.md](TaskReports/2026-07-22-key-collision-diagnostics-and-indirect-case.md)。

## 16. 文档第一公民 + per-conformance 归属

- **时间**：2026-07-22（发布于 `0.14.0`）
- **动机**：两条线合一。① 文档升级为第一交付物：建立本演进账本并回填 15 个 epoch、
  补齐近期 task report 缺口与 `0.13.0` changelog、把「每批次必附文档」写进
  AGENTS.md 纪律。② 关闭 SwiftDiffing 局限 5：extension 变更只能归到
  `ExtensionName` 总账（归因不了、条件变更不可见、witness 不参与 diff、
  键碰撞唯一现实来源）。
- **落地**：
  - 文档：本文（ProjectEvolutionLog）、TaskReports ×2 回填、`Changelogs/0.13.0.md`、
    AGENTS.md 文档纪律 + `Documentations/README.md` 索引扩展。
  - 归属：索引期把 protocol 名与 witness 投影冻结成纯值钉在
    `ExtensionDefinition` 上（`conformingProtocolName` /
    `resolvedAssociatedTypeWitnesses`）；快照按 (target, protocol, where 指纹,
    retroactive) 拆容器（key scheme v3）；conformance 增删 = 容器级事件、
    where/`@retroactive` 变更 = 身份翻转、witness 换绑 = `.modified`
    （`assocwitness:` 命名空间）；键碰撞源结构性消解（诊断通道保留兜底）；
    diffable renderer 的 header 携带 `: Protocol` 与 where 子句；evolution
    零改动获得 per-conformance lineage。
- **关键决策**：拆容器而非挂归因标签（新 conformance 成为干净的容器级事件、
  碰撞随作用域拆分自然消失）；演进记录选编年 ledger 而非 evolution-proposal
  体系（与产品功能 `swift-section evolution` 撞名、且提案是前瞻性的）。
- **文档**：[PerConformanceAttribution.md](PerConformanceAttribution.md)、
  [ABIDiffDesignAndLimitations.md](ABIDiffDesignAndLimitations.md)（局限 3/5 收口）、
  TaskReports [2026-07-22-per-conformance-attribution-and-docs-program.md](TaskReports/2026-07-22-per-conformance-attribution-and-docs-program.md)。

## 17. Protocol requirement（PWT slot）投影 + remangle 回退审计

- **时间**：2026-07-22（发布于 `0.14.0`）
- **动机**：消化 SwiftDiffing 挂账的两个 TODO(P2)。① 协议容器只比较可解析成员，
  符号被 strip 的 requirement（OS 框架常态）完全不可见——协议增删 witness-table
  slot 这一真 ABI 事件被静默吞掉；② `ABIKey` 的 remangle 回退键与刻意命名空间键
  无法区分，跨 toolchain 身份翻转风险不可观测。
- **落地**：
  - `StrippedSymbolicRequirement` 在 SwiftDeclaration 上暴露 Mach-O-free 事实门面
    （`kindToken` 显式 switch / `isInstance` / `isAsync` / `hasDefaultImplementation`），
    SwiftDiffing 维持「只依赖 SwiftDeclaration + Demangling」的模块契约；
  - `MemberKind.protocolRequirement` + `MemberRecord.makeProtocolRequirement`
    （身份 `pwtslot:<offset>`、payload 折入 flags 指纹）；中段插入如实级联
    removed+added；
  - remangle 回退键改为自识别前缀 `unmangled:`，`ABISnapshot.remangleFallbacks()`
    扫描全部键位面，经 `ABIDiff.diagnostics` / `ABIEvolution.remangleFallbacksByVersion`
    + 双 reporter Warnings 上浮；
  - 两项键格局变更共用一次 formatVersion bump（3 → 4）；计时测试
    `differentKeysParallelViaAsyncLet` 预算再放宽（0.5× → 0.75× serial ceiling）。
- **关键决策**：stripped slot 身份取 PWT offset（printer 既有词汇、自描述；级联
  有界且方向诚实）；**不**把已解析 requirement 的 offset 折入 payload（resilient
  协议运行时按 requirement descriptor 匹配，重排非破坏，折入即假阳性源）；新收录
  「符号化状态不对称」为文档化局限（stripped 与否是符号表状态而非 ABI 事实）。
- **文档**：[ProtocolRequirementProjection.md](ProtocolRequirementProjection.md)、
  [ABIDiffDesignAndLimitations.md](ABIDiffDesignAndLimitations.md)（局限 2 可观测化、
  局限 6 新增并收口）、TaskReports
  [2026-07-22-protocol-requirement-projection.md](TaskReports/2026-07-22-protocol-requirement-projection.md)。

---

## 18. 默认实现感知的 ABI 兼容性判定

- **时间**：2026-07-22（发布于 `0.14.0`）
- **动机**：`Compatibility` 的均匀启发式「新增即 additive」在协议 requirement 上与
  Swift library evolution 的官方规则相悖——**给协议追加一个没有默认实现的 requirement
  是破坏性变更**（既有 conformance 缺 witness，resilient 实例化后调用即 trap）。此前
  diff 对协议新增 requirement 一律报 backward-compatible，`--fail-on-breaking` 的 CI
  门在这类真破坏上静默放行，是核心结论最后一处「自信地出错」。上一批已把 stripped slot
  的 `hasDefaultImplementation` 备进 payload，本批将其升为结构化事实并折进 verdict，
  对**已解析** requirement 同样生效。
- **落地**：
  - `ProtocolDefinition.defaultedRequirementPWTOffsets`：`index(in:)` 的 requirement
    循环里对**每个** requirement（无论符号可否解析）读 `layout.defaultImplementation.isValid`
    ——纯相对指针运算、不需要符号表，故 stripped 侧与符号侧同样精确；
  - `MemberRecord.hasDefaultImplementation: Bool?`（**不**参与 identity/payload key，
    仅 verdict 元数据）：stripped slot 直取描述符位，已解析成员经纯函数
    `requirementDefaultImplementationFlag(slotOffsets:defaultedOffsets:)` 关联 PWT
    offset——所有 slot 均默认才为 `true`（`var { get set }` 只有 getter 默认 ⇒ `false`），
    任一 offset 缺失 ⇒ `nil`（诚实降级回 status 规则）；
  - `MemberChange` / `LineageEvent` 新增 `compatibilityOverride: Compatibility?`，
    `compatibility` 改为 `compatibilityOverride ?? status.compatibility`；override 由
    `MemberRecord.compatibilityOverride(old:new:)` 一条纯规则计算、双侧 differ 与 evolution
    builder 共享（N = 2 时两路结论自动一致），`ABIEvolution.transitionCompatibilities`
    随之改走精化后的 verdict；
  - formatVersion 4 → 5：键格局与 v4 相同，仅增 verdict 元数据；仍按「一版本一 schema」
    契约 bump——否则旧 baseline 会把 requirement 追加静默降级回 status 规则。
- **关键决策**：flag 的语义定为「**resilient default witness 存在**」而非「源码写了默认
  实现」（落地实测确认，比 spec 初稿更精确）——编译器只为 resilient 协议（public +
  library-evolution 模块）生成 default witness table，非 resilient 协议恒读 `false`；
  而这恰是**正确的** verdict 输入，因其既有 conformance 的 witness table 编译期定长，
  追加 requirement 无论有无源码默认都必然破坏。已解析 requirement 的 default flip 不入
  payload key（不产生事件）——不丢信息，默认实现函数本身就是 protocol-extension 容器里的
  成员增删，已在该轴如实呈现；stripped slot 的 `default:1→0` 维持 status 规则的 breaking
  （依赖默认实现的既有 conformance 将 trap）。
- **文档**：[DefaultImplementationAwareCompatibility.md](DefaultImplementationAwareCompatibility.md)。

---

## 19. NodeStore 迁移：符号索引与声明模型换用 arena 存储

- **时间**：2026-07-24 — 2026-07-26（未随版本发布，将入 `0.14.0`）
- **动机**：`SymbolIndexStore` 为每个符号保留 demangle 出来的 `Node` **类**树，且这些树
  经全局 `NodeCache` 做 hash-consing。两件事叠加的后果是：单镜像常驻内存以数十 MB 计，
  而 `NodeCache` 是**进程级永驻**的——浏览过的镜像即使 `Storage` 被淘汰，其节点仍留在全局
  缓存里累积，无上界。RuntimeViewer 长时间浏览必然膨胀。基线量测（SwiftUI，debug）：构建期
  `phys_footprint` +266–272 MB，释放 `Storage` 后仍残留 ~92 MB，`NodeCache` 净增 55.9 万子树。
- **落地**（详见 [NodeStoreMigrationPlan.md](NodeStoreMigrationPlan.md) 的分期实施记录）：
  - **Stage 1–2**：`Storage` 改持 `NodeStore` arena（每节点 12 B 扁平缓冲，`freeze()` 后
    不可变故天然 `Sendable` 免锁）。构建扫描改为「`demangleAsNodeTransient` 造瞬态树 →
    分类逻辑原样跑在瞬态树上 → `builder.intern` 入 arena」，全程不碰 `NodeCache`；
    消费端 matcher 与 `DefinitionBuilder` 换持 `NodeReference`。
  - **Stage 3–4**：符号表压缩。`Symbol` 去掉 `nlist` existential（64 B → 32 B），
    平铺 `symbolTable` 每唯一名一行、所有索引改存 4 B 行号、`DemangledSymbol` 压到 32 B，
    pending→populate 的双索引瞬态窗口整个删除。构建期增量 272 MB → **68 MB**，
    构建耗时反而快于旧管线 14%。
  - **Stage 5a/5c**：声明模型的 `node` 字段换持 `NodeReference`；`MetadataReader` 等散点
    改用 transient demangling，全局 `NodeCache` 不再随浏览增长。
  - **审查修复批次**（2026-07-26）：`demangledNodeReference` 的 offset 判等去除（见下）、
    dyld cache 选图排序跨 cache 生效、`StructuralNodeReferenceKey` 下沉到 `MachOSymbols`
    并覆盖全部跨 store 集合、opaque 描述符查找恢复 O(1)、同一行重复入桶修复、
    `printSemantic` 栈保护统一。
- **关键决策与取舍**：
  - **分类跑在瞬态树上而非 `NodeReference` 上**：`NodeStoreBuilder` 无读访问、`freeze()`
    后不可再 intern，硬要在 arena 上分类需要重写全部分类代码；瞬态树方案让
    `processMemberSymbol` 族几乎零改动。
  - **查询 API 保留 `Node` 入参**：实参来自 `MetadataReader` 的树，键在 store 内，
    靠新增的 `NodeReference.structurallyEquals(_:)` 做零物化跨表示比较。
  - **`NodeReference` 的固有 `Hashable` 是 store identity**，这是本迁移最大的隐蔽陷阱。
    结构相等但来自不同 store 的两个键既不相等也不同哈希，于是任何跨 store 的字典/集合
    都会**静默失效**——不报错、不崩溃，只是少一个 `override` 关键字、少半个 subscript、
    多一份重复成员。`StructuralNodeReferenceKey` 是统一解药，规则已写进 AGENTS.md。
  - **`demangledNodeReference` 不比 offset**：demangle 结果只是名字的函数，而行存的是
    canonical（cache 校正后）offset、查询方带的是查询时的 offset，比较只会否决合法命中。
    dyld cache 路径下曾因此**整镜像**退化到 per-symbol mini store，既是性能问题也是上面
    那类跨 store 失效的主要来源。同一 offset 对应多个符号是正常情形（它们名字不同），
    按名字查各自命中各自的行，不受影响。
  - **`DemangledSymbol` 的单元素数组保留**：审查建议改成内联 `Symbol` 的双 case 枚举以省掉
    这次分配，实测会把每个值从 32 B 撑到 48 B——而经共享表下发的值有数十万份，得不偿失。
    结论连同 `compactValueLayouts` 的约束写进了该初始化器的文档注释。
- **验收**：`SymbolTestsCore` 快照 60/60 逐字节一致；全量单元测试 1273 tests / 244 suites
  全绿；对冻结基线 `main-27726bc` 跑三源（File / DyldCache / Image）整文件快照对比。
  RuntimeViewer 实测同负载下 `Node` 实例 110 万 → 18.4 万、进程内存 842 MB → 434 MB。
- **文档**：[NodeStoreMigrationPlan.md](NodeStoreMigrationPlan.md)、
  [DeclarationModelMemoryFootprint.md](DeclarationModelMemoryFootprint.md)、TaskReports
  [2026-07-25-node-store-override-regression-and-baselines.md](TaskReports/2026-07-25-node-store-override-regression-and-baselines.md)、
  [2026-07-25-cache-image-selection-and-rv-index-lifecycle.md](TaskReports/2026-07-25-cache-image-selection-and-rv-index-lifecycle.md)、
  [2026-07-26-node-store-review-fixes.md](TaskReports/2026-07-26-node-store-review-fixes.md)。

---

## 20. 引用存储（weak/unowned）对 existential 的宽度修复

- **时间**：2026-07-26（发布于 `0.14.0`）
- **动机**：用户实报 `SwiftUI.StyledTextResponder` 的字段偏移与反汇编不符。追查确认真值
  是反汇编的 `0x128` 而引擎算 `0x120`——**`weak`/`unowned`/`unowned(unsafe)` 的宽度被
  无条件建模为单字**，而修饰符只作用在对象引用字上：referent 若是 class-bound existential，
  见证表字照样在字段里（`weak var x: (any P)?` = 16 字节、`any P & Q` = 24，而 `AnyObject`
  与 `@objc` 协议 existential 不带 Swift 见证表 = 8）。因 `ViewResponder` 这类基类持有
  `weak var host: (any ViewGraphDelegate)?`，误差沿继承链放大到**全部子类的全部字段**。
- **落地**：
  - `StaticTypeLayoutResolver` 新增 `ReferenceStorageKind` + `referenceStorageLayout`：剥掉
    `Optional` 包装后按 referent 分派，existential 复用既有 `existentialLayout` 取容器宽度，
    普通类引用 / 类约束泛型参数维持单字；协议解析不到时抛 `unknown` 降级而非猜宽度；
  - XI 与 bitwise-takable **按「字」拆开**：引用字贡献修饰符自身的 XI（weak 0 / unowned 1 /
    unowned(unsafe) 饱和），见证表字贡献饱和值，容器取 max；takable 改由 referent 决定——
    existential 引用计数未知，`unowned`(safe) 走 unknown-refcounting 表示 ⇒ **非 takable**
    （初版按修饰符建模为 takable，被 VWT 对照测试当场抓出后改正）；
  - fixture 新增 6 个引用存储 × existential 的 struct + 一对基类/子类，`WholeTypeLayoutVsRuntimeTests`
    加 7 组参数化宽度 pin（各自与 runtime VWT 五元组交叉验证）与类级偏移 pin。
- **关键决策**：宽度不可猜——解析不到协议就降级。宽度错会**静默**推移其后所有字段（且沿
  继承链放大），比一个 `unknown` 注释危险得多。另记一条方法论：本 bug 曾被 struct XI 传播
  缺陷**反向抵消**（`data: A?` 多吃一个 tag 字节、对齐后多 8，正好补上基类少的 8），使
  `childSubgraph` 起的偏移碰巧正确——**只看某一个字段对不对不足以判断引擎正确**，必须逐
  字段对齐真值。
- **顺带发现（未修）**：嵌套声明的 `@objc` 协议其旧式 ObjC 名带父上下文
  （`_TtPO<module><parent><name>_`），`ObjCProtocolIndex` 只解析两段式故解析不到。
- **文档**：[StaticLayoutEngine.md](StaticLayoutEngine.md)「引用存储不坍缩 existential」、
  [TaskReports/2026-07-26-reference-storage-existential-width.md](TaskReports/2026-07-26-reference-storage-existential-width.md)。

---

## 20. 注释模板的命令行入口

- **时间**：2026-07-26
- **动机**：`OutputTransformer` 把 RuntimeViewer 的注释模板机制搬进库里之后，模板、token、
  预设、`applyTransformers` 接线全部齐备，但命令行只开了 `dump --enum-layout-style`
  一个五选一的口子，且 `interface` 完全没接 transformer。库支持的自定义能力，CLI 用户
  一点也用不上——既不能传自己的模板，也不能复用 RuntimeViewer 里已调好的配置。这一批
  纯补 CLI 表面，库侧不动。
- **落地**：
  - `TransformerOptionGroup`（`dump` / `interface` / `transformer config` 共享）提供三层，
    后层覆盖前层：`--transformer-config <json>`（直接解码 `Transformer.SwiftConfiguration`，
    与 RuntimeViewer 持久化格式同构，可原样复用）→ `--enum-layout-style <preset>`（整模块
    预设）→ 逐模块模板/进制选项（五个模块共 8 个模板槽位）；
  - 模板值二义消解：含 `${` 当字面模板，否则按内置模板名查（大小写/空格/连字符/下划线
    不敏感），**查不到报错而不是退化成字面模板**——不含 token 的字面模板本身没有意义，
    不值得为它牺牲 `--field-offset-template rnge` 这类拼写错误的可发现性；
  - `transformer` 子命令补发现性：`tokens`（每个模块可用的 `${token}`，enum layout 按
    策略行/case/固定字节三段分列）、`templates`（内置命名模板及展开）、`config`（把一组
    选项冻结成 JSON，复用同一个参数组）；
  - `interface` 补齐 `--emit-type-layout` / `--emit-enum-layout`（打印配置本就有这两个字段、
    静态 provider 也按需自建，只是 CLI 从没暴露）并接上 `applyTransformers`；
  - 新增 `SwiftSectionCommandTests`（`@testable import swift_section`，本仓首个 CLI 测试
    target）14 项：模板名解析、三层优先级、隐式启用、配置文件往返与错误路径。
- **关键决策**：**`isEnabled` 驱动 emit 开关**——最终配置里启用的模块自动打开它渲染的
  那类注释。此前 `--enum-layout-style compact` 不配 `--emit-enum-layout` 完全没有输出，
  用户看不出哪里错了；改后传模板即可见效果。反向不成立：`--emit-field-offsets` 不启用
  模板模块，仍走库内置渲染（内置渲染是 `detailed` 预设的字节级等价物且有单元测试保证，
  无谓换成模板路径只会引入行为漂移风险）。不传任何模板选项时配置构建返回 `nil`，调用方
  完全不碰渲染配置，默认输出逐字节不变。
- **未做**：其余四个模块没有做预设枚举（它们的命名模板清单是设置界面用的展示清单，塞进
  `--help` 会淹没其他选项，按名字取用足够）；模板里的未知 `${token}` 不校验（与库侧
  `replacingOccurrences` 行为一致，CLI 单独校验会与库分叉）；ObjC 侧模块仍在
  RuntimeViewerCore，喂完整 RV 配置时其键被忽略而非报错。
- **文档**：[CLITransformerTemplateInterface.md](CLITransformerTemplateInterface.md)、
  [TaskReports/2026-07-26-cli-transformer-template-interface.md](TaskReports/2026-07-26-cli-transformer-template-interface.md)、
  README 的 `transformer` 一节。
- **对应版本**：0.14.1。

---

## 21. 特化定义的 interface 绑定渲染恢复（leaf 迁移回归修复）

- **时间段**：2026-07-30。
- **动机**：RuntimeViewer 用户报告——特化节点（如 `RawCodable<NSVerticalDirection>`）的
  interface 正文仍是 unbound 形式（`struct RawCodable<A> where …` + `var wrappedValue: A`），
  只有 layout 注释是特化的。回溯定位到 `aa233bc`（leaf 迁移，0.12.0-beta.6 首发）：
  interface 路径不再实例化 SwiftDump dumper 后，`TypedDumper` 上的整套 metadata 驱动
  替换机制（`boundDumpedTypeNode` / `fieldDemangledTypeNode`）被绕开；plan 承认了头部
  退化但误记 "fields still substitute"（`substitutedTypeNode` 方案从未落地），且无测试
  覆盖。
- **落地**：`BoundDumpedTypeNameRenderer` 逐字下移到 `SwiftDeclarationRendering`
  （dump 路径经转发零变化）；新增 `SpecializedMetadataNodeSubstitution`（旧 `TypedDumper`
  替换成员的 `MetadataWrapper` 版镜像）；`SwiftPrinting` 在 `isSpecialized` 时头部走
  绑定名渲染 + 跳过泛型签名子句（保留 invertible 标记与 superclass 段），
  `renderModelFields` 逐字段经 runtime 替换、失败逐字段回退 unbound——与旧 dumper
  的 best-effort 契约一致。新增端到端测试钉住绑定头部 + 字段替换。
- **关键决策**：恢复 runtime 驱动方案而非改用静态节点替换——前者是重构前原始行为，且
  `A.RawValue` 这类 dependent member 由 runtime 按 witness 解析到最终具体类型，静态
  替换做不到。
- **文档**：[SpecializedInterfaceBoundRenderingRestoration.md](SpecializedInterfaceBoundRenderingRestoration.md)、
  [LeafMigrationRegressionAudit.md](LeafMigrationRegressionAudit.md)（对该重构线的
  三路全面审计：7 项存活问题清单 + 历史断裂记录 + 干净面）、
  [LeafMigrationPlan.md](LeafMigrationPlan.md)（deviations 补 Superseded/Amended 标注）、
  [TaskReports/2026-07-30-specialized-interface-bound-rendering.md](TaskReports/2026-07-30-specialized-interface-bound-rendering.md)。
- **对应版本**：0.14.1（回归区间 0.12.0-beta.6 ~ 0.14.0）。

## 22. Leaf 迁移回归的整批修复（错误契约 + 缓存 + 括号统一）

- **时间段**：2026-07-31。
- **动机**：[LeafMigrationRegressionAudit.md](LeafMigrationRegressionAudit.md) 列出的
  7 个存活问题一次修完，硬性目标是「重构后的逻辑与重构前（`aa233bc^`）一致」。根因
  归类：leaf 迁移在 SwiftPrinting 里**重写**（而非搬运）interface 渲染时，①错误处理
  契约从 `try await` 传播悄悄变成 `try?` 吞错；②配套基础设施（MPE 描述符缓存、深度
  截断 `#log`）没跟过来；③主路径被改道到 diff 渲染器的宽松原语上（文本判 payload、
  逐成员吞错），把 diff 契约带进了主路径。
- **落地**：恢复 `MultiPayloadEnumDescriptorCache`（per-image 部分 map，进
  `SwiftDeclarationRendering`，dump/interface 共享，坏 descriptor 只降级自己）；
  `storedFieldComments` / `enumCaseComments` / `renderModelFields` 全链 `throws` 化
  （幽灵空行与错误路径多余空行随之消失）；新增 `printThrowingEnumCase` 按 mangled
  name 判 payload（`case a(Void)` 恢复 `case a()`，两路拼写一致）；extension
  conformance 子句恢复 nil-塌缩/抛错-丢弃的二分语义；深度截断 `#log` 恢复（沿用旧
  subsystem/category）；SwiftDump 死代码（`mergedRecords` 一族、深度常量死副本）删除，
  钉值测试改指活值。
- **验证**：跨提交差分 harness（独立 SPM 包按 `.package(path:)` 分别指向 `aa233bc^`
  与修复后 worktree，同一二进制 dump+interface 两遍 diff）：edge 语料收敛到 0 diff，
  fixture plain 仅剩 SE-0452 有意修复的 20 行，注释块存在性 371/371 类型一致。新增
  `MultiPayloadEnumDescriptorCacheTests` 与 `EnumCaseRenderingParityTests`。
- **关键决策**：一致性优先于「更好」——审计中两处新行为 arguably 更干净（裸
  `case a`、静默吞掉悬空 conformance 子句），仍按用户要求恢复旧语义；diff 渲染器
  自己的原语契约（重构前即如此）保持不动。
- **文档**：[LeafMigrationRegressionFixes.md](LeafMigrationRegressionFixes.md)、
  [LeafMigrationRegressionAudit.md](LeafMigrationRegressionAudit.md)（状态标注）、
  [TaskReports/2026-07-31-leaf-migration-regression-fixes.md](TaskReports/2026-07-31-leaf-migration-regression-fixes.md)。
- **补记（2026-08-02，同分支）**：mangled-name gating 重新暴露了一个早于 leaf 迁移的 bug——`SwiftPrinting` 节点渲染器不认识 kind-9（accessor-function）symbolic reference（`~Copyable` 泛型 + 向后部署时编译器嵌 accessor thunk 指针而非类型名），payload 渲染为空串后输出非法的 `case type()`。修复：`NodePrintable` 补兜底文案（与 Demangling `NodePrinter` 逐字一致）、payload gating 改读索引期捕获的 `FieldFlags.hasMangledTypeName`、两路各加「渲染为空则裸 case」防护网；Testing.framework A/B 仅三行变化（两个枚举 case + 一个同源的存储字段悬空冒号 `var _storage: `）且与 dump 拼写逐字一致。随后与重构前基线（`a583aa8`，对齐本地依赖与同一 fixture）做全量 A/B：dump 两语料 0 diff，interface 差异恰为 kind-9 修复（3 处）+ SE-0452 integer 节点修复（6 处），无未解释差异。fixture 补上 `AccessorFunctionReferences` 命名空间（走 always-noncopyable 字段的 capability-check 路径，部署目标无关），快照经偏移归一化保持重建稳定。机理与后续两层（进程内真解析、离线符号表还原）记录在 [AccessorFunctionReferenceRendering.md](AccessorFunctionReferenceRendering.md)。
- **对应版本**：0.14.1（回归区间 0.12.0-beta.6 ~ 0.14.0）。

---

## 23. 审查清单逐条复现，修掉线程跳转与符号表钉住

- **时间段**：2026-08-02。
- **动机**：[2026-07-31 审查报告](Reviews/2026-07-31-node-store-migration-review.md)留下 17 条待处理项，全部由多智能体审查归并得出，**没有一条做过实测**，且报告自己已经承认对唯一量化过的那条判断错了量级。这一轮的目标不是修完 17 条，而是把每条的真伪与量级钉死，让后续投入落在真问题上；只有性能第一条直接修。
- **落地**：两处修复 + 一轮全清单实测。
  - `SymbolIndexStore.buildStorageImpl` 的符号 sweep 包进 `StackSafeExecutor.withLargeStack`（函数体移入 `buildStorageSweep`，外层留薄壳）。`withLargeStack` 的收益是 `(批内调用次数 − 1) × 单次跳转成本`，所以必须包住循环——包住单次调用净收益为零，这也是为什么 `printSemantic` 里**不能**加。
  - 新增 `DemangledSymbol.detachedFromSharedTable()`，在存入声明模型的六处调用（`DefinitionBuilder` 的四个构造点 + `TypeDefinition` 的 `deallocatorSymbol` / `destructorSymbol`）。查询路径不动：共享 `[Symbol]` 表对「吐几十万个值随即丢弃」仍是正确取舍，问题只在存下来长期存活的那几千个。公开 API 只增不改。
- **关键决策**：
  - **打印路径的跳转重新定性为上游刻意交易，不修**。查 `swift-demangling` 历史发现 `0.4.3` 的 `NodePrinter.printRoot` 完全没有栈保护（深树在 512 KB worker 上会崩），`7b86137` 把两个公开打印入口强制过 executor 正是为此，且同批给了 `withLargeStack` 作为摊销手段。报告建议的「恢复内联调用」不可行且不应做。
  - **detach 选构造点而非改 `init`**。后者要把 `@MemberwiseInit(.public)` 换成手写 init，而那是公开 API，签名写错会让仓库外调用方编译失败；构造点只有六处且有回归测试守护。
  - **三条判断被实测推翻**：失败名重试的危害在重复计算而非锁争用（8 线程争用 1.97x，无锁路径本身 1.67x）；dyld 全遍历不是退化而是本分支 `7e5dfcc` / `cfe40f8` 正确性修复的代价；`materialize` 占导出总时长仅 0.8%，不构成性能问题。
- **验证**：`swift test --skip IntegrationTests` 1304 项全绿。关键实测（SwiftUI iOS 18.5，185,988 符号行）：build sweep 10 万符号 1317 ms → 701 ms（1.88x）；符号表钉住从约 21 MB 降到约 2 MB（9,872 个存活值只引用 9,506 行，占表 5.1%）；`memberSymbols` 桶 99.60% 只有 1 个元素，坐实台账第 5 条「机制成立但量级可忽略」。新增回归测试 `SymbolTableRetentionTests`，修复前失败（530 个存储符号全部持有 9,348 行共享表）、修复后通过。
- **文档**：[TaskReports/2026-08-02-review-reproduction-and-retention-fix.md](TaskReports/2026-08-02-review-reproduction-and-retention-fix.md)、[Reviews/2026-07-31-node-store-migration-review.md](Reviews/2026-07-31-node-store-migration-review.md)（新增第三节实测复现，各条定性按实测更新），`AGENTS.md` 符号索引段落补入「存进声明模型的 `DemangledSymbol` 必须先 detach」硬规则。
- **对应版本**：0.14.0 之后未发布区间。注意 `Symbol` 删除公开成员（`nlist` 属性、`init(offset:name:nlist:)`）尚未升版本、未写 changelog，发布前必须补。

---

## 24. 性能批次：失败名裁决、名字去重缓存、dump 路径引用化

- **时间段**：2026-08-03。
- **动机**：[2026-08-02 审查记录](Reviews/2026-08-02-node-store-migration-pr97-review.md)与既有台账合并后剩 19 条待处理，其中「立即可修」与「中等重构」两组获批同批落地；本批延续第 23 节的纪律——先测后修，测出不值得的就裁决留档而不是硬改。
- **落地**：
  - **失败名裁决**（`SymbolIndexStore`）：`demangledNodeReference` 对表内 demangle 失败的名字直接以 sweep 裁决回答 `nil`（`NodeStoreBuilder.demangle` 与 sweep 用同一个 demangler，拒绝集一致）；`lateDemangledNode` 改锁外 demangle + 锁内 insert-if-absent，拒绝结果作为 `nil` 裁决缓存。三条新回归测试钉住（其中缓存断言在修复前红）。
  - **`InternedNodeReferenceCache`**（`MachOSymbols` 新类型）：`NodeReference(interning:)` 的结构去重层，镜像键 + 进程键双作用域，25 处名字构造点全部改走缓存；`SwiftDeclarationIndexer` 清理与内存压力驱逐接通。fixture 实测驻留 mini store 730 → 471（= 结构唯一数），字节 −32%，重复名恢复 `store ===` 快路径。原「每镜像共用 builder」修法被实测推翻（freeze 前无法发引用，调用流即用即取），故改缓存形态。
  - **dump 路径引用化**：`ClassDumper` / `ProtocolDumper` / `ProtocolConformanceDumper` 五处 `demangleSymbol` 调用点迁 `demangleSymbolReference`，visited 集合与 `distributedFunctionNodes` 换 `StructuralNodeReferenceKey`（每 thunk 省一次 materialize）；`MetadataReader.demangleSymbol` 保留契约但包内热调用方清零。
  - **`indexExtensions` 恢复 `await` + 依赖升 0.5.1**：当日早间的「不修」裁决被上游动作推翻——0.5.1（`f913742`）把 print 便利方法整体迁到 `DemanglingNode` 并补 async 变体（挂起 + 大栈），对 `NodeReference` 直接可用，一行恢复 main 的任务挂起语义；具体同步 `print` 同时被上游删除，async 上下文由编译器强制 `await`（dump 路径三处一并加上）。依赖要求升至 `from: "0.5.1"`。remangle 桥接与 `structuralHash` 分配两条随升级按上游设计终审关闭（[ReviewAdjudications.md](ReviewAdjudications.md) A1/A2）。
- **关键决策**：
  - **打印器每成员 materialize 裁决为暂不修**：临时计量显示其只占打印墙钟 1.18%（fixture 全量导出 1313 次共 32.6 ms），根治需 1700 行打印栈泛型化 + 3 处节点合成重设计，投入产出不成比例；数据与重开条件留档在审查记录。
  - 快照套件（SwiftInterfaceTests 53 项含逐字节 interface 快照、SwiftDumpTests）全绿，输出零变化是本批的硬约束。
- **关联文档**：[TaskReports/2026-08-03-performance-batch-fixes.md](TaskReports/2026-08-03-performance-batch-fixes.md)、台账第 9/10 条闭环与第 4/7 条上游状态核对、AGENTS.md「Symbol indexing」段同步。
- **对应版本**：0.14.0 之后未发布区间（`feature/node-store-migration` 分支）。

---

## 25. 系统框架渲染 A/B 验证：78 对零差异 + 流程固化

- **时间段**：2026-08-03（紧接第 24 节的性能批次）。
- **动机**：性能批次落地后，用真实 OS 框架对 `feature/node-store-migration` 做全面的输出对等验证——fixture 快照覆盖构造形态，但覆盖不了 10 万行级输出规模、iOS 15 时代的历史 metadata 与三种 reader 路径的全量组合；维护者随后要求把这套测试固化为「大重构必跑」的流程。
- **落地**：
  - **验证结果**：main ↔ feature 双侧 release CLI + `RenderingVerificationTests` harness，SwiftUI / SwiftUICore / SwiftData / Combine / ActivityKit / WidgetKit 六框架，三部分共 **78 对输出全部逐字节一致**——DyldCache（macOS 26.5.2 + 15.5 归档 cache，24 对）、MachOFile（iOS 15.5 / 18.5 / 26.5 模拟器 runtime，30 对）、MachOImage（当前系统 in-process + 当前 cache 文件，全选项，24 对）。附带 fixture（SymbolTestsCore）smoke 亦一致。
  - **流程固化**：新增 [`Scripts/run-rendering-ab-verification.py`](../../Scripts/run-rendering-ab-verification.py)（自动构建双侧、三部分渲染、逐对 diff、差异非零退出；归档 cache 缺失回退当前系统 cache，指定模拟器缺失回退现有 runtime）与流程文档 [SystemFrameworkRenderingVerification.md](SystemFrameworkRenderingVerification.md)；AGENTS.md 增设「大重构后必跑」规则，并把 `RenderingVerificationTests` 登记为 IntegrationTests 禁跑规则的唯一例外。
- **关键决策**：cache 镜像一律 `-p` 全路径（iOSSupport 副本消歧）；模拟器一律 `-a arm64`（15.5/18.5 为 fat 二进制）；MachOImage 双侧必须同一次开机会话（memberAddress 依赖 per-boot cache slide）；interface 输出走 `-o` 使时间戳日志与被比对内容分离。
- **关联文档**：[SystemFrameworkRenderingVerification.md](SystemFrameworkRenderingVerification.md)、[TaskReports/2026-08-03-system-framework-rendering-ab.md](TaskReports/2026-08-03-system-framework-rendering-ab.md)。
- **对应版本**：`0.16.0`（`feature/node-store-migration` → `next` 合并批次）。

---

## 26. 旧格式 bind 支持：LC_DYLD_INFO opcode 回退 + interface 逐项降级

- **时间段**：2026-08-03（第 25 节 A/B 验证的直接产出）。
- **动机**：A/B 验证发现 iOS 15.5 模拟器框架的 interface 输出只剩全局函数（三框架、数百条 `offsetOutOfBounds`），dump 却正常。根因两层：`resolveBind(fileOffset:)` 只认 chained fixups，旧格式（部署目标 < macOS 12 / iOS 16 的 `LC_DYLD_INFO_ONLY`）二进制的外部引用全部按裸指针误读；`printRoot` 的块级 catch 把单类型打印失败放大成全部类型消失。
- **落地**：
  - `MachOExtensions/MachOFile+.swift`：chained fixups 缺席时按 dyld 状态机解释 `bindOperations` / `weakBindOperations` opcode 流，惰性构建「文件偏移 → 符号名」索引（arm64e threaded 旧格式不索引、lazy 流不索引）。
  - `SwiftInterface/SwiftInterfaceBuilder.swift` + `SwiftPrinting/SwiftDeclarationPrinter.swift`：printRoot 四个块与 printThrowingProtocol 的 default-implementation extensions 块全部改为逐项 `printCatchedThrowing`——单个定义抛错只丢它自己。
  - 新增 `LegacyDyldInfoBindTests`（fixture 用 `swiftc -target arm64-apple-macosx11.0` 在测试内即时编译强制旧格式；红 7 → 仅 fix 2 剩 4 → 双修复全绿的阶梯实测留档）。
- **效果**：iOS 15.5 模拟器 interface：Combine 10 → 6907 行、WidgetKit 17 → 2795 行、SwiftUI 139 → 81157 行，解析错误全部归零（SwiftUI 7616 个 conformance 全数解析）；全量 1315 测试 / 250 套件绿，现代二进制快照逐字节不变。旧格式输入的 interface 输出自此与 main 合理不一致（feature 更完整），main 合并后恢复对等。
- **关联文档**：[TaskReports/2026-08-03-legacy-dyld-info-bind-support.md](TaskReports/2026-08-03-legacy-dyld-info-bind-support.md)（含完整的无调试器调试方法学 walkthrough）、[SystemFrameworkRenderingVerification.md](SystemFrameworkRenderingVerification.md)。
- **对应版本**：`0.16.0`（`feature/node-store-migration` → `next` 合并批次）。

---

## 27. SwiftLayout 系统框架保真度普查 + foreign struct / ObjC 滑动两批修复

- **时间段**：2026-08-04。
- **动机**：SwiftLayout 此前的 5 框架普查只度量**解析率**（不降级），从未对真实系统框架做
  **正确率**对拍（fixture 之外一个错而自信的偏移不会被发现）。本批对当前 dyld shared cache
  的 SwiftUICore + SwiftUI + SwiftData 共 **6246 个非泛型 struct/class** 做静态引擎
  （离线 MachOFile + 依赖闭包）vs 运行时真值（唯一权威）的全量对拍。
- **普查方法要点**：struct 真值 = metadata accessor 的 field-offset vector + VWT；class
  真值 = **realize 之后**的 ObjC runtime `ivar_getOffset`（首版直接读 metadata 向量得到
  101 个假不一致——未 realize 的 ObjC 祖先类躺着编译期未滑动的向量、resilient 父类向量
  读不出来，是取真值的方法错，不是引擎错）。零尺寸字段的 offset 约定差异（引擎按
  IRGen 报 0，运行时布局报累加器位置）单独归类，无存储意义。
- **普查结果**：完全解析率 99.95%；真实不一致归结为 4 个根因——① foreign（C-imported）
  struct 顶层布局无 builtin 防护（本批修复）；② ObjC 祖先链的类字段起点未按 objc
  `moveIvars` 滑动语义计算（3 个类，各错 4–8 字节，本批第二批修复）；③ 预特化泛型
  multi-payload enum 实为编译期 spare-bits 布局，引擎按运行时 tagged 公式多算 1 字节
  （`Dictionary` 迭代器一族 2 型——**已登记为已知偏差与后续硬骨头**，见
  [StaticLayoutEngine.md](StaticLayoutEngine.md) 的「后续工作」）；④ 零尺寸字段约定
  差异（10 型，无害）。
- **落地修复（②，同日第二批）**：类字段起点改为「本类 `class_ro_t.instanceStart` + objc `moveIvars` 滑动」精确模型——`ObjCClassIndex` 新增 Swift 类自身 `instanceStart` 索引（`_TtC…` 名 demangle 建 key；classlist 成员资格即「静态发射」判据，泛型/singleton 类缺席、维持原 Swift-runtime 规则），`classFieldStartOffset` 在 resolver/calculator 两个入口接入（滑动量按本类字段最大对齐取整）。dyld cache 镜像的盘上 `instanceStart` 是预滑终值，直接命中；fixture 无漂移场景 diff=0 逐字节不变。语义对照 `Metadata.cpp` `initClassFieldOffsetVector` 与 objc4 `moveIvars` 双向核实。普查复跑偏移不一致 3→0。测试：`ObjCAncestorSlideLayoutTests`（fixture 索引守卫 + dyld cache SwiftUI 真实漂移端到端 vs realize 后 `ivar_getOffset`）。
- **落地修复（①）**：`StaticLayoutCalculator` 顶层 struct 路径（`fieldLayout(of:)` /
  `typeLayout(ofStruct:)`）对 `hasForeignMetadataInitialization` 描述符用 `__swift5_builtin`
  记录交叉校验：结构化累加与 builtin 一致则保留逐字段结果（字段记录完整的 C struct 本就
  正确），不一致（C bitfield / 无字段记录）则逐字段降级为新 reason
  `.foreignTypeFieldOffsetsUnavailable`、整型取 builtin。此前 builtin 查表只在字段类型
  解析路径上，顶层枚举 `__C` 描述符（全量 dump / 普查）会算出 `__C.Decimal._mantissa@0`
  （真值 4）、`__C.PathData` size 0（真值 96）这类自信错值。修复后普查复跑：`__C` 类
  不一致全部清零（偏移不一致 5→3，整型不一致 20→6，余项均属 ②③）。
- **关键决策**：「交叉校验、一致才信」而非「foreign 一律降级」——`__C.RBColor` 等字段
  记录完整的 C struct 结构化累加本就正确，保留其逐字段偏移；无 builtin 记录时无从校验，
  维持现状（文档记为已知限制）。
- **文档**：[StaticLayoutEngine.md](StaticLayoutEngine.md)（新增 pitfall 条目 + 测试清单）、
  [TaskReports/2026-08-04-foreign-struct-top-level-layout.md](TaskReports/2026-08-04-foreign-struct-top-level-layout.md)
  （含 ②③④ 的完整裁决记录与普查 harness 说明）。
- **对应版本**：`0.15.0`（main，0.14.1 之后）。

---

## 28. 泛型 fixed MPE 的 spare-bits 布局：错误模型修正 + 普查整型偏差清零

- **时间段**：2026-08-05。
- **动机**：第 27 节留档的硬骨头 ③——`Dictionary` 迭代器一族（`AttributedString.Keys.SetIterator` /
  `SpatialEventCollection.Iterator`）真值 40/40/XI 126，引擎按「泛型 MPE 恒 tagged」算
  41/48/254。当时定性为「编译器预特化 metadata 按编译期 spare-bits 布局」。
- **定性修正（实验推翻旧结论）**：用探针二进制里全新定义的参数类型实例化
  `Dictionary<FreshKey, FreshValue>.Iterator`，读运行时 VWT 仍是 40/40/126，且 metadata
  位于 runtime 的 `InitialAllocationPool`——**与预特化无关**。真实机制：**布局与实参无关**的
  泛型 MPE 由编译器静态布局（spare-bits 策略），完整 VWT 烘焙进 generic metadata pattern，
  运行时完成函数从不重算；`swift_initEnumMetadataMultiPayload`（纯 tagged）只对**布局依赖
  实参**的 MPE 运行。且编译器把裁决写进了二进制：`GenReflection.cpp` 只为
  `!needsPayloadSizeInMetadata()`（静态 fixed）的 MPE 发射 `__swift5_builtin` +
  `__swift5_mpenum` 记录，`!AllowFixedLayoutOptimizations` 时编译器自己也清空 spare bits
  退回与 runtime 一致的 tagged 布局（GenEnum.cpp:7192）——**「记录存在 ⇔ spare-bits/fixed」
  在构造上精确**。5 个 OS 镜像实测：记录 typeref 全部 demangle 为无参数 nominal 名（与
  `BuiltinTypeLayoutIndex` 现有 key 一致），零 bound-concrete 实例化记录。
- **落地修复（SwiftLayout，约 20 行）**：放开 `EnumLayoutBridge` 两道基于错误模型的门——
  builtin 查表的 `environment.isEmpty`（实例化/未特化泛型 enum 节点照常查剥参数 key）与
  `multiPayloadEnumLayout` / `enumCaseLayoutResult` 的 `!descriptor.isGeneric`（只按
  `usesPayloadSpareBits` 分流）；`compute()` 补查**定义镜像**的 builtin 索引（enum 记录按
  声明模块发射，跨镜像 + mask>16k 边角随之闭合）；`BuiltinTypeLayoutIndex` 防御性跳过
  bound-concrete 实例化记录。
- **验证**：新 `GenericSpareBitsEnumLayoutTests` 修复前红（fixture `SpareBitsVariantEnum`
  24/24/XI 125 vs 引擎 25/32/253；OS 端到端 40/40/126 vs 41/48/254）修复后绿；fixture 新增
  `Dictionary.Iterator._Variant` 形态类型族；SwiftUI 全量 dump before/after 对拍：117 行
  diff 全部是 enum-layout 注释、恰好 4 个受益枚举（`NSHostingView.AllowAutomationElementsState`、
  `AnimatedValueState<A>` 一族），声明本体零变化；普查复跑整型偏差清零。顺带修
  `MultiPayloadEnumStructuralTests` 既有缺陷：遍历未过滤泛型描述符，第一个空环境可解析的
  泛型 MPE（新 fixture 类型）会让它对泛型 enum 无参调 accessor 而 SIGSEGV。
- **关键决策**：判据用「编译器记录的存在性」而非结构化推导 fixedness——后者需要重放
  resilience 语义（`layoutScope`），二进制里读不到 `@frozen`，必然出启发式误差；记录存在性
  是编译器原话、零启发式，且索引早已收录，修复只是放行。
- **文档**：[StaticLayoutEngine.md](StaticLayoutEngine.md)（核心算法 / pitfall / 已知偏差表 /
  后续工作四处改写，硬骨头条目标记已解决）、AGENTS.md（`EnumLayoutBridge` 条目重写）、
  [TaskReports/2026-08-05-generic-fixed-mpe-spare-bits.md](TaskReports/2026-08-05-generic-fixed-mpe-spare-bits.md)。
- **对应版本**：`0.15.0`（main，0.14.1 之后，紧接第 27 节）。

## 29. 嵌套字段偏移展开的环守卫（indirect case 不下钻 + 路径环检测）

- **时间段**：2026-08-06。
- **动机**：RuntimeViewer 对 Xcode 的 `DVTIconKit` 生成 Swift interface 时"死循环"，
  日志刷 `walkNestedExpandedFieldOffsets reached … depth limit 16` 千余条仍在增长，
  约 20 条线程堵在 demangle 上。诊断结论：不是死循环，是**有环类型图上的指数级路径
  枚举**——深度上限约束"走多深"，而环让"有多少条路径"爆炸，两者管的不是一回事。
- **落地**：两条独立实现各加两道守卫。①`indirect` case 的 payload 是堆 box 指针，
  声明类型不布置在该偏移上，因此报告该 case 但不下钻（与 class 引用同等对待）——这也
  是值类型字段图唯一可能成环的地方，是实际消除爆炸的那道；②**路径作用域**的已打开
  类型集合（运行时按 `ObjectIdentifier(metatype)`，静态按打印类型名，以区分
  `Box<Int>`/`Box<String>`），作为解析误判造成假环的纵深防御。深度上限保留，继续兜
  "无环但很深"。落在 `SwiftDeclarationRendering.RuntimeFieldLayoutBackend` 与
  `SwiftLayout.NestedFieldOffsetTree`。
- **关键决策**：环检测按路径而非全局——同一类型经**不同字段**到达时两处都必须完整
  展开（`String` 挂在两个属性下是两棵真实子树），全局 visited 会让输出残缺。
- **验证**：新增 fixture `RecursiveIndirectFieldLayout`（复刻 `DVTIconKit` 形状：struct
  ↔ 逐 case `indirect` 的泛型 enum，外加无环三层深的对照）与两个回归套件（运行时/静态
  各 4 个测试）。修复前实测 8 个测试 6 个失败、925 个 issue、运行时路径展开 892 行，
  失败信息直接打印出那条环；修复后 8/8 通过，全量套件（`--skip IntegrationTests`）绿。
  fixture 变更按既定流程重生成 ABI baseline（59 文件，纯 `descriptorOffset` 漂移）。
- **合入**：开发基线为 `3396cfd`，完成后 rebase 到 `main`（`4eeb3b4`）——源码与文档干净
  合并，冲突仅在 59 个 baseline（重新生成而非手工调和）。此步暴露一个必要前置：`main`
  依赖 node-store 迁移引入的 `NodeReference`，本地 swift-demangling 停在 `04c959b` 时
  `main` 编译不过、`regen-baselines` 失败，故把本地 swift-demangling fast-forward 到
  `main`（`985c9b7`）。副作用：RuntimeViewer 的 Debug workspace 共用该 checkout，其依赖
  随之前移（这本就是与本仓库 `main` 自洽的组合）。
- **历史查证**：同一类问题 2026-05-16 在 **SwiftInterface 打印路径**上修过（DAG 被当树
  展开，394,062 次节点访问），当时报告已明确写下"Apple-style MaxDepth 单一兜底对本类
  爆炸无效"；三周后的 PR #88（2026-06-10）动了本次这段代码，却只把硬编码 `16` 抽成常量、
  加 `os_log`、加钉值测试——**把深度上限诊断化了，没有把五月的结论横移过来**。所以本次
  不是回归，是教训没有跨路径传播。
- **横向排查**：全库读 enum payload record 处逐一核对，`EnumLayoutBridge`(185/250)、
  `enumPayloadSize`、`enumPayloadExtraInhabitantCount` 均已正确处理 `isIndirectCase`，
  遗漏仅本次两处；`SwiftSpecialization.deriveNestedSpecializedTypeChildren` 虽同为
  `depth < 16`，遍历的是嵌套类型**声明**树（天然无环），不属同类，不改。
- **文档**：[NestedFieldOffsetCycleGuard.md](NestedFieldOffsetCycleGuard.md)、
  [TaskReports/2026-08-06-nested-field-offset-cycle-guard.md](TaskReports/2026-08-06-nested-field-offset-cycle-guard.md)。
- **对应版本**：`0.15.0`（main，0.14.1 之后，紧接第 28 节）。

---

## 30. main 退回 0.14.1 基线：node-store 合并撤出，四个 SwiftLayout 修复重新接线

- **时间段**：2026-08-06。
- **动机**：维护者判断 PR #97（`feature/node-store-migration`，2026-08-04 合入）进 main
  过早，要求 main 回到 `0.14.1` 发布点，同时**保留**合并之后落在 main 上的四个
  SwiftLayout / rendering 修复（即本文第 27–29 节），node-store 的工作整体退回 feature
  分支等待合适时机。
- **落地**：main 由 `621f6fa` 重写为 `3396cfd`（tag `0.14.1`）+ 四次 cherry-pick。
  `Package.swift` 随之退回 `swift-demangling` 的 `0.4.5 ..< 0.5.0` pin（0.5.x 重塑了
  `NodePrinterTarget`、删除了 `Node: Codable`，是本次回退唯一的硬耦合点），
  `MachOSymbolsTests` 与三处 target 依赖一并回退。
- **关键决策**：
  - **选 cherry-pick 重写而非 `git revert -m 1`**。revert 会在历史里留下「这些改动已被
    处理过」的记录，将来把 feature 分支合回 main 时 Git 不再带回那些代码，必须先
    revert the revert；而 node-store 明确是要回来的。重写后两个分支之间重新有完整
    diff，重开 PR 即可。
  - **动手前用 `git merge-tree --write-tree` 只读预演两条路径**，在不碰工作区的前提下
    确认「代码文件全自动合并、唯一冲突是 `ProjectEvolutionLog.md`」，把最大的不确定性
    前置消解。
  - **四个修复与 node-store 无源码耦合**这一判断先由 diff 扫描得出（无一处引用
    `NodeReference` / `demangleAsNodeTransient` / `NodeStore` 等新 API），再由 0.4.5
    依赖下的全量构建 0 错误 0 警告证实。
  - **数据安全靠三重保险**：`backup/main-before-0.14.1-rewind` 分支 + 同名带日期 tag
    （本地与 origin 双份）+ `feature/node-store-migration` 保持在 `621f6fa` 不动。
    重写前先备份、先推远程，再动分支。
  - **历史叙述不改写**：各 TaskReport 正文里对旧 SHA 的引用（如「rebase 到 main
    （`4eeb3b4`）」）保留原貌——那是对当时事实的记录；旧 SHA 一律可通过备份分支解析。
    只有「对应版本」这类元数据字段改为不依赖 SHA 的表述。
- **影响面**：回退期间 node-store 分支带来的能力（符号索引 NodeStore 化、性能批次、
  旧格式 `LC_DYLD_INFO` bind 支持、系统框架渲染 A/B 验证流程与其「大重构必跑」规则）
  不在 main 上。本文的节号在回退期间也顺延过一轮（node-store 的第 23–26 节移出 main 后，
  原第 27–29 节临时占用了 23–25）。
- **后续（同日）**：`feature/node-store-migration` 随即以
  `git rebase --onto main 439ecca f31711c` 落到重写后的 main 上——36 个提交线性重放，
  天然排除四个已 cherry-pick 的修复（它们在 `f31711c` 之上），全程唯一冲突是
  `Package.swift` 里 swift-demangling 的 pin 之争（取 node-store 侧，终态回到
  `from: "0.5.1"`）。本文按编年顺序恢复原样：node-store 四节回到 23–26（工作时间
  08-02~08-03），SwiftLayout 三节回到它们原本的 27–29（08-04~08-06），本节顺延为
  第 30 节。此后重新合入 main 时，本文这 30 节不再需要重新编号。
- **后续（2026-08-07）**：main 上又落了一个批次（class / static 成员关键字还原），
  分支再次 rebase 到 main。这次的冲突面比上次小得多：代码只有 `SwiftDeclarationPrinter`
  的三个成员打印入口（main 加 `isClassMember:` 参数、本分支把 `node` 换成
  `node.materialize()`，两侧叠加即可），文档是 `Documentations/README.md` 的索引表
  与本文——main 的新批次作为**第 31 节**接在本节之后，既有 30 节的编号一个没动，
  上一条「不再需要重新编号」的承诺因此只对**本分支自己的节**成立：main 每落一个
  批次，本文末尾就要接一节新的，这是编年账本的常态，不是重新编号。
- **文档**：[TaskReports/2026-08-06-main-rewind-onto-0.14.1.md](TaskReports/2026-08-06-main-rewind-onto-0.14.1.md)。
- **对应版本**：`0.15.0`（0.14.1 与该 tag 之间只有第 27–29、31 节的四个修复批次）。

---

## 31. class / static 成员关键字的还原（vtable method descriptor 判据）

- **时间段**：2026-08-07。
- **动机**：interface 输出把所有类型级成员渲染成 `static`，源码里的 `class func` /
  `class var` 无法还原；更严重的是存在非法 Swift 语法 `override static`（`static`
  不可 override）——iOS 18.5 SwiftUI 里 19 处，项目自己的 interface 快照基线里 2 处。
- **关键决策**：
  - **判据用正向的 method descriptor 存在性**，不推断 final：class 里的 `static`
    成员被编译器隐式推成 final、不进 vtable；`class` 成员非 final、有 method
    descriptor。ABI 里没有任何 final 位（`ClassFlags` / descriptor flags /
    `class_ro_t` 三处查证），但这个判据不需要它。
  - **用 `methodDescriptor` 而非 `vtableOffset`**：后者对部分 override 成员解析
    失败（父类 vtable 查不到槽位）而前者始终在。
  - **无法识别的四类保守输出 `static`**（`final class func`、final class 里的
    `class func`、extension 里的 `class func`、`@objc dynamic class func`）——它们
    在 ABI 上与 `static` 完全一致，且 `static` 与 `final class` 语义等价，不产生
    错误代码。
  - **dump 的 override table 行保留 demangler 的 `static` 前缀**：那是对符号的
    忠实还原（与 `swift-demangle` 一致），不是 interface 语法，不篡改。
- **落地模块**：`SwiftDeclaration`（`isClassMember` / `hasVTableAccessor` 计算
  属性）、`SwiftPrinting`（三个 node printer 的 `isClassMember` 参数 +
  `SwiftDeclarationPrinter` 接线）、`SwiftDump`（`ClassDumper` vtable 段落
  关键字）；interface / diff / dump 三路全覆盖，无新解析。
- **文档**：[ClassMemberKeywordRecovery.md](ClassMemberKeywordRecovery.md)、
  [TaskReports/2026-08-07-class-member-keyword-recovery.md](TaskReports/2026-08-07-class-member-keyword-recovery.md)。
- **对应版本**：`0.16.0`。

---

## 32. 内存图驱动的 NodeStore 驻留收口：容量预留 + 残余 cached demangle 清零

- **时间段**：2026-08-08。
- **动机**：RuntimeViewer 索引五个系统镜像（Foundation + libswiftCore + AppKit + SwiftUI + SwiftUICore）后的 memory graph 显示存活 `Node` 208,809 个、`NodeStore` 14,451 个；swift-demangling 侧会话定位来源后转来三项计划，本批落地其中两项，第三项显式等待上游。
- **落地**：
  - `SymbolIndexStore` 主 sweep 的 `NodeStoreBuilder` 构造后一行 `reserveCapacity(expectedSymbolCount: totalSymbolCount)`（上游提案 0009 API），消掉构建期缓冲增长拷贝与冷启动 footprint 尖峰（上游实测减半）；预留 growing-only 且不改变 interning 结果。
  - 最后两处带全局缓存的 `demangleAsNode` 转 `demangleAsNodeTransient`：`SwiftLayout.ObjCClassIndex`（取限定名字符串即弃树）与 `SwiftDeclarationRendering.SpecializedMetadataNodeSubstitution`（渲染即弃）。至此 Sources 下 cached `demangleAsNode(` 清零，Stage 5c 收口补全。
- **关键决策**：三条「每树/每类型/每晚到名字铸小 store」的流水线（`InternedNodeReferenceCache`、`TypeDefinition` 字段树批量 store、`lateDemangledNode`）**不动**——它们是对上游「builder 一次性 freeze」缺口的正确规避，等 swift-demangling 提案 0010（`SharedNodeStore`，Draft）落地后统一汇入每镜像共享 store。
- **文档**：[NodeStoreMigrationPlan.md](NodeStoreMigrationPlan.md)「内存图驱动的驻留收口（2026-08-08）」一节；AGENTS.md Stage 5c 站点清单同步。
- **补记（2026-08-08 同日，第三项落地）**：上游 0010（`SharedNodeStore`）当日 Implemented，本仓库迁移设计（[SharedNodeStoreMigration.md](SharedNodeStoreMigration.md)）经批准后同日实施：`InternedNodeReferenceCache` 退役哈希桶层、外壳换持每 scope 一个 `SharedNodeStore`（31 个调用点零波及）；`TypeDefinition.index` 字段树两阶段收敛为直接 intern 进镜像 store（去重范围从单类型扩到全镜像）；`lateDemangledNode` 换 `Storage` 自持的 side store、「loser 弃店」删除。全量 1337 tests 全绿且与迁移前同数，缓存与 late-path 的八条行为测试未改一行原样通过。用户裁决豁免「上游先 push」前置条件（无 sibling 环境在上游 push 前不可构建，知情接受）。RV 五镜像 memory graph 实景复测闭环：`NodeStore` 实例 **14,451 → 15（−99.9%）**，存活 `Node` 208,809 → 207,489（预期内小降），数字已回填上游 0010 决策日志。
- **对应版本**：`0.16.0`（`feature/node-store-migration` 分支）。

---

## 33. MetadataReaderCache 清退：残留 class Node 树的持有主体换持 NodeReference

- **时间段**：2026-08-08（第 32 节同日的后续）。
- **动机**：`SharedNodeStore` 迁移后 RV 五镜像复测显示存活 class `Node` 几乎未动（207,489），归因约 89%（~18.4 万棵树）被 `MetadataReaderCache.Storage` 的三张字典永久持有——NodeStore 体系之前的旧式缓存，private 单例、只进不出、零跨树共享。用户经 swift-demangling 会话下达清退指示。
- **落地**：三张字典载荷换 `NodeReference`（树体 intern 进 `InternedNodeReferenceCache` 的镜像/进程作用域 store，与声明模型的同批树直接去重共享），hit 路径 `materialize()` 重建独立树，公开 API 与 Sources 内 103 处调用点零改动；新增 `MetadataReader.removeCache(for:)` 接进 `SwiftDeclarationIndexer.deinit`，关掉「只进不出」。
- **关键决策**：换后端而非彻底删除（字典 memo 的 demangle 工作有 103 处调用点反复命中，删除必致 CPU 回归且内存不多赚）；对面「`MultiPayloadEnumDescriptorCache` 必须同批改键」的判断经核实不成立（class `Node` 的 `==`/`hash` 是结构语义，实例身份只是快路径），该缓存保留原样。
- **验证**：全量 1337 tests 同数全绿；渲染 A/B 96 对逐字节一致（三 reader 路径 × dump/interface）；性能持平（72 对场景总耗时 ±0.2%，受控交错测量中位 71.3s vs 70.9s）；RV 五镜像 memory graph 实景复测存活 class `Node` **207,489 → 44（−99.98%）**、`NodeStore` 持平 15——远低于方案预期 ≲23k 的原因（跨测量上下文相减的假象人口、两个预期残留源在索引负载下不运行）记录于设计文档。
- **附带发现**：本地 sibling 依赖生效需「兄弟目录存在 + `USING_LOCAL_DEPENDENCIES=1`」双条件，旧 scratch 的 manifest 求值缓存会掩盖后者——已补进 AGENTS.md 环境漂移检查第 2 条。
- **文档**：[MetadataReaderCacheRetirement.md](MetadataReaderCacheRetirement.md)、[TaskReports/2026-08-08-metadata-reader-cache-retirement.md](TaskReports/2026-08-08-metadata-reader-cache-retirement.md)；[DeclarationModelMemoryFootprint.md](DeclarationModelMemoryFootprint.md) 后记标注该项结论失效。
- **对应版本**：`0.16.0`（`feature/node-store-migration` 分支）。

---

## 34. SymbolIndexStore 符号名 offset 化：驻留字符串换字符串表引用（evolution 提案 0001）

- **时间段**：2026-08-08（第 33 节同日的后续；本仓库 Evolution 提案制的首个提案）。
- **动机**：RV 五镜像 445 MB 稳态剖析定位 `SymbolIndexStore` ≈ 215 MiB 为堆内头号大户，最大单项是 49.4 万个驻留符号名 `String`（68.7 MiB）——原文本就在镜像 mmap 的 LINKEDIT 字符串表（clean 页），eager 拷贝把免费页复制成付费脏页。方案以提案 0001 落盘、经用户批准后实施。
- **落地**：`SymbolTable`（16 字节 `SymbolRow` = canonical offset + packed name reference；名字来源双腿——镜像行零拷贝直指 mapped 字符串表、文件行与 export-trie 名进私有连续字节缓冲）；收集循环 reader 分腿（镜像腿字节级 `isSwiftSymbol`，非 Swift 符号零分配；文件腿沿用 `readString`）；`tableRowByName` 退役换名字序 permutation 字节级二分（build 期临时去重字典 freeze 丢弃 + 精确容量拷贝）；vend 面按需物化（`DemangledSymbol` 加 `offset`/`isExternal`/`name` 快路径）。公开 API 与全部调用点零改动。
- **关键决策 / 实施偏差**：`Span`/`UTF8Span` 运行时可用性 macOS 26+、本包部署下限 10.15 → 字节访问层改 `UnsafeBufferPointer`（closure-scoped 形态不变）；`RigidArray` 的 class 属性 borrow 人体工学要 SE-0507 → 精确容量 `Array` 拷贝、免掉 `BasicContainers` 依赖；`Optional<NodeIndex>` 哨兵搭车项放弃（`NodeIndex` 构造器上游 internal）。均记入提案决策日志。
- **验证**：等价性测试 4 项全绿（字节级判定 vs `String.isSwiftSymbol` 全符号表逐条一致、mapped 收集 vs String 收集全等、二分逐行自洽、detach 物化正确）；全量 1341 tests / 256 suites 全绿（前 1337 + 新增 4）；渲染 A/B 96 对逐字节一致、性能持平（详见提案落地记录）；RV 五镜像实景复测同日闭环——footprint 稳态 **445 → 322 MB（−28%）**、堆存活 355 → 283.3 MiB、`SymbolIndexStore` 簇 214.6 → 120.9 MiB、驻留符号名 StringStorage 如预期消失（−42.8 万个），无回归旁证。
- **文档**：[Evolutions/0001-symbol-name-offsetization.md](../Evolutions/0001-symbol-name-offsetization.md)（提案全生命周期）、[TaskReports/2026-08-08-symbol-name-offsetization.md](TaskReports/2026-08-08-symbol-name-offsetization.md)。
- **对应版本**：`0.16.0`（`feature/node-store-migration` 分支）。

---

## 35. SymbolIndexStore `[UInt32]` 行号桶扁平化（evolution 提案 0003）

- **时间段**：2026-08-09（0001 落地次日；0001「非目标」一节点名的候选正式立项）。
- **动机**：RV 五镜像复测显示 offset / member 索引里的 `[UInt32]` 碎数组簇 38.8 MiB / 约 45 万个——绝大多数桶只有一个元素，却各自付一次堆分配与数组头。
- **落地**：`SymbolRowBucket`（`RandomAccessCollection`）替换四处 `[UInt32]` 桶：单元素 case 内联在字典槽里，收到第二个元素才落堆数组；迭代序保持插入序，查询输出与旧桶逐字节一致。fixture 上单元素桶占比 87.6%。
- **验证**：全量 1343 tests 全绿；渲染 A/B 七对（含 dyld cache 两对）逐字节一致。下游 RV 复测超预期：`[UInt32]` 簇 38.8 → **7.2 MiB**（预期 15–20），碎数组人口坍缩为 5 个桶字典。
- **文档**：[Evolutions/0003-symbol-row-bucket-flattening.md](../Evolutions/0003-symbol-row-bucket-flattening.md)（提案全生命周期）。
- **对应版本**：`0.16.0`（`feature/node-store-migration` 分支）。

---

## 36. 声明模型 descriptor 化：不再驻留急切解析的胖 wrapper（evolution 提案 0002）

- **时间段**：2026-08-09（与 0003 同批立项、独立实施）。
- **动机**：0001 落地后 RV 复测把堆内新头部定位为声明模型 41.3 MiB + MachOSwiftSection 解析簇 33.4 MiB——`index()` 惰性与 wrapper 急切驻留错配：每个 `TypeDefinition` / `ExtensionDefinition` / `ProtocolDefinition` 终身抱着全量解析的 `TypeContextWrapper` / `ProtocolConformance` / `Protocol`（trailing objects 含 `[ResilientWitness]` 全在内），但索引完成后几乎无人再读。
- **落地**：三定义改为驻留 **descriptor 引用**，全量 wrapper 用时经 `materializedTypeContext(in:)` / `materializedProtocolConformance(in:)` / `materializedProtocol(in:)` 按需重建（每操作至多一次、线程化为局部变量、绝不缓存回定义）；`parentContext` 及其 `ParentContext` 类型整体移除；实施期修正扩展到 indexer `Storage` 侧——四个人口数组在 `prepare()` 后清退、按名 keyed 重映射降级为索引期局部变量，新增名字级轻映射 `conformingProtocolNamesByTypeName` 等承接全部索引后消费者。
- **关键决策**：物化结果不缓存（缓存会按浏览顺序把清退的内存攒回来）；wall-clock 以 release ABBA 定论——SwiftUI interface 候选反而快 5.3%，SwiftUICore 噪声带内。
- **验证**：全量 1343 全绿；渲染 A/B 七对逐字节一致（debug 与 release 双构建）；实例尺寸 `TypeDefinition` 1272 → **384 B**、`ExtensionDefinition` 640 → **224 B**、`ProtocolDefinition` 440 → **384 B**，回归守卫 `DeclarationModelInstanceSizeTests` 钉住上限。下游 RV 五镜像复测全部达标、三项超预期：稳态 322 → **262 MB**、堆存活 283 → 209.6 MiB、解析簇 33.4 → 3.3 MiB、索引瞬态峰值 808 → 613 MB。五镜像稳态全程曲线：842 → 470–480 → ~450 → 322（0001）→ **262 MB**（0002+0003）。
- **后记**：机械迁移漏审了读人口数组的六个公开统计属性（清退后静默归零）——由 PR #103 review 发现（H1）并在第 37 节的批次里修复；教训已记入 0002 决策日志（编译器驱动的迁移看不见「语义在、数值错」的调用面）。
- **文档**：[Evolutions/0002-declaration-model-descriptor-slimming.md](../Evolutions/0002-declaration-model-descriptor-slimming.md)（提案全生命周期）、[DeclarationModelMemoryFootprint.md](DeclarationModelMemoryFootprint.md)（后记复量）。
- **对应版本**：`0.16.0`（`feature/node-store-migration` 分支）。

---

## 37. PR #103 review 修复批次：14 条发现的实现与裁决

- **时间段**：2026-08-09（PR #103 的 max 级 review 移交清单；B1（swift-demangling 远端 pin 缺上游 tag）由用户自行处理，不在本批次内）。
- **动机**：`feature/node-store-migration` → `main` 的 PR review 产出 15 条经四问验证的发现；除 B1 外全部批准实施。四条共因串起十一条发现：0002 机械迁移的语义盲区（H1/H2/M1/L1）、0001 引入的裸指针与位预算（M2/M3/M5）、新二进制解码信任输入（H3/M4）、验收工具无自检（H4/L2/L4）。
- **落地（代码修复 9 条 + 测试/工具 3 条）**：H2 扩展索引早退补 `isIndexed`；H1 统计快照在清退前冻结（`PreparationStatistics`）；M4 `isBind` 补 LC_DYLD_INFO 回退与 `resolveBind` 对齐；H3 bind 解码器按段界 bound（repeat count 挂死与 wrap 错归因关死）；M3 `PackedNameReference` 改 failable（build sweep 跳过超预算名、standalone 公开路径 clamp，release 下不再由二进制决定进程生死）；H4 A/B 验收脚本零对比即失败 + 硬失败传播；L2 fixture 编译先排空管道再等退出 + 临时目录进程退出清理；L4 offset 重建测试去 500 采样上限、排序全量；M6 per-image 缓存驱逐移交「镜像最后一个存活 indexer」（进程级登记表，修掉 A 死抽走 B 的三缓存）；M1 公开 `printExtensionHeader` 的物化失败改传播（与 `index(in:)` 契约对齐）；L1 嵌套子定义下压 per-child catch（坏子类型只丢自己）。
- **裁决（3 条，记入 [ReviewAdjudications.md](ReviewAdjudications.md) A4–A6）**：M2 卸载后悬垂指针——实验证明 Darwin 把含 Swift 内容的镜像全部 pin 死（连无类 dylib 都不 unmap）、唯一能卸载的纯 C 镜像不产生 mapped 行，触发面结构性不存在；M5 建议的 detach 时拷贝 node store——定义自身 `node` 字段同店引用，拷贝零回收，改为文档写准 + 共享契约测试钉住；L3 建议的 achievable-rank 早退——机制不可靠（会复发跨 subcache 误解析）且全扫描实测仅 43 ms，强制配套的 plain-`.dylib` 端到端用例落地。
- **实施期修订（留痕于清单文档）**：H3 的 `Int(segment)` trap 被推翻（segment 是 4-bit opcode immediate）；M1 的渲染路径失败被 review 会话自行推翻（库内不可达）并降级为 Low；L3 的开销估计被测量推翻。每条修复先写修复前失败的回归测试（M3 的 precondition trap、M6 的三缓存被抽、L1 的整型丢弃等均有失败实录），验证全程走本地兄弟依赖环境（B1 未决期间 CI 不可用）。
- **文档**：[Roadmaps/2026-08-09-pr103-review-findings.md](../../Roadmaps/2026-08-09-pr103-review-findings.md)（原始清单 + 修订注记）、[ReviewAdjudications.md](ReviewAdjudications.md)（A4–A6）、[TaskReports/2026-08-09-pr103-review-fix-implementation.md](TaskReports/2026-08-09-pr103-review-fix-implementation.md)。
- **对应版本**：`0.16.0`（`feature/node-store-migration` 分支）。

---

## 38. rebase 到 0.15.0：跟随 `MachOExtensions` 抽包，把分支成果移植上游

- **时间段**：2026-08-10。
- **动机**：`main` 走到 `0.15.0`，其中 `6550d22d` 把整个 `Sources/MachOExtensions/` 模块抽到上游独立包 `MachOKitExtensions`（抽出去是为了让 `MachOObjCSection` 也能依赖它——本包依赖 `MachOObjCSection`，ObjC 侧无法反向依赖包内 target，否则构成包级循环），同时 `OutputTransformer` 改名 `SwiftOutputTransformer`。`feature/node-store-migration` 的 70 个 commit 需要 rebase 到新 `main`，但两边的文件重叠里有两个是**被 main 删掉、被分支修改**的：`MachOExtensions/MachOFile+.swift` 与 `DyldCache+.swift`。逐字节比对上游包后确认它停在抽取时的状态，也就是说直接按「接受 main 的删除」解冲突，会静默丢掉分支上五个 commit 的成果。
- **落地**：**先移植上游、再 rebase**。移植四块改动到 `MachOKitExtensions`——dyld cache 跨 subcache 的 `matchRank` 排序与 Catalyst 支持根降级（`17ad4358` + `6647359e`）、legacy `LC_DYLD_INFO(_ONLY)` bind 索引（`5c74ad67`）、bind 解码器按段界 bound（`c36a3a2e`，PR #103 的 H3）、`isBind` 补同源回退（`b3bffa0d`，M4）。移植按**分支 tip 的文件状态**做，不逐 commit 搬，因此 rebase 时中间 commit 的 hunk 可以安全丢弃。适配上游的两处差异：访问级 `package` → `public`；上游不依赖 `FoundationToolbox`，路径取叶名改用 Foundation 的 `URL` 惯用法。随后 rebase 71 个 commit，7 处 modify/delete 冲突一律按删除解，另有三处 `import MachOExtensions` 改名、两个测试 target 依赖从 `.target(.MachOExtensions)` 换成 `.product(.MachOKitExtensions)`。
- **关键决策**：`DyldCacheImageSearchTests` 的 `@testable import` 降级为普通 `import`——`matchRank` / `bestMatchRank` 在上游是 `public`，而外部包依赖本就不以 testability 构建，`@testable` 在这个位置既不必要也不可行。
- **验证**：上游包单独 `swift build` 通过；本仓库全量 **1408 tests / 264 suites、退出码 0**（`--skip IntegrationTests`）。验证过程中踩到两个已知环境陷阱并记录：`.claude/worktrees/` 下缺 `MachOKitExtensions` 软链（静默回落远端 `0.1.0`）、`swift-semantic-string` 软链指向的兄弟 worktree 还没有 `OutputTransformer` product；另外 SwiftPM 的 manifest 求值缓存会让改过软链后的解析结果不刷新，需要 `--manifest-cache none` 才能真正切到本地包。
- **上游发版**：移植已由用户于同日推送并打出 `MachOKitExtensions 0.1.1`。核验过 tag 内容与本地通过测试的副本逐字节一致，并摘掉本地软链、强制远端解析后重跑：相关 17 个测试与全量 1408 测试均退出码 0。本仓库 pin 随之从 `from: "0.1.0"` 收紧到 `from: "0.1.1"`（真实下限——两个测试套在 `0.1.0` 上无法编译），本地解析与 CI 就此一致。
- **遗留**：`swift-demangling` 的 `0.5.1` tag 不含 `SharedNodeStore` 与 `NodeStoreBuilder.reserveCapacity(expectedSymbolCount:)`，PR #103 的 B1 仍未解——这是 CI 唯一剩下的阻塞项，本地验证仍需 `USING_LOCAL_DEPENDENCIES=1` + 兄弟目录取 `swift-demangling`。
- **文档**：[TaskReports/2026-08-10-rebase-onto-0.15.0-and-upstream-port.md](TaskReports/2026-08-10-rebase-onto-0.15.0-and-upstream-port.md)。
- **对应版本**：`0.16.0`（`feature/node-store-migration` 分支）。

---

## 39. PR #103 第二轮 review：15 条发现的四问、复核与实现

- **时间段**：2026-08-13（`feature/node-store-migration` 的第二轮 max 级 review；第一轮见第 37 节）。
- **动机**：第一轮修复落地后再审一遍，产出 15 条发现。四问（复现 / 基线对比 / 值不值得修 / 既往修复）不是走过场——它推翻了初版结论中的三条，全部靠查证而非推理：F1「本 PR 引入」实为基线既有（main 的 `printTypeHeader` 本身就含两处会抛的 `try`，初版只盯着换掉的那个参数）、F7 的破坏面被默认参数缩小（`Symbol(offset:name:)` 两边都编译）、F15 的 `cls` 是 main 上沿用而非新发明。另有 F2 因结构上触发不到而降为防御性、F13 因无法复现且 main 相同而记入已裁决清单。
- **交叉复核**：15 条结论交同项目另一会话独立复核，四点实质修正全部采纳。其中两条是原查证不足：F10 曾因「未核实上游」撤掉的论点，经复核在上游 `DemangleInterface.swift:56-67` 找到文档契约而**恢复**（无参数 kind 即使走 transient 也解析到进程级 `NodeFactory` 单例，故修法不能简单加强 `!==` 否则假失败）；F5 的「修法现成」被指出说过头（`StructuralNodeReferenceKey` 只包 `NodeReference`，查询侧是裸 `Node`，无零成本包装），且该处并不违反 AGENTS.md 那条硬规则。
- **落地（代码 6 条 + 横向 4 处 + 文档/测试）**：A1 A/B 验收脚本双边失败但退出码不同时计入差异（第一轮 H4 同根因的第二个实例）；A2 `printCatchedThrowing` 停止 `print(error)` 改派发 `.definitionPrintFailed`，13 个调用点补 context——这正是 Issue #102 明确提出而本 PR 原先只做了三分之一的另外两条；A3 diff 头行渲染失败丢弃整条声明（空 header 下渲染成员是非法 Swift）；B1 opaque 查询从「按 identifier 分桶后线性 `structurallyEquals`」改为结构化哈希一次探测（`StructuralNodeReferenceKey` 增加 `init(querying:)` 的裸 `Node` 形态，两侧哈希由上游保证一致）；B2 缓存回收资格拆成三位分别 claim（只有 symbol store 必然是 indexer 建的，另两份 SwiftLayout / 渲染器 / SwiftSpecialization 也在填），注册改 identity-keyed 顺带吸收 B3 的 check-then-set 竞态；F15 `cls` → `classWrapper`。横向排查另找到 4 处 `print(error)` 全部改写 stderr，`Sources/` 下现已归零。
- **裁决（2 条，记入 [ReviewAdjudications.md](ReviewAdjudications.md) A7–A8）**：索引器与 dump 路径 witness 匹配的 print options 分歧（无法构造触发场景，main 相同，无 fixture）；`updateConfiguration` 的 re-prepare 因 `isPrepared` 早退而是 no-op（零调用点，RuntimeViewer 硬编码使其不可达）。
- **踩坑留痕**：B1 改了 `SymbolIndexStore.Storage` 字段结构却未按 AGENTS.md 立即 `swift package clean`，导致增量构建链接 stale object——`swift build` 连续报成功、全量测试跑到 484 例后 SIGSEGV 且零断言失败；clean 后才暴露真实编译错误（把一个 `NodeReference` 属性改成了 optional，破坏三个既有调用点）。另：sibling `swift-demangling` 是共享可变状态，构建中途撞上另一会话的半改状态，改为 pin 到 detached 只读 worktree 解决。
- **上游合流**：`swift-demangling` 同期修掉畸形符号的 SIGTRAP / 整数溢出 / 死循环（模糊语料 trap 与 hang 归零）。这与 A2 是同一条线的两端——在此之前 `printCatchedThrowing` 就算 catch 了也拦不住进程级信号，两边合上后 per-definition catch 才真正成立。
- **验证**：全量 1413 测试 / 266 suite / `swift test` 退出码 0；A/B 脚本新增 5 条标准库自测；依赖 pin 分两轮（先 `6eb3fc7` 确认自身改动，再 `5d2b476` 复跑）以分离变量。
- **文档**：[TaskReports/2026-08-13-pr103-review-round-two-fixes.md](TaskReports/2026-08-13-pr103-review-round-two-fixes.md)、[ReviewAdjudications.md](ReviewAdjudications.md)（A7–A8）、提案 0001 兼容性一节更正、AGENTS.md 的 opaque 索引与缓存回收两段同步。
- **对应版本**：`0.16.0`（`feature/node-store-migration` 分支）。

---

## 40. PR #103 第三轮 review：四问推翻三条结论，分批修静默错误

- **时间段**：2026-08-14 起（`feature/node-store-migration`；第二轮见第 39 节，审的就是第二轮修复落地后的状态）。
- **动机**：第三轮 max 级 review 产出 15 条发现。四问这次的产出主要是**减法**——推翻了初版的三条实质结论：`OrderedMember.minSymbolOffset` 的「每次比较分配一个 String」是误报（`.offset` 命中的是 `DemangledSymbol` 自己的具体属性，SE-0195 下具体成员优先于 `@dynamicMemberLookup`，且初版据以区分对错的两处是完全相同的表达式形状）；diff 头行丢声明不影响 change list / `--json` / `--fail-on-breaking`（那三条都走 `ABIDiffer`）；主 interface 路径的枚举 case 会抛错而非静默降级（`printThrowingEnumCase`，静默的那个只服务 diff 渲染器）。
- **交叉复核**：15 条结论交同项目另一会话独立复核。它补了一条我漏掉的发现（`ConformanceProvider` 子类映射的新静默丢失面）、推翻了 diff 渲染器「补事件诊断」的修法前提（该渲染器的 printer 由 `.init(in:)` 建、公开 init 不接 handler，事件没有 sink，只能走 stderr），并给误报判定补了排他性普查（全 `Sources/` 的 `.symbol.` 共 13 处，慢的只有 4 处，是穷尽结论）。
- **落地（批次 1，静默产生错误结果的 4 处）**：**opaque 类型改写**返回 `type.firstChild` 而非 `node.firstChild`——原代码把泛型参数替换成了它自己的 depth 字面量，真实框架里印出 `SwiftUI.StaticIf<A1, 1, C1>` 这种非法 Swift（SwiftUI 21 处、WidgetKit 1 处），缺陷代码自 `5e7373f`（2025-12-16）引入即如此、与 main 相同；**mpenum 缓存**的 catch 移进循环，循环级 catch 会在第一条坏记录处退出，其后每个多 payload 枚举都静默落到 `calculateTaggedMultiPayload`（错的布局，不是缺的布局）并被 `SharedCache` 记住一整轮；**子类映射**把 wrapper materialize 与 `superclassNode` 的 catch 分开并补 stderr——proposal 0002 把 wrapper 从存储属性改成按需 materialize，新的抛错落进了只为一个原因而写的 catch 里；**A/B 验收脚本**的 cache 成员判断改为按行锚定，规范路径是 iOSSupport 路径的字面子串，包含式判断永远到不了那个回退分支。
- **关键决策**：先做零行为变化的可测试性重构（rewriter 由 `private` 改 `internal`、索引循环抽成 `indexDescriptors(_:in:)`），再写会失败的复现测试，最后上修复——顺序刻意，用来证明测试真的抓住了问题。三条测试修复前全部失败（opaque 打印出 `"0"`/`"1"` 的 depth 字面量、mpenum 坏记录后的 12 条全丢）。
- **验证**：新增 5 个测试 / 2 个套件，`swift test` 退出码 0；A/B 脚本自测 9/9。真实二进制端到端：WidgetKit 离线 dump 在两份 cache 上裸整数实参归零，8011 行 dump **只差修好的那一行**。全量 1418 tests / 268 suites，唯二失败是已知的墙钟 flaky（`SharedCacheTests` 的两条并行度断言），单独跑必过。
- **落地（批次 2，可观测性与测试）**：**协议打印**的事件上下文与 `definitionPrintStarted` 挪到 materialize 之前，名字由 `Protocol.name`（descriptor 的裸名）改为 `protocolName.name`（限定名）——一步同时消掉「失败事件没有配对的开始事件」和「两个事件用两个名字」；**`printCatchedThrowing`** 在没有 dispatcher/context 时落 stderr，一处覆盖全部三个无 context 调用点，其中 `printType` 正是 diff 路径上让 `case foo(Payload)` 静默退化成 `case foo` 的那条；**diff 渲染器**丢声明时写 stderr（不能用事件——它的 printer 由 `.init(in:)` 构造、公开 init 不接 handler，派发出去没有 sink，这是交叉复核推翻的修法前提）；**NodeStore 不变量**从一个断不住的行为测试改为源码扫描测试（外加扫描器自检），旧测试的文档注释改成诚实的范围说明。附带：`printCatchedThrowing` 与新的 `MachOTestingSupport.StandardStreamCapture` 加 SE-0420 的 `isolated` 参数继承调用方隔离，否则测试闭包跨隔离域是编译期 `sending` 违规。
- **批次 2 的意外收获**：原计划用「真实 layout 重新包在越界 offset」构造一个 materialize 必失败的协议定义，来钉住事件顺序。`StructDescriptor` 用同样手法一直干净抛错，**`ProtocolDescriptor` 却直接 SIGSEGV**——损坏或恶意二进制能让进程崩掉而不是浮出错误。该测试已撤（会崩的测试比没有测试更糟），缺口记入 [Roadmaps/2026-08-14-pr103-review-round-three-findings.md](../../Roadmaps/2026-08-14-pr103-review-round-three-findings.md)。首次崩溃时曾误判为 AGENTS.md 记录的 stale-object 构建陷阱，`swift package clean` 重建后照样崩才推翻——两者表征（零断言失败的 SIGSEGV）完全一致，clean 后再看一次是唯一的分辨动作。
- **验证（批次 2）**：全量 **1423 tests / 269 suites，退出码 0，零 issue**（批次 1 那次唯二失败的墙钟 flaky 本轮也通过）。
- **落地（批次 3，清理与台账）**：**推翻 2026-08-03 对公开字典键类型的「不修」裁决**——`allOpaqueTypeDescriptorSymbols(in:)` 与 `memberSymbols(of:excluding:in:)`（后者本轮 review 没点到，是复核方指出的同形态第二处）的键由身份相等的 `NodeReference` 改为结构相等的 `StructuralNodeReferenceKey`，该类型连带从 `package` 提升为 `@_spi(Internals) public`（只暴露字典不暴露键类型，等于把陷阱换个形状）。推翻的理由不是旧裁决的事实变了（复核后仍然零调用方），而是同一 bug 类已经真实咬过一次：Stage 5a 的回归里身份键让 `override` 关键字与 vtable offset 注释成批消失，单条版正是为此改成结构化键，这两个批量版是那次修复漏下的。另修四处 `DemangledSymbol.symbol.offset` 的两跳读法（A10 穷尽普查里唯一真慢的四处），以及 `missingSymbolWitnesses` 三处不准确的注释（维护者决定保留数组、只改注释）。
- **裁决（4 条，记入 [ReviewAdjudications.md](ReviewAdjudications.md) A9–A12）**：A9 键类型（推翻旧裁决、已修）；A10 `OrderedMember.minSymbolOffset` 的 String 分配**是误报**（`.offset` 命中 `DemangledSymbol` 的具体属性，SE-0195 下具体成员优先于 `@dynamicMemberLookup`；附全 `Sources/` 13 处 `.symbol.` 的穷尽普查）；A11 `SwiftDiffableInterfaceBuilder` 无 per-definition catch（与 main 字面零 diff，非本 PR 回归，但记入「本 PR 让失败面变宽」的 caveat）；A12 每次操作重复 materialize（照 A3 先例先测量）。`NodeStoreMigrationOpenIssues.md` 第 3 条标记为被 A9 取代，两份平行台账合一。
- **验证（批次 3）**：全量 **1424 tests / 269 suites，退出码 0，零 issue**。
- **文档**：[TaskReports/2026-08-14-pr103-review-round-three-fixes.md](TaskReports/2026-08-14-pr103-review-round-three-fixes.md)、[ReviewAdjudications.md](ReviewAdjudications.md)（A9–A12）、[Roadmaps/2026-08-14-pr103-review-round-three-findings.md](../../Roadmaps/2026-08-14-pr103-review-round-three-findings.md)（唯一仍 OPEN 的发现 + 本轮四问对自己的三处更正）。
- **对应版本**：`0.16.0`（`feature/node-store-migration` 分支）。

---

## 41. PR #103 第四轮 review：降级上报统一走事件，库不再自选落点

- **时间段**：2026-08-16（`fix/event-based-diagnostics` → `feature/node-store-migration`）。
- **动机**：第四轮 max 级 review 的 15 条发现，经同项目另一会话独立复核后收敛为 9 真 / 1 误报 / 2 属实但不值得修。其中一条把第三轮的修法本身推翻了：批次 2 用 `FileHandle.standardError.write(_:)` 落 stderr，而那个重载是 ObjC 桥接、写失败时抛 `NSFileHandleOperationException`，Swift 接不住 → **进程 abort**。库 9 处 + CLI 5 处共 14 处中招。
- **复核的减法同样重要**：`Codable` 从三个 `Name` 类型移除被判**误报**——复核方查到 7/31 的 commit 完整记录了决策（mangled symbol 本身就是树的序列化）、同批更新了 AGENTS.md，并对本地 RuntimeViewer 全仓 grep 确认零 `Codable` 消费者；符号表按名查找（机制全真但 late path 与 main 逐位等价，且第一轮已作为 below-the-cut 记录过）与 mpenum 全有或全无（唯一真缺陷窗下 main 行为逐字等价）判为基线旧问题。
- **关键决策**：不是「把 stderr 换成安全写法」，而是**库代码一律不写进程流**。落点由宿主装的 `Handler` 决定（GUI → os_log，CLI → stderr），因为这个分歧在库里选不对：os_log 对 CLI 不可见（终端 / `2>` / CI 日志全空，直接违背 issue #102 的报告场景），stderr 对 GUI 宿主无意义。配套三件事缺一不可——`Dispatcher.dispatch` 零 handler 时落 os_log 地板（否则是把 crash 换成静默）、diff 渲染器的 printer 改为共享 indexer 的 dispatcher（此前 `.init(in:)` 构造、零 handler，事件发进空数组）、`ConsoleEventHandler` 从 **stdout** 改到 stderr（它是 CLI 的默认 sink 却在写产品输出流，issue #102 的第三条诉求原地破功）。
- **一次改动解掉 5 条发现**：raising 写（crash）、`printCatchedThrowing` 兜底死代码、孪生 helper 无兜底、diff 单侧 header 失败删两侧、测试挂死；并让「测试隔离前提为假」那条失去存在意义——验证不再需要 fd 重定向。
- **单侧 header 的语义修正**：`guard let old = ..., let new = ...` 从左到右短路，旧侧失败时新侧根本没渲染，返回 `[]` 又把声明连同成员和嵌套子节点从**两侧**一起删。改为两侧各自渲染后经 `resolveHeaders` 决议，且用**三态** `HeaderOutcome`（`absent` / `rendered` / `failed`）——`SemanticString?` 会把「这侧不存在」和「渲染失败」混同，实测正是这个混同让 `.added` 路径用空 header 顶替了失败侧。
- **测试改造**：`StandardStreamCapture` 退役，代之以 `MachOTestingSupport.SwiftIndexEventCollector`（附加断言更锐利：事件带失败者的名字，旧的 stderr 行不指名任何声明）。「不写 stdout」改为**源码扫描**，因为 fd 重定向路线安全不了——`swift test` 单进程 + `.serialized` 只管 suite 内，两个 suite 交错能让一方的 pipe 写端被另一方的备份持有、EOF 永不到来、**整轮挂死**。扫描器必须能识别裸调用（`node.print(using:)` 是本库渲染 API）且自带正反例自检。扫描暴露的基线既有违规记入显式的**只减不增**清单，不在本次范围内修。
- **踩到的硬约束**（详见实现说明）：`SwiftIndexEvents.Handler` 非 `Sendable`，存不进 `Sendable` 的 builder，改为注入 `Dispatcher`（结果更好：indexer 与 printer 共用一个，宿主装一次覆盖两边）；`SwiftDeclarationRendering` 因依赖方向够不到事件类型（`SwiftDeclaration` 依赖它），改为闭包注入 + 日志地板。
- **`@Loggable` 的一次错判与更正**：实现中给 `SwiftDeclaration` 加了 `OSToolbox` product 依赖（宏的声明文件在那个目录下），SPM 报 product 不存在，据此误判「这里用不了 `@Loggable`」并临时改用裸 `os_log`。**判定是错的** —— 项目所有 `@Loggable` 用法都经 **`FoundationToolbox`** 拿到宏。三处已全部改回 `@Loggable` / `#log`，宏自带的 `#available` 回退顺带覆盖了「`os.Logger` 要 macOS 11 而本包下限 10.15」。泛型类型（`OpaqueTypeRewriter<MachO>`）不能直接标注（展开成 static stored property），改用**协议式** `@Loggable` —— 与既有的 `NestedSpecializationLogging` 同形，访问级别按遵循者范围收紧（同文件用 `fileprivate`，跨文件才 `internal`），但**不能用 `private`** —— 它会把成员一并压到 `private`，而 `#log` 在遵循者内部展开、看不见。**该约定已写进 AGENTS.md 新增的 Logging 一节**：全项目日志一律 `@Loggable` + `#log`，禁用 `os.Logger` / 裸 `os_log` / `OSLog(subsystem:category:)`。
- **落地（续，跨 suite fixture 互斥）**：修掉发现 [10] —— `PerImageCacheEvictionTests` 头注释声称跑在「no other suite indexes」的镜像上，而 `SwiftLayoutTests.DependencyClosureLayoutTests` 手工拼路径用着同一个二进制，**按 fixture 枚举名搜索永远搜不到它**。新增 `MachOTestingSupport.ExclusiveImageAccess`（`TestScoping` trait，Swift 6.1+），两侧都声明。否掉的两条：`.serialized` 只管容器内（其文档原话 "does not affect the execution of a test relative to its peers or to unrelated tests"）；自定义全局 actor 也不行 —— 测试是 `async`，`await` 让出 actor，actor 保证「无并发」而非「无交错」。**两个关键行为靠临时探针实测确定**（文档没展开）：`provideScope` 只在函数层调用、从不在 suite 层（故非重入锁安全），且 `testCase` 恒为 `some`。Swift 6 严格并发不允许非 `Sendable` 的测试体跨进 actor，故把锁状态（actor 上的 `acquire`/`release`）与临界区（留在调用方隔离域）拆开，释放走显式 catch（`defer` 里不能 `await`）。配套三测试自带反证：同 key 并发抢最大持有者 == 1、不同 key > 1、抛出后仍释放。
- **落地（续，缓存驱逐两条 [2][3]）**：`Claims.normalized` 恢复「扔驻留仓库 ⇒ 必扔 demangle 备忘录」的单向绑定 —— 备忘录的值是指向仓库的 `NodeReference`，仓库文档原话 "Eviction reclaims nothing while external references survive"，所以「扔仓库留备忘录」不是部分成功而是**完全无效**；该绑定 8/9 存在、8/13 拆 claim 时被移除，解释它的注释却留在原地。TOCTOU 两处窗口一起关：`registerLiveIndexer` 改收采样闭包（锁内采样），`deregisterLiveIndexer` 改收驱逐闭包（锁内驱逐）—— 只关采样那半会把竞态从「注册前」搬到「注销后」而非消除。**一个被诊断否定的怀疑**：曾疑心采样位置太晚（注册在 `prepare()` 第 62 行之后，中间有子 indexer prepare 与四段 section 读取），实测显示那些读取不填这两个缓存，清空后 prepare 再释放三者都正确认领并清除。**一个差点漏过的测试陷阱**：第一版绑定测试红了但**红错断言** —— 我假设 `MetadataReader.demangleContext` 只填备忘录，实际两个都填，于是 indexer 正确地不认领仓库、而我的断言是错的；靠一轮状态诊断才发现，否则会用一个测着别的东西的测试"验证"修复。修正版用生产中真实可达的路径构造目标组合（内存压力驱逐清仓库、不清备忘录）。
- **验证**：14 处危险写法清零（`grep` 剩余命中全是注释）；三个受影响套件 11 tests 全绿；缓存两条红→绿闭环（去绑定红在备忘录断言，恢复后 5 tests 全绿）；全量套件退出码 0。
- **文档**：[Evolutions/0005](../Evolutions/0005-event-based-degradation-reporting.md)（含「实施中偏离提案的地方」四条）、[EventBasedDegradationReporting.md](EventBasedDegradationReporting.md)（分层契约 + 四条走不通的近路）、[TaskReports/2026-08-16-pr103-review-round-four-event-reporting.md](TaskReports/2026-08-16-pr103-review-round-four-event-reporting.md)。
- **对应版本**：`0.16.0`（`feature/node-store-migration` 分支）。

---

## 42. issue #106 首批：`final` 关键字还原与 lazy var 访问器类型修正

- **时间段**：2026-08-22（`feature/0006-final-and-lazy-recovery`，基于 next）。
- **动机**：issue #106（用 dump 手写可编译 `.swiftinterface` 重建 `SourceEditor.framework` 的实战反馈）里唯一**破坏链接**的两点——`final` 完全缺失（经 dispatch thunk 的成员必须平凡声明、只有直接符号的必须 `final`，写错直接 `Undefined symbols`），以及 lazy var 打印 `Optional` 存储类型而非调用方看到的 getter 类型。判据沿用 `isClassMember` 的同一条 ABI 事实的镜像：有 vtable method descriptor ⇒ 非 final。
- **核心发现：数据早就算出来了，只是被丢弃**。stored `var` 的 accessor 符号组在 `DefinitionBuilder.variables` 里已完成 descriptor/vtable-slot 解析，被 `fieldNames` 去重整组扔掉。改为 `variablesProduct` 交还、折回 `FieldDefinition.accessors`——`final` 判定、stored var 的 vtable 注释（`--emit-vtable-offsets` 下）、lazy 访问器类型三件事共用这份数据。
- **快照审查抓住三类误标并逐一处置**：（1）被子类 override 的 `asyncMethod` 被标 `final` → 根因是 **async 成员的 descriptor join 从未成功过**（descriptor 的 implementation 指向 `Tu` async-function-pointer 常量，树多一层 `.asyncFunctionPointer` 标记），`memberJoinKey` 剥标记修复，顺带找回 async 成员一直缺失的 `override` 关键字与 vtable 注释（修的是既有 bug）；（2）`@objc dynamic` 走 objc_msgSend、无 vtable 条目但可覆写 → 「`@objc` 且无 descriptor ⇒ dynamic」排除，标记块因此移到 `applyThunkAttributes` 之后；（3）final class 因 designated init 的 vtable 条目仍带 header、其成员获得成员级 `final` → **接受**——类级 `final` 无 ABI 位不可恢复，成员级标记对重建链接恰好正确。
- **三层证据门，宁缺勿错**：非 actor class 且 vtable header 可读；stored 属性要求 accessor 组确实 join 上（符号 strip ⇒ 静默不标）；`@objc` 排除。stored `let` 不标（本就不可覆写）；`final override` 不还原（override descriptor 在场，保守平凡输出）。
- **lazy 取型顺序**：特化替换节点 ＞ getter 的 `accessorTypeNode` ＞ 存储类型（getter 缺失即诚实回退，提案里的「剥一层 Optional」回退未实现）；dump 路径 lazy 保持存储真相（`[Getter]` 列表已展示访问器类型），`final` 关键字则 dump 两路对齐（名字级 join + 同套排除）。
- **验证**：fixture 新增 `VTableEntryVariants.FinalMembersTest` 全组合矩阵（final/plain × 存储/lazy/计算属性/方法/下标）；`FinalMemberRecoveryTests` 五用例（渲染配对、lazy 类型、vtable 注释邻接、模型事实×2）；interface 整模块 + dump 三份快照逐行审查重录；全量套件除 fixture 重建引发的 ABI 基线 offset 漂移（按既定流程 regen）外全绿。
- **文档**：[Evolutions/0006](../Evolutions/0006-final-keyword-and-lazy-accessor-type-recovery.md)（决策日志含六项实现发现与偏差）、[FinalKeywordAndLazyAccessorTypeRecovery.md](FinalKeywordAndLazyAccessorTypeRecovery.md)、Roadmaps 新增 L-12（类级 `final` 不可恢复）、AGENTS.md SwiftPrinting 段新条目。同 issue 的 0007（extension 容器去重）、0008（文件头部与导出标注）已 Accepted 待实施。
- **对应版本**：`0.17.0`。

---

## 43. issue #106 次批：extension 容器统一与协议默认实现归属

- **时间段**：2026-08-22（`feature/0007-extension-container-dedup`，叠于 0006 分支）。
- **动机**：issue #106 §5——同一 `extension P` 块被重复打印（SourceEditor 两打协议各两份），若干「类成员」共享同一折叠地址被读成协议默认实现。
- **双产线证实与成员不一致的意外发现**：副本一来自 `ProtocolDefinition.index()` 按协议 descriptor 的 per-requirement 默认实现合成（尾随协议渲染），副本二来自 `indexExtensions()` 的符号表扫描桶。两份成员**不一致**——per-requirement 解析在 ICF 折叠地址上配不齐符号，尾随副本反而更少。故合并方向不是「删一份」而是「符号扫描超集为准，descriptor 合成降级为 fallback」。
- **设计转向：附着 + 打印抑制**。原案「容器键下沉 + 索引期从桶合并」被格式冻结否决：四个扩展桶是 `ABIModule` 的直接输入，从桶移除定义 = 容器从 ABI 快照消失（旧基线对比出虚假 removed）。落地形态：协议的符号扫描块附着到 `defaultImplementationExtensions`（尾随协议渲染），同一对象留桶打 `isAttachedToProtocolDefinition`，顶层打印跳过；桶内同身份合并（急切定义限定——conformance-backed 惰性解析，prepare 期合并会丢成员）对快照无影响，差分器本就按键分组。SwiftDiffingTests 全绿实证零扰动。
- **顺带修复三处**：`printRoot` 嵌套协议扩展块循环恒空（root 上过滤 `parent != nil`）——fixture 协议全部命名空间嵌套，修复后四块纯迁移到 protocols 区之后；`updateConfiguration` 的 re-prepare 因 `isPrepared` 从不复位恒 no-op——修复后成为四桶入口重置的确定性测试入口；空 requirement 的变量签名桶渲染成与 catch-all 相同的裸头——折叠进 catch-all。
- **被否的方案**：签名分桶扩展到 functions/subscripts（成员级 `where` 合法且信息完整，扩展只会制造更多块）；跨桶合并 typealias-only 块与成员块（动快照格式）——裸头并存记为 P1-9 残余。
- **`protocol-extension default` 标注**：模型（`isProtocolExtensionDefault`）+ interface/dump 两路渲染（`--emit-member-addresses` 门控）落地；SourceEditor 上不触发（witness 实现符号分支总命中），属休眠防御。issue 点名的 `elide` 三兄弟经 `nm` 证实是真类成员被 ICF 折叠——第 42 节 `Tq` 门的辖区，非归属错误。
- **验证**：`ExtensionContainerUnificationTests` 四用例（成员级容器身份全桶唯一、协议扩展块尾随且唯一、桶内身份唯一、配置往返幂等）；SourceEditor 重复头全部归一且 0006 哨兵保持；interface 快照四块纯迁移；全量套件绿。
- **文档**：[Evolutions/0007](../Evolutions/0007-extension-container-dedup-and-default-impl-attribution.md)、[ExtensionContainerUnification.md](ExtensionContainerUnification.md)、AGENTS.md SwiftIndexing 段新条目。
- **对应版本**：`0.17.0`。

## 44. issue #106 末批：interface 文件头部与导出状态标注

- **时间段**：2026-08-22（`feature/0008-interface-header-and-export-status`，叠于 0007 分支）。
- **动机**：issue #106 §2/§3/§8——输出没有任何一行告诉读者「这个二进制开没开 library evolution」（`final` 一类推断的有效性取决于它）；`SourceEditorGutter.updateLineNumberDisplay()` 带满注释看起来可调用、实际导出表零命中（作者写 stub 才发现）；空白读起来像「源码没有」而非「二进制恢复不出来」。
- **提前开工决策**：原前置「等 §6 import 重构落地」被用户指示覆盖（`origin/next` 未动、远端无其分支）；实际冲突面仅 `printRoot` 里 `ImportsBlock` 之前数行，接线做成零侵入（独立 if 块）压最小化合并冲突。
- **导出集必须显式收集**：next 基线复核揭示 symtab 两条收集腿都过滤 `!nlist.isExternal`（只收本地符号），导出符号仅经 trie 腿建行且该腿带两筛——「行来自 trie」事后不可恢复、offset-less re-export 连行都没有。落地：同一遍循环旁路收集（行号 bitmap ≈ 23 KB / 185k 行 + 无行名字 fallback set），表建行为零改动；`isExported` 三态（`nil` = 镜像无导出信息，不标注）。
- **裸查名字是错的（本批最大教训）**：第一版按实现符号裸查，fixture（evolution Release 构建）当场全量假阳性——public 成员实现符号照例 local，外部经导出的 `Tj` thunk 派发。改为 `isExportedIncludingDerivedSymbols`（`Tj`/`Tq`/`Tu`/`TjTu` 追加后缀形态任一命中即 exported），对应 issue 作者「任何符号零命中」的验证法。再叠两个发射豁免：`override`（经父类 thunk 可达）与 `@objc`（经 objc_msgSend 可达），两者「自有符号零导出」都是编译器常态；conformance witness 故意不豁免（零导出 = 确实不可静态直接调用）。
- **头部组件**：`InterfaceHeaderInfo`（纯值，generator 身份调用方传入——`BundledVersion` 是 CLI 私有且 RuntimeViewer 不该冒充 swift-section；日期可选默认缺席保快照字节稳定）+ `InterfaceHeaderBlock`（public——RuntimeViewer per-type 导出绕过 `printRoot`）+ Mach-O 事实工厂（install name / UUID / 架构人话映射 / fileType / `Tj` 计数，evolution 行措辞 detected / not detected 不断言）。CLI 两命令 `--emit-header` / `--emit-export-status`，默认全关。
- **验证**：新增四套 22 测试（导出事实全量 sweeping + 三类假阳性各一钉 + true positive + 渲染逐行 + flag 解析）；全量 1465 测试绿（默认输出字节不变由既有快照实证）；SourceEditor 复核 issue §3 场景精确解决（`updateLineNumberDisplay` 带 `VTable offset: 66` + `not exported`，全库 3487 处，public API 经 `fCTj` 不误标）。Roadmap Known limitations 补 L-13…L-16（参数内部名 / `@discardableResult` / 默认参数值 / `internal` vs `fileprivate`）。
- **文档**：[Evolutions/0008](../Evolutions/0008-interface-header-and-export-status-annotations.md)、[InterfaceHeaderAndExportStatusAnnotations.md](InterfaceHeaderAndExportStatusAnnotations.md)、Glossary 两新术语（derived symbol forms、export status）、README CLI 两段、AGENTS.md SwiftPrinting/MachOSymbols 段。
- **对应版本**：`0.17.0`。

---

## 45. TypeIndexing 重启：`__C` 模块归属解析（提案 0009）

- **时间段**：2026-08-21 ~ 2026-08-22（`feature/type-indexing-revival`，基于 `next`，独立 worktree）。
- **动机**：`Sources/TypeIndexing`（`__C.NSString` → `Foundation.NSString` 的模块归属索引）自 Swift 6 迁移期被整体注释出 `Package.swift`；打印侧 delegate 挂接点一直是活的，唯一 provider 实现却不参与编译。用户要求修复重启。
- **禁用主因与修法**：历史实现在 SDK 扫描时对**每个**发现的 `.swiftmodule` 当场跑 sourcekitd 生成全模块 interface，依赖过滤在其后才生效——首次索引小时级。重构为发现与生成分离：扫描只做文件发现（秒级），interface 生成下沉到依赖过滤之后，配 per-module、按 SDK 精确构建（`Version-ProductBuildVersion`）分层的 JSON 缓存。实测 fixture 依赖面只生成 9 个模块条目、首次 33 秒、缓存命中 10 秒。
- **两条用户裁定**：① 旧 ObjCDump 自建索引器删除，私有类归属改用 MachOObjCSection 的 `ObjCIndexing`（下限 0.8.105，泛型 `ObjCMetadataSource` indexer），做成查询 miss 才逐依赖 image 索引的懒路径；② SwiftSyntax 不进运行时依赖（体积数十 MB，而 `TypeDatabase` 只消费类型名清单）——类型名提取改走 `editor.open.interface` + `key.enablesubstructure` 的结构树（探针实测完整可用，兜底行级解析器按提案条款不再编写），extension 嵌套键错误在新提取器里结构性消失。
- **顺带修掉的正确性 bug**：APINotes 双向表 `moduleName` 字段被写成 swiftName（修复 + 复现测试）；缓存无 SDK 版本导致 Xcode 升级吃旧数据；sourcekitd 路径硬编码 `/Applications/Xcode.app`（改从 `xcode-select -p` 派生）；`SwiftModule.write` 写错路径（随重构消亡）。APINotes 归属注册放宽到每个列出的实体（`__C.X` 的 X 是 C 名，归属与 Swift 侧可见性无关）。
- **规范整改**：全模块 `@Loggable` + `#log`，`PrintFailureEventTests` 的 `SDKIndexer.swift` 豁免移除（其注释原话 "If that target is ever revived, convert it first"）。踩到并记档的坑：`@Loggable` 直接类型形态在 `@available(macOS 13.0, *)` 类型上被 emit-module 拒绝（宏展开的 static stored logger 自带更高 availability；单 target 编译只是 warning）——全模块改 protocol 形态。
- **提案编号避让**：立项用 0006，实施当天发现 `main` 上并行会话同日登记 0005–0007 三个 Draft（其 0006 为 Extension 容器去重），避让至 **0008**（两线合并时因与 `main` 线 interface-header 提案再次撞号，最终重排为 **0009**）；`main` 新 0005 与 `next` 既有 0005 的互撞是既有漂移，留待两线合并裁决。
- **验证**：整包构建零 error；`TypeIndexingTests` 23 个纯单测（提取器 / import 扫描 / APINotes / 合并优先级 / 缓存）全绿；全套 1456 tests / 275 suites 退出码 0；端到端（fixture `SymbolTestsCore`）baseline 21 处 `__C.` → 0 处，diff 全部行都是模块名替换（`Foundation.NSObject`、`CoreFoundation.CFStringRef`、APINotes 改名的 `Foundation.Decimal`），缓存命中输出逐字节一致。CLI 入口 `swift-section interface --resolve-c-module-names`（默认关，默认输出字节不变）。
- **追加批次（identifier 重写，用户指正驱动）**：首轮输出的 `CoreFoundation.CFStringRef` 被指正为 Swift 不存在的拼写（ClangImporter 对 `objc_bridge` / `CF_BRIDGED_TYPE` 类型剥 `Ref` 桥接为原生 class `CFString`）。打印侧在 `__C` module 解析成功时对 identifier 消费 `swiftName(forCName:category:)`（此前零消费者），数据侧补 CF `Ref` 剥除兜底。第一版合并改名表当场踩出 `NSObject` 回归——ObjC 的 class 与 protocol 同名而 APINotes 只改 protocol（`NSObjectProtocol`），类别盲查重写了所有 class 继承行；修正为 `CImportedTypeNameCategory`（按 mangling `Node.Kind`）贯穿协议签名、`APINotesIndex` 三张类别隔离改名表、`.other` 永不查 protocol 表、CF 规则对 protocol 关闭。回归用例双重钉死。
- **追加批次（补充映射，提案 0010）**：用户以 AttributeGraph（SDK 无模块的私有框架，`AG_SWIFT_NAME` 改名头文件独有、二进制零残留）追问覆盖边界后裁定「提供接口接受社区贡献、Database 预加载、碰到直接替换」。落地为**标准 `.apinotes` 格式**的补充映射包（零新格式，直接进 `APINotesIndex` 管线）：库内置 SPM resource（首发 AttributeGraph，宁缺毋滥只收有头文件一手证据的 Graph / Subgraph / GraphContext）+ 宿主/CLI 追加路径（`--supplementary-apinotes`），覆盖顺序 SDK → 内置 → 宿主（`register(files:)` 后写覆盖即实现）。实施中把提案的「两形态」模型修正为**三形态**（手造 clang module 复刻 `objc_bridge` + `swift_name` 的 AG probe 实测）：typedef 名（Typedefs 表）、storage tag 名（字段元数据 foreign **class** descriptor——`.objcClass` 查询为此增加值类型表回退，protocol 表照旧绝不回退）、**导入名直出**（`__C.Graph`，归属同步把 `cNamesBySwiftName` 的 SwiftName 拼写也登进归属表，SDK 的 `NSDecimal → Decimal` 同理受益）。验证：新增 6 单测全绿（全套 1466 / 276 退出码 0）、AG probe 5 处引用全解析、CGCVProbe 输出与重启批次基线字节一致。公开贡献指引 [SupplementaryTypeMappings.md](../SupplementaryTypeMappings.md)（英文，顶层）。
- **追加批次（PR #110 review 修复）**：并行 review 会话对 PR #110 提出 15 条发现并做四问核实（原始清单与处置状态见 [Roadmaps/2026-08-23-pr110-review-findings.md](../../Roadmaps/2026-08-23-pr110-review-findings.md)）；关键教训是当时全绿的 1466 个测试对该修的 7 条**一条都抓不到**——新代码测试只盖了纯函数，装配与分发路径空白。用户裁定「3/4/5/6/7 直接修，不要内置资源」：**内置 SPM resource 层整体移除**（`Bundle.module` accessor 在 bundle 缺失时 fatalError，而发布脚本只分发裸二进制——分发出去一用就崩；补充映射改纯用户自备，review 发现 2 结构性消解）；依赖解析为空与坏 `--supplementary-apinotes` 路径改为 stderr 警告（发现 3/6）；submodule 失败不再固化残缺缓存条目（发现 4，`ModuleInterfaceIndexer` 增 `InterfaceGenerator` 注入缝使缓存纪律可单测）；`moduleName(forImagePath:)` 前导点名字死循环加不动点守卫（发现 5，`.hidden` 实测复现）；task group 完成序注册改为按 SDK 发现序重排（发现 7，`entriesInDiscoveryOrder`）。「不修 / 误报」终审 5 条（Ref 剥除守卫、import 列表、actor 重入、补充覆盖面、双查询）进 [ReviewAdjudications.md](ReviewAdjudications.md) A15–A19（合并时因与 PR #111 review 的 A13/A14 撞号顺移）；发现 1（`USE_CUSTOM_OBJC_SECTION=0` 构建失败）与 15（协议签名源码破坏）待定。验证：TypeIndexingTests 37/7、全套 1470 tests / 277 suites 退出码 0。
- **文档**：[Evolutions/0009](../Evolutions/0009-type-indexing-revival.md)、[Evolutions/0010](../Evolutions/0010-community-type-mapping-bundles.md)、[TypeIndexingPipeline.md](TypeIndexingPipeline.md)（含与提案的差异：swift-dependencies 未引入、兜底解析器未编写；identifier 重写一节；补充映射一节）、[SupplementaryTypeMappings.md](../SupplementaryTypeMappings.md)、[TaskReports/2026-08-22-type-indexing-revival.md](TaskReports/2026-08-22-type-indexing-revival.md)、[TaskReports/2026-08-22-community-type-mapping-bundles.md](TaskReports/2026-08-22-community-type-mapping-bundles.md)、[TaskReports/2026-08-23-pr110-review-fixes.md](TaskReports/2026-08-23-pr110-review-fixes.md)、AGENTS.md 架构节新增 TypeIndexing 条目。
- **对应版本**：`0.17.0`。
## 46. opaque 返回类型的 primary associated type 归属（提案 0011）

- **时间段**：2026-08-24。
- **动机**：`SwiftInterfaceBuilderOpaqueTypeProvider` 把 opaque 参数上的 same-type
  约束无差别分发给组合里每个协议，产出 `some Swift.Equatable<[A]>` 这类非法 Swift
  （`Equatable` 没有任何 associated type）。fixture `functionNested` 长期携带此错误
  输出，E2E 注释甚至把它当预期描述。
- **关键决策**：
  - **约束按 anchor 协议逐条归属**：subject mangling 本就带声明协议（`ST` 标准替换 /
    symbolic reference），demangler 保留在 `dependentAssociatedTypeRef` 第二个
    child——「信息不够」的旧印象失实，丢信息的是打印端。
  - **归属四步**：anchor 直接命中（纯身份比对，离线 bind 可判）→ refine 闭包命中 →
    名字兜底（恢复编译器塌缩的等价类，要求候选唯一**且 anchor 在组合外**——塌缩与
    未 pin 在 descriptor 里逐字节同形，anchor 在组合内时兜底会捏造 sugar）→ 信息
    缺失不挂（宁缺毋滥）。
  - **协议事实经「descriptor 可达性」两问解析**：`resolvedContent` 把提案的三层
    （本模块 descriptor / 内置表 / 进程内跨镜像）自然塌并——可达 descriptor 读
    requirement signature + associated type 名单，不可达走内置 stdlib 表；primary
    名单与顺序只有内置表能给（SE-0346 无运行时痕迹）。
  - **接受两种 reader 输出深度差异**：离线拿不到外部协议内容时诚实降级不挂，进程内
    跨镜像严格增量；离线依赖闭包另立后续提案。
- **落地模块**：`SwiftInterface`（`OpaqueSameTypeConstraint` / `ProtocolFactsResolver` /
  `BuiltinStandardLibraryProtocolFacts` + provider 重写）；fixture 新增四场景
  （名字兜底防捏造、模块内 refine 闭包、跨镜像 refine 闭包、多 primary 顺序）与
  `SymbolTestsHelper` 跨镜像协议对；E2E 断言收紧 + MachOImage 侧新 suite。
- **文档**：[0011-opaque-primary-associated-type-attribution.md](../Evolutions/0011-opaque-primary-associated-type-attribution.md)、
  [OpaquePrimaryAssociatedTypeAttribution.md](OpaquePrimaryAssociatedTypeAttribution.md)、
  [TaskReports/2026-08-24-opaque-primary-associated-type-attribution.md](TaskReports/2026-08-24-opaque-primary-associated-type-attribution.md)。
- **对应版本**：`0.17.0`。

---

## 47. 演进并集注解接口 SwiftEvolutionInterfaceBuilder（提案 0013）

- **时间段**：2026-08-25。
- **动机**：`swift-section evolution` 唯一的人读输出是 `ABIEvolutionReporter` 的
  「位图 + 事件行」lineage 清单——不是代码的形状，成员脱离容器语法上下文，且只有
  变化没有幸存者，判断一次删减的严重性无从对照。两版本场景 `diff --interface`
  早已解决同类问题，N 版本没有对应物。
- **关键决策**：
  - **并集接口 + 生命周期注解**：所有版本声明的并集只渲染一次（每条由最后存在
    版本的模型与 printer 渲染），行尾 `// [●●○] removed in 26.0` 注解，没注解 =
    全程存在未变；否掉逐 transition 串联与「最新版 + since」两形态。
  - **注解事实唯一来源是 `ABIEvolution`**：渲染器按 `ABIKey`（与 `ABIDiffer`
    冻结快照完全同构的构造）查 lineage，不自行推导事件——接口视图、清单报告与
    JSON 永不各说各话；lineage 查不到就是「未变」裁决（依赖 changes-only 契约）。
  - **全二进制输入**：快照只有单行签名，interface 模式直接拒收（与
    `diff --interface` 同款约束）；混用降级留作后续提案。
  - **公开面双类型**（2026-08-26 按用户指正修订）：运行时 N 的擦除类
    `AnySwiftEvolutionInterfaceBuilder`（逐版本擦除，`[MachO]` 数组 init 与
    函数位 pack init 全平台可用，CLI 走它）+ pack 泛型 façade
    `SwiftEvolutionInterfaceBuilder<each MachO>`（编译期定形；pack 在类型泛型
    参数表被编译器强制 `@available(macOS 14…)`，构造即擦除、行为逐字节一致）。
    实测钉住：函数位 pack 不需要 availability 门；same-element 约束
    （`repeat each MachO == M`）当前工具链不支持，运行时 N 无法落在 pack 类上。
  - **modified 只渲染最新代际**：旧形态进注解短语（`modified in X: 旧 → 新`；
    两侧文本相同省箭头），同一成员不裂多行，接口主体保持合法 Swift 的形状。
- **落地模块**：`SwiftInterface`（`SwiftEvolutionInterfaceBuilder` / `Renderer` /
  `EvolutionMarking` / `EvolutionAnnotationIndex` / `EvolutionVersionRendering` /
  `EvolutionLine`）、`swift-section`（`evolution --interface` + 事件类别着色）；
  测试为格式层/注解索引单测 + 三版本即时编译 fixture 的端到端 suite +
  CLI 校验规则钉子。
- **文档**：[0013-swift-evolution-interface-builder.md](../Evolutions/0013-swift-evolution-interface-builder.md)、
  [ABIEvolutionDesign.md](ABIEvolutionDesign.md)（第五批增量一节）、
  [TaskReports/2026-08-25-swift-evolution-interface-builder.md](TaskReports/2026-08-25-swift-evolution-interface-builder.md)、
  README `evolution` 一节、术语表新增「union interface」「lifecycle annotation」。
- **对应版本**：`0.17.0`。

---

## 48. issue #115/#116：同名私有类型成员归属 + foreign struct 保护收窄

- **时间段**：2026-08-26。
- **动机**：外部报告两个问题。#115：`dump` 把同名但私有判别符不同的类型
  （SwiftUI 的两个 `(ArchivableDisplayList in _…)`）的 init/方法互相混入——
  成员索引的字符串 key 用 `.interfaceTypeBuilderOnly` 打印、判别符被剥掉，
  dump 走的 name-only 查询把同名桶下所有类型节点的符号拍平（0.14.0 起即有，
  非回归）。#116：0.16.0 的 foreign struct 保护（`5a6d5b0`，防 `Decimal`
  bitfield 类 confident-wrong-offset）在 size/stride/alignment 任一不等时全字段
  降级，误伤 `#pragma pack(4)` 的 `__C.CMTime`——只有聚合 alignment 不同，
  偏移 0/8/12/16 本来正确。
- **关键决策**：
  - **#115 查询侧带 node，不动 name key 格式**：dump 三个 dumper demangle 出
    descriptor 上下文节点改走 `node:` 重载；横向排查补掉 interface 路径三处漏网
    （deinit/destructor 的 name-only `.first`、thunk 属性交叉标注、
    `typeInfoByName` last-wins——后两者索引补上第三层节点 key）。name-only
    重载保留为文档化的聚合语义。
  - **#116 用「紧密排列证明」收窄而非报告者建议的「只差 alignment 就放行」**：
    每字段偏移恰等于前序 size 累计和、且累计和恰等于 builtin 整型 size 时，
    两边都被迫是同一种紧密顺序排列，偏移不可能错——比宽条件可证明，
    且不依赖 size/stride 逐项相等。`Decimal`/`PathData` 照旧降级。
  - **fixture 防优化两件套**：`@_optimize(none)` 保未特化成员符号（否则只剩
    `Tf4nd_n` 特化 thunk）、anchor 装箱 `Any` 保 descriptor（首版 fixture 实测
    整个私有类型被 Release 优化删除）。
- **落地模块**：`MachOSymbols`（索引结构 + 四个 node 重载）、`SwiftDump`（三个
  dumper）、`SwiftDeclaration`/`SwiftIndexing`（三处漏网）、`SwiftLayout`
  （`fieldOffsetsProvenByTightPacking`）；fixture 新增三文件
  （`PrivateDoppelgangers` 对 + `ForeignPackedTime`），基线全量重生成
  （纯偏移漂移）。
- **文档**：[PrivateTypeMemberAttribution.md](PrivateTypeMemberAttribution.md)、
  [StaticLayoutEngine.md](StaticLayoutEngine.md)（收窄条件补记）、
  [TaskReports/2026-08-26-issue-115-116-private-member-attribution-and-packed-foreign-struct.md](TaskReports/2026-08-26-issue-115-116-private-member-attribution-and-packed-foreign-struct.md)。
- **对应版本**：`0.17.0`。

---

## 49. 统一 diff / evolution 接口渲染器的结构遍历核心（提案 0014）

- **时间段**：2026-08-26。
- **动机**：`SwiftDiffableInterfaceRenderer`（602 行）与 `SwiftEvolutionInterfaceRenderer`
  （525 行）是同一个结构遍历写了两遍——两段逐字节相同、两路匹配算法互为 N=2 特例、
  八个成员构造器机械平行；且同一条成员级修复要打两遍：evolution 路刚修完的 accessor
  块双重缩进在 diff 路上原样存在，根因正是「diff 成员按真实 level 渲染」这条无谓差异。
- **关键决策**：
  - **遍历器管结构、策略管呈现**：共享核心 `InterfaceUnionWalker`（N 路匹配与并集
    排序、extension 容器拆分、成员构造、`MemberCategory.allCases` 调度、body 组合序）
    以 `InterfaceUnionEmitting` 策略参数化；diff 策略保留真正两侧的语义
    （`HeaderOutcome` 配对、`-`/`+` 成对与同渲染折叠），evolution 策略保留注解
    查表与锚点。格式层（`DiffMarking` / `EvolutionMarking` / 两个 assembler）
    语义真不同，**不合**。
  - **成员发射统一 printer level 0**：diff 路的 accessor 块双重缩进随之消失
    （修前必红回归测试 `DiffMemberIndentationTests` 钉住三种 marker 侧的相对缩进）。
  - **匹配 first-wins 全面对齐 `ABIDiffer.keyed`**：旧 diff 的发射循环对新侧同 key
    重复项会重复发射（与其查表字典的 first-wins 自相矛盾），统一后连发射也
    first-wins；header 失败事件测试的注入手法相应从 append 改 replace。
  - **公开 API 零破坏**：`SwiftDiffableInterfaceRenderer<OldMachO, NewMachO>` 保留为
    外壳、构造即擦除；擦除接缝改中性名 `InterfaceVersionRendering` /
    `InterfaceVersionUnit`（新增接收已建 builder 的构造口供 diff 外壳用）。
  - **验收不跑 rendering A/B**：`SwiftPrinting` 与主 dump/interface 路径零改动，
    A/B 覆盖的正是不动的那条路；判断依据写入提案。
- **落地模块**：`SwiftInterface` 单模块（新增 `InterfaceUnionWalker`；两个渲染器
  改写为策略；`EvolutionVersionRendering.swift` 更名 `InterfaceVersionRendering.swift`）。
  库侧净 −256 行（671+/927−，且两渲染器只剩策略）。附带测试基建发现：纯 struct 的即时编译 fixture dylib 没有
  `__DATA` 段，pinned MachOKit 解析其 chained fixups 会越界崩溃——fixture 必须带
  至少一个 class（已记入 AGENTS.md Test Environment）。
- **文档**：[0014-unify-interface-renderers.md](../Evolutions/0014-unify-interface-renderers.md)、
  [TaskReports/2026-08-26-unify-interface-renderers.md](TaskReports/2026-08-26-unify-interface-renderers.md)、
  AGENTS.md（`InterfaceUnionWalker` 条目 + fixture 地雷）、术语表新增「emission strategy」。
- **对应版本**：`0.17.0`。

---

## 50. PR #118 code review 修复批次（同名私有类型归属的第二轮清扫）

- **时间段**：2026-08-27。
- **动机**：对 PR #118 跑 code review 产出 15 条 finding，经第二会话按四问复核后收敛为
  三族真问题。其中两族同源：提案 0006（`final` 恢复）与 0007（扩展容器归并）都是
  08-22 的代码，而 issue #115 的 node 化清扫（`a77db414`）是 08-26 —— 清扫按当次 diff
  涉及的函数走，恰好绕过了这两处早写的代码。
- **关键决策**：
  - **协议附着改结构化键控**：`unifyExtensionContainers` 的临时查找表 key 从
    `ProtocolName.name`（打印名，已剥离 private discriminator）换成 `ExtensionName`
    值（`Hashable` 本就结构化，`ProtocolName.extensionName` 现成可用）。原状不只是挂错——
    附着是**赋值**不是 append，碰撞时输者的整桶成员先被标记移出顶层 extensions 块、
    再被赢者覆盖出附着位，**从输出中彻底消失**，且哪桶倒霉取决于迭代序。
    失败模式经设计：结构对不上则附着整体失效、退回 main 行为（不丢数据），
    而既有的 `protocolExtensionBlockTrailsItsProtocol` 会立刻变红。
  - **`final` 恢复的 5 处改 node 匹配，但明确记录「复现不可达」**：实测三条独立理由
    —— Swift 拒绝同名 `internal`/`private` 配对；`private` class 不发 `Tq` 方法描述符
    符号；`private` class 的存储属性访问器在 Release 下不存在，而 `@objc` 门控只作用于
    存储字段。仍然修（严格更安全、与 PR 自身在相邻代码声明的不变量一致、无碰撞时零
    行为差异），但配防回归钉子而非复现测试，完整论证落 `ReviewAdjudications.md` A22，
    避免下一轮 review 重复找复现。这一条推翻了复核方的「确认需修」定性 —— 真实性成立、
    可达性不成立。
  - **两条 review 发现终审为误报**：walker 的 first-wins 发射是本账本第 49 节记录在案的
    deliberate 改动（A20）；`symbolCount` 折叠 0 的触发机制是死代码（A21）。
  - **顺带修掉测试自身的同类缺陷**：`memberCarryingContainerIdentitiesAreUnique` 也用
    去 discriminator 的字符串拼身份键，把两个合法不同的同名私有协议容器报成重复容器。
- **落地模块**：`SwiftIndexing`（归并键）、`SwiftDump` + `SwiftDeclaration`（`final` 5 处）、
  `MachOSymbols`（补两个缺失的镜像重载：`thunkAttributeMembers` 的 `Node` 版、
  `methodDescriptorMemberSymbols` 的 `NodeReference` 版）、`SwiftPrinting`（删一行多余
  `BreakLine()`）。夹具 `SymbolTestsCore` 扩同名 `private protocol` 对与 `private class` 对。
- **文档**：[TaskReports/2026-08-27-pr118-review-fixes.md](TaskReports/2026-08-27-pr118-review-fixes.md)、
  [ReviewAdjudications.md](ReviewAdjudications.md) A20–A22、
  [PrivateTypeMemberAttribution.md](PrivateTypeMemberAttribution.md)（两条追记，证否原文
  「当时踩坑的全部位置」的完备性声明）、
  [ExtensionContainerUnification.md](ExtensionContainerUnification.md)（结构化键控一节）。
- **对应版本**：`0.17.0`。

---

## 51. MachOSymbols 文档批次的「说人话」重写

- **时间段**：2026-08-28。
- **动机**：用户核对 MachOSymbols 模块文档现状时反馈这批文档「不说人话，看都看不懂」——压缩长句、括号嵌套、行话无解释，只有写它的人读得懂。同日早间刚完成同批文档的过时点修正（技术内容层面），本批解决可读性层面。
- **落地**：7 份文档表述层重写，技术内容、实测数据与裁决结论零改动。5 份 Internal 文档（NodeStoreMigrationPlan / NodeStoreMigrationOpenIssues / SymbolIndexStoreMemoryOptimization / SharedNodeStoreMigration / MetadataReaderCacheRetirement）全文重写：每份加导读（讲什么、结论是什么、谁该读）、每节先结论后细节、长句拆短、行话首现展开一句并链术语表、内部编号首现带说明；问题台账每条补「一句话」状态导语（是什么 / 什么状态 / 为什么）。2 份提案（0001 / 0003）按「提案是决策快照、落地后不改写正文」惯例正文不动，头部各加一段标注为落地后补写的「一页导读」。`Documentations/README.md` 的 7 条索引描述同步改写为一至三句人话。
- **关键决策**：提案正文不改写——快照惯例优先于可读性，导读段是与惯例相容的加法；改写规范硬性要求「事实零丢失」，每份完成后逐一对照旧版全部反引号标识符与数字自查通过。
- **对应版本**：`0.17.0` 之后未发布区间。

---

## 52. RuntimeMetadataTypeBuilder —— TypeBuilder 的首个生产 conformer

- **时间段**：2026-08-30。
- **动机**：swift-demangling 已完整移植上游 `TypeDecoder.h`（`TypeDecoder<Builder: TypeBuilder>`
  遍历器 + `TypeBuilder` 协议），但生产侧没有任何 conformer。本项目进程内的 node → 活
  metadata 一直靠「remangle 成字符串 → `swift_getTypeByMangledNameInContext`」往返，该入口
  要求 mangled 字节在可寻址内存、上下文与实参按运行时约定摆放，且无法表达任意合成的类型
  表达式节点。
- **关键决策**：
  - **对标运行时 `DecodedMetadataBuilder`（`MetadataLookup.cpp`）逐路径移植语义**，不发明
    新模型：nominal 统一走 bound-generic 路径、key-argument 收集按 `_gatherGenericParameters`
    + `_checkGenericRequirements` 形状（父级 written args 从 parent metadata 读回、key 参数
    metadata 先行、PWT 按 requirement 顺序经 `swift_conformsToProtocol`）、组合期用
    `MetadataState.abstract`（容环）、顶层 `swift_checkMetadataState` 强制补全。
  - **不复用 `GenericSpecializer`**：其 `makeRequest` 为每个参数急切枚举候选（无约束参数 =
    全镜像每类型一个 Candidate）、PWT 解析硬依赖 indexer——交互流形状，不适合逐节点解码。
  - **命名节点是主路径**：本项目 `MetadataReader` 从不产出 `.typeSymbolicReference`（context
    引用都解析成命名树）。解析链 = 注入的 `nominalTypeDescriptorResolver` seam → 非泛型走
    运行时按名查询 → 标准库常用泛型内置描述符表（经已知实例化的 metadata 反查）。
  - **ObjC class 的 canonical 形态是 realized class 指针本身**（`swift_getInitializedObjCClass`）：
    `swift_getObjCClassMetadata` 的 wrapper 是另一个 metadata 身份，会分裂泛型实例化缓存，
    且在测试进程里打印 wrapper 直接 SIGSEGV——探针实测按名查询返回的就是 class 指针。
  - **诚实拒绝面**（typed `TypeLookupError`，绝不造值）：SIL 系、parameter pack、value
    generic 实参、opaque 返回、constrained/extended existential、dynamic Self、非 key 父级参数。
  - requirement subject（`A` / `A.Element`）用携带 written-args 绑定环境的嵌套 builder
    **自举解码**，dependent member 经 `swift_getAssociatedTypeWitness` 解析。
- **落地模块**：`SwiftInspection`（`RuntimeMetadataTypeBuilder`）、`MachOSwiftSectionC`
  （补桥 `swift_checkMetadataState` / `swift_getTupleTypeMetadata` / `swift_getFunctionTypeMetadata`
  + weak 的 extended 变体 / `swift_getMetatypeMetadata` / `swift_getExistentialMetatypeMetadata`
  / `swift_getExistentialTypeMetadata`）。验证：`RuntimeMetadataTypeBuilderTests` 往返 parity
  （`_mangledTypeName(T.self)` → demangle → builder → 与 `T.self` 指针相等），覆盖标准库泛型、
  结构类型、ObjC、约束泛型 PWT、assocty witness、嵌套泛型父级实参与 typed error 拒绝。
- **文档**：[../Evolutions/0012-in-process-metadata-type-builder.md](../Evolutions/0012-in-process-metadata-type-builder.md)、
  [TaskReports/2026-08-30-runtime-metadata-type-builder.md](TaskReports/2026-08-30-runtime-metadata-type-builder.md)。
- **对应版本**：未发布（0.17.0 之后）。

---

## 53. TypeNameResolvable 角色化拆分（提案 0015）

- **时间段**：2026-09-01，单日单批。
- **动机**：用户指出 printer 外挂查询解析器的注册协议 `TypeNameResolvable`（三方法全带默认
  `nil` 实现）违反 ISP 与 OCP，核实成立——没有任何真实 provider 实现全部三个方法，且每加
  一个查询能力都要修改公共契约并波及继承链。
- **关键决策**：拆成空标记协议 `TypeNameResolving` + 三个**无默认实现**的单方法角色协议
  （`ModuleNameResolving` / `CImportedNameResolving` / `OpaqueTypeResolving`），签名漂移
  从静默脱钩变回编译期报错；printer 注册时按角色分箱（`as?` 不进打印热路径，`moduleName`
  查询不再逐个问只会回 `nil` 的 opaque provider）；`SwiftInterfaceBuilderExtraDataProvider`
  与 resolver 概念解耦为纯生命周期钩子（用户点破「继承标记协议」与原病灶同构），setup-only
  provider 合法化；旧协议删名不留 typealias（别名会让旧 conformer 静默编译通过但永远不被
  调用）。消费端聚合接口 `NodePrintableDelegate` 有意保持胖——printer 是唯一 conformer 且
  真要回答全部查询。
- **落地模块**：`SwiftPrinting`（角色协议 + 注册分箱）、`SwiftInterface`（provider 协议
  解耦 + 按能力转发）、`TypeIndexing`（conformance 声明）。验证：构建绿，
  `SwiftInterfaceTests` 131/131（含字节级 interface 快照）+ `SwiftDumpTests` /
  `SwiftSectionCommandTests` 97/97，输出逐字节不变。
- **文档**：[../Evolutions/0015-type-name-resolver-role-split.md](../Evolutions/0015-type-name-resolver-role-split.md)、
  [Modules/SwiftInterface.md](Modules/SwiftInterface.md)（`SwiftInterfaceBuilderExtraDataProvider` 条目同批改写）。
- **对应版本**：未发布（0.17.0 之后）。

---

## 54. Interface 只打印导出声明（提案 0016）

- **时间段**：2026-09-02，单日单批。
- **动机**：用户要求「SwiftInterface 只打印 exported 的方法和类型」。提案 0008 只在成员上打
  `// not exported` 标注，类型 / 协议 / 扩展层面没有任何导出判断，打印链路也没有过滤钩子。
- **关键决策**：过滤放**打印期**（用户选定；模型完整、diff / RuntimeViewer 不受影响），
  `SwiftDeclarationPrintConfiguration.printExportedDeclarationsOnly` + CLI `--exported-only`，只做
  interface。语义仍是 export trie 事实：`false` 才删、`nil` 一律留。类型 / 协议按描述符符号裁决，
  **先反查描述符 offset 处的符号、重整名只兜底且拒绝 `.extension` 上下文**——第一版纯重整名把带约束
  扩展里的公开嵌套类型误删（编译器只 mangle 扩展自己的 requirement，模型节点带完整签名）。扩展靠
  `printRoot` 从索引器表算出的 `ExportFilterScope` 裁决（strip 过的镜像里未导出类型零符号，符号推不出
  「本镜像内」）；普通扩展被清空整块删、conformance 扩展留 `{}`。三个打印入口拆成「过滤壳 + builder
  体」，被过滤定义不发 print 事件，被清空的扩展发成对事件。存储属性按 accessor 判定（用户选定）。
- **落地模块**：`SwiftPrinting`（`+ExportFilter.swift` 新文件 + 三入口 + 成员 / 字段循环）、`SwiftInterface`
  （`printRoot` 装 scope + 全局块过滤）、`swift-section`（flag）。验证：三套 22 测试全绿（`SymbolTestsCore`
  端到端 12 例 + 即时编译 library-evolution fixture 7 例覆盖 `internal` 形态 + CLI 3 例）；fixture 全量交叉验证
  378 处标注声明零残留、新增行仅 `{` → `{}`；`SwiftInterfaceTests` / `SwiftSectionCommandTests` /
  `SwiftDiffingTests` 回归绿，默认输出逐字节不变。
- **文档**：[../Evolutions/0016-exported-only-interface.md](../Evolutions/0016-exported-only-interface.md)、
  [ExportedOnlyInterfaceFiltering.md](ExportedOnlyInterfaceFiltering.md)、
  [TaskReports/2026-09-02-exported-only-interface.md](TaskReports/2026-09-02-exported-only-interface.md)、
  Glossary 新术语「exported-only 过滤」。
- **对应版本**：未发布（0.17.0 之后）。

---

## 55. 依赖闭包下沉为 MachODependencies 模块（提案 0017）

- **时间段**：2026-09-02，单日单批。
- **动机**：用户要求「把目前的依赖闭包抽出来，方便给其他功能使用」。仓库里有两套互不复用的「找依赖二进制」
  实现：`SwiftLayout` 的传递闭包（BFS + bare name 去重 + cache 一次性索引，遍历与定位器文件私有）与
  `SwiftInterface.SwiftInterfaceBuilderDependencies`（一层直接依赖、按 install path 精确匹配，供 TypeIndexing）。
- **关键决策**：两套合并（用户选定），落点为本仓库新底层 target `MachODependencies`（用户选定；备选 sibling 包
  MachOKitExtensions），只依赖 MachOKit + MachOKitExtensions，由 `MachOFoundation` re-export。API：`DependencySearchPath`、
  `DependencyLoadName.bareImageName(of:)`、`DependencyLocating` + `InProcessDependencyLocator` / `FileDependencyLocator`、
  `DependencyClosure`（`.direct` / `.transitive`，顺序是契约，未解析进 `unresolvedLoadNames`，坏搜索路径进
  `searchPathLoadFailures`，不抛不记日志——模块在事件层之下）。匹配规则取两侧并集：**install path 精确优先，bare name
  排序兜底**（`DyldCacheImageSearchMode.matchRank`），消除旧 SwiftLayout 定位器在 macOS cache 上可能先选中 Catalyst
  SwiftUI 的错配；fat 显式文件取 root 同架构 slice。SwiftInterface **保持只取直接依赖**（TypeIndexing 成本随清单线性增长），
  并顺带修掉其 `MachOImage` 版把完整 load path 喂给按 bare name 匹配的 `MachOImage(name:)`、从诞生起解析为空的静默
  bug（仓库内与下游均无调用方）。旧名 `LayoutDependencySearchPath`（typealias）、`DependencyPath`（`searchPath` 转换）
  与 `init(machO:paths:eventHandlers:)` 标 deprecated 保留一个版本。
- **落地模块**：`MachODependencies`（新，5 文件）、`MachOFoundation`（re-export）、`SwiftLayout`（三个工厂改薄包装 +
  `dependencyClosure(_ closure:)`）、`SwiftDeclarationRendering`（`StaticLayoutDependencyResolution` 关联值换型）、
  `SwiftInterface`（薄包装 + `init(closure:)` + `unresolvedLoadNames`）、`swift-section`（`--resolve-c-module-names`
  精确报告未解析依赖）。测试：新 `MachODependenciesTests`（归一规则与 `MachOImage(name:)` 契约、direct / transitive /
  BFS 前缀 / 去重 / 未解析 / 坏路径 / 自定义定位器、宿主 cache 精确优先与 Catalyst 降级）、
  `SwiftInterfaceBuilderDependenciesTests`（image 版非空回归、direct 语义、`init(closure:)` 保留遍历）；既有
  `DependencyClosureLayoutTests` 端到端不动。验证：全量 1612 测试仅 2 个已知 flaky；带布局注释的 dump / interface
  对 SwiftUI / SwiftUICore / SwiftData / Combine 双侧 8 组逐字节一致；同依赖版本下耗时持平（首轮 2.5× 的「回归」
  是候选 scratch 解析到更新的 swift-demangling 0.6.1 / FrameworkToolbox 0.11.0 所致；二分确认为 swift-demangling 0.6.1 的
  `StackSafeExecutor` QoS 改动，且默认 dump / interface 路径同样慢 3–4 倍，升级前须上游先修——教训进 AGENTS.md）。
- **文档**：[../Evolutions/0017-macho-dependencies-module.md](../Evolutions/0017-macho-dependencies-module.md)、
  [Modules/MachODependencies.md](Modules/MachODependencies.md)、
  [TaskReports/2026-09-02-macho-dependencies-module.md](TaskReports/2026-09-02-macho-dependencies-module.md)、
  Glossary 新术语「bare image name」「dependency closure」、AGENTS.md 模块图与条目、
  `StaticLayoutDependencyClosure.md` 迁移指引。
- **对应版本**：未发布（0.17.0 之后）。

---

## 56. ABI 层自包含（提案 0018）

- **时间段**：2026-09-03。
- **动机**：`MachOSwiftSection`（ABI 模型）反向依赖符号索引——五个描述符的 Layout 里是
  `RelativeDirectPointer<Symbols?>`，`Symbols` 的 `Resolvable` 实现走 `SymbolIndexStore.shared`，
  一次 ABI 访问就触发整镜像的符号扫描与 demangle；`SymbolOrElementPointer` 又把 `MachOSymbols.Symbol`
  带进每一种上下文指针。下游 MachOKitUI 为此把进程全局开关 `resolvesSymbolUsingIndexStore` 强行置
  false。顺带发现 `ReadingContext` 那条腿在把机器码当 `Symbols` 结构体读（红测试：context 腿
  `offset` 为 -2999674702252736512，MachO 腿 5624）。
- **关键决策**：自包含到包图级别（用户定）；描述符只暴露 `implementationOffset` /
  `implementationAddress(in:)`，符号归属作为扩展上移 `SwiftInspection`；`Symbol` / `Symbols` /
  `SymbolOrElement` 下沉 `MachOResolving`，`MachOSymbolPointers` 并入 `MachOPointers`；新增底层伞模块
  `MachOBase`（163 个文件的一行 import 替换）；`Demangling` 依赖一并摘掉（前缀判断与 `__C` 常量本地化，
  `ManglingPrefixTests` 钉住等价）；async 版 `symbols(offset:)` 删除而非废弃（async 上下文会优先绑定它）。
- **落地模块**：`MachOResolving`、`MachOPointers`、`MachOBase`（新）、`MachOSymbols`、`MachOFoundation`、
  `MachOSwiftSection`、`SwiftInspection`、`SwiftDeclaration`、`SwiftDump`、`MachOFixtureSupport`，
  `MachOSymbolPointers` 删除；16 个 target 补上原本只靠传递拿到的 `MachOFoundation` 声明。
- **关联文档**：[提案](../Evolutions/0018-self-contained-abi-layer.md)、
  [SelfContainedABILayer.md](SelfContainedABILayer.md)、
  [TaskReports/2026-09-03-self-contained-abi-layer.md](TaskReports/2026-09-03-self-contained-abi-layer.md)。
- **对应版本**：0.19.0（破坏性 API 变更，见 Changelog；0.18.0 写好后未发布，内容并入 0.19.0）。

## 2026-09-03 大栈任务执行器接入与跨版本并行（提案 0019 large-stack-executor-and-cross-version-parallelism）

- **时间段**：2026-09-03。
- **动机**：用户问「整个库都使用 async 环境是否可行」。调研结论：这个库的 async 是签名上的 async，
  真正的开销在打印路径——每次 `printSemantic` 都跳到 swift-demangling 的 8 MB 大栈线程再用信号量
  停住协作线程（release 每次 8–21 µs，1.14–2.28×）；索引侧已用同步 `withLargeStack` 摊掉，打印循环
  因为是 async 包不住。多版本 `prepare` 串行而各版本彼此独立。全库 async 化不是答案（撞 `deinit` /
  getter / `Hashable` 不能 `await`、MachOKit 同步、`Node` 非 `Sendable`，且协作线程 512 KB 让探测
  100% 不过）。
- **关键决策**：执行器归上游（swift-demangling 提案 0014，随 0.6.3 发版：`StackSafeExecutor.taskExecutor`，
  16 MB 线程、与 8 MB 跳转池分池共码）；本库在库入口自装偏好（`MachOSymbols.LargeStackTaskExecution.run`），
  宿主零改动；macOS 15 以下静默回退；跨版本并行默认开、窗口取核数（`prepare(maximumConcurrentPreparations:)`、
  CLI `--jobs`），版本内并行不做（MachOKit 共享 FileHandle）；pin 抬到 0.6.3 跳过 0.6.1。
- **落地模块**：`MachOSymbols`（`LargeStackTaskExecution`）、`Utilities`（`concurrentMap(maximumConcurrency:)`）、
  `SwiftIndexing`、`SwiftInterface`、`SwiftPrinting`、`SwiftDump`、`swift-section`。
- **关联文档**：[提案](../Evolutions/0019-large-stack-executor-and-cross-version-parallelism.md)、
  [LargeStackTaskExecutorAdoption.md](LargeStackTaskExecutorAdoption.md)、
  [TaskReports/2026-09-03-large-stack-executor-and-cross-version-parallelism.md](TaskReports/2026-09-03-large-stack-executor-and-cross-version-parallelism.md)、
  Glossary 新术语「large-stack executor（大栈执行器）」。
- **对应版本**：0.19.0（依赖下限 swift-demangling ≥ 0.6.3，见 Changelog）。

---

## 2026-09-06 vtable 槽归属改用 method descriptor 符号（提案 0020 vtable-slot-attribution-via-method-descriptor-symbols）

- **时间段**：2026-09-06。
- **动机**：用户在 Hopper 里看 `SwiftUI.GraphHost`（iOS 18.5 simruntime 的 SwiftUICore）的 vtable，
  与 `dump` 输出对不上。查证属实：槽 26–29 四条全错，真值是 `instantiateOutputs` /
  `uninstantiateOutputs` / `timeDidChange` / `isHiddenForReuseDidChange`，dump 打的是
  `isHiddenForReuseDidChange` 加三条属于嵌套 struct `GraphHost.Data` 的协程 resume 函数。根因是归属
  主源选错——靠实现地址反查符号，而 identical code folding 把字节相同的函数体折叠到一个地址
  （`0x9330` 上 2878 个符号），这个映射没有逆；叠加 `first(of: .class)` 把嵌套类型的成员认作本类的。
  影响面：171 个非泛型带 vtable 的类 / 512 个槽里，16.2% 的槽实现地址上有多个符号，14.1% 与别的槽
  共享同一地址（必然至少错一个）。
- **关键决策**：归属主源改用 method descriptor 自身的 `Tq` 符号（每成员一个、位于 descriptor 自身
  地址、ICF 免疫；提案 0006 已确认这条性质，但只当否定证据用），实现地址反查降级为回退。**只用于类
  自己的 `MethodDescriptor`**——override descriptor 指向的是父类 descriptor，用那个身份会让
  `override` 关键字整个消失（joinKey 匹配的是本类成员符号），实测撤回。协议侧同类修改也撤回：
  `base conformance descriptor` 这类要求描述符没有 entity 节点，按声明上下文匹配会整批丢弃
  （SwiftUICore 协议输出 1033 行退化）。不可归属槽保留猜测名但加注归属不确定；implementation 为 null
  的槽是 ABI 墓碑（metadata 绑到 `swift_deletedMethodError`），打印 `Tq` 还原的名字并注明无实现。
- **落地模块**：`SwiftInspection`（`Descriptor+MethodDescriptorSymbols`、`Node+DeclarationContext`）、
  `SwiftDump`（`ClassDumper`）、`SwiftDeclaration`（`TypeDefinition` / `OverrideSymbolMatcher`）、
  `SwiftDeclarationRendering`（两条新注释）。
- **关联文档**：[提案](../Evolutions/0020-vtable-slot-attribution-via-method-descriptor-symbols.md)、
  [TaskReports/2026-09-06-vtable-slot-attribution.md](TaskReports/2026-09-06-vtable-slot-attribution.md)。
- **对应版本**：0.19.0（改变渲染输出，见 Changelog）。


## 2026-09-09 Type / Protocol Definition 的导出标志（提案 0024 exported-declaration-flag）

- **时间段**：2026-09-09。
- **动机**：「这个声明在不在镜像的 export trie 里」这个事实由提案 0008（标注）与 0016（过滤）建立，
  但只活在 `SwiftDeclarationPrinter` 的私有裁决里。宿主要在类型列表里逐行标注导出与否就拿不到它，
  只能自己重写一遍；打印器内部也重复——`printRoot()` 打开 `--exported-only` 时
  `installExportFilterScope` 把全镜像类型 / 协议裁决一遍，每个类型打印时再裁决一次。
- **关键决策与取舍**：
  - **事实下沉到模型，按四态枚举暴露**。`TypeDefinition.exportStatus` / `ProtocolDefinition.exportStatus`
    （`ExportStatus`：`exported` / `notExported` / `imageHasNoExportInformation` /
    `descriptorSymbolNameUnresolvable`），构造期一次算好、`let`。用户否掉了 `Bool?`：三态封死，
    且把两个性质不同的「无从判断」压在同一个 `nil` 里——前者是镜像级（没有 export trie，任何声明都判不了），
    后者是声明级（trie 正常，只是这一条的名字重整不可信）。便利投影 `isExported: Bool?` 与
    `isDefinitelyNotExported` 保留旧形状的调用点。
  - **索引期无条件填充，不设开关**。先实测再决定：dyld shared cache 与 iOS 18.5 模拟器的 SwiftUICore、
    进程内 libswiftCore、`SymbolTestsCore` 四个镜像共 8171 条类型 / 协议声明，**第 1 腿（描述符 offset 处的符号）
    100% 命中**——那条贵的「重整名 + 查 trie」兜底一次都没触发，两个无从判断的 case 也一个都没出现；
    裁决总耗时占 `prepare()` 的 0.15% 以内（3992 个类型 28 ms vs 18.16 s）。一个默认关闭的开关只会让宿主必须记得打开。
  - **打印器改为转发，公开签名不动**。`exportVerdict(forTypeDefinition:/forProtocolDefinition:)` 仍返回 `Bool?`
    （读 `exportStatus.isExported`），`installExportFilterScope` 只筛 `isDefinitelyNotExported`，
    `printRoot()` 那趟全镜像重算消失。成员级 / 字段级 / 扩展级判定完全不动——判据不同（派生符号、目标归属）。
  - **特化定义继承原型的值**：同一个 descriptor 即同一个事实，重算只会得到同样的答案。
  - **不进 ABI 快照**：导出与否是 symbolication / 构建配置状态，不是 ABI 事实，写进快照会让同一份二进制在
    strip 前后 diff 出假变更。
- **落地模块**：`SwiftDeclaration`（新 `ExportStatus.swift`，`TypeDefinition` / `ProtocolDefinition` 各加一个 `let`）、
  `SwiftSpecialization`（特化构造继承）、`SwiftPrinting`（`SwiftDeclarationPrinter+ExportFilter` 改为转发）。
- **关联文档**：[提案](../Evolutions/0024-exported-declaration-flag.md)、
  [ExportedOnlyInterfaceFiltering.md](ExportedOnlyInterfaceFiltering.md)（裁决来源一节）、
  [TaskReports/2026-09-09-exported-declaration-flag.md](TaskReports/2026-09-09-exported-declaration-flag.md)。
- **对应版本**：0.20.0（公开 API 新增，默认输出字节不变）。


---

## 2026-09-09 MetadataReader 符号引用解析去搜索化（提案 0021 metadata-reader-deterministic-node-extraction）

- **时间段**：2026-09-09。
- **动机**：用户对照上游 `swift/include/swift/Remote/MetadataReader.h` 问 demangle 部分是否过时，
  结论是不过时而是目标不同（上游的树喂 `TypeDecoder`，故意把地址留在节点里、不对齐 demangler 的
  形状；我们的树直接进打印器与 remangler）。顺带清掉 `MetadataReader.swift` 末尾一组早年写的
  `Node` 扩展：`.objectiveCProtocol` 分支用 `typeSymbol` 在整棵树里找第一个 `.type`，
  `.extension` 分支用 `extensionSymbol` 找第一个 nominal，另有无人调用的 `nodes(for:)`——写的
  时候不清楚字段的 ABI 形状，靠样本恰好都是那个形状没出错。
- **关键决策**：按 IRGen 写入的固定形状逐层取节点，对不上返回 nil 而不是继续往下钻。ObjC protocol
  引用记录的第二个字段是 `FlatUnique` 角色的 `So9NSCopying_p`，固定四层
  `Type → ProtocolList → TypeList → Type(Protocol)`；extension 的 `ExtendedContext` 是
  `getSelfInterfaceType()`（裸 nominal / `Array<A>` bound generic / protocol 的 `Self`），处理规则
  与运行时 `Demangle.cpp` 相同（去 `Type` 壳、四种 `BoundGeneric*` 再取一层），结果须满足
  `isAnyGeneric`。protocol extension 的 `Self` 保持 nil：类型不能嵌套在 protocol extension 里，
  该 descriptor 只经匿名上下文到达。现有样本输出逐字节不变。`\x0C` 引用此前零覆盖（fixture 的
  `A: NSCopying` 走 protocol 指针），用 macOS 15 目标的 on-the-fly fixture 补上。
- **落地模块**：`SwiftInspection`（`MetadataReader`）。
- **关联文档**：[提案](../Evolutions/0021-metadata-reader-deterministic-node-extraction.md)、
  [TaskReports/2026-09-09-metadata-reader-deterministic-node-extraction.md](TaskReports/2026-09-09-metadata-reader-deterministic-node-extraction.md)。
- **对应版本**：输出不变，无独立版本；0.20.0。

---

## 2026-09-09 `MetadataReader` 改名为 `SymbolicDemangler`（提案 0022 rename-metadata-reader-to-symbolic-demangler）

- **时间段**：2026-09-09。
- **动机**：对照上游 `swift/Remote/MetadataReader.h` 与 `RemoteInspection` 做能力盘点时，用户指出我们的
  `MetadataReader` 与 metadata 记录无关：它只按 mangled name / symbol / context descriptor /
  generic requirement 产出 demangle 后的 `Node`，symbolic reference 回镜像解析，对应运行时
  `ResolveAsSymbolicReference` 加 `_swift_buildDemanglingForContext`；上游同名类型的主业却是
  「从远程进程内存读 metadata 记录再交给 Builder」。名字是早年照抄的，现在改掉。
- **关键决策**：新名 `SymbolicDemangler`，不取 `DemanglingBuilder`（项目里 Builder 已专指
  `TypeBuilder` 一族）。留一个 `@available(*, deprecated, renamed:)` 的 typealias 过渡一个版本，
  RuntimeViewer 的一处调用不断。文件、私有缓存类型、测试文件与 suite 名同步改；AGENTS.md、术语表、
  README 索引更新；带日期的记录不改写，术语表负责新旧名对照。
- **落地模块**：`SwiftInspection`（`SymbolicDemangler.swift`）、全库调用点。
- **关联文档**：[提案](../Evolutions/0022-rename-metadata-reader-to-symbolic-demangler.md)、
  [TaskReports/2026-09-09-rename-metadata-reader-to-symbolic-demangler.md](TaskReports/2026-09-09-rename-metadata-reader-to-symbolic-demangler.md)。
- **对应版本**：输出不变；公开 API 改名；0.20.0，旧名保留一个版本。

---

## 2026-09-09 读取 TypeImportInfo，C 导入类型按运行时规则定名字和种类（提案 0023 type-import-info-identity）

- **时间段**：2026-09-09。
- **动机**：同一次能力盘点里排第一的缺口。C 导入类型描述符名字后面跟着 import info（ABI 名 /
  符号命名空间 / 关联实体名），我们只读了 flag。描述符推出的树与符号 demangle 出的树因此在名字和种类
  上不一致：`Decimal` 应是 `__C.NSDecimal` 的 typeAlias、`NSRange` 应是 `__C._NSRange`、CF 类是
  `__C.CGColorRef` 的 typeAlias、NS_ENUM 是 structure、合成错误类型带 relatedEntityDeclName。
  不一致会让按结构比对的符号 join 落空。
- **关键决策**：规则以运行时 `_swift_buildDemanglingForContext` 为准，不照抄 Remote 版——Remote 版只在
  import info 存在时把 tag 枚举改 structure，漏掉了没有 import info 的 NS_ENUM，而编译器实测
  `NSTextAlignment` 为 `So15NSTextAlignmentV`。ABI 层新增 `TypeImportInfo` 与
  `TypeContextDescriptorProtocol.typeImportInfo(in:)` 三态读法；`SymbolicDemangler` 的
  `cImportedTypeIdentity` 做四条改写；`SwiftLayout` 接受 `.typeAlias` 节点并按描述符种类分派
  （builtin 索引优先，CF 类一个指针）；`NodeTypeNaming` 把 typeAlias 当 nominal 索引，关联实体名按
  打印形式作键（`Node.identifier` 会退回到实体标签 `e`，所有合成错误 struct 会撞键）。接受默认输出里
  C 导入类型名字按编译器拼法变化；related entity 的 Swift 拼法回写留给 TypeIndexing 后续。
- **落地模块**：`MachOSwiftSection`（`TypeImportInfo`、`TypeContextDescriptorProtocol`）、
  `SwiftInspection`（`SymbolicDemangler`）、`SwiftLayout`（`StaticTypeLayoutResolver`、
  `NestedFieldOffsetTree`、`NodeTypeNaming`）。
- **关联文档**：[提案](../Evolutions/0023-type-import-info-identity.md)、
  [TaskReports/2026-09-09-type-import-info-identity.md](TaskReports/2026-09-09-type-import-info-identity.md)。
- **对应版本**：默认输出对 C 导入类型名字有可见变化；0.20.0。
- **后续修正（2026-09-10）**：RuntimeViewer 侧边栏实测暴露一处退化——嵌套在 `extension <C 类型>` 里的类型，其合成
  extension 的 `kind` 由 `Node.typeKind` 推导，而 typeAlias 树一律给 `.struct`，CF 类 `__C.AGSubgraphRef`
  的扩展因此从 Class 组掉到 Struct 组。修法：树是 `typeAlias` 时改问被扩展上下文的描述符
  （`SymbolicDemangler.extendedTypeContextDescriptor(forExtendedContext:in:)`），其余路径不变。同一次实测
  也证实 0023 没有丢类型：SwiftUICore 顶层对象 3202 → 3138，少的 64 个全是嵌套在 enum 命名空间下的
  struct/class 的重复 conformance 顶层条目（旧版 kind 推错才没并进类型），其余是 `__C` 改名。见
  [TaskReports/2026-09-10-c-imported-extension-kind-from-descriptor.md](TaskReports/2026-09-10-c-imported-extension-kind-from-descriptor.md)。
- **后续清理（2026-10-03）**：在 macOS 27 的五个框架上对比 0023 前后两版 CLI，共 244 组 C 导入类型改名。旧名只是 Swift 名的最后一截，20 个短名各指多个类型，曾让 `interface` 吞掉同名声明、把别的类型的 witness 挂进 conformance、让 `--resolve-c-module-names` 认错模块。用户定先保持 ABI name，从二进制推断 Swift 名留到以后，并要求改掉依赖旧短名的测试。MachOSwiftSection 与 RuntimeViewer 的测试断言都不依赖旧短名；唯一相关的 `SupplementaryAPINotesTests` 把描述符直出的 `__C.Graph` 当作一种 mangling 形态，说明已改。它测的 `TypeDatabase` 把 SwiftName spelling 登进归属表那一步，试删后 AppKit 的 `--resolve-c-module-names` 输出把 `ObjectiveC.NSObject` 变成 `Foundation.NSObject`：Foundation 与 AppKit 的 APINotes 也列了 `NSObject`，靠 ObjectiveC 条目里 `NSObject` 改名为自身才归位。于是保留，改注释并补 `renamingEntryKeepsItsModuleAgainstLaterListings` 钉住；公开指引、术语表、TypeIndexing 管线说明、A15 裁决、`StaticLayoutEngine.md` 与一处源码注释里的旧名同步更新。见 [TaskReports/2026-10-03-c-imported-names-after-type-import-info.md](TaskReports/2026-10-03-c-imported-names-after-type-import-info.md)。

## 2026-09-10 property descriptor 的 ABI 模型（提案 0025 key-path-component-and-property-descriptor）

- **时间段**：2026-09-10。
- **动机**：`…vpMV` 符号在任何二进制里都成片出现，而库里读不了它指向的东西。它不是结构体，
  在 `include/swift/ABI/` 下没有同名类型——内容就是**一个 key path component 的序列化字节**，
  编码在 `swift/shims/KeyPath.h`、发出在 IRGen `emitSILProperty`、解析在 stdlib `KeyPath.swift`。
  它是跨模块 key path 的 resilience 间接层：client 不知道属性是 stored 还是 computed，
  只在自己的 pattern 里放一个指向这里的相对指针，运行时再把内容拷过去。
- **关键决策**：header 按**通用** key path component 建模，不做 property-descriptor 专用——
  同一个 4 字节编码 pattern 和 descriptor 共用，多出的 `external` / `optional` 两个 kind 与
  `hasComputedArguments` / `isEndOfReferencePrefix` 现在用不到，但以后要解析 keypath pattern
  全局变量时不必改已发布的 API；两个 body 长度（`propertyDescriptorBodySize` /
  `patternComponentBodySize`）因此并存。符号侧入口**不做**：从 `…vpMV` 名字查 offset 需要符号
  索引，而提案 0018 规定 ABI 层只依赖 `MachOBase`，那一步属于 `SwiftInspection`（与
  `MethodDescriptor.implementationOffset` / `implementationSymbols(in:)` 同样的分工）。
  `kind` 返回 optional 而非强解：discriminator 有 7 位而只有 0–4 有效，读的是任意二进制。
  identifier 只给原始字与"它是不是指针、指向哪个偏移"，四种 resolution 语义留给上层。
- **落地模块**：`MachOSwiftSection`（新增 `Models/KeyPath/`：`KeyPathComponentHeader`、
  `KeyPathComponentKind`、`KeyPathComputedIdentifier*`、`KeyPathStoredFieldOffset`、
  `KeyPathComputedPropertyBody`、`PropertyDescriptor`）、`MachOFixtureSupport`
  （按符号取 descriptor 的 picker + 四个 baseline generator）。
- **踩到的坑**：按符号名取 offset 有两个陷阱，都写进了 picker 的注释——符号表用带前导下划线的
  拼法，且 Release 产物里**同名的 stab 调试项** `n_value` 为 0，匹配到它会静默读到 Mach-O 头
  （`0xfeedfacf` 当成 header）。
- **关联文档**：[提案](../Evolutions/0025-key-path-component-and-property-descriptor.md)、
  [TaskReports/2026-09-10-property-descriptor-model.md](TaskReports/2026-09-10-property-descriptor-model.md)。
- **对应版本**：纯新增 API，默认输出无变化；0.20.0。

## 2026-09-10 补齐五组缺失的 ABI 结构（提案 0026 missing-abi-structures）

- **时间段**：2026-09-10（紧接 0025 之后的同类批次）。
- **动机**：对着 `swift/include/swift/ABI/` 把 `Models/` 的差集过了一遍，挑出五组"有用且缺失"的
  结构。其中第一组不是补全而是**修正一处现有的错误认识**：`GenMeta.cpp:332-342` 显示
  method descriptor / vtable 槽 / resilient witness / protocol requirement 默认实现在实现是
  `async` 或 `yield_once_2` 协程时，写进去的是一条**记录**的地址而不是函数本身，所以
  `implementationOffset` 一直差一跳。
- **关键决策与取舍**：
  - **边界与 0025 相同：只建结构 + fixture，不接线**。穿透 `implementationOffset`、让
    SwiftLayout 改用 pattern 里的值见证表，都会改变现有输出并让四套 ABI 字面量 baseline 重来，
    属于另外的批次。
  - **capture descriptor 只做骨架**：捕获类型的 mangled name 直接可用，"元数据来源"那条记录
    用的是一套独立的小语法（不是 Swift 类型 mangling），原样暴露不解析。
  - **不做 `__swift5_replace`**（动态替换）：实测模拟器 runtime 的 libswiftCore 与 SwiftUI 都
    不带这个 section，只有 Preview / debug 构建才发。Task / Executor / actor 的运行时结构同样
    不做——Mach-O 里没有落点。
  - **四个函数类型 flag/enum 加 `Function` 前缀**：`Demangling` 已经有同名的
    `ParameterOwnership` / `ExtendedFunctionTypeFlags` /
    `FunctionMetadataDifferentiabilityKind`（TypeDecoder 那套），而 `SwiftInspection` 同时
    unqualified import 两个模块。宁可名字与 ABI 头文件差一截（doc 注释里写明对应关系），也不
    让下游 import 两个模块就撞名。
  - **coro fixture 单独编译**：`…Twc` 需要 CoroutineAccessors 特性，而给 `SymbolTestsCore`
    开这个 flag 会挪动每一个实现偏移、四套基线全红（与 AGENTS.md 记过的
    `CODE_SIGNING_ALLOWED=NO` 同一类事故）。该 Suite 自带 fixture，断言走结构而非字面量。
- **落地模块**：`MachOSwiftSection`（新增 `Models/FunctionPointer/`、
  `Models/AccessibleFunction/`、`Models/Generic/Pattern/`，填实 `Models/Capture/`，扩写
  `Models/Function/`；`MachOFile.Swift` / `MachOImage.Swift` 各加两个 section 入口和一条
  定长记录读取腿）、`MachOFixtureSupport`（picker + 9 个 baseline generator）。
- **踩到的坑**：
  - 协议扩展里对 Layout 协议成型的 key path 指向的是 witness 而不是存储属性，
    `MemoryLayout.offset(of:)` 返回 nil ——**编译通过、运行时 trap**。两个共享的函数指针偏移
    因此改成协议要求，由各 conformer 实现。
  - `context.readElement(at:)` 若被推断成 `Optional<Pointer<…>>`，读的是另一种内存形状，
    **静默返回 nil**。取指针的地方必须显式标注非可选类型再包成可选返回。
  - 改了模型的存储布局后，SwiftPM 增量链接会拿旧的 generator .o 去连（undefined symbol 指向
    已删除的协议扩展），`touch` 相关 generator 源码强制重编即可。
- **关联文档**：[提案](../Evolutions/0026-missing-abi-structures.md)、
  [TaskReports/2026-09-10-missing-abi-structures.md](TaskReports/2026-09-10-missing-abi-structures.md)。
- **对应版本**：0.20.0。纯新增 API（`HeapLocalVariableMetadata.captureDescription` 的指针目标类型
  从 `String?` 改为 `CaptureDescriptor?`，除 fixture 机制外无使用者），默认输出无变化。

## 2026-09-11 不透明类型的泛型实参收集错位（RuntimeViewer issue #5 复发）

- **时间段**：2026-09-11（单日）
- **动机**：用户要求核对 SwiftUI / SwiftUICore 关联类型 section 里 `Body` 的不透明类型解析，
  并指出 RuntimeViewer issue #5（`FeedbackGenerator.Body` 类型信息不完整）其实没修好。全量
  dump 证实：SwiftUI 4698 条 `typealias` 里有 178 条带着未替换的裸泛型参数。
- **关键决策与取舍**：
  - **根因是一行遍历**。`Node` 遵循 `Sequence` 且迭代器是 `preorder()`——前序序列**含根节点
    自身**，所以 `for type in typeList` 收集到的是「`typeList` 节点 + 每个实参 + 每个实参的
    全部后代」。位置 0 被 `.typeList` 节点占掉（替换器的 `isKind(of: .type)` 守卫把它挡掉，
    第 0 个参数永不替换），其后每个参数读到左邻居或左邻居子树的碎片。两种后果都不抛错：
    前者渲染成 `A` / `A1`，**后者渲染出属于别的参数的真实类型**。
  - **抽成独立函数再单测**，不追求端到端 fixture。编译器会把同模块内的 underlying type 直接
    写进反射记录（加 `-enable-library-evolution`、加 availability-conditional 都试过），
    fixture 造不出"assocty 记录仍引用 descriptor"的形状——SwiftUI 里那些引用之所以存在，是
    因为它们的 underlying type 只有运行时 accessor。所以收集契约由
    `Node.opaqueTypeGenericArgumentsByDepth(of:)` 直接驱动，与隔壁
    `OpaqueTypeGenericParameterSubstitutionTests` 当年的理由相同。
  - **ordinal 一并修**，尽管这两个框架不触发。用一个返回
    `ProbePair<some ProbeView, some ProbeView>` 的 fixture 验证了数组布局：
    `numUnderlyingTypeArguments == 4`，内容是 `[underlying 0, underlying 1, conformance 0,
    conformance 1]`，所以 ordinal 就是索引。SwiftUI / SwiftUICore 的 opaque 引用 ordinal 全
    为 0，这条是给客户端二进制的正确性。
  - **嵌套展开设上限 8**。`Node.Rewriter` 自底向上且不重访返回值，替换进来的 opaque 会停在
    原地；而这个关系可以成环（opaque 的 underlying type 绕回自己），没有便宜的判环办法，
    所以设深度上限、到顶保留最内层引用。
  - **一次假设被数据推翻并记录在案**：17 例 `StaticIf<谓词, X, X>` 两分支相同一度被当成
    ordinal 丢失，实测发现它们在 mangled name 里本就是同一个 descriptor + 同一个 ordinal，
    是 SwiftUI 自己的形状。
- **落地模块**：`SwiftDeclarationRendering`（`Extensions/Node+OpaqueType.swift`：新增
  `opaqueTypeGenericArgumentsByDepth(of:)`，`OpaqueTypeRewriter` 加 `expansionDepth` 与
  `expandingNestedOpaqueTypes(in:)`，underlying 数组改按 ordinal 索引）。dump 与 interface
  两条路径共用这一处，所以两边同时受益。
- **实测**：SwiftUI 231 行输出改变，depth≥1 裸参数残留 178 → 10（剩余 10 条经逐条核对全部
  合法，是嵌套泛型自己的内层参数）；SwiftUICore **一行未变**——它的 assocty 记录里没有
  opaque 引用，这个缺陷是 SwiftUI 独有的。未解析引用 15 → 17 的 +2 是诚实度提升：被替换进来
  的内层 opaque 显式露出来了，而此前它被错印成 `A`。
- **踩到的坑**：
  - `Node` 的 `Sequence` 一致性是**前序含根**，不是 children。全库横向排查过一遍，
    其余把 `Node` 当序列用的地方（`node.contains(.enum)` 等）都是显式的整树查找 API，语义
    本就正确——这是唯一一处。
  - `machOFile.symbols` 里找不到 opaque type descriptor 符号，要走
    `SymbolIndexStore.shared.symbols(of: .opaqueTypeDescriptor, in:)`。
  - 按名字匹配 mangled 符号不可靠：mangler 会替换重复的模块前缀，`makeOpaquePair` 在符号里
    写作 `04makeA4Pair`，`contains("makeOpaquePair")` 永远匹配不上。
- **关联文档**：[TaskReports/2026-09-11-opaque-type-argument-collection.md](TaskReports/2026-09-11-opaque-type-argument-collection.md)。
- **对应版本**：0.20.0。无 API 变化，`dump` / `interface` 对含不透明类型的关联类型记录输出改变
  （更正）。

---

## 2026-09-11 `LocatableLayoutWrapper` 三项要求收进宏（提案 locatable-layout-wrapping-macro）

- **时间段**：2026-09-11（与同日的 opaque 类型实参修复各自独立）。
- **动机**：`ResolvableLocatableLayoutWrapper` 的三项存储级要求 —— `var layout: Layout`、
  `let offset: Int`、`init(layout:offset:)` —— 在 `Models/` 下被逐字手写了 97 遍，每处 7 行。
  97 个 init 体只有「两条赋值语句谁先谁后」这一种差异，没有一处带自定义逻辑；真正承载信息的
  只有嵌套的 `Layout` struct，样板把它埋在噪声里。
- **关键决策与取舍**：
  - **宏只生成三项要求，不生成 conformance**。协议名继续写在声明处，这样「谁是
    `ResolvableLocatableLayoutWrapper`」在源码里仍然可搜，且
    `BuiltinTypeDescriptor: ResolvableLocatableLayoutWrapper, TopLevelDescriptor` 这类多重
    conformance 不必拆成一半手写一半生成。
  - **97 处一次性全换**，不试点、不只对新代码生效——形状唯一，分批只会让两种写法长期并存。
  - **改 `PublicMemberScanner` 认宏，而不是从 baseline 删掉 `layout` / `offset`**。这两个名字
    被 170 个 baseline 文件中的 96 个注册为 public 成员，而扫描器读的是源码、不是宏展开，
    样板一进宏就会让覆盖率不变式的「② extra」大面积变红。让扫描器见到
    `@LocatableLayoutWrapping` 就补回这两个 key，约十行，96 个 baseline 与
    `CoverageAllowlistEntries.swift` 一个字不动，覆盖率契约的含义完全不变；反过来做则要 regen
    全部 baseline，且从此让宏生成的成员彻底脱离覆盖率视野。
  - **命名 `@LocatableLayoutWrapping` 而非 `@LocatableLayout`**：与已有的、贴在 layout protocol
    上的 `@Layout` 区分开——一个描述字段布局，一个让类型满足 `LocatableLayoutWrapper`。
  - **不新建宏展开测试 target**：97 处真实用例加上 ABI 字面量基线（断言的正是从这些 wrapper
    读出的绝对偏移）比一个合成展开测试更强。
  - 顺带把三处偶然写成 `var offset` 的类型（`ProtocolDescriptor` / `ProtocolWitnessTable` /
    `AssociatedTypeRecord`）统一为 `let`——全库无赋值点，是历史偶然差异。
- **落地模块**：`MachOMacros`（新增 `LocatableLayoutWrappingMacro`）、`Utilities`（宏声明）、
  `MachOSwiftSection`（96 个文件、97 处样板）、`MachOFixtureSupport`（扫描器补偿）。
- **验证**：全量 `swift test --skip IntegrationTests` 绿；`MachOSwiftSectionCoverageInvariantTests`
  四条不变式绿且 `__Baseline__/` 与 `CoverageAllowlistEntries.swift` 的 `git diff` 为空；
  `-dump-macro-expansions` 抽查确认展开文本与被删掉的手写代码逐字一致。因展开产物逐字相同、
  不触及 demangling / printing / indexing / reader 栈的任何逻辑，不跑渲染 A/B。
- **关联文档**：[提案](../Evolutions/0027-locatable-layout-wrapping-macro.md)、
  [TaskReports/2026-09-11-locatable-layout-wrapping-macro.md](TaskReports/2026-09-11-locatable-layout-wrapping-macro.md)。
- **对应版本**：零 API 变化，输出逐字节不变；0.20.0。

## 2026-09-11 离线解析不透明类型的 accessor thunk（提案 0028）

- **时间段**：2026-09-11（承接同日「不透明类型的泛型实参收集错位」那一节——那节修的是 RuntimeViewer
  issue #5 的一半，这节修另一半）。
- **动机**：SwiftUI 的关联类型里有 17 条 `Body` 整行渲染成裸地址
  `opaque type symbolic reference 0x…`，对读的人零信息量。实测这批的 underlying type 不是「mangling
  特性不支持」，而是 **SE-0360 的 availability-conditional opaque result type**：thunk 里先调
  `__isPlatformVersionAtLeast`，再按结果在两个类型之间二选一——它们本来就没有唯一答案，而两个答案都
  写在指令里。
- **关键决策与取舍**：
  - **新 target + SPM trait，默认关闭**。`MachOSwiftSection` 是被宿主依赖的库，不该让所有下游都吃一个
    C 反汇编引擎。首次落地时 trait 是编译门：关时 `SwiftThunkAnalysis` 仍然构建（每个文件
    `#if THUNK_ANALYSIS`），编译成空模块——2026-09-12 整个撤销，改为直接依赖，见 0029 节末尾的补记。
  - **依赖方向是反的**：渲染层声明 seam，分析层实现并注册。反过来拆不出来。
  - **指令词汇表与 Capstone 隔离在一个文件里**，识别层因此能用合成指令序列做单测——不需要二进制，
    也不随 OS / 工具链漂移。真实框架那条另有端到端测试，只断言形状不断言类型名。
  - **三处刻意不猜**：一支里有多于一个 `bl`（说明它在构造类型而不是查表）、不认识的条件码、metadata
    kind 不是 struct/enum/optional——都不出候选，且只影响那一支。取第一个 `bl` 会给出真实、全限定、
    但错误的类型，正是 `.children` 那个 bug 长期不被发现的失败模式。
  - **实现阶段推翻了提案的三处调研结论**（地址换算、候选语义、规模），已全部回写进提案。
- **一个会静默出错的坑（值得单独记）**：对 dyld 共享缓存里的 image，`MachOSwiftSection` 全链路的
  `offset` 是 `虚拟地址 − sharedRegionStart`，**不是文件偏移**。`segment.fileOffset` /
  `MachOFile.fileOffset(of:)` / `FullDyldCache.address(of:)` 是三套互不相同的账，混用不报错——因为
  `adrp` 的页基准来自指令自身地址，小于一页的误差仍然算得出一个「看着合法」的地址，只是指到了隔壁
  image 的段里。定位办法：把 `readElements` 返回的字节拿到已加载的镜像里做内存搜索。
- **落地模块**：新增 `SwiftThunkAnalysis`（解码 / 识别 / 换算 / 读取四层）；`SwiftDeclarationRendering`
  增 `AccessorThunkResolving` seam 与调用点；`swift-section` 在覆盖的 `main()` 里注册；`Package.swift`
  增 trait 与 swift-capstone 5.0.0 依赖。
- **验证**：13 个合成指令单测 + 2 个真实框架端到端 + 2 个渲染集成；trait 关 105 测试 / 14 套件绿，
  trait 开 279 测试 / 44 套件绿（含 interface 快照）。CLI 实测 SwiftUI 裸地址 **17 → 5**，整文件 diff
  24 行全部是修复本身。默认输出零变化——resolver 不注册就不走新分支。
- **关联文档**：[提案 0028](../Evolutions/0028-offline-opaque-accessor-thunk-resolution.md)、
  [TaskReports/2026-09-11-offline-accessor-thunk-resolution.md](TaskReports/2026-09-11-offline-accessor-thunk-resolution.md)、
  [AccessorFunctionReferenceRendering.md](AccessorFunctionReferenceRendering.md)（补层 3，并改掉原来
  「离线构造上不可解析」那句）。
- **对应版本**：纯新增，默认行为不变；0.20.0。
- **补记（2026-09-11，收尾批次，同提案）**：第 5 步剩下的三件事一次做完。**回落不再抹掉整棵树**——
  rewriter 此前在 underlying type 不是 `.type` 节点时整支放弃，`printOpaqueType` 打出裸描述符地址并丢掉
  周围的 `ModifiedContent<…>` 链与全部实参；现在含 kind-9 的树照常替换与展开，引用位置由两条打印路径共用的
  `accessor function at N` 兜底（文案沿用：出自上游 `NodePrinter`，parity 测试与快照归一化都认它）。
  **另一支进模型**——`AssociatedTypeWitnessProjection.conditionalCandidates`，每支带版本条件、thunk 那一支的
  类型、整条 witness 按该分支替换后的全文；靠 rewriter 里的候选账本加「按 thunk 偏移选分支」重跑一遍得到，
  每条 witness 一个双向 thunk 就多一趟，没有笛卡尔积；同批让索引期投影解析 opaque（此前 ABI 快照里每个
  `some View` 的 `Body` 都是裸偏移，跨版本 diff 全报 modified）。**进程内路径**——`MachOImage` 上把整条
  witness 交给 `swift_getTypeByMangledNameInContext`，context 与实参取 conforming type 的 descriptor 与
  metadata 泛型实参区（runtime 自己 `swift_getAssociatedTypeWitnessSlow` 的同一套调用；thunk 读那块缓冲，
  不能传 null），泛型 conformer 与 class conformer 不猜。实测 SwiftUI：不开 trait 17 条全部从裸地址变成
  「类型里嵌一个未读引用」，开 trait 后 5 条如此；进程内 17 条里 5 条由 runtime 答出（含离线读不了的
  `DefinesSearchCompletionModifier.Body`）。第三个 thunk 的符号执行、field record 里的 kind-9、x86_64 仍是
  非目标。过程见 [TaskReports/2026-09-11-accessor-thunk-resolution-follow-up.md](TaskReports/2026-09-11-accessor-thunk-resolution-follow-up.md)。

## 2026-09-12 accessor thunk 的类型构造求值（提案 0029）

- **时间段**：2026-09-12（一天，紧接 0028 的收尾批次）。
- **动机**：0028 收尾后 SwiftUI 全量 dump 还剩 6 处未解析的 kind-9 引用（5 处关联类型 witness 指向同一个
  thunk，1 处 field record），用户的目标是「消除全部未解析的不透明类型」。把那个 thunk 的每次调用查出名字后
  发现它不是「读不懂的构造代码」，而是只用 metadata accessor、`swift_getWitnessTable`、mangled name 实例化
  三种入口写成的类型构造程序。
- **关键决策与取舍**：
  - **符号求值而不是模拟执行**：寄存器和栈槽里放类型表达式，函数返回时 `x0` 里的表达式就是答案；三种入口的
    语义都是类型层面的，不需要真算地址。
  - **控制流照走**：函数内 `b` 是跳转、到已知被调方的 `b` 是尾调用、能判定的条件直接判定（运行时能力标志、
    立即数）、判定不了的（版本检查结果）按假 / 真各跑一遍，两次即 `if #available` 的两支。
  - **顺带修正了 0028 两处误读**：`csel` 形态的 `ResolvedMenuStyle.Body` 在 `csel` 之后尾调用了 `ModifiedContent`
    的 accessor，正确答案是 `ModifiedContent<参数 0, 选中的>`；`cbz` 形态的 `FeedbackGenerator.Body` 不满足支的
    尾调用 `b` 没被数进调用次数，报的是中间结果。两处都由进程内 runtime 的答案做 oracle 证实——这条 oracle 测试
    是本批最重要的测试，因为错误读法给出的是「真实、全限定、错误」的类型，肉眼看不出来。
  - **不猜的原则不变**：不认识的被调方、命不了名的类型实参、非 key 参数的泛型链，都让那一支降级为空。
  - **跨镜像定位**：主缓存的 image 表按地址找镜像，只在 thunk 真的跨镜像调用时打开并建 accessor 索引；运行时
    入口按导出表认名；镜像自身的 `__swift_instantiateConcreteTypeFromMangledName` 副本按原始符号表认（Swift
    符号索引故意不收 C 符号）。
  - **field record 同路接入**：`TypeDefinition.index` 与 `TypedDumper` 两处，thunk 的参数缓冲区就是所在类型的
    泛型实参。
- **落地模块**：`SwiftThunkAnalysis` 新增 `ThunkTypeExpression` / `ThunkTypeEvaluator` / `MachOThunkEnvironment` /
  `ThunkTypeNodeBuilder`，`AccessorThunkAnalyzer` 改为两次策略求值，解码器补 `ldp` / `stp` / `str` / `sub sp` /
  `retab` / `br`；`SwiftDeclarationRendering` 的 seam 加 `AccessorThunkOwnerLayout`；`SwiftDeclaration` 与
  `SwiftDump` 各一处 field record 接线。
- **验证**：合成指令序列钉求值规则（accessor 链与尾调用、栈传参、见证表跳过、未知调用降级、缓存探测形态、常量
  metadata、mangled name 实例化）；SwiftUI 端到端 17 → 0，oracle 5 条逐字相等；fixture 的 noncopyable 字段解到
  源码声明的类型；SwiftUI 全量 dump 未解析引用 6 → 0，与上一批输出的 diff 只有这 6 行和几处实参补全。
- **同日补记：撤销 trait 与 seam 反向依赖（用户裁定）**。先把 trait 从编译门改成链接门（SwiftPM 本来就为每个启用的
  trait 定义同名编译条件，`.define` 多余），随后用户进一步裁定「直接集成，不要 trait」。最终 `SwiftDeclarationRendering`
  直接依赖 `SwiftThunkAnalysis`，kind-9 rewriter 默认用反汇编读取器；`AccessorThunkOwnerLayout` 下移、
  `DisassemblingAccessorThunkResolver` 上移；删掉进程全局注册与 CLI 入口的注册代码，`AccessorThunkResolving` 协议和
  task-local 只剩测试注入的用途。Capstone 的 ARM64 后端成为渲染层以上的常规依赖；宿主什么都不用写就拿到解析。fixture
  的 kind-9 field record 在 dump / interface 快照里从占位变成声明的类型，两份基线重录。
- **同日补记：另一支进输出**。用户指出 `interface` 没打两支——候选此前只进了模型，两条打印路径都用不收集候选的入口。
  现在 witness 有两支及以上时在 `typealias` 上方打注释（标题一行 + 每支一行带条件、标签对齐），`typealias` 仍是最新平台
  那一支；默认打印、不加开关。渲染在 `SwiftDeclarationRendering` 的 `ConditionalWitnessComment`，`interface` / `dump`
  共用；平台号按 Mach-O `PLATFORM_*` 翻名。单支 witness 输出不变，fixture 快照不动。
- **关联文档**：[专题导读](AccessorThunkResolutionExplained.md)（面向不懂汇编的读者，同日补写）、[提案](../Evolutions/0029-thunk-type-construction-evaluation.md)、
  [TaskReports/2026-09-12-thunk-type-construction-evaluation.md](TaskReports/2026-09-12-thunk-type-construction-evaluation.md)、
  [AccessorFunctionReferenceRendering.md](AccessorFunctionReferenceRendering.md)（层 3′）、术语表新增
  「type-construction evaluation」。
- **对应版本**：新增常规依赖（Capstone）且默认输出变化（kind-9 引用一律解析）；0.20.0。

## 2026-09-13 独立文件上的 accessor thunk 解析（提案 0030）

- **时间段**：2026-09-13。
- **动机**：0028 / 0029 的验证全在 dyld cache 上。用户要求测 iOS 18.5 / 26.5 模拟器的 SwiftUI、SwiftUICore（独立 Mach-O，跨镜像调用全是 GOT bind）。结果一类读错、三类读不出：分析器的单查找回退只切到两支汇合点，汇合后共享的尾调用不算，独立文件上求值器一失败就把中间值当答案（`OnModifierKeysChangedModifier.Body` 印成 `_TaskModifier2`）；跨镜像 descriptor accessor 只有 bind 名、带本地符号的专用 accessor、编译器合并的 `…MaTm` accessor 三种形状解不出。用户随后指出 iOS 27 beta 3 起模拟器也进 cache，实测模拟器 cache 读取全部正确，范围收窄为第三方 app、老运行时、fixture。
- **关键决策**：回退收紧不删（`Outcome.callSites` + `leftThroughReturn`，分支后恰好一次调用且 `ret` 才回退；泛型 descriptor 的 accessor 不许无实参命名）；bind 名经 `MachODependencies` 定位的依赖镜像的导出表 → 该镜像的 accessor 索引（`DependencyImageResolver`，按根镜像共享）；`MachODependencies` 新增 `.systemRoot` 与 `inferred(forRoot:)` / `init(classifyingPath:)`，默认搜索路径 = 推断 + 宿主 cache，CLI 加 `--dependency-search-path`；带符号的专用 accessor 直接取符号里的类型（只接受已绑定实参的）；`…MaTm` 留待下一个提案（需跨函数内联求值、`blr`、bind 名当函数值）；system root 推断只喂 thunk 解析，静态布局的依赖闭包不动（待用户单独决定）。
- **落地模块**：`SwiftThunkAnalysis`（求值器、分析器、reader、环境、`DependencyImageResolver`）、`MachODependencies`、`SwiftDeclarationRendering`（`DisassemblingAccessorThunkResolver(searchPaths:)`）、`swift-section`（选项组与三条命令）、`MachOFixtureSupport`（iOS 27 模拟器 cache 路径常量）。
- **验证**：现场编译的 `Mutex<Set<Element>>` fixture 经宿主 cache 解出、无搜索路径时留占位并记缺失的 bind 名；分析器 / 求值器合成序列钉回退规则与调用记录；`ConcreteTypeAccessorSymbolTests` 钉带符号路线的三条拒绝（未绑定、合并函数、含泛型参数——合并 accessor 的符号名曾把 `Mutex<Storage>` 印成 `Array<LayoutDirection>`，靠 CLI 输出 diff 抓到）；`SystemRootSearchPathTests` 钉定位器与推断；模拟器门控：iOS 26.5 独立 SwiftUI 字段与分支注释和 macOS cache 一致、iOS 27.0 模拟器 cache 无未读。CLI 对比：iOS 26.5 SwiftUI 未读 5 → 0（5 条注释全对）、SwiftUICore 4 → 2、iOS 18.5 SwiftUI 1 → 0、macOS cache SwiftUI 逐字节不变、SwiftUICore 3 → 2；顺带修掉导出表偏移换算与 `__swift5_types` 间接 bind 记录两个读取错误。
- **关联文档**：[提案](../Evolutions/0030-standalone-file-thunk-resolution.md)、[专题导读](AccessorThunkResolutionExplained.md)「独立文件和 cache 差在哪」一节、[MachODependencies 模块文档](Modules/MachODependencies.md)、任务报告 [TaskReports/2026-09-13-standalone-file-thunk-resolution.md](TaskReports/2026-09-13-standalone-file-thunk-resolution.md)。
- **对应版本**：默认输出变化（独立文件上原本读错 / 读不出的 kind-9 引用）且 CLI 加开关；0.20.0。

## 2026-09-13 合并 accessor 的内联求值（提案 0031）

- **时间段**：2026-09-13（紧接独立文件那批）。
- **动机**：SwiftUICore 还剩两个 `Mutex` 字段读不出（`PlatformAccessibilitySettingsDefinition.cache`、`NamedImage.Cache.data`），独立文件和 macOS cache 上都一样：thunk 调的是编译器合并的 `…MaTm` 函数体（SwiftUICore 里 858 个这种符号对应 260 个函数体，一个地址挂 122 个名字），函数体只查缓存、`blr x3`、存回缓存，类型信息全在调用方寄存器里，符号名是合并前某一份的名字。用户在「跟进函数体」和「读 lazy cache variable 的符号名」两条路里选了前者：不依赖符号，顺带覆盖剥符号后的专用 accessor。
- **关键决策**：求值器对「认不出、但在本镜像 `__TEXT` 里」的调用目标开子求值器跟进（寄存器与栈整份复制、返回时只带回 x0、x1–x17 作废）；被调函数里的条件由「哪一支给得出类型」决定，父策略只管 thunk 自身；可用性检查绝不跟进（`callTargetsLeftOpaque`）、递归不跟进、深度上限 3；`blr` 解码成 `indirectCall`，按寄存器里的值解——GOT bind 槽读出来的是 `Value.functionReference`（origin 表用槽地址做键），rebase 出来的外镜像地址走 `foreignCallee`；`br` 同样按寄存器解，不再把 x0 当结果；`CallSite.target` 可空，经寄存器的调用不进单查找回退；写回式栈访问仍不建模；「地址在不在本镜像」改按段范围判断（`ThunkAddressSpace.containsAddress`）——cache 镜像的偏移换算对整个 cache 的任何地址都算得出偏移，第一版因此在 cache 上没解出来。
- **落地模块**：`SwiftThunkAnalysis`（指令词汇表与解码器、求值器、分析器、环境、地址空间）。无 CLI 变化，无新术语。
- **验证**：合成序列钉跟进规则与三个拒绝；现场编译的 fixture 用 `-Xfrontend -disable-concrete-type-metadata-mangled-name-accessors` 造出同形状的合并 accessor（三个 `Mutex<本地 struct>` 字段，带符号与剥符号两份都读成声明的类型，落地前两份都是占位）；模拟器门控断言两个 SwiftUICore 字段读成 `Mutex<…Storage>` / `Mutex<…Data>`，宿主 cache 门控（macOS 26+）对系统 cache 里的同两个字段断言同样的类型。CLI 对比：iOS 26.5 模拟器 SwiftUICore 未读 2 → 0、macOS 26.6.2 cache SwiftUICore 2 → 0，其余五份输出逐字节不变。
- **关联文档**：[提案](../Evolutions/0031-merged-accessor-inline-evaluation.md)、[专题导读](AccessorThunkResolutionExplained.md)「被调函数没名字怎么办」一节、任务报告 [TaskReports/2026-09-13-merged-accessor-inline-evaluation.md](TaskReports/2026-09-13-merged-accessor-inline-evaluation.md)。
- **对应版本**：默认输出变化（合并 accessor 的字段从占位变成类型）；0.20.0。

## 2026-09-13 cache 里的 stub island，和不认识的指令不再被跳过（提案 0032）

- **时间段**：2026-09-13（合并 accessor 那批之后）。
- **动机**：跨版本普查里唯一没过的是 iOS 26.3.1 设备 cache（arm64e）：SwiftUI 7 未读、SwiftUICore 2 未读、0 条注释。设备 cache 的跨镜像调用是 `bl` 到镜像之间的跳板（读 GOT 槽的 stub，或 `adrp / add / br` 直接算目标的 stub island，可链），GOT 槽也合并在镜像外；环境只认镜像内读槽的 stub。用户在「换成完整模拟执行」和「保留实现继续打补丁」间选了后者，顺带堵上求值器两处「不认识就跳过」的隐患。
- **关键决策**：`resolveCallee` 对任何地址都认跳板（先本镜像索引 / 镜像表，再 stub 形状、再 island 形状，最多 8 跳，accessor 记在跳板地址名下）；不认识的条件跳转带目标解码、求值器放弃那一支——除非直行落点是 `brk`（arm64e 尾声验签），那时按跳走处理（第一版没有这条例外，宿主 cache 整体退化到 17 未读、oracle 测试全红）；不认识的指令带 Capstone 的寄存器写入表，求值器作废这些寄存器；PAC 指令（`pacia` / `autda` / `xpaci` 一家）保值，因为 arm64e thunk 先给 accessor 指针签名再传给 x3（第一版的作废规则把它作废了，宿主 cache 的合并 accessor 字段随之退化）。
- **落地模块**：`SwiftThunkAnalysis`（解码器、指令词汇表、求值器、寄存器跟踪、环境）。无 CLI 变化，无新术语。
- **验证**：`CapstoneThunkDecoderTests` 真实编码；求值器的放弃 / 陷阱 / 作废测试；分析器对含不认识条件跳转的 thunk 报限制；归档 cache 门控的 `ArchivedIOSCacheThunkTests`（SwiftUI 两个 `Mutex` 字段、全部 witness、SwiftUICore 两个合并 accessor 字段）。CLI 对比：iOS 26.3.1 SwiftUI 7 → 0、SwiftUICore 2 → 0；七份标准输出、跨版本普查（macOS 14.7–26.6）与 macOS 27.0（`dyld_shared_cache_arm64e_x1`）逐字节 / 0 未读，见任务报告。
- **关联文档**：[提案](../Evolutions/0032-cache-stub-islands-and-unmodelled-instructions.md)、[专题导读](AccessorThunkResolutionExplained.md)、任务报告 [TaskReports/2026-09-13-cache-stub-islands.md](TaskReports/2026-09-13-cache-stub-islands.md)。
- **对应版本**：默认输出变化（iOS 设备 cache 上原本读不出的 kind-9 引用）；0.20.0。

## 2026-09-13 按名字引用的 opaque 类型也展开（提案 0033）

- **时间段**：2026-09-13（stub island 那批之后）。
- **动机**：用户问「不透明符号引用都全部消除了吗」。指针形式的全部为 0；iOS 模拟器独立构建的 SwiftUI dump 里还剩 `<<opaque return type of …>>` 一类（26.5：215 行，其中 207 行是 witness），核实是**跨镜像 bind**：`View.staticIf` 的 opaque 描述符在 SwiftUICore 里，SwiftUI 只有一个符号名可引用。更糟的是 interface 路径把未展开的节点印成了 conformer 自己（`printOpaqueType` 只印实参表），一个真实、错误的类型。
- **关键决策**：在 `OpaqueTypeRewriter` 里多认一种拼写而不改 demangler 输出；本镜像符号索引查不到就把 `…QOMQ` 重新 mangle 出来、用 `DependencyImageResolver` 按 thunk 读取器同一套搜索路径定位镜像，在那个镜像里用 `OpaqueTypeRewriter<MachOFile>` 展开（`expansion(of:forNode:)` 两条路共用）；方法签名里的 8 行是成员符号原样打印，不处理；interface 打印器对定位不到的情况仍印错误类型，记录、留待打印器整理。
- **落地模块**：`SwiftDeclarationRendering`（rewriter）。无 CLI 变化（`--dependency-search-path` 自然覆盖）。
- **验证**：双模块现场编译 fixture `CrossImageOpaqueReferenceTests`（dump 与 interface，给 / 不给搜索路径；落地前 dump 印占位、interface 印 `ProbeClient.Outer`）；模拟器门控 `aWitnessNamingAnotherImagesOpaqueTypeExpands`（iOS 26.5 SwiftUI 全部 witness 无 `opaqueReturnTypeOf`）；CLI 对比：iOS 26.5 模拟器 SwiftUI dump 按名引用 215 → 6（剩下的是方法签名里的成员符号原样打印）、interface 189 行 witness 从错误类型变成完整类型，iOS 18.5 155 → 6，其余 18 份输出逐字节一致。
- **关联文档**：[提案](../Evolutions/0033-by-name-opaque-reference-expansion.md)、[专题导读](AccessorThunkResolutionExplained.md)「按名字引用的 opaque 类型」一节、任务报告 [TaskReports/2026-09-13-by-name-opaque-reference-expansion.md](TaskReports/2026-09-13-by-name-opaque-reference-expansion.md)。
- **对应版本**：默认输出变化（独立文件里按名引用的 witness）；0.20.0。

## 2026-09-14 AGENTS.md 瘦身：指令文件回归指令，架构细节回归文档（提案 0037 agents-md-slimming）

- **时间段**：2026-09-14。
- **动机**：`AGENTS.md`（`CLAUDE.md` 是它的符号链接，Claude Code 与 Codex 共用）长到 528 行 / 177 KB，约 4.4 万 token 每会话常驻，68% 集中在 `### Core Modules` 一节（`SwiftThunkAnalysis` 一个 bullet 28 KB、`SwiftLayout` 27 KB），内容是历次提案结论的完整复述——违反本项目自己的文档分工约定（[Modules/README.md](Modules/README.md)：已有专题文档覆盖的写导读并链接，不复述），且两个 harness 都受损：Codex 对超预算的项目文档是**截断**，切点不可控；Claude Code 注入时附带「可能与你的任务无关」的免责声明，无关内容越多越容易连带跳过要紧规则。
- **关键决策**：先**逐段核对**再删——从架构章节抽出 930 个标识符全量检索 `Documentations/`，加 13 项关键结论人工核查，结论是**零独有事实**（连「能力标志槽在 cache 文件里是 0、靠先跑的那一支拿到正确答案」这类都在 [AccessorThunkResolutionExplained.md](AccessorThunkResolutionExplained.md) 的陷阱表里）；反向扫出 93 条告诫语句，据此把留存判据从「重要的事实」收紧为**「不写在这里 agent 就会静默做错的操作」**，因此额外提升 8 条原先埋在长段落里的陷阱（`readElement(at:)` 的 Optional 推断、materialization 纪律、新 failure case 必须显式登记、被包裹的入口里不能起非结构化 `Task`、单类型成员查询必须用带 node 的重载、缓存锁内不能做大栈跳转、`SymbolTestsCore` 不得启用 CoroutineAccessors、`MachODependencies` 不记日志）。文件按 `<important if="...">` 条件块重组（系统提示自身使用的 XML 形状，对 Claude Code 是 harness 级相关性信号；Codex 主要靠目录作用域与长度，无害）。模块依赖图与全部命令原样保留，每模块留 2–3 行职责摘要 + 文档链接。
- **落地模块**：无源码变更。`AGENTS.md` 528 行 / 177 KB → 257 行 / 30 KB（5.8×）；新增四篇模块参考文档接住中间层结论。
- **验证**：41 条硬陷阱逐条 grep 校验全部在位；新旧文件的全部文档链接逐个校验存在（顺带修掉一个原文就有的坏链接——`SymbolicDemanglerCacheRetirement.md` 实际文件名仍是改名前的 `MetadataReaderCacheRetirement.md`）；命令逐条比对无遗漏。
- **关联文档**：[提案](../Evolutions/0037-agents-md-slimming.md)、新增 [Modules/SwiftLayout.md](Modules/SwiftLayout.md) / [Modules/SwiftThunkAnalysis.md](Modules/SwiftThunkAnalysis.md) / [Modules/MachOSymbols.md](Modules/MachOSymbols.md) / [Modules/SwiftDeclaration.md](Modules/SwiftDeclaration.md)。
- **对应版本**：0.20.0。无产品影响（纯文档）。

## 2026-09-14 FieldLayoutRenderable 不再继承 MachOSwiftSectionRepresentableWithCache（提案 0038 field-layout-renderable-decoupling）

- **时间段**：2026-09-14。
- **动机**：`FieldLayoutRenderable` 声明的是六个「怎么渲染这个类型的字段布局注释」的 static witness，和「身上有 `__swift5_*` section、并且带读取缓存」是两种彼此独立的能力，只是恰好同为 `MachOFile` 与 `MachOImage` 持有。它却 refine `MachOSwiftSectionRepresentableWithCache`（[按 reader 特化](FieldLayoutRendererReaderSpecialization.md) 那一批引入时图省事的写法），把能力协议写成了 reader 协议的子类型：任何只想提供渲染 witness 的类型都得先成为一个 Mach-O reader，协议自己的语义边界也糊掉。
- **关键决策**：去掉继承，新增 `public typealias MachOFieldLayoutRenderable = MachOSwiftSectionRepresentableWithCache & FieldLayoutRenderable`，83 处泛型约束位置改用它；别名带 `MachO` 前缀（与 `MachORepresentableWithCache` / `MachOSwiftSectionRepresentableWithCache` 同惯例），否则 `<MachO: …>` 这个约束看不出 reader 是 Mach-O，而协议本身仍叫 `FieldLayoutRenderable` 不加前缀——它确实不要求 conformer 是 Mach-O reader。这些位置的方法体本来就在调 `descriptor.xxx(in: machO)` 这类需要 section 读取能力的 API——`FieldLayoutRenderer.resolveAccessorMetadata` 调的 `metadataAccessorFunction(in:)` 签名上就写着 `<MachO: MachOSwiftSectionRepresentableWithCache>`——所以不是补一个原本不需要的约束，而是把此前靠继承偷偷带进来的那一半显式写出来。另两种写法被否：83 处各自展开复合约束会让多参数场景（`Old` / `New`、`each Reader`）行宽翻倍；引入同时继承两者的空协议则要给每个 reader 补 conformance、新 reader 容易漏，而且又多出一层继承关系——正是这次要去掉的那种东西。
- **落地模块**：`SwiftDeclarationRendering`（协议声明 + typealias）、`SwiftDump`、`SwiftInterface`、`SwiftPrinting`、`MachOFixtureSupport`、`Tests/IntegrationTests`，共 35 个文件。两处 conformance（`extension MachOFile` / `extension MachOImage`）与两个 backend 的实现体一行未动。
- **验证**：`swift build --build-tests` 全绿（退出码 0，零 error 零相关 warning）——纯类型层改动，没有一行运行期逻辑被改动，故不需要跑系统框架 A/B 渲染验证。定向套件 SwiftDumpTests / SwiftInterfaceTests / MachOSwiftSectionTests 复跑 1088 测试 / 215 套件全绿（原始退出码 0，零 issue），快照基线零变动。
- **关联文档**：[提案](../Evolutions/0038-field-layout-renderable-decoupling.md)、[FieldLayoutRendererReaderSpecialization.md](FieldLayoutRendererReaderSpecialization.md)（「约束传染」一节改写）、[Modules/SwiftInterface.md](Modules/SwiftInterface.md)（约束名同步）。
- **对应版本**：源码层面的公开 API 变更（协议要求签名里的约束名），对调用方零影响；0.20.0。

## 2026-09-14 打印器 node kind parity：补齐类型位置的缺失 kind（提案 0034）

- **时间段**：2026-09-14。
- **动机**：`InterfaceNodePrintable.dispatchPrintName` 依次问五个 `printNameIn*`，全部返回 `false` 时**什么都不写**——没有 `case` 的 node kind 渲染成空字符串，不报错也不留占位符。dump 路径用上游 `NodePrinter`（368 个 case）所以正确，差异只出现在 interface 一侧；一份 SwiftUI interface 十万行，`Predicate<>` 这样的残缺肉眼扫不出来。起因是 [0033](../Evolutions/0033-by-name-opaque-reference-expansion.md) 记录但未修的一条（`printOpaqueType` 印 child 2，把 conforming type 印成 witness），横向排查后发现同一模式正在别处产出 155 处非法输出。
- **关键决策**：**① 范围从一处扩到一批**——实测证明只修 opaque 会全漏：那一处在宿主 cache 上根本不触发（`accessor function at` / `opaque return type of` 均 0 处），而 `.pack`（718 处）与 `.constrainedExistential`（返回类型整个消失）正在产出错误输出。**② 不照着上游 case 列表补**：368 对 76 的差值里绝大多数是 entity 与 SIL kind，类型打印器本就不该处理，必须实测哪些 kind 真到达类型位置。判据三档——能算出合法 Swift 的**算对**（`.pack` 去掉 `Pack{}` 包装、`.constrainedExistential` 还原 primary associated type 语法），不可恢复的**照抄上游占位符逐字一致**（`accessor function at N` 的先例），不该出现在类型位置的**不实现但要有测试证明它不出现**。**③ opaque 改委托而非补 case**：补 case 需要在 `SwiftPrinting` 复刻整套 entity 打印（child 0 是 `.function` / `.variable` / `.extension` …），开写会印出中间为空的 `<<opaque return type of >>`，比原状更糟；委托上游 printer 则与 dump 逐字一致。**④ `any P<Y>` 不查 protocol facts**：`BuiltinStandardLibraryProtocolFacts` 在 SwiftInterface、打印器在 SwiftPrinting，依赖方向是反的；但 `any P<…>` 在源码层只能用 primary associated type 语法写出（Swift 不允许 `any P where …`），所以这里的 same-type 约束必然来自那个语法，读回右侧即可——与 opaque 约束还原同源的推理（[OpaqueReturnTypeResolution.md](OpaqueReturnTypeResolution.md) §2.4）。只有多 primary 的**排序**真需要 facts，那种情况降级为裸 `any P`，不猜。
- **落地模块**：`SwiftPrinting`（`NodePrintable` 补 `.index` / `.opaqueTypeDescriptorSymbolicReference`；`TypeNodePrintable` 补 `.pack` / `.constrainedExistential` 三件套，`printOpaqueType` 与 `.opaqueReturnTypeOf` 改委托；`DependentGenericNodePrintable` 的 `printGenericSignature` 参数为空时不印括号）、`Tests/SwiftPrintingTests`（新增常驻 parity 测试与研究探针）、`Tests/SwiftInterfaceTests`（`CrossImageOpaqueReferenceTests` 补第四格：interface + 无搜索路径）。
- **验证**：同一份 SwiftUI 两侧 release CLI 对比——`<>` 201→56、`init<>` 122→0、空返回 `-> ` 8→0、`<, ` 1→0、`<A1, .Value>` 1→0，行数两侧均 106903；剩余 56 处全在 `extension` 行且**改动前后逐字相同**（另一条路径的既有问题，不属本批）。dump 路径不受影响：SwiftUICore dump 两侧逐字节相同。定向套件 `SwiftPrintingTests` 29 / `SwiftDumpTests` 80 / `SwiftInterfaceTests` 177 原始退出码均 0；`SymbolTestsCoreInterfaceSnapshotTests` 基线重录，diff 恰好 5 增 5 删全部是 pack 修复（含一处 `MixedScalarAndPack<Swift.Int, >` 悬空逗号），无夹带。**常驻测试自身做了变红验证**：摘掉 `.pack` 的 case 跑一次，退出码 1 且消息点名 `Pack ×716`——一个不会失败的 parity 测试比没有更糟。
- **关联文档**：[提案](../Evolutions/0034-interface-printer-node-kind-parity.md)、[PrinterNodeKindParity.md](PrinterNodeKindParity.md)（判据、缺口清单、allowlist 维护）、[任务报告](TaskReports/2026-09-14-printer-node-kind-parity.md)、[AccessorFunctionReferenceRendering.md](AccessorFunctionReferenceRendering.md)（同模式的第一例）。
- **追加（2026-09-15）**：用户追问「`repeat each` 这种语法修了吗」，暴露出第一轮验证的一处漏判——`.pack` 修好后输出是 `VariadicPack<repeat A>`，而源码是 `repeat each Element`，`repeat A` 同样不可编译，当时却被当成修好的证据写进了报告。`each` 只记在泛型签名的 `dependentGenericParamPackMarker` 上，使用处的参数引用与普通泛型参数在 mangling 里无差别，上游同样不补。补修两处：**使用位置**从语言约束恢复（`repeat` 的 pattern 必须展开至少一个 pack，故 pattern 只含一个 distinct 参数时那个必然是它；多个则不下结论），括号无条件加——`swiftc -typecheck` 实测 `repeat each T.Type` / `repeat each T?` 均被拒而括号形式四种位置全合法；**声明位置**是两个叠加 bug，`dependentGenericParamType` 的 children 是 (depth, index) 而比较写反（depth == index 时仍成立，即所有顶层泛型，故长期隐身），且 pack 查询用的 `gpDepth` 是 count 节点位置而非真实 depth（名字那行早已用 `depths` 解析），嵌套一层的 pack 参数于是印成 `<A1>` 紧挨着自己的 `repeat (each A1)`——现场编译 depth 0 / depth 1 两个 dylib 复现，前者修前修后都对，后者只有修后才对。仍遗留函数 where 子句的 pack 约束（`where A1: P` 应为 `where repeat each A1: P`），它需要 requirement 级的 `repeat` 包装与签名级 pack 集合，与已修两处不同机制。复验 288 tests / 44 suites 退出码 0，SwiftUI dump 与本批基线逐字节相同。
- **再追加（2026-09-15）**：用户要求实测 `repeat (each A, each B)`，推翻了上一条「多 pack 恢复不了」的说法——又一次是没实测就下结论。两个事实划定了边界，且都是编译器强制的：**类型不能声明多个 type pack**（`generic type cannot declare more than one type pack`），所以「字段类型树里没有签名」与「有多个 pack」永不同时发生，count type 对字段永远够用；**函数可以有多个 pack，而函数的签名与参数类型同属一个 `dependentGenericType`、由同一个 printer 先后打印**，于是让 `printGenericSignature` 在判定某参数印 `each` 时顺手记进名字表，打印参数类型时查表。两个来源正好互补。顺带捞到一个新的印空：`dependentGenericSameShapeRequirement` 没有 case，产出一个后面什么都没有的 `where `——它在源码里从不出现（由展开隐含）、上游渲染成 `A.shape == B.shape` 也非 Swift 语法，故在收集 requirement 时排除（`printableRequirementKinds`，三处打印点共用）而不是补 case。补 `PackExpansionRenderingTests` 4 条回归，直接用编译产出的 mangled name 断言、不需要 fixture 二进制，覆盖 depth-0 / depth-1 / scalar+pack / 双 pack 四种此前零覆盖的形态。SwiftUI 输出零变化（那里没有多 pack 函数），288 + 4 tests 退出码 0。
- **收尾（2026-09-15）**：函数 where 子句的 pack 约束（`where A1: P` 应为 `where repeat each A1: P`）原列为遗留，但签名级名字表做出来后几乎是顺带的——requirement 的 subject 是裸的 `dependentGenericParamType`，`repeat` 与 `each` 两个词都不在节点里，全从表里取；三处 requirement 打印点（conformance / sameType / layout）统一走 `printRequirementSubject`，where 子句不加括号（subject 后无后缀），函数与类型的拼写因此一致。至此 pack 的三个位置各有其来源：声明读签名的 pack marker、使用读展开的 count type、where 子句读签名记下的名字表。SwiftUI 17 处 `acceptsAny` 随之改对（34 行 diff，行数不变）；292 tests 退出码 0；全部形态逐行 `swiftc -typecheck` 通过。
- **对应版本**：interface 输出的行为修复（非法 Swift → 合法 Swift）；0.20.0。

## 2026-09-16 Swift 6.4 适配：Builtin.Borrow、raw layout 人造字段、Swift Build（提案 0039 builtin-borrow-support / 0040 raw-layout-artificial-field-handling）

- **时间段**：2026-09-16（Swift 6.4.0 正式版随 Xcode 27.0 发布三天后）。
- **动机**：对照 `swift-6.3.2-RELEASE` 与 `swift-6.4.0-RELEASE` 逐文件 diff ABI 头、demangler 与 IRGen 发射侧，真正落到本库读取面的变动有三处：新元数据种类 `MetadataKind::Borrow`（0x309，`Swift.Ref` 的唯一存储字段，macOS 27.0 cache 的 libswiftCore 已在用）；`@_rawLayout(like:)` 结构体的字段描述符多出一条**人造记录**（Synchronization 的 `Atomic` / `_Cell` 已带），本库把它打成存储属性、diff 判成 ABI-breaking、静态布局继承了 like 类型的 extra inhabitants；部署目标 ≥ macOS 27 时非拷贝字段大多不再套 accessor thunk（`NoncopyableReflectionSafety` 6.4）。工具链侧 SwiftPM 6.4 默认 Swift Build，产物路径变成 `<scratch>/out/Products/<Configuration>` 且各架构同目录，`build-executable-product.sh` 因此失效。其余变动（类元数据前面可选的快速 existential cast 表，只对 `@_semantics("fast_cast")` 生效且 stdlib 无使用者；协议 reparenting，实验特性；泛型环境 requirement 计数修正）对本库不可见或天然兼容。描述符 flag 枚举、`__swift5_*` section 列表均未变。
- **关键决策**：**① Borrow 的运行时入口用 `dlsym`**：`swift_getBorrowTypeMetadata` 只在 6.4 运行时存在，26.x SDK 的 TBD 里没有，`weak_import` 也链不过。**② 布局引擎补两个 value witness 事实**（bitwise-borrowable、addressable-for-dependencies）而不是只给 Borrow 开特例：Borrow 的规则本身取决于它们，raw layout 又恰好是唯一改变它们默认值的类型；以带默认值的 init 参数加入，34 处既有构造点零改动。**③ 人造记录分两层判定**：interface 隐藏全部 `isArtificial` 记录（actor 的 `$defaultActor` 存储同样标 artificial，`actor` 关键字 / `@globalActor` 已足够，用户裁定不该出现在 interface 里；dump 照常打），而 `@_rawLayout(like:)` attribute、diff 排除与静态布局的 raw layout 规则只对名字为 `_rawLayout` 的人造记录生效——第一版把 raw layout 规则也只挂在 flag 上，interface 快照当场变红拦下了它。**④ interface 打成 `@_rawLayout(like:)` attribute，dump 保留记录加注释，diff 直接排除**：三条路径的契约不同（像源码 / 记录原样 / 只比成员）。**⑤ `--dependency-search-path` 同时喂给静态布局闭包**：调研时发现它此前只到 thunk 解析器，静态布局写死用宿主机 cache，跨 OS 版本算不了布局——这就是为什么本机（macOS 26.6）对着 27.0 cache 的探针一直算出 0 字节。**⑥ 6.4 编译器对空名字 enum case 的处理**只做诚实化（相对指针为 0 明确读成空串、两条打印路径打注释而非 `case `），不做语料测试：触发条件是实验特性 custom availability domain，三个 27.0 镜像里零例。
- **落地模块**：`MachOSwiftSection`（`MetadataKind.borrow`、`BorrowTypeMetadata`、`ValueWitnessFlags.isAddressableForDependencies`、`FieldRecord.fieldName` 空指针）、`SwiftInspection`（`RuntimeMetadataTypeBuilder.createBuiltinBorrowType`，swift-demangling 0.7.0 的新协议要求）、`SwiftLayout`（`StaticTypeLayout` 两个新事实与折叠、`borrowLayout`、`rawLayoutStorage`）、`SwiftPrinting` / `SwiftDump` / `SwiftDiffing`（人造记录与空名字 case 的三种呈现）、`SwiftDeclarationRendering`（共享文案 `FieldRecordRendering`）、`swift-section`（搜索路径接静态布局）、`build-executable-product.sh`、`Package.swift`（demangling pin 0.7.0、快照文件 exclude）。
- **验证**：Swift 6.4 工具链下库与 CLI 0 警告 0 错误；ABI + dump 两组 831 测试对 Xcode 26.6 编的 fixture 全绿，对 Xcode 27 编的 fixture 133 个偏移断言变红而 dump 快照全绿（基线漂移，等 CI 换 Xcode 27 时 regen）。第二批：`MachOSwiftSectionTests | SwiftLayoutTests | SwiftInspectionTests | SwiftDumpTests` 1130 测试 / 225 套件，唯一失败是覆盖不变量要求把新 flag 登记为 pure-data sentinel，补登记后全绿。第三批：六组套件 1312 测试 / 264 套件，唯一失败即上文 `$defaultActor` 一例，收窄判定后复跑。渲染对比（`next` 基线 vs 本分支，均 debug CLI）：macOS 26.6.2 cache 的 SwiftUICore dump 56439 行 0 差异、Synchronization interface 672 行 0 差异；27.0 cache 的 Synchronization 只差 `_rawLayout` 相关的 8 行（interface）与 2 行注释（dump）。27.0 cache 上 `_MutexHandle` 静态算出 4 字节 / 0 XI、`Optional<_Cell<UnsafePointer<Int>>>` 9 字节，与运行时 `MemoryLayout` 一致。**未跑**完整的系统框架 A/B harness（`Scripts/run-rendering-ab-verification.py`）。
- **遗留**：CI 换 Xcode 27（GitHub `macos-26` 镜像截至当日只到 26.6，无 `macos-27` 镜像）并 regen 基线；本机没有 6.4 运行时，`BorrowTypeMetadata` 的活路径测试只在 macOS 27 宿主上真正执行，26.x 宿主断言的是「缺入口时的典型错误」分支；`movesAsLike` 二进制无记录，raw layout 的 bitwise-takable 沿用 like 类型；SwiftLayout 仍不解析 accessor thunk 字段（`Mutex<Int>` 字段在 6.4 编译、部署目标 27 下仍是 thunk，原因未查明）。
- **追加（2026-09-16，用户裁定）**：interface 不再打印编译器合成的成员。除人造字段外，property wrapper 用法合成的 `_x` 存储与 `$x` 投影在推断能认出 `_x` 的类型是 wrapper 时一并隐藏（三条证据：存储字段 `_x`、成员变量 `x`、本镜像内该类型被推断为 `@propertyWrapper`），手写的 `_x` / `x` 与跨镜像的 wrapper 不受影响；dump 照常打印。机制是打印器一个独立的 `PropertyWrapperTypeResolving` 槽位，由 `SwiftInterfaceBuilder` 用索引器的类型定义回答。用现场编译的 fixture 覆盖（`PropertyWrapperSynthesizedMemberTests`）。提案：[0041-interface-hides-compiler-synthesized-members](../Evolutions/0041-interface-hides-compiler-synthesized-members.md)。
- **追加（2026-09-16，第二轮）**：**① `@Wrapper` attribute 补上**——证据齐全时 `x` 前面印 wrapper，与编译器 swiftinterface 同形；泛型实参「恰一个且等于被包装类型就省略，否则原样带上」（用户在三种候选里选的），`@_projectedValueProperty` 不印。**② 非标准库的 `@_rawLayout`**：用 Xcode 27 编探针把四种写法过了一遍——`like:` 走人造记录（已有）；`size:alignment:` 与非泛型 `likeArrayOf:` 只留 builtin 描述符，布局引擎本来就算对，interface 新增从描述符打 `@_rawLayout(size:alignment:)` 加来源注释（用户选「印并加注释」）；泛型 `likeArrayOf:` 二进制里什么都没有，算成 0 字节且无法检测，记入文档。顺带发现运行时实例化泛型 raw layout 元数据时照抄 like 类型的 extra inhabitant，与编译期布局 / 6.4 RemoteInspection 不一致（上游 bug，本库跟编译期）；以及部署目标 < 27 时非拷贝字段藏在 accessor thunk 后面、静态布局引擎算不出的既有缺口，用户裁定另开提案 [draft-static-layout-through-accessor-thunks](../Evolutions/draft-static-layout-through-accessor-thunks.md)。测试：现场编译 fixture 三处（wrapper 两例、raw layout 渲染四例、raw layout 布局两组，其中字段偏移组按 `swiftc -version` ≥ 6.4 门控）。
- **追加（2026-09-17，第三轮）**：**property wrapper 识别改由索引产出，打印只读模型**。用户先指出 RuntimeViewer 更新后仍不显示 `@Wrapper`，查明三层原因：RuntimeViewer 不经 `SwiftInterfaceBuilder`、自己驱动打印器，识别器槽位永远为空；`EnvironmentObject` 定义在 SwiftUI，跨镜像按设计不识别；internal 属性的 accessor 被 strip，`model` 这个成员根本不存在。裁定：「这个功能不要挂在 SwiftInterfaceBuilder 里面」「这个活应该是索引那边干，打印只读取索引完成的类型定义里面的特定内容」。落地：`TypeDefinition.wrappedProperties`（`WrappedPropertyDefinition`）在 `index(in:)` 末尾算出——先查本镜像符号索引的 `wrappedValue` 成员符号，再经每镜像共享的 `PropertyWrapperTypeCatalog` 按 mangled 前缀查本镜像与依赖闭包各镜像的导出 trie；`x` 的 accessor 还在就是 `declaredMember`，被 strip 就从 wrapper 的 `wrappedValue` 类型代入泛型实参合成（`{ get }` / `{ get set }` 按 wrapper 的 `wrappedValue` 有无 setter）。索引配置新增 `dependencySearchPaths`（CLI 的 `--dependency-search-path` 同时喂给它），目录由 `prepare()` 登记、随索引器释放（`propertyWrapperCatalog` claim）。昨天的槽位、协议与 `IndexedPropertyWrapperTypeResolver` 全部删除。效果：Xcode 27 的 IDESettingsPanel interface 里 124 处 `var _model: SwiftUI.EnvironmentObject<…>` 之类的存储字段变成 `@SwiftUI.EnvironmentObject var model: … { get }`，`var _model` 归零。测试：`WrappedPropertyRecoveryTests`（模型：本镜像 internal wrapper、跨镜像 wrapper、strip 后合成、搜索路径够不到时诚实为空，MachOFile 与 MachOImage 两条腿）、`StrippedWrappedPropertyRenderingTests`（渲染，两条腿）。
- **关联文档**：[0039-builtin-borrow-support](../Evolutions/0039-builtin-borrow-support.md)、[0040-raw-layout-artificial-field-handling](../Evolutions/0040-raw-layout-artificial-field-handling.md)、[0041-interface-hides-compiler-synthesized-members](../Evolutions/0041-interface-hides-compiler-synthesized-members.md)、[Modules/SwiftLayout.md](Modules/SwiftLayout.md)。
- **对应版本**：0.20.0。

## 2026-09-17 SwiftDeclaration 模块的文件归位与 TypeDefinition 拆分（提案 0042 swift-declaration-file-layout）

- **时间段**：2026-09-17（单日）。
- **动机**：用户指出两件事——`Components/Definitions/` 这个目录名说的是「声明本体」，实际装着成员构件（`Accessor` / `OrderedMember` / `MemberCategory`）、构建期机器（`DefinitionBuilder`、符号分桶、`OverrideSymbolMatcher`）和两个与声明本体平级的独立概念（`ExportStatus`、`AssociatedTypeWitnessProjection`）；`TypeDefinition.swift` 756 行里 `index(in:)` 独占 370 行，串起六件互不相干的事。另有两个 package 级工具类型（`DemangledSymbolWithOffset`、`StrippedSymbolicRequirement`）藏在 `ProtocolDefinition.swift` 中段，按文件名根本搜不到；模块根还有一个 257 行的 `Extensions.swift` 杂物袋。
- **关键决策**：**① 按角色分子目录而不是一个 `Supporting/` 兜底**——`Members/`（模型的一部分，出现在公开 API 返回值里）与 `Building/`（只在索引期活着，全是 `package`）的分界有判据，未来若把构建期机器整体挪去 `SwiftIndexing`，边界已经画好。**② `index(in:)` 拆方法体而不只是搬文件**（用户在两个选项里选的）：只搬文件等于把 370 行换个地方放，拆开后每一步有名字、有自己的 doc comment，`final` 恢复那四道门的注释终于挂在一个叫 `recoverFinalMembers` 的东西上。代价是这成了真改代码，验证因此加了 A/B 一层。**③ 跨方法传递的五个局部变量打包成 `ClassDispatchLookups`**（四张查找表 + `final` 证据门），`DefinitionBuilder` 五个方法各减三个参数，模块外三处调用全走默认值不受影响；顺带把 `impl` 缩写展开成 `implementation`。**④ 三个 Definition 的 `isIndexed` setter 从 `private` 放宽到 `internal`**——只因为索引扩展在另一个文件里，包内其它 target 仍改不动它。**⑤ 历史文档不追改**：TaskReports / Reviews / SwiftModularizationMigration 里的旧路径是当时的事实快照，只更新现行参考文档。
- **落地模块**：只有 `SwiftDeclaration`（29 → 48 个文件，`TypeDefinition.swift` 756 → 208 行，`index(in:)` 370 → 52 行主干）。`Package.swift` 无需改动（SwiftPM 自动扫描目录）。
- **验证**：本地全量 1929 tests / 367 suites，3 个 issue 全部是 `SharedCacheTests` 的墙钟并行度既有 flaky（单独复跑 9 tests / 2 suites，0.6 s 全过）。渲染 A/B（分支点 `01fe2f82` 的独立 worktree vs 本批，两侧共用同一份 `Package.resolved`）：**90 对全部逐字节一致、零 skip**——归档 cache 26.6.2 / 15.5 各 12 对、模拟器 runtime iOS 15.5 / 18.5 / 18.6 / 26.5 共 42 对、in-process MachOImage 24 对。
- **顺带修掉的坑**：A/B 脚本写死的归档 cache 路径（`26.5.2_25F84` / `15.5_24F74`）与归档卷的实际命名早已脱节，而路径对不上时脚本**不报错**、只打印一行 fallback 就降级成「只跑当前系统 cache」——跨版本语料整段消失，报告照样是「全部一致」。常量改为 `26.6.2` / `15.5`，harness 自测 9 tests 全过，坑记进 [SystemFrameworkRenderingVerification.md](SystemFrameworkRenderingVerification.md)。
- **关联文档**：[0042-swift-declaration-file-layout](../Evolutions/0042-swift-declaration-file-layout.md)、[Modules/SwiftDeclaration.md](Modules/SwiftDeclaration.md)（对照表重写 + 新增 `TypeDefinition` 七扩展的分工表与顺序约束）。
- **对应版本**：纯组织性改动，输出零变化；0.20.0。

## 2026-09-17 `AnnotatedSymbol<Payload>`：构建期符号包装泛型化（提案 0043 annotated-symbol-payload）

- **时间段**：2026-09-17（单日，紧接文件归位那批）。
- **动机**：用户问 `DemangledSymbolWithOffset` 还有没有存在必要——「多出来的 offset `DemangledSymbol` 里面不是有了吗」。答案是两个 offset 根本不是一回事：`DemangledSymbol.offset` 是符号在镜像里的字节偏移，包装自己那个是 PWT 槽位偏移，只有 `ProtocolDefinition.index(in:)` 填得出。但正因为两者同名，包装的存储属性通过 `@dynamicMemberLookup` **静默遮蔽**了转发过来的那个（`Int?` 对 `Int`，编译器零提示），`DefinitionBuilder` 四处不得不写 `base.offset` 才能拿到真正的符号偏移——`LayoutWrapper` 那条戒律的同款，只是发生在声明模型这侧。类型名 `…WithOffset` 把字段名塞进类型名，是同一个毛病的表层。
- **关键决策**：**① 泛型容器而不是再造一个具体类型**（用户定的形态）：`AnnotatedSymbol<Payload>` 装 `base` + `payload`，需要什么语义就特化一个 `Payload` 并扩展一个具名计算属性，文档注释规定优先读具名的那条。**② payload 用类型标签 `ProtocolWitnessTableOffset: RawRepresentable` 而不是裸 `Int?`**（也是用户定的，推翻了本会话早先「不值得」的判断）——`where Payload == Int?` 任何别的 `Int?` payload 都会白白命中，具名标签让约束精确；标签不带行为，进出两侧都说 `RawValue?`，不泄漏到调用点。**③ 遮蔽由测试守住不靠注释**：`AnnotatedSymbolTests` 两个偏移取不同字面量，临时插一个 `package var offset: Int` 验证过确实变红。**④ 模型侧的 `FunctionDefinition.offset` / `Accessor.offset` / `OrderedMember.pwtOffset` 不动**——`public`，改名是破坏性变更，另案。**⑤ 历史文档不追改**：ProjectEvolutionLog 旧节、TaskReports、Reviews 里的旧类型名是当时的事实；连 `0042-swift-declaration-file-layout` 的正文也保留原名，它记录的是自己那批做了什么，改写会让它的决策日志指向一个当时并不存在的名字。
- **落地模块**：只有 `SwiftDeclaration` 与 `SwiftIndexing`（6 个源文件改动、1 个文件改名、1 个新测试文件）。顺带统一了两种做同一件事的写法——`TypeDefinition+MemberIndexing` 那 7 处手写的 `.map { .init(base: $0, offset: nil) }` 与 `SwiftDeclarationIndexer` 用的 `mapToDemangledSymbolWithOffset()`，现在都是 `mapToAnnotatedSymbols()`。
- **验证**：`SwiftDumpTests` 80 / `SwiftInterfaceTests` 188 / `SwiftIndexingTests` 60 / `SwiftPrintingTests` 34 全过（含 snapshot 基线，证明输出零漂移），新增 `AnnotatedSymbolTests` 2 tests 并验证过能变红。本地全量（`--skip IntegrationTests`）1931 tests / 368 suites，3 个 issue 全部**在基线上原样复现**——回退到 `54a6186f` 干净工作区跑同样两个套件，同样的行号、同样的断言：`HostCacheSwiftUICoreMergedAccessorTests.theMergedAccessorFieldsAreReadOnTheHostCache`（读宿主机 cache 的 SwiftUICore，两个 `Mutex` 字段的类型文本对不上）与 `MultiPayloadEnumDescriptorCacheTests.noncopyableMultiPayloadEnumDegradesToNoLayout`（noncopyable 多载荷 enum 期望降级为无布局，实际算出了布局——测试注释预告过 layer 1 落地时这条会翻）。两者都在本批未触及的路径上，另案。**未跑渲染 A/B**——纯改名、零行为变化，基线套件已覆盖；若后续与别批合并落地时判定需要，按 [SystemFrameworkRenderingVerification.md](SystemFrameworkRenderingVerification.md) 补。
- **关联文档**：[0043-annotated-symbol-payload](../Evolutions/0043-annotated-symbol-payload.md)、[Modules/SwiftDeclaration.md](Modules/SwiftDeclaration.md)（构建期机器一行）、[DefaultImplementationAwareCompatibility.md](DefaultImplementationAwareCompatibility.md)（索引期数据通路一段）。
- **对应版本**：纯组织性改动，输出零变化；0.20.0。

## 2026-09-17 只用一次的泛型参数改写为 opaque parameter（提案 0044 opaque-parameters-for-single-use-generics）

- **时间段**：2026-09-17（单日，紧接 `AnnotatedSymbol` 那批）。
- **动机**：用户提的——「把所有没用到泛型参数的改成 `some MachOxxxx`」。仓库里几乎每个「读某个镜像」的函数都写成 `func parent<MachO: MachOSwiftSectionRepresentableWithCache>(in machO: MachO)`，而那个 `MachO` 只被用了一次，就是它自己那个形参的类型。泛型参数列表在这里纯属噪音：给一个只出现一次的类型起了名字，读者却要先扫一遍 `<…>` 才知道形参的约束是什么。SE-0341 的 opaque parameter 正是为这个场景准备的语法糖，两种写法生成同一个泛型签名，mangling 与 ABI 都不变。
- **关键决策**：**① 判据比「函数体里没用到」更严一格**——还要求返回类型与 `where` 子句里也不出现。这两项不是保守：`func f<Element: P>(x: Element) -> Element` 的返回类型没有东西可以指代那个 `some P`，语法上根本写不出来。**② protocol requirement 一起改**：typecheck 探针证明 `protocol P { func f(x: some Q) }` 合法，且要求侧与实现侧的写法可以不一致、conformance 照样成立（两个方向都测了）。若只改实现侧，同一个方法在声明处和实现处长得不一样，比全不改更难读。**③ 嵌套位置的 12 处跳过**（`[T]`、`[[MachO]]`、`TargetGenericContext<[H]>`、`KeyPath<Layout, [Pointer]>`）——语法允许写 `[some P]`，但 `some` 埋进方括号后读者得停下来想它绑定到哪一层，泛型参数名在这里反而有信息量。**④ 没有内联约束的 105 处不碰**：把 `where` 子句的约束搬进 `some` 要逐条判断约束是否只涉及这一个参数，属于另一类改写。**⑤ 验证靠编译器而不是人工复核**：判据的「函数体里没用到」由脚本按标识符出现次数判定，正则解析 Swift 必有边界情况，但误判方向单一——漏改只是少改一处，误改一定编译不过（`cannot find type in scope`）。
- **落地模块**：522 处参数、135 个文件，跨整个 spine——`MachOResolving` / `MachOPointers` / `MachOSwiftSection` / `SwiftInspection` / `SwiftDump` / `SwiftDeclaration` / `SwiftIndexing` / `SwiftPrinting` / `SwiftInterface` / `SwiftLayout` 以及 `Tests/`。按约束分布：`MachOSwiftSectionRepresentableWithCache` 179、`ReadingContext` 157、`MachORepresentableWithCache & Readable` 66、`MachORepresentableWithCache` 41、`MachOFieldLayoutRenderable` 41、其余 38。
- **一个差点踩到的坑**：改写脚本按 `Tests/**/*.swift` 展开时，首轮 dry-run 把 `Tests/Projects/SymbolTests/SymbolTestsCore/` 下四个 fixture 源文件算进了计划。那是编译成 `SymbolTestsCore` 二进制、供 ABI 基线比对的源码，改它会让所有版本化基线失效。脚本里已加显式排除——**任何对 `Tests/` 做批量文本改写的工具都必须排除 `Tests/Projects/`**。
- **验证**：`swift build` 通过 0 error；`swift test --skip IntegrationTests` 全部 target 编译通过、0 编译错误。红的两个套件（`HostCacheSwiftUICoreMergedAccessorTests` 2 个 issue、`MultiPayloadEnumDescriptorCacheTests` 1 个）与本批无关，已二分确认：把 135 个文件还原到改写前（工作区逐字节等于 `a3ff2c45`）在同一个 scratch 跑同样两个 filter，得到完全相同的三个 issue、相同断言、相同行号——与上一节记录的基线状态一致。随后恢复并逐字节校验，重新构建通过。**未跑渲染 A/B**：opaque parameter 是纯语法糖，生成同一个泛型签名，输出不可能漂移，且全量测试的 snapshot 基线已覆盖。
- **关联文档**：[0044-opaque-parameters-for-single-use-generics](../Evolutions/0044-opaque-parameters-for-single-use-generics.md)。
- **对应版本**：纯书写形式改动，输出零变化；0.20.0。

## 2026-09-18 opaque 参数没有运行时可见约束时的崩溃（RuntimeViewer 批量导出 PhotosUIFoundation）

- **时间段**：2026-09-18（单日）。
- **动机**：RuntimeViewer 3.0.0 Debug 批量导出 macOS 26.7 的 `PhotosUIFoundation` 时整个进程被 `Index out of range` 杀掉。崩溃点是 `SwiftInterfaceBuilderOpaqueTypeProvider.opaqueType(forNode:index:)`：它把 opaque 类型描述符的协议约束按参数分组后**按位置**取（`elements[0]`，多个 `some` 时 `elements[index + 1]`），没有越界保护。触发它的声明是 `PhotosGroupingItemListManager.GroupItem.value`，lldb 里看到描述符自己一条约束都没有（`numRequirements` 与父级相同，全是继承来的）——源码只可能是 `some Sendable` 这类 marker protocol（编译器明确不记录，`GenMeta.cpp` 的 "Marker protocols do not record generic requirements at all"）或 `some Any`；`some AnyObject` 只有 layout 约束，provider 不读，同样到达空分组。`swift-section interface` 在同一镜像上不崩，只是因为它的 `--parse-opaque-return-type` 默认关闭、根本没挂 provider（lldb 里 provider 断点零命中）；带上 flag 的文件读取器一样崩——回归测试用的就是 `MachOFile`。
- **关键决策**：**① 按坐标查找而不是按位置**：opaque 的每个参数都在同一深度、下标就是它在声明里的序号（`Qr` 是 0，`QR<n>` 是 n + 1），所以用 `(depth, index)` 做 key 精确查表，查不到返回 nil，printer 打出裸 `some`——与 CLI 不挂 provider 时的输出形态一致，也是与用户确认过的取舍（没选 `some Any`，它会把 `some Sendable` 写成一个不对的类型）。**② 深度从描述符算，不从声明的 mangled 签名数**：`swift-demangle -expand` 证明成员方法的签名只写它自己新增的那一层参数数（`ASTMangler::appendGenericSignatureParts` 跳过上下文的深度），所以深度 = 父级参数数每增长一次算一层（同运行时 `_gatherGenericParameterCounts` 的规则，非泛型嵌套类型不占层）+ 声明自己是否泛型（看 type 节点是否套 `dependentGenericType`；constrained extension 的签名在 context 节点里，不算）。`GenericContext.depth` 不能用——它对每个带泛型上下文的父级都加一，非泛型嵌套类型会多算一层。**③ 错误处理按用户要求分两档**：走不到的状态（描述符没有自己的参数、约束落在 opaque 深度之外）`#log(.fault)` 加 `assertionFailure`，release 下返回 nil；`catch` 里原本静默吞掉的读取失败改为 `#log(.error)` 带声明名与错误。`@Loggable` 走协议形式（provider 是泛型 struct）。
- **落地模块**：`SwiftInterface`（`SwiftInterfaceBuilderOpaqueTypeProvider.swift`，`Package.swift` 补 `FoundationToolbox` 依赖）；新增 `Tests/SwiftInterfaceTests/OpaqueParameterWithoutProtocolRequirementTests.swift`（即时编译 fixture：`some Sendable`、`(some Equatable, some Sendable)`、`some AnyObject`、`some Any`，以及泛型类型成员 / 泛型成员 / 非泛型嵌套类型三种深度），修复前以同一个 `Index out of range` 崩溃，修复后 4 tests 全绿。
- **验证**：临时进程内测试（`dlopen` PhotosUIFoundation + `MachOImage` + provider）修复前稳定复现同一崩溃、修复后通过，`GroupItem.value` 渲染为 `var value: some {`；`SwiftInterfaceTests` 与 `SwiftSectionCommandTests` 全过（连同临时进程内测试共 223 tests / 42 suites）。**未跑渲染 A/B**：改动只影响原本会崩或已经渲染为裸 `some` 的路径，既有 opaque E2E 断言（`some Swift.Equatable & Swift.Sequence<[A]>` 等）覆盖了按坐标查找与按位置取值一致的全部形状。
- **一个被自己误导的弯路**：排查中先用 CLI 跑了 `_PhotosUI_SwiftUI`，看到 `PhotosPicker<A>.body`、`PHLivePhoto.transferRepresentation` 和一串 `View` 扩展方法都是裸 `some`，一度判断为跨镜像协议在 cache 镜像里读取失败被 `catch` 吞掉。lldb 证明 provider 从未被调用：`swift-section interface` 只在 `--parse-opaque-return-type` 下挂 provider，默认关闭；带上 flag 后这些声明全部正确渲染为 `some SwiftUI.View` / `some CoreTransferable.TransferRepresentation`，零错误日志。模块文档原先写的「opaque provider 默认挂」是错的，已改正。**用 CLI 复现 RuntimeViewer 的 opaque 问题必须带这个 flag。** 另：`RenderingVerificationTests` 的进程内那一腿没有注册 opaque provider，所以 A/B 验证从来没覆盖过这个 provider，另案。
- **追加（2026-09-18，第二轮，对照官方文档）**：用户要求对照 Swift 编译器源码树里《Compiling Swift Generics》的「Opaque Result Types」一章（`docs/Generics/chapters/opaque-result-types.tex`）审视现有解析代码，章节全文译成中文落在 [References/SwiftGenericsOpaqueResultTypes.md](References/SwiftGenericsOpaqueResultTypes.md)（`Documentations/Internal/References/` 是本批新开的目录，收外部权威资料的中译）。对照结果：坐标系（深度 = 外层最大深度 + 1、下标按 `some` 顺序）、sugar 脱糖、按可用性分支的多张底层类型替换表、跨模块引用的带替换表 opaque archetype、descriptor 尾部 underlying argument 的排布（先每个 opaque 参数的替换类型，再根参数落在 opaque 深度上的 conformance 各一张 witness table，`GenMeta.cpp` 的 `opaqueTypeRequiresWitnessTable`）五点已对齐。用临时 dylib 对拍出三个同根问题——**① 父类约束整个丢失**：文档明列的两种约束形态之一，`some Base` 打成裸 `some`、`some Base & P` 打成 `some P`；`OpaqueType.requirements(in:)` 只放行能找到 same-type 节点的 `.type` 约束、provider 只收 `isProtocol`，两处都不认 kind `2`（baseClass）。**② 外层 dependent member 做主关联类型实参时协议限定没剥**：文档自己的例子 `some Sequence<T.A.A>` 打成 `some Swift.Sequence<A.Probe.N.A.Probe.N.A>`。**③ 实参丢泛型实参**：`some Sequence<GenericBase<Int>>` 打成 `some Sequence<GenericBase>`、`Set<Int>` 打成 `Swift.Set`。②③ 同根：provider 拿上游 `NodePrinter` 打「类型名」用的 `.opaqueTypeBuilderOnly`（带 `removeBoundGeneric`，且会把关联类型的协议限定原样打出）来打完整类型；用户提示库里已有处理——确实有，`SwiftPrinting` 自己的 `printDependentAssociatedTypeRef` 与 `GenericContext+Dump.swift` 的 `dumpProtocolMangledName` 都剥限定，只是 provider 没走它们。修法：`requirements(in:)` 与 provider 两处放行 baseClass、父类排组合最前（与编译器 `.swiftinterface` 同形）；新增 `Node.strippingAssociatedTypeProtocolQualifiers()`（`SwiftDeclarationRendering`，`Node.Rewriter` 实现），实参与父类改用去掉 `removeBoundGeneric` 的选项打印。顺带从 `RequirementBuilder.cpp` 查实「反向 pin」的成因：same-type 连通分量的代表元在左，加权类型参数序让外层参数永远是代表元，写进专题文档 §2.3。**有意不动的**：`some AnyObject`（layout 约束）与 `some Any` / marker protocol 仍是裸 `some`；`some Sequence<Foo<Int>>` 之外的 dump 路径不受影响（`requirements(in:)` 只有 provider 一个调用方）；展不开的 opaque 引用改用 `@_opaqueReturnTypeOf` 合法拼法兜底、`numUnderlyingTypeArugments` 拼写、`(some P).Element` 的化简三项列为可选改进未做。测试：新增 `OpaqueConstraintRenderingTests`（现场编译 fixture：`some Base`、`some Base & P`、`some GenericBase<Int> & P`、`some Sequence<Walker.Next>`、`some Sequence<Walker.Next.Next>`、`some Sequence<GenericBase<Int>>`、`some Sequence<Set<Int>>`），修复前 4 tests 全红共 7 issues、修复后全绿；回归 `SwiftInterfaceTests` + `SwiftSectionCommandTests` + `SwiftDumpTests` + `SwiftDeclarationRenderingTests` 共 344 tests / 59 suites 全过，退出码 0。**未跑渲染 A/B**：改动只影响 `--parse-opaque-return-type` 下原本打错或打不出的形状，A/B 的三条腿都没挂 opaque provider（上一轮已记录）。跨模块 witness 的一个使用提醒：`--dependency-search-path` 传目录只匹配绝对 load name（`DependencySearchPath.systemRoot` 的设计），同目录下 bare load name 的兄弟 dylib 要把文件路径直接传进去。
- **关联文档**：[OpaqueReturnTypeResolution.md](OpaqueReturnTypeResolution.md) §1.3、§1.4、§2.3、§4.6、§4.7，[Modules/SwiftInterface.md](Modules/SwiftInterface.md) 子系统 2，[References/SwiftGenericsOpaqueResultTypes.md](References/SwiftGenericsOpaqueResultTypes.md)。
- **对应版本**：0.20.0；main（0.19.0）同样带此 bug，RuntimeViewer 链接的就是它。

## 2026-09-18 展不开的 opaque 引用改用 `@_opaqueReturnTypeOf`、`(some P).Element` 投影、`numUnderlyingTypeArguments` 改名（提案 0045 opaque-reference-spelling-and-member-projection）

- **时间段**：2026-09-18（单日，紧接上一节的对照官方文档那轮）。
- **动机**：对照官方 Opaque Result Types 一章列出的三项可选改进，用户裁定「这几个都改，第 1 和 3 加一个开关，interface 就写 `@_opaqueReturnTypeOf`，dump 要展示更多的信息，不考虑是否能编译」。**①** 展不开的引用（描述符所在镜像不在搜索路径里、thunk 读不出）打成 demangler 的 `<<opaque return type of …>>.0`，不是合法 Swift，且 diff 的 `assocwitness:` key 会随之漂移；Swift 引用已有 opaque archetype 只有 textual interface 的 `@_opaqueReturnTypeOf("mangling", n) __<实参>` 这一种语法。**②** 跨模块的 `(some P).Element`（owner 在开了 library evolution 的另一个模块里，witness 是 opaque archetype 的成员，mangling `Qo` + `Qx`）展开后停在 `IndexingIterator<[Int]>.Element`，官方算法第 3 步会投影成 `Int`。**③** `numUnderlyingTypeArugments` 拼错，MachOKitUI 还在用。
- **关键决策**：**① 开关落在节点层**（`OpaqueReferenceSpelling`，`.textualInterface` / `.annotated`）：indexer 冻结 witness 文本走上游 `NodePrinter`、dump 走宿主 resolver、interface 走 `SwiftPrinting`，三条路只有节点层公共——残留的 `opaqueType` 改写成 `.identifier` 叶子，两套打印器对 `.type(.identifier)` 都原样打字；dependent member 的 base 是这种叶子时加括号，与编译器同形。mangling 由名字节点重新 mangle（去掉 `_$s` 的前导下划线），指针形式先读描述符走 `demangleContext`、再退到描述符符号。签名里按名字的引用在 `SwiftPrinting.printOpaqueType` 里同样拼成 attribute（符号 demangle 出来的永远是名字形式，不需要镜像）。**② 投影复用 `SwiftLayout` 的 `ImageUniverse`**（`resolveAssociatedTypeWitness` 是 `DependentMemberTypeBridge` 算布局用的同一份索引），新公开入口 `projectedAssociatedTypeWitness(base:associatedTypeReference:)` 返回节点；universe 按根镜像 + 搜索路径懒建、`SharedCache` 缓存、NSLock 串行（`ImageUniverse` 自身不同步）；搜索路径 = 按名字展开那组 + 宿主 cache（stdlib 的记录在那里，CLI 给了 `--dependency-search-path` 时 thunk resolver 那组没有 cache）。rewriter 自底向上，访问 `dependentMemberType` 时 base 已被展开成具体 nominal，cheap 判断（六种 nominal kind）挡住泛型 witness 里成千上万的 `A.Element` 不去建 universe；anchor protocol 缺失不投影；递归共用嵌套上限；每一跳记进 `OpaqueTypeResolution.projectedMembers`，dump 在 typealias 上方逐跳注释，interface 只打答案。**③ 保留 deprecated 转发一个版本**（0022 的先例），覆盖率 allowlist 两个名字都登记。**一个假设被 fixture 推翻**：原打算断言 interface 逐字等于 `swiftc -emit-module-interface` 的输出，但 `Outer.body: some Equatable { helper() }` 的 witness 编译器写 `body` 自己的 opaque（`$s11ProbeClient5OuterV4bodyQrvp`），二进制记录已被 IRGen 代入一层指向 `helper()`——拼法同、层级差一；改为显式期望串，只在 client 自己没有 opaque 的投影 fixture 上与编译器逐字比。
- **落地模块**：`SwiftDeclarationRendering`（`OpaqueReferenceSpelling.swift`、`DependentMemberProjection.swift` 新增；`Node+OpaqueType.swift` 接线与账本；`ConditionalWitnessComment.swift` 加投影注释行；`InProcessAccessorFunctionResolution.swift` 透传开关）、`SwiftLayout`（`ImageUniverse+AssociatedTypeWitnessProjection.swift`）、`SwiftDump`（`AssociatedTypeDumper` 用 `.annotated` 并打注释行）、`SwiftPrinting`（`printOpaqueType`）、`MachOSwiftSection`（改名）。译文 [References/SwiftGenericsOpaqueResultTypes.md](References/SwiftGenericsOpaqueResultTypes.md) 按用户要求重写：书中术语保留英文、交叉引用写原文件名。
- **验证**：新增 `ProjectedOpaqueMemberWitnessTests`（离线两跳投影、账本、无搜索路径时 `Element` / `Output` 逐字等于编译器 interface、进程内 dlopen 一腿）与 `OpaqueWitnessDumpAnnotationTests`（dump 的 `.annotated` 拼法与逐跳注释），改写 `CrossImageOpaqueReferenceTests` 的三个"展不开"用例；先落 API 骨架跑红（11 tests 9 red）再接线跑绿（11 tests 全过）。本地全量（`--skip IntegrationTests`）1946 tests / 372 suites，3 个 issue 全部是 `SharedCacheResolveTests` 靠墙钟断言并行度的既有假失败（单独复跑 4 tests 0.056 s 全过）。重建 CLI 在探针 dylib 上端到端：不给搜索路径 `typealias A = @_opaqueReturnTypeOf("$s9ProbeCore1QPAAE1fQryF", 0) __<Probe.SQ>`，给了 core 文件 `Swift.Int`，dump 尾随 `/* (extension in ProbeCore):ProbeCore.Q.f() -> some */`。**未跑渲染 A/B**：改动只影响原本打成 `<<opaque return type of …>>` / 未化简 `.Element` 的 witness 与签名，三条腿的样本（macOS cache、模拟器 runtime、in-process）在提案 0033 之后这类行已为 0（`SimulatorRuntimeThunkResolutionTests.aWitnessNamingAnotherImagesOpaqueTypeExpands` 断言 by-name 残留为空），全量套件里的 SwiftUI 集成套件照常通过。
- **关联文档**：[OpaqueReturnTypeResolution.md](OpaqueReturnTypeResolution.md) §1.5、§2.6，[Modules/SwiftLayout.md](Modules/SwiftLayout.md) 子系统 7，[PrinterNodeKindParity.md](PrinterNodeKindParity.md)、[OpaqueTypeResolutionProgress.md](OpaqueTypeResolutionProgress.md)、[AccessorThunkResolutionExplained.md](AccessorThunkResolutionExplained.md) 的相关行，提案 [0045-opaque-reference-spelling-and-member-projection](../Evolutions/0045-opaque-reference-spelling-and-member-projection.md)。
- **对应版本**：0.20.0；`numUnderlyingTypeArugments` 的 deprecated 转发在再下一个版本删除。

## 2026-09-19 NodePrinter 补声明层协议、Context 按层拆角色（提案 0035）

- **时间段**：2026-09-18 → 2026-09-19（两日）。
- **动机**：用户审阅 `SwiftPrinting/NodePrinter/` 与 `NodePrintables/`，认可按节点家族拆协议的方向，但 Printer 一层重复太多：Variable / Subscript / Function 三个 struct 各抄一遍声明级逻辑（修饰符、从 `global` 到实体的解包链、`targetNode` 记录、`isProtocol` 探测、`where` 子句、访问器块），四个 struct 各平铺 9 个状态字段；`Context` associatedtype 只装两个只对当前节点生效的提示，五层里只有 FunctionType 读它，其余四层收下即丢。
- **关键决策**：**① 补声明层协议 `MemberDeclarationNodePrintable`**，而不是最小抽 helper、单 struct 加 enum、或会话 / 作用域 / 算法三分——与下层既有手法一致、保留按种类分文件、构造签名不动（7 处调用点、28 处测试构造零改动）；三分是终点形态但改动最大且模块近期提交密集。**② 9 个字段进 `Context` 并按层拆角色协议**（用户本意「每个 Printable 只知道自己需要的 Context」）：每层在自己的文件里声明只含自己读写属性的 `*NodePrintableContext`，两层同名声明由一个存储属性满足，`isProtocol` 在类型层只读、声明层可写；具体类型 `InterfaceNodePrinterContext<Target>`。**③ `isAllocator` / `isBlockOrClosure` / `asPrefixContext` 不进存储 Context，改成 `NodePrintOptions` 参数**——只对当前节点生效，存到 context 会漏给子节点（参数里的闭包 `(Int) -> Void` 会被当声明打成 `(Int)`）；`isBlockOrClosure` 默认取 true，消掉 `nil` 与 `Context()` 两个默认不一致的旧状。**④ `isStatic` 作解包链参数**，`target` / `delegate` 留在 printer 上。顺带：`printName` 的死返回值、`shouldPrintContext` 死分支、三个单 case `Error` 合一、注释掉的 `where` 块、两目录内缩写全名化。
- **落地模块**：`SwiftPrinting`（`NodePrintables/MemberDeclarationNodePrintable.swift` 新增；`NodePrintable` / `InterfaceNodePrintable` / `BoundGeneric` / `Type` / `DependentGeneric` / `FunctionType` 六个 printable 改写；四个 printer 150 / 149 / 181 / 38 → 64 / 51 / 97 / 24 行，模块净减 246 行）。全部 internal，无公开 API 变更。
- **验证**：`SwiftPrintingTests` 34 / 34；`SwiftInterfaceTests` 改动前后失败集合相同（`ProjectedOpaqueMemberWitnessTests` 四例的即时编译 fixture 缺 `-language-mode`，工具链既有问题，另案）；渲染 A/B 96 对逐字节一致（归档 cache macOS 15.5 / 26.6、模拟器 iOS 15.5 / 16.4 / 17.5 / 18.5 / 26.5、进程内 MachOImage 六框架双路）。A/B 基线侧用同 commit 的临时 detached 检出而非 `next` worktree（后者的 `Package.resolved` 未开本地依赖，构建时会被重写）；脚本的归档目录常量随卷改名更新为 `26.6`。
- **追加（2026-09-19，合入后）**：四个 printer 的 `Target` 泛型化（`TypeNodePrinter<Target: NodePrinterTarget>` 等），`Semantic*NodePrinter` 别名钉 `SemanticString` 供 `SwiftDeclarationPrinter` 与测试使用，`declarationNodeKinds` 改计算属性。新增 `RecordingPrinterTarget`：记录每次 write 的 state / parentKind / 当前 scope、push / pop、append 的测试用 target，六个测试钉住 scope 配对、barrier 归属、语义 state 与 memo 拼接，并以 `String` target 对照 `SemanticString` 证明泛型成立。随后把 `declarationNodeKinds` 的 `Set` 字面量提到文件级常量：计算型 `static var` 返回 `Set` 字面量在 Swift 6.4 下每次访问都重建（实测约 70 ns，文件级常量约 17 ns），编译器只外提数组字面量、不会把它变成 once 初始化。
- **关联文档**：提案 [0035](../Evolutions/0035-node-printer-declaration-layer-and-context-roles.md)；[PrinterNodeKindParity.md](PrinterNodeKindParity.md)、[FinalKeywordAndLazyAccessorTypeRecovery.md](FinalKeywordAndLazyAccessorTypeRecovery.md) 指向旧布局的句子同步；[SystemFrameworkRenderingVerification.md](SystemFrameworkRenderingVerification.md) 补目录改名与 stdout 缓冲两个坑。顺带把此前漏登记的提案 0034 补进两处索引。
- **对应版本**：0.20.0。

## 2026-09-20 识别 `@objc @implementation` 类（提案 0046 objc-implementation-class-recognition）

- **时间段**：2026-09-20（一日）。
- **动机**：用户问 SE-0436 的 `@objc @implementation` 类能不能识别，并指出 Apple 已大量采用（NSGlassEffectView）。核实：编译器把这类类编成纯 ObjC class object（`__swift5_types` / `__swift5_fieldmd` 里没有它，Swift bit 为 0），Swift 侧只剩 extension 形态的成员符号、`Wvd` 字段偏移全局变量和本镜像定义的 `$sSo<类>CMa`；macOS 26.7 的 AppKit 有 38 个、Catalyst UIKitCore 约 115 个。今天 interface 把它们打成普通 `extension __C.X`、存储属性退化成计算属性，dump 完全看不到。
- **关键决策**：**① 索引放 SwiftInspection**（已依赖 MachOObjCSection 与 MachOFoundation，位于 SwiftDump 与 SwiftDeclaration 之下，两条路径共用）。**② 证据两档**：definitive（**导出的** accessor 或 `Wvd`）与 inferred（`?` / 空 ivar encoding，头部内联标注）；IMP 处的 Swift 符号从触发条件降为佐证——方法表只对命中的类读，否则索引的代价是一次 class-dump。accessor 必须是导出的这一条是渲染 A/B 抓出来的：SwiftUICore 里 clang 编的 `DateFormattingContext` 在 cache 本地符号表里有一个 hidden 的 non-unique accessor（imported 类的 `PublicNonUnique` linkage 谁用谁发），第一版把它当成了证据。**③ ivar 与 `Wvd` 按偏移值 join**（fixture 里 header 声明的属性其 ivar name 为空指针）。**④ 没有任何成员符号的命中类合成空 extension**，否则 inferred 档在 interface 里无处落脚。**⑤ 不进 ABI 快照、不做 selector 反推 `@objc`、category 块合并显示**。**⑥ thunk 归属抽成 `MemberAttributeApplication`，extension 成员从此也拿到 `@objc` / `@nonobjc` / `distributed`**——顺带修正的忠实度问题，interface 输出会多出这些 attribute。**⑦ dump 新段默认开启**（用户要求 dump 信息最大化）。
- **落地模块**：`SwiftInspection`（`ObjCImplementationClassFacts` / `ObjCImplementationClassIndex` + 门面 `ObjCImplementationClasses`；Package.swift 补 FoundationToolbox 与 MachOCaches 依赖）、`MachOSwiftSection`（`CImportedModuleNames` 升 package）、`SwiftDeclaration`（`ExtensionDefinition.objcImplementation`、`VariableDefinition.objcImplementationStorage`、`MemberAttributeApplication`、两个 `+ThunkAttributes`、两个新事件）、`SwiftIndexing`（识别挂接、合成 extension、事件、缓存清理）、`SwiftPrinting`（头部 attribute、存储属性渲染、`Keyword.atImplementation`）、`SwiftDump`（`ObjCImplementationClass` + dumper）、`swift-section`（`SwiftSection.objcImplementationClasses`）、`MachOTestingSupport`（`ObjCImplementationFixture`）。
- **验证**：新增四个测试套件（fixture 三档 + 反例 + 事件；AppKit 系统 cache 门控；dump 段；CLI 选项）；全量 `swift test --skip IntegrationTests` 与渲染 A/B 结果见任务报告。
- **关联文档**：提案 [0046-objc-implementation-class-recognition](../Evolutions/0046-objc-implementation-class-recognition.md)；实现说明 [ObjCImplementationClassRecognition.md](ObjCImplementationClassRecognition.md)；术语表「ObjC implementation class」；[Modules/SwiftDeclaration.md](Modules/SwiftDeclaration.md) 补一节。
- **对应版本**：0.20.0。

## 2026-09-20 从 ObjC 祖先链还原 `override`（提案 0047 objc-ancestor-override-recovery）

- **时间段**：2026-09-20（一日，紧接上一节）。
- **动机**：用户看到 `@objc @implementation extension __C.NSGlassEffectView` 里 NSView 的方法都没有 `override`。核实：interface 的 `override` 只来自 vtable override 表，而覆写 ObjC 继承来的成员时编译器只发一条新的普通 vtable 项（`NeedsNewVTableEntryRequest` 对「被覆写者来自 clang」答 true），`@implementation` 类连 vtable 都没有——SwiftUI 165 个、AppKit 173 个 ObjC 派生类同样受影响。用户决定一并覆盖所有 ObjC 派生的 Swift 类，并要求接收 ObjCSection 那边索引器的内容而不是再读一遍。
- **关键决策**：**① 判据在 ObjC 侧**——类自己的方法表里 selector 被祖先实现即覆写，Swift 语义保证 selector 撞祖先只能是 override。**② 数据来源做成接缝**：`ObjCClassHierarchyProviding` + 按镜像弱引用的注册表，宿主递进已有的 ObjC 索引（RuntimeViewer 对每个镜像先建 ObjC 索引），库自己的 `ObjCClassMethodIndex` 只是兜底；`SwiftIndexing` 给 `ObjCIndexing.ObjCInterfaceIndexer` 一个适配器。**③ 联结三档**：`To` 符号在 IMP 处；OS 框架 strip 掉了 `To` 符号（IDA 核实 `-[NSGlassEffectView layout]` 的 IMP 是无名代码 `bl $s…layoutyyF`），于是用 SwiftThunkAnalysis 的解码器反汇编 thunk 收它引用的成员实现，配「所属类」与「importer 拼法」两道守卫；只按名字的第三档实现但默认关（用户既定裁决「只联结不猜」，是否默认开待裁定）。**④ 覆写的类方法打 `class`**，`override static` 不是合法 Swift。**⑤ 事实不进 ABI 快照**。
- **落地模块**：`SwiftInspection`（`ObjCClassHierarchy` / provider 接缝与注册表 / `ObjCClassMethodIndex` / `ObjCAncestorOverride` + 表 / `ObjCMemberShape`；`NodeTypeNaming` 从 SwiftLayout 下沉为 package）、`SwiftThunkAnalysis`（`ObjCOverride/ObjCAncestorOverrides`、`ObjCMethodThunkReferences`）、`SwiftDeclaration`（三种成员定义的 `objcAncestorOverride`，`isOverride` / `isClassMember` OR 上它；`ObjCAncestorOverrideApplication`）、`SwiftIndexing`（extension 接入、`registerObjCClassHierarchyProvider`、适配器、驱逐）、`SwiftDump`（链注释与 `overrides` 注释）；Package.swift 给 SwiftIndexing 加 `ObjCIndexing` / `ObjCMetadataSource` / `SwiftThunkAnalysis` 依赖。
- **验证**：新增三个套件（fixture 三种覆写 + 两条腿 + provider 等价 + 形状规则；AppKit 门控；dump）；macOS 26.6 AppKit interface 的 `override` 行 2 → 52，NSGlassEffectView 15 个覆写标出 9 个，其余 6 个是内联掉的方法体；全量测试与渲染 A/B 见任务报告。
- **关联文档**：提案 [0047-objc-ancestor-override-recovery](../Evolutions/0047-objc-ancestor-override-recovery.md)；实现说明 [ObjCMemberRecovery.md](ObjCMemberRecovery.md)；任务报告 [TaskReports/2026-09-20-objc-ancestor-override-recovery.md](TaskReports/2026-09-20-objc-ancestor-override-recovery.md)；术语表「ObjC ancestor override」。
- **对应版本**：0.20.0。

## 2026-09-21 从 ObjC 方法表还原每个 `@objc` 成员（提案 0048 objc-member-selector-recovery）

- **时间段**：2026-09-21（一日，紧接上一节）。
- **动机**：用户追问「selector 与 Swift 名不一致编译器怎么处理」，进而提出让符号索引顺手收 ObjC 符号、拿 `bl` 地址匹配 ObjC 方法。调研确认方向相反（`bl` 目标是 Swift 实现，ObjC 方法在链的起点）且 ObjC 方法符号在系统 cache 里同样被 strip，成立的变体是从方法表建成员表；同时发现一个更大的既有盲区——成员级 `@objc` 只来自 `To` thunk 符号，OS 框架 strip 掉它之后系统 cache 的 AppKit interface 一万行里成员级 `@objc` 为零，连带 `final` 还原把 `@objc dynamic` 成员错标 `final`、export-status 豁免失灵。
- **关键决策**：**① 把上一节「方法表条目 → Swift 成员」的联结推广到类的每一条方法**（实例表、元类表、本镜像 category），得到 per-class 的 ObjC 成员表，覆写表成为投影；类型按新范围改名（`ObjCAncestorOverride*` → `ObjCMember*`，只在 `next` 上、未发布）。**② 显式 selector 用编译器的正向默认推导判**（`Decl.cpp getObjCSelector` 逐条移植：介词抑制 `With`、`throws` / `async` 追加段、setter 无 `is` 处理），与 importer 拼法一致性检查分工：前者无损判事实，后者有损做守卫。**③ 两类成员不算显式**：覆写（selector 继承自被覆写者）、`@objc` 协议要求的 witness（继承自要求）；祖先链没走完或协议读不到时**不下判定**——第一轮 A/B 在模拟器运行时的 SwiftUI 文件上把 UIKit 覆写全判成了显式 selector，改成 fail closed。`@implementation` 体一度想豁免（AppKit 上 8 个显式 selector 有 7 个在那里），编译器用 fixture 证明相反——它同样从 Swift 名推导 selector 并要求头文件有它，那 7 处是源码写了 `@objc(name)`。**④ 归宿在 SwiftInspection / SwiftThunkAnalysis**，不进 `MachOSymbols`——那一层不依赖 MachOObjCSection。**⑤ strip 后显式 selector 不还原**：第二档守卫天然拒绝改过名的 selector，放宽就是猜。
- **落地模块**：`SwiftInspection`（`ObjCMember` / `ObjCMemberTable`、`ObjCMemberShape.defaultSelector` 与 subscript 形状、`ObjCClassHierarchy.adoptedProtocolSelectors`、`ObjCClassMethodIndex` 读 category 与协议 selector、读取器协议加 category / 协议读取）、`SwiftThunkAnalysis`（`ObjCMembers/ObjCMembers`：全表联结、`@implementation` 清显式标记）、`SwiftDeclaration`（`objcMember` 字段、`ObjCMemberApplication` 补 `.objc`、getter 优先）、`SwiftIndexing`（Swift 类的 extension 也过表；适配器折进 category 与协议）、`SwiftPrinting`（`@objc(selector)`）、`SwiftDump`（`// @objc -[Class selector][, explicit selector] (证据)`，export-status 豁免查表）。
- **验证**：`ObjCMemberRecoveryTests` / `AppKitObjCMemberTests` / `ObjCMemberDumpTests`（含 `.strippedLocals` 变体上的 `@objc` 与 `override`、显式 selector 的两条腿、witness 排除、category 里的 `override`、`ObjCClassInfo` 链的 category 去重与协议 selector、编译器默认推导对照表）；macOS 26.6 AppKit interface：成员级 `@objc` 0 → 97，`final` 误标去掉 1 处，逐行分类零条未解释差异；全量测试与渲染 A/B 见任务报告。
- **补记（2026-09-22）**：第三档「只按名字」的开关从进程级静态属性改为按镜像的 `ObjCMemberRecoveryOptions` / `ObjCMemberRecoveryOptionsStore`（SwiftInspection），接到 `SwiftDeclarationIndexConfiguration.infersObjCOverridesFromSelectorNames`（indexer 在 `prepare()` 注册，claim 随最后一个 indexer 驱逐）与 `dump` / `interface` 的 `--infer-objc-overrides`；dump 侧补了同一档（`ObjCMemberRendering.inferredOverrides`），`@implementation` 方法行写 `overrides NSView (selector name, no symbol evidence)`。默认仍关。起因：用户在 macOS 26.7 AppKit 的 `NSGlassEffectView` 上看到 `viewDidHide` / `viewDidUnhide` / `encode(with:)` 没有 `override`——lldb 反汇编证实 IMP 里只剩 `objc_msgSendSuper2` / outlined helper；顺带核实 `_cornerConfiguration` 不是覆写（运行时 `class_getInstanceMethod(NSView, _cornerConfiguration)` 为 NULL）。fixture 加 `.optimizedStripped` 变体（`-O` + `strip -x`）固定两条路径与 CLI flag。任务报告 [TaskReports/2026-09-22-objc-override-inference-switch.md](TaskReports/2026-09-22-objc-override-inference-switch.md)。
- **再补记（2026-09-22，当日第二次）**：上面那套按镜像的开关整体删除，第三档改为**始终索引**——索引记录它找到了什么，用不用是消费者的事。`dump` 无条件渲染这一档（它本来就为每条联结标证据，第三档写作 `(selector name, no symbol evidence)`，不会被读成联结上的），`dump` 上的 flag 随之取消；`interface` 只有 `override` 一个关键字、没处说明来源，开关改挂 `SwiftDeclarationPrintConfiguration.infersObjCOverridesFromSelectorNames`（CLI `interface --infer-objc-overrides`），默认仍关。配套的硬约束：第三档**不得**在索引期往 `attributes` 写 `.objc`——紧接着跑的 `final` 还原会把它当作 `@objc dynamic` 的证据，`--exported-only` 的过滤也读它，两个判断都先于消费者的裁决落定且收不回来。所以四个关键字（`@objc` / `override` / `class` / 压制 `final`）统一交给新增的 `ResolvedObjCMemberFacts.resolve(...)` 在渲染时一次给出，定义自己的 `isOverride` / `isClassMember` 退回只认前两档（`ObjCMember.isJoinedOverride`）。起因是用户的一句要求：「改成始终索引，实际输不输出由 printer 决定，printer 读 indexer 产生的数据」。任务报告 [TaskReports/2026-09-22-objc-override-inference-always-indexed.md](TaskReports/2026-09-22-objc-override-inference-always-indexed.md)。
- **关联文档**：提案 [0048-objc-member-selector-recovery](../Evolutions/0048-objc-member-selector-recovery.md)；实现说明 [ObjCMemberRecovery.md](ObjCMemberRecovery.md)（自 `ObjCAncestorOverrideRecovery.md` 改名扩写）；任务报告 [TaskReports/2026-09-21-objc-member-selector-recovery.md](TaskReports/2026-09-21-objc-member-selector-recovery.md)；术语表「ObjC member table」。
- **对应版本**：0.20.0。

## 2026-09-21 ObjC 祖先链走依赖闭包（提案 0049 objc-ancestor-dependency-closure）

- **时间段**：2026-09-21（一日，紧接上一节）。
- **动机**：ObjC 成员表在 cache 镜像与进程内都能跨镜像走到根，但独立的 Mach-O 文件（app 二进制、抽出来的框架、模拟器运行时的框架文件）上父类是 bind，链在第一跳就断：UIKit / AppKit 的覆写一个都标不出、显式 selector 一律不判、渲染 A/B 的模拟器腿没有一行 `override`。用户问「父类是 bind 这些能不能像 Layout 那样走闭包解析」——能，`dependencySearchPaths` 已通到 indexer，`PropertyWrapperTypeCatalog` 是同形状的先例。
- **关键决策**：**① 不抽 `ImageUniverse`，共享的是 `DependencyClosure`**：它的五个 resolver 全是布局问题，SwiftLayout 在 SwiftInspection 之上反向引用是环；祖先链只需「按名字找 class object」，`ObjCClassMethodIndex` 的名字表已有。**② 解析器按镜像登记、无人登记则默认系统 cache**（与 catalog 同一契约）：indexer 用配置路径注册、`dump` 用 `--dependency-search-path` 注册、进程内永远没有；「cache 内的根先查自己的 cache」试过又撤回——A/B 抓到 property-wrapper catalog 因此在 `cache-15.5` 腿丢掉 `@IdentityLink`。**③ 先问 export trie 再建名字表**：bind 只能落到导出符号，预检精确且省掉绝大多数镜像的 classlist 扫描。**④ hierarchy memo 键带解析器身份**，不靠注册时驱逐。**⑤ provider 交出的断链也续**，两条接缝在独立文件上等价。**⑥ 平台守卫放 `FileDependencyLocator`**：cache 镜像的 `LC_BUILD_VERSION` 平台与根不相交就不入索引——macOS cache 里 `/System/iOSSupport` 的 Catalyst UIKit 曾是 iOS 根裸名兜底的唯一候选；显式文件与 system root 不过滤；被拒的 load name 落既有的 `unresolvedLoadNames`。**⑦ 闭包与 catalog 共用一次求值**（`SharedDependencyClosure`）。**⑧ A/B 模拟器腿对两侧都传 `--dependency-search-path <RuntimeRoot>`**。**⑨ 祖先的 category 从根镜像与闭包里的独立文件折入**：文件世界里 category 不预挂（cache 里 dyld 预挂），Foundation 的 KVO 覆写在模拟器腿曾被判成显式 selector；category 所在镜像不在闭包里仍看不见，钉为边界。**已知边界**：iOS 18.5+ 模拟器文件的 `__objc_classlist` 有约六分之一读不出（UIKitCore 5017 项里 791 个 ro 读不到、624 个误读为元类），根类多在其中，链在那里断——底层读取器的问题，本提案不处理。SwiftLayout 的 `ObjCClassIndex` 不收拢。
- **落地模块**：`MachODependencies`（`DependencyPlatforms`、`FileDependencyLocator` 的 `platforms:`、`SharedDependencyClosure`）、`SwiftInspection`（`ObjCAncestorResolver` / `ObjCAncestorResolverStore`、`ObjCClassMethodIndex` 的续链 / memo 键 / `completingAncestors`、`ObjCClassHierarchies.removeCache` 一并清解析器）、`SwiftThunkAnalysis`（provider 结果续链）、`SwiftDeclarationRendering`（`PropertyWrapperTypeCatalog.make(root:dependencyImages:)`）、`SwiftIndexing`（`registerDependencyClosureConsumers`、新 claim）、`swift-section`（`dump` 注册、帮助文本）、`Scripts/run-rendering-ab-verification.py`（模拟器腿参数）。
- **验证**：`ObjCMemberRecoveryTests`（fixture 新增单独的 category dylib；文件腿链走完、显式 selector 与 `description` 覆写在文件上也标、category dylib 里的方法判为覆写、镜像不在闭包里的边界；空搜索路径 / `.empty` 下断在 `NSObject`；`.legacyBinds` 两种解析器；解析器与注册表；provider 续链）、`ObjCMemberDumpTests`、`FileDependencyLocatorTests`（平台守卫）；碰 fixture 的四个 suite 挂 `ExclusiveImageAccess`；`SymbolTestsCore` 三份快照重录（`isKind(of:)` 成 `override`）；渲染 A/B 见任务报告。
- **关联文档**：提案 [0049-objc-ancestor-dependency-closure](../Evolutions/0049-objc-ancestor-dependency-closure.md)；实现说明 [ObjCMemberRecovery.md](ObjCMemberRecovery.md)「祖先链走依赖闭包」一节、[Modules/MachODependencies.md](Modules/MachODependencies.md)；任务报告 [TaskReports/2026-09-21-objc-ancestor-dependency-closure.md](TaskReports/2026-09-21-objc-ancestor-dependency-closure.md)；术语表「ObjC ancestor resolver」。
- **对应版本**：0.20.0。

## 2026-09-23 特化后的私有类型名字：去掉运行时写进名字的 anonymous context

- **时间段**：2026-09-23（单日）。
- **动机**：RuntimeViewer 报告 macOS 26.7 上 AppKit `WindowPortal<AppKit.ButtonContent>` 的特化头部打成 `struct .WindowPortal<AppKit.ButtonContent>`。对方扫了 AppKit 全部 102 个能特化的泛型类型：20 处名字开头带点（16 处 anonymous context、4 处 extension context）；私有嵌套类型丢掉整条父链（`enum .Phase`）；私有类型当泛型实参时丢模块名（`<AXPocketMode>`）。根因：特化后的名字来自运行时 `_mangledTypeName`，运行时把编译器包在私有类型外面的 anonymous context 写成描述符地址 `AnonymousContext("$<地址>", …)`，interface 打印器把它打成空，`BoundDumpedTypeNameRenderer` 又无条件补分隔符。这不是回归：dump 路径自 `fdcb8814`（2026-06-10）起打出 `(unknown context at $…)`，interface 路径自 `513732de`（2026-07-31）改用同一个渲染器后变成开头的点，main 同样存在。
- **关键决策**：**① 在运行时名字的源头去掉 anonymous context（换成父节点）**，而不是给 interface 打印器加分支——dump 与布局注释用 Demangling 自带的打印器，地址本身也没有值得打印的信息；结果与离线命名在 shared cache 里一致。**② 修这一类而不是这一处**：五处 `_mangledTypeName` 调用（interface 头部/字段、dump 头部/字段、布局注释的泛型实参与 pack 元素、进程内 kind-9 witness）收敛到 `RuntimeTypeNameDemangling.node(forMetatype:)`，AGENTS.md 加一条规则防止再出现第六处直接调用。**③ 渲染器父节点为空时不写分隔符**，兜住打印器仍然拼不出的上下文。**④ extension context 不在本批**：它在离线 interface 里同样被打成空（26.5.2 AppKit 导出里是 `Invalidations.Tuple<A1, B1>`），是另一个原因，作为下一批；本批之后那 4 例只是不再带开头的点。**⑤ 讨论过自己实现 `_mangledTypeName`**：可行但约等于移植 700 行 C++，对本 bug 的 interface 输出没有差别，另议。
- **落地模块**：`SwiftDeclarationRendering`（新增 `RuntimeTypeNameDemangling.swift`；`SpecializedMetadataNodeSubstitution`、`RuntimeFieldLayoutBackend`、`InProcessAccessorFunctionResolution`、`BoundDumpedTypeNameRenderer`）、`SwiftDump`（`TypedDumper` 删掉重复的一份实现）；测试 `Tests/SwiftSpecializationTests/SpecializedRuntimeTypeNameTests.swift`（6 条）、`Tests/MachOSwiftSectionTests/SpecializedDumperFieldTypeTests.swift`（1 条）。
- **验证**：7 条新测试修复前全红（症状与报告逐字对应），修复后全绿。全量 `swift test --skip IntegrationTests`：2012 tests / 382 suites，只有 `SharedCacheTests` 里 3 条用墙钟时间断言并行度的测试失败（`differentKeysParallelViaTaskGroup`、`differentKeysParallelViaAsyncLet`、`concurrentCallsForDifferentKeysRunInParallel`），单独重跑全过，与本批无关。**未跑渲染 A/B**：改动只碰运行时来源的名字（进程内特化、进程内布局注释里的泛型实参、进程内 kind-9 witness），离线 reader 的输出不经过这些路径；A/B 的 MachOImage 那一腿若在展开字段偏移注释里遇到私有类型实参，会从 `(unknown context at $…)` 变成干净的名字，属于预期差异。**RuntimeViewer 端到端验证（合入 `next` 后）**：报告的例子变为 `struct AppKit.WindowPortal<AppKit.ButtonContent> {`；AppKit 102 个特化头部里带点的从 20 降到 0；全选项完整 interface 里含 `(unknown context at $…)` 的文件从 32 降到 0，233 行变化全是名字、偏移与布局数值零变化——详见实现说明「端到端验证」。
- **关联文档**：[SpecializedInterfaceBoundRenderingRestoration.md](SpecializedInterfaceBoundRenderingRestoration.md)「私有类型的运行时名字」、[GenericArgumentSubstitution.md](GenericArgumentSubstitution.md) §6。
- **对应版本**：0.20.0。

## 2026-09-23 extension context 打印成被扩展的类型

- **时间段**：2026-09-23（单日，紧接上一节）。
- **动机**：上一批只是让特化头部不再带开头的点；类型声明在另一个模块的类型的 extension 里时（`extension NSView { enum Invalidations }`），它的名字带一个 `Extension(<扩展所在的模块>, <被扩展的类型>)` 上下文节点，interface 打印器没有它的分支、打成空，每个引用都丢了被扩展的类型。离线 interface 一直如此（macOS 26.5.2 AppKit 导出：`Invalidations.Tuple<A1, B1>`），不是回归。
- **关键决策**：**① 打印成被扩展的类型（child 1）**，与 Demangling 打印器一致，只是不带 textual interface 写不出来的 `(extension in <模块>):`。**② 分支放在类型层分派器（`printNameInType`）而不是 `printType`**：`BoundDumpedTypeNameRenderer` 会把父上下文单独交给解析器，不经过 `printType`；成员声明的打印器从不打印自己的上下文子节点，所以分派器里加分支只影响「类型的上下文」这一种身份。**③ dump 不变**：它用的 Demangling 打印器本来就打出 `(extension in AppKit):__C.NSView.…`。
- **落地模块**：`SwiftPrinting`（`TypeNodePrintable.printNameInType` 加 `.extension`）、`SwiftDeclarationRendering`（只改注释）；测试新增 `Tests/SwiftInterfaceTests/ExtensionContextTypeNameTests.swift`（即时编译 fixture，按 `MachOFile` 生成完整 interface，3 条），`SpecializedRuntimeTypeNameTests` 的 extension 用例改为断言完整头部。
- **验证**：新增 3 条、收紧 1 条测试，修复前全红、修复后全绿。全量 `swift test --skip IntegrationTests`：2015 tests / 383 suites，失败 4 条——`SharedCacheTests` 的 3 条墙钟断言（同上一节，单独跑必过），以及 `GenericSpecializationTests.argumentCandidatePathSpecializesNonGenericCandidate`。后者是**既有的不稳定测试**：单独跑时当前代码 4 轮挂 2 轮，第一批之前的 `b3e93a80` 上也会挂，而且是同一条断言——`.candidate` 与 `.metatype` 两条路对同一个 `Int` 拿到两份不同的 `TestSingleProtocolStruct` metadata。与本批无关，另案。本地差分（基线 `a35daff9` 对候选，两侧 release CLI，macOS 26.7 系统 cache）：AppKit `dump` 逐字节相同；AppKit / SwiftUI / SwiftUICore 的 `interface` 分别变化 255 / 163 / 734 行，全部是在名字前插入被扩展的类型，详见实现说明「端到端验证」。没有用 A/B 脚本：它写死的归档 cache 目录 `macOS/26.6` 已不存在，会静默只跑 `15.5` 一条腿。
- **关联文档**：[SpecializedInterfaceBoundRenderingRestoration.md](SpecializedInterfaceBoundRenderingRestoration.md)「extension context（同日第二批）」「端到端验证」。
- **对应版本**：0.20.0。

## 2026-09-23 objc-section 并入：`swift-section objc` 子命令组（提案 0036）

- **时间段**：2026-09-23（单日）。
- **动机**：objc-section 原是 MachOObjCSection 仓库里的命令行，而那个仓库是 p-x9/MachOObjCSection 的 fork。fork 独有的命令行加上它的发布流水线，让同步上游的代价太高（用户原话：「这个仓库是fork的，维护两边很麻烦」）。两个命令行也已经在漂移：本仓库把 cache 读取换成了 `FullDyldCache`，objc-section 还是 `DyldCache`；`--sections` 的同源缺陷两边各修了一次；`Architecture` 等三个文件是逐字复制的。
- **关键决策**：**① 只搬命令行**，ObjC 的库留在 fork（本仓库本来就依赖它）。**② 做成子命令组而不是第二个可执行文件**：一个二进制、一个版本号、一条发布流程，homebrew-core 的配方不用改。**③ 纯搬迁、行为不变**，以 objc-section 0.8.106 的 Release 二进制为基准逐字节对比。**④ `MachOOptionGroup` 不合并**：`next` 上它带着 Swift 专用的 `--dependency-search-path`，合并会让每个 ObjC 子命令多出一个不起作用的参数，所以 ObjC 命令保留 `ObjCMachOOptionGroup`；`Architecture`、`SemanticColorScheme`、`MachOFile.load`、`String` 的着色扩展、`SemanticString.printColorfully` 用本仓库的那份。**⑤ 加载器的报错改用 `SwiftSectionCommandError`**，7 个 case 两边文本逐字相同，`ObjCSectionCommandError` 只留 ObjC 专有的 3 个。**⑥ ObjC 命令随之改用 `FullDyldCache` 读 cache 文件**，对比结果见下。**⑦ fork 那边等本改动随 swift-section 发版后再删**（MachOObjCSection 仓库的提案 0010）。
- **落地模块**：`swift-section`（`Sources/swift-section/ObjC/` 共 15 个文件，`SwiftSectionCommand` 挂上 `ObjCCommand`）、`Package.swift`（MachOObjCSection 下限 0.8.106，`swift-section` 目标加 5 个 ObjC 产品，`SwiftSectionCommandTests` 加 2 个）、`SwiftSectionCommandTests`（`ObjC/` 下 3 个套件，外加一条根命令接线测试）、`.github/workflows/macOS.yml`（测试白名单加 3 个套件）。
- **验证**：远程依赖模式（MachOObjCSection 解析到 0.8.106）下构建通过，CLI 目标零警告；`swift test --filter SwiftSectionCommandTests` 原始退出码 0，10 个套件 79 个测试全过。与 objc-section 0.8.106 的 Release 二进制逐字节对比 37 个用例加 5 个子命令的 `--help`：宿主 cache 的 Foundation / AppKit（5.6 MB）/ SwiftUI / SwiftUICore / CoreData 全量 dump、开满全部开关的 dump、`interface`、三种空结果、五种报错、直接读 15.5 与 26.7 的 cache 文件（`DyldCache` → `FullDyldCache` 的那条路径）、三个版本 CoreLocation 的 snapshot，以及 diff / evolution 的文本、`--json`、`--summary-only`、`--fail-on-breaking`。stdout 与退出码全部一致；stderr 只差用法提示里的命令名和 snapshot 写出的文件路径；快照 JSON 只差 `generatorVersion`（0.8.106 → 0.19.0）与 `createdAt`；`diff --help` 只差一处因命令名变长的换行。
- **关联文档**：提案 [0036](../Evolutions/0036-objc-subcommands.md)；使用指南 [ObjCCommandLine.md](../ObjCCommandLine.md) / [ObjCCommandLine_zh.md](../ObjCCommandLine_zh.md)；README「objc」一节。
- **对应版本**：0.20.0；changelog 要写迁移对照 `objc-section <子命令>` → `swift-section objc <子命令>`。

## 57. 为嵌套字段导出经布局校验的值大小

- **时间段**：2026-09-23 至 2026-09-24。

- **动机**：反编译器需要区分矩形坐标的 8 字节访问、点或尺寸的 16 字节访问和矩形整值；
  仅有偏移无法区分同一位置的聚合字段及首个子字段。
- **关键决策**：`NestedFieldOffset.byteWidth` 默认为 `nil`，旧初始化调用保持源码兼容。
  大小来自字段的值布局，不使用分配步长或相邻偏移；结构展开复用顶层字段已有的外来布局校验。
  枚举分支及其后代不声明无条件存储大小，间接分支仍为叶子，未知泛型布局保持降级。
  依赖解析沿用字段的定义镜像及泛型实参，不从显示名称猜测。
- **落地模块**：`SwiftLayout/NestedFieldOffsetTree.swift` 与内部 `fieldLayout` 入口；
  `SwiftLayoutTests/NestedFieldExtentTests.swift` 使用现场编译的小型 dylib，覆盖填充、泛型包装、
  枚举、C bitfield、紧凑 C 结构、默认未知大小、未绑定泛型和显式依赖镜像。
- **验证**：`queued-build swift test --scratch-path /tmp/codex/SwiftPM/MachOSwiftSection-NestedCoordinateFields --filter NestedFieldExtentTests`
  的 8 项回归于 2026-09-23 全部通过，原始退出码 0，运行 1.853 秒。
  2026-09-24 在 `next` 上清理 agent 专属 scratch 后重新构建，并运行嵌套字段与 raw-layout
  相关套件：15 项中 14 项通过，1 项需要 Swift 6.4 的字段偏移测试按条件跳过；本批 8 项全过，
  原始退出码 0，运行 2.071 秒。日志 `layout-next-tests.log` 位于
  `/tmp/codex/Artifacts/nested-coordinate-fields/`。未运行本库完整套件。
- **关联文档**：唯一的[跨仓库提案与验证记录](https://github.com/MxIris-Reverse-Engineering/swift-decompiler/blob/fix/microcode-operand-pairs/docs/evolutions/draft-nested-coordinate-field-extents.md)
  由 swift-decompiler 维护。本库补丁随本批进入 `next`；消费者仍在工作分支，
  跨仓库提案因此保持 In Progress。
- **对应版本**：0.20.0；最初在 `feature/nested-coordinate-fields` 基于消费者旧锁定的
  `61f06284` 验证。2026-09-24 按用户纠正合入 `next`，保留 `SymbolicDemangler`、
  C 导入类型别名识别及 raw-layout 存储规则；消费者改为跟踪 `next`。

---

## 2026-09-24 系统镜像里的 private 类型：从 `_symbolic` 符号还原私有鉴别符

- **时间段**：2026-09-24（单日）。
- **动机**：RuntimeViewer 要把一个类的 ObjC 那一面和 Swift 那一面按名字对上（`_TtC6AppKitP33_05EA…24FontPanelBIUSPopUpButton` ↔ Swift 类型），发现系统镜像里 private 类型在 Swift 侧的名字没有私有鉴别符。`SymbolicDemangler` 只从两处找它：anonymous context 自带的 mangled name，编译器只在 `-enable-anonymous-context-mangled-names`（调试器用，默认关）下才写；anonymous descriptor 上的符号，dyld shared cache 里查不到。两处都落空就跳过这一层，private 类型 demangle 成和 internal 一样的名字。macOS 26.7 的 AppKit 注册到 ObjC 运行时的 183 个 Swift 类里，103 个两侧名字对不上。鉴别符其实还在二进制里：编译器为每条带 symbolic reference 的 mangled name 生成 `_symbolic <带占位的名字> <被引用者的完整 context mangling>…` 符号（`IRGenMangler::mangleSymbolNameForSymbolicMangling`），shared cache 保留着它们（用户在 Hopper 里看到 `_symbolic _____ 6AppKit24FontPanelBIUSPopUpButton33_05EA0EB8E781FFE22747790FC22932B1LLC`）。
- **关键决策**：**① 走引用，不按偏移查符号**：`_symbolic` 符号挂在 `__swift5_typeref` 里的那条 mangled name 上，不在任何描述符上；按匿名上下文偏移做 MachOKit 精确查找（`symbol(for:inSection:isGlobalOnly:)`，即关掉 `resolvesSymbolUsingIndexStore` 的那条路）实测拿不到。新增 `AnonymousContextPrivateDiscriminatorIndex`：解析 `_symbolic` 符号标的 mangled name，沿直接 context 引用（`0x01`）找到被引用的描述符，父级是 anonymous context 就记下被引用者 `privateDeclName` 里的鉴别符，并要求其中的名字与描述符名字一致。**② 只作兜底**：`.anonymous` 分支先走原有的符号查找，查不到才查索引，两者都没有仍跳过。**③ 运行时名字同批改**：`RuntimeTypeNameDemangling` 把运行时的 `AnonymousContext("$<地址>")` 换成父节点，依据是「与 shared cache 里的离线命名一致」；离线命名现在带鉴别符，它改为按地址查同一张表、改写成 `privateDeclName`，查不到才换成父节点。按「修这一类」的规则同批落地。
- **行为变化**：`dump` 的默认 demangle 选项含 `.showPrivateDiscriminators`，系统镜像里的 private 类型开始打出 `(Name in _…)`，与带符号的镜像一致；`interface` 不打鉴别符。布局注释同样用 `.default` 打印，运行时来源的 private 类型名（特化后的泛型实参）也开始带鉴别符——带符号镜像里按描述符解出的 private 名在这些注释里本来就带，这次是让两种来源一致；用户确认保持一致，`SpecializedRuntimeTypeNameTests` 里那条注释断言改为只钉「模块在、带鉴别符」的形状。同名的 private 类型不再撞名：AppKit 里两个不同文件的 `TextFieldContentBounds` 以前解成同一个名字，interface 按名字合并时丢了其中一个及其两条协议遵循，现在两个都在。以 `mangleAsString(node)` 为键的消费方（RuntimeViewer 的 `RuntimeObject.name`、ABI snapshot 的类型键）对 private 类型的键会变化。
- **落地模块**：`SwiftInspection`（新增 `AnonymousContextPrivateDiscriminatorIndex.swift`；`SymbolicDemangler` 的 `SymbolLookupContext`、`.anonymous` 分支、`removeCache(for:)`）、`SwiftDeclarationRendering`（`RuntimeTypeNameDemangling`）；测试新增 `Tests/SwiftInspectionTests/AnonymousContextPrivateDiscriminatorTests.swift`（4 条）、`Tests/SwiftDeclarationRenderingTests/RuntimeTypeNamePrivateDiscriminatorTests.swift`（1 条），改 `Tests/SwiftSpecializationTests/SpecializedRuntimeTypeNameTests.swift`（1 条期望）。
- **验证**：5 条新测试修复前全红、修复后全绿（远程依赖模式，macOS 26.7 系统 cache）；其中覆盖测试逐个比较 AppKit 注册到 ObjC 运行时的 183 个 Swift 类——经类对象的 Swift metadata 找到描述符、从描述符解出的名字与 ObjC 运行时名解出的名字——修复前 103 个不一致、修复后 0 个。全量 `swift test --skip IntegrationTests`：2073 tests / 389 suites，失败 5 条：`SharedCacheTests` 的 3 条墙钟断言与 `GenericSpecializationTests.argumentCandidatePathSpecializesNonGenericCandidate`（均为既有不稳定测试，见前两节），以及上面那条注释断言（期望已按用户决定改写，重跑通过）。本地差分（修复前后两份 debug CLI，同一 cache）：AppKit `dump` 21464 行里 826 行变化，把 `(Name in _…)` 还原成 `Name` 后与基线逐字相同（唯一例外是基线里本就带鉴别符的一行 `@objc` 协议引用）；AppKit `interface` 只多出上面那个 `TextFieldContentBounds` 的 5 行，其余逐字相同；耗时 `dump` 9.45 → 9.70 秒、`interface` 25.0 → 24.4 秒，在波动范围内。没有跑 A/B 脚本：这是有意的输出变化，不是等价重构。
- **关联文档**：[SpecializedInterfaceBoundRenderingRestoration.md](SpecializedInterfaceBoundRenderingRestoration.md)「私有鉴别符（2026-09-24）」。
- **对应版本**：0.20.0。

## 2026-09-24 `_symbolic` 符号索引：收集进符号库、通用解码、私有鉴别符改为消费者

- **时间段**：2026-09-24（单日），紧接上一节。
- **动机**：上一节的私有鉴别符修复为了给匿名上下文找鉴别符，自己扫一遍符号表、就地解析 `_symbolic` 符号。用户：「解 `_symbolic` 的逻辑应该要和 AnonymousContextPrivateDiscriminatorIndex 分开来吧，这个别的地方可能也用的到」「反正都要扫一遍，弄得通用一点」。提案 [0050-symbolic-mangling-symbol-index](../Evolutions/0050-symbolic-mangling-symbol-index.md)。
- **关键决策**：**① 三层**：`SymbolIndexStore` 在已有的 symtab 扫描里把 `_symbolic ` / `_default assoc type ` 符号收进一张独立的表（不进 `symbols(for:in:)` 等任何索引，结果不变）；SwiftInspection 新增 `SymbolicManglingIndex`，读每个符号标的 mangled name、与被引用者按顺序配对、按被引用位置排序；`AnonymousContextPrivateDiscriminatorIndex` 改为它的消费者。**② 被引用者只能一起 demangle**：实现时发现同一个符号里靠后的被引用者会借用前面的 substitution（AppKit：`7SwiftUI19_ConditionalContentV AA08ModifiedD0V`），单独 demangle 会失败或得到别的东西；改为接在同一个 `$s` 后面一起 demangle。私有鉴别符原来单独 demangle、靠「每个引用都试一遍」碰巧没出事，重构加上「每个描述符只读一次」后覆盖测试立刻多出 2 个不一致（嵌套的 private 类），据此定位。**③ 撤掉「把占位换成被引用者的完整 mangled name」**：两边的 substitution 编号会同时错位，文字拼接不成立（AppKit 实测不能 demangle）。**④ 局部类型登记不修**：对照测试里 `SymbolicDemangler` 与编译器写法只在函数体里的局部类型上不一致（丢了函数那一层），登记为已知问题。
- **落地模块**：`MachOSymbols`（新增 `SymbolicManglingSymbols.swift`；`SymbolIndexStore` 的 `Storage`、两条采集腿、`symbolicManglingSymbols(in:)`）、`SwiftInspection`（新增 `SymbolicManglingIndex.swift`；重写 `AnonymousContextPrivateDiscriminatorIndex` 的构建）、`SwiftIndexing`（`deinit` 的符号库一支加驱逐）；测试新增 `SymbolicManglingSymbolCollectionTests`（6 条）、`SymbolicManglingIndexTests`（6 条），`PerImageCacheEvictionTests` 加 1 条。
- **验证**：新增测试全绿，局部类型那处差异以 `withKnownIssue` 记录；上一节的 5 条私有鉴别符测试不改、保持绿（其中覆盖测试正是抓到 ② 的那条）。实测（macOS 26.7 cache）：AppKit 3028 个符号、4826 个引用，`MachOFile` 上表 307 KB、索引 135 KB；SwiftUICore 7531 / 8827，657 KB / 247 KB；SwiftUI 12348 个符号、表 1.28 MB；配不上的符号 0 个；对照测试 AppKit 880 个类型与协议描述符里 878 个一致。与上一节那一版的 debug CLI 对比：AppKit `dump` / `interface` 逐字节相同；耗时在高负载下交替各跑 3 次，区间重叠，测不出差别。全量 `swift test --skip IntegrationTests`：2086 个测试，5 个失败全是既有不稳定项（`SharedCacheTests` 墙钟断言 3 条、`argumentCandidatePathSpecializesNonGenericCandidate`、满载时的 arm64e 探针，后者单独重跑通过）。
- **关联文档**：[SymbolicManglingSymbols.md](SymbolicManglingSymbols.md)（实现说明）、[Modules/MachOSymbols.md](Modules/MachOSymbols.md)「子系统 5」、术语表「symbolic-mangling symbol」。
- **对应版本**：0.20.0，与上一节同批。

## 58. Capstone v6 解码与反编译器依赖对齐

- **时间段**：2026-09-25。
- **动机**：swift-decompiler 已使用 Capstone v6，用户要求跟随本库 `next`，并明确批准一并迁移上游解码器；此前 `a37d0f5b` 为等待验证而固定的 v5 使两个 package 无法共同解析。
- **关键决策**：使用 `from: "6.0.0"` 和 `AARCH64` trait；指令编号与显示别名联合判断 `mov` / `cmp`，折入立即数移位，区分前索引写回、后索引更新与访问偏移。普通 `orr` 保持未建模并报告被写寄存器，避免沿用旧解码器把它当复制的错误；立即数漏移位也是旧实现已有的缺口。保留成对写回访存的保守降级，不扩展求值器或公开指令模型。
- **落地模块**：`SwiftThunkAnalysis` 的 `CapstoneThunkDecoder`，以及依赖声明；`CapstoneThunkDecoderTests` 增加真实编码回归。
- **验证**：复制别名、比较 / 移位、后索引偏移、普通 `orr` 的回归分别先取得原始退出码 1；修正后解码器、分析器、求值器、独立文件、合并 accessor 与真实 iOS 26.3.1 cache 共 **55 项 / 6 suites** 通过，嵌套字段另 **8 项**通过，原始退出码 **0**。解码器新增 4 个测试方法及 15 种机器码输入（包含对既有测试的扩展）。日志 `upstream-regression.log` 位于 `/tmp/codex/Artifacts/swift-decompiler-next/`，使用独立 SwiftPM scratch 与构建队列。未运行本库完整套件；消费者验证在同一跨仓库提案记录。
- **关联文档**：[SwiftThunkAnalysis 模块契约](Modules/SwiftThunkAnalysis/CapstoneThunkDecoder.md#capstone-v6-的解码边界)；沿用由 swift-decompiler 维护的[跨仓库提案历史](https://github.com/MxIris-Reverse-Engineering/swift-decompiler/blob/2e038982a8d19600d6cd082bcf42603f4f52115b/docs/evolutions/draft-nested-coordinate-field-extents.md)，不新增第二份方案。链接指向已交付工作分支，当前消费者集成与验收继续更新同一提案。
- **对应版本**：0.20.0。

## 59. conformance 子句里的私有协议名改走 interface 自己的类型打印器

- **时间段**：2026-09-25（单日）。
- **动机**：RuntimeViewer 里遵循私有协议的 conformance 既不高亮也不能跳转，SwiftUI 的 interface 里有 58 条；同一个协议出现在成员签名里却是正常的。
- **关键决策**：`printExtensionHeader` 打协议名不再用 swift-demangling 的通用 `printSemantic`（拆分 SwiftDeclarationRendering 时从 SwiftDump 的 `dumpProtocolName` 原样带过来的），改用本模块的 `printThrowingType`，与同一行的 global-actor attribute 一致；「节点为 nil 就保留子句、名字为空，抛错就丢掉整个子句」的旧语义不变。swift-demangling 这边的同根问题（`printEntity` 不给包裹在 `privateDeclName` 里的名字传实体种类，可缓存的 `printName` 把名字写进 scope 为空的子 target）单独在 swift-demangling `35d550a` 修，随 0.7.1 发布，覆盖 `dump` 与 evolution 渲染器的 extension 头。
- **落地模块**：`SwiftPrinting`（`SwiftDeclarationPrinter.printConformanceProtocolName`）；测试 `ConformanceProtocolNameSemanticsTests`。
- **验证**：新测试修复前红（名字是 `.standard`、没有 span identity）、修复后绿；SwiftUI / SwiftUICore / Foundation 的 `interface` 与 `dump` 纯文本逐字节不变，着色后 58 条 conformance 全部带类型颜色。横向排查到的 diff 渲染器里私有声明自身的名字裁决不修，见 [ReviewAdjudications A47](ReviewAdjudications.md)。
- **关联文档**：[任务报告](TaskReports/2026-09-25-conformance-protocol-name-semantics.md)。
- **对应版本**：0.20.0（swift-demangling 下限同批抬到 0.7.1）。

## 60. 0.20.0 发版收尾：发版审查的发现逐条修复

- **时间段**：2026-09-26（单日）。
- **动机**：发版前对 `next`（`ad56462a`）做了一次发版审查：在只用远端依赖的干净副本上做 Xcode 26.6 的 arm64 / x86_64 release 构建和 Xcode 27 的 release 构建，跑全量测试，拿 Capstone v6 升级前后两份 release CLI 对宿主 macOS 27.0 的 AppKit / SwiftUICore / SwiftUI 和 iOS 26.3.1 的 SwiftUI 做 `dump` / `interface` 逐字节对比（8 对全部一致），再按 Homebrew 配方的测试编一个只有 struct 的 dylib 去 dump。用户随后指示「把 swift-demangling 发一个新版本，然后这几个问题修了，写 changelog 发 0.20.0」。
- **关键决策**：**① 负的符号值不再拿去读**：`_symbolic` 符号和 `Wvd` 字段偏移符号的值是二进制给的，独立文件里 `n_value ≥ 2^63` 或 cache 镜像里低于 shared region 起点时，MachOKit 给出的是负 offset，而 `MachOFile` 的 reader 先把 offset 转成 `UInt64`，直接 trap，`try?` 接不住。`SymbolicManglingIndex` 与 `ObjCImplementationClassIndex` 两处在读之前拒绝负 offset。这与 PR #103 review M3「被分析的二进制不能决定宿主进程生死」是同一类问题。dump 成员地址注释里同类的 `address(forOffset:)`（MachOKitExtensions）在 0.19.0 以前就有，根在另一个包，登记为 [A50](ReviewAdjudications.md)。**② CI 过滤器**：提案 0022 把 `MetadataReaderDemanglingTests` 改名后漏改 workflow，这个名字什么都匹配不到也不报错，4 个测试一直没在 CI 里跑；新测试 `ContinuousIntegrationTestFilterTests` 要求过滤器里的每个名字都是测试源码里声明过的类型，它自己和负 offset 的回归测试也加进了过滤器。**③ 全量测试里三条长期红都是测试过期，不是产品回归**：noncopyable 多 payload 枚举的 trip-wire（进程内后端已能算出布局，翻成正向断言）；宿主 macOS 27.0 的 AppKit 里 `-[NSGlassEffectView initWithCoder:]` 的 thunk 调的是一个没有符号的初始化函数体（IDA 在同 UUID 的 27.0 归档上核对，`bl sub_185DF6284`），这条期望只在 macOS 26 上保留；宿主 SwiftUICore 那两个 `Mutex` 字段从 26.7 起直接写出类型、不再经 accessor-function reference，测试改读 26.6 归档 cache 并改名 `ArchivedMacOSCacheSwiftUICoreMergedAccessorTests`。**④** `ObjCInterfaceSession` 补 `import ObjCMetadataSource`，manifest 显式声明这个产品（Swift 6.4 对「conformance 所在模块没有 import」的警告）。**⑤** swift-demangling 发 0.7.1（只多 `35d550a`），本库下限抬到 0.7.1。**⑥** 14 份已合入却没取号的提案按合入顺序取号 0037–0050，其中 7 份从 In Progress 改为 Implemented。**⑦** ABI snapshot 格式版本不升，命名变化对旧 baseline 的影响写进 changelog，裁决见 [A49](ReviewAdjudications.md)。**⑧** 发版验证时从系统崩溃报告里发现：对只有 struct 的 dylib（没有 `__DATA` 段）做 `dump`，大约每五次崩一次，0.19.0 正式版同样如此，而这正是 Homebrew 配方自带测试的场景。最初的 Homebrew 检查把它漏了，因为检查脚本读到的是命令替换的退出码。根因在 MachOKit：`seg_info_offset` 为 0 的段（没有 fixup）也被当成有 starts 去读，读出的 `page_count` 是 0x4000，越界读 32 KB。2026-08-26 起一直只在测试里加 class 绕开。用户选择先修 MachOKit 再发版：fork 里 `0ef5c24` 让这种段返回空条目、保持「每段一条」的位置语义，附合成数据的回归测试，发布为 0.52.103；本库下限随之抬高，AGENTS.md 里那条「现场编译的 fixture 必须带 class」规则删除，历史写进 [FixtureTestingAndContinuousIntegration.md](FixtureTestingAndContinuousIntegration.md)。**⑨** 全量测试里 `ProtocolRecordTests` 偶发失败，查到 MachOKitExtensions 判断镜像是否在 cache 里时只看下界，登记为 [A51](ReviewAdjudications.md)，与 A50 一起留给 MachOKitExtensions 的下一版（2026-09-27 已单独修掉，见第 61 节）。
- **落地模块**：`SwiftInspection`（`SymbolicManglingIndex`、`ObjCImplementationClassIndex`）、`swift-section`（`ObjCInterfaceSession`）、`Package.swift`、`.github/workflows/macOS.yml`、`AGENTS.md`；MachOKit fork（`MachOFile` / `MachOImage` 的 `startsInSegments(of:)`，新测试 `DyldChainedStartsInSegmentsTests`）；测试新增 `MalformedSymbolValueTests`（现场链接带畸形符号的 dylib）与 `ContinuousIntegrationTestFilterTests`，改 `MultiPayloadEnumDescriptorCacheTests`、`AppKitObjCMemberTests`、`ArchivedMacOSCacheSwiftUICoreMergedAccessorTests`。
- **验证**：两条负 offset 回归测试修复前都以 `Negative value is not representable` 杀掉测试进程，修复后通过；CI 过滤器测试修复前报出 `MetadataReaderDemanglingTests`，修复后通过；MachOKit 的新测试修复前两种 reader 都读出 `[16384, 1, 16384]` 个 page（应为 `[0, 1, 0]`），修复后通过。最终的发版分支（远端依赖 MachOKit 0.52.103、swift-demangling 0.7.1、MachOObjCSection 0.8.106、swift-capstone 6.0.0）：Xcode 26.6 全量 `swift test --skip IntegrationTests` 2094 个测试，原始退出码 1，只剩已知的 3 条（`SharedCacheTests` 两条墙钟断言，单独重跑通过；局部类型那条 known issue）；之前两轮全量里各出现过一次 A51（`ProtocolRecordTests` 读错值、以及同一处 SIGBUS 崩溃）。Xcode 26.6 的 arm64 / x86_64 release 构建与 Xcode 27 的 release 构建都是 0 warning；Homebrew 配方的测试场景 60 次 0 崩（修复前约 13%–25%）。
- **关联文档**：[Changelogs/0.20.0.md](../../Changelogs/0.20.0.md)；[ReviewAdjudications A48–A51](ReviewAdjudications.md)；[发版审查记录](../../Roadmaps/2026-09-26-release-0.20.0-review-findings.md)；[FixtureTestingAndContinuousIntegration.md](FixtureTestingAndContinuousIntegration.md)；[AccessorThunkResolutionExplained.md](AccessorThunkResolutionExplained.md)（改名后的测试）。
- **对应版本**：0.20.0。

## 61. 进程内镜像是否在 dyld cache 里，改看 header 标志（A51）

- **时间段**：2026-09-27（单日）。
- **动机**：0.20.0 发版验证时，全量测试里 `ProtocolRecordTests` 偶发读错值、一次 SIGBUS，根因是 MachOKitExtensions 的 `MachOImage.cache` 只看镜像地址是否不低于 `sharedRegionStart`，登记为 [A51](ReviewAdjudications.md)，原定随 MachOKitExtensions 的下一版与 A50 一起修。用户追问 A51 的性质，复查发现原记录把影响说重了；用户随后指示「第二个问题修一下」。
- **关键决策**：**① 按 header 标志判断**：cache builder 给 cache 里每个镜像的 header 都置了 `MH_DYLIB_IN_CACHE`。MachOKit 自己（`MachORepresentable` 的平台判断）、MachOObjCSection 的 `objcImageIndex`、本库的 `ObjCAncestorResolver` 都是这样判断的；加载地址不是证据，一个不在 cache 里的镜像在进程映射了足够多内存之后会被放到 shared region 之后（全量测试里 fixture 在 `0x70627cc000`）。修复在 MachOKitExtensions（`bc19b91`，0.1.2），cache 镜像的判定结果不变。横向排查了 MachOKit、MachOObjCSection、RuntimeViewer 和本库，只按地址判断的写法只有这一处。**② 影响更正**：原记录说它能让进程内读取的宿主崩溃，这是错的。库里（含 MachOObjCSection）这个判定只经 `address(forOffset:)` 算显示用的地址（Swift 成员地址注释、dump 的 `sub_…` 与 witness 地址、ObjC IMP 地址），读错值和 SIGBUS 都发生在测试辅助代码 `BaselineFixturePicker` 里。A51 条目与发版审查记录已更正。**③ 回归测试放在本库**：MachOKitExtensions 没有测试 target，拆包时留下的做法是由本库的测试钉住它的行为（`LegacyDyldInfoBindTests`、`DyldCacheImageSearchTests`），新套件 `MachOImageCacheMembershipTests` 沿用这个做法并加入 CI 过滤器，AGENTS.md 的清单随之更新。**④ 不依赖加载地址碰巧落在哪**：测试用 `mmap` 把测试 bundle 自己的 header 和 load commands 复制到 shared region 之后，这个前提用 `#require` 检查；另有一条 cache 镜像的对照用例，防止改成「一律不在 cache 里」。**⑤ A50 不在这一批**：用户决定 0.1.2 只带 A51，A50（负 offset 让 `address(forOffset:)` trap）顺延到再下一个版本，复审条件已追记。不为此出本库的 0.20.1：SPM 使用者更新依赖就会拿到 0.1.2，Homebrew 的 CLI 不做进程内读取，不受影响。**⑥ 顺带修掉 Xcode 27 下的一条测试**：验证用的全量里 `ProjectedOpaqueMemberWitnessTests` 4 条全红，原因与 A51 无关——它现场编译 fixture 时输出 module interface 却没指定语言模式，Swift 6.3 对此只给 warning，Swift 6.4 改成了 error。用户选择单独提交修掉：两处 `swiftc` 调用补 `-swift-version 5`（与不指定时的默认模式相同）。能编之后又暴露出第二处差异：Swift 6.4 生成的 interface 用 module selector（`ProbeProjectionClient::Client`，SE-0491）写带模块名的类型，6.3 与本库的打印器都写点号，于是「与编译器写法一致」那条断言对不上。这条测试要钉的是 opaque 属性的写法和 `.Element` 前的括号，所以读编译器写法时把 `::` 归一成 `.`。本库的 interface 要不要跟进 `::` 是另一个问题（旧编译器解析不了这种写法），这一批不动。两处坑都记进 [FixtureTestingAndContinuousIntegration.md](FixtureTestingAndContinuousIntegration.md)。
- **落地模块**：MachOKitExtensions（`MachORepresentableWithCache.swift` 的 `MachOImage.cache`）；本库 `Package.swift`（下限抬到 0.1.2）、`.github/workflows/macOS.yml`、`AGENTS.md`；测试新增 `Tests/MachOCachesTests/MachOImageCacheMembershipTests.swift`，改 `Tests/SwiftInterfaceTests/ProjectedOpaqueMemberWitnessTests.swift`。
- **验证**：新套件在 MachOKitExtensions 0.1.1 上原始退出码 1：两条重定位用例失败，复制到 `0x7000000000` 的镜像被判成 cache 镜像，`address(forOffset: 0x4000)` 报成 `0x6FEE6F8000`（原镜像报 `0x4000`）；cache 镜像的对照用例通过。用 `swift package edit` 换成修复后的 MachOKitExtensions，三条全部通过（原始退出码 0）。同一配置下的全量 `swift test --skip IntegrationTests`（默认工具链 Xcode 27 / Swift 6.4）：2097 个测试，原始退出码 1，`ProtocolRecordTests` 通过；唯一的失败是 `ProjectedOpaqueMemberWitnessTests` 的 4 条，与本批无关：它现场编译 fixture 时带 `-emit-module-interface-path` 却没指定语言模式，Swift 6.3.3（Xcode 26.6）对此只给 warning，Swift 6.4 改成了 error，用一个空文件在两个工具链上复现过。0.1.2 发布、下限抬高之后，用远端依赖重跑：`MachOImageCacheMembershipTests` 3 条与 `ContinuousIntegrationTestFilterTests` 通过；`ProjectedOpaqueMemberWitnessTests` 补上语言模式后能编，4 条里仍有 1 条因 module selector 写法失败，归一后 4 条全过（均为 Xcode 27）。这个套件没有在 Xcode 26.6 上重跑：`-swift-version 5` 在 26.6 上用同一份 fixture 源码编过、零诊断，归一对 6.3 的输出不起作用。
- **关联文档**：[ReviewAdjudications A50、A51](ReviewAdjudications.md)；[发版审查记录](../../Roadmaps/2026-09-26-release-0.20.0-review-findings.md)；[FixtureTestingAndContinuousIntegration.md](FixtureTestingAndContinuousIntegration.md)（现场编译 fixture 的语言模式）。
- **对应版本**：0.21.0（MachOKitExtensions 下限 0.1.2）。

## 62. `swift-section` 的 agent 插件

- **时间段**：2026-09-27（单日）。直落 `main` 时编为第 61 节；并入 `next` 时，`next` 上已有先推上去的第 61 节，按节号规则让位为 62。
- **动机**：教 coding agent 用 `swift-section` 的 skill 只存在于维护者本机的全局配置里——别人装不到，CLI 改了参数也不会有人同步它。
- **关键决策**：做成 Claude Code 与 Codex 都能从 GitHub 直接安装的插件，两边的 marketplace 各放在各自的固定位置、指向同一个插件目录，skill 只有一份。目录叫 `AgentPlugins/` 而不是 `plugins/`，因为后者在不区分大小写的磁盘上就是 SwiftPM 的 `Plugins/`。插件版本号跟 CLI 版本走，两个工具只在版本号变化时才更新已安装的插件，所以由 `version-check.yml` 在合入 `main` 的 PR 上核对，而不只靠 `AGENTS.md` 里的提醒。skill 搬家时去掉了本机专属的交叉引用，把 `objc` 子命令的用法与坑一并收进 `references/objc.md`，补上 0.20.0 的 `--dependency-search-path` 与 `--infer-objc-overrides`。直接 PR 进 `main`，不等下个版本：只加插件与文档，不动库代码。
- **落地模块**：`AgentPlugins/swift-section/`、`.claude-plugin/marketplace.json`、`.agents/plugins/marketplace.json`、`.github/workflows/version-check.yml`、`Sources/swift-section/Version.swift`（仅注释）、`AGENTS.md`、`README.md`。
- **验证**：Claude Code 的 `claude plugin validate`（marketplace 用 `--strict`）、Codex 的 `validate_plugin.py` 与 `quick_validate.py` 均通过；临时 `CODEX_HOME` 里实际装上了插件；skill 中出现的每个 `--flag` 都在 0.20.0 的 `--help` 里；CI 新增的版本核对在版本一致时通过、不一致时对两个文件各报一条错误。
- **关联文档**：[0051-agent-plugin](../Evolutions/0051-agent-plugin.md)；README「Agent Plugin」。
- **对应版本**：0.20.0（插件版本 0.20.0）。

## 63. 改过 ObjC 运行时名的 Swift 类：打印 `@objc(Name)`，按描述符指针配对类对象

- **时间段**：2026-09-27 至 2026-09-28。节号在 0.21.0 发版时按合入 `next` 的顺序补取。
- **动机**：RuntimeViewer 会话代用户转来的需求：生成的接口要给用 `@objc(Name)` 改过 ObjC 运行时名的 Swift 类（macOS 27 AppKit 的 `NSColorModel`、`NSScrollPocket`）打印 `@objc(ClassName)`，配对与角标由 RuntimeViewer 自己做。这是路线图 P2-14 的复活——2026-04-15 以「缺真实用例、需要按地址配对」搁置。调研时发现同一个缺口还连着两处可见缺陷：成员恢复与静态布局引擎都靠 demangle 运行时名找 Swift 类的类对象，改名类一律配不上——`NSScrollPocket.layout()` 丢了 `@objc override`，strip 后的形态里 `description` 被 `final` 还原误标成 `final`，仓库自己的 SymbolTestsCore 快照里 `ObjCBridge` 的 `init()` 也少了 `override`。
- **关键决策**：① **按类元数据配对**：classlist 里 Swift 类的类对象就是它的元数据，flag 字与描述符指针直接读；描述符指针按字段位置解 rebase（不能走 `descriptor(in:)`，那条路在 cache 镜像上拿到未解码的原值）；父类在另一个 resilience domain、不进 classlist 的类读 `ResilientClassMetadataPattern`。② **写法**：`UsesSwiftRefcounting` 清零印 `@objc(Name)`，置位印 `@_objcRuntimeName(Name)`（原生对象模型上 `@objc` 不合法），`@objc` actor 例外。③ **在查询时补，不在建表时补**：`ObjCClassMethodIndex` 的限定名查找在查询时并上新索引的结果（合并而不是查不到才回退——两个同名 private 类里有一个改过名时仍要判为歧义），布局引擎的 `instanceStart` 查找在查不到时按描述符问新索引；祖先链经过的镜像不会因此建它，`_TtC…` 类的既有路径一行不动。④ **不动 SymbolTestsCore**：另起现场编译的三镜像 fixture（library evolution 的 Swift kit、实现文件里藏 ivar 的 ObjC 父类、客户端的全量与 `strip -x` 两个变体）。⑤ 用户指示「写完直接开工，不用问我」，按轻量档提案落盘后即开工，没有发问；范围扩到两处配对缺陷记进提案决策日志。
- **落地模块**：SwiftInspection（新增 `SwiftClassObjectIndex`、`CustomObjCClassName`；`ObjCClassMethodIndex.runtimeNames` 回退；`ObjCClassHierarchies.removeCache` 一并驱逐）、SwiftDeclaration（`TypeDefinition.customObjCClassName` / `attributeArgument(for:)`、`SwiftAttribute.objcRuntimeName`）、SwiftAttributeInference（`inferObjCType` 从空函数变为实现）、SwiftDeclarationRendering（`@_objcRuntimeName` 关键字）、SwiftPrinting 与 SwiftInterface（完整打印与 diff / evolution 头部）、SwiftDump（`ClassDumper`）、SwiftLayout（`classFieldStartOffset`）；MachOTestingSupport 的 `RenamedObjCClassFixture` 与四组新测试；SymbolTestsCore 的 interface 与 `objCClassWrappers` dump 两份快照；agent 插件 skill 的读输出说明；README 特性清单。
- **验证**：详见实现说明「验证」一节。新测试在修复前的 `next` 上逐条失败（未改名的反例除外），修复后全部通过；全量 `swift test --skip IntegrationTests`（默认工具链 Xcode 27）2116 个测试、原始退出码 0，唯一一条 known issue 是 `SymbolicManglingIndexTests` 既有的 `withKnownIssue`。macOS 27（26A428）系统 cache 的 AppKit interface 前后对比：新增 74 行 `@objc(…)`，其余差异全是这些类恢复出的 `@objc` / `override`。渲染 A/B（96 对）：48 对逐字节一致，48 对的差异逐行归类后只有属性行、成员的 `@objc` / `override` / 显式 selector、dump 的祖先链与成员注释四种，意外改动为 0。
- **关联文档**：[0052-objc-custom-class-name](../Evolutions/0052-objc-custom-class-name.md)、[CustomObjCClassNames.md](CustomObjCClassNames.md)、[ObjCMemberRecovery.md](ObjCMemberRecovery.md)、[StaticLayoutEngine.md](StaticLayoutEngine.md)、路线图 P2-14。
- **对应版本**：0.21.0。

## 64. 按镜像缓存整治：`SharedCache` 去继承、键去装箱、驱逐收口到注册表

- **时间段**：2026-09-28（单日）。节号在 0.21.0 发版时按合入 `next` 的顺序补取。
- **动机**：用户要求「看看 SharedCache 怎么优化，包括 API 设计和性能」。读码结论：promise 去重与锁外构建的并发核心是对的，问题在四处——每个实例各自监听内存压力并 `removeAll()`，绕过「最后一个 indexer 才驱逐」的认领规则，且清掉的存储被活引用钉住、回收不到；基类 `buildStorage(for: some MachORepresentableWithCache)` 擦掉读者类型，六个子类各自 `as? MachOFile / as? MachOImage` 再分派，漏写 override 不报错；每次查找把 identifier 装箱成 `AnyHashable` 并哈希整条路径，而查找发生在按符号、按 mangled name 的循环里；同线程同键重入静默死锁，注释还以为它会 trap。
- **关键决策**：① 继承换组合：`SharedCache` 改 `final`，构建闭包在调用点给；11 个子类保留 `.shared` 与查询 API，各持一个私有 cache 转发；读者分派收成 `SwiftInspection` 的一个助手（`swiftSectionReader` / `objcImplementationClassReader`，existential 交给 `some P` 参数隐式打开），没有变成零——查询 API 以弱协议为参数是消费者的现实。② 键改 `SharedCacheKey`：`.uuidFile` 只哈希 UUID、`.image` 只哈希基址，等值仍比完整值；不动 sibling 里的 `associatedtype Identifier`。③ 驱逐收口：indexer 私有的 `PerImageCacheEvictionRegistry` 下沉为 `MachOCaches.SharedCacheRegistry`，每个 cache 创建时声明 `SharedCacheEvictionGroup`；用户指出底层模块不该把上面每个模块的缓存点名，于是 group 改成只有名字的开放结构体，各模块在自己的扩展里声明常量，引用了别的 group 存储的 cache 用 `follows:` 声明跟谁走，注册表反向建表接替 `Claims.normalized` 与三个 `removeCache` 助手各自拼出的关系，加 cache 不用再动 `MachOCaches`；认领在注册表锁内对登记过的 group 采样；原本从不按镜像驱逐的五个 cache（多载荷枚举描述符、依赖闭包投影、thunk 解析的两个）得到 group。④ 内存压力监听整个删除（用户裁决：库不替宿主做生命周期决定），宿主改调 `evictImagesWithoutLiveOwners()`。⑤ 重入：promise 记构建线程，同线程重入 `precondition` 崩溃并报键；跨线程 hop（`withLargeStack`）抓不到，注释写明。⑥ 两个进程作用域 memo 改 `static let`，不再经按镜像的字典。⑦ 否决引入 hyperoslo/Cache（无 get-or-build、内存层是自行丢对象的 `NSCache`、每次访问一次串行队列跳转、带锁入口必须带磁盘配置）；暂不改名；句柄 API 按测量不立项（见验证）。
- **落地模块**：MachOCaches（`SharedCache` 重写，新增 `SharedCacheKey` / `SharedCacheRegistry` / `SharedCacheEvictionGroup`，promise 记线程）、Utilities（删 `MemoryPressureMonitor`）、MachOSymbols（`SymbolIndexStore`、`InternedNodeReferenceCache`）、SwiftInspection（六个索引、`SymbolicDemanglerCache`、`ObjCAncestorResolverStore`，`ObjCClassHierarchyProviderStore` 经 `@_spi(Internals)` 扩展手工遵循 `SharedCacheEvicting`，新增 `Extensions/MachORepresentableWithCache+ReaderKinds.swift`）、SwiftDeclarationRendering（`MultiPayloadEnumDescriptorCache`、`PropertyWrapperTypeCatalogStore`、`DependentMemberProjection`）、SwiftThunkAnalysis（两个裸实例）、SwiftIndexing（`prepare()` 一句登记、`deinit` 一句注销、私有注册表删除）、CI filter 加四个缓存套件。
- **验证**：全量 `swift test --skip IntegrationTests` 2135 个测试 / 402 套件，5 个 issue 无一是本批引入：`MultiPayloadEnumDescriptorCacheTests` 两条在同一 fixture、同一工具链（Xcode 26.6）的基线 worktree（`next` @ b521c339）上同样红、同样两条断言；`argumentCandidatePathSpecializesNonGenericCandidate` 既有 flaky；1 个 known issue；`concurrentCallsForDifferentKeysRunInParallel` 在全量负载下 8 个 dispatch worker 30 s 内拿不齐，已改为 2 个构建的会合点，缓存套件单跑 43/43。渲染 A/B（基线 b521c339 vs 本分支，同一份 fixture 与 `Package.resolved`）：78 对逐字节一致——cache-15.5、sim-iOS-15.5 / 18.5 / 18.6 / 26.5、machoimage-current；脚本写死的 26.6 归档目录本机不存在（只有 26.6.2），该腿缺席，当前系统 cache 腿按脚本同样的命令手动补跑，12 对（六个框架各 dump / interface）全部一致，过程见任务报告。`sample` 剖析 release `dump` SwiftUI（当前系统 cache，40 s，143,621 个样本）：`resolve` 含构建 3.1%，去掉构建闭包后的查找开销 1.12%，`SharedCacheKey.init` 0.35%（其中 `MachOFile.identifier.getter` 0.27%，即关联对象读取）、`hash(into:)` 0.14%——句柄 API 不立项。
- **关联文档**：[0053-shared-cache-composition-and-eviction-registry](../Evolutions/0053-shared-cache-composition-and-eviction-registry.md)、[Modules/MachOCaches.md](Modules/MachOCaches.md)、[TaskReports/2026-09-28-shared-cache-composition-and-eviction-registry.md](TaskReports/2026-09-28-shared-cache-composition-and-eviction-registry.md)、术语表「eviction group / claim / live owner」。
- **对应版本**：0.21.0。

## 65. interface 按 vtable 槽位顺序打印类成员，补上只剩 method descriptor 符号的成员

- **时间段**：2026-09-28（单日）。节号在 0.21.0 发版时按合入 `next` 的顺序补取。
- **动机**：用户发现本库生成的 AppKit interface 里 `NSTableViewDiffableDataSource` / `NSCollectionViewDiffableDataSource` 只有 `init` 和 `deinit`，SDK 里却有十几个成员。原因：interface 的成员全部从实现符号建，而 library evolution 模块只导出 public class 方法的 `Tj` / `Tq`，镜像的 local 符号被剥掉后（系统 cache 里的 AppKit）这些实现没有名字，整个 AppKit 因此少了 53 个成员；SwiftUI、SwiftUICore、Foundation 保留了 local 符号，不受影响。dump 逐个 vtable 槽打印、用 `Tq` 命名，一直不缺。调研中顺带发现 `init(collectionView:itemProvider:)` 被打成 `init?`：失败性判定用整树搜索找 `returnType`，先碰到闭包参数的返回类型。
- **关键决策**：① 在索引期从 vtable 槽补成员（进模型，RuntimeViewer、diff、ABI snapshot 一起受益），不在打印层补。② 替身成员符号按实现符号的样子造：`Tq` 名去掉后缀、实现偏移、async 方法再跳到函数入口——下游按符号名推导的导出判定、ObjC 方法表 join、ABI 身份都不用分支。③ 真实符号优先，按成员实体节点去重。④ 用户指示「方法跟 dump 一样按 vtable 顺序打印，没有符号的跳过不打印」：默认 `byCategory` 模式下 class 的 vtable 成员按槽号排在最前（本类的槽就是声明顺序），其余照旧按类别；叫不出名字的槽不打占位符。⑤ ABI 墓碑、modify / read 协程、override 槽不补。⑥ ABI snapshot `formatVersion` 5 → 6。⑦ 规模一度按导出表估算，把协议 requirement 算了进去、又把「没导出」当成「没符号」，已改为渲染 A/B 的实测（决策日志留档）。⑧ 验证中发现 `init?` 修正有一处反向误判：声明在 `Optional` 上的 init 返回 `Wrapped?` 是它的 Self，要再包一层才算可失败，已补测试并修正。
- **落地模块**：SwiftInspection（`MethodDescriptor.attributedMember(in:)`、`MethodDescriptorAttribution.AttributedMember`）、SwiftDeclaration（`ClassDispatchLookups.vtableSlotMemberSymbols` / `supplementing(_:in:)`、`classDispatchLookups` 造替身、`indexMembers` 补建、`OrderedMember.vtableOrdered`）、SwiftPrinting（`printMembersByCategory` 的 vtable 段、`initFailabilityKind`）、SwiftDiffing（`currentFormatVersion`）；测试 `DescriptorOnlyVTableMemberTests`（现场编译的 library-evolution fixture，完整版与 `strip -x` 版对照）与 `InitializerFailabilityPrintingTests`；SymbolTestsCore interface 快照（纯重排）；渲染 A/B 脚本的归档 cache 常量（`26.6` → `26.6.2`）；agent 插件 skill 的读输出说明与 snapshot 版本说明。
- **验证**：详见实现说明「验证」一节。新测试在修复前的代码上逐条失败，修复后通过；SymbolTestsCore interface 快照只重排、行集合不变；全量 `swift test --skip IntegrationTests` 2121 个测试，失败的 6 条全是既有问题（墙钟 flaky、`next` 上本来就红的两条、特化 candidate 路径的随机失败）。渲染 A/B 46 对：dump 23 对全部逐字节一致；interface 差异逐行归类后只有 `init` / `init?` 的修正与 AppKit 找回的 53 个成员，没有任何成员丢失。
- **关联文档**：[0054-interface-descriptor-only-vtable-members](../Evolutions/0054-interface-descriptor-only-vtable-members.md)、[DescriptorOnlyVTableMembers.md](DescriptorOnlyVTableMembers.md)、[提案 0020](../Evolutions/0020-vtable-slot-attribution-via-method-descriptor-symbols.md)（`Tq` 归属的来历）。
- **对应版本**：0.21.0。

## 66. 0.21.0 发版

- **时间段**：2026-09-29（单日）。
- **动机**：用户指示「最新的 next 分支发一个新版本，0.21.0」。自 0.20.0 以来 `next` 多了 25 个提交：第 61、63–65 节的四批工作，外加 swift-capstone 下限抬到 6.0.1。
- **关键决策**：**① 不做发版审查**：用户在「先审查」与「只验证」之间选了后者。理由是这三批功能合入时都各自跑过全量测试与渲染 A/B，这次只在只含远端依赖的发版分支上重新验证一遍。**② 提案取号**：三份已合入、仍标 In Progress 的提案按合入顺序取号 0052–0054 并改为 Implemented；本账本对应的三节编为 63–65。代码注释按提案规则继续只写 slug。**③ ABI snapshot 格式 5 → 6 写进 changelog 的 Compatibility**：0.20.0 保存的 baseline 读取时会报格式版本错误，需要用 0.21.0 重新生成。插件 skill 里原先写的「Format 6 (after 0.20.0)」改为「0.21.0 and later」。**④ `SharedCache` 的破坏性变更虽然都在 `@_spi(Internals)` 面上，仍写进 Breaking**：库不再在内存压力下自动清缓存，这是宿主看得到的行为变化（0053 当时也要求在 release note 里提一句）。**⑤ 版本号**：`Version.swift`、两个 `plugin.json` 改为 0.21.0，README 的安装示例同步；CLI 参数自 0.20.0 以来没有变化，插件 skill 除上面那一句外不用改。
- **落地模块**：`Sources/swift-section/Version.swift`、`AgentPlugins/swift-section/`（两个 `plugin.json`、SKILL.md 一句）、`Changelogs/0.21.0.md`、`README.md`、`Documentations/`（提案改名与互链、两个索引、术语表、本账本）、`Roadmaps/2026-04-13-swiftinterface-dump-improvements.md`（链接）。
- **验证**：发版分支使用新鲜 scratch，依赖全部从远端解析（MachOKit 0.52.103、MachOKitExtensions 0.1.2、MachOObjCSection 0.8.106、swift-demangling 0.7.1、swift-capstone 6.0.1），工具链为 Xcode 26.6。全量 `swift test --skip IntegrationTests` 共 2141 个测试 / 404 个套件，原始退出码 0；唯一的 known issue 是 `SymbolicManglingIndexTests` 里局部类型的那一条 `withKnownIssue`。第 64 节记录的 `MultiPayloadEnumDescriptorCacheTests` 两条红、墙钟 flaky、特化 candidate 路径的随机失败，这次一条都没出现。release 构建（`swift-section`）三份：Xcode 26.6 的 x86_64 与 arm64、Xcode 27 的 arm64，都是 0 warning，两个架构的二进制都报 `0.21.0`。Homebrew 配方测试的场景（`dump` 一个只含 struct 的 dylib）连跑 30 次，0 次失败。Claude Code 的 `claude plugin validate`（marketplace 加 `--strict`）与 Codex 的 `validate_plugin.py` 均通过。
- **关联文档**：[Changelogs/0.21.0.md](../../Changelogs/0.21.0.md)；[0052](../Evolutions/0052-objc-custom-class-name.md)、[0053](../Evolutions/0053-shared-cache-composition-and-eviction-registry.md)、[0054](../Evolutions/0054-interface-descriptor-only-vtable-members.md)。
- **对应版本**：0.21.0。

## 67. CI 卡死：SharedCache 的三个测试占满 3 个线程的 cooperative pool

- **时间段**：2026-09-29（单日）。
- **动机**：用户问 0.21.0 发版 PR（#127）的 CI 为什么跑这么久。两个 job 在测试开始几秒后整体停住，挂了约 70 分钟，取消后日志也只能看出「进程停了」，看不出停在哪：`swift test` 的控制台输出是分块缓冲进日志的。本机用同一份 `--filter` 跑 debug，369 个测试 278 秒跑完，复现不出来。
- **关键决策**：**① 先诊断再修**：开了一个只改 workflow 的诊断 PR（#128，提交 `e473b89d`，不合入）：测试放后台跑、打开 Swift Testing 的事件流，12 分钟没结束就列出「已开始但没结束」的测试、内存状态，并对测试进程做 `sample`。现场是：runner 3 核，cooperative pool 3 个线程全部卡在 `semaphore_wait_trap`，分属 `reentrancyFromTask`、`concurrentCallsForSameKeyShareOneBuild`、`registeringOverAnInFlightBuildWinsAndTheBuilderStillAnswersItsWaiters`，前者等一个需要 pool 线程的 `Task`，后两者等丢给 `DispatchQueue.global()` 却一直没被调度的 block；内存、swap 正常，排除了「删掉内存压力监听导致换页」的猜测。第三个测试是第 64 节那批新加的，main 上只有前两个，所以 main 的 CI 一直没事。**② 只改测试，不改库**：库本身没有死锁，是测试让 cooperative thread 去等需要线程才能完成的事。两个 GCD 测试的对手方改成 `Thread { … }.start()`（与 `30bf459b` 对 `concurrentCallsForDifferentKeysRunInParallel` 的改法一致）；`reentrancyFromTask` 让外层 build 跑在自己的 `Thread` 上，结果经 continuation 交回——测试从「在 `Task` 里调 resolve」变成「在普通线程上调、在 build 闭包里起 `Task`」，被测的性质（build 期间不持锁，另一个 key 能 resolve）不变。**③ 永久防线放在 CI**：主测试后用 `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`（pool 压到 1 个线程）复用产物再跑两个 SharedCache 套件，带 5 分钟超时；修复前的 `reentrancyFromTask` 在这个模式下单跑就卡住，是本地能造出来的复现。两个 GCD 测试在本机 strict 模式下不卡（10 核机器上 GCD 名额够），它们的防线是改成 `Thread` 之后不再依赖任何线程池。**④ job 级 `timeout-minutes: 45`**：以前没设，卡住要挂满 360 分钟。
- **落地模块**：`Tests/MachOCachesTests/SharedCacheTests.swift`、`.github/workflows/macOS.yml`、`AGENTS.md`（写测试一节加一条规则）、[FixtureTestingAndContinuousIntegration.md](FixtureTestingAndContinuousIntegration.md)（新增一小节）。
- **验证**：本机 strict 模式（`LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`）下，修复前的 `reentrancyFromTask` 单跑 45 秒不结束，修复后两个 SharedCache 套件（跳过两个 `differentKeysParallelVia…`）9 个测试 0.42 秒通过；正常模式下 CI 的完整 `--filter` 369 个测试唯一的失败是既有的 `argumentCandidatePathSpecializesNonGenericCandidate` 随机失败，`MachOCachesTests` 44 个测试全过。在 3 核 / 7 GB 的 runner 上（PR #128 带修复的 run `36514967139`）：debug 369 个测试 301 秒、release 191 秒全部通过，两边的单线程 pool 一步都是 9 个测试不到 1 秒通过。
- **补记（同日）**：修复合入 next 后，#127 的 CI 不再卡住，release 通过，debug 两次都是 369 个测试跑完后只挂在 `argumentCandidatePathSpecializesNonGenericCandidate` 上（既有的随机失败）。用户选择先把那条断言用 `withKnownIssue(isIntermittent: true)` 包住、发版后再查根因，裁决登记为 [ReviewAdjudications.md](ReviewAdjudications.md) A52。
- **关联文档**：[FixtureTestingAndContinuousIntegration.md](FixtureTestingAndContinuousIntegration.md)「runner 只有 3 核」一节。
- **对应版本**：0.21.0（发版 PR 合入 main 之前补上；只动测试与 CI，发布产物不变）。

## 68. 特化测试时好时坏的根因：测试按 `currentName` 挑候选，挑到了库里的函数局部类型

- **时间段**：2026-09-29（单日，0.21.0 发布之后）。
- **动机**：第 67 节补记里暂时用 `withKnownIssue` 包住的 `argumentCandidatePathSpecializesNonGenericCandidate`，用户要求发版后接着查根因。
- **关键决策**：**① 先把反馈回路做快**：这个测试单跑一次要 4 分钟（索引测试程序本身、Foundation、libswiftCore），且只在部分进程里失败。临时探测测试（不提交）在准备好索引器后，于同一进程里把两条路径循环比较 40 次，并打出每次的候选名单和 metadata、witness table 地址。第一次运行就看到了根因：候选里有两个 `currentName == "Int"`，另一个是 `ObjCMemberApplication.inferFromSelectorNames(...) -> Int` 函数体里的 `enum MemberKey`。它的打印名以函数签名结尾，`currentName` 按 `.` 切出来就是 `Int`。之前推测的「witness table 不同」是错的。**② 库不动，改测试**：用户界定 `currentName` 是 dump/interface 的类型、协议声明用的，不是给测试查找定义用的，测试应该自己写方法。挑标准库候选的 14 处改为按全名比较；其余 13 处改用新加的 `DefinitionName.declaredNameForTesting`（`MachOTestingSupport`），它从节点读声明名，局部类型得到 `MemberKey`。**③ 规则写进 `AGENTS.md`**，防止以后的测试再用 `currentName` 查找定义。**④ 不在本批**：`currentName` 对局部类型的显示问题、上游 `Node.identifier` 不认 `.localDeclName`、该候选镜像路径为空，三件记在 A52 的「遗留」里。
- **落地模块**：`Sources/MachOTestingSupport/DefinitionName+DeclaredNameForTesting.swift`（新）、`Package.swift`（`MachOTestingSupport` 声明 `Demangling` 依赖，`MachOTestingSupportTests` 声明 `SwiftDeclaration` 与 `Demangling`）、`Tests/MachOTestingSupportTests/DeclaredNameForTestingTests.swift`（新）、6 个测试文件的 27 处调用点、`AGENTS.md`、[ReviewAdjudications.md](ReviewAdjudications.md) A52。
- **验证**：受影响的 8 个套件（`GenericSpecializationTests`、`STCoreTests`、`DiffRendererHeaderFailureTests`、`PrintFailureEventTests`、两个 `GenericTypeNameSubstitution…`、`SubclassMapMaterializationFailureTests`、`DeclaredNameForTestingTests`）共 146 个测试 / 17 个套件，原始退出码 0；`MachOTestingSupportTests` 26 个测试通过。去掉 `withKnownIssue` 之后 `argumentCandidatePathSpecializesNonGenericCandidate` 单独跑 5 次全部通过，修复前同样条件下每次约一半到三分之二失败。
- **关联文档**：[ReviewAdjudications.md](ReviewAdjudications.md) A52。
- **对应版本**：0.21.0 之后（只动测试，发布产物不变）。

## 69. `Sources/` 按层分组

- **时间段**：2026-09-29（单日）。
- **动机**：`Sources/` 下平铺 31 个 target，用户嫌太杂，要求分目录归类。
- **关键决策**：**① 按层分 8 组**：`Support/`、`MachO/`、`ABI/`、`Analysis/`、`Declaration/`、`Output/`、`Executables/`、`TestSupport/`，对应 AGENTS.md 的依赖层级。用户在「按层 8 组」与「粗分 4 组」之间选了前者，因为粗分方案里 `Swift/` 下仍有 16 个 target。**② target / product / 模块名一律不变**，`Package.swift` 逐个写字面量 `path:`，下游无感。**③ 修掉依赖目录深度的代码**：fixture 路径的 rawValue 从 `../../Tests/…` 改成 `../../../Tests/…`（三处 `#filePath` 解析器的约定不变）；`PrintFailureEventTests` 取 `Sources` 下两层作模块名；覆盖率不变式测试的 `Models/` 路径加 `ABI/`。**④ 文档只改活的**：AGENTS.md、Glossary、`SwiftEnumLayout` 两份、`Internal/` 主题笔记里的路径改成新路径；TaskReports、Reviews、Roadmaps、已落地提案、本账本保留当时的路径。AGENTS.md 加一段说明分组，以及新 target 必须声明 `path:`。**⑤ 顺带**：`next` 工作树里那份未提交的 `Package.swift` 改动（tools-version 6.3、swift-syntax `602..<605`、删掉没人用的 `MachOKitVersion`）按用户要求先单独提交，再从它切出分组分支。
- **落地模块**：`Sources/` 全部 31 个 target 的目录、`Package.swift`、`Sources/TestSupport/MachOFixtureSupport/{MachOFileName,MachOImageName}.swift` 与两处解析器的注释、`Tests/SwiftInterfaceTests/PrintFailureEventTests.swift`、`Tests/MachOSwiftSectionTests/Fixtures/MachOSwiftSectionCoverageInvariantTests.swift`、`.github/workflows/{release,version-check}.yml`、26 份活文档。
- **验证**：`swift test --skip IntegrationTests` 原始退出码 0，19 批、2145 个测试、405 个套件全部通过；三个扫描源码树的套件（`PrintFailureEventTests`、`NodeStoreMigrationInvariantTests`、`MachOSwiftSectionCoverageInvariantTests`）均为绿。纯搬迁，未跑渲染 A/B 验证。
- **关联文档**：[0055-group-sources-by-layer](../Evolutions/0055-group-sources-by-layer.md)。
- **对应版本**：0.21.0 之后（发布产物不变）。

## 70. 抛错版 `init(bitPattern:)` 从 MachOKitExtensions 收回本仓库

- **时间段**：2026-09-29（单日）。
- **动机**：MachOKitExtensions 接手了 MachOKit fork 里的缓存改动（它的提案 0001），MachOObjCSection 的核心 target 因此要依赖它。它原先公开的 `UnsafeRawPointer` / `UnsafePointer` 抛错版 `init(bitPattern:)` 借着 Swift「导入模块的扩展成员在整个模块可见」的规则，遮住了标准库的可失败版本，核心 target 里 27 处 `UnsafeRawPointer(bitPattern:)!` 因此编译不过。
- **关键决策**：**① 移进本仓库的 `Utilities`，访问级别 `package`**：只有本仓库调用它们（用户确认），`package` 让它们不再漏给下游。**② 名字和语义不变**，调用点零改动；只有 `InProcessContext.swift` 补了一行 `import Utilities`，因为 `MachOReading` 里原本没有文件 import 它。**③ MachOKitExtensions 的要求提到 `from: "1.0.0"`**：1.0.0 起它不再导出这两个初始化方法，更早的版本仍然导出，与这里的声明同名会产生歧义。
- **落地模块**：`Sources/Support/Utilities/ThrowingBitPatternInitializers.swift`（新增）、`Sources/MachO/MachOReading/ReadingContext/InProcessContext.swift`、`Package.swift`。
- **验证**：`USING_LOCAL_DEPENDENCIES=1 swift test --skip IntegrationTests` 原始退出码 0，各批全部通过（一个既有的 known issue）。另把本分支、MachOObjCSection 的新核心 target、新 MachOKitExtensions 与恢复成上游原样的 MachOKit 放在一起 `swift build --build-tests`，退出码 0。纯搬迁，未跑渲染 A/B 验证。
- **关联文档**：MachOKitExtensions 仓库的提案 `Documentations/Evolutions/0001-cached-view.md`。
- **对应版本**：0.22.0（要求 MachOKitExtensions 1.0.0）。

## 71. 标记模式：一次打印全量 interface，标出每段内容受哪个选项控制

- **时间段**：2026-09-29 — 2026-09-30。
- **动机**：RuntimeViewer 的 Find 给每个类型存一份打印好的 interface 供全文搜索。用户报告能搜到内容区不显示的内容（被 strip 的 ivar、合成 getter / setter），并要求「语料要为所有可能出现的内容进行索引，但是只输出匹配当前options的内容」，切换选项不重新打印（SwiftUI 打一遍约两分钟）；「每个选项各打一遍再 diff」被否：「目前打印2次的方法可能会有性能问题」，且偏移 / 地址注释的文字会被 transformer 改写，diff 出来也认不出归属。
- **关键决策**：**① 归属由打印器在输出时给出**：`marksOptionalContent` 为真时，受选项控制的内容全部打出，包进 swift-semantic-string 的 `VisibilityRegion`（条件记在原子的 `identifier` 上，文字逐字节不变）；这些注释要用的数据在标记模式下总是计算。**② opaque 类型约束事后补标**：`printOpaqueReturnType` 照常写入，写完用 `markAtoms(from:visibleUnder:)` 补条件，原子个数与类型引用的 identifier 都不变。**③ `infersObjCOverridesFromSelectorNames` 是替换不是增删**：两种判定结果不同时整条声明按两种各打一遍，分别包进开、关两个区域。**④ 容器不归打印器管**：swift-semantic-string 的容器把成员的条件带到自己打的换行、分隔符与前后缀上。**⑤ 不覆盖** `printExportStatus` 等 RuntimeViewer 不用的选项，也不覆盖 `memberSortOrder`（重排，区域表达不了）。
- **落地模块**：`Sources/Output/SwiftPrinting/`（`SwiftDeclarationPrintConfiguration`、`SwiftDeclarationPrinter` 与 `+Headers` / `+ObjCImplementation`、新增的 `+VisibilityRegions`、`NodePrintables/{NodePrintableDelegate,TypeNodePrintable}`）、`Sources/Output/SwiftDeclarationRendering/`（`DeclarationRenderConfiguration`、两个布局后端、新增的 `SwiftVisibilityOption`）、`Tests/SwiftInterfaceTests/VisibilityRegionProjectionTests.swift`。
- **验证**：`VisibilityRegionProjectionTests` 对 SymbolTestsCore 的每个顶层类型、协议与扩展断言「标记打印按某配置投影」与「按该配置直接打印」完全相等（文本、span、identifier）：进程内 22 组配置、从文件 10 组。rebase 到 `next` 后，本地依赖下 `USING_LOCAL_DEPENDENCIES=1 swift test --skip IntegrationTests` 原始退出码 0，19 批、2146 个测试、406 个套件全部通过（一个既有的 known issue）；快照测试全过，普通打印的输出不变。
- **关联文档**：[0056-visibility-regions](../Evolutions/0056-visibility-regions.md)；swift-semantic-string 的 `docs/VisibilityRegions.md`；MachOObjCSection 提案 0011；RuntimeViewer 提案 `draft-find-navigator`。
- **对应版本**：0.22.0（要求 swift-semantic-string 0.4.0：它带 `VisibilityRegion`，2026-09-30 发布，同日抬了 `from:`）。

## 72. `@objc @implementation` 的 `private` 属性与 lazy 存储：符号在却没读出类型

- **时间段**：2026-09-29（单日）。
- **动机**：用户问为什么很多 `@objc @implementation` 类在 Swift 侧看不到方法、ObjCSection 把一些 ivar 打成 `Unknown`。调研结论是二进制里本来就没有：编译器不给这类类发 field descriptor，Swift 名字和类型只在符号里，而系统 cache 里的 AppKit 只留下导出的 `public` 符号。调研中写了一组探针 fixture，查出一处真正的漏读：`private` 属性和 `lazy var` 存储的 field offset global 里，变量名字是 `privateDeclName`，索引只认 `identifier`。于是符号齐全时这两类 ivar 也拿不到类型，打成「Swift type not recoverable」注释，对应的成员还被打成 `{ get set }` 的计算属性。
- **关键决策**：**① 只修漏读，推断全部记下来**：用户裁定「先把能解补了，然后剩下的记下来」，只用元数据的推断、SDK 头文件、运行时采样、反汇编四条路线连同验证过的证据写进路线图，不写代码。**② lazy 存储折叠到它的属性上**：渲染照抄 Swift 类型自己的 lazy 字段（interface 打 getter 的类型，没有 getter 时打存储类型；dump 打存储类型），不打 `$__lazy_storage_$_x` 这种不合法的名字。连接先按 Swift 名，`Wvd` 被剥掉时按 ObjC ivar 名，两者拼法相同。**③ 「已有成员代表」的判断只加不减**：在原来按 Swift 名的基础上加按对象身份，旧逻辑认定的结果一个不少，只多认出只靠 ObjC 名连上的 lazy 存储。**④ 横向排查同一写法**：`ObjCMemberShape` 取成员名同样只认 `identifier`，`private` 成员建不出形状。它眼下没有实际影响（`private` 成员的实现符号和 `To` thunk 都是 local 符号，同时在或同时被剥掉；`private` 成员也不可能是 override），按「修一类，不是修一个」一并修好并补单元测试。`RuntimeMetadataTypeBuilder.qualifiedDeclarationName` 只查标准库泛型的公开名字，不是同类。**⑤ `weak` / `unowned` 不打不算漏读**：`Wvd` 的 mangled 类型本来就不带引用的所有权修饰，记入路线图。**⑥ 顺带修掉一个从没被走到的兜底**：打印器自带的 `declaredTypeNode(ofVariableNode:)` 默认拿到的是 `variable` 节点，而 `VariableDefinition.node` 是符号的根节点，它因此永远返回 nil。以前它只在「存储没有类型」时兜底，而那种情况根本不会发生连接，所以一直没暴露；lazy 存储要取 getter 的类型时第一次用到它，测试里打出了 `lazy var summary: Swift.String?`。改用 SwiftDeclaration 里现成的 `WrappedPropertyRecovery.declaredTypeNode(of:)`，删掉这个辅助函数。
- **落地模块**：SwiftInspection（`ObjCImplementationClassIndex` 的 `Wvd` 名字解析、`ObjCImplementationClassFacts.InstanceVariable.lazyPropertyName` 与 `storageInstanceVariable(forPropertyNamed:)`、`ObjCMemberShape.declaredName`）、SwiftDeclaration（`ExtensionDefinition.attachObjCImplementation` / `unrepresentedObjCImplementationInstanceVariables`）、SwiftPrinting（`@implementation` 存储属性的两处渲染，声明类型改由 `WrappedPropertyRecovery.declaredTypeNode(of:)` 给出）、SwiftDump（`ObjCImplementationClassDumper` 的 ivar 行）。测试 fixture `ObjCImplementationFixture` 的 `Widget` 加了 `private final var hiddenTally` 与 `final lazy var summary`，受影响的计数断言随之更新（ivar 数、`instanceSize`、field offset global 数、inferred 档的 ivar 数）。
- **验证**：先只改 fixture 和测试跑一轮：interface、dump、facts 的新断言共 12 条失败（修复前 `Widget` 的 `hiddenTally` 和 `summary` 被打成 `{ get set }`，存储另列成两行注释），只随 fixture 变化的计数断言通过。修复后临时撤回 `ObjCMemberShape` 的改动再跑，`privateMembersHaveShapes` 失败，其余转绿；恢复后，所有碰这个 fixture 或 `@implementation` 的 6 个套件共 48 个测试通过（`swift test` 退出码 0）。修复前后的 CLI 对比：macOS 26.7 系统 AppKit 的 `dump --sections objcImplementationClasses` 与 `interface` 逐字节一致（AppKit 没有 local 的 field offset symbol，这次修的情况在系统框架里不出现）；27.0 AppKit 的 dump 一致，interface 只有一处差异：`_NSTextFormattingViewController.campoTextSuggestionsViewController` 的访问器是导出的、存储符号被剥掉，以前打成 `{ get set }` 加一行存储注释，现在经 ObjC ivar 名连上，打成 `lazy var campoTextSuggestionsViewController: __C.NSCampoTextSuggestionsViewController`。全量 `swift test --skip IntegrationTests` 共 2142 个测试 / 404 个套件，原始退出码 1：两条是已登记的 known issue（`SymbolicManglingIndexTests` 的局部类型、特化 candidate 路径的间歇失败），真正失败的只有 `MultiPayloadEnumDescriptorCacheTests` 的两条（kind-9 非可复制 payload 的 enum 布局为 nil）。把改动恢复成 `next` 原样、用同一 scratch 与 fixture 重跑，这两条在同一位置同样失败，是本机既有问题，与本批无关。
- **关联文档**：[ObjCImplementationClassRecognition.md](ObjCImplementationClassRecognition.md)「两个 join」「边界与已知限制」、[ObjCMemberRecovery.md](ObjCMemberRecovery.md)、[Roadmaps/2026-09-29-objc-implementation-unresolved-members.md](../../Roadmaps/2026-09-29-objc-implementation-unresolved-members.md)（还解不出的部分与推断路线）。
- **对应版本**：0.22.0。

## 73. 读取接口统一到 `ReadingContext`：每个读取接口只剩一份实现，传 `machO` 与指针的旧形式废弃

- **时间段**：2026-09-30 — 2026-10-01。
- **动机**：ABI 层的读取接口大多有三份实现（传 `machO`、直接用指针、收 `ReadingContext`），三份已经漂移，而且错的多是 `ReadingContext` 那一份：`Pointer` 不查 rebase、`TypeMetadataRecord` 不跳过被 bind 的记录、`SymbolOrElementPointer` 判空前不剥 tag。「新接口三套都写」的惯例让重复继续翻倍，上层模块又把三份复制了一遍。用户要求「把传递machO和直接用指针解析的接口全部迁移至ReadingContext，旧接口全部弃用」，并追加「弃用旧接口后旧接口的实现直接调用ReadingContext接口，确保实现只有1份」。
- **关键决策**：**① 先修 `ReadingContext` 版，再切转发**：以传 `machO` 版的行为为准补齐五处分歧（上面三处，加上 `MangledName` 的偏移基准与 metadata 地址为 0 时抛错），前三处各带修复前确认红过的回归测试。**② 旧形式原地保留成一行转发并标废弃**：集中到协议扩展会让 `Pointer.resolve(from:in:).descriptor()` 这类链式调用在 `-> Self` 与 `-> Self?` 之间二义；`PointerProtocol` 与 `RelativeIndirectType` 保留已废弃的旧 requirement（`Pointer` 同时遵循两者），其余协议移除。**③ 约束扩展里的空指针 guard 放进私有 helper**：在 `where Pointee: OptionalProtocol` 的扩展里按名字调用同名 requirement，绑定的是无约束的 witness，一行转发会跳过 guard。**④ `ReadingContext` 声明缓存范围**（`cacheScope`：按镜像 / 全进程 / 不缓存），只暴露缓存身份、不暴露 Mach-O；`.image` 直接带 `MachOTargetIdentifier`，不装箱成 `AnyHashable`，否则每次 memo 查找一次堆分配。**⑤ 上层 61 个只读接口一起迁**：`public` 的加 context 版、旧版废弃转发，`package` 的直接改签名；`NamedDumpable` / `ConformedDumpable` 的取名逻辑从各 Dumper 抽成被 dump 类型上的一份。**⑥ 天生离不开 Mach-O 或本进程的接口不废弃**：section 枚举、运行时调用、坐标换算、地址格式化、底层读原语。**⑦ 0.22.0 废弃、0.23.0 删除**，删除前给 RuntimeViewer、MachOKitUI、swift-decompiler 提迁移 PR。**⑧ 性能**：`InProcessContext` 的 tag 掩码只算一次，`MachOContext` 去掉多余的预剥并改为不抛错。
- **落地模块**：`MachOReading`（`ReadingContext.cacheScope`、`ReadingContextCacheScope`、两个 context 的实现）、`MachOResolving` / `MachOPointers`（requirement 收成 context 形式）、`Sources/ABI/MachOSwiftSection/Models/` 全部、`MachOSymbols`（`InternedNodeReferenceCache` 按范围选层）、`SwiftInspection`（`SymbolicDemangler`）、`SwiftDeclaration` / `SwiftDump` / `SwiftDeclarationRendering` 的只读接口，以及 `SwiftIndexing`、`SwiftSpecialization`、`SwiftPrinting`、`SwiftInterface`、`SwiftLayout`、`SwiftThunkAnalysis` 的调用点；测试与 baseline 生成器全部改走 context，新增 `DeprecatedReadingFormsTests`（转发套件，0.23.0 删除）、`ReadingContextRelocationTests`、`ReadingContextCacheScopeTests`。
- **验证**（2026-09-30。先在公司的 10 核 Mac Studio 上对 `next` @ `32feff36` 做完正确性验收；分支没有推送，换到 JHs-Mac-Studio-Ultra 后按会话记录重建（各 commit 的文件清单与行数统计与原 commit 一致），在 Ultra 上对 `next` @ `f7c189b8` 重跑正确性验收并完成性能验收）：**① 全量测试**：`swift test --skip IntegrationTests` 共 2157 个测试 / 410 个套件，原始退出码 1。失败只有 `MultiPayloadEnumDescriptorCacheTests` 的两条（kind-9 非可复制 payload 的 enum 布局为 nil），基线在同一 fixture 上同样失败，是本机既有问题；另有 1 个已登记的 known issue。`FunctionTypeMetadataTests` 在其中一轮失败三条、另两轮通过：`extendedFlags(in:)` 按 `Optional` 的内存形状多读一个字节，结果取决于那个字节的内容；源码与测试本批都没动，属既有问题。新增的三个套件通过，前三处分歧修复的回归测试在修复前确认失败。**② 警告**：零废弃警告，非废弃警告与基线完整构建的清单一致。**③ baseline**：`regen-baselines` 之后 `__Baseline__/` 只有 `ResilientWitness` 的登记名多了 `implementationAddressString`。**④ 渲染 A/B**：两侧 35 个依赖的版本与 revision 完全一致，候选 release 从零构建。共 90 对逐字节一致：归档 cache 26.6.2 与 15.5 各 12 对，iOS 15.5 模拟器 6 对，18.5 / 18.6 / 26.5 各 12 对，MachOImage 腿 24 对。iOS 27.x 的模拟器 runtime 里框架不以单独文件存在，脚本按设计跳过。Ultra 上重跑（Swift 6.4）：全量测试 2157 个 / 410 个套件全部通过、原始退出码 0（fixture 须用 Xcode 26.6 编，用 Xcode 27 编会有约 195 个 offset 与 baseline 不符，属编译器漂移）；渲染 A/B 96 对逐字节一致（15.5 归档 cache 12 对，iOS 15.5 / 16.4 / 17.5 / 18.5 / 26.5 模拟器共 48 对，MachOImage 腿 24 对；Ultra 上没有脚本写死的 26.6.2 归档目录，脚本因此静默少了这条腿，于是按脚本的同样参数对 26.6 归档手动补跑 6 个框架，12 对一致）。**⑤ 性能**：在 Ultra 上完成（release，每组按「基线、候选、候选、基线」运行，SwiftUI），三条路径都没有变慢。dyld cache 里的 `MachOFile`（26.6）按退休指令数 `dump` 580.42G → 577.63G（−0.48%）、`interface` 740.22G → 738.64G（−0.21%）；磁盘上的 `MachOFile`（iOS 26.5 模拟器）内核时间占一半、指令数随之波动，按 user 时间 `dump` 30.51 → 30.57 秒（+0.2%）、`interface` 各跑 4 次 38.75 → 38.97 秒（+0.57%，两侧区间 38.57–38.93 与 38.62–39.45 重叠）；`MachOImage` 与本进程（`RenderingVerificationTests`）user 时间 504.2 → 498.2 秒（−1.2%）。公司那台机器内存不足、CPU 被其他会话占满，在那里测出的 MachOImage 腿「多 2.5%」判为噪声（那台机器上基线两次之间就差 3%）；那时的采样对比里，读取层的函数（`MachOContext`、`cacheScope`、conformance 查找）也只占个位数到几百个样本。
- **后续（2026-10-01）**：渲染 A/B 脚本加 `--skip-build`。验收时发现脚本自己跑两侧的 release 构建、不经 `queued-build`，在限流的 10 核 Mac Studio 上即使先经队列预构建，最后仍是两侧在队列之外并行全量重编。带这个开关时脚本什么都不构建，直接用预先构建好的产物；某一侧缺 CLI 时在渲染前停下，报出路径和这一侧该补的那一条预构建命令。脚本单元测试新增 6 条，共 15 条通过。分支 `chore/rendering-harness-skip-build` 合入 `next`（`01b57f74`），用法见 [SystemFrameworkRenderingVerification.md](SystemFrameworkRenderingVerification.md)「关键调用细节」。
- **关联文档**：[0057-reading-context-migration](../Evolutions/0057-reading-context-migration.md)、[ReadingContextAbstraction.md](ReadingContextAbstraction.md)「单一实现与废弃」一节、[Glossary.md](../Glossary.md)「cache scope」「context form / Mach-O form / pointer form」。
- **对应版本**：0.22.0。

## 74. Optional 读取多读一个 tag byte、ABI 层的 `print`：读取接口迁移时查出的两类既有问题

- **时间段**：2026-10-01（单日）。
- **动机**：上一节的迁移验收时查出两类既有问题，用户决定另开分支修。**一是 Optional 读取**：`FunctionTypeMetadata.extendedFlags(in:)` 与 `EnumMetadataProtocol.payloadSize(descriptor:in:)` 在返回 Optional 的函数里直接 `return try context.readElement(at:)`，泛型 `readElement` 于是被推断成 `Optional<Field>`，按 Optional 的内存形状去读：字段后面多读一个 tag byte，那个字节不为 0 时结果就是 nil。`extendedFlags` 后面是 thrown error type 之前的对齐 padding，运行时不写它，内容取决于分配器给的内存——这就是 `FunctionTypeMetadataTests` 的 `extendedFlags` / `thrownErrorType` / `thrownErrorTypeOffset` 三条单独跑能过、全量时好时坏的原因，此前一直被当成并行抖动记录。提案 0026 写这个文件时在 `globalActorType` 上踩过同一个坑，只修了那一处；`payloadSize` 在 [ReadingContextAbstraction.md](ReadingContextAbstraction.md) 里一直记为「尚未验证」。**二是 `print`**：`ContextDescriptorWrapper`、`TypeContextDescriptorWrapper`、`ValueTypeDescriptorWrapper` 的 `-> Self?` 形式 resolve 失败时用 `print` 写 stdout，违反日志规则，也会弄脏 CLI 的产品输出。
- **关键决策**：**① 按写法排查，不按字面排查**：用 Swift 6.4 的 `-dump-ast` 看泛型实际被推断成什么。会推断成 Optional 的写法：在返回 Optional 的函数里直接 `return`、`try?` 配带类型标注的 `guard let` 或 `let x: T?`、给 Optional 变量赋值、在 `flatMap` 闭包里返回；安全的写法：先读进标注了非 Optional 类型的局部变量、`as T`、`map` 闭包。按此把全仓 31 处 `readElement` 调用和全部 `readElements`、FileIO `read` 调用逐一归类，多找到一处：`SwiftClassObjectIndex` 读类对象 flag 字的 `guard let classFlags: UInt32 = try? machO.readElement(…)`。它后面是 `instanceAddressPoint` 的低字节，编译器永远写 0，所以真实二进制上不会触发。**② 三处都先读成非 Optional 再包起来**：前两处用标注类型的局部变量（与同文件的 `globalActorType` 一致），第三处用 `as UInt32`（与 `ObjCImplementationClassIndex` 一致）。**③ 复现测试不依赖内存里恰好是什么**：`OptionalAccessorReadTests` 手工拼 function type metadata 与 enum metadata 的记录，字段后面紧跟 `0x01`（Optional 表示「无值」的 tag），经 `InProcessContext` 读。第三处在 `SwiftClassObjectIndexTests` 里复制 `RenamedObjCClassFixture` 编出的库，把每个 Swift 类对象 flag 字后面的字节改成 `0x01`。副本必须连 `LC_UUID` 一起改：`MachOFile` 的缓存身份是 install name 加 UUID，与原库相同时，各个 per-image cache 会直接拿原库建好的索引作答，第一版测试就因此在修复前是绿的；测试里现在有一条「副本与原库身份不同」的前置断言。**④ `print` 换成 `@Loggable` + `#log`**：ABI 层经 `Utilities` 就能用 `FoundationToolbox`，`MachOSymbols` 是先例。subsystem 是 `com.machoswiftsection.macho-swift-section`，category 用各自的类型名；`ValueTypeDescriptorWrapper` 的报错文字原先误写成 `ContextDescriptorWrapper`，一并改正。以后排查这类被吞掉的解析错误，看统一日志里的这个 subsystem，不再 grep stdout。**⑤ 顺带清掉同类欠账 `SubstitutionMap`**（`Utilities`，泛型，所以用协议形式的 `@Loggable`）；`SpareBitAnalyzer.printAnalysis` 留在扫描测试的欠账名单上：它是专门往 stdout 打表格的公开调试接口，只有 IntegrationTests 在用，要清就得改公开 API，不属于这次的修复。
- **落地模块**：`MachOSwiftSection`（`FunctionTypeMetadata+TrailingObjects`、`EnumMetadataProtocol`、三个 descriptor wrapper）、`SwiftInspection`（`SwiftClassObjectIndex`）、`Utilities`（`SubstitutionMap`）。测试新增 `OptionalAccessorReadTests`，`SwiftClassObjectIndexTests` 加一条，`PrintFailureEventTests` 的欠账名单去掉三个文件。
- **验证**：三条新测试在修复前确认失败（extended flags 与 payload size 读成 nil，补丁副本里的 `RenamedWidget` 认不出改名），修复后通过；扫描测试在名单去掉三个文件后列出 5 行 `print`，改完后通过。全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio-Ultra，Swift 6.4，fixture 用 Xcode 26.6 编）共 2160 个测试 / 411 个套件全部通过，原始退出码 0；比迁移分支的基线多出的正好是新加的 3 个测试和 1 个套件，另有 1 个早已登记的 known issue（`SymbolicManglingIndexTests`），与基线相同。没有跑渲染 A/B：修过的两个接口只有 baseline 生成器在调，渲染路径不用；`SwiftClassObjectIndex` 那处在编译器产出的二进制上结果不变；输出上唯一的变化是 descriptor 解析失败时不再往 stdout 写「Error resolving …」。
- **关联文档**：[AGENTS.md](../../AGENTS.md) 里 descriptor wrapper 那一节的 Optional 读取陷阱（扩写成任何类型、包括 `try?` 写法）、[ReadingContextAbstraction.md](ReadingContextAbstraction.md)「这次没动的已知缺口」、[EventBasedDegradationReporting.md](EventBasedDegradationReporting.md)（日志规则）、[0057-reading-context-migration](../Evolutions/0057-reading-context-migration.md)「不在本 PR、另开分支处理」、[PR #130](https://github.com/MxIris-Reverse-Engineering/MachOSwiftSection/pull/130)（迁移的 PR #129 合入后直接对 `next`）。
- **对应版本**：0.22.0。

## 75. 主可执行文件的符号偏移、STABS 调试条目：独立文件的符号值从没换算过

- **时间段**：2026-10-01 至 2026-10-02。
- **动机**：用 swift-section 0.21.0 给 Mica.app（Apple 内部的 Core Animation 编辑器）生成接口，拿 IDA 核对时查出三个症状。**一是主可执行文件的成员地址翻倍**：`Mica` 的 `FontPickerControl.setup()` 打印成 `0x2001338E8`，实际在 `0x1001338E8`。**二是同一个文件的 vtable 对不上名字**：dump 里 192 个有实现的槽打印成 `sub_100133670`，`nm` 却显示那里就是 `fontName.getter`；interface 因此一条 vtable 偏移注释都没有，成员也不按槽位顺序排。**三是 `MicaKit`（dylib）的 30 个静态存储属性打印成 `Address: 0x0`**，而 `nm` 显示每个都有存储符号。前两个同源：`MachOKit` 给 `MachOFile` 符号的 `offset` 是原始 `n_value`（虚拟地址，它的文档注释写的是 file offset），`SymbolIndexStore` 只对 cache 内镜像做了换算（减 `sharedRegionStart`），独立文件直接拿虚拟地址当文件偏移。dylib 的 `__TEXT` 在 0，两者恰好相等；主可执行文件的 `__TEXT` 在 0x100000000，于是每个符号都被归到高出 0x100000000 的位置，打印时又按文件偏移加一次 `__TEXT` 基址。第三个是另一回事：`MicaKit` 保留了 4 万多条 STABS 调试条目，`N_GSYM` 和它描述的符号同名、值为 0；索引不过滤调试条目，同名行又是「后写覆盖」，排在调试映射前面的本地符号偏移就被改成了 0。翻历史：独立文件的换算从最早的 `symbolsByOffset` 版本起就没有过，不是回归；STABS 在 2026-09-10 写 `BaselineFixturePicker` 时撞见过（「Release 构建带着同名、`n_value` 为 0 的 stab 条目」），当时只在测试辅助函数里跳过，库本身没修。
- **关键决策**：**① 换算集中到一处**：新增 `SymbolValueOffsetConverter`（`MachOSymbols`），`MachOImage` 不变、cache 内减 `sharedRegionStart`（原逻辑搬进来）、独立文件按段表把地址换成文件偏移；段表只读一次，因为 `segments` 每次访问都遍历 load commands。`SymbolIndexStore` 的 `MachOFile` 采集腿（Swift 符号与 `_symbolic` 符号两张表）和公开的 `swiftSymbols` 都改走它。export trie 那条腿本来就对（通用二进制、strip 前后打印的地址逐一相同），没动。**② 同类排查找到第二处**：`MachOThunkEnvironment` 找镜像自带的 `__swift_instantiateConcreteTypeFromMangledNameV2` 时，把符号值当文件偏移经段表转成地址，主可执行文件里于是找不到，kind-9 thunk 里的具体类型字段打印成 `accessor function at …`。`MachOKit` 给的值本来就是未滑动地址，cache 内也一样，所以改成 `ThunkAddressSpace.address(forSymbolValue:)`：落在本镜像某个段里就原样当地址，原来的 `address(forFileOffset:)` 只有这一个调用方，一并删掉。**③ STABS 条目只能占位建行，不能决定偏移**：第一版直接丢掉调试条目，偏移都对了，但 SymbolTestsCore 的 42 个快照全部变成「同样的行、不同的顺序」。原因是调试映射按编译顺序排列，行在它那里先建好，行序就是源码顺序，打印器又按行序列成员；丢掉以后改按符号表顺序（导出符号按名字排序）。没有调试映射的发版二进制本来就是后一种顺序，但 RuntimeViewer 在进程里看自己的 Debug 构建时会因此换掉成员顺序。所以改成 `SymbolTableBuilder.reserveRow`：名字还没有行时建一行占位，此后不改、也不登记到任何偏移，偏移由真符号决定，不管真符号排在前面还是后面。`strip -x` 会把本地符号和调试条目一起删掉，所以「只有调试条目、没有真符号」的名字实际上不会出现。快照全部回到原样，一个都没改。
- **落地模块**：`MachOSymbols`（新增 `SymbolValueOffsetConverter`、`SymbolTableBuilder.reserveRow`、`NlistProtocol.isDebuggingEntry`，`SymbolIndexStore` 两条采集腿、`swiftSymbols`）、`SwiftThunkAnalysis`（`ThunkAddressSpace.address(forSymbolValue:)`、`MachOThunkEnvironment`）。测试新增 `ExecutableImageSymbolOffsetTests`（现场编一个主可执行文件和一个 dylib 做对照，都带 `-g`），`StandaloneFileThunkResolutionTests` 加一条可执行文件的用例。另有 `Scripts/run-rendering-ab-verification.py` 的归档 cache 目录候选（见「验证」）。
- **验证**：新测试在修复前确认失败。`ExecutableImageSymbolOffsetTests` 的可执行文件用例全红；dylib 用例里 STABS 两条红，`hiddenNames`（`internal static let`）打印成 `Address: 0x0`，`_symbolic` 表的偏移是 0；`swiftSymbols` 那条是把这一个文件单独换回旧代码后确认变红的；thunk 用例的两个字段打印成 `accessor function at …`。修复后全部通过。全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio-Ultra，Swift 6.4，`USING_LOCAL_DEPENDENCIES=1`）共 2168 个测试 / 412 个套件通过，原始退出码 0，比上一节多出的正好是新加的 8 个测试和 1 个套件，另有那条早已登记的 known issue（`SymbolicManglingIndexTests`）。渲染 A/B（基线是同一提交 `514bb4bd` 的分离检出，两侧预构建后 `--skip-build`）：92 对全部逐字节一致，覆盖 26.6 与 15.5 归档 cache、当前系统 27.0（进程内与 cache 文件）、iOS 15.5 / 16.4 / 17.5 / 18.5 / 26.5 模拟器 runtime；iOS 15.5 的 SwiftUI / WidgetKit 两侧同码失败，记为 SKIPPED，是既有现象。第一轮缺了 26.x 归档 cache 这条腿：脚本写死 `26.6.2`，而这台机器的归档卷上是 `26.6`。两台工作机一台是 `26.6.2`、一台是 `26.6`，常量此前已来回改过两次，所以同批把它改成每个槽位一组候选、哪个有用哪个（见 [SystemFrameworkRenderingVerification.md](SystemFrameworkRenderingVerification.md)），harness 自己的单元测试重跑通过，再单独补跑 `cache-26.6` 的 12 对。Mica 实测：主可执行文件 434 个、`MicaKit` 844 个不同地址全部等于 `nm -U` 的已定义符号地址，vtable 偏移注释从 0 条变为 188 条，原先指向 `__DATA_CONST` 指针槽的 120 个一致性成员现在指向各自的见证函数，IDA 抽查 15 处吻合。
- **关联文档**：[Modules/MachOSymbols.md](Modules/MachOSymbols.md)「规范化偏移的口径」与 STABS 两段、[AGENTS.md](../../AGENTS.md) 符号索引那一节新增的一条、[SystemFrameworkRenderingVerification.md](SystemFrameworkRenderingVerification.md)「跑之前先确认归档目录真的存在」。
- **对应版本**：0.22.0。

## 76. MachOObjCSection 下限抬到 0.8.108：`objc` 在 macOS 14.4–15.3.2 的 cache 上 SIGTRAP

- **时间段**：2026-10-03。
- **动机**：另一个会话报告 `swift-section objc interface` 在 macOS 14.4–15.3.2 的归档 cache 上没有任何输出就退出（rc=133，即 SIGTRAP），换哪个镜像都一样。根因在 MachOObjCSection：这些 cache 用指针格式的方法列表存协议方法，列表里的槽位存的是 slide info 编码而不是地址，读取时却直接拿原值当地址。14.4 起是 slide info v5，原值是「相对 cache 起点的偏移」，每页 fixup 链最后一个槽位减 `sharedRegionStart` 时下溢陷阱；更早的 v3 不崩，但协议方法全部丢名。修复、测试与逐版本数据都在 MachOObjCSection 0.8.108 及其实现说明里。
- **对本库的影响**：本库代码不动，只把 `Package.swift` 里 MachOObjCSection 的远程下限从 `0.8.106` 抬到 `0.8.108`。可见的变化有三处。一是 `objc` 子命令在旧 cache 上不再崩，协议方法也有了名字。二是 `--strip-protocol-conformance` 能剔掉 CoreFoundation 的 `NSCopying` 这类协议声明的成员：15.4 之后仍有少数协议是指针格式，以前读出来是空名。三是 15.8.1 及更早 cache 上的 `dump` / `interface` 多出 explicit selector 判定：`RawObjCProtocolSelectors` 把空 selector 记为「没读全」，这个判定此前一直被压住；修复后 15.0 上 AppKit 的 NSGradient 与 26.0 的输出一致。0.8.108 同时带出了 0.8.107 之后攒下的两项：标记渲染，以及 `stripProtocolConformance` 改为剔掉整条协议链的成员。
- **验证**：同一个 `next` 分别链接修复前、后的 MachOObjCSection 做对照。53 个归档 macOS 版本（11.0.1–27.0）上 `objc interface NSCoding` 全部正确；26.0 / 27.0 cache 上四个镜像和五个独立文件的 `objc dump` 修复前后逐字节一致；带修复的兄弟依赖下，`swift test --filter ObjC --skip IntegrationTests` 的 152 个测试全部通过。抬下限后，用 `git archive` 导出的干净副本、只用远程依赖构建，依赖解析到 MachOObjCSection 0.8.108，14.3.1 / 15.0 / 15.3.2 上的复现命令都正确返回 0。
- **关联文档**：MachOObjCSection 的实现说明 [DyldCachePointerSlotDecoding.md](https://github.com/MxIris-Reverse-Engineering/MachOObjCSection/blob/0.8.108/Documentations/Internal/DyldCachePointerSlotDecoding.md) 与 [0.8.108 changelog](https://github.com/MxIris-Reverse-Engineering/MachOObjCSection/blob/0.8.108/Changelogs/0.8.108.md)。
- **对应版本**：0.22.0。

## 77. SwiftSectionKit：swift-section 的功能抽成对外 product，CLI 只剩一层包装

- **时间段**：2026-10-03（单日）。
- **动机**：用户要「把 swift-section CLI 的功能抽出来，方便进行测试，CLI 层只是一层包装」。拆分前 `Tests/SwiftSectionCommandTests` 的 79 个测试没有一个调用过任何命令的 `run()`：逻辑直接写 stdout / stderr 和文件，中途抛 ArgumentParser 的 `ValidationError` / `ExitCode`，还把 `Date()` 与 `BundledVersion` 盖进输出，测不了。两套命令也已经各写各的：Swift 侧的 `snapshot` 早把 `FileHandle.standardOutput.write` 换成了 `fwrite`，0036 搬进来的 `objc` 子命令还在用它。
- **关键决策**（完整档提案，三轮澄清提问后定稿）：**① 对外发布的 product**（推荐的是仅包内可见、用 `package` 访问级别，用户选了对外），模块名 `SwiftSectionKit`，放新分组 `Sources/Commands/`。**② 范围是全部子命令**，含 `objc` 五个。**③ 输出逐字节保持**，只有两处有意偏差：写流统一走 `fwrite`；命令行拼写（模板名、JSON 配置文件、逗号列表、C type 替换串）在调用库之前解释，所以「参数错误先于打开二进制报出」。**④ 输出走注入的输出端** `SwiftSectionOutput`，产物、诊断、索引事件 handler 三路分开；`dump` 照旧边算边输出。**⑤ 公开 API 按用途建模**：互斥选项是 enum（`ABIDiffRequest.Report` 只能是 change list / summary / JSON / annotated interface 之一），flag 组合校验与原报错留在 CLI 的 `validate()`。**⑥ 诊断 = 级别 + 命令行原文**；哪一级写哪个流由 CLI 决定，`interface` 进度行与 `dump` 错误行写 stdout 这两个历史怪癖只留在包装层，修起来只改一处。**⑦ 库的错误不提 flag 名**，CLI 翻译回历史文案与退出码；退出码由 CLI 按库返回的结论决定；生成器名、版本与时间经 `SwiftSectionEnvironment` 注入，`Version.swift` 留在可执行文件里，CI 写死的路径不变。**⑧ MCP server 不在本次范围**，列为后续。实现中的细化：目的地携带路径字符串而不是 `URL`（诊断要逐字复述调用方的拼写，`URL` 会规整 `dir/`、展开 `~`）；偏差 2 实际多出三个边角，都是误用或两处写错的情形，记在提案里。
- **落地模块**：新增 `SwiftSectionKit`（`Output/`、`Environment/`、`Inputs/`、`Swift/`、`ObjC/`），`swift-section` 改为包装层（各命令只剩 flag、`validate()`、`makeRequest()` 与三五行 `run()`，新增 `Models/CommandLineSupport`、`Output/StandardStreamOutput`；删掉 `Utilities/` 下的加载器、配色与 `IgnoreCoding`，以及 `objc` 的 session、加载器与 `writeStandardErrorLine`）。新增测试目标 `SwiftSectionKitTests`，`SwiftSectionCommandTests` 加四个套件，全部进 CI 白名单。
- **验证**：新增与改动的测试 151 个通过；全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio-Ultra，Swift 6.4，`USING_LOCAL_DEPENDENCIES=1`）2240 个测试 / 422 个套件全部通过，原始退出码 0。渲染 A/B（两侧都是源码编出的 release 二进制，`--skip-build --skip-image-part`）：归档 cache 15.5 / 26.6 与 iOS 15.5 / 16.4 / 17.5 / 18.5 / 26.5 模拟器共 68 对逐字节一致，iOS 15.5 的 SwiftUI / WidgetKit 两侧同样以信号 5 退出，是既有现象。新旧二进制逐字节对比 93 条命令行：83 条一致，7 条只差并发索引带来的 stderr 行序（旧二进制自己连跑也不同，`--jobs 1` 后一致），3 条属偏差 2。偏差 1 实测：旧二进制 `objc dump --sections unions <fixture> 2>&-` 退出码 134，新的是 0。`SwiftSectionKit` 能为 iOS / tvOS / watchOS / visionOS 编译；顺带发现 Xcode 27 的 Swift Build 不接受包声明的 iOS 13.0 下限，是整个包的问题，未在此处理。
- **关联文档**：[0058-swift-section-kit](../Evolutions/0058-swift-section-kit.md)、[Modules/SwiftSectionKit.md](Modules/SwiftSectionKit.md)、调用方指南 [SwiftSectionKit.md](../SwiftSectionKit.md) / [SwiftSectionKit_zh.md](../SwiftSectionKit_zh.md)、[AGENTS.md](../../AGENTS.md) 里改 CLI 那一节新增的「可执行文件是包装层」。
- **对应版本**：0.22.0。发版说明要写新 product `SwiftSectionKit` 与两处行为偏差。

## 78. SwiftSectionKit：dump 与 objc dump 交出每个声明时附上种类与名字

- **时间段**：2026-10-04（单日）。
- **动机**：ReverseEngineeringToolbox 的 dump 服务改用 SwiftSectionKit，用户要求「不要自己重写 dump 逻辑」。它默认每个类型写一个文件（`NSView.h`、`NSView+Animation.h`，Swift 类型连同它的 conformance），可 `DumpRequest` / `ObjCDumpRequest` 交出的每个声明只是一块不带名字的 `.declarations`，宿主要按声明拆文件只能自己再建一遍索引。
- **关键决策**（轻量档提案，问过一轮）：**① 新增协议要求 `SwiftSectionOutput.write(_:declaring:)`**，扩展里的默认实现转给 `write(_:)`；不给 `SwiftSectionProduct` 加 case，那会让每个穷举 `switch` 它的宿主编不过。**② `DumpedDeclaration`**：`.swift(DumpSection, name: String?)` 或 `.objc(ObjCDeclarationKind, name: String)`，复用已有的两个 enum。**③ 名字只在 `.output` 目的地、声明 dump 成功之后才算**，算不出来置 `nil`、不报诊断，命令行一个字节都不多。**④ conformance 的名字取 `extension` 行的完整拼法**（`dumpedTypeName(isFull: true, …)`），不用公开的 `dumpTypeName`：后者按 interface-type 选项打印，会去掉文件级 private 类型的判别符，fixture 的 `AlphaProtocolWitness` 就会和它的 conformance 名字对不上（单点变异实测）。**⑤ 名字一律算、不加开关**：release 版 dump macOS 27 的 SwiftUICore 中位数慢 2.8%，不值得多一个必须与新方法配对打开的开关。
- **落地模块**：`SwiftSectionKit`（新增 `Output/DumpedDeclaration.swift`；`SwiftSectionOutput`、`DumpRequest`、`ObjCDumpRequest`）；`SwiftSectionKitTests` 新增 `DeclarationRecordingOutput` 与 8 个用例。
- **验证**：`SwiftSectionKitTests` 60 个、`SwiftSectionCommandTests` 99 个及三个源码扫描套件通过，原始退出码 0；新用例先红后绿。`git archive` 导出的 `next` 与本分支各编一个 release 版对照：`dump` libswiftObservation、SwiftUICore（8.5 MB，交替各三次），`objc dump` AppKit（5.9 MB），stdout 与 stderr 逐字节一致。没有跑全量 `swift test`。
- **关联文档**：[0059-dump-declaration-identity](../Evolutions/0059-dump-declaration-identity.md)、[Modules/SwiftSectionKit.md](Modules/SwiftSectionKit.md)「1. 输出端」、调用方指南 [SwiftSectionKit.md](../SwiftSectionKit.md) / [SwiftSectionKit_zh.md](../SwiftSectionKit_zh.md)。
- **对应版本**：0.22.0。发版说明要写：`dump` / `objc dump` 交出每个声明时附上种类与名字。

## 79. evolution 联合接口的 `@available` 生命周期标注：真属性作补充，位图注释保留

- **时间段**：2026-08-31 写成；2026-10-01 rebase 到 `next`；2026-10-05 落地。
- **动机**：用户希望在既有 ABI 演进事实的基础上，让 `evolution --interface` 直接产出编译器语法的 `@available` 标注，而不只有位图注释。
- **关键决策**：真属性作**补充**不作替换（前案否决的是「伪 @available 替代注解载体」，本案只在生命周期完整可表达时发语法合法真属性，位图注释继续承载 modified 与不可表达形状——两条否决理由均不复现）；不可表达即整条不发、注释兜底（宁缺勿假）；平台名从各输入 `LC_BUILD_VERSION` 推断，可以直接指定，推断失败响亮报错；默认配置输出逐字节不变。**落地时的实施偏差**：分支写在 SwiftSectionKit 之前，命令行那一半（平台推断与报错）原本写在 `EvolutionCommand` 里；落地时按 0058 的约定搬进库，`ABIEvolutionRequest.Report.annotatedInterface` 带上关联值 `availabilityAttributes`（`.none` / `.inferredPlatform` / `.platform(_:)`），推断失败抛 `AvailabilityPlatformInferenceError`，CLI 的 `--emit-available` / `--platform` 只做映射与错误译文。
- **落地模块**：`SwiftInterface`（`EvolutionMarking` 属性生成纯函数 + 图例第三行、`SwiftEvolutionInterfaceRenderer` 前插属性行、两个 builder 的 `availabilityAnnotationPlatform` 配置）、`SwiftSectionKit`（`ABIEvolutionRequest` 的 `AvailabilityAttributes`、平台推断、`AvailabilityPlatformInferenceError`）、`swift-section`（`EvolutionCommand` 的两个 flag 与组合校验，`CommandLineErrorTranslation` 的两条译文）。测试：`EvolutionMarkingTests`、`SwiftEvolutionInterfaceBuilderTests`、`ABIRequestTests`（不同平台的输入是现场改写了 `LC_BUILD_VERSION` 的 fixture 副本，测试辅助 `FixtureFiles.makeCopy(of:buildPlatform:in:)`）、`InterfaceAnnotationStyleTests`、`EvolutionCommandValidationTests`、`CommandRequestMappingTests`、`CommandLineErrorTranslationTests`。
- **验证**：定向套件全部通过（`SwiftSectionKitTests` 64 个、`SwiftSectionCommandTests` 103 个、evolution 渲染相关 49 个，原始退出码 0）；新用例经变异检验，三处故意改坏正好让对应的 3 个用例变红。全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio-Ultra，Swift 6.4，远端依赖）2268 个测试 / 422 个套件全部通过，原始退出码 0，只有早已登记的 `SymbolicManglingIndexTests` known issue。CLI 冒烟：现编三版 dylib，推断出 macOS、`introduced:` / `obsoleted:` 各落在对的声明上、`--platform` 覆盖生效、默认输出没有 `@available`；平台冲突与推不出平台都以退出码 64 报错。没有跑渲染 A/B：改动全在开关后面，默认输出由现有快照测试兜底。
- **关联文档**：[0060-evolution-interface-available-annotations](../Evolutions/0060-evolution-interface-available-annotations.md)（轻量档提案）、[TaskReports/2026-08-31-evolution-interface-available-annotations.md](TaskReports/2026-08-31-evolution-interface-available-annotations.md)、[Modules/SwiftInterface.md](Modules/SwiftInterface.md)「子系统 5」、[Modules/SwiftSectionKit.md](Modules/SwiftSectionKit.md)、使用指南 [SwiftSectionKit.md](../SwiftSectionKit.md) / [SwiftSectionKit_zh.md](../SwiftSectionKit_zh.md) 的「Errors / 错误」、插件 skill 第 7 节、README 的 evolution 一节。
- **对应版本**：0.22.0。发版说明要写：`evolution --interface --emit-available [--platform <名字>]`。

## 80. 测试用的 dyld shared cache 路径按版本取

- **时间段**：2026-10-05，后续于 2026-10-06、2026-10-21。
- **动机**：用户要「DyldSharedCachePath改成String Type Enum结构体，支持传递版本返回路径」，并「再加一个SwiftInterfaceBuilderTests加上Diff和Evolution版本」。原来每用一个归档 cache 都得给 enum 加一个 case、手写完整路径，evolution 的 IntegrationTests 还要另写一份与路径一一对应的版本标签数组。
- **关键决策**（轻量档提案，问过一轮）：**① 以 `String` 为原始值的结构体**，写法同 `SymbolicManglingReference.Kind`；原有 8 个 case 变成同名 `static let`，调用点不改。**② 版本函数只有 `macOS(_:)` / `iOS(_:)`**，按 `/Volumes/DyldSharedCaches/<平台>/<版本>/dyld_shared_cache_arm64e` 拼，不检查文件在不在；模拟器 runtime 的 cache 路径带 build 号，版本推不出，继续写死。**③ 三个 IntegrationTests 套件各加一个 `ArchivedDyldCacheTests`**，只填版本号；evolution 那个拿版本号当轴标签，并打开 `@available(macOS, …)` 输出。**④ 顺带发现的两处不改**（用户选「都先不动」）：`macOS_26_5_1` 指向的目录是空的，diff 套件里两处一跑就失败；`iOS_18_5` / `iOS_26_1` 指向没挂载的 `/Volumes/Generic`，全仓没有调用。
- **落地模块**：`MachOFixtureSupport`（`DyldSharedCachePath`）；`MachOTestingSupportTests` 新增 `DyldSharedCachePathTests`；`IntegrationTests` 的三个 `ArchivedDyldCacheTests` 与 `SwiftEvolutionInterfaceDumpTests` 两个辅助函数的 `availabilityAnnotationPlatform` 参数。
- **验证**：全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio-Ultra，Swift 6.4，远端依赖）2270 个测试 / 423 个套件全部通过，原始退出码 0，只有早已登记的 `SymbolicManglingIndexTests` known issue。IntegrationTests 只编译、不运行：新类编译通过、没有新警告，三个默认版本在卷上都有 cache 文件。
- **后续（同日）：`versionLabel`**：用户要 evolution 那边不再另写标签。`DyldSharedCachePath` 加 `versionLabel`，和路径一起在构造时给出：`macOS(_:)` / `iOS(_:)` 拿传入的版本当标签，其余常量直接写明（`current` 标为 `current`，标签不一定是系统版本，这是用户定的）；因此不再遵循 `RawRepresentable`。`MultiVersionDyldCacheImageTests` 删掉 `cacheLabels`，轴标签取 `versionLabel`，默认三个 cache 的标签与原来手写的相同。没有从 cache 文件解析版本：cache 头的 `osVersion` 不带补丁号（26.5.2 读出 26.5.0），macOS 11 的 cache 里是 0.0.0。验证：按用户要求只编译，全部测试目标（含 IntegrationTests）编译通过、没有新警告，没有运行测试。
- **后续（2026-10-06）：evolution 的归档套件铺满 macOS 11–27，没有 Swift 的版本跳过**：`SwiftEvolutionInterfaceBuilderTestSuite.ArchivedDyldCacheTests` 改列 `cacheVersions`（卷上 macOS 11.0.1 → 27.0 每个次版本一个 cache，共 51 个；11.0、12.0 只有 `11.0.1`、`12.0.1`），`cachePaths` 由它生成，镜像换成 SwiftUI（这两处是用户改的）。`MultiVersionDyldCacheImageTests` 跳过 cache 里没有该镜像、或镜像没有 `__swift5_*` 节的版本，不再报错：AppKit 在 macOS 14 之前把 Swift API 放在 `libswiftAppKit.dylib`，本体在 11.0.1–13.7 没有 Swift 节，不跳过时每个这样的版本都会以 error 级别写进四条提取失败。规模参考（`next` 的 debug 版 CLI 走同一条 `--interface` 路径，AppKit 51 个版本、28 路并行）：178 s，峰值内存 0.78 GB；同时打开的文件峰值 2749 个，其中 2214 个是本机 cache——MachOKit 的 `FullDyldCache.host` 每访问一次就重新打开、映射一遍本机 cache，而库里默认的依赖搜索路径每个版本都会访问它（未处理）。SwiftUI 51 个版本目前跑不完：测试第 140 秒在 13.5 上崩溃（崩溃前峰值 2.2 GB），读 Swift 类的 ObjC RO 数据时，MachOKit `DyldChainedFixupPointer._rebaseTargetRuntimeOffset` 里的 `UInt64` 减法下溢；CLI 路径同样会崩，崩在另一个旧版本上。根因是同一个 SwiftUI 构建出现在 13.5 和 13.6 两个 cache 里、按镜像的缓存撞 key，修复见第 81 节。只跑 14.4 → 27.0 的 23 个版本能跑完：CLI 用时 26 分钟，峰值 4.64 GB，出现在成员索引阶段，渲染阶段约 2.6–2.9 GB；照此推算 51 个版本的峰值在 6–8 GB。（成员索引阶段的峰值其实主要是读子 cache 时堆积的 autorelease 池，修掉之后 51 个版本以 4.86 GB 的峰值跑完，见第 82 节。）验证：只编译，全部测试目标（含 IntegrationTests）编译通过、没有新警告；按用户要求运行过一次 `evolutionInterfaceFile`（如上，崩溃），其余测试没有运行。
- **后续（2026-10-21）：macOS 11、12 的轴标签写成 `11.0`、`12.0`**：AppleDB 上下载不到 macOS 11.0、12.0 的镜像，只有 11.0.1、12.0.1，卷上这两个大版本的目录因此是 x.0.1；轴标签原先照抄目录名，`@available` 里会写出 `introduced: 12.0.1`。`ArchivedDyldCacheTests` 新加 `versionLabelsByCacheVersion`，给这两个目录另配大版本标签，与 SDK 的 `@available` 一致；`cacheVersions` 仍列目录名，`DyldSharedCachePath` 和其他套件不动。验证：只编译，全部测试目标（含 IntegrationTests）编译通过、改动的文件没有新警告，没有运行测试。
- **关联文档**：[0061-dyld-shared-cache-path-versions](../Evolutions/0061-dyld-shared-cache-path-versions.md)（轻量档提案）。
- **对应版本**：不进发布产物，只改测试支撑代码与测试。

## 81. 同一次构建出现在两个 dyld cache 里：按镜像的缓存不再串用

- **时间段**：2026-10-06（单日）。
- **动机**：用户把 `SwiftEvolutionInterfaceBuilderTestSuite.ArchivedDyldCacheTests` 换成 SwiftUI、铺满卷上 macOS 11.0.1 → 27.0 的 51 个归档 cache，测内存时测试进程第 140 秒 SIGTRAP，CLI 的 `evolution --interface` 同样会崩。崩溃点在 MachOKit `DyldChainedFixupPointer._rebaseTargetRuntimeOffset` 的 `unpacked -= preferedLoadAddress`，调用链是给成员补 ObjC 信息时读 Swift 类的 ObjC RO 数据（`ObjCMembers.table` → `ObjCClassMethodIndex.hierarchy` → MachOObjCSection `ObjCClass64.classROData` → `DyldCache.resolveOptionalRebase`）。
- **根因**：macOS 13.5 和 13.6 的 cache 里是同一个 SwiftUI 构建，`LC_UUID` 都是 `3694A102-…`，而 cache 里镜像的标识是 `uuidFile(install name, LC_UUID)`，两份成了同一个 `SharedCacheKey`，共用一切按镜像的缓存。先建好的那份类对象偏移（13.6 的 `JoinedViews` 在 `0x5bbea7e0`，13.5 的在 `0x5bbe27e0`）被拿到另一个 cache 里读，读到的位置（13.5 主 cache 文件 `0x59BEA800`）存的是整数 `0xa9`，slide info 按指针解出一个低于 shared region 起点的目标，无检查的减法下溢。复现回路：先对 13.6、再对 13.5 调 `ObjCClassMethodIndex.hierarchy`，0.25 秒、退出码 133，栈与原始崩溃逐帧相同。
- **以前修过吗**：这类撞键 2026-06-20 修过两次——`c4bc9c4a` 把裸路径改成路径加 `LC_BUILD_VERSION`（两个 cache 里的 SwiftUI 撞了），`32733775` 改为优先 `LC_UUID`（相邻系统版本 platform 与 SDK 相同）。两次都假设不同系统版本的二进制一定不同；这次是同一个二进制原样进了两个 cache。cache 镜像真正的身份是「哪个 cache 里的哪个镜像」。
- **关键决策**（问过一轮）：**① 修在身份的源头**：MachOKitExtensions 给 `MachOTargetIdentifier` 加 `.dyldCacheImage(path:uuid:cacheUUID:)`，`MachOFile.identifier` 对 cache 里的镜像带上主 cache 头部的 UUID——用主 cache 的，同一镜像无论只开主文件还是连子 cache 一起开都是同一个身份（13.5、27.0 实测）。`SharedCacheKey`、`ReadingContext` 的缓存范围、demangler 的记忆、node 驻留缓存都直接用这个身份，一处改全覆盖，本库除了 `SharedCacheKey` 给新 case 补一条只哈希两个 UUID 的快路径，不用动。公开枚举加 case 严格说会让穷举 `switch` 编不过，已知下游（MachOKitUI 只用 typealias、RuntimeViewer 没用到）都不受影响，用户定为发 1.1.0，MachOObjCSection 的 `from: "1.0.0"` 能接住，不用跟着发。**② MachOKit 不再 trap**：解 rebase 时对文件读出的值做的无检查运算一律改成算不出来就返回 nil——`_rebaseTargetRuntimeOffset` 的 arm64e、`._64`、`._32`、`._32_firmware` 四处减法，`arm64e_segmented` 的段下标与偏移算术，以及 `_resolveRebase` 里 v1 的减法与最后的加法。本库远程依赖固定在 MachOKit 0.52 线，所以从 0.52.103 拉分支发 0.52.104，再合进 fork 的 `next`。光改 MachOKit 不够：MachOObjCSection 拿到 nil 会退回槽里的原始值，原始值可能恰好高于 region 起点，变成一个错的偏移——所以根因必须在身份上修。
- **横向排查**：本库所有按镜像的缓存都经 `identifier`（`SharedCacheKey`、`MachOContext` 的范围、`DependencyClosure` 的去重）；唯一按路径做键的 `CacheImageResolver.entryPointAddressesByImagePath` 是每个 cache 一个实例，不会跨 cache。MachOObjCSection 没有全局的按镜像缓存。MachOKit 里同类的无检查运算只在这两个函数里（`DyldCacheLoaded` 那处读的是进程自己的 cache 头）。
- **落地模块**：MachOKitExtensions（`MachOTargetIdentifier.dyldCacheImage`、`DyldCacheImageIdentifierTests`）；MachOKit fork（`DyldChainedFixupPointer`、`_DyldCacheFileRepresentable`、`DyldChainedFixupPointerRebaseTargetTests`）；本库 `MachOCaches`（`SharedCacheKey` 快路径与 `SharedCacheKeyTests` 两条）、`SwiftInspectionTests/DyldCacheTwinImageTests`（归档 cache 不在时跳过）。
- **验证**：三个仓库都先红后绿——MachOKitExtensions 的身份测试在 1.0.0 上断言失败；MachOKit 的 6 条合成数据测试中 5 条在 0.52.103 上 SIGTRAP 或数组越界（另一条是对照）；本库两条在发版依赖（MachOKitExtensions 1.0.0、MachOKit 0.52.103）上一条记录偏移不对后崩溃、一条 SIGTRAP，用 `swift package edit` 换成两个修复分支后全绿。原始场景：修复后的 CLI 跑 SwiftUI 11.0.1 → 14.3 的 28 个版本，459 秒跑完、峰值 2.43 GB、日志 0 条 error（修复前同一批版本第 123 秒崩溃）。全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio-Ultra，远端依赖加两个 `package edit`）2275 个测试 / 424 个套件全部通过，原始退出码 0，只有早已登记的 `SymbolicManglingIndexTests` known issue；MachOKitExtensions 全套 11 个测试通过。
- **对应版本**：0.22.0。依赖下限已抬到 MachOKitExtensions 1.1.0 与 MachOKit 0.52.104（两者 2026-10-06 已发：1.1.0 快进推到 MachOKitExtensions 的 `main`；0.52.104 打在从 0.52.103 拉出的修复分支上，修复同时合进 fork 的 `next`，`main` 没动）。发版说明要写：同一次构建出现在两个 dyld cache 里时，按镜像的缓存不再串用（不再崩溃）。

## 82. 读 dyld cache 时子 cache 只建一次：evolution 的内存峰值与一半耗时

- **时间段**：2026-10-06（单日）。
- **动机**：第 81 节修掉崩溃后，SwiftUI 51 个版本的 `evolution --interface` 仍推算要 6–8 GB，超过用户定的 5 GB 上限（macOS 超内存不杀进程，只会吃满内存再走 swap）。用户要求先查怎么解决爆内存。
- **根因**：拆账用 SwiftUI 26.7 + 27.0 两个版本，在索引中途和渲染开始时各用 `heap` 抓一次。
  - 峰值 3.2 GB，索引中途堆里 1.18 GB 是 `@autoreleasepool content`。索引完 footprint 回落到 0.47 GB，其中 malloc 217 MB，即每个版本约 108 MB 常驻。
  - autorelease 来自读取。本库 `MachOFile+Readable.swift` 的每次读取都经过 MachOKitExtensions 的 `cacheAndFileOffset(for:)`。地址既不在镜像自己的文件、也不在主文件时（比如 `SymbolicDemangler` 读别的镜像的上下文描述符），它逐个子 cache 条目调用 MachOKit 的 `DyldSubCacheEntry.subcache(for:)`：
    - 经 `FullDyldCache` 打开的，这个调用每次都通过计算属性 `FullDyldCache.subCaches` 把全部子 cache 新建一遍，再挑出一个；
    - 只开了主文件的，每次都重新打开那个子文件。
  - 每个新 `DyldCache` 初始化时查一次 `FileHandleIdentityStore`（`NSMapTable` 弱表，`objectForKey:` 会 autorelease 一次）。本库按实例缓存的 `fileIO` 也因为实例是新的，每次都要 open 加 mmap。
  - 大栈执行器每个 job 外面包一个 autoreleasepool，而一个版本的整个索引是一个不挂起的 job，所以池要攒到索引结束才清。
  - 代价与子文件数的平方成正比。归档里 13.5 有 1 个子文件、15.5 有 2 个、26.7 有 12 个、27.0 约 80 个，所以几乎是 macOS 27 才有的问题。27.0 单版本索引中途就到 3.4 GB；成员索引阶段抽样 15 秒，63% 的 CPU 在 `cacheAndFileOffset` 里。
- **以前修过吗**：没有。逐条目的循环是本库 2025 年写的，2026-08 随抽包移进 MachOKitExtensions。上游 MachOKit 2025-11 让 `subcache(for:)` 改走 `FullDyldCache.subCaches`，省掉了重开文件，代价是每次重建全部子 cache；2026-07-25（21463c0）起每个 `DyldCache` 初始化都要做一次弱表查询。macOS 27 的 cache 拆成约 80 个文件后，问题才大到能看见。
- **关键决策**：
  - **① 修在 MachOKitExtensions，按它的提案 0001 做成 cached 视图**，性能改动不进 fork 的上游文件。`MachOFile` 的 cached 存储里放一张各子 cache 映射区间的表：查找是一次二分，落到的子 cache 每次都返回同一个实例。也考虑过直接调用 `FullDyldCache.cacheAndFileOffset(for:)`（MachOObjCSection 的读取就是这么做的），但它每次返回新实例，本库按实例缓存的文件映射照样每次重开。用户选了原方案。
  - **② 两种打开方式分开处理**：
    - 经 `FullDyldCache` 打开的，用 `_cachedFullCache` SPI 一次拿齐全部子 cache，共享 FullDyldCache 已经打开的文件。MachOKitExtensions 依赖的 MachOKit 下限因此抬到 0.52.0。
    - 只开主文件的，为读映射表把每个子文件打开一次再关掉，只留下查找真正落到的那些。否则 macOS 27 的 cache 每读一个镜像就要常驻 80 个文件。
  - **③ 表挂在 `MachOFile` 上，不挂在 cache 上**：子 cache 实例强引用它的 `FullDyldCache`，只开主文件时还强引用主 cache，挂在 cache 上会形成循环引用。
  - **④ 同类**：
    - 按名字找镜像（MachOKitExtensions 的 `DyldCache.machOFile(by:)`）是同一种逐条目循环，改为一次拿齐。
    - MachOObjCSection 的读取有自己的查找。经 FullDyldCache 打开时不受影响；只开主文件时是同一类问题，当时漏判了，见本节「后续」。
    - `FullDyldCache.host` 每访问一次重开 82 个文件（第 80 节）：51 个版本时同时开着 4,182 个本机 cache 文件。「后续」里改为进程内只开一次。
- **落地模块**：MachOKitExtensions（`DyldCacheSubCacheTable`、`MachOCached.subCacheTable`、`DyldCache.subCacheFiles`、`DyldCacheSubCacheLookupTests`）。本库只抬依赖下限。
- **验证**：
  - **新测试先红后绿**：MachOKitExtensions 加了两条测试，各在两种打开方式下跑。「同一地址查两次拿到同一个实例」在 1.1.0 上两种方式都失败，修复后通过；「查到的文件与偏移等于 `FullDyldCache` 自己的映射结果」是对照，修复前后都通过。全套 13 个测试通过。
  - **两个版本**：同一个 debug 版 CLI（`next` 同源，MachOKit 0.52.104），SwiftUI 26.7 + 27.0。
    - 耗时 376 s → 198 s，峰值 3.2 GB → 427 MB。
    - 渲染时 malloc 217 MB → 219 MB，常驻不变；autorelease 池 1.18 GB → 20 KB。
    - 输出 118,970 行，逐字节相同。
    - 同一阶段打开的文件：27.0 从 198 个到 212 个，26.7 从 33 个到 35 个。
  - **51 个版本**（11.0.1 → 27.0，`--interface --emit-available`，默认 28 路并行）：39 分钟跑完，峰值 4.86 GB，日志 0 条 error，输出 29.9 万行。
    - 成员索引结束时约 4.32 GB，平均每个版本约 84 MB 常驻。
    - 峰值出现在之后的快照加 lineage 矩阵阶段，51 份快照与 51 个索引同时在内存里，约多出 0.55 GB。
    - 渲染阶段回落到 4.31–4.41 GB。
  - **全量测试**：`swift test --skip IntegrationTests`（JHs-Mac-Studio-Ultra，远端依赖，MachOKitExtensions 用 `swift package edit` 指向修复分支）：20 个测试产物共 2,274 个测试、424 个套件全部通过，原始退出码 0，只有早已登记的 `SymbolicManglingIndexTests` known issue。测试名单与第 81 节那次逐条相同。第 81 节写的 2,275 是当时数法不同。
- **还剩什么**：51 个版本离 5 GB 只剩约 250 MB。结构性的上限是 evolution 的渲染要求所有版本的索引一直留到最后，这部分随版本数线性增长。要真正留出余量，需要把渲染改成从新到旧逐版本合并、渲染完就释放，属于架构改动，要走提案，待用户决定。
- **后续（同日）：集成测试本身仍超 5 GB，再修四处**
  - **现象**：用户要求跑 `SwiftEvolutionInterfaceBuilderTestSuite.ArchivedDyldCacheTests.evolutionInterfaceFile`（51 个 SwiftUI 版本，当时用只开主文件的 `DyldCache(path:)` 打开）。第 8 分钟 5,138 MB，被看门狗杀掉，比同样 51 个版本的 CLI 高。
  - **诊断**：4.0 GB 那一刻的构成：
    - malloc 3.5 GB；
    - 页表 445 MB，4.5 GB 时已到 847 MB；
    - 映射文件 4,453 段：本机 cache 2,706 段（33 份 × 82 个文件），14.4 的 `.01` 一个文件 250 段，14.5、14.6 各 247 段。
  - **原因**：
    - MachOObjCSection 的读取有自己的一份 `cacheAndFileOffset`。只开主文件时，每次跨文件读都现开一次子 cache，再按新实例另映射一份文件。
    - 它的 `FileHandleHolder` 和 MachOKit 的 `FileHandleIdentityStore` 都是弱键强值的 `NSMapTable`，键释放后值要等表扩容才清，于是这些映射一直留着。
    - 原先以为是 autorelease 让文件开着，复现测试证明 MachOKit 自己的句柄会立即关闭，留下来的是标识对象和以它为键的映射。
  - **看门狗失效一次**：进程映射膨胀后，`footprint` 自己卡了 9 分钟，看门狗没能杀掉进程，是手动杀的。当时 RSS 显示 149 GB，大部分是重复映射重复计数，系统没有用到 swap。之后改用 `top` 读数。
  - **修复**（用户选了全部四项，都先红后绿）：
    1. **MachOObjCSection 0.8.109**：删掉自己的三个查找函数，改用 MachOKitExtensions 1.1.1 的；`FileHandleHolder` 在有 ObjC 运行时的平台上改为关联对象。`DyldCacheSubCacheReadTests` 两条。
    2. **MachOKit 0.52.105**：fork 从 0.52.104 拉修复分支，已合进 fork 的 `next`。标识对象改为挂在文件句柄上的关联对象。`FileHandleIdentityLifetimeTests` 一条红绿、一条对照。这处修复主要服务本库与 MachOObjCSection 的需求，只留在 fork 里，不提给上游。
    3. **MachOKitExtensions 1.1.2**：加 `FullDyldCache.cachedHost`，进程内只打开一次。本库 `FileDependencyLocator` 与 `MachOSource` 改用它。`FileDependencyLocatorTests.locatorsShareOneOpeningOfTheSystemCache` 一条。
    4. **测试支撑**：`MultiVersionDyldCacheImageTests` 改用 `FullDyldCache` 打开，和 CLI 一致。
  - **验证**：
    - 集成测试 `evolutionInterfaceFile` 通过，用时 2,416 秒，峰值 4,456 MB，出现在快照加 lineage 矩阵阶段；渲染阶段 3.8–4.0 GB；打开的文件不超过 718 个。输出与上面 CLI 跑 51 个版本的结果逐字节相同，只多了测试自己追加的那行 `ABI-breaking` 结论。
    - 全量 `swift test --skip IntegrationTests`：2,275 个测试、424 个套件，只有一条失败：`Arm64eSignedVWTPointerTests` 的探针子进程报 `slotCarriesTagBits=0`。它单独重跑三次都通过，探针也不依赖这次改动的代码，判为偶发。另有早已登记的 `SymbolicManglingIndexTests` known issue。
- **对应版本**：0.22.0。依赖下限：MachOKit 0.52.105、MachOKitExtensions 1.1.2、MachOObjCSection 0.8.109。

## 83. MachOKit 依赖统一为 `from: "0.54.101"`

- **时间段**：2026-10-07（单日）。
- **动机**：用户先要 MachOKit fork 合并上游 0.54.0 并发 0.54.100，随后要求「MachOKit依赖全部改成 from: "0.54.100"」。范围定为本库这条依赖链上的三个库：本库、MachOObjCSection、MachOKitExtensions。只推送、不单独发版；下游的 App 与工具（RuntimeViewer、MachOKitUI、swift-decompiler 等）仍按 0.22.0 发版后的迁移计划处理。本库原来写的是 `"0.52.105" ..< "0.53.0"`，上限是 `8e3a49aa` 为防 fork 在次版本里删公开 API 而设；按用户要求改成只有下限的 `from:` 之后，fork 的次版本升级不再被这里挡住，删 API 的风险由升级时的全量测试与渲染 A/B 兜住。
- **fork 这边**：上游 0.54.0 合进 fork 的 `next`，没有冲突。上游这一版收下了 fork 之前提的三个修复（p-x9/MachOKit#330–#332），合并后 fork 相对上游只剩 swift-crypto / swift-asn1 的版本范围、0.52.104 与 0.52.105 两个修复，以及 Xcode scheme。0.52.105 那处（文件句柄的标识随句柄释放）主要服务本库与 MachOObjCSection，按用户决定只留在 fork，不提上游。
- **A/B 查出的回归**：第一轮 A/B 的基线是 `next` @ `91b6c206`（MachOKit 0.52.105），候选只把 MachOKit 换成 0.54.100，两侧共用同一份 `Package.resolved`。96 对里 92 对一致，剩下 4 对是候选侧 SIGTRAP：iOS 15.5 模拟器的 SwiftUI、WidgetKit，dump 与 interface 各一对。
  - 崩在 MachOKit `MachOFile.ExportTrie.init` 对 `_readLinkEditData(...)` 结果的强制解包。调用方是 `ObjCAncestorResolver.classObject(named:)`：沿 ObjC 父类链找类时，它会读依赖闭包里每个镜像的导出表。
  - 根因是上游 0.53.0 的 `7adae68` 给 link-edit 读取加了一条检查：读取起点不能早于 `__LINKEDIT`。iOS 15.5 模拟器的 `UIKit` 是只转发 `UIKitCore` 的外壳，`LC_DYLD_INFO_ONLY` 的 `export_off` 与 `export_size` 都是 0；起点 0 过不了检查，读取返回 nil，强制解包就 trap。0.52.105 在这里返回的是一张空表。
  - 凡是用 `LC_DYLD_INFO` 又没有导出符号的镜像都会触发，与具体框架无关。本库读导出表的 4 处（`ObjCAncestorResolver`、`DependencyImageResolver`、`MachOThunkEnvironment`、`PropertyWrapperTypeCatalog`）都是 `exportTrie?.…` 的写法，MachOKit 改成返回 nil 后会自然退回别的查法。
  - 本库全量测试没有抓到它：fixture 与测试用的镜像都没有这种形状，只有 A/B 的旧模拟器 runtime 那条腿覆盖到了。
- **修法**（用户选）：上游已在 `17ff04e`（p-x9/MachOKit#337，2026-10-03 合入上游 `main`，尚未进上游正式版）把导出表、函数起始表与符号表这几处读取改成读不到就返回 nil。把它单独挑进 fork，配一条回归测试 `ExportTrieWithoutExportsTests`：照 `UIKit` 的形状合成一个镜像，没有这个修复时 trap。然后发 fork 0.54.101，三个库的下限都改成 `from: "0.54.101"`；MachOKitExtensions 与 MachOObjCSection 先按 0.54.100 推送过一次，随后各追加一个提交。横向排查：挑入后 fork 里不再有对 link-edit 读取结果的强制解包。
- **0.53 起 fork 不再在 `MachOFile` 里缓存 chained fixups**（`7426642`，这部分缓存搬进了 MachOKitExtensions 的 cached view）。本库的 rebase / bind 查询都经 `context.bindRebaseResolver`，走的是 MachOKitExtensions 的缓存版本，所以不受影响，A/B 的耗时也印证了这一点（见下）。
- **落地**：本库 `Package.swift`；MachOKitExtensions `main`（`795fd47` 改为 0.54.100，`156f54a` 改为 0.54.101）；MachOObjCSection `next`（`81972ff`、`a35e763`，连同 `Package.resolved`）；MachOKit fork 的 `next` 与 `main`（`a8723af` 合并上游 0.54.0，`ecae5d1` 挑入上游修复与回归测试），tag 0.54.100、0.54.101。
- **验证**：
  - fork：MachOKit 全部 192 个测试，失败的仍是合并前就有的 5 个环境问题（3 个 `ArchiveFileTests`、2 个 `testDylibsPreBuildLoaderSet`；`AotCachePrintTests` 在本机会崩，照旧跳过）。新测试先红（signal 5，与 A/B 的崩溃同一行）后绿。两次推送 `main` 的 CI 都通过。
  - MachOKitExtensions 15 个测试、MachOObjCSection 161 个测试（`--skip MachOObjCSectionTests`）在远端 0.54.101 上全部通过。
  - 本库：全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio-Ultra，远端依赖）在 0.54.100 与 0.54.101 上各跑一次，都是 2,275 个测试、424 个套件全部通过，原始退出码 0，只有早已登记的 `SymbolicManglingIndexTests` known issue。第二轮 A/B（候选换成 0.54.101）96 对全部逐字节一致。耗时：第一轮两侧同时现跑，68 个两侧都成功的渲染合计基线 1,512 秒、候选 1,503 秒，没有变慢。
- **对应版本**：0.22.0。发版说明要写：MachOKit 依赖从 `"0.52.105" ..< "0.53.0"` 改为 `from: "0.54.101"`，随之带上上游 0.53.0 与 0.54.0 的全部改动。

## 84. 从 dyld cache 读出的镜像在自己的 cache 里找依赖

- **时间段**：2026-10-07 至 10-08。
- **动机**：用户对比新旧两版 SwiftUICore 的 dump，看到 `LinkDestination.Configuration.url` 的大小从 16 变成 24，以为 24 不对（REPL 里 `MemoryLayout<URL>.size` 是 16）。查下来 24 才是对的：iOS 18.5 / macOS 15.5 的 Foundation 里 `URL` 有 `_url: NSURL`、`_parseInfo`、`_baseParseInfo` 三个字段，共 24 字节；REPL 量的是本机 macOS 27 的 Foundation，`URL` 从 macOS 26 起改成了一个 `any _URLProtocol & AnyObject`，16 字节。旧 dump 是 0.19.0 或更早的版本生成的，那时 `dump` 做布局时不理会 `--dependency-search-path`，一律用宿主 cache。但顺带查出一个真问题：用 `--dyld-shared-cache` 读归档的 macOS 15.5 cache 里的 SwiftUICore、又不给搜索路径时，依赖仍然去宿主 cache 找，`URL` 被算成 16（0.21.0 与 `next` 都如此）。
- **修法**：`DependencyClosure(root: MachOFile, …)` 是全库唯一构建 `FileDependencyLocator` 的地方（静态布局、ObjC 祖先、thunk 读取器、property wrapper 目录、interface 依赖、索引器都经过它），在这里让 root 所在的 cache 排在所有搜索路径前面，与 dyld 的行为一致。root 经 `FullDyldCache` 打开时直接交出那个实例（`FileDependencyLocator(rootDyldCache:)`），不重新打开；搜索路径里再点名同一个 cache 文件、或 root 本就来自 `FullDyldCache.cachedHost` 时不重复加入。root 只经单个 cache 文件打开时，把主 cache 文件当第一条 `.dyldSharedCache` 路径。不用 `root.fullCache`：它第一次被读时才打开并写回 `MachOFile`，无锁，而同一个 root 的闭包会在多个线程上构建。判为 bug 修复而非新功能：`DependencySearchPathUsage` 的注释早已写明意图是「按点名的 cache 的系统布局，而不是宿主的」，没给路径时违背了它。
- **落地**：`Sources/MachO/MachODependencies/`（`DependencyClosure.swift`、`FileDependencyLocator.swift`）；CLI `--dependency-search-path` 的帮助文字、`AgentPlugins` 的 skill、AGENTS.md 同步说明 cache 里的镜像不需要搜索路径；[Modules/MachODependencies.md](Modules/MachODependencies.md) §3 记规则与线程安全的理由，[StaticLayoutDependencyClosure.md](StaticLayoutDependencyClosure.md) 加指针。
- **验证**：`CacheRootDependencyClosureTests`（按 `LC_UUID` 认出闭包找到的是 15.5 的 Foundation，两种打开方式各一例；点名同一个 cache 时用的是 root 来自的实例）与 `CacheRootDependencyLayoutTests`（`Foundation.URL` 是 24 字节），修复前 3 例全红、修复后全绿，没有归档 15.5 cache 时跳过。全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio-Ultra，远端依赖）2,279 个测试通过，原始退出码 0，只有早已登记的 `SymbolicManglingIndexTests` known issue。CLI 端到端：15.5 cache 的 SwiftUICore 不带搜索路径，`url` 为 24、`isSensitive` 在 `0x18`。渲染 A/B（基线 `next` @ `433f1421`，候选为本节的修复加上同期的「模拟器框架里绑定到自己的 ObjC 类」修复（第 85 节），两侧共用一份 `Package.resolved`）：cache 两条腿 24 对里只有两对 interface 不同，都是 property wrapper 的识别——候选按镜像自己 cache 里的 SwiftUICore 判断。15.5 腿上基线把 `IdentityLink` 当成 wrapper（宿主 macOS 27 的同名类型才是，15.5 的 `IdentityLink` 在 SwiftUI 里，只有一个 `_value` 字段），又没认出 15.5 SwiftUICore 里确为 `@propertyWrapper` 的 `AtomicBox`；26.6 腿上候选多认出 4 处 `AtomicBox`。都是候选对。dump 不带布局注释，所以 `URL` 的变化不在 A/B 里，由上面的测试与 CLI 端到端覆盖。
- **对应版本**：0.22.0。发版说明要写：从 dyld cache 读出的镜像改为先在自己的 cache 里找依赖，归档 cache 的布局注释会随之改变（按那个系统自己的框架计算）。

## 85. 模拟器框架里绑定到自己的 ObjC 类

- **时间段**：2026-10-07 至 10-08。
- **动机**：用户对比新旧两版 iOS 18.5 模拟器 SwiftUI 的 dump，`PlatformDocument: UIDocument` 的字段偏移从 `0xc8` 变成了 `unknown (Objective-C ancestor UIDocument unresolved)`，整份 dump 有 392 处。旧 dump 是 0.19.0 或更早的版本生成的：那时布局不理会 `--dependency-search-path`，从宿主 cache 的 Mac Catalyst 版 UIKitCore 读到了 `UIDocument`；0.20.0 起改读模拟器 runtime 里的 UIKitCore 文件，就读不到了（0.21.0 与 `next` 都如此）。
- **根因**：模拟器 runtime 的框架用 `-interposable` 链接，导出的 ObjC 类在 `__objc_classlist`、`isa`、`superclass`、category 的 `cls` 与 ivar offset 指针里都以 bind 指向本镜像自己的导出符号（`dyld_info -fixups` 里的 `bind <this-image>/_OBJC_CLASS_$_UIDocument`）。UIKitCore 的 classlist 5,017 项里 1,586 项是这种 self-bind，iOS 16.4 到 26.5 的模拟器都有；libobjc 的 `NSObject`、ActivityKit 与 WidgetKit 自己的类也是。MachOObjCSection 只解 rebase，这些类要么丢、要么读错。`UIDocument` 的 `class_ro_t.instanceSize` 实为 `0xc4`，按 8 对齐即 `0xc8`，旧值是对的。之前记录的「模拟器文件约六分之一的类读不出」就是它。
- **修法**（用户要求修）：读取在 MachOObjCSection，按两种 fixup 格式解 self-bind 的查询放在 MachOKitExtensions（新增 `resolveSelfBind(fileOffset:)`，旧格式的 bind 索引补记 library ordinal 与 addend）。MachOObjCSection 的指针解码遇到 self-bind 解到导出符号、遇到指向别的镜像的 bind 返回 nil、空槽返回 nil；读类、metaclass、父类、category 的类与 ivar offset 时不再先判 `isBind` 或槽位原值。同一类问题顺带修掉：旧 `LC_DYLD_INFO` 文件的 bind 槽原值是 0，曾被当成文件偏移 0 去读 Mach-O header；MachOObjCSection 的 bind 名字查询只认 chained fixups。后者修好后，本库 `ObjCImplementationClassIndex` 里补这道名字的两段代码（`superclassLocation(of:)`、`targetClassName(of:)`）就多余了，删掉，由原有的 `LegacyDyldInfoBindTests` 与 `ObjCMemberRecoveryTests` 的旧格式用例验证。横向排查：本库自己的 Swift 指针与 thunk 读取路径在这三个模拟器框架里没有遇到 self-bind（SwiftUI 30 个、SwiftUICore 34 个、UIKitCore 的全部 self-bind 都是 `_OBJC_CLASS_$_` / `_OBJC_METACLASS_$_`），只经 MachOObjCSection 受影响。实现说明在 MachOObjCSection 的 `Documentations/Internal/SelfBindPointerSlots.md`，本库 [ObjCMemberRecovery.md](ObjCMemberRecovery.md) 同步。
- **落地**：MachOKitExtensions 1.2.0（`resolveSelfBind(fileOffset:)`、`cached.exportTrie`，`main` 39bdf74）与 MachOObjCSection 0.8.110（`next` / `main` ea14b1d）已发版；本库把 MachOObjCSection 的下限抬到 0.8.110（它要求 MachOKitExtensions 1.2.0），删 `ObjCImplementationClassIndex` 的两段补丁。
- **验证**：
  - MachOObjCSection：`SelfBindPointerSlotTests` 测试时用 `-interposable` 编一个小 dylib，chained fixups 与旧格式各一份，7 个测试 14 例修复前全红、修复后全绿；另有 iOS 18.5 模拟器 UIKitCore 的 `UIDocument` instance size 为 `0xc4`。全量（`--skip MachOObjCSectionTests`）通过。MachOKitExtensions：`SelfBindResolutionTests` 4 个测试两种格式，全量 19 个通过。
  - 本库：`SimulatorRuntimeObjCAncestorLayoutTests` 钉住 iOS 18.5 SwiftUI 的 `PlatformDocument` 第一个字段在 `0xc8`，用已发布的 MachOObjCSection 0.8.109 为红、用修复后为绿（没有该模拟器 runtime 时跳过）。全量 `swift test --skip IntegrationTests` 2,277 个测试通过，原始退出码 0，只有早已登记的 `SymbolicManglingIndexTests` known issue。CLI 端到端：用户原命令下 SwiftUI 的 `unresolved` 从 392 处降到 0。
  - 渲染 A/B（基线 `next` @ `433f1421`，候选为本节加上第 84 节，两侧共用一份 `Package.resolved`，候选的 MachOObjCSection 与 MachOKitExtensions 用 `swift package edit` 指向修复分支）：96 对里 70 对逐字节一致，进程内 24 对、iOS 15.5 模拟器 6 对全部一致；cache 两对的差异见第 84 节。其余 24 对在 iOS 16.4 / 17.5 / 18.5 / 26.5 模拟器腿上，逐行归类都是类读得到以后的结果：481 行新的 `// ObjC ancestor chain:`、321 条 `// overrides -[…]`、235 行带 `override` 的声明（`init()` → `override init()`，`PlatformDocument` 的 `init(fileURL:)` 由 `@objc` 改判为覆写 `UIDocument`），空 body 的 UIKit 子类多出祖先链注释，3 个改了 ObjC 运行时名的类认出了 `@objc(CHKWidgetEnvironment)` 这类类名，`final var debugDescription` 这类覆写 `NSObject` 的成员去掉了 `final`。新增 7 个显式 selector 判定：`_nsAttributedSubstringFromRange:` 只出现在 SwiftUI 自己的二进制里，判得对；另外 6 个 `_accessibility…`（如 `_accessibilityIsFirstSiblingForType:`）由私有框架 UIAccessibility 的 `NSObject (UIAccessibilityElementTraversal)` 等 category 声明，SwiftUI 不链接它（运行时由辅助功能 bundle 加载），落在已登记的「闭包够不到的镜像里的 category 不可见」边界上——以前这些链在 libobjc 的 `NSObject` 就断了、按 fail closed 不判，现在链走得通才露出来。离线分不出 SwiftUI 源码是写了显式 `@objc(…)` 还是覆写了头文件里的声明。抽两对候选输出原样重跑，逐字节一致。
- **对应版本**：0.22.0。依赖下限：MachOObjCSection 0.8.110（随之 MachOKitExtensions 1.2.0）。发版说明要写：iOS 26 及更早模拟器 runtime 的框架里，导出的 ObjC 类（含 UIKit 的 `UIView` / `UIDocument`、libobjc 的 `NSObject`）现在都读得到，Swift 子类的字段偏移、`override`、ObjC 祖先链与自定义 ObjC 类名随之出现。

## 86. 0.22.0 发版

- **时间段**：2026-10-08（单日）。
- **动机**：用户指示「把 next 当前提交合并到 main 发一个新版本」。自 0.21.0 以来 `next` 多了 82 个提交：第 68–85 节的工作，其中第 70–79、81–85 节进入发布产物。
- **关键决策**：**① 不做发版审查**：各批工作合入时都跑过全量测试，涉及渲染的批次跑过渲染 A/B；这次只在只含远端依赖的干净副本上重新验证一遍。**② 提案不用再取号**：0055–0061 合入时已取号并标为 Implemented；未开工的 `draft-static-layout-through-accessor-thunks` 继续留作草稿。**③ Changelog 改用一句话一条的写法**（按 `write-release-notes` skill，只写用户看得到的变化，不写原因、实现、提案编号与链接）。用户同批把 0.20.0 与 0.21.0 的 Changelog 也改写成同样写法，单独提交。0.22.0 共 2,349 字符，超出普通版本 1,500 的预算：这一版带新 product `SwiftSectionKit`、0057 的一批废弃与三处行为变化、五个依赖下限变化。**④ 废弃写进 Breaking**：传 `machO` 与指针的读取接口在 0.22.0 只是废弃（照常编译、多一条警告），0.23.0 删除；调用方迟早要改，所以与三处行为变化、`NamedDumpable` / `ConformedDumpable` 的 requirement 变化、`ResilientWitness` 的改名一起放在最前。**⑤ 构建脚本同批发出**：用户的 `build-executable-product.sh` 改动（Swift 6.4 的 Swift Build 一次编出 universal、6.3 及更早的原生引擎分架构编再 `lipo`）单独提交。`release.yml` 不调用这个脚本，发版产物不受它影响；本批没有运行它。**⑥ 版本号**：`Version.swift`、两个 `plugin.json` 改为 0.22.0，README 的安装示例同步；`--emit-available` / `--platform` 在 0060 合入时已写进插件 skill，skill 这次不用改。
- **落地模块**：`Sources/Executables/swift-section/Version.swift`、`AgentPlugins/swift-section/`（两个 `plugin.json`）、`Changelogs/0.20.0.md`、`Changelogs/0.21.0.md`、`Changelogs/0.22.0.md`、`build-executable-product.sh`、`README.md`、本账本（第 69–85 节的「对应版本」改为 0.22.0，新增本节）。
- **验证**：`next` @ `5c8a551f` 经 `git archive` 导出到外置卷上的干净副本，新鲜 scratch，依赖全部从远端解析（MachOKit 0.54.101、MachOKitExtensions 1.2.0、MachOObjCSection 0.8.110、swift-demangling 0.7.1、swift-semantic-string 0.4.0、swift-capstone 6.0.1），工具链为 Xcode 26.6，fixture 链主 checkout 的那份（SDK 26.5 编出）。全量 `swift test --skip IntegrationTests` 共 2279 个测试 / 427 个套件，原始退出码 0；唯一的 known issue 是 `SymbolicManglingIndexTests` 里局部类型的那一条 `withKnownIssue`。release 构建（`swift-section`）Xcode 26.6 的 x86_64 与 arm64 都是 0 warning，两个二进制都能运行。Claude Code 的 `claude plugin validate`（marketplace 加 `--strict`）通过；本机 Codex 的 `plugin-creator` skill 已不带 `validate_plugin.py`，只确认了 Codex 清单能解析、自 0.21.0 起只改了版本号。
- **关联文档**：[Changelogs/0.22.0.md](../../Changelogs/0.22.0.md)。
- **对应版本**：0.22.0。

## 87. 局部类型的名字：找回函数与闭包上下文

- **时间段**：2026-10-10 — 2026-10-11。
- **动机**：RuntimeViewer 会话在 macOS 27.2 的 SwiftUI 侧边栏里看到一行孤立的 Ex（`IndexWrappingVisitor in IndexingWrappingGenerator #1 in closure #1 … in AccessibilityRotorInfo.readEntryList(…)`），追下去是函数、闭包里声明的局部类型名字全错：`TableDataSource` 的 7 个 `Visitor` 在 interface 里只剩 1 个、重复 6 遍；private 函数里的局部类型被伪造成 private 类型；成员符号用真名记录，对不上错的名字，成员静默丢失。会话把调查结果转交过来，用户让这边接手修。这个问题 2026-09-24 已经记在 roadmap `2026-09-24-local-type-context-names` 里，当时只登记、没修。
- **关键决策**：
  - 匿名上下文的名字有三个来源，依次试：描述符自带的名字（只有 debug 构建写）、匿名描述符的 `$s<上下文>MXX` 符号（没剥本地符号的镜像，例如 cache 里的 SwiftUI）、`_symbolic` 符号（剥了本地符号的 AppKit 也还留着）。局部类型取到名字后，名字里的函数、闭包整体代替那串匿名上下文。
  - private discriminator 只从被包着的类型自己的名字取，不再用 `first(of: .privateDeclName)` 从外围函数借。
  - 三处都没有时，照 runtime 和 Remote Mirror 的做法用匿名上下文的地址起名：`Holder.(Visitor in $1a2b3c)`（用户选择）。地址口径与 dump 的成员地址相同，所以文件和进程内读出同一个名字。
  - 局部类型照旧挂在外层类型下（用户选择）。interface 里声明前加一行注释写出所在函数，参数、字段这些类型位置印短名，conformance 的 extension 头印编译器全名（用户选择）。
  - debug 构建也修了：`be2f186e`（2025-05）把匿名上下文改成直接丢掉之后，采用名字只在外围函数恰好是 private 时才接得上函数。`.opaqueType` 分支是同一个原因，一起改成按描述符判断。
  - 横向排查：`NodeTypeNaming` 的限定名（静态布局引擎、ObjC 那边按它建索引）对局部类型退化成光秃秃的短名，光改解名器的话 `Holder` 里十个局部类型的键全是 `"Holder"`，比修复前还糟，一起改成带上声明它的函数和 `#序号`。
  - ABI snapshot `formatVersion` 6 → 7：snapshot 记录全部类型、按名字的 mangling 作键，旧基线会把每个局部类型报成删掉再加上，删掉类型算破坏性变更。
  - 名字对上之后暴露出五处整树搜索，一起修掉：成员节点的第一个子节点是上下文，witness 还把 conformance 排在 requirement 前面，前序搜索先碰到局部类型的外层声明。A/B 的 iOS 26.5 模拟器腿里，SwiftUICore 的局部类型 conformance 少了 `_rawHashValue`、`_updateDefault`、`CodingKeys` 的初始化器：基线名字对不上，witness 符号匹配不到，反而退回按 requirement 打印出了全部成员。conformance 成员改按 witness 的 requirement（`memberSubtree`）分类、去重；主体里合成成员的去重、`@dynamicMemberLookup` 推断、匿名参数的 `_` 标签、访问器种类（getter 里的局部类型，`static` 存储属性被印成计算属性）改读成员自己的节点。`final` 恢复的 `Tq` 兜底、上游 `DemanglingNode.identifier`、变量的代表节点是同类但不修，登记 [ReviewAdjudications A60](ReviewAdjudications.md)。
- **公开 API 与行为变化**（写进下个版本的发版说明）：新增 `LocalTypeNaming` 与 `Node.localTypeNaming` / `NodeReference.localTypeNaming`。行为：局部类型的名字从 `Holder.Visitor` 变成 `Visitor #1 in Holder.countValues()`，没有来源时是 `Holder.(Visitor in $1a2b3c)`；dump、interface、`TypeName` 都跟着变；同一类型里同名的局部类型不再合并；它们的成员挂回来了；ABI snapshot 格式升到 7，旧基线要重新生成。
- **落地模块**：SwiftInspection（`SymbolicDemangler`、`AnonymousContextNameIndex`（原 `AnonymousContextPrivateDiscriminatorIndex`）、`LocalTypeNaming`、`NodeTypeNaming`）、SwiftDeclaration（`DemanglingNode+MemberSubtree`、`DemanglingNode+AccessorKind`、`MemberSymbolBucketing`、`DefinitionBuilder`、`TypeDefinition+SynthesizedMembers`）、SwiftAttributeInference（`TypeAttributeInferrer`）、SwiftDeclarationRendering（`RuntimeTypeNameDemangling`）、SwiftPrinting（`TypeNodePrintable`、`FunctionTypeNodePrintable`、`SwiftDeclarationPrinter`、`SwiftDeclarationPrinter+Headers`）、SwiftDiffing（`ABISnapshotDocument`）、TestSupport（`LocalTypeFixture`）。
- **验证**：
  - 新增 `LocalTypeFixture`：测试里现场编译一份局部类型源码，五个变体各留一个名字来源（只有描述符名字、只有 `MXX`、只有 `_symbolic`、全不剥、全剥光）。四个新套件（`LocalTypeContextNameTests`、`LocalTypeInterfaceTests`、`LocalTypeDumpTests`、`RuntimeTypeNameLocalTypeTests`）先在未修改的代码上确认失败，修后全绿；`NodeTypeNaming` 的那条单独做了一次红绿。`SymbolicManglingIndexTests.descriptorBuiltNamesAgreeWithTheCompilersSpelling` 去掉 `withKnownIssue` 后在 macOS 27.2 的 AppKit 上通过（`DeferralState` 只能靠 `_symbolic` 找回）。四个新套件加进了 CI 的过滤清单。
  - 成员的对照测试：fixture 加了声明在 getter、`static` 方法、`throws` 方法、带标签的方法里的局部类型，各配一个声明在函数体之外的孪生类型，断言 conformance 成员（interface 文本与模型里的数组）、主体成员和 `@dynamicMemberLookup` 与孪生类型相同。五处整树搜索的修复各自先红后绿：修复前分别读出以 getter / 外层函数命名的成员、错进 `static` 桶、主体里多一份 `hash(into:)`、缺属性、`combine(_: Int, _: Int, Int)`、`static var shared: Int { get set }`。
  - SymbolTestsCore 的 dump 与 interface 快照只变了 `LocalClass` 一处：名字换成编译器全名，interface 加注释，以前丢掉的 `deinit` / deallocator 挂回来了。
  - 全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio-Ultra，Swift 6.4，五个兄弟依赖都链本地）：2383 个测试、455 个套件全部通过，原始退出码 0。
  - 系统框架 A/B（`Scripts/run-rendering-ab-verification.py`；基线是 next cd248de9 的 `git archive` 沙盒，两侧 release 预构建，共用同一份 `Package.resolved`）：96 对里 30 对有差异，全部在 SwiftUI / SwiftUICore，逐对核对都来自局部类型——名字换成编译器全名，interface 加注释、conformance 的 extension 头印全名，以前丢掉的成员、字段和布局注释挂回来（`TableDataSource` 的 7 个 `Visitor` 各有自己的字段，基线是一份 `var result: SwiftUI.DeleteInteraction?` 印 6 遍）。按典型 witness 成员（`_rawHashValue`、`hash(into:)`、`_updateDefault`、`CodingKeys` 的初始化器等）计数，没有一对比基线少；缓存镜像的 SwiftUICore 还多出基线印成 `{}` 的 conformance 成员。第一轮 A/B 里 iOS 26.5 模拟器腿的成员丢失就是上面的整树搜索问题，修后第二轮消失；两轮的 96 份基线渲染逐字节相同。
  - macOS 27.2 当前系统 cache 的 AppKit（剥光本地符号，只靠 `_symbolic`）手工对比 dump 与 interface：只有 3 个局部类型变化（`NSWMDeferrableWMWindowTransaction.deferCompletionUntil()` 里的 `DeferralState`、`_NSLocalizedIndexedCollation.sortedArray(from:collationStringSelector:)` 里的 `ObjectWrapper`、`NSView._HitTestMap.differencePairs(to:differences:)` 里的 `Pair`）。
- **关联文档**：[0062-local-type-context-names](../Evolutions/0062-local-type-context-names.md)、[Roadmaps/2026-09-24-local-type-context-names.md](../../Roadmaps/2026-09-24-local-type-context-names.md)、[SymbolicManglingSymbols.md](SymbolicManglingSymbols.md)「边界」、[Glossary.md](../Glossary.md)「position-based name」、`swift-section` agent skill 第 9 节。
- **对应版本**：0.23.0。

## 88. 私有声明：从名字取 discriminator，按镜像反推源文件

- **时间段**：2026-10-11。
- **动机**：RuntimeViewer 的侧栏给私有类型挂一个 `Private` 标签，点开列出 private discriminator 和它来自哪个源文件。这两件计算原来都在 RuntimeViewer 里做，用户要求下沉到本库，RuntimeViewer 只管展示。0062 之后，RuntimeViewer 原来的整树搜索多了两处错：把 position-based name 里 `$` 开头的地址当成 discriminator，把局部类型所在函数签名里的 private 类型也收了进来。实现由 RuntimeViewer 会话在本仓库的 `feature/private-declarations` 分支上完成，本会话审查。
- **关键决策**：
  - 私有声明的取法：整树前序搜索 `privateDeclName`，只跳过函数、闭包这类上下文的签名部分和 position-based name 的 `$` 段；`Private` 标签与源文件反推共用这一份。原定的「沿上下文链每层取第一个子节点」没有采用：`.extension` 和 `.anonymousContext` 的父级在第二个子节点，只取第一个会漏掉被扩展的类型；RuntimeViewer 现有的语义也有意收进泛型实参里的 private 类型。
  - 局部类型所在函数是 private 时，函数的 discriminator 也算（用户选择）。private 构造器、下标的私有名字里只有 discriminator，`name` 取 `init` / `subscript`。
  - 局部类型给读者看的名字不带模块名和参数类型（用户选择），interface 里局部类型声明前那行注释改用同一个实现。
  - 源文件反推单开一个 target `SwiftPrivateDiscriminators`（公开 product），算法、2007 个已知文件名和生成脚本从 RuntimeViewer 原样搬来。RuntimeViewer 在引擎进程里调用，新增一条引擎命令；候选由本库从镜像取，结果按镜像记住（用户选择）。模块名候选取镜像文件名（`SwiftUICore`），不是 ABI 名（`SwiftUI`）。
  - 按镜像的 index：名字在锁外读，整批放在大栈上；搜索在锁内，同一镜像只搜一次；名字读完就放掉索引器。这几条有两条是审查后改的：原来持锁读名字，违反 AGENTS.md 的「Do not hold a lock across a demangle」，而且在 512 KB 栈的协作线程上逐个打印名字要逐个切线程；原来 index 一直握着索引器，镜像的缓存要等 index 释放才回收。
  - 还原率没有重新量（用户选择）。这里的候选与 RuntimeViewer 侧栏对象表互有多少，RuntimeViewer 提案里的数字是在 macOS 26.7 上用旧候选量的。
- **审查**：本会话列出六条，用户要求全部修、不留「不修」项。除了上面线程安全的两条，还有：提案「测试」一节有三处没兑现（与另写的整树搜索逐个对照、还原不出的不再重搜、SwiftUICore 的模块名）；文档索引写的还是旧取法；`PrivateDeclarationsTests` 漏了 `ExclusiveImageAccess`；术语混写、「候选与侧栏是同一批」说错、没记 `next` 已推送、CI 没加新套件。审查顺带在全库排查了「持锁时 demangle」，找到的五处老代码和一处疑似另行处理。
- **公开 API 与行为变化**（写进下个版本的发版说明）：新增 `PrivateDeclaration` 与 `Node.privateDeclarations` / `NodeReference.privateDeclarations`（SwiftInspection）、`DefinitionName.localTypeDisplayName`（SwiftDeclaration），以及新 product `SwiftPrivateDiscriminators`（`PrivateDiscriminatorSourceFiles`、`PrivateDiscriminatorSourceFileIndex`；用索引器建 index 的两个初始化方法是 `@_spi(Support)`，与 `SwiftDeclarationIndexer` 一致）。dump 与 interface 的输出不变。
- **落地模块**：SwiftInspection（`PrivateDeclarations`、`LocalTypeNaming`）、SwiftDeclaration（`DefinitionName+LocalTypeDisplayName`）、SwiftPrinting（`SwiftDeclarationPrinter+Headers`）、新 target SwiftPrivateDiscriminators（`PrivateDiscriminatorSourceFiles`、`PrivateDiscriminatorSourceFiles+KnownFileNames`、`PrivateDiscriminatorSourceFileIndex`）、`Scripts/GenerateKnownSwiftSourceFileNames.sh`。
- **验证**：
  - 先红后绿：取法临时改回 RuntimeViewer 的整树读取（读签名、收 `$`），`PrivateDeclarationsTests` 里针对这两点的 4 个用例变红。审查后补的测试各自在修复前变红：读名字时的栈是 536,576 字节；两个并发的首次请求只有一个读到名字；只剩 index 握着索引器时索引器不释放；删掉记录「还原不出」的几行后，同一个 discriminator 被重复搜索；扩展只读第一个子节点时，受约束扩展的样本变红；struct 自己的 private 名字不读时，SymbolTestsCore 有 6 个名字变红。
  - 新套件 `PrivateDeclarationsTests`、`PrivateDeclarationsWholeTreeTests`、`LocalTypeDisplayNameTests`、`PrivateDiscriminatorSourceFilesTests`、`PrivateDiscriminatorSourceFileIndexTests` 加进了 CI 的过滤清单。`PrivateDiscriminatorSourceFileSystemImageTests`（Foundation 的 `JSONEncoder.swift`、SwiftUICore 的 `Enabled.swift`）不进 CI：它的 discriminator 是在 macOS 27.2 上取的。
  - 全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio-Ultra，带 `USING_LOCAL_DEPENDENCIES=1`，RuntimeViewer 会话跑）：2426 个测试、461 个套件全部通过，原始退出码 0。复审时本会话在同一 worktree 跑相关的 13 组 129 个测试，原始退出码 0，新增和改动的文件没有编译警告。
  - RuntimeViewer Core 用 SwiftPM 的 edit 模式指向本分支编译，私有声明相关的 3 个套件、14 个测试通过，其中包括经引擎命令反推出 `JSONEncoder.swift` 的那个。
  - 没跑系统框架 A/B：打印只是把局部类型注释的写法挪进 `DefinitionName`，打印选项没变，SymbolTestsCore 的 interface 快照照旧通过。
- **关联文档**：[0063-private-declarations](../Evolutions/0063-private-declarations.md)、[Modules/SwiftPrivateDiscriminators.md](Modules/SwiftPrivateDiscriminators.md)、[Glossary.md](../Glossary.md)「private declaration」；展示一侧是 RuntimeViewer 的 `draft-private-discriminator-tag`。
- **对应版本**：0.23.0。

## 89. 持锁时 demangle 不切线程：类继承表改在大栈上建，`TypeDefinition.specialize` 补上执行器

- **时间段**：2026-10-11。
- **动机**：审查第 88 节的分支时，它的 index 持锁读名字，违反 AGENTS.md 的「Do not hold a lock across a demangle」。按规矩在全库横向排查同一写法，又找到六处老代码。其中 RuntimeViewer 真会从 512 KB 栈的线程走进来的有两处：
  - 在 actor 里同步调用 `GenericSpecializer.makeRequest`。带父类约束的参数第一次找候选时，`IndexerConformanceProvider.classHierarchy()` 在锁内给每个类 demangle 一次父类、打印两次名字，每次都单独切一趟线程。
  - 在 actor 里调用 `TypeDefinition.specialize(...)` 的 deriving 重载。它没有包执行器，条件满足时会在 `DependentMemberProjection` 的锁内逐次切线程。
- **关键决策**（用户选择：只修真会从小栈调进来的，其余登记不修，并把规则写准确）：
  - `classHierarchy()`：缓存没命中时先一次切到大栈（`StackSafeExecutor.withLargeStack`），再在大栈上取锁、复查、建表，持锁期间不再切线程；命中缓存的调用不切线程。没有改成「锁外建表、锁内插入」：并发的首次调用本来就要等这张表，锁外建会让它们各建一遍。两张表（父类 → 子类、子类 → 父类）仍在同一次遍历里建出、在同一把锁下一起存，`subclasses(of:)` 和离线父类检查用的 `superclassLink(of:)` 读到的是同一份。
  - `TypeDefinition.specialize(...)` 的四个 async 重载包上 `LargeStackTaskExecution.run`，和库里其它 async 入口一致。执行器接入时（`4c6bdd4d`，2026-09-03）漏了它们。
  - 其余五处的锁不改，登记 [ReviewAdjudications A61](ReviewAdjudications.md)：调用都经包过执行器的入口进来，macOS 15 起持锁期间不切线程。
  - AGENTS.md 的规则改写成「Never let a demangle or print hop while you hold a lock」：要么已经在大栈上（执行器包过的入口里，或者取锁前先 `withLargeStack`），要么锁外 demangle、锁内 insert-if-absent；同步 API 跑在宿主调用它的线程上。
  - 测试的观察点：库外看不到这些代码跑在哪个线程上。用户同意为此加一个只给测试用的钩子，动手时找到了现成的观察点，就没有加。两边都在回调里记下当前线程的栈大小：
    - `classHierarchy()`：沿用 `SubclassMapMaterializationFailureTests` 的办法，注入一个读不出来的类描述符。建表时发出的降级事件，在建表线程上同步交给处理器。
    - `specialize`：用一个转发型的 `ConformanceProvider`。派生嵌套类型时，特化器会在 `specialize` 的函数体里问它要候选。
  - RuntimeViewer 那边每次请求都新建 provider，section 那份表建好后也不再刷新。这两个问题转给 RuntimeViewer 会话修。
- **落地模块**：SwiftSpecialization（`ConformanceProvider.swift`、`TypeDefinition+Specialization.swift`）。
- **验证**：
  - `ClassHierarchyBuildStackTests`：在 512 KB 栈的线程上调用 `subclasses(of:)`。修复前建表跑在调用方 536,576 字节的栈上，测试失败；修复后跑在 8 MB 的栈上，测试通过。
  - `SpecializationEntryPointExecutorTests`：运行时、离线两个 deriving 重载各一条。修复前 provider 在 536,576 字节的栈上被调用，测试失败；修复后在执行器的大栈线程上，测试通过。两个新套件加进了 CI 的过滤清单。
  - 全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio-Ultra，带 `USING_LOCAL_DEPENDENCIES=1`）在 `classHierarchy()` 修好之后跑过一次：2427 个测试、462 个套件全部通过，原始退出码 0。`specialize` 包上执行器之后，重跑了它在库内唯一的调用方 `SwiftSpecializationTests`（154 个测试、27 个套件），以及 `ContinuousIntegrationTestFilterTests`，全部通过，原始退出码 0。
- **关联文档**：AGENTS.md「Never let a demangle or print hop while you hold a lock」、[ReviewAdjudications A61](ReviewAdjudications.md)、[LargeStackTaskExecutorAdoption.md](LargeStackTaskExecutorAdoption.md)「包了哪些入口」、[NodeStoreMigrationOpenIssues 第 9 条](NodeStoreMigrationOpenIssues.md)（规则的来历）。
- **对应版本**：0.23.0。

## 90. 适配 SE-0491：模块选择器写法

- **时间段**：2026-10-10。
- **动机**：SE-0491（Swift 6.3）加了 `Module::Name` 写法；Swift 6.4 编译器写 `.swiftinterface` 默认就用它，Xcode 27 SDK 里 Swift、Foundation、AppKit、_Concurrency 的接口全是 `Swift::Int`、`Foundation::Date.Foundation::FormatStyle`。二进制里没有新东西，影响只在名字怎么写。用户：「适配一下这个提案，顺便改一下 swift-demangling，加一个 options 使用 module-selector」。
- **关键决策**：
  - 两边各加一个默认关闭的开关：swift-demangling 的 `DemangleOptions.useModuleSelectors`（不进任何预设），本库 interface 的 `SwiftDeclarationPrintConfiguration.usesModuleSelectors`；CLI `interface --module-selectors`、`dump --enable-module-selectors`。
  - 规则照编译器：嵌套类型每一层都带声明它的模块（最近的 extension 的模块，否则上下文链根上的模块），局部类型与 `A.Element` 不加；用户选了「每层都带」而不是「只在最外层」。由 C 导入成成员的类型同样逐层带解析出的模块。
  - `~Swift.Copyable` / `~Swift.Escapable` 改由类型打印器 / resolver 印常驻的协议节点，不再写死文字。开关关闭时，显示标准库模块的选项组合文字不变；`simplified` 这类不显示的变成 `~Copyable`。
  - `OpaqueTypeResolving.opaqueType` 加 `usesModuleSelectors` 参数（不给默认实现，按角色协议的约定）；provider 匹配协议事实的名字仍是点号写法。
  - 扫漏测试在实现中途抓出 extension 声明头直接显示查找 key（`ExtensionName.name`）；`ExtensionName.print` 加参数修掉。dump 注释里 ObjC 运行时给 Swift 类起的名字（`-[Swift.__StringStorage …]`）是运行时字符串，原样保留。
- **落地模块**：swift-demangling（`DemangleOptions`、`NodePrinter`）；SwiftPrinting（配置、委托、四个节点打印器的上下文、`TypeNodePrintable`、`DependentGenericNodePrintable`、extension 头）；SwiftDeclarationRendering（`InvertibleProtocolSet` 的协议节点与 resolver 版本的打印）；SwiftDeclaration（`ExtensionName.print`）；SwiftDump（三个 dumper 的调用点）；SwiftInterface（opaque provider）；SwiftSectionKit（`InterfaceRequest.usesModuleSelectors`）；swift-section（两个开关）。测试支持新增 `ModuleSelectorFixture`（现场编译，任何 Swift 6.2+ 工具链都能编，CI 不跳过）。
- **验证**：
  - swift-demangling：新测试在只加选项声明时 26 处失败、实现后全过；全量 624 个测试通过，原始退出码 0（含逐字节对照官方 demangler 的语料测试）。
  - 本库：新增 `ModuleSelectorInterfaceTests`、`ModuleSelectorDumpTests` 与两条 CLI 映射测试，27 个测试全过；interface 的扫漏测试在修 extension 头之前失败。全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio，依赖为远端发布版，只有 swift-demangling 指本分支、swift-semantic-string 指本地 `next`）：2370 个测试 / 453 个套件，原始退出码 1，失败的只有本机早已存在的两条 `MultiPayloadEnumDescriptorCacheTests`，另有登记过的 known issue。
  - 真实系统库（macOS 27，当前系统 cache）：libswiftCore、libswiftObservation、libswiftSynchronization 的 interface 与 dump 打开开关后扫漏，interface 零残留；dump 只剩注释里的 ObjC 运行时类名。libswiftCore 与 SDK `Swift.swiftinterface` 共有的 107 条嵌套类型路径，逐层模块全部一致。
  - 渲染 A/B（基线 next `cd248de9` + swift-demangling `next` `e17ae7f`，候选 `52fb45f9` + swift-demangling `8419460`；两侧 swift-semantic-string 都是本地 `next`，共用同一份 `Package.resolved`，经构建队列各预构建一次 release 后带 `--skip-build` 跑）：**90 对全部逐字节一致**——归档 cache 26.6.2 与 15.5 各 12 对，iOS 15.5 / 18.5 / 18.6 / 26.5 模拟器 42 对，MachOImage 腿 24 对；iOS 15.5 模拟器缺的三个框架与 iOS 27.0 模拟器（框架在 cache 里）按设计跳过。开关关闭时输出不变。
  - 落地（2026-10-12）：rebase 到 `next` `b8db48bf`，与 0062（局部类型的名字）在 `TypeNodePrintable.printType` 和 extension 头上冲突，两边都保留；extension 头走 0062 的 `renderExtendedTypeName`，按位置命名的局部类型（`Holder.(Visitor in $…)`）也随开关带模块选择器，由新测试 `LocalTypeInterfaceTests.strippedInterfaceSpellsPositionBasedExtensionsWithModuleSelectors` 钉住：extension 头不带选择器时它的 3 条断言全部失败（印成 `LocalTypeFixtureStripped.Holder.(Key in $5e3c): Swift::Equatable`，一行里混着两种写法），带上后与相关的 7 个套件共 60 个测试一起通过，原始退出码 0。全量 `swift test --skip IntegrationTests`（同上的依赖配置）：2436 个测试 / 465 个套件，原始退出码 1，失败的仍只有那两条 `MultiPayloadEnumDescriptorCacheTests`。冲突点小，没有重跑渲染 A/B。
- **关联文档**：[0064-module-selectors](../Evolutions/0064-module-selectors.md)、swift-demangling 提案 `0017-module-selectors`、[Modules/SwiftInterface.md](Modules/SwiftInterface.md)「子系统 2」、swift-section 插件 skill §0 / §4、`AGENTS.md`「printer path」一节新增的规则。
- **对应版本**：0.23.0（swift-demangling 0.7.2 带出 `useModuleSelectors`，本库版本范围抬到 `"0.7.2" ..< "0.8.0"`）。

## 91. 并行打印下的惰性索引提速

- **时间段**：2026-10-13。
- **动机**：RuntimeViewer 用户报「Find 构建可搜索的语料还是太慢」。RuntimeViewer 的计时探针在 M1 Max 上测 AppKit、SwiftUI、SwiftUICore、libswiftCore、Foundation 的语料：Release 约 20 s，用户日常用的 Debug 约 104 s。整轮采样显示时间不在 RuntimeViewer，而在本库打印时触发的惰性索引：给 resilient witness 找实现符号占 50–53%，Release 下 `SharedCache` 的锁慢路径 25%，属性包装器目录持锁搜导出表 8%。
- **关键决策**：
  - 根因是 identical code folding 下的平方级认领：SwiftUI 一个 `_destroySelf` 或值 witness 的实现地址挂着上千个名字，每个 conformance 都把这串名字逐个 demangle、整树搜索、打印比较（15,047 次调用、365 万次检查，只涉及 17,852 个不同名字）。改为 `SymbolIndexStore.symbols(for:ownedBy:ownerKind:printedWith:in:)`：每个「地址 + 归属规则 + 打印预设」第一次被问到时在 `Storage` 上分组一次，之后查表。规则（第一个 `protocolConformance` 的第一个子节点 / 第一个 `protocol` 节点）、预设、候选顺序、查询偏移都与原实现相同。
  - 同一写法的四处一起改：`ExtensionDefinition` 与 `ProtocolDefinition` 的索引、`ProtocolConformanceDumper` 与 `ProtocolDumper`。按声明上下文结构相等认领的 `ClassDumper.validNode`、`OverrideSymbolMatcher` 规则不同、开销可忽略，不改。AGENTS.md 加了一条：在别名里找归属走这个查询，不再写逐个比较的循环。
  - `PropertyWrapperTypeCatalog` 锁内只读写结论缓存，搜索与 demangle 在锁外；依赖闭包用另一把锁只建一次。ReviewAdjudications A61 第四处据此改判。锁去掉后剩下的开销是建依赖闭包：`InProcessDependencyLocator` 改为构造时遍历一遍已映射镜像建表，代替每个依赖一次的 `MachOImage(name:)` 全量扫描，选择结果逐个一致。
  - `SharedCache` 不改：第 1 条修完后锁慢路径只剩语料时间的 1.7% 以下，`resolve` 在语料打印内部只占 2%。
  - 用户定 Debug 构建下未优化泛型的固有开销（约 28%，Swift 运行时的泛型元数据查找）这次不处理。
- **落地模块**：MachOSymbols（`SymbolIndexStore.SymbolOwnerKind`、`Storage` 上的分组表、新查询）、MachODependencies（`InProcessDependencyLocator`）、SwiftDeclaration（`ExtensionDefinition` / `ProtocolDefinition` 索引）、SwiftDeclarationRendering（`PropertyWrapperTypeCatalog`）、SwiftDump（两个协议 dumper）。
- **验证**：
  - 新测试：`SymbolOwnerGroupingSwiftUITests`（进程内 SwiftUI 每个多名字地址、两种规则 × 两种预设，与测试里保留的逐个比较参照实现逐项相同；8 个任务同时首次查询结果一致）、`PropertyWrapperTypeCatalogLockTests`（旧写法 10 秒超时失败、新写法通过）、`InProcessDependencyLocatorTests`（与 `MachOImage(name:)` 逐个一致）。
  - RuntimeViewer 探针（同一份 RuntimeViewerCore 与锁文件，只把本库用 SwiftPM edit 模式换成本分支，基线与候选交替两轮，负载 6–13）：Release 20.3 s → 8.4 s、CPU 64.5 s → 30 s；Debug 103.7 s → 52.6 s。
  - 全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio，`USING_LOCAL_DEPENDENCIES=1`）：2442 个测试 / 468 个套件，原始退出码 1，失败的只有本机早已存在的两条 `MultiPayloadEnumDescriptorCacheTests`（基线 next `5dca3331` 上同样失败）。
  - 渲染 A/B（基线 next `5dca3331` 的 detached worktree，两侧共用本地兄弟依赖与同一份 `Package.resolved`，经构建队列各预构建一次 release 后带 `--skip-build`）：**90 对全部逐字节一致**——归档 cache 15.5 与 26.6.2 各 12 对，iOS 15.5 / 18.5 / 18.6 / 26.5 模拟器 42 对，MachOImage 腿 24 对。
- **关联文档**：[0065-faster-lazy-definition-indexing](../Evolutions/0065-faster-lazy-definition-indexing.md)、[Modules/MachOSymbols.md](Modules/MachOSymbols.md)「同一地址上的符号按归属分组」、[Modules/MachODependencies.md](Modules/MachODependencies.md)「定位器」、[ReviewAdjudications A61](ReviewAdjudications.md)。
- **对应版本**：0.23.0。

## 92. MachOObjCSection 下限抬到 0.8.111：离线读 macOS 26.4 起的 cache 不再丢属性与协议

- **时间段**：2026-10-13。
- **动机**：用户发现 `swift-section objc`（0.22.0）离线读 macOS 26.4 起的 dyld cache 时，被别的镜像加过 category 的类读不出一个实例属性，也没有协议列表：NSView 的 355 个属性一个都没有，NSWindow、NSString、NSBundle 等同样；方法不受影响。根因在 MachOObjCSection：这类类的属性表、协议表经 relative list of lists 找到，读取器只在镜像 header 所在的 cache 文件里找列表，而 26.4 起 cache 把每组镜像的数据单独放进 `.dylddata` 文件。MachOObjCSection 移植上游 p-x9 的 `10b3dd5` 修复，发了 0.8.111。
- **关键决策**：
  - 本库只抬下限，不改代码：`objc` 子命令经 SwiftSectionKit 调 MachOObjCSection，修复全在那边。
  - 用户定这次**不发** swift-section：`next` 在 0.22.0 之后已有 51 个未发布提交，[0057](../Evolutions/0057-reading-context-migration.md) 又定在 0.23.0 删除弃用接口、下游尚未迁移，所以 `next` 现在不适合发；也不从 0.22.0 单独切补丁版。修复随下一次正常发版带出，在那之前 Homebrew 上的 0.22.0 仍有这个问题。
- **落地**：`Package.swift`（MachOObjCSection `"0.8.111" ..< "0.9.0"`）。MachOObjCSection 的 `next` / `main` 为 `8e4cc08`，tag 0.8.111，GitHub Release 已发；问题与修复的记录在它的[实现说明](https://github.com/MxIris-Reverse-Engineering/MachOObjCSection/blob/0.8.111/Documentations/Internal/RelativeListsAcrossSubCacheFiles.md)。
- **验证**：
  - 远端依赖、新鲜 scratch：解析到 MachOObjCSection 0.8.111。但 `next` 目前用远端依赖编不过：`DemangleOptions.useModuleSelectors` 只在 swift-demangling 的 `next` 上（第 90 节），与本次无关。
  - 本地兄弟依赖（`USING_LOCAL_DEPENDENCIES=1`，`workspace-state.json` 里五个兄弟依赖都是 `fileSystem`，MachOObjCSection 为 `next` @ `8e4cc08`）：全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio）2442 个测试 / 468 个套件，原始退出码 1，失败的仍只有本机早已存在的两条 `MultiPayloadEnumDescriptorCacheTests`，与第 91 节相同。
  - 端到端（macOS 26.7）：本分支编出的 `swift-section objc interface NSView --uses-system-dyld-shared-cache -n AppKit` 读出 355 个实例属性、9 个类属性和协议列表；Homebrew 的 0.22.0 是 0 个、没有协议列表。
- **对应版本**：0.23.0（发版时 MachOObjCSection 下限再抬到 0.8.200，见第 98 节）。

## 93. 定义对象可以并发打印：索引只跑一次，打印期不写定义

- **时间段**：2026-09-30（提案）— 2026-10-01（实现）。
- **动机**：RuntimeViewer 的 Find 语料要并行打印一个镜像的全部定义，而定义对象在打印时才惰性索引，守卫是无锁的「检查再赋值」，打印器每次还要写 `TypeDefinition.attributes`。这个竞争在 RuntimeViewer 里已经在发生：`RuntimeSwiftSection` 是 actor，显示路径和语料路径都 `await` 到打印器的 nonisolated 入口，打印期间 actor 被释放，两条打印真并行地碰同一批定义。
- **关键决策**：**① 索引改成同步函数，经 `DefinitionIndexing` 只跑一次**：进程级一把 `@Mutex` 守着 in-flight 表和每个定义的 `hasCompletedIndexing`；首个调用者认领后在自己线程上跑完，其余在 promise 上阻塞等待并共享结果（复用 `SharedCacheBuildPromise`，载荷是 `Result`），抛错则回到未索引、下次重试。**② 不死锁靠两条前提**：索引体没有 `await`（编译器保证），索引体不索引别的定义（所有 `SharedCache` 都在下层模块，结构上够不到定义；认领或等待时若当前线程正在跑某个索引体就 `precondition` trap）。**③ 打印期不写定义**：类型级 attribute 改成打印时的局部变量，删掉 `TypeDefinition.attributes`（三个下游都不读它）；`TypeAttributeInferrer` 里三处读 `TypeDefinition.extensions` 的死代码删掉，并写明被它掩盖的缺口：声明在扩展里的 `buildBlock` / `subscript(dynamicMember:)` / `dynamicallyCall` 识别不到。**④ 三个定义类标 `@unchecked Sendable`**，理由写在类型上；`SymbolicDemangler.isCacheEnabled` 改成 `static let`。**⑤ 约定**：AGENTS.md 那条「同版本内不能并行」改成「`MachOImage` 读者下打印可以并行，`MachOFile` 读者仍不行，`specialize(...)` 不在承诺内」。
- **落地模块**：SwiftDeclaration（`DefinitionIndexing`、三个定义类及其 `+Indexing`、`MutableDefinition` 的 requirement）、SwiftAttributeInference（`TypeAttributeInferrer`）、SwiftPrinting / SwiftInterface（打印器与 diff 渲染的两处 attribute、各处 `index(in:)` 调用）、SwiftInspection（`isCacheEnabled`）、MachOCaches（`SharedCacheBuildPromise` 的注释）。测试新增 `ConcurrentDefinitionPrintingTests`（CI 主过滤与单线程协作池两步都加了），其余测试去掉为定义不 `Sendable` 写的 `nonisolated(unsafe)` 绕法。
- **验证**：改动前压力测试不开 TSan 直接崩（`attributes` 数组被另一个任务重新赋值后又被读），release + TSan 报 28 条数据竞争；改动后 debug、release + TSan（0 条报告）、单线程协作池、单线程协作池且关掉大栈执行器都通过。debug 下用 TSan 会在 MachOKit 读 fixture 时被对齐检查拦下（MachOKit 的既有问题），所以 TSan 一律用 release。全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio-Ultra，Swift 6.4）改动前 2160 个、改动后 2163 个测试全部通过，原始退出码都是 0，唯一的 known issue（`SymbolicManglingIndexTests`）两边相同。渲染 A/B 对改动前的 `4fd4049b` 共 92 对逐字节一致（归档 cache 26.6 / 15.5、iOS 15.5–26.5 模拟器、MachOImage 腿）；iOS 15.5 模拟器 SwiftUI / WidgetKit 的 4 对两侧同样崩溃，原因是本地兄弟依赖 MachOKit `next` 合入上游 0.53.0 后 `ExportTrie.init` 对空导出信息强制解包，与本批无关，细节见提案决策日志。
- **后续**：RuntimeViewer 量出宽度 14 的并行打印比串行还慢。根因在 swift-demangling：按种类找节点的查询每访问一个节点都复制一次 `NodeReference`，每次都 retain 镜像共享的 store，14 个线程抢同一个引用计数。修在 swift-demangling（它的提案 0016，合入它的 `next`，未发版）。进程内打印 SwiftUI 全部定义：改前宽度 1 37.7 s、宽度 14 329.5 s；改后宽度 1 18.0 s、宽度 4 8.9 s、宽度 14 15–19 s。宽度 14 下剩下的争用在本库（`SymbolIndexStore` 每查一个符号都经 `SharedCache` 取一次存储，以及按 conformance 找符号时逐个造 `NodeReference`），用户决定以后再说，细节在提案决策日志。RuntimeViewer 随后复测：宽度 4 在 libswiftCore、Foundation、SwiftUI 上都快约 2.5 倍（SwiftUI 从串行 17 s 降到 6.7 s），宽度 14 在 SwiftUI 上比宽度 4 慢；它准备把宽度取 min(4, 核数 / 2)。
- **关联文档**：[0066-concurrent-definition-printing](../Evolutions/0066-concurrent-definition-printing.md)、[Modules/SwiftDeclaration.md](Modules/SwiftDeclaration.md)「每个定义只索引一次，可以被并发打印」、[LargeStackTaskExecutorAdoption.md](LargeStackTaskExecutorAdoption.md)「版本内并行为什么不做」。
- **对应版本**：0.23.0。

## 94. 进程内嵌套字段偏移展开按 metatype 记一层；匿名上下文判别符按地址记

- **时间段**：2026-09-30（提案）— 2026-10-01（实现）。
- **动机**：RuntimeViewer 建 Find 语料时打印镜像里的全部类型。Debug 采样里单个类型打印的 61% 落在进程内的嵌套字段偏移展开（同一个字段类型在每个出现处都重新递归、重新 demangle），9% 落在匿名上下文判别符的查找（共享缓存镜像的本地符号已剥离，线性扫符号表基本必落空），两处都没有缓存。Release 下量出来，展开字段偏移约占打印时间一成（Foundation 约 10.5%），收益比 Debug 采样小，按批准的范围照做。
- **关键决策**：**① 缓存「一层」而不是整棵树**：按 metatype 记下这一层要打印的每行（字段名、类型名、相对偏移、`isLast`）和下一层的 metatype，遍历本身——基址、树的祖先列、深度、路径环守卫、日志——原样留着，所以输出逐字节不变是构造出来的；`isLast` 仍对全部字段记录计数，解析失败、没有行的那项照样占位。**② 进程级存储**：`static` 的 `@Mutex` 字典，键是 `ObjectIdentifier(metatype)`，记录在锁外建、先存者赢；一层记下了「当时哪些类型解析不出」，进程之后加载的镜像可能改变答案，所以给宿主一个 `RuntimeFieldLayoutMemo.removeAll()`，带代数计数防止跨越清除的构建写回。**③ `storedFieldComments` 每个字段最多解析一次 metatype**，且只在有消费方要用时解析。**④ 判别符按地址记忆化**，只在 `InProcessContext` 这条路上，存在 `SymbolicDemanglerCache` 的进程级存储里；查的是已在内存里的匿名上下文，不需要清除入口。
- **落地模块**：SwiftDeclarationRendering（新文件 `NestedFieldOffsetLevel.swift`：`NestedFieldOffsetLevel`、`NestedFieldOffsetLevelMemo`、公开的 `RuntimeFieldLayoutMemo`；`RuntimeFieldLayoutBackend` 的展开与 `storedFieldComments`）、SwiftInspection（`SymbolicDemangler` 的 `SymbolLookupContext` 与 `SymbolicDemanglerCache`）。测试新增 `NestedFieldOffsetMemoizationTests`，`AnonymousContextPrivateDiscriminatorTests` 加一条冷热两次的判别符对照。
- **验证**：全量 `swift test --skip IntegrationTests` 2168 个测试全过（原始退出码 0）；release + TSan 跑并发打印与记忆化两个套件 0 条报告。渲染 A/B 对并发打印那份（`9f5ffa92`）92 对逐字节一致；因为 A/B 的进程内腿默认不开展开字段偏移，另用 `RenderingVerificationTests` 打开全部选项对 Combine、SwiftData、WidgetKit、ActivityKit 两侧各跑一遍，16 对逐字节一致（进程内那几份带 17 到约 7800 行展开行）。「改后」计时由 RuntimeViewer 会话补。
- **关联文档**：[0067-nested-field-offset-memoization](../Evolutions/0067-nested-field-offset-memoization.md)、[Modules/MachOCaches.md](Modules/MachOCaches.md)「不受驱逐的」、[NestedFieldOffsetCycleGuard.md](NestedFieldOffsetCycleGuard.md)「每层从记录里读」。
- **对应版本**：0.23.0。

## 95. 嵌套定义在父定义的打印里标出边界（方案 D）

- **时间段**：2026-10-01（提案、实现）。
- **动机**：RuntimeViewer 建 Find 语料时，嵌套类型在父类型的打印里内联一遍，又作为自己的对象单独打印一遍，计时探针量出这部分约占打印时间四成（Foundation 只打顶层 2.23 s、全打 3.72 s；SwiftUI 31.15 s 对 51.95 s）。它的方案 D 是只打印父定义、从结果里把嵌套定义切出来；本库要给出边界，并承诺切出来的与单独打印的一样。
- **关键决策**：**① 新开关 `marksNestedDefinitions`**（默认关，关着时输出逐字节不变），四处嵌套循环把子定义的打印包进 swift-semantic-string 新增的 `DefinitionRegion`，身份是名字节点的 mangled name；名字 remangle 失败或含控制字符就不标，宿主单独打印。**② 库接口在带标记的串上切**：`content(ofDefinitionRegion:)` 去掉外层身份、按首次使用顺序重建 identifier 表，`removingIndentation(levels:)` 按行去缩进，切出的串再分离出的两张表与单独打印的相同；原方案「连同可见性区域表一起切」改掉，因为条件按 identifier 表顺序编号，切表等于重写分离逻辑。定义区域的编码放在可见性标记里面一层，容器与可见性分离都不受影响。**③ 先修一个既有问题**：协议声明在别的模块类型的 extension 里（`extension Int { protocol Counter }`）时，默认实现扩展被打印在外层 extension 的大括号里、顶格，生成的 Swift 不合法；现在只有顶层协议原地带出扩展，这类协议的扩展与嵌在类型里的协议一样放进 interface 的顶层 extensions 区块。声明在本模块类型的 extension 里的协议被编译器直接挂在类型上，本来就打印正确。
- **落地模块**：SwiftPrinting（`SwiftDeclarationPrintConfiguration.marksNestedDefinitions`、新文件 `SwiftDeclarationPrinter+DefinitionRegions.swift`、四处嵌套循环、协议默认实现扩展的条件）、SwiftInterface（顶层区块收录 extension 里的协议的扩展）；swift-semantic-string（`DefinitionRegion`、`DefinitionRegionTable`、`separatingDefinitionRegions()`、`content(ofDefinitionRegion:)`、`removingIndentation(levels:)`）。测试新增 `NestedDefinitionRegionContractTests`、`ProtocolInExtensionTests`，两者加进 CI 主过滤列表。
- **验证**：`ProtocolInExtensionTests` 先红后绿。契约测试对 SymbolTestsCore 每个有嵌套定义的根类型与 extension，在进程内与文件两种读取方式、三种配置（只标定义区域；加标记模式；全部选项加 Transformer 模板）下逐区域比较，全部通过，区域数与嵌套定义数一致。swift-semantic-string 全部 432 个测试通过，watchOS `arm64_32` 编译通过。全量测试与渲染 A/B 见提案决策日志。
- **补记（2026-10-08）**：③ 定下的规则公开为 `ProtocolDefinition.printsDefaultImplementationExtensionsAfterDeclaration`（新增公开 API，写进 0.23.0 发版说明）。此前库里写了两份（打印器一份，`SwiftInterfaceBuilder` 的嵌套协议区块取反一份）；RuntimeViewer 要知道哪些协议的默认实现得自己补印，只能再照抄一份，③ 改规则时它就跟着错过一次（RuntimeViewer PR #121 审查的第 PR121.27 条）。现在打印器、interface 生成器与宿主都读这个属性。行为不变，证据见提案决策日志。
- **关联文档**：[0068-nested-definition-regions](../Evolutions/0068-nested-definition-regions.md)、[Glossary.md](../Glossary.md)「nested-definition region」、swift-semantic-string 的 `docs/DefinitionRegions.md`。
- **对应版本**：0.23.0（swift-semantic-string 0.5.0 带出 `DefinitionRegion`，本库下限随之抬到 0.5.0）。

## 96. 离线泛型特化，参数层号只数声明了参数的上下文

- **时间段**：2026-09-30 — 2026-10-02。
- **动机**：`GenericSpecializer.specialize` 要调用镜像里的 metadata accessor，只能在加载进当前进程的 `MachOImage` 上用；RuntimeViewer 将来的离线模式读 `MachOFile`，完全不能特化。用户：「把离线泛型特化实现一下，我记得之前在做静态布局的时候就提到过这个，目前泛型特化只有运行时才能用」。
- **关键决策**：**① 离线执行与在线一一对应**：`GenericSpecializer<MachOFile>` 的 `specialize` / `staticPreflight`，实参变成类型节点（`.metatype` 等宿主类型用本进程运行时的名字），结果是实例化类型名加按层分组的实参（`GenericArgumentBinding`），打印器与静态布局引擎据此出绑定头部、代换并投影关联类型的字段类型、全部布局注释。**② 实例化类型名移植运行时 `_buildDemanglingForContext`**，非 key 参数由 same-type 约束补齐；只有嵌套泛型的约束 extension 一处有意与运行时不同（运行时拼出的名字畸形）。在线特化的 `typeName` 也改用它，不再把实参全放进最内层。**③ 约束检查两档**：确定违反报错，证明不了只警告；沿用现有的 error / warning case，RuntimeViewer 对它们做了穷尽 `switch`。**④ 参数层号整类修复**：用 0.21.0 的 CLI 证实未特化的 interface / dump 头部同样把 `Outer<A>.Middle.Inner<B>` 的 `B` 打成 `A2`；新增 `GenericParameterDepthLayout`（只数声明了参数的上下文，extension 按被扩展类型拆层），五处改用它，用户选择整类一起修。**⑤ 在线模式也给特化后的泛型 enum 出 Enum Layout 注释**，两条路径才能逐字节对照，用户选择。**⑥ 实现时发现并修的两处**：离线 request 丢掉跨镜像协议需求（读文件时协议引用落在 bind 上，`buildRequirement` 只认已解析的 descriptor）；静态展开偏移树不投影具体类型的关联类型。
- **落地模块**：`SwiftInspection`（`GenericParameterDepthLayout`、`GenericArgumentBinding`、`SymbolicDemangler.instantiatedTypeNode`、`RuntimeMetadataTypeBuilder` 的层号）、`SwiftSpecialization`（离线执行、`GenericInstantiation`、`StaticSpecializationResult`、`TypeDefinition` 的离线 `specialize` 重载、在线类型名、`buildRequirement`）、`SwiftDeclaration`（`TypeDefinition.staticSpecialization`）、`SwiftLayout`（带 binding 的四个入口、`make(forBinding:)`、穿过 extension 的实参遍历、`ImageUniverse.projectingConcreteMembers`、展开偏移树的投影）、`SwiftDeclarationRendering`（`StaticFieldLayoutProvider` 的四个新方法、`FieldLayoutRenderState.genericArgumentBinding`、离线字段代换、运行时后端的泛型 enum 布局、`GenericContext+Dump` 的层号、opaque type 的 thunk 实参布局）、`SwiftThunkAnalysis`（`AccessorThunkOwnerLayout` 带层号布局的初始化）、`SwiftDump` / `SwiftPrinting`（头部按层号命名，`boundTypeNode(of:)`）。测试支持新增 `GenericSpecializationFixture`（现场编译的 dylib，同一个文件按两种方式读）与 `GenericSpecializationFixtureIndexers`。
- **验证**：39 个新测试；层号五处与另外四项修复都先确认修复前失败。全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio-Ultra）2210 个测试 / 420 个套件全部通过，原始退出码 0，known issue 只有早已登记的 `SymbolicManglingIndexTests`。渲染 A/B 以 `b2b7d997` 为基线，共 132 对，90 对逐字节一致；42 对差异全部是预期的改变，两侧重跑确认是确定性的。一是嵌在不声明参数的中间层下的类型头部从 `<A2>` 改成 `<A1>`（Combine 的 `Optional.Publisher.Inner` / `Result.Publisher.Inner`、SwiftUICore 的 `TimeDataSource.Resolver.ResolvedOffsetBox`，每个版本、每条 reader 路径都有）；二是展开偏移树把具体类型的关联类型投影后命名并继续展开（`Angle.AnimatableData` → `Swift.Double` 等）；三是约束 extension 里类型的实参代换修正（`MeasurementView<A, B>` 里原先错印成 `Measurement<A>`）。脚本写死的 `26.6.2` 归档目录不在（卷上叫 `26.6`），26.6 与 27.0 两份 cache 手动补跑；脚本的 CLI 腿不出布局注释，另跑了打开全部布局注释的 24 对。逐项明细在提案的「验证」一节。2026-10-02 分支 rebase 到 find-navigator（`86f65341`）之上，用本地兄弟依赖重跑全量：2224 个测试 / 424 个套件通过，原始退出码 0（rebase 前的 2210 个加上 find-navigator 新增的 14 个）；渲染 A/B 未重跑。
- **关联文档**：[0069-offline-generic-specialization](../Evolutions/0069-offline-generic-specialization.md)、[OfflineGenericSpecialization.md](OfflineGenericSpecialization.md)、[StaticLayoutEngine.md](StaticLayoutEngine.md)「后续工作」、[FieldLayoutRendererReaderSpecialization.md](FieldLayoutRendererReaderSpecialization.md)、[SpecializedInterfaceBoundRenderingRestoration.md](SpecializedInterfaceBoundRenderingRestoration.md)、[Glossary.md](../Glossary.md)「depth」「instantiated type name」「offline specialization」。
- **对应版本**：0.23.0。

## 97. PR #131 review 的修复：13 条修掉，第 9、12 条登记不修

- **时间段**：2026-10-07（review、复现测试）— 2026-10-08（修复落地）。
- **动机**：`/code-review max` 对 PR #131（find-navigator 配套的三份提案加离线泛型特化）给出 15 条发现，逐条按四问裁决、写好复现测试与修法，记在 [Roadmaps/2026-10-08-pr131-review-findings.md](../../Roadmaps/2026-10-08-pr131-review-findings.md)。用户审完后说「把发现的问题修一下吧」。
- **关键决策**：
  - 有修法的 13 条全部落地，包括原本建议「离线模式接入前再修」的第 5、11 条（修法已写好、已验证）。每条修复连同它的复现测试一个 commit。
  - 第 1、8、13 条与 PR 已整类修掉的「泛型参数层号数错」同属一类，这次补齐：opaque 引用的实参表按位置当层号、opaque provider 按父链数层、thunk 类型构造器只数类型层。按全库扫描，除这八处外没有别的地方用父链或位置数层号。
  - 第 13 条保留旧逻辑作为第二条路：整个替换的第一版让 same-type 约束 extension 里的类型退化成 `accessor function at …`，加守护测试钉住那个形状。
  - 第 7 条（`specializedChildren` 无锁追加）的横向排查查出 MachOReading 里 `MachOFile` / `DyldCache` 懒创建文件映射和句柄的四个 getter 是同一类写法。`FullDyldCache` 把同一批子 cache 实例交给所有镜像、`cachedHost` 又是进程级单例，`diff` / `evolution` 并行准备输入时会同时第一次读同一个子 cache，所以按「同类一并修」改为持锁创建、只存一次（review 记录原把它列为「另开一项」）。
  - 登记不修：第 9 条（等待索引时不借出优先级）、第 12 条（嵌套偏移缓存记住解析失败，转 RuntimeViewer）、第 10 条里有意的名字差异、review 被条数上限砍掉的三个顺带项，以及核验时驳回的四条候选，见 [ReviewAdjudications.md](ReviewAdjudications.md) A53–A59。
  - 顺带：PR 重写过的几行缩写改成完整名称；`ProtocolInExtensionTests` 编 fixture 补 `-swift-version 5`；CI 主过滤列表补上离线特化、层号与这批新加的套件（依赖本机 cache 的 `OfflineProjectionDependencyResolutionTests` 除外），单线程协作池那一步之后另加一步，关掉大栈执行器再跑并发打印测试——原来那一步测不出它要防的问题，因为打印跑在 swift-demangling 自己的线程上，严格池缩不到它们。
- **公开 API 与行为变化**（写进 0.23.0 发版说明）：新增 `ConformanceProvider.superclassLink(of:)`、`ConformanceProvider.isConditionalConformance(of:to:)`（都有默认实现）与公开枚举 `SuperclassLink`，`StaticFieldLayoutProvider.projectingConcreteMembers(in:)`（有默认实现），`StaticLayoutCalculator.projectingConcreteMembers(in:)`。行为：opaque 类型的实参按描述符的层结构分组；离线父类检查遇到 ObjC 中间类只给警告；带条件的协议遵循给警告；extension 里协议兜底补出的默认实现重新打印出来；静态展开偏移不再把 opaque 实际类型印成占位符。
- **落地模块**：SwiftDeclarationRendering（`Node+OpaqueType`、`DependentMemberProjection`、`StaticFieldLayoutProvider`、`StaticSpecializationNodeSubstitution`）、SwiftInterface（`SwiftInterfaceBuilder`、`SwiftInterfaceBuilderOpaqueTypeProvider`）、SwiftPrinting（`SwiftDeclarationPrinter+Headers`）、SwiftThunkAnalysis（`ThunkTypeNodeBuilder`）、SwiftSpecialization（`ConformanceProvider`、`GenericInstantiation`、`GenericSpecializer`、`GenericSpecializer+StaticSpecialization`、`TypeDefinition+Specialization`）、SwiftDeclaration（`TypeDefinition` 的说明）、SwiftLayout（`ImageUniverse+AssociatedTypeWitnessProjection`、`StaticLayoutCalculator`）、MachOReading（`MachOFile+`、`DyldCache+`）；测试支持 `GenericSpecializationFixture` 加 `TiedParameterPair`；CI。
- **验证**：
  - JHs-Mac-Studio-Ultra（Swift 6.4）上 review 时验证过修法：复现测试在 PR 头上全红、修后全绿，全量 2354 个测试全部通过。
  - 落地时在 JHs-Mac-Studio 上重新验证，用的是 CI 的工具链（Xcode 26.6、Swift 6.3.3），依赖钉到与 Ultra 相同的版本（MachOKit 0.54.101、MachOKitExtensions 1.1.2、MachOObjCSection 0.8.109、swift-demangling 0.7.1，只有 swift-semantic-string 链本地的 `next`）。11 个复现套件（含新的 `ConcurrentFileMappingTests`）在 PR 头的源码上全部失败、修后全部通过。`OfflineProjectionDependencyResolutionTests` 写死的归档 cache 本机没有，在沙盒副本里临时改指本机装的 iOS 27.0 模拟器 runtime 里的 cache，同样是 PR 头上失败、修后通过。
  - 全量 `swift test --skip IntegrationTests`：2358 个测试、448 个套件（Ultra 上的 2354 / 447 加上新的 `ConcurrentFileMappingTests`），原始退出码 1。失败的只有 `MultiPayloadEnumDescriptorCacheTests` 的两条（`everyFixtureMultiPayloadEnumRendersALayout`、`noncopyableMultiPayloadEnumLaysOutFromItsResolvedPayloads`）：换回 PR 头的源码，在同一环境里同样两条、同样位置失败，是这台机器上早就有的环境问题（进程内 enum 布局，这批改动不碰；`next` 上也是这样）。另有早已登记的 known issue（`SymbolicManglingIndexTests`）。
  - 渲染 A/B（基线 `beae202d`，候选是这批代码提交的末尾 `f108d5e6`；两侧 release，共用同一份 `Package.resolved`，经构建队列预构建后带 `--skip-build` 跑）：**90 对全部逐字节一致**——归档 cache 15.5 与 26.6.2 各 12 对，iOS 15.5 / 18.5 / 18.6 / 26.5 模拟器 42 对，MachOImage 腿 24 对；iOS 27.0 模拟器的框架在 cache 里、不是文件，那条腿按设计跳过。会改变输出的几条在这些框架与选项组合里都没有触发：第 1 条要外层有一层不声明参数的 opaque 引用，系统框架的 witness 记录里多半已被编译器代换成具体类型；第 6 条只在打开展开字段偏移时出现，A/B 的 CLI 腿不出布局注释、MachOImage 腿不开展开偏移。第 1 条在真实 app 上的效果另用两侧 CLI 对本机的 `/Applications/Xcodes.app` 复核：11599 行的 interface 只有两行不同，都是 `typealias Body` 里的 `TupleToolbarContent<A>` 补上了实参；补出来的类型里露出 5 处本来就解不出的 kind-9 占位符，修前藏在 `A` 后面。
- **关联文档**：review 记录；[ReviewAdjudications.md](ReviewAdjudications.md) A53–A59；四份提案的决策日志（[并发打印](../Evolutions/0066-concurrent-definition-printing.md)、[离线特化](../Evolutions/0069-offline-generic-specialization.md)、[嵌套定义区域](../Evolutions/0068-nested-definition-regions.md)、[嵌套偏移记忆化](../Evolutions/0067-nested-field-offset-memoization.md)）；[OfflineGenericSpecialization.md](OfflineGenericSpecialization.md)、[OpaqueReturnTypeResolution.md](OpaqueReturnTypeResolution.md)、[Modules/SwiftThunkAnalysis.md](Modules/SwiftThunkAnalysis.md)、[Modules/MachODependencies.md](Modules/MachODependencies.md)。
- **对应版本**：0.23.0，随 PR #131 合入。

## 98. 0.23.0 发版

- **时间段**：2026-10-15（单日）。
- **动机**：用户指示「next 合并到 main 发新版本」。自 0.22.0 以来 `next` 多了 53 个提交，即第 87–97 节的工作。`next` 已经在用两个上游未发版的接口（swift-demangling 的 `DemangleOptions.useModuleSelectors`、swift-semantic-string 的 `DefinitionRegion`），按远端依赖编不过，所以先给两个上游发版。用户还问起 MachOObjCSection 那个 sub-cache 的修复是不是合了上游：查下来 0.8.111 只手工移植了上游 `10b3dd5`，上游 8 月就发了的 0.8.2（PR #37）没合，同 PR 的 `ff936fa`（同一镜像挂的多张列表全部读入）也没带上。用户定合上游并发 0.8.200。
- **关键决策**：
  - **① 三个上游先发版。** swift-demangling 0.7.2：0.7.1 之后只新增了接口（`useModuleSelectors`、两个 `firstNodeInDedupedPreorder`），照惯例以 `Merge branch 'next'` 合进 `main`，打空消息的注释 tag。swift-semantic-string 0.5.0：这个库以往每加一个功能升 minor；README 早已写好 Definition Regions，只把安装示例指向 0.5.0，以 `Merge: …` 合进 `main`，打带摘要的注释 tag。MachOObjCSection 0.8.200：合入上游 tag 0.8.2，`MachOFile+.swift` 整个保留 0.8.111 的移植版（fork 的 `_machO(at:)` 返回 `LocatedValue`，不是上游的元组，自动合入的上游写法编不过），依赖保留 MachOKit 0.54.101；新回归测试 `SameImageRelativeListsTests` 合并前两条都失败（`_UTCoreType` 只读出第一张表的 3 个方法），合并后通过。0.8.200 不符合它原来的 `0.8.1NN` 版本号形状，`release.yml` 的 tag 过滤与 `version-check.yml` 同步放宽为百位跟随合入的上游补丁号，见它的提案 0009 决策日志。
  - **② 废弃的读取接口推迟到 0.24.0 再删**（用户选择）。RuntimeViewer 的 `next` 已经迁完，MachOKitUI（`from: "0.19.0"`，会自动解析到 0.23.0）与 swift-decompiler（跟本库 `next`）还没迁。AGENTS.md、术语表、`ReadingContextAbstraction.md` 与文档索引改成 0.24.0，0057 的决策日志补记，Changelog 的 Breaking 写明新期限。
  - **③ 提案与本账本取号。** 随 PR #131 合入的四份提案取号 0066–0069、置为 Implemented；它们在本账本的五节补编为第 93–97 节，移到第 92 节之后；第 87–97 节的「对应版本」改为 0.23.0。
  - **④ Changelog 2,788 字符**，按 `write-release-notes` 一句话一条，超出普通版本 1,500 的预算：这一版有六条破坏性变化（局部类型改名、snapshot 格式 7、删 `TypeDefinition.attributes`、`SymbolicDemangler.isCacheEnabled` 改为常量、`OpaqueTypeResolving` 的新参数、废弃期限顺延）、离线特化与模块选择器等一批新接口，以及三个依赖下限变化。
  - **⑤ 不做发版审查与渲染 A/B**，沿用 0.22.0 的做法：各批合入时都跑过全量测试，涉及渲染的批次跑过 A/B；这次只在只含远端依赖的干净副本上重新验证。
  - **⑥ 版本号。** `Version.swift`、两个 `plugin.json` 改为 0.23.0，README 的安装示例同步；插件 skill 把 `interface --module-selectors`、`dump --enable-module-selectors` 与 snapshot 格式 7 标为 0.23.0 起。
- **落地模块**：`Package.swift`（三个依赖下限）、`Sources/Executables/swift-section/Version.swift`、`AgentPlugins/swift-section/`（两个 `plugin.json`、skill）、`Changelogs/0.23.0.md`、`README.md`、四份提案与两个索引、本账本（第 93–97 节编号、第 87–97 节的对应版本、本节），以及 AGENTS.md、术语表、`ReadingContextAbstraction.md` 与 0057（废弃期限）。
- **验证**：
  - 本库：发版提交经 `git archive` 导出到外置卷上的干净副本，旁边没有兄弟依赖，新鲜 scratch，依赖全部从远端解析（MachOKit 0.54.101、MachOKitExtensions 1.2.0、MachOObjCSection 0.8.200、swift-demangling 0.7.2、swift-semantic-string 0.5.0、swift-capstone 6.0.1、swift-objc-dump 0.8.101），工具链 Xcode 26.6，fixture 用 Xcode 26.6 按 CI 的方式 ad-hoc 签名现编。全量 `swift test --skip IntegrationTests` 共 2442 个测试 / 468 个套件，原始退出码 1，失败的只有本机早已存在的两条 `MultiPayloadEnumDescriptorCacheTests`（`:101` 与 `:130` 的 `enumLayout → nil`，与第 90–92 节相同）。照 `release.yml` 分架构做的 release 构建（`swift-section`）x86_64 与 arm64 都是 0 warning，两个二进制都能运行、`--version` 输出 0.23.0；skill 写到的 55 个 flag 在各子命令的 `--help` 里都找得到。`claude plugin validate`（marketplace 加 `--strict`）通过。
  - 上游：swift-demangling `next` 624 个测试 / 43 个套件、swift-semantic-string `next` 432 个测试 / 60 个套件，原始退出码都是 0。MachOObjCSection 合并后按 CI 的方式（`--skip MachOObjCSectionTests`）173 个测试 / 24 个套件通过，推上 `main` 后 CI 与 Version Check 通过，0.8.200 的 Release 流程按放宽后的 tag 过滤触发并发布了 `objc-section-macos-universal.zip`。上游 PR 自带的 XCTest 在 `MachOObjCSectionTests` 里，它的 `setUp` 读本机不存在的 `~/Downloads/iOS18.5-SwiftUI`，在这台机器上跑不起来（CI 也跳过这个目标），同一行为由 `SameImageRelativeListsTests` 覆盖。
- **关联文档**：[Changelogs/0.23.0.md](../../Changelogs/0.23.0.md)；MachOObjCSection 的[实现说明](https://github.com/MxIris-Reverse-Engineering/MachOObjCSection/blob/0.8.200/Documentations/Internal/RelativeListsAcrossSubCacheFiles.md)。
- **对应版本**：0.23.0。

## 99. Swift 6.4 的 borrow / mutate 访问器与关联类型上的 `~Copyable`

- **时间段**：2026-10-10 写成，2026-10-16 找回并合入 `next`。
- **动机**：抓 Swift 论坛近期帖子评估影响时，顺着 2026-08-31 的「6.4 实现状态汇总」实测出两个缺口：只声明 SE-0507 `borrow` / `mutate` 访问器的属性、下标与协议要求在 interface 与 dump 里整个消失；SE-0503 的 `associatedtype Element: ~Copyable` 印成 `associatedtype Element`。用户：「修一下」。
- **关键决策**：**① borrow / mutate 全链认**：符号索引把 `vb` / `vz` 当作成员与全局变量的访问器符号，`AccessorKind` 加两个 case，`DefinitionBuilder` 把 `borrow` 当读访问器选声明节点，访问器块按 `hasBorrowAccessor` / `hasMutateAccessor` 印 `{ borrow mutate }`。**② 关联类型的抑制只能推断**：查编译器源码确认二进制不记录这个声明（IRGen 只给泛型参数发反向要求），改由本镜像里该协议 extension 签名上的 `Self.X: ~Copyable` 证明；实测只有主关联类型留得下这种证据，用户在「推断」与「不修、只记成限制」之间选了推断。结论不进 ABI 快照。**③ `yielding borrow` / `yielding mutate` 不做**，等 SE-0474 落地。**④ 测试现场用 Swift 6.4 编 fixture**：CI 的 Swift 6.3 编不出 `borrow`，`SymbolTestsCore` 也不能动；找不到 6.4 工具链就跳过。**⑤ 找回再合入**：10-10 的改动一直只暂存、没有提交，工作树在 10-12 到 10-15 之间被删。分支一次都没提交过，`merge-base --is-ancestor` 把它判成「已合并」。10-16 从对象库里一个不可达的临时提交加当天对话记录里的三处文档修改恢复，rebase 到 0.23.0 之后的 `next`：`DefinitionBuilder` 改用 `memberSubtree`，关联类型行改用带 `resolver:` 的 `dumpInvertedProtocolsInheritance`。经过见提案决策日志。
- **公开 API 与行为变化**：`AccessorKind` 新增 `.borrowAccessor` / `.mutateAccessor`（**源码不兼容**：RuntimeViewer 的 `RuntimeSwiftSection.swift` 对它穷举 `switch`，合入时同批补上）；`AccessorRepresentable.hasBorrowAccessor` / `hasMutateAccessor`；`ProtocolDefinition.suppressedInvertibleProtocolsByAssociatedTypeName`。
- **落地模块**：MachOSymbols（`SymbolIndexStore` 的成员 / 全局 / 访问器判断）、SwiftDeclaration（`AccessorKind`、`Accessor`、`DefinitionBuilder`、`WrappedPropertyRecovery`、`ProtocolDefinition`）、SwiftInspection（新增 `SuppressedAssociatedTypeInference`）、SwiftPrinting（`AccessorBlockKeywords`、成员打印器、关联类型行）、SwiftDump（`ProtocolDumper`）、SwiftDeclarationRendering（`WrappedValueAccessorSymbol`）、SwiftDiffing（访问器 token）；测试支持新增 `Swift64DeclarationShapesFixture`。
- **验证**（细节见提案决策日志）：
  - 10-10 在 `next` @ `cd248de9` 上：新测试在修复前有 15 处断言失败，修复后全部通过。
  - 10-16 rebase 之后，在 JHs-Mac-Studio 上用 Xcode 26.6 跑，依赖链本地兄弟仓库，内容与已发布版本一致：
    - 全量 `swift test --skip IntegrationTests` 共 2450 个测试 / 470 个套件，失败的只有本机既有的两条 `MultiPayloadEnumDescriptorCacheTests`。
    - 渲染 A/B 以 `b7be58ec` 为基线，90 对全部逐字节一致：两份归档 cache、四个 iOS 模拟器 runtime，加上 MachOImage 腿。
    - macOS 27.0 的 libswiftCore，interface 与 dump 都只多出两处 `: ~Swift.Copyable`。
- **关联文档**：[0070-borrow-accessors-and-suppressed-associated-types](../Evolutions/0070-borrow-accessors-and-suppressed-associated-types.md)、[Modules/SwiftDeclaration.md](Modules/SwiftDeclaration.md)「访问器种类与关联类型的抑制」、[Modules/MachOSymbols.md](Modules/MachOSymbols.md)、`AgentPlugins/swift-section` 的 skill（新增一条读输出的提示）。
- **对应版本**：0.24.0。`AccessorKind` 新增 case 会让下游的穷举 `switch` 编不过，写进了 0.24.0 Changelog 的 Breaking。

## 100. 迁到 swift-capstone 7.0

- **时间段**：2026-10-17，分支 `feature/swift-capstone-7`，swift-capstone 7.0.0 发布后当天合入 `next`。
- **动机**：swift-capstone 7.0 用按架构泛型的不可复制引擎 `Disassembler<AArch64>` 取代 6.x 的类 API，旧 API
  直接删除；它的重写提案约定本库与 swift-decompiler 同批迁移。用户批准该提案：「可以，按你说的开工」。
- **关键决策**：① 只改 `CapstoneThunkDecoder.swift`，`decode` / `decodeFunction` 的签名与 `Data` 入参不变；
  ② 每条指令在 `forEachInstruction` 的闭包里直接转成 `ThunkInstruction`；③ 别名改看 `alias`，写回改看
  `writesBackBaseRegister`，不再靠「编号 + mnemonic」配对与匹配 `]!`；④ 依赖下限从 6.0.1 改成 7.0.0，
  等 swift-capstone 7.0.0 发布才合入。
- **落地模块**：SwiftThunkAnalysis（`Instructions/CapstoneThunkDecoder.swift`）。
- **验证**（细节见提案决策日志）：
  - 发布前对着本地 swift-capstone，以 `swift package edit` 只在 agent 的构建目录里覆盖依赖、不动共享的
    `.worktrees/` 链接。Swift 6.4.2：`SwiftThunkAnalysisTests` 82 个测试，加上间接用到解码器的 5 个套件
    52 个测试；全量 `swift test --skip IntegrationTests` 共 2450 个测试 / 470 个套件全部通过。
  - 发布后在新鲜构建目录里重跑全量，swift-capstone 从远端解析到 7.0.0、capstone 到 6.0.101，其余依赖仍链
    兄弟仓库：2450 个测试 / 470 个套件全部通过。原始退出码都是 0。
  - 坑：`swift package edit` 留下的 manifest 求值缓存会把指向本地 capstone 的路径依赖套到远端 7.0.0 上，
    解析失败；`swift package resolve --manifest-cache none` 一次即可。
- **关联文档**：[0071-swift-capstone-7](../Evolutions/0071-swift-capstone-7.md)、
  [Modules/SwiftThunkAnalysis.md](Modules/SwiftThunkAnalysis.md)「Capstone v6 的解码边界」。
- **对应版本**：0.24.0。对外 API 不变，但依赖图里的 swift-capstone 从 6.x 换成 7.x：同时直接依赖
  swift-capstone 6 的下游会解析失败，写进了 0.24.0 Changelog 的 Breaking。

## 101. 交叉引用分析，第一批

- **时间段**：2026-10-16（单日）。
- **动机**：RuntimeViewer 要做交叉引用（调用者、被调、类型引用），它的提案 0056-cross-references 把分析逻辑定在本库。那份提案的落地第一步先实测了前提：进程内能读没加载的缓存镜像；手写解码扫完整个 macOS 27.2 缓存只要 1–4 秒，比 Capstone 快 25–50 倍；macOS 27 / iOS 27 的缓存把镜像自带的桩收成了全缓存共用的一份。用户批准本库的精简提案（「可以，开始第一批」）后动手。
- **关键决策**：
  - ① 新 target `CrossReferenceAnalysis`：只读进程内的 `MachOImage`，只认 arm64 / arm64e，手写解码、不用 Capstone。
  - ② API 由宿主持有的 `CrossReferenceAnalyzer` 提供，它是进程镜像的快照（整个共享缓存加缓存外已加载的镜像）；位置一律用 `CodeLocation`（镜像序号加未滑动地址），因为缓存外两个镜像的未滑动地址可能重合。提案草图原是一组接收 `MachOImage` 的静态函数，跨镜像解析目标要整张镜像表，所以改了。
  - ③ 跳板形状（GOT 桩、stub island、全缓存共用的 selector 桩）抽成新 target `ARM64InstructionDecoding` 的 `ARM64Trampoline`，SwiftThunkAnalysis 的 `MachOThunkEnvironment` 改用它，行为不变（用户选择共用，否了另写一份）。
  - ④ 没名字的函数照样扫描：缓存里一半函数没有符号，它们发出的调用约占一半。
  - ⑤ 不加全局的按镜像缓存：分析器在自己的生命周期内记住函数表，引用表是值，宿主按 `approximateByteCount` 自己管。
- **落地模块**：`ARM64InstructionDecoding`（新，Support 层）、`CrossReferenceAnalysis`（新，Analysis 层，public product）、`SwiftThunkAnalysis`（`MachOThunkEnvironment` 的两个跳板读取）、`Package.swift`。测试：新 `CrossReferenceAnalysisTests`。
- **实现中的两处修正**：整镜像扫描起初也记住函数表，扫完一遍 macOS 27.2 缓存常驻 1.5 GB，改为临时建表；整表并发扫描的峰值又让分配器留下 1.2 GB 脏页（活对象只有一两 MB），新增只留命中引用的 `references(to:inImageAt:)`，同样扫完全缓存后约 170 MB。另曾为懒绑定加过一处退回导入名的防护，探针实测 dyld 加载时就绑好槽，防护是死代码，撤掉后留哨兵测试。
- **验证**：JHs-Mac-Studio-Ultra（macOS 27.2、Xcode 27.2、Swift 6.4.2），新 scratch，依赖全部从远端解析，fixture 链主检出现编的那份（`Tests/Projects` 无改动）。`CrossReferenceAnalysisTests` 20 个测试通过，其中 `callSitesMatchCapstone` 抽样 400 个 AppKit 函数与 Capstone 逐条对照调用与跳出函数的跳转，`wholeImageScansKeepNoFunctionTable` 改前红、改后绿。`SwiftThunkAnalysisTests` 82 个通过，含经 stub island 解析的离线 iOS 缓存测试。全量 `swift test --skip IntegrationTests` 跑了两次：改跳板识别后 2,458 个测试 / 471 个套件，最终代码 2,462 个 / 473 个，原始退出码都是 0，跳过的只有 3 个默认关闭的研究探针。release 基准：建分析器 0.02 秒，每个镜像都建整表 28 核 1.6–1.8 秒、4 线程 5.9 秒，`init` 的调用者（预筛出 2,759 个镜像）28 核 1.5 秒。渲染 A/B 未跑：这批不碰 demangle、打印、索引与读取栈，只换了 thunk 分析认跳板的实现，由它的测试覆盖。
- **接入时的修补**：RuntimeViewer 第 3 步查 `-[NSObject description]` 的调用者一条都没有，追到缓存里的传统 `objc_msgSend` 发送——缓存构建器把读 selector 引用改写成了 `adrp` / `add` 出字符串地址，第一批没认，这些发送全被当成对 `objc_msgSend` 的普通调用。补认这种形态（回归测试改前红、改后绿），并补上预筛「不漏」的抽样测试（此前只测了「筛得够狠」）。另加 `functions(containing:)`，给一批结果起名不留函数表。
- **关联文档**：[0072-cross-reference-analysis](../Evolutions/0072-cross-reference-analysis.md)、Modules/CrossReferenceAnalysis.md、[Glossary.md](../Glossary.md)「cache-shared stub」、RuntimeViewer 的 [0056-cross-references](https://github.com/MxIris-Reverse-Engineering/RuntimeViewer/blob/next/Documentations/Evolutions/0056-cross-references.md)。
- **对应版本**：0.24.0。

## 102. 交叉引用分析，第二批：起名、类引用、Swift 类型引用与宿主预读

- **时间段**：2026-10-17 – 2026-10-18；2026-10-19 合入 next，提案编号 0072。
- **动机**：第一批只认符号表里的名字，而 macOS 27.2 缓存里一半函数起点没有符号；类型引用也还没有。动手前两个只读探针实测了起名来源、类引用与按 mangled 名字实例化在 27.2 上的真实形态，第二批据此重定（见提案「第二批的设计」）。
- **① 起名（已落地）**：符号表之后依次取导出表、ObjC 方法表、Swift 元数据（访问器、singleton 完成函数、带 `Tq` 的虚表实现），起名时按镜像按需读，扫描不读。导出表一项就给全缓存 140 万个无名起点起了名。`CodeFunction.Name.swiftMethod` 换成 `.swiftMetadata(mangledName:)`。
- **寄存器跟踪的汇合点（已修）**：第一批按指令顺序读，汇合处沿用最后一条路径的值（`-[NSString stringByAppendingString:]` 的 `copyWithZone:` 接收者被说成 `self`）。改为状态沿着分支走：快照随前向分支带到目标处，汇合处取交集，循环头忘掉调用方保存的寄存器。快照是 `SIMD32` 定长值，release 下整表扫描开销约 10–20%。
- **② ObjC 类引用（已落地）**：一个值是不是类对象，看它所在的镜像列没列它（直接读 `__objc_classlist` 与 `isa`）；取类地址的指令记为 `.reference` 种类的引用，目标带类对象的位置（全缓存 1.9 万个类名不止一个镜像定义，多是 Mac Catalyst 变体）。类字面量接收者经 `objc_opt_self` 也认得；super 发送的类取同一函数里 `__objc_superrefs` 的载入，分类方法、无符号的方法都对，Swift 的不记。类预筛认定义镜像在类与元类地址上的全部符号：4% 的跨镜像引用走 `__NSConcreteStackBlock` 这类别名。类索引起初经 `MachOImage.objc.classes64` 建，让整表扫描慢了一倍，改为直接读；最终整表扫描 +17%。
- **③ Swift 类型引用（已落地）**：三种来源——调用元数据访问器、取访问器或值类型元数据的地址、按 mangled 名字实例化（27.2 上是 V2：名字在 `x1` 指向的 `{偏移, 长度}` 记录里）。表按描述符位置归档；类型查询比描述符位置与名字里的符号引用，只有标准库与导入的类型才解开名字——其他类型在名字里一定是符号引用，四个镜像逐个核对过。key 取自 `…Mn` 符号，描述符上下文拼出的 key 在受约束扩展与扩展里的 private 类型上会偏。性能：整表 2.1 → 3.0 秒；途中参数里修改扫描器的写法让 Swift 每次复制整个扫描器，一度 95 秒。协议的类型引用不在这一批。
- **预筛的 Swift 缺陷（已修）**：缓存 4,113 个镜像只有 245 个留着 Swift 未定义符号，第一批按导入符号的函数预筛对 Swift 函数会丢掉其余镜像里的跨库调用者（只用 C 函数测过）。Swift 符号改按链接关系（直接链接或经再导出）预筛，新增 `imageIndices(linkingImageAt:among:)`、`imageIndices(callingFunctionAt:symbolNames:among:)`；RuntimeViewer 查调用者要改用后者。
- **审查与修复（10-17）**：两批全部提交审一轮（[审查记录](../../Roadmaps/2026-10-17-cross-reference-analysis-review-findings.md)，不修或暂缓的登记在 [ReviewAdjudications](ReviewAdjudications.md) A62–A68）。修了：寄存器跟踪漏作废的写入（变址读写的基址、原子指令、成对寄存器、SVE / SME 里写通用寄存器的指令等，判断改成纯函数 `RegisterFile.registersWritten(by:)`，SwiftThunkAnalysis 的两个跟踪器同修）；预筛连同别的镜像改名再导出的名字一起比（缓存 12 个镜像 1,438 条，新增 `reexportedNames(ofSymbolsNamed:inImageAt:)`）；缓存外镜像取 dyld 的加载路径，安装名另建一张表；类型查询的 demangle 不再驻留。循环头与跳转表落点保留 `x19`–`x28`（A5）量过：错 0.02%–0.04% 的引用，精确做法多花 35%–60% 的扫描时间，用户定为已知局限（A68）。
- **④ 宿主预先准备（10-18）**：`CodeReferenceIndex`（`referenceIndex(ofImageAt:)`）按目标分组、名字只存一份、偏移存 32 位，只留查调用者与类型引用会读的引用，AppKit 21 MiB 对整表 67 MiB，回答与过滤扫描逐条相同。第一次查询还要现读的几样也交给宿主提前读：`prepareNames(inImageAt:)`（AppKit 0.29 秒的三个起名来源、类名与类型符号）、`preparePrefilters()`（链接关系与改名再导出表，只用调用线程），`approximateByteCount(ofImageDataAt:)` 计入宿主的预算，`releaseImageData(exceptForImagesAt:)` 只放掉别的镜像的。能不读的不读：按 key 找类型只算同名类型的 key，判断导出与否在导出表里按名字查。验证：`CodeReferenceIndexTests` 6 个、`PreparedImageDataTests` 5 个、`SwiftTypeReferenceTests` 新增 4 个。
- **关联文档**：[0072-cross-reference-analysis](../Evolutions/0072-cross-reference-analysis.md)、Modules/CrossReferenceAnalysis.md、RuntimeViewer 的 [0056-cross-references](https://github.com/MxIris-Reverse-Engineering/RuntimeViewer/blob/next/Documentations/Evolutions/0056-cross-references.md)。
- **对应版本**：0.24.0。

## 103. builtin 叶子布局以二进制为准

- **时间段**：2026-10-20（单日），分支 `fix/builtin-leaf-layouts`，当天合入 `next`。
- **动机**：核对 `KnownLayoutTable` 的数值在 libswiftCore 的 `__swift5_builtin` 段里有没有。实读 macOS 26.7 的 libswiftCore：段里没有 `Swift.Int` 这类条目，只有 58 条 `Builtin.*` 叶子记录和少数不透明类型；冻结表的每个值都能沿 libswiftCore 的字段记录推到这些叶子，数值一致。核对时发现引擎从来没用上这些叶子记录，兜底表还有错值和缺项。
- **关键决策**：
  - ① 不在运行时改成「能访问依赖闭包就优先用计算结果」。表里的类型都是 `@frozen`，64 位 Apple 平台上算出来只会和表一样；改了不会更准，反而要先修叶子问题（否则 `Bool` 立刻变成 XI 0）、每个镜像都要把排在 libswiftCore 前面的依赖全部索引一遍，回退条件也得改成「算不出就回退」。用户批准改为：冻结表照旧先查，把「表与二进制一致」写成测试，同时修叶子记录与兜底表。
  - ② `BuiltinTypeLayoutIndex` 给 `Builtin.*` 记录按 builtin 名（`Builtin.Int1`）建 key。6 月那次修复按 demangle 出的限定名建 key，只照顾了 nominal 记录，叶子记录落回裸 mangling（`Bi1_`），求解器按 `Builtin.Int1` 查，从第一版起就没命中过。
  - ③ 兜底表对齐二进制与 IRGen：`Builtin.Int1` 的 XI 从 0 改为 254；`Builtin.RawUnsafeContinuation` 从 XI 1 改为饱和（IRGen 把它当成不为 null、避开低 4 GiB 的 aligned pointer）；补上 `FPIEEE16`、`Job`（同上一类）、`Executor`（两个字，16 字节）、`NonDefaultDistributedActorStorage`（与 default actor 一样 12 个字）。只补字段里真会出现、又没有记录的叶子：`IntLiteral`、`Vec*`、`UnsafeValueBuffer` 只出现在 libswiftCore 的字段里，由记录回答；`ImplicitActor` 不会是存储属性的类型。
- **落地模块**：SwiftLayout（`BuiltinTypeLayoutIndex`、`StaticTypeLayoutResolver` 的 `builtinPrimitiveLayout`、`KnownLayoutTable` 的文档注释）；测试新增 `StandardLibraryLeafLayoutTests`，并加进 CI 的套件过滤列表。
- **输出变化**：离线 dump / interface 的布局注释里，`Float16`、`StaticBigInt` 字段与 SIMD 存储类型的 `Builtin.Vec*` 字段不再是 unknown；`_Concurrency` 的 `UnownedJob`、`UnownedSerialExecutor` 能算出来；以 `UnsafeContinuation` 为 payload、带两个以上 empty case 的 enum 不再多一个 tag byte；带自定义 executor 的 distributed actor 的字段偏移能算出来；dump libswiftCore 本身时 `Builtin.Int1` 字段的 XI 从 0 变成 254。冻结表的数值没有变。
- **验证**：
  - 新套件在修复前 25 处断言失败（原始退出码 1），修复后 6 个测试、25 个用例全部通过（退出码 0）。冻结表的一致性检查在修复前只有 `Swift.Bool` 一项对不上（XI 0 对 254），其余各项本来就与 libswiftCore 的元数据一致。
  - 全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio，macOS 26.7，依赖全部从远端解析）：2532 个测试 / 485 个套件，7 处失败，都与本批无关——本机既有的两条 `MultiPayloadEnumDescriptorCacheTests`；`FallbackNamingTests` 与 `SwiftTypeReferenceTests` 共 4 处，它们按 macOS 27.2 缓存挑的镜像在 26.7 上不存在，且 CrossReferenceAnalysis 不依赖 SwiftLayout；`SharedCacheResolveSwiftConcurrencyTests` 的计时断言 1 处，单独重跑通过。
  - 用 0.23.0 的 CLI 与本分支的 CLI dump 宿主缓存里的 libswiftCore 与 libswift_Concurrency（`--emit-type-layout`），逐条比对布局注释：变化全部落在 builtin 叶子字段上——libswiftCore 多出 80 条注释、libswift_Concurrency 多出 6 条，数值改变的只有 `Bool._value`、`UnsafeContinuation.context` 与包着它的 `AsyncThrowingStream._Storage.State.continuation`。
  - 渲染 A/B 未跑：这批只改 SwiftLayout 的叶子布局，不碰 demangle、打印、索引与读取栈。
- **关联文档**：[StaticLayoutEngine.md](StaticLayoutEngine.md)「叶子 XI 精确建模」与 builtin 记录的两条实测发现、[Modules/SwiftLayout.md](Modules/SwiftLayout.md)「已知布局表与 builtin 段」。
- **对应版本**：0.24.0。

## 104. 协议约束可选写在各自的关联类型上

- **时间段**：2026-10-20 至 2026-10-21，分支 `feature/protocol-requirement-placement`（PR #135），2026-10-21 合入 `next`。
- **动机**：二进制只记录协议规范化之后的 requirement signature，看不出源码把一条约束写在协议的 `where` 子句还是 `associatedtype` 上，两种写法编译出来完全一样。interface 一直把约束全部集中在协议头的 `where` 子句里，编译器写 `.swiftinterface` 时则挂在各自的关联类型上（`associatedtype Failure: Swift.Error`）。用户要求能在两种写法之间选，前提是两种写法语义完全相同。
- **关键决策**：
  - ① 继承子句只收主语恰好是 `Self.X` 的 conformance / superclass / layout 约束。这三类约束只看主语：主语是从 `X` 起头的成员链（`Self.X.Y`）时，原样写进 `associatedtype X` 的 `where` 子句；主语与本协议的关联类型无关时留在协议的 `where` 子句，即使父类的泛型实参提到了本协议的关联类型（`Sequence` 的细化协议里 `Self.Element: GenericBase<Self.First>` 不挪到 `First`）。same-type 约束两边都看，优先取恰好是 `Self.X` 的一边，其次左边成员链的根，再次右边类型里第一条从本协议关联类型起头的链。只涉及继承来的关联类型的约束，以及 inverse、same-shape 约束，留在协议的 `where` 子句。不照抄编译器：用 Swift 6.3.3 的 `-emit-module-interface` 实测，它把递归协议的 `Self.Child.Leaf: Hashable` 印成 `associatedtype Leaf : Swift.Hashable`，约束变成了更强的 `Self.Leaf: Hashable`。
  - ② 默认保持集中写法，只接 interface（`SwiftDeclarationPrintConfiguration.protocolRequirementPlacement`、`InterfaceRequest.protocolRequirementPlacement`、`interface --requirements-on-associated-types`）。dump 不接；diff / evolution 的协议头固定集中写法，因为它们的 `associatedtype` 行不带约束。
  - ③ 调研时发现，现有输出把约束右侧的复合类型压扁成另一条约束（`Self.Second == [Self.First]` 印成 `Self.Second == Self.First`，`[Self]` 印成 `[A]`），dump 与 interface 都受影响，自 2025-08-21 写下就是这样。单独一个提交修掉：类型参数照旧拼写，其余类型整个交给 resolver，打印前把泛型参数换成两个打印器都拼作 `Self` 的 `.constrainedExistentialSelf`，并去掉成员的协议限定。
  - ④ 语义由往返测试保证：两种写法印出的协议各自重新编译，读回 requirement signature 与原二进制逐条比对；比对基准用通用的 requirement dump，不经被测的协议打印。
- **落地模块**：SwiftDeclarationRendering（`Node+ProtocolSelf.swift`、`dumpProtocolMangledName`、`dumpProtocolContent(resolver:in:)`）、SwiftPrinting（`ProtocolRequirementPlacement`、`ProtocolRequirementPartition`、协议头与关联类型行）、SwiftInterface（diff 的协议头）、SwiftSectionKit、swift-section、agent 插件的 CLI skill。测试新增现场编译的 `ProtocolRequirementPlacementFixture`、`ProtocolRequirementPlacementInterfaceTests`、`ProtocolRequirementRightHandSideDumpTests`（两个套件加进 CI 的过滤名单），Swift 6.4 fixture 新增 `ConstrainedSuppressedElementContainer`。
- **输出变化**：默认写法下只有右侧是复合类型的协议约束变了，从错的变成对的。用改动前的 CLI（10/19 的 next）与本分支的 CLI 生成宿主缓存里五个镜像的 interface 逐字节对比：libswiftCore、Combine、libswift_Concurrency、Foundation 完全相同；SwiftUICore 只有一行不同，正是这个 bug 的真实命中——`AccessibilityOptionalPropertiesKey` 的 `Self.PropertyValue == Self.NonOptionalPropertyValue?` 原先漏了 `?`，读成两个类型相同。新写法只在开关打开时出现，与编译器的写法一致；唯一不同是成员链里套着本协议关联类型的约束挂在链的根上：`Collection` 的 `Self.Indices.Index == Self.SubSequence.Index` 挂在 `Indices` 上，编译器挂在 `Index` 上，两者语义相同。
- **验证**：
  - 新套件全部通过。两次临时变异检查都按预期变红（退出码 1）：退回旧的压扁写法后，复合类型的 12 处断言（dump、interface 各 6 处）、`CompositeRequirements` 的期望文本和两种写法的往返测试全部失败，印出的协议根本编译不过；照抄编译器、把 `Self.Child.Leaf: Hashable` 放进 `Leaf` 的继承子句后，能编译通过，但 `.associatedTypes` 写法的往返测试因读回的约束集合不同而失败。
  - 三个实现提交各自检出后都构建通过，对应套件通过。
  - 全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio，macOS 26.7，Xcode 27.0 / Swift 6.4）：2348 个测试 / 452 个套件跑完，6 处失败都是本机已知的红——两条 `MultiPayloadEnumDescriptorCacheTests`；`FallbackNamingTests` 与 `SwiftTypeReferenceTests` 共 4 处（按 macOS 27.2 缓存挑的镜像在 26.7 上不存在）。另有 `SwiftPrintingTests`、`SwiftSpecializationTests` 两个 bundle 以 SIGSEGV 退出：崩在 `GenericSpecializationTestingEnvironment` 对进程内 SymbolTestsCore 镜像做 `SwiftDeclarationIndexer.prepare()` 时（`ProtocolConformance.init` 经间接指针读到空地址），基线 `7d181357` 在同一工具链下同样崩溃，与本批无关；排除用到这个环境的 6 个套件后，两个 bundle 其余 93 个测试通过。
  - 构建与测试是离线做的：当天 github.com 连不上，新 scratch 解析不了依赖，于是拷用本机另一个 scratch 已下载的依赖仓库和同一份 `Package.resolved`（35 个包，全部是远端发布版）。这份解析只在 Swift 6.4 下一致，所以当时没有在 CI 的 Xcode 26.6 上跑，review 时补跑了，见下面最后一条。
  - 渲染 A/B 没有按完整流程跑（这批不是大重构），改为上面五个宿主镜像的 interface 逐字节对比。
  - code review（2026-10-21，`/code-review high`，8 条发现）：只有第 1 条要改。`ProtocolRequirementPlacement.associatedTypes` 的文档注释和本节的关键决策 ① 把规则说宽了，实现本身与提案、编译器一致。两处改了措辞（PR 描述同改），fixture 加 `SubjectOnlyRequirements`，用测试钉住「conformance / superclass / layout 约束只看主语」：Swift 6.3.3 的 `-emit-module-interface` 对同一源码也把这条约束留在协议头上；在沙盒里临时让 superclass 约束也看右侧（旧措辞的说法），只有这条新用例变红，往返测试照样通过。其余 7 条登记在 [ReviewAdjudications.md](ReviewAdjudications.md) A69–A75。用 CI 的工具链（Xcode 26.6 / Swift 6.3.3，依赖从远端重新解析）在 PR 头和修正后各跑一次两个新套件与 `DumpAndInterfaceRequestTests`、`CommandRequestMappingTests`：都是 45 个测试全部通过，退出码 0，只跑了 debug。修正只动了测试和一段文档注释，全量测试没有重跑。
- **关联文档**：提案 [0073-protocol-requirement-placement](../Evolutions/0073-protocol-requirement-placement.md)；review 记录 [2026-10-21-pr135-review-findings](../../Roadmaps/2026-10-21-pr135-review-findings.md)。
- **对应版本**：0.24.0。

## 105. dump 与 interface 标出私有声明来自哪个源文件

- **时间段**：2026-10-25 至 2026-10-26，分支 `feature/private-declaration-source-files`，2026-10-26 直接合入 `next`（没有开 PR）。
- **动机**：0063 把「反推 private discriminator 来自哪个源文件」搬进了本库（`SwiftPrivateDiscriminators`），但只有 RuntimeViewer 的 `Private` 标签在用。`swift-section dump` 只印 discriminator 原文，interface 连它也不印：SymbolTestsCore 里两个文件各声明的 `private struct PrivateDoppelganger`，在 interface 里印出来一模一样。
- **关键决策**：
  - ① 新开关 `--emit-private-source-files`，两个子命令同名，请求字段 `emitsPrivateDeclarationSourceFiles`，默认关闭。
  - ② 声明上方加一行注释（`// CodingKeys is declared in Codable.swift`），两条输出用同一套写法（`SwiftDeclarationRendering` 的 `PrivateDeclarationSourceFileComments`）；哈希用的模块与声明打印的模块不同时写出模块，还原不出的附上 discriminator。只标外层没有的 discriminator：私有类型的成员和嵌套类型不重复，公开类型的私有成员标出自己的文件。interface 里嵌套定义的外层是它的父定义，与打印层级无关，因为 `marksNestedDefinitions` 要求单独打印与从父定义里摘出来的逐字相同。
  - ③ 打印前对整个镜像批量反推一次（`recoverSourceFiles(ofEveryDeclarationIn:)`），名字、成员符号、全局声明里的 discriminator 一起搜；逐个声明去问的话，每个还原不出的都要把五步候选全部算一遍。候选不变。
  - ④ 接缝放在 `SwiftDeclarationRendering`（`PrivateDeclarationSourceFileProviding` 与新的结果类型 `PrivateDeclarationSourceFile`），index 遵循它。搜索的结果类型没有挪下来，因为 RuntimeViewerCore 开了 `MemberImportVisibility`。
  - ⑤ dump 本来没有索引器，打开开关时另建一个只为读名字，并留到 dump 结束：它最后一次释放会回收自己建的缓存，其中有 dump 读成员的符号索引。
- **落地模块**：SwiftDeclarationRendering、SwiftPrivateDiscriminators、SwiftDump（各 dumper）、SwiftPrinting（打印器）、SwiftInterface（全局块）、SwiftSectionKit、swift-section、README 与 agent 插件的 CLI skill。
- **输出变化**：关闭时逐字节不变。打开后只多注释行，interface 另多一条进度提示，照它的老规矩走 stdout。本机 macOS 27.2 的 cache、release CLI：

  | 镜像 | dump 关 → 开 | interface 关 → 开 | 名字里的 discriminator | 还原不出 |
  |---|---|---|---|---|
  | Foundation | 3.9 → 8.6 秒 | 9.1 → 9.7 秒 | 142 | 20 |
  | SwiftUICore | 8.2 → 25.5 秒 | 12.6 → 27.7 秒 | 553 | 58 |
  | SwiftUI | 11.8 → 58.1 秒 | 19.9 → 61.0 秒 | 840 | 167 |

  多出的时间几乎全在搜还原不出的那些：第 3、5 步按 discriminator 各算一遍。
- **验证**：
  - 新套件全部通过：`PrivateDeclarationSourceFileCommentsTests`（写法与该标哪些）、`PrivateDeclarationSourceFileRequestTests`（两条输出端到端，SymbolTestsCore 加 `LocalTypeFixture`）、`PrivateDiscriminatorSourceFileIndexTests` 新增的两条（批量入口、provider），`NestedDefinitionRegionContractTests` 新增打开注释的变体（两种读取路径），`CommandRequestMappingTests` 的两个 flag。两个新套件加进了 CI 的过滤名单。
  - 每个实现提交各自构建通过、对应套件通过；`SwiftDumpTests`（105）、`SwiftInterfaceTests` 与 `SwiftPrintingTests`（357）的快照基线一个都没改。
  - 全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio-Ultra，macOS 27.2，默认的 Xcode 27 / Swift 6.4，远端依赖，fixture 链主检出那份 Xcode 26.x 编的）：22 个测试包、2565 个测试全部通过，原始退出码 0。
  - 渲染 A/B（开关关闭）：基线是 `next@122cfd2f` 的 `git archive` 沙盒，两侧共用一份 `Package.resolved`、各编一个 release CLI；存档 cache 26.6、15.5 与 iOS 15.5 / 18.5 / 26.5 模拟器 runtime，54 对 dump / interface 全部逐字节一致。进程内（MachOImage）那条腿没跑，理由在提案的决策日志里。
  - 插件：`claude-isolated plugin validate` 对插件目录与 marketplace（`--strict`）都通过；skill 里提到的每个 flag 都能在各子命令的 `--help` 里找到。Codex 的 `validate_plugin.py` 本机没有，没跑；插件清单没改，只改了 skill 正文。
  - 开发中自查出一处：interface 起先只在嵌套打印时排除父定义的 discriminator，违反 `marksNestedDefinitions` 的契约，已改为任何层级都比父定义（见提案决策日志）。
- **关联文档**：提案 [0074-private-declaration-source-files](../Evolutions/0074-private-declaration-source-files.md)；[Modules/SwiftPrivateDiscriminators.md](Modules/SwiftPrivateDiscriminators.md)。
- **对应版本**：0.24.0。

## 106. 包装类型读取器的识别

- **时间段**：2026-10-13 至 2026-10-26，分支 `fix/wrapped-reader-recognition`，2026-10-26 直接合入 `next`（没有开 PR）；MachOKitExtensions 同日发 1.3.0。
- **动机**：MachOKitUI 把 `MachOImage` / `MachOFile` 包成 `MachOImageSource` / `MachOFileSource` 交给本库，在 MachOViewer 里查看已加载镜像的 Swift section 时进程崩溃：`Fatal error: Negative value is not representable`（`SymbolicDemangler`，0.22.0 第 320 行）。本库判断读取器种类时写死了具体类型（next 上 16 个文件共 38 处，加上 MachOKitExtensions 的 `asMachOImage`），包装类型一处都走不进对应的路径。崩溃的那处把落在更低地址镜像里的 opaque type descriptor 存成负偏移再转 `UInt64`；其余各处不崩，结果却悄悄变差：符号按原值入索引、成员地址从 shared region 起点算、三个 ObjC 索引为空，不转发 bind / rebase 的文件包装还会让 interface 读到未解析的 chained fixup 原值而段错误。
- **关键决策**：
  - 接口放 MachOKitExtensions 1.3.0：泛型协议 `MachOReaderWrapper`（`associatedtype Base`、`var base`）加三个取法：`underlyingReader`、`asMachOImage`（放宽为看穿包装）、`asMachOFile`（新增）。先后否决两种设计：按具体类型各开一个协议（`MachOImageBacked` / `MachOFileBacked`），以及 `MachORepresentableWithCache` 上的封闭枚举 `MachOReaderKind`。两者都把库认识的读取器写进了扩展点，用户自定义一个读取器类型就得改库，违反开闭原则。
  - 38 处写死的判断改走三个取法。另外三处同样认不出包装：`objcImplementationClassReader` / `swiftSectionReader` 改为退到 `underlyingReader`；`FieldLayoutRenderable` 对包装类型给默认实现（七个静态 witness 转给 `Base`），包装写一个空遵循即可进打印器；`DependentMemberProjection` 去掉会丢掉包装结果的 `as? MachO` 回转。`bindRebaseResolver` 先问读取器自己，再问 `underlyingReader`。
  - `SymbolicDemangler` 的 opaque 节点值由 `context.runtimePointer(at:)` 决定：能给出本进程指针就存绝对地址，否则存偏移；读节点值的两处用同一个判据。偏移转不成 `UInt64` 时这个引用当作解析不了，不再 trap。
  - 按类型静态约束的 API（`GenericSpecializer`、`DependencyClosure`、`ImageUniverse+DependencyClosure`）不动，持有包装类型的宿主自己传 `base`。
  - `AGENTS.md` 加一条规则：判断读取器种类只用三个取法、不写类型转换；`ReaderKindCastScanTests` 扫描 `Sources/`（`TestSupport` 除外）防止写死的转换回来。
  - 合并前核查发现 `WrappedReaderDemanglingTests` 依赖宿主的 cache 布局：「至少一个引用落在 SwiftUI 下方」只在 SwiftUICore 映射在 SwiftUI 下方时成立，这是 macOS 27 起的布局，macOS 15 与 26 都放在上方（26.6 上 SwiftUICore 在 `0x22d953000`，SwiftUI 在 `0x1b594e000`）。于是拆开：「声明的包装与镜像逐节点相同」在任何宿主上跑，只要求至少出现一个 opaque 引用；落在下方的引用改作「不声明的包装不 trap」那条的前提，按已加载 cache 的镜像表判断布局，只在 SwiftUICore 位于下方时启用。`ReaderKindCastScanTests` 与 `WrappedReaderInterfaceTests` 只读源码和 fixture，进 CI 名单；另两个套件读系统 cache 或把 SwiftUI 加载进进程，留在本地。
- **落地模块**：MachOReading（`MachOContext`）、MachOSymbols（`SymbolIndexStore`、`SymbolValueOffsetConverter`、`MachO+Symbol`）、SwiftInspection、SwiftLayout（`ImageReference`）、SwiftThunkAnalysis（`ObjCMethodThunkReferences`）、SwiftIndexing、SwiftDeclarationRendering、SwiftPrinting（`InterfaceHeader`）、MachOTestingSupport（`ForwardingMachOReader`）；MachOKitExtensions（`MachOReaderWrapper.swift`）。
- **验证**：
  - 新测试，修复前都确认是红的：`WrappedReaderDemanglingTests`（子进程 SIGTRAP → 通过）、`WrappedReaderInterfaceTests`（测试进程 SIGSEGV → 包装与裸读取器的 interface 逐字节相同）、`WrappedReaderSymbolTests`（272 + 1 + 3 处失败 → 通过）、`ReaderKindCastScanTests`（列出 38 处 → 通过）。MachOKitExtensions 自己的 23 个测试全过。
  - 全量 `swift test --skip IntegrationTests`（JHs-Mac-Studio-Ultra，Xcode 27 默认工具链，`USING_LOCAL_DEPENDENCIES=1`；本机 swift-demangling 与 MachOObjCSection 的 `next` 落后远端，沙盒里用各自远端 `next` 的导出副本）：2400 余个测试，原始退出码 0，但 `Arm64eSignedVWTPointer` 的 strip 探针红了一条；同一构建单独重跑 3/3 通过、基线也通过，与本次改动无交集，按偶发处理。
  - 渲染 A/B（基线为 next `956b4e09` 加 MachOKitExtensions 1.2.0）：**96 对全部逐字节一致**——归档 cache 15.5 与 26.6 各 12 对，iOS 15.5 / 16.4 / 17.5 / 18.5 / 26.5 模拟器 48 对，MachOImage 腿 24 对。
  - 落地验证，在把 `next@7adbe83c` 合进功能分支后的最终 tree 上跑（JHs-Mac-Studio-Ultra，macOS 27.2，Xcode 26.6，只走远端依赖、MachOKitExtensions 1.3.0，fixture 按 CI 的方式 ad-hoc 签名）：全量 `swift test --skip IntegrationTests` 2574 个测试 / 493 个套件全部通过，原始退出码 0，`WrappedReaderDemanglingTests` 的两条都跑了。渲染 A/B 的基线是 `next@7adbe83c`，两侧依赖只有 MachOKitExtensions 不同（1.2.0 对 1.3.0）：**96 对全部逐字节一致**，各腿对数同上，MachOImage 腿是 macOS 27.2 的进程内镜像。
- **关联文档**：提案 [0075-wrapped-reader-recognition](../Evolutions/0075-wrapped-reader-recognition.md)、[ReadingContextAbstraction.md](ReadingContextAbstraction.md)「包装类型读取器」一节、术语表 [reader wrapper](../Glossary.md)、`AGENTS.md` 新增的读取器种类规则。
- **对应版本**：0.24.0。0.23.0 发版时它还在等 MachOKitExtensions 1.3.0，没有跟上。依赖下限：MachOKitExtensions 1.3.0（2026-10-26 已发版）。下游：MachOKitUI 升级后给两个包装类型各加一行 `MachOReaderWrapper` 遵循，并删掉 `demangleTypeNode` 里的特判。

## 107. 0.24.0 发版

- **时间段**：2026-10-25 至 2026-10-26。
- **动机**：用户要求审核 `next` 是否适合发版，看过审核结论后批准按建议发 0.24.0。自 0.23.0 以来 `next` 多了第 99–106 节的工作：borrow / mutate 访问器与关联类型上的 `~Copyable`、swift-capstone 7、交叉引用分析、builtin 叶子布局、协议约束的写法、私有声明的源文件注释，以及包装类型读取器的识别。审核期间 `next` 又合入第 105、106 节，验证随之补到最终代码上。
- **关键决策**：
  - **① 废弃的读取接口再推迟到 0.25.0**（用户按建议批准）。MachOKitUI 的 `main`（`from: "0.19.0"`，会自动解析到 0.24.0）与 swift-decompiler 的 `main`（跟本库 `next`）都还在调用，这一版删除会让它们下次解析时编不过。AGENTS.md、术语表、`ReadingContextAbstraction.md` 与文档索引改成 0.25.0，0057 的决策日志补记，Changelog 的 Breaking 写明新期限。
  - **② evolution「看不见的版本」不进这一版**（用户按建议批准）。提案在 `next` 上是 Accepted，实现留在 `feature/evolution-unobservable-presence`；合进来会带来快照格式 8，要在合并结果上重新验证。
  - **③ 包装类型读取器的修复赶上了这一版**：MachOKitExtensions 1.3.0 在审核期间发版，第 106 节随之合入，依赖下限抬到 1.3.0。
  - **④ Changelog 1,563 字符**，一句话一条，比普通版本 1,500 的预算多 63 个：三条破坏性变化（`AccessorKind` 的两个新 case、废弃期限顺延、swift-capstone 7.0.0 与 MachOKitExtensions 1.3.0 的下限）和五项新接口。
  - **⑤ 更正 README 与 AGENTS.md 的工具链要求**：`swift-tools-version` 自 0.22.0 起就是 6.3（`26c9012f`），两处一直写 Swift 6.2 / Xcode 26.0，改为 Swift 6.3 / Xcode 26.4。README 说 `MetadataReader` 别名只保留一个版本，四个版本后它还在，去掉了这个期限。
  - **⑥ 版本号**：`Version.swift`、两个 `plugin.json` 改为 0.24.0，README 的安装示例同步，product 表补上 `CrossReferenceAnalysis` 和 0.23.0 起就漏掉的 `SwiftPrivateDiscriminators`；插件 skill 把 `interface --requirements-on-associated-types` 与 `--emit-private-source-files` 标为 0.24.0 起。
- **落地模块**：`Sources/Executables/swift-section/Version.swift`、`AgentPlugins/swift-section/`（两个 `plugin.json`、skill）、`Changelogs/0.24.0.md`、`README.md`、`AGENTS.md`、本账本（第 99–106 节的对应版本、本节），以及术语表、`ReadingContextAbstraction.md`、文档索引与 0057（废弃期限）。
- **验证**：都在 JHs-Mac-Studio-Ultra 上做，Xcode 26.6，只走远端依赖，源码是 `git archive` 导出的干净副本，scratch 是新的。
  - 审核起点 `24c39555`：全量 `swift test --skip IntegrationTests` 2541 个测试 / 487 个套件，原始退出码 0，fixture 按 CI 的方式 ad-hoc 签名现编；照 `release.yml` 的 x86_64 与 arm64 release 构建都是 0 warning。渲染 A/B 以 0.23.0 为基线（`--skip-image-part`）：72 对里 18 对不同，外加手动比的 macOS 27.2 SwiftUI / SwiftUICore 4 对，差异全部是第 104 节修掉的三个协议头（`AccessibilityOptionalPropertiesKey` 与 `AccessibilityOptionalPropertyKey` 的 `?`、`PlatformViewRepresentable` 的 `<Self>`、`SliderTickContent` 的 `SliderTick<Self.Value>`）。
  - 最终代码 `ecd7a521`：第 106 节落地时在同一 tree 上跑过全量，2574 个测试 / 493 个套件通过，A/B `7adbe83c` → `ecd7a521` 96 对一致（含 MachOImage 腿）。本节补跑了照 `release.yml` 的双架构 release 构建，编译 warning 为 0，两个二进制都能运行；又跑了 A/B `24c39555` → `ecd7a521`，72 对全部逐字节一致。依赖解析到 MachOKit 0.54.101、MachOKitExtensions 1.3.0、MachOObjCSection 0.8.200、swift-demangling 0.7.2、swift-semantic-string 0.5.0、swift-capstone 7.0.0、capstone 6.0.101、swift-objc-dump 0.8.101。
  - 发版提交：arm64 release 构建的 `--version` 输出 0.24.0；skill 写到的每个 flag 都在各子命令的 `--help` 里；`claude-isolated plugin validate` 对插件目录与 marketplace（`--strict`）都通过。
  - 本机没有 `release.yml` 用的 Xcode 26.4，以 26.6 代替。
- **关联文档**：[Changelogs/0.24.0.md](../../Changelogs/0.24.0.md)。
- **对应版本**：0.24.0。

## 108. 交叉引用分析第二轮审查的修复

- **时间段**：2026-10-27，分支 `fix/cross-reference-review-findings`（worktree `.worktrees/MachOSwiftSection-CrossReferenceReviewFixes`，基于 `next`），当天本地合入 `next`。
- **动机**：对 0.24.0（`0.23.0..0.24.0`，重点是新加的交叉引用分析）做第二轮审查，12 条候选逐条核实，另外发现一条更严重的；用户批准修建议修的五条。详见 [2026-10-27 审查记录](../../Roadmaps/2026-10-27-cross-reference-analysis-second-review-findings.md)。
- **关键决策**：
  - **按平台的地址掩码**：模块六处写死的 Mac 47 位掩码在 iOS 系真机上会留下签名的第 39–46 位，改为统一用 `InProcessContext.addressMask`（改为 `package` 可见），经新的 `StoredPointer.address(in:)`；`AddressMaskScanTests` 防止常量回来。
  - **ld64 改写过的代码**：字面量 `ldr` 记成从已知槽位载入、`adr` 像 `add` 一样报类引用；横向排查发现 ld64 改写过的桩 MachOKit 读不出槽位（第三方 App 里经桩的发送因此一处也认不出），改由 `ARM64Trampoline` 补读；SwiftThunkAnalysis 的解码器同样补上字面量 `ldr`（`ThunkOperation.loadFromSlot`）。复现测试现编 dylib 后按 ld64 的做法改写指令，因为 Xcode 26 的链接器不做这种改写、Xcode 27 不再带 `ld-classic`。
  - **libobjc 的发送入口**：`objc_alloc_init` 等八个入口记成它们代表的发送，按轻量档写了提案 [0076-objc-runtime-send-entry-points](../Evolutions/0076-objc-runtime-send-entry-points.md)，用户批准后实现。
  - **导入类型查询的越界读**：`SwiftTypeIndex.name(ofDescriptorAt:)` 只从类型描述符读名字；审查原本建议的 `describesType` 要为扫到的每个镜像建类型索引，没有采用。
  - **缩写**：`pc` 与全仓库的 `lhs` / `rhs` 改成完整的名字，`AbbreviatedIdentifierScanTests` 钉住；fixture 源码里的 `test(lhs:rhs:)` 是参数标签、进了快照基线，不动。
  - 判为不修或误报的五条登记 ReviewAdjudications A76–A80；横向排查到的两条——MachOKit 的 `StubDecoder` 读不出改写过的桩、单字母的泛型参数——用户定暂不处理，登记 A81、A82；已暂缓的 A64 在 macOS 26.6 上核过仍复现不了，补记。
- **落地模块**：CrossReferenceAnalysis、ARM64InstructionDecoding、SwiftThunkAnalysis、MachOReading（`InProcessContext`、`AddressArithmetic` 的参数名），以及 `lhs` / `rhs` 改名涉及的 SwiftInspection、SwiftDeclaration、SwiftIndexing、SwiftDeclarationRendering、SwiftDiffing、MachOResolving、MachOSymbols、MachOSwiftSection、MachOFixtureSupport。
- **验证**：
  - 每条修复都先写了修复前会失败的测试。前四条的 9 个测试在原始代码上一起跑过一次，全部失败（导入类型查询那条的子进程以 SIGBUS 结束），两个只核对扫描逻辑本身的测试通过；第 2 条的两组测试（16 个用例）在前四条修好、它自己还没修的代码上全部失败。这两轮在公司的 Mac Studio（macOS 26.6）上跑，交叉引用与 thunk 分析两个测试目标里其余测试都过，只有 4 个本机原本就红的（按 macOS 27.2 的缓存挑镜像）。
  - 全量 `swift test --skip IntegrationTests` 按用户要求改到 JHs-Mac-Studio-Ultra 上跑（macOS 27.2，Xcode 26.6，只走远端依赖，版本与 0.24.0 发版审计相同：MachOKit 0.54.101、MachOKitExtensions 1.3.0、MachOObjCSection 0.8.200、swift-demangling 0.7.2、swift-semantic-string 0.5.0、swift-capstone 7.0.0；fixture 用发版审计时按 CI 方式 ad-hoc 签名编的那份）：2588 个测试 / 497 个套件全部通过，原始退出码 0。0.24.0 时是 2574 / 493，多出的 14 个测试、4 个套件是这次新加的；整个缓存上的 selector 预筛测试加了 `isKindOfClass:`，也通过。
  - 渲染 A/B 没有跑：打印、索引与读取层的改动只有运算符与闭包参数的改名和 `InProcessContext.addressMask` 的可见性，行为不变，由全量测试覆盖。
- **关联文档**：审查记录、提案 [0076-objc-runtime-send-entry-points](../Evolutions/0076-objc-runtime-send-entry-points.md)、Modules/CrossReferenceAnalysis.md「libobjc 的发送入口」「链接器改写过的代码」与「两种桩布局」、[Modules/SwiftThunkAnalysis.md](Modules/SwiftThunkAnalysis.md)、ReviewAdjudications A64、A76–A82。
- **对应版本**：0.25.0。

## 109. 只剩 `@objc` thunk 或 initializing entry point 的成员

- **时间段**：2026-10-27，分支 `fix/thunk-only-objc-members`（worktree `.worktrees/MachOSwiftSection-ThunkOnlyMembers`，基于 `next` b4d76a3b），当天合入 `next`。
- **动机**：逆向 Xcode 27.2 菜单栏助手的会话报来 issue #137：`Xcode Service` 里 `MenuBarPanelWindow.canBecomeKey` 这类成员在 dump 与 interface 里都不见了，只有 `nm` 能看到。triage 发现范围更大：7 个类、22 个 `@objc` 成员只剩 `To` thunk，`__objc_classlist` 里的普通类也一样；另有 9 个 class initializer 只剩 initializing entry point，interface 里也不见（issue #138）。成员模型只从实现符号（和提案 0054 的 `Tq` 替身）建成员，整模块优化删掉实现符号后就无从建起。用户批准本库与 MachOObjCSection 两边并行开工。
- **关键决策**：
  - 沿用提案 0054 的替身成员符号：照实现符号的样子造（mangled 名、成员树），偏移用镜像留下的入口。thunk 去掉 `To` 与 `objCAttribute`；initializing entry point 把 `constructor` 改写成 `allocator`、`fc` 换成 `fC`，因为 builder、vtable 槽、ObjC 方法表与 ABI 身份都按 allocator 记。
  - 符号索引给 `To` thunk 加第四个成员索引，存 thunk 自己的行；原来只记成员名的标记表不变。
  - #138 并入同一份提案：thunk 替身里的 `init` 来自 `…fcTo`，依赖模型先接受 initializing entry point。
  - 造替身之前先按名字查实现符号是否存在，没被优化掉的镜像几乎不付代价；结构相等的去重仍是最终判据。
  - 泛型类与 stub-list 类的 ObjC 方法表（`override` 与显式 selector 的证据）另立提案，与 MachOObjCSection 协作：那边让 `ObjCInterfaceIndexer` 接受宿主补进来的类，本库从 Swift 元数据算出这些类的 `class_ro_t`。
  - ABI snapshot 格式版本加一。
  - 顺带修掉一个旧问题：一个 initializer 有 `@objc` thunk，整个类的 initializer 都被打成 `@objc`（0.24.0 把 `NSHostingView` 的泛型 `init(rootView:)` 印成 `@objc override init(rootView:)`）。改为按每个 initializer 自己的 thunk 名判断；横向排查发现重载的方法有同一个问题（Swift-only 的重载也被打成 `@objc`），一并改为按符号名判断。
- **落地模块**：MachOSymbols（第四个成员索引与查询）、SwiftDeclaration（`StandInMemberSymbols`、`indexMembers`、`ClassDispatchLookups` 的去重键挪走）、SwiftIndexing（extension 成员）、SwiftDump（`[ObjC Thunk]` 一节）、SwiftDiffing（格式版本）、MachOTestingSupport（`ThunkOnlyMemberFixture`）。
- **验证**：都在 JHs-Mac-Studio-Ultra 上跑（Xcode 26.6，远端依赖）。
  - 修复前：只有测试的提交上 7 个暴露问题的测试全部失败（24 处），3 个只核对前提的测试通过；两处 `@objc` 误标的测试在各自的修复之前也都失败。
  - 修复后：新增两个套件 11 个测试通过；全量 2599 个测试 / 499 个套件，唯一的变化是 SymbolTestsCore interface 快照里三个泛型 initializer 不再带 `@objc`，快照已更新。
  - `Xcode Service`：与 `next` 基线对比，dump 只增不减，interface 只删掉两个误标的 `@objc`；报告里的成员全部打出，地址是 thunk 或 `fc` 的地址。
  - 渲染 A/B：96 对里 61 对一致、35 对不同，逐对归了类：dump 全是新增；interface 的差异是补回的成员、去掉不可能成立的 `@objc`（随之有几处 `final`）、属性补回了访问器。细节见 [ThunkOnlyObjCMembers.md](ThunkOnlyObjCMembers.md)「验证」。
  - 顺带看到两个与本次无关的旧问题，未修，另开 issue：#139（property wrapper 识别把下划线开头的普通存储属性当成 backing storage，打出 `@Swift.String? var phase: Any?` 这种属性，SwiftUICore 的 `TextAnimator` 等）；#140（dump 给类方法的 ABI 墓碑槽打 `class func static …`，关键字重复）。
- **关联文档**：提案 [0077-thunk-only-objc-members](../Evolutions/0077-thunk-only-objc-members.md)、[ThunkOnlyObjCMembers.md](ThunkOnlyObjCMembers.md)、[ObjCMemberRecovery.md](ObjCMemberRecovery.md)「边界与已知限制」、[DescriptorOnlyVTableMembers.md](DescriptorOnlyVTableMembers.md)「什么时候不补」、[Modules/MachOSymbols.md](Modules/MachOSymbols.md)、[Modules/SwiftDeclaration.md](Modules/SwiftDeclaration.md)、ReviewAdjudications A13 的 2026-10-27 复核。
- **对应版本**：0.25.0。
- **补记（2026-11-10，分支 `fix/specialized-initializing-entry-points`）**：Xcode 27.2（Swift 6.4.2）成了 Ultra 上的默认工具链后，`-O -wmo` 把夹具 `InitializingEntryOnlyHolder.init(values:)` 的初始化入口也只留成函数签名特化副本（`…tcfcTf4gn_n`），`fc` 与 `fC` 都没有了，interface 里这个 initializer 消失，`ThunkOnlyObjCMemberTests` 红 4 处（`next` 基线同样红）。符号索引加第五个索引，按 initializer 归档初始化入口的特化副本；替身构建在 `fc` 与 `fC` 都没有时从副本造 initializer（名字去掉 `Tf…` 后缀，`specializedInitializerName(of:)`）。测试的前提改成两种形状都认，地址测试取实际留下的入口，另加名字推导的单元测试（`SpecializedInitializerNameTests`）；ABI snapshot 格式升到 11。验证在 Ultra（Xcode 27.2）上：`ThunkOnlyObjCMemberTests` 8 个全过，全量 `swift test --skip IntegrationTests` 原始退出码 0。细节见 [ThunkOnlyObjCMembers.md](ThunkOnlyObjCMembers.md)「Swift 6.4：initializer 只剩签名特化副本」。

## 110. 没有 class object 的 Swift 类

- **时间段**：2026-10-27，分支 `feature/objc-classes-without-class-objects`（worktree `.worktrees/MachOSwiftSection-ClassesWithoutClassObjects`，基于 `next` d68e6c10），当天合入 `next`。
- **动机**：issue #137 的 ObjC 侧。泛型类、父类在别的 resilience domain 的类、父类是本模块泛型类的类都不在 `__objc_classlist` 里，`swift-section objc` 列不出它们，本库的 ObjC 方法表也读不到它们，`Xcode Service` 的 `MenuBarPanelWindow<A>` 的 `canBecomeKey` 这类覆写因此只有 `@objc`、没有 `override`。用户批准本库与 MachOObjCSection 两边并行开工；MachOObjCSection 新增了让宿主补进类的 `ObjCSuppliedClass`（它那边的提案 0014，随 0.8.201 发布）。
- **关键决策**：
  - 新的 `SwiftClassWithoutClassObjectIndex` 从类型描述符读出三种类的 `class_ro_t`：泛型类从 generic metadata pattern 的 extra-data pattern（照运行时 `initializeClassMetadataFromPattern` 的偏移算法），Resilient 策略从 `ResilientClassMetadataPattern`，Singleton 策略从静态的 incomplete metadata。绝对指针一律经 MachOObjCSection 的读取器解。
  - 名字：泛型类用 Swift 限定名加泛型参数（模板里的名字是空指针），另外两种用 `class_ro_t` 里的运行时名。父类给运行时名的地方都给运行时名，链能接着走；别的镜像里的 Swift 父类只给 Swift 写法，链在那里断（运行时名要用旧式 mangling 拼，本库没有旧式 remangler）。
  - 交给 MachOObjCSection 的是全部泛型类与 `__objc_stublist` 登记的类：编译器只给有 ObjC 祖先的非泛型类登记 stub，MachOObjCSection 给它们写的注释也是这个意思。本库自己的方法表不过滤。
  - Singleton 类的 stub 是非公开的，只有完整 stub 的私有符号 `…CMt`，isa 字段在它后面一个字；`…CMs` 别名只给公开 stub 定义（起初按 `…CMs` 找，测试抓到后用探针确认）。
  - 祖先解析器在进程内也按名字到已加载的镜像里找 ObjC 父类：没有 class object 的类只有父类的名字。起初把这一点记成已知限制，已有的「进程内与文件打印出同样的声明」测试红了，于是补上。
  - 打印父类名起初用了 `.interfaceType` 预设，它去掉泛型实参，`MenuBarLabelHostingView` 的父类读成了 `SwiftUI.NSHostingView`；改用 `.interface`，fixture 加了一个父类是别的模块泛型类的例子。
- **落地模块**：SwiftInspection（`SwiftClassWithoutClassObjectIndex`、`ObjCClassMethodIndex` 的查询与祖先链、`ObjCAncestorResolver` 的进程内按名字查找）、MachOSymbols（按名字查符号偏移）、SwiftIndexing（`ObjCSuppliedClass.swiftClassesWithoutClassObjects(in:)`、provider 查 `suppliedClassGroup(forName:)`）、SwiftSectionKit（两处构造 ObjC 索引器时传入）、MachOTestingSupport（`ClassesWithoutClassObjectsFixture`）；依赖 MachOObjCSection 升到 0.8.201。
- **验证**：都在 JHs-Mac-Studio-Ultra 上跑（Xcode 26.6，远端依赖）。
  - 修复前：只有测试的提交（4212fe49）上 4 个行为套件全部失败（16 个测试、20 处断言），其中一处是剥过符号的泛型类成员被 `final` 还原误标成 `final`。
  - 修复后：目标套件与相关的 ObjC 成员恢复套件 12 个、74 个测试通过；全量 `swift test --skip IntegrationTests` 2610 个测试 / 502 个套件，唯一的变化是 SymbolTestsCore 的两份快照：interface 里三个继承 `NSObject` 的泛型类，编译器合成的 `init()` 成了 `@objc override init()`，dump 里它们多了 `// ObjC ancestor chain: NSObject` 与 `init` 的覆写注释，与非泛型类一致（快照已更新）。
  - `Xcode Service`：`objc dump` 列出 `MenuBarPanelWindow<A> : NSPanel`（9 个方法，与 MachOObjCSection 那边的测试一致）与 `MenuBarLabelHostingView : SwiftUI.NSHostingView<Xcode_Service.MenuBarLabel>`；interface 里 `MenuBarPanelWindow` 的 8 个 ObjC 成员都成了 `@objc override`。
  - 渲染 A/B：96 对里 66 对一致、30 对不同，都在 SwiftUI 与 SwiftUICore，逐行归类后全部是预期中的改进：interface 只多出 `override`（1576 处）、`static` 改成 `override class`（14 处）、剥过符号的模拟器腿上的 `@objc` 与 12 处显式 selector，没有删掉的声明，也没有类型变化；dump 只多出方法表与祖先链的注释。显式 selector 逐个核过，都与基线对有 class object 的类的判定一致，或是方法表里的真实 selector（`NSHostingView<Content>` 的 `springLoadingHighlightExited:`，看起来是 SwiftUI 的笔误）。两侧渲染耗时相同。细节见 [ClassesWithoutClassObjects.md](ClassesWithoutClassObjects.md)「验证」。
- **关联文档**：提案 [0078-objc-classes-without-class-objects](../Evolutions/0078-objc-classes-without-class-objects.md)、[ClassesWithoutClassObjects.md](ClassesWithoutClassObjects.md)、[ObjCMemberRecovery.md](ObjCMemberRecovery.md)「边界与已知限制」、[ThunkOnlyObjCMembers.md](ThunkOnlyObjCMembers.md)「边界」、[ObjCCommandLine.md](../ObjCCommandLine.md) 第 5 条。
- **对应版本**：0.25.0。

## 111. Swift 声明的 `@objc` 协议与类对 ObjC 协议的遵循

- **时间段**：2026-10-28，分支 `feature/swift-declared-objc-protocols`（worktree `.worktrees/MachOSwiftSection-SwiftDeclaredObjCProtocols`，基于 `next` 5f09ca46），当天合入 `next`。
- **动机**：RuntimeViewer 会话转来的需求，样本是 Xcode 的 DVTFoundation。Swift 源码声明的 `@objc` 协议在 `dump` 与 `interface` 里都不出现：编译器不给它生成 protocol descriptor，本库只从 protocol descriptor 认协议。同一个原因带出第二个缺口：ObjC 协议没有 witness table，类对它的遵循也没有 conformance record，interface 里 Swift 类对任何 ObjC 协议的遵循全部丢失（`class DVTIconReference: __C.NSObject` 少了 `DVTResourceReference, NSCopying`）。用户决定两件一起做。
- **关键决策**：
  - 本镜像声明了哪些以 `__swift5_fieldmd` 里 kind 为 `ObjCProtocol` 的 field descriptor 为准，`protocol_t` 的 IsSwift 位不算证据：Swift 会给引用到的别的模块协议生成带这一位的副本，clang 经 `-Swift.h` 生成的副本这一位是 0。配对只看名字。
  - 要求没有任何 Swift 符号（探针确认，与访问级别、library evolution 无关）。有本镜像的类实现时照抄那个成员；没有时移植 ClangImporter 的 `omitNeedlessWords` 从 selector 推出 Swift 名，再加一步去掉 Swift 插入的 `With`，用 `@objc(selector)` 钉住（用户决定，先用探针拿真实 importer 的输出核对过）。
  - 找实现者时 Swift 类的成员表要按 Swift 全名取：按运行时名取的是 ObjC 类的表，strip 过的镜像里联结不上 Swift 类的成员——测试在 strip 变体上红了才发现。
  - 同一模块里的 extension 被编译器并进类自己的 `class_ro_t`，只有 extension 别的模块的类才生成 category（探针确认）。类头部列 `class_ro_t` 的协议；每个 category 打成 `extension X: P {}`，范围因此从「本镜像的类」改成所有 category。隐含的协议（类遵循的 Swift 协议继承的 ObjC 协议）按遵循记录剔除，只认本镜像的 Swift 协议。
  - 导入的协议在 `__C` 里保留 ObjC 名（`__C.NSObject`），与编译器的 mangling 和现有输出一致，不加 `Protocol` 后缀。别的模块改过名的协议只对「Swift 生成、本镜像不认领」的记录名到依赖闭包里找，只查带反射元数据的镜像，锁外建索引。
  - 独立的 `ObjCProtocolDefinition`，不动 `ProtocolDefinition`；新增 `ExportStatus.declarationHasNoSymbol`。类头部的协议与 category 遵循只在单版本 interface 里打，diff、evolution 与 ABI 快照都不收录。
- **落地模块**：MachOSwiftSection（`fieldDescriptors`、`FieldDescriptor.actualSize`）、SwiftInspection（`SwiftDeclaredObjCProtocolIndex`、`ObjCProtocolRecord`、`ObjCTypeEncoding`、`ObjCImporterNaming`、`ObjCProtocolRequirements`、`ObjCRuntimeNames`、`ObjCProtocolAdoptionIndex`、`ObjCAncestorResolver` 的跨镜像协议查找）、SwiftThunkAnalysis（`ObjCProtocolWitnesses`）、SwiftDeclaration（`ObjCProtocolDefinition`、`ObjCCategoryConformance`、`TypeDefinition.objcProtocolNames`、`ExportStatus.declarationHasNoSymbol`）、SwiftIndexing（`objcProtocolDefinitions`、`allObjCProtocolDefinitions`、`objcCategoryConformances`）、SwiftPrinting / SwiftInterface（协议声明、类头部、category 遵循）、SwiftDump 与 SwiftSectionKit（`protocols` 与 `protocolConformances` 两段、类的 `// ObjC protocols:` 行）、SwiftLayout（`ObjCProtocolIndex` 认改过名与嵌套的协议）、MachOTestingSupport（`SwiftDeclaredObjCProtocolsFixture`）。
- **验证**：都在 JHs-Mac-Studio-Ultra 上跑（Xcode 26.6，远端依赖）。
  - 全量 `swift test --skip IntegrationTests`：510 个套件、2648 个测试全部通过；已有测试只动了 SymbolTestsCore 的两份快照（新增三个 `@objc` 协议的声明与一个类头部的协议）与 `ExportStatusTests` 的穷举 `switch`。
  - 渲染 A/B（基线 `next` 5f09ca46）：96 对里 32 对一致、64 对不同，逐行归类全部在预期内——769 处类头部只多了 ObjC 协议，35 行是挪到协议声明后面的 protocol extension，1979 行新增是协议声明、注释与 category 的 `extension`；没有删掉或改动任何已有的声明。两侧渲染耗时持平。
  - DVTFoundation：11 个协议都打出来，`DVTIconReference` 的头部是 `__C.NSObject, DVTFoundation.DVTResourceReference, __C.NSCopying`。细节见 [SwiftDeclaredObjCProtocols.md](SwiftDeclaredObjCProtocols.md)「验证」。
- **后续修复（2026-10-29）**：分支 `fix/private-objc-protocol-bare-names`。私有协议在 interface 的声明头里、以及 dump 不带父名时的名字里带出了私有鉴别器，是 RuntimeViewer 验收时在 AppKit 的私有协议 `TextShadowViewControllerDelegate` 上看到的（`@objc protocol (TextShadowViewControllerDelegate in _05EA…) {`）。两处都改成与 Swift 协议的声明头一样只打裸名；ABI diff 路径与无名局部类型的位置名有意显示鉴别器，不动。fixture 原先没有私有的 `@objc` 协议，现在补了一个文件级 private 的，interface 与 dump 各加一条回归测试，修复前这两条都红。列举全部协议的五处断言也补上了它，四种读取情形（完整文件、strip 过的文件、已加载镜像、没有反射元数据的文件）都认得出这个协议。Ultra 上（Xcode 26.6，远端依赖）全量 `swift test --skip IntegrationTests` 510 个套件、2660 个测试全部通过。改动只影响私有 `@objc` 协议的名字，不算大重构，没有跑渲染 A/B。
- **关联文档**：提案 [0079-swift-declared-objc-protocols](../Evolutions/0079-swift-declared-objc-protocols.md)、[SwiftDeclaredObjCProtocols.md](SwiftDeclaredObjCProtocols.md)、[ObjCMemberRecovery.md](ObjCMemberRecovery.md)、[Modules/SwiftDeclaration.md](Modules/SwiftDeclaration.md)。
- **对应版本**：0.25.0。

## 112. MachOObjCSection 下限抬到 0.8.202：macOS 11 的 dyld cache 读出正确的方法名

- **时间段**：2026-10-28，直接在 `next` 上改。
- **动机**：用户想看 AppKit 从 macOS 11.0 起的 Objective-C API 演进。对卷上 52 个归档 cache（11.0.1 → 27.2）跑 `objc snapshot` 与 `objc evolution` 时发现，11.0.1–11.7 里类与分类的方法名全部读错：每个版本约 7.6 万个成员里有 4.8–4.9 万个 selector 带控制字符，其余看似正常的是空串或单个字符，与 12.0.1 一个都对不上；协议的方法、属性、ivar、父类与协议遵循都是对的。演进报告因此在 11.7 → 12.0.1 报出约 4.7 万处移除、5.3 万处新增。根因在 MachOObjCSection：方法列表的 flag `0x40000000` 在 macOS 11（dyld-832、objc4-818，objc_opt v15）里表示 selector 偏移从 name 字段自身算起，macOS 12（dyld-940、objc4-838，objc_opt v16）起才改为从 cache 的 selector 基址算起。macOS 11 的 cache 没有这个基址，读取器以 0 兜底，就从 cache 开头去读。这个兜底从 MachOObjCSection 最初支持 cache 方法列表时就在。
- **关键决策**：
  - 修复放在 MachOObjCSection，由负责那个仓库的会话完成：按 objc 优化数据的版本选基址（v16 与新格式用 selector 基址，v12、v13、v15 从字段自身算起，读不到优化数据时方法名留空、不再猜），进程内路径在 macOS 12 / iOS 15 之前的系统上同样从字段自身算起。发了 0.8.202。
  - 本库只抬下限、不改代码：`objc` 子命令经 SwiftSectionKit 调 MachOObjCSection，本库读方法列表也都经它的 `methods(in:)`，没有第二份同样的解码。
- **落地**：`Package.swift`（MachOObjCSection `"0.8.202" ..< "0.9.0"`）。MachOObjCSection 的 tag 0.8.202 指向 `e804bd1`（`next` 与 `main` 都在这个提交上），修复提交是 `f40359a`，回归测试 `DyldCacheRelativeMethodNameTests` 读 11.0.1、12.0.1、13.0 的 AppKit。
- **验证**：都在 JHs-Mac-Studio-Ultra 上跑（macOS 27.2，Xcode 27.2，远端依赖）。
  - `swift package update machoobjcsection` 只把 MachOObjCSection 从 0.8.201 换成 0.8.202，`workspace-state.json` 里是 `remoteSourceControl`、revision `e804bd1`；release 构建的 `swift-section` 0 warning。
  - 用它对 52 个版本的 AppKit 重做快照，与已安装的 0.24.0 release 版的快照逐一比较：每个版本带乱码的 selector 都是 0；11.x 的类、协议与分类集合不变，约 1,860 个容器的方法名改对了（NSView 1,731 个成员，有 `initWithFrame:` 与 `drawRect:`）；12.0.1–13.7 完全一致；14.0 起只多出 11–35 个容器，都是第 110 节交给 MachOObjCSection 的没有 class object 的 Swift 类，共有容器的成员没有差异。
  - `objc diff` 11.7 → 12.0.1 降到 1,193 行移除、1,402 行新增（含类与协议本身的行），与 MachOObjCSection 那边直接读 cache 的结果一致；52 个版本的演进报告里，11.x 各步只有几十到一百多处变化。
  - 没有跑全量测试：本地 `next` 上的 7e42d054 改了 SymbolTestsCore 的源码，而这个 worktree 链接的 fixture 二进制是 8 月 27 日编的，已经过期，全量跑会出与本次无关的红。本库测试用到的输入（宿主 macOS 27.2、带 selector 基址的新格式 cache、fixture 里经 selref 的方法列表）走的解码路径都没有变。
- **对应版本**：0.25.0。发版说明要写：`objc` 读 macOS 11 的 dyld cache 时，类与分类的方法名不再是乱码。

## 113. ObjC API 演进的集成测试

- **时间段**：2026-10-28，直接在 `next` 上改。
- **动机**：用户要一套和 Swift 一样的集成测试来检查 Objective-C 的演进。`swift-section objc evolution` 的整条流水线（MachOObjCSection 的 `ObjCInterfaceIndexer` → `ObjCAPISnapshotBuilder` → `ObjCAPIEvolutionBuilder` / `ObjCAPIEvolutionReporter`）原先只能经 CLI 跑，IntegrationTests 里没有对应的人工检查套件。
- **关键决策**：
  - 照 `ABIEvolutionTests` 的结构写：每个版本建一个索引器，和 `objc snapshot` 一样补进没有 class object 的 Swift 类；快照经 JSON 存取一次再交给 evolution；只有两个版本时，附上 `ObjCAPIDiffer` 的结论做对照。ObjC 没有带标注的接口视图，所以产物只有报告和 JSON（`-ObjCEvolution.txt` / `.json`），与 Swift 的产物一起写进 `~/Documents/SwiftInterfaceTests/`。
  - 两个套件都读 AppKit。`DyldCacheTests` 用 Swift 套件默认的三版本轴（15.5 → 26.5.2 → 27.0）；`ArchivedDyldCacheTests` 直接引用 `SwiftEvolutionInterfaceBuilderTestSuite.ArchivedDyldCacheTests` 的 `cachePaths`，版本和标签只在那里维护一份。没有加 27.2：那张表止于 27.0，加进去会让 Swift 的 51 版测试变成 52 版，而它的内存峰值已经贴着 5 GB。
  - `ABIEvolutionTestSuite.MultiVersionDyldCacheImageTests` 里「镜像有 `__swift5_*` 节才上轴」改成可覆写的 `isOnAxis(_:)`，默认行为不变；ObjC 套件改看 `__objc_*` 节，AppKit 在每个 cache 里都有。
  - 不写提案：只加人工检查用的测试，不改产品行为，按低一档处理。
- **落地**：`Tests/IntegrationTests/ObjCDiffing/ObjCAPIEvolutionTests.swift`（新增）、`Tests/IntegrationTests/SwiftDiffing/ABIEvolutionTests.swift`、`Package.swift`（`IntegrationTests` 加 MachOObjCSection 的 `ObjCDiffing`、`ObjCIndexing`、`ObjCInterface`、`ObjCMetadataSource` 四个 product）。
- **验证**：在 JHs-Mac-Studio-Ultra 上（Xcode 27.2，远端依赖）`swift build --target IntegrationTests` 编译通过，原始退出码 0，新文件没有警告。按项目规定，IntegrationTests 不由 agent 运行；同一条流水线已用 CLI 在 52 个版本上跑过（上一节）。
- **对应版本**：0.25.0（只有测试代码，不进发版说明）。

## 114. `objc evolution --interface`：带演进标注的合并 ObjC 头文件

- **时间段**：2026-10-28 至 10-29，分支 `feature/objc-evolution-interface`（worktree `.worktrees/MachOSwiftSection-ObjCEvolutionInterface`，基于 `next` 66c42e8a），10-29 合入 `next`。
- **动机**：`objc evolution` 只输出逐条变化的报告和 JSON，读 AppKit 这种有几千个类的框架时看不出全貌。用户要的是像 Swift 的 `evolution --interface` 那样，直接在头文件上标出演进。
- **关键决策**：
  - 合并和标注的渲染放在 MachOObjCSection（`ObjCEvolutionInterfaceBuilder`），那边的提案和实现由负责那个仓库的会话完成。本库只做接线：CLI 选项、SwiftSectionKit 的请求、集成测试和文档。
  - 声明沿用 `objc dump` 的渲染，这是用户选定的。所以 `--interface` 只接受二进制或 cache，传快照会报用法错误。标注取自同样的快照和 `ObjCAPIEvolutionBuilder`，和报告、JSON 一致。
  - 各版本逐个建索引，交给 builder 后立即释放，不让 N 个索引器同时留在内存里。
  - 可用性宏的平台名按宏自己的写法（`macos`、`ios`、`macCatalyst`、`driverkit`），推断失败有 ObjC 自己的错误类型；`--platform` 不校验拼写，与 Swift 一侧一致。
  - 写文件时补上打印时会加的那个换行，让两种输出的字节完全相同。
- **落地**：SwiftSectionKit（`ObjCAPIEvolutionRequest.Report.annotatedInterface`、`AvailabilityAttributes`、`ObjCAvailabilityPlatformInferenceError`）；CLI（`objc evolution --interface` / `--emit-available` / `--platform` 及错误翻译）；IntegrationTests（`ObjCEvolutionInterfaceTestSuite`，输出 `-ObjCEvolutionInterface.h`）；文档（`ObjCCommandLine.md` 及 `_zh`、README、agent 插件的 skill、术语表里 union interface 一条）。提案见 [0080-objc-evolution-interface](../Evolutions/0080-objc-evolution-interface.md)。
- **验证**：都在 JHs-Mac-Studio-Ultra 上跑（macOS 27.2）。
  - 开发期间（Xcode 27.2，本地兄弟依赖，MachOObjCSection `next` 29f4f9a）：SwiftSectionKitTests 86 个、SwiftSectionCommandTests 110 个测试全部通过，原始退出码 0；`IntegrationTests` 编译通过（按项目规定不运行）。release 构建的 CLI 渲染 AppKit 跨 52 个归档 macOS cache（11.0.1 → 27.2）：193 秒，内存峰值（footprint）1.98 GB；输出 17 万行，其中 26,964 条标注、14,637 处 `API_AVAILABLE`、2,615 处 `API_OBSOLETED`。
  - 用 Xcode 26.6 跑全量测试时编译停在上游：MachOObjCSection 新代码里一个局部常量和它初始化闭包里调用的方法同名，Swift 6.3.3 的类型检查器因此崩溃（`failed to produce diagnostic for expression`），Swift 6.4 能编过。上游改名修复，发了 0.8.204；0.8.203 在修复之前已经打了 tag，保留不动、不用。本库的依赖下限因此直接抬到 0.8.204。
  - 落地前（`next` ad5bc459，Xcode 26.6，远端依赖：MachOObjCSection 0.8.204、MachOKit 0.55.100、MachOKitExtensions 1.3.0、swift-demangling 0.7.2、swift-semantic-string 0.5.0；fixture 用 Xcode 26.6 重新编译、ad-hoc 签名）：全量 `swift test --skip IntegrationTests` 共 2,658 个测试、510 个套件全部通过，原始退出码 0，比第 111 节落地时多出的 10 个正是这次新加的测试。
  - skill 里提到的每个选项都能在 CLI 的 `--help` 里找到。
- **对应版本**：0.25.0。依赖下限：MachOObjCSection 0.8.204。发版说明要写：`objc evolution --interface` 把多个版本合并成一份带演进标注的头文件，`--emit-available` 再补上可用性宏。

## 115. evolution 与 diff 区分「不存在」和「看不见」

- **时间段**：2026-10-24 至 10-25 实现，分支 `feature/evolution-unobservable-presence`（worktree `.worktrees/MachOSwiftSection-EvolutionUnobservablePresence`，基于 `next` 80ef4cc5）；10-29 把 `next` 合进分支解冲突后合入 `next`。
- **动机**：macOS 13.0–14.8 dyld shared cache 里的 SwiftUI 被剥掉了全部 local Swift 符号，非导出的函数、计算属性、初始化器在这些版本里一个都看不到，代码却都在。macOS 27.0 SwiftUI 跨 51 个版本的 evolution 因此有 5,189 条声明在 12.7 和 15.0 都在、中间却显示为缺席，多数印成 `removed in 13.0 · added in 15.0`；对 12.7 和 13.0 做 diff 也会把它们报成删除、判为 breaking。
- **关键决策**：
  - 快照多记两件事：镜像有没有 local Swift 符号（`ABISnapshot.hasLocalSwiftSymbols`），每个靠符号撑起的成员是否导出（`MemberRecord.isExported`）。两者都只是判定用的元数据，不进 key。
  - 被剥的版本里，只靠非导出符号才看得见的成员、以及只由这类成员撑起的普通 extension 记为看不见，不记为删除。一段看不见的版本两侧都在就推断为在（位图画 `◍`），两侧不同就记成区间事件（`removed between 12.7 and 15.0`），挨着轴端的一段不推断（`◌`）。
  - 规则放在 SwiftDiffing 的 `UnobservablePresence.swift`，evolution 与 diff 共用，两个版本时两条路径给出的变化一致；`diff --interface` 的渲染不动。
  - 模型只增不改：`presence` 保留，另加逐版本的状态、区间事件的起点、无事件 lineage 的签名，值为空时不编码，没有被剥版本的轴 `evolution --json` 输出逐字节不变。
  - 快照格式版本加一。起草时是 7 升到 8，合入时 8 已被 0077（thunk-only-objc-members）占用，改为 9；skill 里写明两次升级都在 0.25.0 出去，格式 8 只在开发分支上存在过。
- **落地**：SwiftDiffing（`UnobservablePresence.swift`、evolution 与 diff 的判定、两个文本报告）、MachOSymbols（`SymbolIndexStore.hasLocalSwiftSymbols(in:)`）、SwiftInterface（`EvolutionAnnotation` 的状态与区间、`EvolutionMarking` 的新符号、短语、图例与 `@available` 规则）、SwiftSectionKit（注解着色认 `… between`）、测试 fixture `UnobservablePresenceFixture`、文档（`ABIEvolutionDesign.md` 第六批、`ABIDiffDesignAndLimitations.md` 第 6 节、`Modules/SwiftInterface.md`、术语表 unobservable、agent 插件的 skill）。提案见 [0081-evolution-unobservable-presence](../Evolutions/0081-evolution-unobservable-presence.md)。
- **验证**：
  - 实现期间（JHs-Mac-Studio-Ultra）：全量 `swift test --skip IntegrationTests` 在最终提交上 2,581 个测试全过，原始退出码 0；每次收紧规则都做了变异检验。51 版 SwiftUI 的 `evolution --interface --emit-available` 与 `next` 逐行对比：5,189 条假缺口里 5,097 条（98.2%）变成推断存在，`removed in 13.0 · added in 15.0` 从 5,089 条降到 24 条，峰值内存 4.46 GB 对 4.41 GB。细节见提案决策日志。
  - 合入前（`next` 合进分支之后，JHs-Mac-Studio-Ultra，Xcode 26.6，远端依赖：MachOObjCSection 0.8.204、MachOKit 0.55.100、MachOKitExtensions 1.3.0、swift-demangling 0.7.2、swift-semantic-string 0.5.0；fixture 用 0.24.0 发版审计时编的那份，此后 fixture 源码只改过注释）：全量 `swift test --skip IntegrationTests` 2,700 个测试、514 个套件，只有 `next` 后加的 `AbbreviatedIdentifierScanTests` 抓到本分支代码里的 `lhs` / `rhs`；改名为 `left` / `right` 后重跑该扫描与 SwiftDiffingTests，112 个测试全过，原始退出码 0。
- **对应版本**：0.25.0。发版说明要写：evolution 与 diff 不再把被剥符号版本里看不见的成员报成删除；ABI 快照格式升到 9，旧快照要重新生成。

## 116. 一个版本由一组 image 组成的演进

- **时间段**：2026-10-29，分支 `feature/image-group-evolution`（worktree `.worktrees/MachOSwiftSection-ImageGroupEvolution`，基于 `next` e1221a02），当天合入 `next`。
- **动机**：用户要 ObjC 演进的集成套件支持多个 image。Apple 拆框架时声明在 image 之间搬家（AppKit 的类挪进 UIFoundation、CollectionViewCore，SwiftUI 的类型在 macOS 15 挪进 SwiftUICore），一个版本只读一个 image 时，搬走的报成删除、搬来的报成新增，看不出它们其实没有消失。
- **关键决策**：
  - ObjC 侧由 MachOObjCSection 的会话实现（它的提案 0016，随 0.8.205 发布），本库做 Swift 侧与集成测试；两边约定同一套输入形状（每个版本一个有序的单 image 快照列表）、搬家记录（`ImageMove`，成员跟着容器挪的不另记）与报告文案。
  - 先把改同一批文件、已完成待合并的 `feature/evolution-unobservable-presence` 合进 `next`（第 115 节），再从 `next` 切本分支。
  - 报告、JSON 与联合接口都支持，命令行不接。
  - 顺带修掉单 image 的漏收：SwiftUI 给 SwiftUICore 类型加的、mangling 不带 extension 上下文的成员原先在 SwiftUI 的 interface 与快照里整个消失；现在收进 `extension <类型>`，快照格式升到 10（dump 不经这条路径）。判据收紧过两次：第一版只按名字排除本 image 的类型，SymbolTestsCore 的 interface 快照抓到误收的协议符号与带约束 extension 里的嵌套类型，改成只认「模块 → struct、class、enum 一路下来」的上下文；渲染 A/B 又抓到 image 里带着的别的模块的成员（标准库内联的代码、ClangImporter 给 C 枚举合成的成员），再要求类型的模块是本 image 自己的 Swift 模块。同一模块里没有类型描述符的内部命名空间等原先同样被丢掉的成员也一并收进来。
  - 组里定义了的类型，另一个 image 给它加的普通 extension 并回类型本体比较，否则类型搬家那一版会报成「类型里删掉、extension 里新增」。
- **落地**：SwiftIndexing（`indexExtensions()` 收别的 image 的类型的成员）、SwiftDiffing（`ImageGroups.swift`、`ABIEvolutionBuilder.evolution(ofImageGroups:versions:)`、报告、collision 的 image 名）、SwiftInterface（`InterfaceVersionGroupUnit`、`AnySwiftEvolutionInterfaceBuilder(…, imageGroups:…)`、注解短语与图例）、测试 fixture `ImageGroupFixture`、IntegrationTests（`MultiVersionDyldCacheImageTests.cacheImageNames` 与 SwiftUI + SwiftUICore 的报告和联合接口套件）、文档（`ABIEvolutionDesign.md` 第七批、`Modules/SwiftInterface.md`、术语表 image group、agent 插件 skill 的快照格式一段）。提案见 [0082-image-group-evolution](../Evolutions/0082-image-group-evolution.md)。
- **验证**：都在 JHs-Mac-Studio-Ultra 上跑（Xcode 26.6，远端依赖同第 115 节）。
  - 漏收成员的复现测试（`MembersOfAnotherImagesTypeTests`）在修复前 3 处失败、修复后通过；第一版判据让全量里 SymbolTestsCore 的 interface 快照变红，收紧后转绿。
  - 第一到第三步合在一起：全量 `swift test --skip IntegrationTests` 2,729 个测试、518 个套件全部通过，原始退出码 0；IntegrationTests 编译通过（按项目规定不运行）。
  - 第一次渲染 A/B 抓到别的模块的成员被印成 extension（标准库内联的代码、ClangImporter 给 C 枚举合成的成员）；加上模块判据后，回归测试修复前变红、修复后转绿，全量 2,731 个测试、518 个套件全部通过，原始退出码 0。
  - 第二次渲染 A/B（基线 `next` e1221a02，候选 a0a7dc27，两侧共用一份 `Package.resolved`）：96 对里 77 对逐字节一致，所有 dump 一致；差异只在 SwiftUI、SwiftUICore、Combine 的 interface，全部只增不减，新 extension 全在本 image 自己的模块上，别的模块的 extension 块两侧逐字节一致。macOS 26.6 cache 的 SwiftUI 多出 1,222 行、52 个 extension（`Text.accessibilityTextContentType(_:)` 等）；拆分之前的 iOS 15.5 SwiftUI 也多出 191 行，是没有类型描述符的内部命名空间之类本模块原先丢掉的成员；Combine 多出 `Combine.CombineFeatures` 的一个静态成员。
  - MachOObjCSection 的会话对照两边实现，核出三处不一致：联合接口的 collision 警告没写 image 名、搬家按数组比较、image 名与签名数量对不上时 `zip` 截掉签名。三处各加一条修复前变红的回归测试；最终代码上全量 2,734 个测试、518 个套件全部通过，原始退出码 0。
  - ObjC 的两个集成套件等 MachOObjCSection 0.8.205 发布后接上，依赖下限随之抬到 0.8.205：只把 MachOObjCSection 解析到 0.8.205、其余依赖不变，全量 2,734 个测试、518 个套件全部通过，原始退出码 0；IntegrationTests 编译通过（按项目规定不运行）。
- **对应版本**：0.25.0。发版说明要写：interface 补上本模块里没有哪个定义收到的成员（SwiftUI 给 SwiftUICore 类型加的那批、内部命名空间的静态成员）；ABI 快照格式升到 10；evolution 能以一组 image 为一个版本比较、记录组内搬家（目前经库 API，命令行未接）；MachOObjCSection 的依赖下限是 0.8.205。

## 117. 导出过滤进入标记模式，C 导入类型不再判成未导出

- **时间段**：2026-10-30 至 10-31，分支 `feature/exported-only-marking-mode`（worktree `.worktrees/MachOSwiftSection-ExportedOnlyMarkingMode`，基于 `next` e4b5595c），10-31 合入 `next`。
- **动机**：RuntimeViewer 要加「只看导出的声明」（它的提案 `draft-exported-declarations-filter`）。内容区打开 `printExportedDeclarationsOnly` 就行，Find 的语料却是标记模式打印的，而导出过滤不在标记模式里，开着这个选项照样搜得到未导出的成员。排查中还发现 C 导入类型被判成未导出：它们的描述符是本镜像自己生成的副本，判成未导出会让 `--exported-only --show-c-imported-types` 连 C 类型本身和本镜像给它写的公开扩展一起删掉。
- **关键决策**：
  - C 导入类型在裁决源头改为不给结论（`ExportStatus.declarationIsCImported`，看描述符的模块是不是 `__C` / `__C_Synthesized`），不在扩展那一腿特判；宿主读 `exportStatus` 的地方一起正确。
  - `printExportedDeclarationsOnly` 成为可见性选项 `swift.printExportedDeclarationsOnly`；标记模式下过滤器原本不输出的每一处（三个打印入口、被清空的普通扩展、成员、存储属性、`printRoot` 的全局块与 ObjC category conformance 块）照常打出，只在开关关着时可见；`printRoot()` 在标记模式下也装 `ExportFilterScope`。
  - `DeclarationBlock` 的闭合换行按全量打印的 body 决定，导出过滤会改变 body 的最后一个字节：在打印器里处理（嵌套定义之后的声明全被过滤时去掉末尾换行，交给块补一个条件换行），不改 swift-semantic-string。
  - 2026-10-31 RuntimeViewer 接入时报告：Foundation 的 `LocalePreferences` 没导出、嵌套的 `ICUSymbolsAndStrings` 却导出了（系统框架按导出清单导出，不跟访问级别走），标记打印里从外层取出的这个嵌套定义区域多带了外层的条件，`marksNestedDefinitions` 的契约不成立。现有编码下修不掉，写进契约作为例外（宿主单独打印这种嵌套定义），`ExportedOnlyFixture` 用 `-unexported_symbol` 造出同样形态，契约测试按例外严格检查。
- **落地**：SwiftDeclaration（`ExportStatus`）、SwiftDeclarationRendering（`SwiftVisibilityOption`）、SwiftPrinting（`SwiftDeclarationPrinter+ExportFilter.swift`、`+VisibilityRegions.swift`、`+Headers.swift`、`SwiftDeclarationPrinter.swift`）、SwiftInterface（`printRoot`）、MachOTestingSupport（共享的现场编译模块 `ExportedOnlyFixture`）。
- **关联文档**：提案 [0083-exported-only-marking-mode](../Evolutions/0083-exported-only-marking-mode.md)，[ExportedOnlyInterfaceFiltering.md](ExportedOnlyInterfaceFiltering.md)「C 导入类型不裁决」与「标记模式」两节。
- **验证**：都在 JHs-Mac-Studio-Ultra 上跑（默认 Xcode 27.2，远端依赖）。
  - C 导入类型的复现测试（`cImportedTypeIsNotRuledOnAndItsPublicExtensionsAreKept`）修复前四条断言全红，修复后通过。
  - 投影测试的两个探针：标记模式退回不管导出过滤时三条投影测试都红；不去掉 body 末尾的换行时，`ExportedOnlyFixture` 的四种形态投影到开关打开都印成 `}}`。
  - 全量 `swift test --skip IntegrationTests`（d49bf523）：2,738 个测试、518 个套件，只红 `ThunkOnlyObjCMemberTests` 4 条，原始退出码 1。同一工具链下 `next` e4b5595c 的快照（两侧共用一份 `Package.resolved`）同样这 4 条、同样的行号红；换 CI 的 Xcode 26.6（Swift 6.3.3）它是绿的：现场编译的 fixture 随编译器漂移，是既有问题，不是本分支引入的。IntegrationTests 编译通过（按项目规定不运行）。
  - Xcode 26.6 下本分支编译通过，`ThunkOnlyObjCMemberTests`、`VisibilityRegionProjectionTests`、`ExportedOnlyLibraryEvolutionFixtureTests`、`ExportStatusTests`、`ExportedOnlyInterfaceTests`、`SymbolTestsCoreInterfaceSnapshotTests`、`NestedDefinitionRegionContractTests` 等 9 个套件 44 个测试全过，原始退出码 0。
  - 真实框架探针（临时测试，未提交）：从本机 macOS 27.2 的 dyld cache 读 Combine、SwiftUICore、AppKit，每个定义的标记打印按「过滤开 / 关 × 地址等注释开 / 关」四组配置投影，与直接打印比较：848、14,086、2,879 个定义全部一致，其中 615、9,919、1,503 个有被过滤标记的内容。
  - 未跑渲染 A/B：普通打印的路径在构造上逐字节不变（`.always` 不打标，`VisibilityRegion(.always)` 就是原内容），SymbolTestsCore 的 interface 快照逐字节通过，改动不属于 AGENTS.md 所说的大重构。
  - 与第 118 节的 opaque 修复一起合进本地 `next`（d20ba205）后跑全量：2,743 个测试、519 个套件，同样只红这 4 条，原始退出码 1；合并结果（09684869）用 Xcode 26.6（Swift 6.3.3）连同测试目标编译通过，原始退出码 0。
  - RuntimeViewer 接入后核对：打开 `printExportedDeclarationsOnly` 时，3,996 个 Swift 条目的标记打印投影与内容区直接打印逐字一致；Find 只在开关关着时搜得到未导出的成员。
- **对应版本**：0.25.0。发版说明要写：`ExportStatus` 新增 `declarationIsCImported`（穷举 `switch` 的宿主要补一个分支）；`--exported-only --show-c-imported-types` 不再删 C 类型和本镜像对它的公开扩展；标记模式覆盖 exported-only 过滤，宿主逐个定义打印时要给标记打印器也装 `ExportFilterScope`；`marksNestedDefinitions` 契约有一个例外：被过滤的定义里没被过滤的嵌套定义要单独打印。

## 118. opaque 结果的层号按每个加参数的上下文来数

- **时间段**：2026-10-31，分支 `fix/opaque-parameter-depth`（worktree `.worktrees/MachOSwiftSection-OpaqueParameterDepth`，基于 `origin/next` e4b5595c），当天合入 `next`。
- **动机**：RuntimeViewer 用 Debug 构建给一个静态链接了 FoundationToolbox 的测试 bundle 建 Find 语料时，在 `SwiftInterfaceBuilderOpaqueTypeProvider` 的断言上 trap：`KeychainStorage<Value>.publisher : some Publisher<Value, Never>` 的约束落在 `τ_1_0`，算出的 opaque 层号却是 0。
  - 根因：Debug 构建（`-g -Onone`，driver 因此加上 `-enable-anonymous-context-mangled-names`）把属性的 opaque 类型挂在一个以属性命名的匿名上下文下。这个上下文带着类型的泛型签名，父级却是类型的父级。provider 跳过匿名上下文、只数父链上最近的类型或 extension，于是找不到类型。
  - release 构建同样算错：打出裸 `some`；opaque 参数自己没有约束、类型参数却有约束时（`some Any`），读到类型参数的约束，印出不存在的 `some Storable`。
  - 修好之后在系统框架上做前后对比，又发现同一处的另一个错误，任何构建都有：provider 凭类型节点套没套 `dependentGenericType` 判断声明是否自己开一层，只带上下文 `where` 子句的函数有签名、没参数，被多算一层，打出裸 `some`（SwiftUICore 的 `KeyframesBuilder.buildBlock()`）。
- **关键决策**：
  - 在 `GenericParameterDepthLayout` 加 `make(forOpaqueType:genericContext:in:)`，照运行时 `_gatherGenericParameterCounts` 沿整条父链数层，每个让参数总数增长的上下文开一层，匿名上下文也算。provider 与 opaque 改写（`ReadOpaqueType`，给引用的实参分层、给 kind-9 thunk 的实参取名）都改用它，provider 原先的 `enclosingDepthCount` 与 `declaresOwnGenericParameters` 删掉，`where` 子句那一条随之算对。
  - 属性写在嵌套泛型类型的 extension 里时，它的匿名上下文直接挂在模块下，一次带来被扩展类型的全部参数。这时从匿名上下文的 mangled 名字取出被扩展的类型，按 `…Mn` 符号找到描述符再拆层：先查描述符所在镜像的符号索引；读的是本进程里已加载的镜像时（`MachOImage`，或进程内地址），被扩展类型在别的镜像就经 `dlsym` 找它导出的描述符（跨模块扩展的类型一定是 public 的）。按文件读、类型又在别的镜像时拆不了，返回 nil，provider 打裸 `some`，改写按位置分层：少算一层会印出别的参数的约束，宁可不印。
  - 类型的层布局不动：Swift 不允许在泛型函数里声明类型（泛型类型的方法也算），类型的父链上不会有带参数的匿名上下文。
- **落地**：SwiftInspection（`GenericParameterDepthLayout.make(forOpaqueType:genericContext:in:)`），SwiftInterface（`SwiftInterfaceBuilderOpaqueTypeProvider`），SwiftDeclarationRendering（`ReadOpaqueType`），回归测试 `OpaqueParameterDepthTests`（两个现场编译的模块：一个声明嵌套泛型类型，另一个以 `-g -Onone` 编译、在 extension 里给它加属性；文件读法与进程内读法各打印一次 interface，另核对层布局本身），文档 [OpaqueReturnTypeResolution.md](OpaqueReturnTypeResolution.md) §1.3、[Modules/SwiftInterface.md](Modules/SwiftInterface.md)。
- **验证**：都在 JHs-Mac-Studio-Ultra 上跑。
  - 修复前：两个 exit test（文件读法、进程内读法）都以 `SIGTRAP` 结束，正是 RuntimeViewer 报的那个断言；层布局 6 个声明全错。修复后全部通过，既有的 `OpaqueParameterInMultiDepthExtensionTests` 照旧通过。`where` 子句那条用两份 CLI 在 `-O` 与 `-g -Onone` 编的探针上核过：修复前都是裸 `some`，修复后都印出约束。
  - 最终代码上 opaque 相关的单元测试套件全部通过（SwiftInterfaceTests 5 个套件 18 个测试、opaque 改写 3 个套件 10 个测试、ABI 层 opaque fixture 测试）；其中别的镜像声明的被扩展类型，按文件读印成裸 `some`，进程内读印出约束。
  - Xcode 26.6（CI 的 Swift 6.3）编译通过，opaque 相关的 13 个套件 39 个测试全部通过，原始退出码 0。
  - 合进本地 `next`（d20ba205，与第 117 节的导出过滤在一起）后跑全量 `swift test --skip IntegrationTests`：2,743 个测试、519 个套件，只有 `ThunkOnlyObjCMemberTests` 的 4 条失败，原始退出码 1。这 4 条是默认 Xcode 27.2 现场编译 fixture 的漂移，`next` 基线 e4b5595c 上同样失败，Xcode 26.6 下通过。
  - 前后对比：基线 `origin/next` e4b5595c 与修复分支的 debug CLI，对本机 dyld cache 里 TipKit、Charts、SwiftData、WidgetKit、AppIntents、Combine、SwiftUICore、SwiftUI 各跑 `interface --parse-opaque-return-type` 与 `dump`。16 组输出里 15 组逐字节一致；SwiftUICore 的 interface 只差一行，就是上面 `KeyframesBuilder.buildBlock()` 印出了 SDK 里那个约束（`some SwiftUI.KeyframeTrackContent<A>`）。
  - 合并结果（09684869）用 Xcode 26.6（Swift 6.3.3）连同测试目标编译通过，原始退出码 0。
  - RuntimeViewer 用 Debug 构建核对（对着 d20ba205）：临时改回给整个 Core 测试 bundle 建 Find 语料，4,210 个对象 78 秒建完，断言一次也没触发。同一份 RuntimeViewer 代码配修复前（3323c163）与修复后的本库，Foundation 建语料修复后两次都是 40 秒，修复前一次 42 秒（另一次 77 秒是在机器负载 75 时测的，不算数），没有变慢。它的 Core 与 Packages 测试除满载时的等待超时外都通过，超时的套件单独重跑也通过。
- **后续**：只带上下文 `where` 子句的方法，函数头多印了一个泛型参数表（`static func build<A>() -> … where A: Swift.Hashable`，SDK 写的是 `buildBlock() -> … where Value : …`），修复前后都这样，与层号无关，这次没动。
- **对应版本**：0.25.0。发版说明要写：Debug 构建的镜像里，泛型类型的属性返回 `some` 时，interface 印出它自己的约束，不再印成裸 `some` 或别的参数的约束；只带上下文 `where` 子句的方法返回 `some` 时也印出约束；用 Debug 构建的宿主（RuntimeViewer）不再在这里崩溃。

## 119. 打印器给每条注释标出种类和各段角色

- **时间段**：2026-10-31，分支 `feature/comment-structure`（worktree `.worktrees/MachOSwiftSection-CommentStructure`，基于 `next` 849a0b21），当天合入 `next`。
- **动机**：RuntimeViewer 要在 SourceEditor 面板里把 interface 的注释画成标签，把字段偏移树和枚举布局做成可折叠的（它的提案 `draft-source-editor-comment-annotations`）。定下来的分工是注释的结构由生成器输出，RuntimeViewer 不解析注释文本；而在这之前，每条注释在 `SemanticString` 里只是一个 `.comment` 原子，种类、段、树的层级都没有留下。载体是 swift-semantic-string 新增的注释区域（`AnnotationRegion` / `AnnotationSegment` / `AnnotatedAtom`，已落进它的 `next` 2698750，未发版），ObjC 一侧由 MachOObjCSection 按同一套约定做。
- **关键决策**：
  - 每条注释的文字只在 `StructuredComment` 的工厂里写一次，写成带角色的段。开关 `marksCommentStructure` 关着时，各段拼成原来那一个 `.comment` 原子；打开时拆成一个 `AnnotatedAtom` 的几片，分离时并回那一个原子，所以分离后与关着时的打印逐个相同（文本、span、identifier）。
  - 种类是 `AnnotationRegion.Kind` 的静态成员：本库扩展 21 种公开的，另有 3 种只有 dump 输出、定为 package 级；`note` 来自 swift-semantic-string。跨行的结构用区域的嵌套表达：字段偏移的根区域包住整棵树，每个树节点包住自己的后代；枚举 case 块每行一个子区域；元组的 Type Layout 每个元素一个子区域；条件 witness 每个分支一个子区域。
  - 区域首尾的空白原子由 swift-semantic-string 在分离时裁掉，所以现有 helper 输出的「缩进 + 注释 + 换行」可以整个包进区域，不必重排原子（重排会改变换行字节的可见性标记）。
  - transformer 闭包的输出整个记为一个 `text` 段，按占位符分段留给后续提案。dump 不标记：共享 helper 也改走 `StructuredComment`，但开关只由打印器设置。
  - 开发期依赖 swift-semantic-string 的 `next`（`branch: "next"`），只换这一个依赖，不开 `USING_LOCAL_DEPENDENCIES`，免得把别的兄弟库未发版的内容一起带进来。落地前不带着分支依赖进 `next`：先请它发版（0.6.0），改回 `from: "0.6.0"` 再合并。
- **落地**：SwiftDeclarationRendering（`StructuredComment` 与它的工厂、`AnnotationRegionKind+SwiftComments.swift`、`DeclarationRenderConfiguration` 的 `comment(_:as:)` 与 `commentRegion(_:content:)`、两个字段布局后端、元组的 Type Layout）；SwiftPrinting（`marksCommentStructure`、各个打印点、`InterfaceHeaderBlock`，`bodyAfterNestedDefinitions` 判断末尾换行时改认 `BreakLine` 原子）；SwiftInterface（`printRoot` 的文件头与两个全局块）；SwiftInspection（`summaryFacts`、`formattedFixedByteRuns()`）；MachOTestingSupport（`CommentStructureContract`）。测试有 `StructuredCommentTests`、`CommentConstructionScanTests`、`CommentStructureContractTests`、`CommentStructureShapeTests`、`ConditionalWitnessCommentStructureTests` 五个新套件，`NestedDefinitionRegionContractTests` 多一个变体，六个现场编译 fixture 的套件加了契约断言，新套件都进了 CI 的筛选清单。
- **关联文档**：提案 [0084-comment-structure](../Evolutions/0084-comment-structure.md)，[Modules/SwiftInterface.md](Modules/SwiftInterface.md)「注释结构标记」，[术语表](../Glossary.md)「comment structure」，AGENTS.md 打印器一节的规则行。
- **验证**：都在 JHs-Mac-Studio-Ultra 上跑（默认 Xcode 27.2，远端依赖；两侧的 `Package.resolved` 只差 swift-semantic-string 一项）。
  - 第 1 步只改注释的构造方式，输出不变：全量与 `next` 849a0b21 的快照逐条一致，只多出新套件。
  - 契约测试能抓到漏标：把 `ExportStatusComment` 临时改成不标记，`CommentStructureContractTests` 变红，并列出每一处落在区域外的 `// not exported`。
  - 全量 `swift test --skip IntegrationTests`（718c9f29）：2,773 个测试、524 个套件，只红 `ThunkOnlyObjCMemberTests` 4 条，原始退出码 1。`next` 849a0b21 的快照是 2,743 个测试、519 个套件，红的是同样这 4 条；两边只在多了新测试的两个测试目标上不同。
  - Xcode 26.6（CI 的 Swift 6.3.3）连同测试目标编译通过，受影响的 16 个套件 151 个测试全部通过（包括在 27.2 下红的 `ThunkOnlyObjCMemberTests`），原始退出码 0。条件 witness 的现场编译 fixture 用 26.6 编出来同样读得出两个分支。
  - 渲染 A/B（两侧 release 预构建后带 `--skip-build` 跑，基线是 `next` 849a0b21 的 `git archive` 沙盒，所以基线缓存不可用、两侧都全量渲染）：96 对输出全部逐字节一致，原始退出码 0。覆盖归档 cache 15.5 与 26.6、iOS 15.5 / 16.4 / 17.5 / 18.5 / 26.5 模拟器 runtime、进程内 `MachOImage` 三种读取方式的 dump 与 interface；iOS 27.0 模拟器 runtime 里找不到这些框架文件，两侧都跳过，旧 runtime 里没有的框架（如 15.5 的 SwiftData）同样跳过。
  - 性能（开关关着，量的是每条注释多建一个段数组的开销）：两侧 release CLI 对本机 dyld cache 里的 SwiftUI 打开全部注释选项生成 interface（`--emit-header`、偏移、地址、vtable、展开的偏移树、Type Layout、枚举布局、导出状态、私有声明来源、`--parse-opaque-return-type`），交替各跑两轮。四份输出逐字节一致（14.3 MB）。instructions retired 基线 926.4 G / 927.5 G，本分支 936.1 G / 930.4 G，平均多 0.7%（逐轮 1.1% 与 0.3%，本分支自己两轮相差 0.6%）；峰值 footprint 两侧都在 594–642 MB；墙钟基线 92 / 87 秒，本分支 110 / 87 秒（110 秒那轮机器上别的会话正忙）。开销可以忽略，不改成关着时直接拼字符串。
  - RuntimeViewer 接入后核对（对着本地合并后的 `next` b6c37d31，加 swift-semantic-string 2698750、MachOObjCSection 635fe17）：用测试包里的嵌套 struct、多载荷 enum、open class 打印，开关开与关的文本、span、identifier 完全相等；每条注释都在注释表里、从注释符号开始，区域层层嵌套，出现的 kind 与 role 都在约定清单内；字段树和 case 块在它的 App 里都能收起（RuntimeViewer 提交 c3ad6ca7）。
  - 依赖改回 swift-semantic-string 0.6.0（`fd7e93c`，相对 2698750 只改了 README 与 `docs/AnnotationRegions.md` 各一行）后重新解析、连同测试目标编译通过，受影响的 17 个套件 147 个测试全过，原始退出码 0；全量、A/B 与性能沿用上面的结果。
- **后续**：
  - transformer 模板按占位符分段（见提案「装了 transformer 的注释」）。
  - thunk 读取器不解析两个分支各自直接加载一个类型、编成 `csel` 的可用性条件 witness；interface 路径不用 `memberAddressTransformer`。两条都与本提案无关，见提案「顺带发现」。
- **对应版本**：0.25.0。发版说明要写：`SwiftDeclarationPrintConfiguration.marksCommentStructure`（默认关）给 interface 的每条注释标出种类和各段的角色，宿主用 swift-semantic-string 的 `separatingAnnotationRegions()` 取出注释表；依赖的 swift-semantic-string 下限抬到 0.6.0。

## 120. 离线打印不再每次重建静态布局 provider，dyld cache 的镜像目录进程内共享

- **时间段**：2026-11-03，分支 `feature/static-layout-provider-reuse`（worktree `.worktrees/MachOSwiftSection-StaticLayoutProviderReuse`，基于 `next` 1dcc0c08）。性能修复，用户批准直接做，不写提案。
- **动机**：RuntimeViewer 离线读 dyld cache 里的镜像（`MachOFile`）、打开字段偏移 / Type Layout / 枚举布局注释打印 interface 时极慢。它每次打印前都调 `SwiftDeclarationPrinter.updateConfiguration(_:)`，多数时候配置没变；而 `updateConfiguration` 无条件把记住的静态布局 provider 置回未计算（5fe5eb61，为防止布局开关变了还用旧 provider）。于是下一次取 provider 就重建 `MachOFileStaticFieldLayoutProvider`：新的依赖闭包、新的 `FileDependencyLocator`——它的第一次查询把搜索路径里每个 cache 的约 3,500 个镜像各做一个 `MachOFile`、读一遍平台——再加一个从头惰性索引依赖类型的新 `ImageUniverse`。`MachOImage` 的打印器不建 provider，所以只有离线路径慢。
- **关键决策**：
  - **只在 provider 的输入变了时丢掉它。** 输入只有两样：有没有开关需要 provider（`marksOptionalContent`、`printFieldOffset`、`printTypeLayout`、`printEnumLayout`、`printExpandedFieldOffsets`），以及 `staticLayoutDependencyResolution`。两者合成 `StaticFieldLayoutProviderInputs`（不需要时只记 nil），建 provider 的地方和 `updateConfiguration` 共用这一处判断；建好的 provider 带着它的输入记下，`updateConfiguration` 拿新配置的输入比，不同才丢。5fe5eb61 的保证不变：需要与否变了、解析方式变了都重建。替换配置与 provider 读配置都放进 provider 的锁里，记下的输入一定是建它那份配置的（原先先取配置快照再上锁，中间插进一次 `updateConfiguration` 会留下按旧配置建的 provider）。
  - **dyld cache 的镜像目录每个进程每个 cache 只读一次**（`DyldCacheImageDirectory`，MachODependencies）。目录只存数据：每个镜像的 install path、bare name 与 rank、平台集合、header 的未滑动地址；按根的平台集合过滤出的两张查找表在目录里按平台集合各建一次。键是主 cache 文件的标准化路径加主 header 的 UUID。注册表先在全局锁里取每个 cache 的槽、再在槽自己的锁里读，同一个 cache 的并发首查只读一遍，不同 cache 互不等待。
  - **不共享 `MachOFile` 实例。** MachOKit 的 `MachOFile` 有不加锁的懒状态（`_fullCache`、`_cache`），读取共用一个文件句柄；每个定位器只为自己定位到的镜像、经自己打开的 cache 做新的 `MachOFile`（`FullDyldCache.cacheAndFileOffset(for:)`，与 `machOFiles()` 同样的 cache 文件、偏移与路径），记下来重复交回。目录不持有任何 cache 或映射。
  - **查找结果与顺序不变**：root 自己的 cache 在前、搜索路径按序在后；install path 由第一个有它的 cache 回答；bare name 取所有 cache 里 rank 最好的，平局时前面的 cache 胜、同一个 cache 里先出现的镜像胜；平台过滤照旧。
  - **没有按路径共享 `FullDyldCache(url:)` 的打开**（任务里的可选项）：它的映射表与 symbol cache 也是不加锁的懒状态，`cachedHost` 是先读好再共享的；按路径共享其它 cache 会让并行的根在同一个实例上首次写这些状态，而 RuntimeViewer 的离线路径本来就不重复打开（root 的 cache 用 root 来自的实例，宿主 cache 走 `cachedHost`）。
- **落地**：SwiftPrinting（`SwiftDeclarationPrinter` 的 `StaticFieldLayoutProviderInputs`、`staticFieldLayoutProvider()`、`updateConfiguration(_:)`），MachODependencies（新增 `DyldCacheImageDirectory`，`FileDependencyLocator` 改读它），测试 `StaticFieldLayoutProviderReuseTests`（加进 CI 的筛选清单）与 `DyldCacheImageDirectorySharingTests`，文档 [Modules/MachODependencies.md](Modules/MachODependencies.md) §3、[FieldLayoutRendererReaderSpecialization.md](FieldLayoutRendererReaderSpecialization.md) §2。
- **验证**：都在 JHs-Mac-Studio-Ultra 上跑（默认 Xcode 27.2，`USING_LOCAL_DEPENDENCIES=1`，兄弟库取各自的 `next` 检出）。
  - 修复前：两个新套件都红，原始退出码 1。`StaticFieldLayoutProviderReuseTests` 4 个测试全红（配置不变或只多开一个布局开关时 provider 都换了实例）；`DyldCacheImageDirectorySharingTests` 的共享测试红（未修复的代码临时加了一个返回每个定位器自己索引身份的测试入口，两个定位器各是各的），其余三个照旧通过——参考实现就是旧算法。
  - 修复后两个套件全过，原始退出码 0。把跨 cache 的平局规则临时改成 `<=`，root 的 cache 在前的比对测试变红，证明比对能抓到顺序错误。
  - 宿主 cache 上定位器第一次查询的耗时（仅供参考）：修复前第一个定位器 0.513 秒、第二个 0.273 秒，修复后 0.298 秒与 0.006 秒。
  - MachODependenciesTests、SwiftLayoutTests、SwiftPrintingTests、SwiftDeclarationRenderingTests 四个测试目标 280 个测试全过，原始退出码 0。
  - 全量 `swift test --skip IntegrationTests`：2,781 个测试、526 个套件（比第 119 节多出本次的 8 个测试、2 个套件），只红 `ThunkOnlyObjCMemberTests` 4 条，原始退出码 1。同一次构建配置下在未修改的 `next` 1dcc0c08 上单跑这个套件，红的是同样 4 条（原始退出码 1），是 Xcode 27.2 现场编译 fixture 的旧漂移。
- **对应版本**：0.25.0。发版说明要写：离线（`MachOFile`）打印 interface 时，宿主每次交回同样的布局配置不再重建静态布局引擎；多个根共用同一个 dyld cache 时，cache 的镜像只扫描一次。

## 121. ABI 层的 flag word 改用 `@BitField`，修掉三个读错位的访问器

- **时间段**：2026-11-05，分支 `feature/abi-flag-words-bit-field`（worktree `.worktrees/MachOSwiftSection-ABIFlagWordsBitField`，基于 `next` 463b2209）。提案 [0085-abi-flag-words-bit-field](../Evolutions/0085-abi-flag-words-bit-field.md)；宏本身是 FrameworkToolbox 的提案 0015，随 FrameworkToolbox 0.17.0 发布。
- **动机**：ABI 层照 Swift 运行时的 C++ 头文件手写了 24 个 flag word 类型，其中 17 个在一个整数里混排单比特与多位字段，写法有四种。三个访问器把位读错了：`ExistentialTypeFlags.classConstraint` 与 `ProtocolDescriptorFlags.classConstraint` 只掩码不移位，`FunctionTypeFlags.convention` 把整个字直接转成 `UInt8`。读 `Any` 的 metadata、不限定 class 的协议、任何 escaping 函数类型都会让进程停下；从 2025-10 首次提交起就在，测试为绕开它专门改用 `AnyObject.self`。
- **关键决策**：
  - 17 个类型的访问器改成 `@BitField(bits:)` 声明，位置照抄原来的掩码，逐位对过 Swift 6.4 的 `MetadataValues.h`，除上述三处外没有错位。读的转换由属性的类型经重载决议选出，typealias（`RawValue`、`StoredSize`）与泛型存储（`FunctionTypeFlags<IntType>`）照常可用。
  - 会随编译器增长的 kind 改成可选，认不得的值得到 `nil`（用户选定）：三个 `kind`、两个 `TypeReferenceKind` 字段、`specialProtocol` / `specialProtocolKind`、`dispatchStrategy`、`convention`。单比特的三个 `classConstraint` 与 `ContextDescriptorFlags.kind` 经 `default:` 保持原类型。
  - `GenericRequirementDescriptor.content` 与 `ProtocolConformanceDescriptor.typeReference` 遇到认不得的 kind 照旧停下，换成带说明的 `preconditionFailure`：返回类型没有能装下它的 case，要不停得给 `GenericRequirementContent` / `TypeReference` 加分支，留作后续。
  - `SpecialProtocolKind` 有 `none` case，字段改成可选后裸写 `.none` 意味着 `nil` 且只给警告；全仓库只有 `ExistentialTypeMetadata.representation` 一处，写成 `.some(.none)`。
  - `ClassFlags` 从「每个 case 是一个掩码的枚举」改成 `@FlagSet` 的选项集合，`InvertibleProtocolSet` 也改用 `@FlagSet`，`InvertibleProtocolKind` 留作 `InvertibleProtocolSet.Flag` 的 typealias（raw value 变成 `UInt16`）。`@FlagSet` 生成的成员不在源码里，覆盖率清单不再登记它们。
  - 不迁移：要 setter 的 `MetadataRequest`、存储不叫 `rawValue` 的四处描述符字段、本来就正确的三个纯单比特 `OptionSet`；仓库自己的 `FlagSet` 协议保留。
- **落地**：MachOSwiftSection（17 个 flag word、`ClassFlags`、`InvertibleProtocolSet`、`ExistentialTypeMetadata`、`GenericRequirementDescriptor`、`ProtocolConformanceDescriptor`）；改成可选的字段的调用方在 SwiftInspection、SwiftLayout、SwiftSpecialization、SwiftDeclaration、SwiftDump，dump 里认不得的方法 kind 印成 `[unknown kind, flags 0x…]`；`Package.swift` 要求 FrameworkToolbox 0.17.0；`AGENTS.md` 的 ABI 层一段加了 flag word 的规则。下游 MachOKitUI 的对应改动在它的 `feature/optional-flag-word-kinds`，对新旧两版 MachOSwiftSection 都能编（对本分支的那一版在 Ultra 的沙盒里实测编过）。
- **验证**：都在 JHs-Mac-Studio-Ultra 上用 Xcode 26.6 跑，依赖走远端版本（FrameworkToolbox 0.17.0）。
  - 修复前：新加的 `FlagWordDecodingTests` 三条逐条运行都让进程停下（两条 `Not enough bits to represent the passed value`，一条强制解包遇到 `nil`）；修复后三条都过。
  - 每一步后清空构建产物重编，`MachOSwiftSectionTests` 852 个测试全过（含覆盖率检查）。
  - `ClassFlags`、`InvertibleProtocolSet` 两份照生成器手改的 baseline，用 `regen-baselines` 重新生成后与提交的一致，`git diff` 为空。
  - 全量 `swift test --skip IntegrationTests`：2,784 个测试、527 个套件全过（比第 120 节多出本次的 3 个测试、1 个套件），原始退出码 0。
  - 渲染 A/B（基线 `next` 463b2209，两侧共用同一份 `Package.resolved`）：96 对 `dump` / `interface` 输出逐字节一致——归档 cache 15.5 与 26.6 共 24 对，iOS 15.5–26.5 模拟器文件 48 对，进程内 `MachOImage` 24 对；跳过的都是该运行时里没有的框架。
- **对应版本**：0.25.0。发版说明要写：三个 flag word 访问器不再读错位、不再让进程停下；会增长的 kind 变成可选（源码不兼容，`switch` 要补 `nil` 分支）；`ClassFlags` 从枚举变成选项集合；`InvertibleProtocolKind` 的 raw value 变成 `UInt16`；依赖 FrameworkToolbox 0.17.0。

## 122. 读 dyld cache 时每个文件只映射一次，`@objc` 协议不再先索引整个依赖闭包

- **时间段**：2026-11-05 至 11-06，分支 `fix/shared-cache-file-mappings`（worktree `.worktrees/MachOSwiftSection-SharedCacheFileMappings`，基于 `next` 565fac44）。缺陷修复，用户批准直接做，不写提案。
- **动机**：RuntimeViewer 的离线服务读 `Dock.app`（配对本机 dyld cache）、给 DockHelper 建 Find 语料时，停在 `MachOReading/Extensions/DyldCache+.swift:50` 的 `try! MemoryMappedFile.open`：`system error 24`（`EMFILE`）。停住的进程开着 2,560 个描述符——launchd 给 XPC 服务的 256，加 CoreFoundation 第一次有人碰 `CFSocket` 时自动加的 2,304，正好是它的上限——其中 2,548 个只指向 85 个 cache 文件，`.26.dyldreadonly` 一个文件开了 343 次。
- **根因**：
  - `MachOFile.fileIO` 与 `DyldCache.fileIO` 是挂在实例上的关联对象：每个实例第一次读时自己 mmap 一遍所在文件，映射一直攥着一个描述符。实例却很多：`FullDyldCache.machOFiles()` 给每个不在主文件里的镜像新建一个 `DyldCache`（`cache(atIndex:)`），MachOKitExtensions 的子 cache 表按 `MachOFile` 各建一套子 cache 实例，依赖定位器给每个根各做一批依赖 `MachOFile`。描述符于是随读过的镜像数线性增长，与 cache 有几个文件无关。
  - 放大它的是协议查找的顺序。DockHelper 的 `DockHelperDelegate.helperClient` 是 `Optional<DockCore.MenuHelperClientProtocol>`，一个 Swift 声明的 `@objc` 协议（定义在 Dock 可执行文件里，DockHelper 持有它的 ObjC 协议记录副本）。`ExistentialLayoutBridge` 与 `ClassBoundGenericParameterAnalysis` 先问 `resolveProtocolClassConstraint`——这种协议没有 Swift 描述符，必然落空，落空前先把根的整个依赖闭包索引进来——之后才问 `isObjCProtocolDeclared`，而根自己就有那条记录。
  - `try!` 把打开失败变成了宿主进程停下。
- **以前修过吗**：第 82 节修子 cache 查找时已经看到「本库按实例缓存的文件映射」每换一个实例就重开，当时让同一个 `MachOFile` 每次拿回同一个子 cache 实例，跨 `MachOFile` 的重复没有处理；07993a5f 给映射加了创建锁，仍按实例。先问 Swift 描述符的顺序是静态布局引擎阶段 8 加第五个 seam 时定的，那时只为认出这种协议，没考虑落空的代价。
- **关键决策**：
  - **映射按一次打开共享，不按实例。** 键用 MachOKit 的 `@_spi(Support) fileHandleIdentity`：同一次打开的 cache 文件，MachOKit 组装出的每个 `DyldCache` 与 `MachOFile` 都带同一个身份。映射作为关联对象挂在身份上（新类型 `SharedFileMapping`），MachOKit 释放句柄时身份随之释放，映射跟着关掉。MachOObjCSection 的 `FileHandleHolder` 早就这样做。描述符数从「读过的镜像数乘二到三」变成「打开的 cache 文件数」。
  - **映射在锁里建、只建一次、从不替换**，沿用 07993a5f 的保证：并发的首次读只拿到一个映射，读者手里的映射不会被换掉后释放。之后的读不加锁。
  - **`fileIO` 改为抛错。** 打开失败（文件已删、描述符用完）让这次读取失败，不再停掉宿主。`Readable` 的方法本来就 `throws`，只改了 `MachOFile+Readable.swift` 的调用处。
  - **删掉 `fileHandle`。** `MachOFile` 与 `DyldCache` 的 Foundation `FileHandle` 访问器同样按实例各开一个描述符、带 `try!`，库里已没有调用方、只剩测试在测，连同 `ConcurrentFileMappingTests` 的两条一起删。
  - **协议名两张表一起问。** `ImageUniverse.resolveProtocol(byQualifiedTypeName:)` 取代 `resolveProtocolClassConstraint` 与 `isObjCProtocolDeclared`：每索引进一个镜像就同时查 Swift 描述符和 ObjC 记录，谁先认出就停；同一时刻两张表都有时 Swift 描述符优先，即原先的先后。两个调用方都改用它。
- **落地**：MachOReading（新增 `SharedFileMapping`；`MachOFile.fileIO`、`DyldCache.fileIO` 改为按身份共享、抛错；删 `fileHandle`），SwiftLayout（`ImageUniverse.resolveProtocol`，测试用的只读计数 `indexedDependencyImageCount`；`ExistentialLayoutBridge`、`ClassBoundGenericParameterAnalysis` 改用新查找），测试 `SharedFileMappingTests`（三条：子进程里压到 256 个描述符后连读本机 cache 的 400 个 Swift 镜像；同一文件的各个读者拿到同一个映射；文件被删后读取抛错）与 `SwiftDeclaredObjCProtocolExistentialLayoutTests.objCProtocolExistentialsResolveWithoutIndexingDependencies`，`ConcurrentFileMappingTests` 随之调整；`AGENTS.md` 加一条规则；文档 [Modules/SwiftLayout.md](Modules/SwiftLayout.md)、[StaticLayoutEngine.md](StaticLayoutEngine.md)。RuntimeViewer 一侧（配对本机 cache 改用 `cachedHost`、离线服务读文件前抬高描述符上限）在它的 `fix/offline-descriptor-exhaustion`。
- **验证**：都在 JHs-Mac-Studio-Ultra 上跑（Xcode 27.2，依赖走远端版本）。
  - 复现回路：`( ulimit -Hn 256; ulimit -Sn 256; swift-section dump <DockHelper> --architecture arm64e --sections types --emit-field-offsets -o … )`。硬上限要一起压，只压软上限时 CoreFoundation 会把它抬上去，同一条命令在 100 下也能跑完。`next` 565fac44 的 CLI 两次都以 133（`SIGTRAP`）退出，报同一行；修复后退出码 0，输出与修复前不设上限的输出逐字节一致。
  - 修复前新加的 4 条测试全红：两条 exit test 以 `SIGTRAP` 结束；共享映射那条 4 处断言都不是同一个对象；`@objc` 协议那条索引了全部 513 个依赖镜像、耗时 64 秒。修复后全过，原始退出码 0；`@objc` 协议那条 0.19 秒、零个依赖。
  - 全量 `swift test --skip IntegrationTests` 跑了两次，原始退出码都是 1：
    - 第一次用默认 Xcode 27.2 新编的 fixture：2,786 个测试、528 个套件（比第 121 节多出本次的 4 个测试、1 个套件，少了删掉的 2 个），红 `MachOSwiftSectionTests` 195 处（偏移类 baseline）与 `ThunkOnlyObjCMemberTests` 4 条。565fac44 用同一份 fixture 跑这两个套件，失败点与次数完全相同：baseline 记的是 Xcode 26.6 编出的偏移，新 worktree 的 fixture 要照 CI 的参数编（Xcode 26.6、`ARCHS=arm64`、ad-hoc 签名）。`ThunkOnlyObjCMemberTests` 是测试现场用默认 Xcode 27.2 编自己的 fixture，旧漂移。
    - 第二次换成照 CI 编的 fixture：`MachOSwiftSectionTests` 853 个全过，仍只红 `ThunkOnlyObjCMemberTests` 那 4 条。另外 `MachOSymbolsTests` 的测试进程在满载下以 `SIGTRAP` 停了一次（它的 58 个测试因此没计入），停时在跑 `concurrentInterningSharesOneWinner` 与 `derivedFormQueryRecognizesThunkOnlyExportedMember`。单跑 3 次全过；8 路并发各跑 24 次，本分支 24 次全过，565fac44 崩 1 次、停在同样两条上——本次之前就有的偶发崩溃，没查，记在后续里。
  - 输出对比：565fac44 与本分支的 debug CLI，`dump`（字段偏移、类型布局、枚举布局全开）跑本机 cache 的 Combine、WidgetKit、TipKit、SwiftData、AppIntents、Charts 与 Dock、DockHelper 两个文件，`interface`（偏移注释全开）跑 DockHelper 与 TipKit：10 组共约 10.8 万行逐字节一致。没跑完整的渲染 A/B（归档 cache、模拟器文件、进程内三条读取路径）：本次不改解码与打印，只改映射挂在哪、协议按什么顺序查。
- **后续**：
  - 依赖定位器仍按根重开两类文件：根是独立文件、配对的是非本机 cache 时，每个根的定位器把那份 cache 整个再开一次（`FullDyldCache(url:)`）；`.machOFile(path:)` 搜索路径上的每个文件也是每个根各开一次。描述符随根数增长。第 120 节有意不共享这两样（MachOKit 对象的懒状态不加锁），要改得先定设计。已在第 124 节做完。
  - `MachOSymbolsTests` 满载下偶发的 `SIGTRAP`（见上）：根因在 MachOKitExtensions，见第 125 节。
- **对应版本**：0.25.0。发版说明要写：读 dyld cache 时每个 cache 文件只映射一次，读多少个镜像都不再多占描述符；文件打不开时读取报错，不再让宿主进程停下；字段类型是 Swift 声明的 `@objc` 协议时，算字段偏移不再先索引整个依赖闭包。

## 123. 离线读独立文件不再每读一次就重开文件，thunk 读取的镜像级表格按镜像只建一次

- **时间段**：2026-11-05～06，分支 `fix/offline-reading-performance`（worktree `.worktrees/MachOSwiftSection-OfflineReadingPerformance`，基于 `next` 565fac44）；配套 MachOKit fork 的 `fix/standalone-file-cache-probe` 与 MachOKitExtensions 的 `fix/fixup-resolution-cache`。性能修复，用户批准按 bug 修复处理，不写提案。
- **动机**：RuntimeViewer 离线（`MachOFile`）读二进制的 Swift 部分，加载要转很久。在 Ultra 上用 release CLI 读三个输入并用 `sample` 采样：
  - **独立文件**（iOS 18.5 模拟器的 SwiftUI，97 MB）：约三分之二的 CPU 花在反复 `open` / `mmap` / `munmap` 同一个文件上（建索引阶段 78%，打印阶段 67%）。MachOKit 的 `MachOFile.cache` 对没交过 cache 的文件会把文件路径当成 dyld cache 打开，失败不记、下次再试；本库 `MachOFile+Readable.swift` 每读一个元素都先问它这个偏移在哪个 cache 文件里。3 MB 的 SwiftData 模拟器文件上 sys 时间（0.73 秒）比 user 时间（0.52 秒）还多。
  - **dyld cache 里的镜像**（本机 SwiftUI）离线本来就不慢：同一个 `RenderingVerificationTests` 里 dump 39 秒对进程内 37 秒，interface 22 秒对 17 秒。差出来的主要是 thunk 读取：`AccessorThunkReader.read` 每读一个 thunk 新建一个 `MachOThunkEnvironment`，环境上的 lazy 表每次重建——整张符号表（22 万个 Swift 符号的镜像）重扫一遍，约占 interface 工作量的六分之一；cache 全部镜像的地址表重读一遍、目标镜像重开一遍，又占 thunk 读取的一成。
  - **只影响 CLI**：`ConsoleEventHandler.handle(event:)` 对每个事件（包括不打印的）都调 `DateFormatter.localizedString`，每次新建一个格式器，约占 CLI 读本机 SwiftUI 时间的四分之一。
  - 读取原语本身（关联对象查找、子 cache 定位、内存映射读）合计约 3%，不是瓶颈；符号索引的耗时是 demangle 与 intern，两种读取器一样。
- **来历**：本库原先自带一个先判 `isLoadedFromDyldCache` 再找 cache 的 `MachOFile.cache`。2025-11-24 升 MachOKit 0.42.0 时，MachOKit 公开了同名属性，本地这个被注释掉、后来删除，此后用的是 MachOKit 那个不判断的版本，读独立文件就一直在反复重开。上游 p-x9/MachOKit 至今同样写法；用户决定只修 fork，不提上游。
- **关键决策**：
  - **独立文件不问 cache，两层都改**：MachOKit fork 的 `cache` / `fullCache` 对 `!isLoadedFromDyldCache` 的文件直接答 `nil`，不碰文件系统（MachOKitExtensions、MachOObjCSection 与 MachOKit 自己的 `fileOffset(of:)` 里其余直接问 `cache` 的地方一并受益）；本库五个读函数也先判 `isLoadedFromDyldCache`，不依赖 MachOKit 的版本。
  - **thunk 读取的镜像级表格进 `thunkResolution` 组的按镜像缓存**：镜像自带运行时符号表（`SharedCache<[UInt64: String]>`）与 `CacheImageResolver`（`resolver(cacheOf:)`）。`CacheImageResolver` 会被多个环境共用，它记下的已打开镜像与导出入口表加 `@Mutex`，查找在锁外做、先存者胜。环境本身仍每个 thunk 一个，它记的调用目标与解码过的函数不跨 thunk 共享。
  - **CLI 只为要打印的事件取时间**：`message(for:)` 先判断，返回非 nil 才格式化时间戳；行格式不变（`line(for:timestamp:)` 照旧给测试用）。时间来源做成可注入的（`package init(label:timestamp:)`），测试拿它数调用次数。
  - **MachOKitExtensions 的 fixup 解析记忆表移进 `MachOCacheStorage`**：`resolveRebase(fileOffset:)` / `resolveBind(fileOffset:)` 原先把字典存在关联对象里，每记一条都整份拷贝，耗时随槽位数平方增长（夹具 5 万个 bind 槽位，最后 2000 个比最先 2000 个慢约 50 倍），且 `.nonatomic` 关联对象在并发下不安全；改成锁内原地插入。
  - 横向排查：同一写法（关联对象里逐条插入的字典）三个仓库里只有这两处；`TypeDefinition` 的 `_specializedChildren` 只在用户手动特化时追加、条数很少，不算同类。thunk 环境上按环境重建镜像级数据的，除符号表外只有 `CacheImageResolver`，一并修了。
- **落地**：MachOReading（`MachOFile+Readable.swift`），SwiftThunkAnalysis（`MachOThunkEnvironment.swift` 的符号表与 `CacheImageResolver`、`SharedCacheEvictionGroup+SwiftThunkAnalysis.swift`），SwiftIndexing（`ConsoleEventHandler`）；测试 `StandaloneFileReadingTests`、`ThunkEnvironmentImageTablesTests`、`ConsoleEventHandlerLineTests` 新增一条，三个套件加进 CI 的筛选清单；文档 [ReadingContextAbstraction.md](ReadingContextAbstraction.md)「性能」、[Modules/SwiftThunkAnalysis.md](Modules/SwiftThunkAnalysis.md)「环境每个 thunk 一个，镜像级的事实按镜像缓存」、[Modules/MachOCaches.md](Modules/MachOCaches.md) 的缓存组表。MachOKit fork：`MachOFile.swift` 与测试 `StandaloneFileDyldCacheTests`；MachOKitExtensions：`MachOCacheStorage`、`MachOFile+.swift`、测试 `FixupResolutionMemoTests`，提案 0001 的决策日志补了一条。
- **验证**：都在 JHs-Mac-Studio-Ultra 上跑（默认 Xcode 27.2，依赖走远端版本；MachOKit 与 MachOKitExtensions 用 `swift package edit` 指向各自的修复分支）。
  - MachOKit：`StandaloneFileDyldCacheTests` 修复前两条红（`cache`、`fullCache` 都按路径打开了换上去的 cache 头），修复后三条全过。fork 全量 200 个测试只红 5 个既有的环境失败（归档夹具文件缺失、macOS 27 的 cache 没有 PreBuildLoaderSet）。
  - MachOKitExtensions：`FixupResolutionMemoTests` 修复前最后一批比最先一批慢 54 倍（bind）、49 倍（rebase，要配修好的 MachOKit 才显出来），修复后 1.2 倍、1.3 倍；全量 26 个测试全过。
  - 本库三个新套件修复前全红：路径换成 cache 头之后读取抛错；新环境第一次查调用目标要 66 毫秒，直接遍历一遍符号表才 51 毫秒；不打印的两个事件取了两次时间。`CacheImageResolver` 那条修复前 9.4 毫秒，直接读一遍镜像列表 2.4 毫秒。修复后全过。
  - 全量 `swift test --skip IntegrationTests`：2,788 个测试，只红 `ThunkOnlyObjCMemberTests` 4 条（Xcode 27.2 现场编译 fixture 的旧漂移，第 120 节在未修改的 `next` 上也是这 4 条），原始退出码 1。
  - 渲染 A/B（基线是 `next` 565fac44 的 `git archive`，两侧远端依赖版本相同，候选侧只把 MachOKit 与 MachOKitExtensions 换成修复分支）：96 对逐字节一致——归档 cache 15.5 与 26.6 各 12 对，iOS 15.5 / 16.4 / 17.5 / 18.5 / 26.5 模拟器文件共 48 对，进程内 `MachOImage` 24 对。
  - 耗时（release CLI 的 `interface --show-c-imported-types`，基线、候选、候选、基线交替跑，负载 13–16）：iOS 18.5 模拟器的 SwiftUI 50.8 秒 → 11.0 秒（sys 32 秒 → 0.12 秒，建索引约 26 秒 → 5 秒）；同一运行时的 SwiftData 1.33 秒 → 0.29 秒；本机 cache 里的 SwiftUI 22.8 秒 → 14.4 秒（含只影响 CLI 的时间戳那一项）。两侧输出逐字节一致。
- **对应版本**：0.25.0。依赖下限抬到 MachOKit 0.55.101、MachOKitExtensions 1.3.1（2026-11-06 发布）。发版说明要写：离线读不在 dyld cache 里的 Mach-O 文件（app、bundle 里的框架、模拟器运行时文件）快很多——此前每读一个元素都把整个文件重新映射一次；读 opaque 类型的 accessor thunk 不再每次重扫符号表、重读 cache 的镜像列表；CLI 不再为每个不打印的事件格式化时间。

## 124. 依赖定位器共享按路径打开的 cache 与 Mach-O 文件

- **时间段**：2026-11-06，分支 `feature/shared-dependency-openings`（worktree `.worktrees/MachOSwiftSection-SharedDependencyOpenings`，基于 `next` 4b08e02a）。提案 [0086-shared-dependency-openings](../Evolutions/0086-shared-dependency-openings.md)（轻量档）的两步：先 cache，后显式文件。
- **动机**：第 122 节后续的第一条。`FileDependencyLocator` 每建一个，就把 `.dyldSharedCache(path:)` 搜索路径上的 cache 整个打开一次，而每个依赖闭包的使用方都按根建定位器。DockHelper 配对归档的 macOS 27.0 cache 跑一次 `interface --emit-offset-comments`，那份 cache 的 80 个文件上同时开着 369 个描述符，单个文件最多 7 个；RuntimeViewer 离线读一个配对非本机 cache 的 bundle，每个 bundle 镜像都是一个根。
- **关键决策**：
  - **共享打开，不共享定位器。** 定位器建完闭包就释放，缓存它没用；要留住的是打开本身。
  - **弱引用。** 定位器交出的镜像经它的 cache 留住这份打开，镜像都放掉就关掉，`evolution` 跨几十份 cache 时不会每份都一直开着（第 80 节常驻 51 份宿主 cache 开过 4,182 个文件）。键是文件身份（设备号、inode、大小、修改时间），文件换了就开新的。
  - **先读好懒状态再交出去。** `FullDyldCache` 的映射表、带滑动信息的映射表与 symbol cache 不加锁地懒填，第 120 节当初因此不共享；现在照 `cachedHost` 的做法，打开后先把这三样读好。
  - **放在 MachODependencies 内部，不加公开 API**（用户选定）。RuntimeViewer 的目录自己另开一份，配对的 cache 在一个进程里最多两份。
  - **显式文件第二步做**（用户定的顺序）：`.machOFile(path:)` 与系统根下的文件按文件身份加挑 slice 用的 CPU 原始值共享，同样弱引用（`SharedMachOFileOpenings`）。前提是 MachOKit 0.55.101 去掉了独立文件的 `cache` 探测——在那之前，每读一次都把文件当 cache 探测、并且不加锁地写回结果，同一个实例不能交给多个线程。挑 slice 的规则随之搬进共享表。
- **落地**：MachODependencies（新增 `DependencyFileIdentity`、`SharedDyldCacheOpenings`、`SharedMachOFileOpenings`；`FileDependencyLocator` 改用后两者，同一个定位器的搜索路径里同一份打开只加一次），测试 `SharedDyldCacheOpeningTests`、`SharedMachOFileOpeningTests`，文档 [Modules/MachODependencies.md](Modules/MachODependencies.md) §3。
- **验证**：都在 JHs-Mac-Studio-Ultra 上跑（Xcode 27.2，依赖走远端版本，fixture 照 CI 的参数编）。
  - 修复前 `SharedDyldCacheOpeningTests` 红两条：两个按同一路径搜索的定位器拿到不同的实例；子进程里压到 256 个描述符后，六个定位器有的定位不到 libobjc。第三条（没人持有之后会释放）本来就绿，守的是弱引用的约定。修复后 3 条全过，`MachODependenciesTests` 35 条全过。
  - DockHelper 那条命令：那份 cache 上同时开着的描述符 369 → 205，单个文件最多 7 → 4，`interface` 输出逐字节一致。这次运行只建了两个定位器（静态布局、ObjC 祖先解析），改前各开一份、改后共用一份；剩下的是 MachOKit、Swift 读取层、ObjC 读取层各自的映射。根越多省得越多。
  - 显式文件：修复前 `SharedMachOFileOpeningTests` 红两条（两个定位器各拿一个实例；子进程里压到 256 个描述符后，300 个同时存活的定位器有的打不开文件），没人持有就释放那条本来就绿。修复后 3 条全过，`MachODependenciesTests` 38 条全过。测试读的是 fixture 里 `SymbolTestsHelper` 的临时拷贝，不与别的套件争同一个文件。
  - 全量 `swift test --skip IntegrationTests`：只做 cache 时 2,793 个测试、531 个套件，两步都做完 2,796 个测试、532 个套件，每次都只红 `ThunkOnlyObjCMemberTests` 4 条（Xcode 27.2 现场编译 fixture 的旧漂移），原始退出码 1，没有测试进程崩溃。
  - 用户用 RuntimeViewer 离线打开 Dock.app（配对本机 cache）验证通过。
- **对应版本**：0.25.0。发版说明要写：依赖解析按路径点名的 dyld cache 与 Mach-O 文件，同一份在进程里只打开一次，各个根与各个使用方共用。

## 125. MachOKitExtensions 下限抬到 1.3.2：多个线程首读同一个文件时 `identifier` 会被提前释放

- **时间段**：2026-11-06。修复在 MachOKitExtensions（分支 `fix/concurrent-first-reads`，发布为 1.3.2），本库只抬下限，按 bug 修复处理，不写提案。
- **动机**：第 122 节后续的第二条。`MachOSymbolsTests` 满载下偶发的 `SIGTRAP` 出在 MachOKitExtensions：`MachOFile.identifier` 存在 `.retain(.nonatomic)` 的关联对象里，先读、没有就算、再写，读写之间不加锁。几个线程同时首读一个新文件时各写一份，后写的把先写的释放掉，而 nonatomic getter 交出值时不 retain，别的线程手里的那份就成了悬空对象，arm64e 上停在 `swift_getObjectType` 的 isa 检查。本库每次查 `SharedCache` 都经 `SharedCacheKey.init` 读 `identifier`，所以 `concurrentInterningSharesOneWinner` 以 5000 次重复跑时几秒内必崩。同一个文件里 LC_DYLD_INFO 的 bind 索引是同一种写法。修复是 `identifier` 在锁里只写一次、此后不再替换，bind 索引改记在 `MachOCacheStorage` 里；回归测试 `ConcurrentFirstReadTests` 与数据记在 MachOKitExtensions 提案 0001 的决策日志里。
- **对本库的影响**：代码不动，只把 `Package.swift` 里 MachOKitExtensions 的远程下限从 `1.3.1` 抬到 `1.3.2`，并删掉同一段注释里过时的半句：`DyldCache.fileIO` 的映射自第 122 节起挂在 MachOKit 的 `fileHandleIdentity` 上，不再按 sub-cache 实例取。
- **验证**：都在 JHs-Mac-Studio-Ultra 上跑（Xcode 27.2）。
  - 修复前：`concurrentInterningSharesOneWinner` 以 5000 次重复跑 10 次，对 1.3.1 全红。
  - 抬下限后只用远端依赖构建，解析到 MachOKitExtensions 1.3.2：`MachOSymbolsTests` 58 个、`MachODependenciesTests` 38 个测试全过；`concurrentInterningSharesOneWinner` 以 5000 次重复跑 10 次全过。
- **对应版本**：0.25.0。发版说明要写：多个线程同时开始读同一个文件时偶尔会崩溃，已修复。

## 126. `@ResolvableLocatableLayoutWrapper`：样板宏改名并补上遵循

- **时间段**：2026-11-06，分支 `refactor/resolvable-locatable-layout-wrapper-macro`（worktree `.worktrees/MachOSwiftSection-ResolvableLocatableLayoutWrapperMacro`，基于 `next` 3e28c2ec）。提案 [0087-resolvable-locatable-layout-wrapper-macro](../Evolutions/0087-resolvable-locatable-layout-wrapper-macro.md)（轻量档）。
- **动机**：0027 的 `@LocatableLayoutWrapping` 只生成 `layout` / `offset` / `init(layout:offset:)`，遵循要在声明处另写。98 个贴了宏的 struct 全是 `ResolvableLocatableLayoutWrapper`，宏与遵循总是成对出现，用户要求把遵循收进宏、宏改名。
- **关键决策**：
  - **宏名就是它带来的遵循**（用户选定）：`@ResolvableLocatableLayoutWrapper`，与 `@Observable` 宏对 `Observable` 协议同一思路；搜索协议名仍能找到全部遵循者，0027 保留声明处协议名的理由随之消失。
  - **加 extension 角色，只补缺的协议**：编译器只把类型还没有的 `LocatableLayoutWrapper` / `Resolvable` 交给宏。直接写了 `: ResolvableLocatableLayoutWrapper` 的 51 处删掉它；经 `MetadataProtocol` 这类子协议遵循的 46 处照旧写子协议（它带着 `Layout` 约束），宏不再生成扩展。
  - **宏声明搬进 MachOSwiftSection**：`conformances:` 要写出这些协议，`Utilities` 看不到它们；`MachOSwiftSection` 直接依赖 `MachOMacros`。
  - **`conformances:` 写出整条协议链**（`LocatableLayoutWrapper, Resolvable, LayoutWrapper, Equatable, Sendable`）：只写顶上两个时，`LayoutWrapper` 只是隐含，Swift 6.3 下 `TypeMetadataRecord.layoutSize` 在一个文件里报不遵循 `LayoutWrapper`、同一行在另一个文件里编过，取决于编译顺序。
  - **宿主文件都 `import MachOKit`**：扩展里写着 `LayoutWrapper`，只有 MachOKit 转出口它，33 个原来只 import `MachOBase` 的宿主文件补上。漏了时报「cannot find type 'LayoutWrapper' in scope」，指在宏展开里；中途一度把这条报错误判成编译器丢了遵循，查明后撤回了绕开编译器缺失清单的写法。
  - `GlobalActorReference`、`MetadataBounds`、`ClassMetadataBounds` 由此新增 `Resolvable` 遵循，默认实现与它们原本的读法相同。下游仓库没有用到旧宏名，不留别名。
- **落地**：MachOMacros（`ResolvableLocatableLayoutWrapperMacro`，原 `LocatableLayoutWrappingMacro`），Utilities（删掉旧宏声明），MachOSwiftSection（宏声明与 98 个宿主，33 个文件补 `import MachOKit`），MachOFixtureSupport（`PublicMemberScanner` 认新宏名），`Package.swift`，`AGENTS.md` 的 ABI 层一段，0027 的决策日志补一行。
- **验证**：在 JHs-Mac-Studio-Ultra 上用 Xcode 26.6 跑，依赖走远端版本，fixture 照 CI 的参数编。全量 `swift test --skip IntegrationTests`：合并前 2,793 个测试、531 个套件全过；与远端 `next`（第 124、125 节）合并后重跑，2,796 个测试、532 个套件全过，原始退出码都是 0（多出的是第 124 节的测试，本次没有新增）；`MachOSwiftSectionCoverageInvariantTests` 在内，`__Baseline__/` 与 allowlist 零改动，宏没有发出「成员已手写」的 warning。没跑渲染 A/B：生成的存储成员与改前逐字相同，只多了遵循。
- **对应版本**：0.25.0。发版说明不必写：宏只在本库内部使用，生成的存储成员不变；三个类型多出的 `Resolvable` 遵循是增量变化。

## 2026-11-06 SwiftDeclaration 的目录分成公开模型与索引代码两块（提案 0114 swift-declaration-model-indexing-layout）

- **时间段**：2026-11-06，分支 `refactor/swift-declaration-layout`（worktree `.worktrees/MachOSwiftSection-SwiftDeclarationLayout`，基于 `next` d5368156）。提案 [0114-swift-declaration-model-indexing-layout](../Evolutions/0114-swift-declaration-model-indexing-layout.md)（轻量档）。
- **动机**：0042 整理过这个模块之后，新增的 ObjC 相关文件都放进了 `Components/Definitions/`，那里攒到 25 个文件，声明本体、成员定义、索引扩展混在一起；`Components/` 这一层不区分任何东西；三个类型藏在别人的文件里。用户要求重新整理。
- **关键决策**：
  - **按可见性分两棵树**（用户在三个布局里选定）：`Model/` 放公开模型，`Indexing/` 放全是 `package` / `internal` 的索引代码。沿用 0042 「`Members/` 是模型、`Building/` 是索引期机器」的分界，推到整个模块；九个 `TypeDefinition+…` 与三个 `ExtensionDefinition+…` 各进一个子目录。
  - **只搬文件**：`git mv` 保留历史；`ObjCProtocolRequirementDefinition`、`ObjCProtocolNames`、`isStoredVariable` 原样剪切成独立文件，没有改动任何代码。
- **落地**：SwiftDeclaration（`Components/` 下 52 个文件改位置，新增 3 个文件，`Events/` 与 `Extensions/` 原有文件不动）。文档：[Modules/SwiftDeclaration.md](Modules/SwiftDeclaration.md) 的文件对照表与 `TypeDefinition` 扩展表重写（补上漏掉的 `+ObjCMembers`、`+ObjCProtocols`），术语表与四份实现说明里的完整路径改成新路径；历史记录里的旧路径不改。`AGENTS.md` 的 SwiftDeclaration 条目加一句归位规则（新的索引步骤放 `Indexing/`，不放在 `TypeDefinition.swift` 旁边）。
- **验证**：在 JHs-Mac-Studio 上用默认工具链（Xcode 27.2）从空 scratch 编译库与全部测试 target（`swift build --build-tests`，本地兄弟依赖），原始退出码 0，SwiftDeclaration 没有新增警告。没跑测试和渲染 A/B：没有一行代码改变，源码扫描类测试按模块名取文件、不看目录层级。
- **对应版本**：0.25.0。发版说明不必写：模块的公开 API 与输出都不变。

## 2026-11-06 SwiftDeclaration 的类型名按角色统一后缀（提案 0115 swift-declaration-type-naming）

- **时间段**：2026-11-06，接着上一节在同一分支 `refactor/swift-declaration-layout` 上做。提案 [0115-swift-declaration-type-naming](../Evolutions/0115-swift-declaration-type-naming.md)（轻量档）。
- **动机**：目录整理之后，用户指出这个模块的类型名不成套：`Indexing/Building/` 的六个命名空间用了四种起名法，`OverrideSymbolMatcher.swift` 里没有这个类型，「声明从哪来」一个叫 `Origin` 一个叫 `Source`，`AssociatedTypeWitnessProjection` 的「Projection」只此一处。
- **关键决策**：
  - **命名空间按角色取后缀**（用户选定）：造新东西的叫 `…Builder`（`MemberDefinitionBuilder`、`StandInMemberSymbolBuilder`、`ObjCProtocolNameBuilder`），拿二进制里另一处的证据对到已建好的成员上的叫 `…Matcher`（`ThunkAttributeMatcher`、`ObjCMemberMatcher`、`OverrideSymbolMatcher`），补回丢掉的事实的叫 `…Recovery`（`WrappedPropertyRecovery`）。
  - **不用 `…Application`**：用户指出它会被读成「应用程序」，改用与已有的 `OverrideSymbolMatcher` 同类的 `…Matcher`。
  - **三个公开名字**：`AssociatedTypeWitnessProjection` → `ResolvedAssociatedTypeWitness`（与属性 `resolvedAssociatedTypeWitnesses` 同名），`ConditionalWitnessCandidate` 嵌进去成为 `ConditionalCandidate`，`ObjCProtocolRequirementDefinition.Source` / `source` → `Origin` / `origin`（与 `WrappedPropertyDefinition` 同一个词）。旧名留 deprecated 别名，与 0057 的转发一起在 0.25.0 删除。
  - **事件命名空间另开一批**：`SwiftIndexEvents` 的 payload case 改名留不了别名，改动量也大几倍。
- **落地**：SwiftDeclaration（六个文件改名，两个自由函数收进 `enum OverrideSymbolMatcher`，并把原来叠在一起的两段文档注释各归各位），SwiftIndexing、SwiftDiffing、SwiftDump、SwiftPrinting 的调用点，测试套件 `AssociatedTypeWitnessProjectionTests` → `ResolvedAssociatedTypeWitnessTests`。文档：模块参考写上后缀规则，术语表与另外十份现行文档（实现说明与一份译注参考）换成新名；历史文档里的旧名不改。
- **验证**：在 JHs-Mac-Studio 上用 Xcode 27.2 增量编译库与全部测试 target，原始退出码 0，没有出现指向旧名的弃用警告（仓库里已没有调用点用旧名）。没跑测试和渲染 A/B：只改名字，行为不变。
- **对应版本**：0.25.0。发版说明要写：`AssociatedTypeWitnessProjection`、`ConditionalWitnessCandidate`、`ObjCProtocolRequirementDefinition.Source` / `.source` 改名，旧名仍可用但已废弃。

## 127. 离线读取追平进程内：依赖镜像不再整个 demangle，读取直取 MachOKit 的映射，符号名多线程还原

- **时间段**：2026-11-06～08，分支 `perf/machofile-performance`（worktree `.worktrees/MachOSwiftSection-MachOFilePerformance`，基于 `next` a13712ae）；配套 MachOKit fork 与 MachOObjCSection 的同名分支，以及 swift-demangling 的 `perf/demangler-self-copy`。提案 [0088-machofile-performance](../Evolutions/0088-machofile-performance.md)（轻量档）。
- **动机**：第 123 节修掉四处根因之后，本机 cache 里的 SwiftUI 打开全部布局注释（RuntimeViewer 的默认）生成 interface，离线仍要约 27.8 秒 CPU，进程内约 15.9 秒。采样显示差距几乎全在离线独有的计算上：给依赖镜像建索引 12 秒，在 cache 里定位 ObjC 方法表 1.7 秒，读取原语约 1.4 秒。用户要求尽可能追平进程内，两种读取器共用的部分也一起压。
- **关键决策**：
  - **先有基准程序再改**：测试进程的墙钟被 swift-dependencies 的 `dlsym` 污染（占采样忙碌时间 45–60%），新增开发用可执行目标 `reader-benchmark`（不是 product），在普通进程里分段报告两种读取器的 CPU、墙钟与 instructions retired，每一步改动前后各量一次。
  - **符号索引分两段**：第一段只有符号表、按偏移的行索引、`_symbolic` 表与导出事实，不 demangle；第二段（每行的节点树与按树分类的索引）第一次有查询要用树时才建。依赖镜像只为给匿名上下文起名查一个地址上的符号，不再 demangle 整个镜像。没有改成沿描述符父链自己拼名字：那要逐条复刻 `demangleContext` 的规则，查找两侧未必一致。
  - **依赖镜像的七张表各自用到才建、四种查找各折各的、按镜像共享**（`ImageReference.shared(for:)`，淘汰组 `layoutImageIndexes`）：每种查找折叠的镜像与顺序不变，答案不变。
  - **读取直取 MachOKit 打开文件时的映射**（fork 新增 `@_spi(Support) fileBytes`），删掉本库自己的 `SharedFileMapping`：不再每读一次查关联对象、做动态类型转换、分配 `Data`，也少占一份描述符。
  - **MachOObjCSection 在 cache 里按地址、按序号找镜像改为查表**：每个 cache 只建一次按地址排序的区间表与「镜像序号 → 镜像」对照表，挂在 cache 文件的 `fileHandleIdentity` 上；同一地址落在几个镜像里时仍取原来遍历顺序里的第一个。
  - **符号名多线程还原、按行号顺序驻留**：每批最多 16 × 512 行，提前一批分给各线程还原成树，驻留与分类留在建索引的线程上，节点序号与原来相同。
  - **import 列表在节点池里遍历一次**（`SymbolIndexStore.moduleNamesInAllSymbols(in:)`），共享子树只进一次，名字与首次出现的顺序不变。
  - **两处热点**：`MangledName.resolve` 不再每个字符调一次 `String(format: "%c")`；类约束泛型参数的替身 `Swift.AnyObject` 查 assocty witness 时直接答没有——它是 SwiftUI 布局里唯一一次查不到的 witness 查找，却让 552 个依赖镜像全部建了 witness 表。
  - **swift-demangling 也改并发版**（用户批准，走它自己的提案 0018，随 0.7.3 发布）：`try require(pop())` 里 `require` 不是 `mutating`，编译器先整份复制 `Demangler` 再求参数，之后每次 `pop()` 都写时复制节点栈，多线程时抢引用计数；`require` 与复合的 `createNode` 改为 `mutating`，`Remangler` 的节点哈希缓存不再逐格销毁。并行建索引的 CPU 从约 11.4 秒回到约 6.3 秒。
  - **MachOKit 懒缓存的竞态只修 fork、不提上游**（用户定）：`DyldCache`、`FullDyldCache`、`MachOFile` 把映射表与 main / full / symbol cache 记在不加锁的属性里，两个线程第一次同时读同一个镜像会 use-after-free；`ImageReference` 共享之后同一个镜像会被并发建表，SwiftInterfaceTests 约一半的运行在 `mappingInfo(for:)` 里 SIGSEGV。映射表改为打开 cache 时读好的常量，组装镜像时就带的 `DyldCache` 改为常量，其余经 `MemoizedReference` 在锁外计算、只在仍为空时发布；热路径上不多一次加锁。
  - **类型查找按模块定向不做**（用户定为后续项）：Foundation、SwiftUICore 都扩展了 `Swift` 里的类型，查 `Swift.*` 时它们仍要建表，收益有限。
- **落地**：
  - 本库：MachOSymbols（`SymbolIndexStore` 两段、`DemanglingWave`、`moduleNamesInAllSymbols(in:)`），SwiftLayout（`ImageReference`、`ImageUniverse`、新增 `LazilyBuiltIndex` 与 `SharedCacheEvictionGroup+SwiftLayout`，替身 witness 的短路），MachOReading（`MachOFile+Readable.swift` 改读 `fileBytes`，删 `SharedFileMapping.swift` 与 `MachOFile+`、`DyldCache+`、`FileIO+` 三个扩展文件），SwiftInterface（`collectModules()`），MachOSwiftSection（`MangledName`），新增 `reader-benchmark`；`Package.swift` 的下限抬到 MachOKit 0.55.102、MachOObjCSection 0.8.206、swift-demangling 0.7.3。
  - 测试：新增 `SymbolIndexDemangledIndexTests`、`SymbolIndexModuleNameTests`、`ImageUniverseLazyFoldingTests`；`SharedFileMappingTests` 改名 `FileMappingTests`（CI 的筛选清单随之改名），「删掉的文件读取要抛错」改为「照样读得到」并加越界读取抛错；删 `ConcurrentFileMappingTests`。
  - 文档：`AGENTS.md` 的按文件状态一条（字节经 `fileBytes` 读）与并发一段（`MachOFile` 不能并行打印的旧理由已不成立，如实写成尚未验证、规则不变）；[Modules/MachOSymbols.md](Modules/MachOSymbols.md)、[Modules/SwiftInterface.md](Modules/SwiftInterface.md)、[Modules/SwiftLayout.md](Modules/SwiftLayout.md)、[Modules/MachOCaches.md](Modules/MachOCaches.md)、[ReadingContextAbstraction.md](ReadingContextAbstraction.md)。
  - 上游：MachOKit fork 0.55.102（`fileBytes`、竞态修复与 `DyldCacheConcurrentReadTests`），MachOObjCSection 0.8.206（`CacheImageAddressTable`），swift-demangling 0.7.3（提案 0018）。MachOKitExtensions 不用改。
- **验证**：都在 JHs-Mac-Studio-Ultra 上跑。
  - 全量 `swift test --skip IntegrationTests`（默认 Xcode 27.2）：约 2,800 个测试，只红 `ThunkOnlyObjCMemberTests` 4 条，原始退出码 1。改动前的 `next`（a13712ae）上同一套件在同一工具链下红同样 4 条、断言位置相同；用 Xcode 26.6 跑这个套件 8 条全过（测试现场编译 fixture 的工具链漂移，第 122、123 节也是这 4 条），这一步同时是本库的 Xcode 26.6 编译检查。
  - 新测试修复前红、修复后绿：`ImageUniverseLazyFoldingTests.aWitnessOfTheClassBoundPlaceholderFoldsNothing`（去掉短路时，替身的查找把依赖镜像折了进来）；MachOKit 的 `DyldCacheConcurrentReadTests` 两条在 TSan 下修复前报竞态。SwiftInterfaceTests 修复前 5 次运行崩约 2 次，修复后 5 次都不崩。
  - 渲染 A/B（基线为本分支切出时的 `next`，固定在旧的上游版本；候选用新发布的上游）：96 对逐字节一致——归档 cache 15.5 与 26.6、iOS 15.5 / 16.4 / 17.5 / 18.5 / 26.5 模拟器文件、进程内 `MachOImage` 三条读取路径。
  - 上游：swift-demangling 全量 645 个测试跑两次全过（8 个已知问题）；MachOKit fork 204 个测试只红 5 个既有的环境失败；MachOKit 与 MachOObjCSection 的 CI 绿；三个上游都用 Xcode 26.6 编过。
  - 耗时（`reader-benchmark`，release，上游用发布版，instructions retired / 墙钟；三份 interface 与基线逐字节相同）：本机 cache 的 SwiftUI 离线只建索引 86 G / 6.4 秒 → 64 G / 3.8 秒（进程内 59 G / 3.1 秒），准备 131 G → 64 G（进程内 60 G），打印（五类布局注释）304 G / 21 秒 → 86 G / 6.2 秒（进程内 61 G / 4.5 秒）；iOS 18.5 模拟器的 SwiftUI 只建索引 100 G → 71 G，准备 139 G → 73 G，打印 111 G → 70 G。
- **后续**：类型查找按模块定向；依赖镜像的符号表第一段再拆出只按偏移查的一段（跳过按名字排序、去重哈希与导出 trie 遍历）；测试进程里 swift-dependencies 的 `TestContext.current` 每次都 `dlsym`。剩下的离线差距里最大的一块是类型查找为找到四个类型把前面的依赖镜像全建了类型表（约占离线打印 4%）。
- **对应版本**：0.25.0。依赖下限抬到 MachOKit 0.55.102、MachOObjCSection 0.8.206、swift-demangling 0.7.3（2026-11-07 发布）。发版说明要写：离线读取（`MachOFile`）生成 interface 快很多，本机 cache 里的 SwiftUI 打开全部布局注释时指令数不到原来的三成，只建索引的墙钟也少约四成；多个线程第一次同时读同一个 dyld cache 镜像时偶尔崩溃，已修复。

## 128. 把 SwiftInspection 的 ObjC 部分拆成 SwiftObjCInterop 模块

- **时间段**：2026-11-09，分支 `refactor/swift-objc-interop-module`（worktree `.worktrees/MachOSwiftSection-SwiftObjCInterop`，基于 `next` a7b151d3）；RuntimeViewer 的 `feature/swift-objc-interop-module`。提案 [0089-swift-objc-interop-module](../Evolutions/0089-swift-objc-interop-module.md)（完整档）。
- **动机**：SwiftInspection 的 39 个源文件里有 19 个、约 6100 行讲 Swift 类型在 ObjC 一侧的样子——Swift 类的 class object、`@objc @implementation` 类、Swift 声明的 `@objc` 协议、ObjC 方法表与祖先链、ClangImporter 命名规则——是 0046 到 0079 几份 ObjC 功能提案各自就近放进来的。模块只为这一半依赖 MachOObjCSection，`AGENTS.md` 里它的条目是所有模块里最长的，模块参考也一直没法写成一篇。用户指出 ObjC 内容太多。
- **关键决策**：
  - **拆成独立模块 `SwiftObjCInterop`**（用户选定，没选只在模块内分子目录）：放在 SwiftInspection 正上方、SwiftLayout 与 SwiftThunkAnalysis 之下。依赖只有一个方向——ObjC 一侧用 `SymbolicDemangler`、`NodeTypeNaming`、`GenericParameterDepthLayout`，核心不用 ObjC 一侧——所以不成环，也不用放宽任何访问级别。
  - **只换模块**：类型名、访问级别、日志 subsystem（`com.machoswiftsection.swift-inspection`，RuntimeViewer 按它过滤）与缓存淘汰分组的字符串都不变。两个共用文件拆开，三个 ObjC 淘汰分组与 `objcImplementationClassReader` 跟着走。
  - **`ObjCMembers/` 留在 SwiftThunkAnalysis**：它用 Capstone 解码 thunk，搬下来会让 SwiftLayout 间接依赖 Capstone。
  - **留不了过渡别名**：新模块依赖 SwiftInspection，反向的 typealias 会成环，所以公开类型换模块是源码破坏；RuntimeViewer 的两处同批改（用户选定）。
- **落地**：
  - 本库：新 target `SwiftObjCInterop` 与同名 library product（19 个文件 `git mv`，另有拆出的两个文件）；SwiftInspection 去掉 MachOObjCSection；SwiftLayout、SwiftThunkAnalysis、SwiftDeclarationRendering、SwiftDump、SwiftDeclaration、SwiftIndexing、SwiftPrinting、SwiftSectionKit 加依赖，34 个源文件加 import；5 个纯 ObjC 套件搬进新测试 target `SwiftObjCInteropTests`，13 个测试文件加 import。
  - RuntimeViewer：`RuntimeObjCSection.swift` 与 `RuntimeLoadedImageReading.swift` 加 import，`RuntimeViewerCore/Package.swift` 加 `SwiftObjCInterop` product。
  - 文档：新写模块参考 [Modules/SwiftObjCInterop.md](Modules/SwiftObjCInterop.md)；`AGENTS.md` 的层级图与两条模块说明；术语表、七份实现说明、五份模块参考与模块参考的索引、`ProjectMap.md` 的分层表、两份 README 索引、公开的 `README.md` 改成新模块。
- **验证**：都在 JHs-Mac-Studio-Ultra 上跑。
  - 全量 `swift test --skip IntegrationTests`（Xcode 26.6，fixture 用 Xcode 26.6 编的 `SymbolTestsFixture-Xcode26.6`）：2804 个测试、534 个套件全部通过，原始退出码 0。
  - 渲染 A/B（基线为分支切出时的 `next` a7b151d3，两侧同一份 `Package.resolved`、同一套 Xcode 26.6 的 release 预构建）：96 对逐字节一致——归档 cache 15.5 与 26.6、iOS 15.5 / 16.4 / 17.5 / 18.5 / 26.5 模拟器文件、进程内 `MachOImage` 三条读取路径。跳过的只有旧 runtime 里本来没有的框架。
  - RuntimeViewerCore：在沙盒里把 MachOSwiftSection 换成本分支的副本，其余依赖走远端的 `next`（`swift-helper-service`、`swift-injection-peer` 照 RuntimeViewer 平时的做法走本地），`swift build` 通过。
- **后续**：RuntimeViewer 的三行改动已单独推到它的 `next`（cherry-pick `cf32c2e7`，2026-11-09）；它本地 `next` 里别的会话合进来的 Tuist 改动不在其中，照常等用户看。
- **对应版本**：0.25.0。发版说明要写迁移：`ObjCImplementationClasses`、`ObjCImplementationClassFacts`、`ObjCMember`、`ObjCMemberTable`、`ObjCMemberShape`、`ObjCClassHierarchy`、`ObjCClassHierarchyProviding`、`ObjCClassHierarchyProviderStore`、`ObjCClassHierarchies`、`ObjCAncestorResolver`、`ObjCAncestorResolverStore`、`CustomObjCClassName` 与 SPI 的 `ClassHierarchyDumper` 从 `SwiftInspection` 移到新模块 `SwiftObjCInterop`，名字与形状不变；直接用到它们的下游加 `import SwiftObjCInterop`（`ClassHierarchyDumper` 要 `@_spi(Internals)`）和 `SwiftObjCInterop` product。

## 129. ObjC 类、category 与协议按 Swift 导入的样子打印

- **时间段**：2026-11-10，分支 `feature/objc-imported-declarations`（worktree `.worktrees/MachOSwiftSection-ObjCImportedDeclarations`，基于 `next` bd1df364）。提案 [0090-objc-imported-declarations](../Evolutions/0090-objc-imported-declarations.md)（轻量档）。
- **动机**：RuntimeViewer 要做 Xcode 的 Generated Interface，把一个 ObjC 类显示成 Swift 导入它之后的样子；Swift 实现的类要和 Swift 一侧的信息合在一起。本库此前只为 Swift 声明的 `@objc` 协议（0079）移植过 ClangImporter 的命名规则。
- **关键决策**：
  - **扩展已有的移植，不在运行时调用编译器**（用户选定）。先拿 macOS 27.2 的 AppKit 量准确率：只凭运行时元数据 80.8 % 的成员与 SDK 的 Swift 名一致，换上 SDK 的类型上限 86.3 %；据此补了三条规则（属性名开头缩写词小写、属性名删减、error 约定只认名为 `error` 的那段）。测量程序在临时分支 `probe/objc-importer-naming-accuracy`，不合并。
  - **类只读自己的表**：dyld cache 预先附加的 category（含别的镜像的）不算类的成员。**链接器已把同镜像的 category 并进类**，所以 category 声明只剩给别的镜像的类写的；夹具因此整个没有 `__objc_catlist`。
  - **与 Swift 的配对在打印器里做**，按 Swift 成员的 `objcMember`；前两档证据都没有时也认只按名字的第三档。不打访问级别；只读属性不打所有权；`@NSCopying` 只给导入成类的类型。
  - **名字保持 `__C` 下的 ObjC 名**：`Protocol` 后缀这类 Swift 改名照本库惯例交给类型名提供者，`--swift` 还没接它，记为后续项。
- **落地**：
  - SwiftObjCInterop：`ObjCImportedContainerIndex`、`ObjCImportedMemberBuilder`、`ObjCImportedMemberNodes`、`ObjCImportedTypes`，`ObjCImporterNaming` 加工厂初始化器与属性名规则，`ObjCProtocolRequirements` 加 `DeclaringLanguage`，读取器加只读类自己的表的三个方法。
  - SwiftDeclaration / SwiftIndexing / SwiftPrinting：三种模型与 `ObjCImportedMemberDefinition`，`SwiftDeclarationIndexer` 的按名字查找，`SwiftDeclarationPrinter` 的三个打印入口。
  - SwiftSectionKit 与 CLI：`ObjCInterfaceRequest.printsSwiftImport`，`swift-section objc interface --swift`；agent 插件的 skill 同批写上。
  - 文档：提案、两份模块参考、命令行指南（中英）、术语表两条、`AGENTS.md` 的 SwiftObjCInterop 条目。
- **验证**：在 JHs-Mac-Studio-Ultra（macOS 27.2，Xcode 27.2）上跑。全量 `swift test --skip IntegrationTests` 只有 `ThunkOnlyObjCMemberTests` 4 处失败，切到 `next` bd1df364 跑同一组同样失败：Swift 6.4.2 的 `-O -wmo` 把夹具 `InitializingEntryOnlyHolder.init(values:)` 的初始化入口只留成签名特化副本（`…tcfcTf4gn_n`），与本批无关，另开修复。新增与相关的套件（`ObjCImportedDefinitionTests`、`SwiftObjCInteropTests`、`ObjCRequestTests`、`ObjCSectionCommandTests`）全部通过。
- **后续**：见提案的「后续项」；RuntimeViewer 一侧（它的草案 `draft-objc-generated-interface`）等本库发版后抬 pin 接入。
- **补记（2026-11-10）**：RuntimeViewer 一侧没等发版，把按分支依赖的 pin 抬到含本节的 `next` 修订就接上了，落地为它的提案 0084-objc-generated-interface。
- **对应版本**：0.25.0。发版说明写新增的公开 API：三种 `ObjCImported…Definition` 与 `ObjCImportedMemberDefinition`、`SwiftDeclarationIndexer.objcImportedClassDefinition(named:)` 等查找方法、`SwiftDeclarationPrinter.printObjCImported…Definition(_:level:)`、`ObjCInterfaceRequest.printsSwiftImport` 与 `objc interface --swift`。

## 130. 没有本地符号的镜像里，扩展中的类型与私有 `@objc` 协议也给出导出结论

- **时间段**：2026-11-10，分支 `feature/export-verdict-without-local-symbols`（worktree `.worktrees/MachOSwiftSection-ExportVerdictWithoutLocalSymbols`，基于 `next` bd1df364）。提案 [0091-export-verdict-without-local-symbols](../Evolutions/0091-export-verdict-without-local-symbols.md)（轻量档）。
- **动机**：RuntimeViewer 把未导出的类型设为排除后，仍列出 AppKit 的私有类型。macOS 27.2 dyld shared cache 里的 AppKit 只留导出、导入与 `_symbolic` 符号，写在 ObjC 类扩展里的未导出类型都落到重整名一腿，又被「拒绝一切扩展上下文」挡住，约 45 个没有结论；Swift 声明的私有 `@objc` 协议则从来不裁决。
- **关键决策**：
  - 重整名一腿只拒绝带约束的扩展：不带约束的扩展节点重整后与编译器的拼法一致，夹具上逐个比对过。
  - 加第三条腿：前两条判不了时，私有或局部声明判未导出，看名字或描述符外层的匿名上下文；`-enable-private-imports` 编出的镜像由第一条腿先认出导出。
  - 私有 `@objc` 协议判未导出（用户选定），打印器照常过滤；只遵循这类协议的 ObjC 类别在 `--exported-only` 时一并去掉，同 Swift 类型遵循未导出协议一样。
  - 夹具三个变体分别编译：各镜像的缓存按 `LC_UUID` 认文件，从一次编译复制的变体会读到彼此的符号索引。
- **落地**：
  - SwiftDeclaration：`ExportStatus` 的三条腿与 `isPrivateOrLocal(_:)`，`ObjCProtocolDefinition.exportStatus`；MachOSymbols：包内的 `SymbolIndexStore.hasExportInformation(in:)`。
  - SwiftPrinting / SwiftInterface：`printObjCProtocolDefinition` 的导出过滤，`SwiftInterfaceBuilder` 的类别规则。
  - 测试：`ExtensionContextExportFixture` 与 `ExtensionContextExportStatusTests`，`SwiftDeclaredObjCProtocolInterfaceTests` 加一条，`ObjCProtocolDefinitionIndexingTests` 的断言随之改。
  - 文档：提案、`ExportedOnlyInterfaceFiltering.md`、`Modules/SwiftDeclaration.md`、术语表一个词条、README 与 `--exported-only` 的帮助文字。
- **验证**：在 JHs-Mac-Studio-Ultra（macOS 27.2，Xcode 27.2）上跑。撤掉修复时 8 组回归测试变红、恢复后全绿；用新编的 swift-section 跑 AppKit 的 `interface --exported-only`，带私有鉴别器的声明从 25 个类型、32 个扩展降到 0。全量测试的失败与 `next` bd1df364 一致：`ThunkOnlyObjCMemberTests` 4 处（第 129 节已记），以及现编夹具带来的一批 ABI 偏移类失败，两侧相同。
- **后续**：RuntimeViewer 一侧抬 pin，`@objc` 协议条目读 `exportStatus`，它自己打印的类别 conformance 照做类别规则。
- **对应版本**：0.25.0。

## 131. existential 写上 `any`，constrained existential 字段印回它的类型

- **时间段**：2026-11-11，分支 `feature/existential-any`（worktree `.worktrees/MachOSwiftSection-ExistentialAny`，基于 `next` 577eadf2），当天合入 `next`；swift-demangling 同名分支（基于它的 `next` 6489476），快进合入它的 `next`。提案 [0092-existential-any](../Evolutions/0092-existential-any.md)（轻量档），swift-demangling 一侧是它的提案 0020。
- **动机**：本库印 existential 一律不写 `any`——`any P` 印成 `P`，`(any P).Type` 印成 `P.Protocol`——而编译器写 `.swiftinterface` 时除 `Any`、`AnyObject` 外都写，有 associated type 的协议不写还会被编译器警告。查的时候又发现 constrained existential 的存储属性印错了类型：`any Boxed<Int>` 在 interface 里是 `var boxed: Swift.Int`，dump 与 ABI 快照里是 `symbolic existential type (non-unique) 0x0 <Swift.Int>`，ABI diff 因此分不开协议不同、实参相同的两个字段。
- **关键决策**：
  - 默认打开，打印配置与 CLI 都留关闭开关；写法照编译器（`any Any.Type`、`(any P).Type`、`(any P)?`、`any (P & Q).Type`）。
  - swift-demangling 加 `DemangleOptions.useExistentialAny`，不进任何预设，预设的输出仍与官方 demangler 逐字节一致；dump 由 CLI 与 `DumpRequest` 的默认值打开。
  - 两个打印器都按节点身份缓存打印片段，而 `any` 是唯一取决于父节点的写法：「外层已经写了 `any`」的位置（existential 元类型的实例、`any P<X>` 的协议列表）直接印成员，不经 `printName`。
  - bug 在 `SymbolicDemangler` 修：把实参代回 extended existential 的 shape，得到与 getter 符号同形的 `constrainedExistential`；ABI 快照格式升到 12。顺带让 `any P<X>.Type` 按元类型布局——原先那条分支走不到，字段被当成值容器（40 字节，应为 16）。
  - `OpaqueTypeResolving.opaqueType` 的拼写参数由布尔值换成 `DemangleOptions`（`interfaceSpellingOptions`），`some Sequence<any P>` 才印得出来；`SwiftDeclarationPrinter` 上的旧签名留作废弃的转发。
- **落地**：
  - swift-demangling：`DemangleOptions.useExistentialAny`、`NodePrinter`（三种 protocol list、existential 元类型、元类型、constrained existential 与括号判断）、`ExistentialAnyPrintingTests`。
  - SwiftInspection：`ExtendedExistentialTypeResolution`，`SymbolicDemangler` 在名字带 shape 引用时调用它；SwiftLayout：`StaticTypeLayoutResolver`、`ExistentialLayoutBridge`；SwiftDiffing：`ABISnapshotDocument` 格式 12。
  - SwiftPrinting：`SwiftDeclarationPrintConfiguration.usesExistentialAny`、`TypeNodePrintable` / `BoundGenericNodePrintable`、`SwiftDeclarationPrintConfiguration+Spelling`；SwiftInterface：opaque type provider；SwiftSectionKit 与 CLI：`InterfaceRequest.usesExistentialAny`、`interface --no-existential-any`、`dump --disable-existential-any`、`DumpRequest` 的默认值。
  - 测试：`ExistentialAnyFixture` 与 `ExistentialAnyInterfaceTests` / `ExistentialAnyDumpTests`，`ConstrainedExistentialFieldTests` / `ConstrainedExistentialFieldDumpTests`，命令映射测试；12 份 fixture 快照重新录制。
  - 脚本：渲染 A/B 加三个只给候选一侧的参数，`RenderingVerificationTests` 认 `bareExistentials`。
  - 文档：提案、`Modules/SwiftInterface.md`、`StaticLayoutEngine.md`、`SystemFrameworkRenderingVerification.md`、`AgentPlugins/swift-section` 的 skill。
- **验证**：在 JHs-Mac-Studio-Ultra（macOS 27.2，Xcode 26.6）上跑，细节见提案第 6 步。swift-demangling 全量 651 个测试通过，语料对照证明选项关闭时输出不变。本库全量 2843 个测试 / 543 个套件只剩两条单独跑都通过的偶发，其中映射测试那条基线上同样失败。渲染 A/B 96 对：候选关掉 `any` 时，差异只有 constrained existential 字段（54 对、185 行，含 SwiftUICore 三处布局注释由 40 字节改为 16 字节）；打开后改动 50207 行，归一化掉 `any`、括号与 `.Protocol` 后全部相同。复现测试在修复前全部失败。
- **后续**：swift-demangling 发版后抬本库的版本下限——在那之前，走远端依赖的构建编不过；ABI 快照要用新版重新生成；RuntimeViewer 用打印配置的默认值，升级后直接显示 `any`，要不要给它加设置项另议；两处拼写仍按 `.default` 走、不写 `any`（未展开 opaque 引用的实参、展开字段偏移注释里的嵌套类型名，见提案决策日志）。
- **对应版本**：0.25.0。

## 132. 识别 `@Observable` 宏：interface 默认折叠它的展开

- **时间段**：2026-11-11 至 2026-11-12，分支 `feature/observable-macro`（worktree `.worktrees/MachOSwiftSection-ObservableMacro`，基于 `next` cd8472b2），分几次在本地合进 `next` 供用户查看，11-12 正式落地。提案 [0093-observable-macro-folding](../Evolutions/0093-observable-macro-folding.md)（轻量档）。
- **动机**：`@Observable` 类在二进制里只剩宏展开的结果——存储 `_x`、computed `x`、registrar、`access(keyPath:)`、`withMutation(keyPath:_:)`、`shouldNotifyObservers(_:_:)` 重载与 conformance——interface 原样印出来，与源码对不上。RuntimeViewer 要在侧边栏标出这类类型、在折叠与展开之间切换，之后又要做 Xcode 式的内联展开。
- **关键决策**：
  - 识别在构造时只读字段记录：有类型正是 `Observation.ObservationRegistrar` 的 `_$observationRegistrar`、又没有 SwiftData `@Model` 的 `_$backingData`。剥过符号的镜像照样认得出；`SwiftAttachedMacro` 用 struct 加静态成员，以后加别的宏不会让宿主的 `switch` 编不过。
  - 哪些 `_x` 是被跟踪属性的存储由索引期按证据定：init accessor、成员的 setter 或 `_modify`、挂在 `x` 名下的初始值表达式；`_x` 自己有初始值表达式、或只有 `_x` 有 accessor 时排除；都没有就凭字段名。镜像带不带本地符号不分流：SwiftUI 带本地符号，却被 dead-strip 去掉了 init accessor。
  - 类型比对撇开 `sending`：编译器 mangle 声明自身的函数类型时不写它，字段记录照写，SwiftUI 三个类的 `makeFileCoordinator` 因此没折叠。wrapped property 的属性写法用同一个比较。
  - interface 默认折叠，`expandsMacros` / `--expand-macros` 关掉折叠后与之前逐字节相同，标记模式两种形态都印；dump 只在类头加 `@Observation.Observable`。
  - 宿主的内联展开：`printMacroExpansion` 整块，`printMacroExpansionParts` 照 Xcode 的位置分块，`marksAttachedMacros` 标出宏属性与每个被跟踪属性折叠出的声明；类型的闭合括号靠定义区域定位，不改 swift-semantic-string。accessor 块一律照宏的写法 `{ get set }`，不看镜像里还剩哪些 accessor。
- **落地**：
  - SwiftInspection：`ObservableMacroRecognition`。SwiftDeclaration：`SwiftAttachedMacro`、`TypeDefinition.attachedMacros` / `observableMacroExpansion`、`ExtensionDefinition.generatingMacro`、`ObservableMacroExpansionRecovery`。SwiftIndexing 标出宏生成的 conformance。
  - SwiftPrinting：`expandsMacros`、`marksAttachedMacros`、`MacroExpansionPart`、`AnnotationRegion.Kind.attachedMacro(_:)` / `attachedMacroTrackedProperty(_:named:)`。SwiftDump：类头。SwiftSectionKit 与 CLI：`InterfaceRequest.expandsMacros`、`interface --expand-macros`。
  - 测试：现场编译的 `ObservableMacroFixture`（debug、release、dead-strip、strip 四个变体），覆盖识别、证据、折叠与展开、投影、分块、dump、Kit 与 CLI 映射。
  - 文档：提案、`Modules/SwiftDeclaration.md`、`Modules/SwiftInterface.md`、术语表 macro folding、`SystemFrameworkRenderingVerification.md`、`AgentPlugins/swift-section` 的 skill。
- **验证**：在 JHs-Mac-Studio-Ultra（macOS 27.2，Xcode 26.6）上跑。最终全量 2889 个测试，只红两条：`FileMappingTests`，基线上同样失败；`BoundedConcurrentMapTests` 的时限超时，是 Ultra 全量下的既有偶发，失败发生在任何新测试开始之前。渲染 A/B 96 对：关掉折叠时 interface 全部一致，dump 只差 28 个类的类头。修复 `sending` 前后渲染 SwiftUI、SwiftUICore、SwiftData 的折叠形态，只有那三处变了。
- **后续**：
  - getter 被 `@_silgen_name` 钉成旧 mangling 的属性不折叠，已裁决不处理。
  - 完全剥光符号的 internal 类会把 `@ObservationIgnored var _y` 读成被跟踪属性。
  - `@Model` 等别的宏还没有识别。
  - 发版要先发 swift-demangling。
  - init accessor 提案（[0094-init-accessor-recovery](../Evolutions/0094-init-accessor-recovery.md)）在这之上给 accessor 块加了 `init` 一行，并把类型比对挪进 SwiftInspection 的 `StoredTypeMatching`。
- **对应版本**：0.25.0。

## 133. 还原 SE-0400 的 init accessor

- **时间段**：2026-11-12，分支 `feature/init-accessor-recovery`（worktree `.worktrees/MachOSwiftSection-InitAccessorRecovery`，基于 `next` 096970e7），中途三次合进本地 `next` 上 `@Observable` 的改动，做完先在本地合进 `next` 供用户查看，当天与第 132 节一起正式落地；RuntimeViewer 的同名分支只补 `kindString` 一行。提案 [0094-init-accessor-recovery](../Evolutions/0094-init-accessor-recovery.md)（轻量档）。
- **动机**：SE-0400 的 init accessor 在二进制里只留下符号（后缀 `vi`），`@storageRestrictions` 的名单与参数名都不留。库原先把这个符号整个丢掉：dump 不列，ABI diff 看不到，interface 只印 `get` / `set`。起因是 SwiftUICore 导出的 `_GeometryActionModifier2.value.init`，编译器自己的 `.swiftinterface` 印成 `@storageRestrictions(initializes: _value) init(initialValue)`；`@Observable` 展开里每个被跟踪属性也都缺这一行。
- **关键决策**：
  - init accessor 是 `AccessorKind` 的一个 case，与 SE-0507 的 `borrow` / `mutate` 一样：dump 的成员循环、地址注释与 ABI diff 沿着 `accessors` 自动带上它，代价是 RuntimeViewer 的穷举 `switch` 要同批补一行。它排在同名一组的最后，不参与成员排序（release 里它的地址可能在 getter 前面），也不算 `final` 的证据（它从不进 vtable）。
  - 不从机器码推 `initializes:` / `accesses:`：指针直接指向存储，只数得出个数。名单只按「同名的 `_x`、类型与属性相同（先剥掉 `weak` / `unowned`）」推断，推不出就只印 `init`，声明上一行注明二进制没有记录；只看名字会把 SwiftData `@Model` 那种类型不同的 `_name` 也认进来。
  - 比较的类型取 init accessor 自己的符号，不取 getter 的：SwiftUICore 用 `@_silgen_name` 把 `_GeometryActionModifier2.value` 的 getter 钉在没有 `@Sendable` 的旧 mangling 上，渲染 A/B 抓到了这一处。声明自身的 mangling 不写 `sending`，比较照 `@Observable` 那边的修法撇开它；比较函数下沉到 SwiftInspection 的 `StoredTypeMatching`，`@Observable` 的展开恢复、wrapper attribute 的写法与本推断三处共用。
  - `@Observable` 的整块与分块展开照宏的写法，总是印 `@storageRestrictions(initializes: _x) init`，与别处的 accessor 块共用 `AccessorBlockKeywords.InitAccessorLine`；`--expand-macros` 照镜像。
- **落地**：
  - MachOSymbols：`.initAccessor` 进成员桶；分桶之前的 `Node.Kind.isMember` 名单也要加，漏了就一个都不进桶、不报错。SwiftDeclaration：`AccessorKind.initAccessor`、`hasInitAccessor`、`VariableDefinition.initializedFieldNames`、索引步骤 `TypeDefinition+InitAccessors`。SwiftInspection：`InitAccessorFieldInference`、`StoredTypeMatching`。
  - SwiftPrinting：accessor 块的 `init` 一行。SwiftDeclarationRendering：注释工厂 `initAccessorFieldsNotRecorded` / `initAccessorInitializedFields(_:)` 与注释种类 `initAccessorFields`。SwiftDump：每条 init accessor 前的推断结果。SwiftDiffing：token `init`，ABI 快照格式 13。
  - 测试：现场编译的 `InitAccessorFixture`（debug、release、dead-strip、strip 四个变体），模型、interface、dump、ABI diff 各一组；`ObservableMacroInterfaceTests` 补上 `init` 那一行。
  - RuntimeViewer：`kindString` 补 `case .initAccessor`，随 RuntimeViewer 的 `@Observable` 改动一起推。
  - 文档：提案、`Modules/SwiftDeclaration.md`、`Modules/MachOSymbols.md`、`Modules/SwiftInterface.md`、`AgentPlugins/swift-section` 的 skill（推断出的名单；快照格式的说明改到 13）。
- **验证**：在 JHs-Mac-Studio-Ultra（macOS 27.2，Xcode 26.6）上跑。最终全量 2908 个测试，红 5 条，在不含本分支的 `@Observable` 全量里都同样出现：`FileMappingTests` 一条，`SharedCacheTests` 一条与 `BoundedConcurrentMapTests` 三条是满负载下超时，单独重跑都过。渲染 A/B 96 对：80 对逐字节相同，16 对只多出新行（init accessor 的符号行、推断注释、`init` 一行与它的地址注释）；interface 里 SwiftUICore 的 `_GeometryActionModifier2.value` 与官方 `.swiftinterface` 只差参数名。RuntimeViewerCore 带上 `kindString` 那一行，对着本分支编译通过。
- **后续**：
  - 一个属性初始化几块存储（`initializes: _x, _y`）、初始化的不是 `_x`、只写 `accesses:` 的写法推不出，只印 `init` 加注释；参数名与 `accesses:` 一律不印。
  - `propertyWrappedFieldInitAccessor`（mangling 里的 `fF`）不在范围内。
  - 旧的 ABI 快照要用新版重新生成。RuntimeViewer 的 `next` 等它那边 `@Observable` 的改动做完再推，`kindString` 那一行跟着一起上。
- **对应版本**：0.25.0。

## 134. `@Observable` 的展开分两层，`@Observation.ObservationIgnored` 单独占一行

- **时间段**：2026-11-12，分支 `feature/observable-nested-expansion`（worktree `.worktrees/MachOSwiftSection-ObservableNestedExpansion`，基于 `next` 2837d2e0），两次在本地合进 `next` 供用户查看，当天正式落地。提案 [0095-observable-nested-expansion](../Evolutions/0095-observable-nested-expansion.md)（轻量档），接着第 132 节的 0093。
- **动机**：0093 的分块展开，把 accessor 块与存储直接算作展开 `@Observable` 的结果。Swift 源码里 `ObservableMacro` 只给每个被跟踪属性加 `@ObservationTracked`，accessor 块与存储是 `ObservationTrackedMacro` 写的，Xcode 也分两次展开，RuntimeViewer 要照这个分层显示。同一轮里，用户在 RuntimeViewer 里看 SwiftUI 时发现，折叠形态的 `@Observation.ObservationIgnored` 与很长的类型挤在一行，行行折行。
- **关键决策**：
  - 分块分两层。第一层每个被跟踪属性一块 `@Observation.ObservationTracked`（`.trackedPropertyAttribute`，放在折叠声明上方），带一个 `NestedExpansion`：属性在块里的 UTF-8 范围、宏，以及展开它的分块，也就是原来的 `.trackedProperty`，内容不变。两层的 `anchorKind` 都是同一个折叠声明的区域，`anchorKind` 改为存储属性。
  - 属性写成带模块名的 `@Observation.ObservationTracked`（用户选定；宏源码写的是 `@ObservationTracked`），经类型打印器印出，module selector 照样生效。
  - 被导出过滤排除的属性两层都不出；属性块里不放标记区域，范围由 `attributeUTF8Range` 给出。整块展开 `printMacroExpansion` 不变，仍是两层合起来的样子。
  - `@Observation.ObservationIgnored` 单独占一行，放在声明上方；被忽略的 wrapped property，wrapper 属性也单独占一行（用户选定），`lazy` 留在声明行，别处的 wrapper 属性照旧与声明同行。公开的 `printThrowingVariable` 签名不变，转调一个内部重载。
- **落地**：
  - SwiftInspection：`ObservableMacroRecognition.observationTrackedAttributeNameNode`。SwiftDeclaration：`SwiftAttachedMacro.observationTracked`。
  - SwiftPrinting：`MacroExpansionPart`（`.trackedPropertyAttribute`、`NestedExpansion`、存储的 `anchorKind`）、`printMacroExpansionParts`、`observationIgnoredAttribute(level:)`、`printThrowingVariable` 的内部重载、`printThrowingSynthesizedWrappedProperty(_:level:placesAttributeOnItsOwnLine:)`。
  - 测试：`ObservableMacroInterfaceTests` 的两层分块、属性写法与属性换行（成员与合成两条路径）。
  - 文档：提案、`Modules/SwiftInterface.md`、`AGENTS.md`、`AgentPlugins/swift-section` 的 skill。
- **验证**：在 JHs-Mac-Studio-Ultra（macOS 27.2，Xcode 26.6）上跑。最终全量 2909 个测试，只红两条：`FileMappingTests`，基线上同样失败；`BoundedConcurrentMapTests` 的时限超时，是既有偶发，失败在新测试开始之前。分块 API 不影响 interface 与 dump 的输出；折叠形态只改了换行，而渲染 A/B 的候选侧带 `--expand-macros`，比较不到折叠形态，所以没跑渲染 A/B。
- **后续**：RuntimeViewer 照这一版的分块显示两层展开，它的锁文件要钉到推送后的 origin/next。
- **对应版本**：0.25.0。

## 135. 首次代码库体检，修掉它确认与待确认的九条严重 bug

- **时间段**：2026-11-16，分支 `fix/codebase-audit-2026-11-16`（worktree `.worktrees/MachOSwiftSection-AuditFixes`，基于 `next` 1ba927ad）。在 JHs-Mac-Studio 上体检与修复，转到 JHs-Mac-Studio-Ultra 验证并当天落地。
- **动机**：第一次用 `audit-codebase` 给整个 `next` 做体检，审的是近 30 天的改动（443 个文件，约 2.6 万新增行），报告与账本见 [Reviews/CodebaseAudits/](Reviews/CodebaseAudits/README.md)。确认 7 条严重 bug、2 条待确认，用户批准修掉 7 条，第 8 条（待确认）随第 2 条一起修；前八条验证完后，第 9 条（待确认）也批准修掉。
- **关键决策**：
  - 每条先写复现测试，确认修复前失败（两条是子进程 SIGTRAP，其余是错误输出），测试永久保留；崩溃类的用 exit test，避免拖垮整个测试进程。
  - 参数个数守卫收成 `ObjCTypeEncodingParser.methodType(from:matchingArgumentsOf:)`，类成员与协议要求两条路径共用，不再各写一份。
  - 第 8 条不改读取器的表示，在 `ObjCProtocolRecord.make` 里核对扩展编码与方法表编码是否同一签名，对不上就整组不用：不论错位从哪来都挡得住。
  - 第 4 条修的时候发现同类问题：文件里给别的镜像的 Swift 类写的 category 指向类元数据符号 `_$s…CN`，interface 把扩展印成 `extension __C._$s…`。由新的 `NodeTypeNaming.swiftClassNode(fromRuntimeName:)` 统一认 `_TtC`、`$s`、`_$s` 三种写法，dump 那份私有实现也改用它。
  - 三条建议不修的登记为已裁决清单的 A83–A85。
- **落地**：
  - CrossReferenceAnalysis：`CrossReferenceAnalyzer.ClassArgumentReturn`（`objc_opt_class` 与原样返回的两个分开），`ImageFunctionTable.isObjectiveCClassMethod(at:)`；`RenamedReexportIndex` 不再把超出表尾的终端大小与游标相加。
  - SwiftObjCInterop：`ObjCTypeEncodingParser.methodType(from:matchingArgumentsOf:)`、`ObjCEncodedType.characterString(isConst:)` 与 `withoutExtendedNames`、`ObjCProtocolRecord.make` 的签名核对、`SwiftClassWithoutClassObjectIndex` 的同名处理、`ObjCRuntimeNames` 改用共享的类名识别；`ObjCImportedTypes` 照 ClangImporter 导入 C 数组（超过 4,096 个元素不导入、指针指向它时是 `OpaquePointer`，单元素数组是元素本身，嵌套展开超过 65,536 个元素同样不导入）。
  - SwiftInspection：`NodeTypeNaming.swiftClassNode(fromRuntimeName:)`。SwiftThunkAnalysis：`ObjCProtocolWitnesses` 对别的镜像的 Swift 类按运行时名取表，`ObjCMembers.table(forObjCClassNamed:)` 的所属名取 Swift 名。SwiftDeclaration：`ObservableMacroExpansionRecovery.isGeneratedFunction(name:node:)`。SwiftDump：category 行的类名。
  - 测试：新增 `MalformedExportTrieTests`、`ClassOfReceiverSendTests`，以及 `ObjCProtocolRequirementBuilderTests`、`ObjCImportedMemberBuilderTests`、`ObjCProtocolDefinitionIndexingTests`、`SwiftClassWithoutClassObjectIndexTests`、`ObservableMacroInterfaceTests`、`ObservableMacroExpansionRecoveryTests` 里的用例；三个现场编译的 fixture 各加了对应的形态。
  - 文档：体检报告与账本、`ReviewAdjudications.md`（A83–A85）、`Modules/CrossReferenceAnalysis.md`、`Modules/SwiftObjCInterop.md`、`Modules/SwiftDeclaration.md`、文档索引，`AGENTS.md` 的 SwiftObjCInterop 一段补了 `_$s…CN` 类名这个陷阱。`AgentPlugins/swift-section` 的 skill 不用改：它说的「不印 `access(keyPath:)` 这几个方法」指宏生成的那几个，修复后依然成立。没有新术语。
- **验证**：在 JHs-Mac-Studio-Ultra（macOS 27.2，Xcode 26.6，本地兄弟依赖）上跑全量：2,916 个测试、554 个套件，红 3 条；第 9 条修完后在最终代码上又跑一次全量，2,917 个测试只红其中 2 条（`FileMappingTests`、`BoundedConcurrentMapTests` 的时限）——`FileMappingTests.readersOfOneCacheFileShareOneMapping`、`SharedCacheTests.differentKeysParallelViaAsyncLet`、`BoundedConcurrentMapTests.cancellationStopsSubmittingPendingElements` 的时限，都是满负载下的既有偶发，三个套件单独重跑全过；28 核上并行全量没有卡死。此前在 JHs-Mac-Studio（10 核）上，受影响的 22 个套件 118 个测试全过，并行全量两次卡死在 `DemanglingWave`（体检报告第 10 条，与本批改动无关）。没跑渲染 A/B：改动只影响几种具体形态的输出，不是大重构。
- **后续**：
  - 体检报告里复核为 PLAUSIBLE、未达门槛的 8 条线索没动。
- **对应版本**：0.25.0。
- **补记（同日，体检报告第 10 条）**：验证修复时发现的卡死已查明并修掉，分支 `fix/demangling-wave-hang`。
  - 复现：在子进程里同时起「核数 × 2」个任务，各自在协作线程上同步读一个新建 storage 的 demangled index（`SymbolIndexDemangledIndexTests.firstReadersOnEveryCooperativeThreadAllFinish`），28 核的 Ultra 上也稳定卡住。
  - 根因：协作线程全部同步阻塞时，它们仍占着同一 QoS 的并发额度，交给 `DispatchQueue.global()` 的那批 demangle 分不到线程，建索引的线程同步等它，整个进程停住。只用 GCD 的探针也一样：全局队列和私有并发队列都饿死，私有串行队列（挂在 overcommit 根队列上）0.07 秒就执行。
  - 修法：`DemanglingWave` 改从私有串行队列起头，`concurrentPerform` 照常用满所有核。`AGENTS.md` 的异步一节加了这条规则，`Modules/MachOSymbols.md` 写明原因，回归测试所在的套件加进了 CI 名单。
  - 验证：修复前回归测试两次都卡满看门狗，修复后单跑 15 秒通过。JHs-Mac-Studio-Ultra（macOS 27.2，Xcode 26.6，本地兄弟依赖）上全量 2,918 个测试只红 `FileMappingTests` 一条，是负载相关的既有问题。回归测试在全量里连排队一共 360 秒，所以子进程的看门狗定为 300 秒，真回归时子进程永远卡住，照样变红。

## 136. Swift 实现的类，导入声明以 Swift 一侧为准

- **时间段**：2026-11-17 至 11-18，三个仓库同名的分支 `feature/swift-first-imported-declarations`（本库 worktree `.worktrees/MachOSwiftSection-SwiftFirstImportedDeclarations`）。在 JHs-Mac-Studio 上写，在 JHs-MacBook-Pro 上构建与测试：JHs-Mac-Studio-Ultra 当天连不上 GitHub。用户看过效果后追加的注释位置与分段在 JHs-Mac-Studio-Ultra 上做。
- **动机**：RuntimeViewer 的 Generated Interface 显示 macOS 27.2 SceneHosting 的 `SHScenePresentation`（`@objc @implementation` 类）时，只有 5 个成员用上 Swift 声明，其余按 selector 推导（`isHostingSceneLayer(_: Any!)`）。系统框架剥掉 thunk 符号、`-O` 把函数体内联进 thunk，0048 的前两档配不上，按名字的第三档只算 override。用户要求 Swift 实现的类以 Swift 一侧为准，并让 ObjC 头文件标出 `NS_REFINED_FOR_SWIFT`。提案 [0096-swift-first-imported-declarations](../Evolutions/0096-swift-first-imported-declarations.md)，三个库共用。
- **关键决策**：
  - `@objc @implementation` 类改成桥接 Swift 类那样的形状：类体是实现的 Swift 一侧，纯 Swift 成员也在，没有 Swift 成员回答的 ObjC 方法放最后；category 与 ObjC 实现的类仍逐个成员替换。
  - 按名字配对在打印时做（`ObjCImplementingSwiftMembers`），不改 0048 在索引期记下的事实；认 `NS_REFINED_FOR_SWIFT` 的 `__` 前缀并优先于同名的纯 Swift 成员；类型明显对不上的不配（`ObjCSwiftTypeCompatibility`）；两边都只有对方一个候选时才配。
  - 「改名成员」两种：配上 `__` 成员的有凭据；同名 Swift 属性类型对不上的 ObjC 属性是推断，只用于属性。推断的那种在导入声明里打成结构化注释（`refinedForSwiftMember` 种类），挂在占了它原名的 Swift 属性正上方，声明里的属性名与类型各成一段（`.name`、`.type`），供宿主分色——这两点是用户在 RuntimeViewer 里看过效果后追加的；交给宿主的查询是 `objcMembersRefinedForSwift(in:)`，用本库自己的类型——本库按版本依赖 MachOObjCSection，它的新接口（`ObjCSwiftImportNotes`）只在它的 `next` 上。
  - `@implementation` 存储属性的 `var` / `weak` 取自 ObjC 属性特性，Swift 一侧的 interface 同样生效；只剩 ivar 的存储属性在导入声明里打成同名 ObjC 属性的导入形式。
- **落地**：
  - SwiftObjCInterop：`ObjCSwiftTypeCompatibility`、`ObjCMemberShape.removingRefinedForSwiftPrefix`、`ObjCImplementationClassFacts.objcProperty(storedIn:swiftPropertyName:)` 与 `Property` 的特性判断、`ObjCImportedMember.objcPropertyName`。
  - SwiftDeclaration：`ObjCImportedMemberDefinition.objcPropertyName`。SwiftIndexing：`objcClassRuntimeNamesExtendedInSwift`。
  - SwiftPrinting：`ObjCImplementingSwiftMembers`（从打印器文件里移出、改按位置配对）、`ObjCRefinedForSwiftMember`、`objcMembersRefinedForSwift(in:)`、`@implementation` 类的 Swift 优先打印、`printExtensionBodyContents`（扩展体与导入声明共用）、存储属性的 `var` / `weak`。SwiftDeclarationRendering：`StructuredComment.refinedForSwiftMember(declaration:)` 与注释种类 `refinedForSwiftMember`。
  - 测试：夹具加 `ScenePresentationWidget`（仿 `SHScenePresentation`）；`ObjCImportedDefinitionTests` 四个新用例、`ObjCMemberRecoveryTests` 一个、新的 `ObjCSwiftTypeCompatibilityTests`、`StructuredCommentTests` 一条期望；识别测试的类集合加上新类。
  - 文档：`ObjCCommandLine.md`「The Swift view」、插件 skill 的 `references/objc.md`、`Modules/SwiftObjCInterop.md`、`Modules/SwiftDeclaration.md`、术语表（新词「改名成员」）。
- **验证**：JHs-MacBook-Pro（macOS 27.2，Xcode 27.2，本地兄弟依赖只配了 swift-demangling `next`）。新测试改动前失败（夹具编过后 11 处），改动后相关套件全过；全量（`--skip IntegrationTests`）有 167 个失败点，与同机同夹具跑不含改动的 `next` 完全相同——SymbolTests 夹具的 ABI 基线按 Xcode 26.6 录，这台只有 27.2，另有 `SymbolicDemanglerTests` 要的模拟器 SwiftUI 不在。追加的两处在 JHs-Mac-Studio-Ultra（macOS 27.2，Xcode 27.2，本地兄弟依赖）上验证：两个新用例改动前失败、改动后通过，相关的 9 个套件 73 个测试全过。
- **对应版本**：0.25.0。

## 137. 离线交叉引用与地址符号化

- **时间段**：2026-11-18 至 11-19，本库分支 `feature/offline-cross-references-and-symbolication`（worktree `.worktrees/MachOSwiftSection-OfflineCrossReferences`），RuntimeViewer 同名分支（worktree `.worktrees/RuntimeViewer-OfflineCrossReferences`）。在 JHs-Mac-Studio-Ultra 上写、构建与测试。
- **动机**：交叉引用只能在活的进程里读；归档的 cache、别的设备的 cache、磁盘上的 app 都要开 IDA。愿景《不依赖 IDA 的逆向》的第一步：同一套分析从文件读，加上地址符号化，并给命令行与 MCP 入口。
- **关键决策**：
  - 分两步：本提案在本库内把交叉引用拆成核心 / ObjC / Swift 三层模块，用源码扫描守住 import 边界；把核心与 ObjC 层迁去 MachOKitExtensions 与 MachOObjCSection 另写提案。
  - 两种模式唯一的本质差别（槽里的值怎么得到）收进读取协议 `CrossReferenceMemory`；文件模式整 cache 建表 2.58 秒，与进程内 2.48 秒相当。
  - 桩与槽的解析抽成 `CodeAddressResolution`，`SwiftThunkAnalysis` 与交叉引用共用。
  - 引用多了路线、ivar、字符串与经槽读到的导入符号；JSON 的地址一律是十六进制字符串。
- **落地**：`CrossReferenceCore`、`CrossReferenceObjC`、`CodeAddressResolution` 三个新模块；`CrossReferenceAnalysis` 成为门面并加文件模式与 `symbolication(of:)`；SwiftSectionKit 的 `ReferencesRequest` / `SymbolicateRequest` 与 `swift-section refs` / `symbolicate`；RuntimeViewer 的两个引擎命令、CLI 四个子命令（协议版本 3）与四个 MCP 工具。
- **顺带修掉**：`ARM64Trampoline` 把「读槽后不经该寄存器跳转」的指令序列误认成 GOT 桩；`SlotResolver` 在可执行文件上把 rebase 目标当成文件偏移；收集器共用调用方的键集合，并发扫描时引用计数争抢让整 cache 查 `init` 的调用者从 2 秒变成 150 秒（`next` 上的同一写法 RuntimeViewer 也会踩到）。
- **文档**：提案 [0097-offline-cross-references-and-symbolication](../Evolutions/0097-offline-cross-references-and-symbolication.md)；`Modules/CrossReferenceAnalysis.md`、`CrossReferenceCore.md`、`CodeAddressResolution.md`、`SwiftSectionKit.md`；README 与插件 skill 的 `references/cross-references.md`；术语表新增「地址符号化」「识别器」「引用路线」「stub island」。
- **验证**：JHs-Mac-Studio-Ultra（macOS 27.2）。全量测试（跳过 IntegrationTests）2,993 个零失败；系统框架渲染 A/B 三条读取路径 84 对逐字节一致；RuntimeViewer 一侧在沙盒里编过 Core、CLI 与 MCP，新测试全过。用户验收用功能分支的 release 版 CLI（Xcode 27.2，本地兄弟依赖）跑了 selector 调用者、归档 27.0 与 27.2 cache 的类引用、桩与槽的符号化和一个胖文件。
- **对应版本**：0.25.0。

## 138. MachO 层迁入 MachOKitExtensions 2.0.0，废弃的读取写法删除

- **时间段**：2026-11-11 至 2026-11-19，本库与 MachOKitExtensions 各两条分支：`feature/move-reading-and-resolving-modules`，以及从它切出的 `feature/move-macho-infrastructure-modules`。只推送，不合进常驻检出，与第 139 节同日落地。
- **动机**：不看 Swift 元数据的包（MachOKitUI 关掉 Swift 支持时、swift-decompiler）只要读取层与符号表，却得依赖整个本库；愿景《不依赖 IDA 的逆向》第 6 条也要求与语言无关的代码归 MachOKitExtensions。
- **关键决策**：
  - 由 MachOKitExtensions 维护两份唯一提案：[0002 move-reading-and-resolving-modules](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Evolutions/0002-move-reading-and-resolving-modules.md) 与 [0003 move-macho-infrastructure-modules](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Evolutions/0003-move-macho-infrastructure-modules.md)。本库的提案索引各加一行 cross-repository。
  - `MachOReading`、`MachOResolving`、`MachOPointers`、`MachOCaches`、`MachODependencies`、`MachOBase`、`MachOFoundation` 原名迁入，各带同名 product。
  - `MachOSymbols` 拆成两半。与语言无关的符号表、采集（`SymbolSweep`）与只收 C/C++/ObjC 名字的新 `SymbolIndexStore` 进 MachOKitExtensions。Swift 那一半留在本库，模块改名 `SwiftSymbols`，store 改名 `SwiftSymbolIndexStore`，经 `SymbolTableRouting` 钩子接上。
  - MachOKitExtensions 为此发大版本 2.0.0，防止旧版本库自带的同名模块与新版本包被一起解析。
  - 0057 的废弃读取写法不进 MachOKitExtensions，与搬迁同版删除：344 个转发、`AsyncResolvable` 与 `implementationAddress(in: machO)` 旧名；覆盖率登记表去掉 15 个键。删除前，swift-decompiler 与 MachOKitUI 都已改用 `ReadingContext`。
- **落地**：
  - 本库删掉迁走的 target、`ConcurrentFileMappingTests.swift` 与 `DeprecatedReadingFormsTests`，依赖改为 MachOKitExtensions `from: "2.0.0"`。
  - 符号索引的目录、类型与 import 改名，`ContinuousIntegrationTestFilterTests` 与 `AllFixtureSuites.swift` 跟着改。
  - 实现说明搬到 MachOKitExtensions：`ReadingContextAbstraction.md`（本库保留调用侧那份）、`SymbolIndex.md`、`SharedCache.md`、`DependencyResolution.md`。
- **验证**：
  - 两份提案各自的全量测试与渲染 A/B 记在它们的决策日志。
  - 2026-11-19 合入 `origin/next` 之后的重新验证，由第 139 节的候选一并补上：debug 全量 2,901 个测试通过，84 对渲染 A/B 逐字节一致。
  - 落地当天又跑了两侧的 release 测试，结果见第 139 节。
- **对应版本**：0.25.0（MachOKitExtensions 2.0.0）。

## 139. 交叉引用的核心层与 ObjC 层迁出本库

- **时间段**：2026-11-19 起，三个仓库同名的分支 `feature/move-cross-reference-layers`（本库与 MachOKitExtensions 从各自的 `feature/move-macho-infrastructure-modules` 切出，MachOObjCSection 从 `next` 切出）。在 JHs-Mac-Studio 上写，在 JHs-Mac-Studio-Ultra 上构建与测试。
- **动机**：愿景《不依赖 IDA 的逆向》第 6 条要求与语言无关的部分归 MachOKitExtensions、ObjC 专属的归 MachOObjCSection。0097 已在本库拆好、量过；MachOKitExtensions 2.0.0 与本库 0.25.0 本来就是大版本与破坏性版本，同日搬只走一轮三个仓库的发版。
- **关键决策**：
  - 下层只开 `@_spi(Internals)` 给本库，对外的分析器与公开模型留在本库，RuntimeViewer 不改代码；搬走的 `package` 一律改成 SPI（共约 370 处），不按「跨包才改」逐个挑。
  - `CrossReferenceCore` → `MachOCodeReferences`、`CodeAddressResolution` → `MachOAddressResolution`、`ARM64InstructionDecoding` 名字不变，都进 MachOKitExtensions；`CrossReferenceObjC` → MachOObjCSection 的新 target `ObjCCodeReferences`。
  - 进程内部分用 `#if canImport(Darwin)` 包住，文件模式在 Linux 上也能编（未验证）；删掉从来只写 `.none` 的 `IndirectCallEvidence.table`，`refs --json` 的 `table` 键一起删。
  - 测试跟代码走，但几乎都经门面建分析器，所以只搬直接测下层的几组与源码扫描；Capstone 对照的解码器测试留在本库。
  - 落地顺序：MachOKitExtensions 2.0.0 → MachOObjCSection 0.8.207（MachOKitExtensions 下限抬到 2.0.0）→ 本库 0.25.0 → RuntimeViewer 抬钉。
- **落地**：先把 `next` 合进基础设施搬迁分支（冲突七处，两边改动都保留）；三个模块与 ObjC 层的源码、测试、实现说明分别进 MachOKitExtensions 与 MachOObjCSection；本库删掉四个模块与 `CodeAddressResolutionTests`，门面、`SwiftThunkAnalysis`、`SwiftDeclarationRendering` 与测试改用 SPI import。
- **文档**：提案 [0098 move-cross-reference-layers](../Evolutions/0098-move-cross-reference-layers.md)；`Modules/CrossReferenceAnalysis.md`（仍是三层的总说明）、`Modules/README.md`、`SwiftThunkAnalysis.md`、`AccessorThunkResolutionExplained.md`、`ProjectMap.md`、术语表与 `AGENTS.md`；MachOKitExtensions 的 `MachOCodeReferences.md`、`MachOAddressResolution.md`、`ARM64InstructionDecoding.md`，MachOObjCSection 的 `ObjCCodeReferences.md`；本库的三份旧模块文档删除。
- **验证**：
  - 都在 JHs-Mac-Studio-Ultra 上跑，Xcode 26.6；明细记在提案的决策日志。
  - 测试：MachOKitExtensions 161 个、MachOObjCSection 343 个、本库 debug 全量 2,901 个，都通过。
  - 对照：AppKit、SwiftUICore、Foundation 三个镜像的整表 A/B 一致；84 对渲染 A/B 逐字节一致；吞吐比 `next` 快 1% 到 11%。
  - RuntimeViewer 的 Core、CLI、MCP 不改源码就能编过。
  - 落地当天加跑 release 测试。MachOKitExtensions 161 个全过。本库 2,901 个测试里红 6 条：`SpecializedRuntimeTypeNameTests` 的 5 条是已知的 release 必红，release 优化把测试里没用到的私有类型删掉了，CI 的名单也不含这个套件；`LargeStackTaskExecutionTests.demanglerEntriesInsideTheBodyDoNotHop` 是满载下的偶发，单独连跑三次都过。
- **对应版本**：0.25.0（MachOKitExtensions 2.0.0、MachOObjCSection 0.8.207）。

## 140. 0.25.0 发版

- **时间段**：2026-11-19。
- **动机**：用户批准发 0.25.0，并把等它的三份搬迁同日合入（第 138、139 节）。0.24.0 以来 `next` 另有第 108–137 节，以及两节还没编号的 SwiftDeclaration 整理里已经合进来的部分（它们的提案还在进行）。
- **关键决策**：
  - **① 发版顺序**：swift-demangling 0.7.4 → MachOKitExtensions 2.0.0 → MachOObjCSection 0.8.207 → 本库 0.25.0。每一步依赖前一步的 tag，前一步发出后下一步才能只走远端依赖编过。
  - **② swift-demangling 发 0.7.4**：0092 用到它 `next` 上的 `DemangleOptions.useExistentialAny`，一直没发版。`next` 上另有 0019（`Demangler` / `Remangler` 改为 `~Copyable`，都是 internal），两者都不破坏兼容，按它的惯例发补丁版；本库要求抬到 `"0.7.4"..<"0.8.0"`。发版前在 Ultra 上用 Xcode 26.6 跑过它的全部测试，651 个通过。
  - **③ 0057 的废弃读取写法按期删除**：期限两次顺延后定在 0.25.0，条件是 MachOKitUI 与 swift-decompiler 先改用 `ReadingContext`，两者都已改。删除随第 138 节的搬迁分支进来，Changelog 的 Breaking 写明。
  - **④ Changelog 约 5,400 字符**，超出大版本 4,000 字符的预算：Breaking 有 13 条，每条都要调用方改代码（模块搬家、符号索引改名、旧读取写法删除、快照格式 13、默认写 `any`、几个新 case 与类型变化、依赖下限）。
  - **⑤ 版本号**：`Version.swift` 与两个 `plugin.json` 改为 0.25.0；插件 skill 里「after 0.24.0」的标注改为「from 0.25.0」。README 的安装示例与 product 表已由搬迁分支改好。
  - **⑥ 下游**：
    - MachOKitUI 要求 MachOKitExtensions `from: "1.3.0"`，与 0.25.0 要的 2.0.0 冲突，所以会继续解析到 0.24.x，不会突然编不过；它改用 2.0.0 是它自己的后续提案。
    - swift-decompiler 跟本库的 `next`，只用 `SwiftInterface`、`SwiftDump`、`SwiftDeclarationRendering`、`SwiftLayout` 四个 product。
    - RuntimeViewer 跟 `next`，要同日把 `MachODependencies` 改从 MachOKitExtensions 取。
- **落地模块**：`Sources/Executables/swift-section/Version.swift`、`AgentPlugins/swift-section/`（两个 `plugin.json`、skill）、`Changelogs/0.25.0.md`、`Package.swift`（MachOObjCSection 与 swift-demangling 的下限）、本账本（第 108–139 节的对应版本、本节）。
- **验证**：都在 JHs-Mac-Studio-Ultra 上，Xcode 26.6。
  - 发版提交，`git archive` 导出的干净副本，只走远端依赖（MachOKitExtensions 2.0.0、MachOObjCSection 0.8.207、swift-demangling 0.7.4），scratch 是新的。
  - 照 release 配置编 `swift-section` 通过，`--version` 输出 0.25.0。
  - 有 3 条 warning：`SwiftDeclarationPrinter+ObjCImportedDefinitions.swift` 里 `try await MemberList` 下没有会抛错的调用。这段代码本分支没动过，`next` 上原样就有。
  - 两侧 release 测试的结果见第 139 节。
  - `claude-isolated plugin validate` 对插件目录与 marketplace（`--strict`）都通过；本机没有 Codex 的 `validate_plugin.py`，这一项没做，这次两个 `plugin.json` 只改了版本号。
  - 同一份干净副本只走远端依赖跑 debug 全量 `swift test --skip IntegrationTests`：2,901 个测试 / 553 个套件全部通过，原始退出码 0。
  - swift-decompiler 的 `main` 跟本库 `next`。它对合并后的 `next` 带测试编译通过，解析到 MachOKitExtensions 2.0.0、MachOObjCSection 0.8.207、swift-demangling 0.7.4。
  - RuntimeViewer 的 `next`：由它自己的会话改清单、抬钉（`e4ab9089`），Core、Packages、CommandLine 与 app 都编过。
  - PR #141 的 CI：版本检查与 debug 任务通过。release 任务第一次红在一条计时测试上：`ThunkEnvironmentImageTablesTests` 的「A fresh environment does not read the cache's image list again」，实测新建环境查一次乘以 5 是 1.06 ms，读一遍镜像列表 0.63 ms。这条测试由 0097 加入，是第一次在 CI 的 3 核机器上跑；Ultra 的 debug、release 两轮全量里它都通过。只重跑失败的任务就过了。
  - Release 附件 `swift-section-macos-universal.zip` 是 x86_64 加 arm64 的通用二进制，两个架构的 `--version` 都输出 0.25.0。
- **发版后的两处收尾**（同日，`next`，不改库的行为）：
  - 上面那条计时测试与同一套件里另一条同样只量一次的测试，改成两边交替各量 10 轮、各取最快的一轮再比，倍数仍是 5 倍；其余测试没有拿耗时做断言的。
  - 去掉那 3 个多余的 `try`；其中一个去掉后，包着它的 `try await DeclarationBlock` 也不再有会抛错的调用，一并去掉。库代码（`Sources/`）编译不再有警告，测试目标里原有的警告没动。
- **关联文档**：[Changelogs/0.25.0.md](../../Changelogs/0.25.0.md)。
- **对应版本**：0.25.0。

## 141. 符号语言的判断归各自的包

- **时间段**：2026-11-19，三个仓库同名的分支 `feature/split-symbol-language`，各从 `next` 切出。在 JHs-Mac-Studio 上写，在 JHs-Mac-Studio-Ultra 上构建与测试。
- **动机**：MachOKitExtensions 的 `SymbolLanguage` 硬编码了 Swift 与 Objective-C 的判断。Swift 的前缀表要与 swift-demangling 的 `isSwiftSymbol` 一致，MachOKitExtensions 却不依赖 demangler，只能靠本库的测试跨包钉住；任何一门语言的规则要改，都得去发 MachOKitExtensions 的版本。改为语言的定义与判断归拥有它的包。
- **关键决策**：
  - `.swift` 与 Swift 名字的判断搬进 `SwiftSymbols`（`SymbolLanguage+Swift.swift`）。新 C target `SwiftSymbolsRegistration` 的 constructor 在镜像加载时调用 `@c` 导出的注册函数，向 MachOKitExtensions 的 `SymbolLanguageRegistry` 登记 `.swift`；纯 Swift 用 `@section` 写进 `__mod_init_func` 的做法实测链接失败。
  - `SwiftSymbolTableRouting` 直接用本库的判断，不经注册表：Swift 索引不依赖注册是否发生。
  - 命名扫描 `SymbolIndexStoreNamingScanTests` 放行带模块名的 `MachOSymbols.SymbolIndexStore`（新测试要验证 C/C++ 索引不收 Swift 名字），不带前缀的照旧禁止，`AGENTS.md` 同步。
  - 与 MachOKitExtensions 的 C++ 结构化归类（它的 0005）合成一个 3.0.0，只切一次大版本。本库要求 MachOKitExtensions 3.0.0 与 MachOObjCSection 0.8.208（后者定义 `.objectiveC` 并同样在加载时注册）。
- **落地**：功能分支先并入 `next` 的两个提交（第 140 节「发版后的两处收尾」），撤掉联调时临时指向沙盒的依赖路径，MachOObjCSection 的下限抬到 0.8.208，再合入 `next`。
- **文档**：MachOKitExtensions 提案 [0004 split-symbol-language](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Evolutions/0004-split-symbol-language.md)（唯一提案，提案索引加跨仓库行）；`Modules/SwiftSymbols.md`、`AGENTS.md`。
- **验证**：都在 JHs-Mac-Studio-Ultra 上，Xcode 27.2；落地时的结果见第 142 节。实现期间的全量测试与 84 对渲染 A/B 记在提案的决策日志。
- **对应版本**：0.26.0（MachOKitExtensions 3.0.0、MachOObjCSection 0.8.208）。

## 142. 0.26.0 发版

- **时间段**：2026-11-19。
- **动机**：第 141 节要求 MachOKitExtensions 3.0.0，按提案与 MachOKitExtensions 3.0.0、MachOObjCSection 0.8.208 同日发布。
- **关键决策**：
  - **① 发版顺序**：MachOKitExtensions 3.0.0 → MachOObjCSection 0.8.208 → 本库 0.26.0 → RuntimeViewer 抬钉。每一步依赖前一步的 tag。
  - **② MachOObjCSection 的 CI 没跑成**：推 `main` 触发的 CI 三次都没领到 GitHub 的 macOS 托管机器（容量不足），一个测试都没跑。改在本机用 Xcode 26.6 照 CI 的步骤（`swift build`、`swift test --skip MachOObjCSectionTests`）跑，343 个测试通过；用户据此同意打 0.8.208。
  - **③ 版本号**：`Version.swift` 与两个 `plugin.json` 改为 0.26.0；插件 skill 里没有需要改的版本标注。Changelog 334 字符。
  - **④ 下游**：
    - RuntimeViewer 跟本库与 MachOObjCSection 的 `next`，要同日把 MachOKitExtensions 的下限改为 3.0.0、更新 `Package.resolved`，由它自己的会话做。
    - swift-decompiler 跟本库的 `next`，不用 `SymbolLanguage`。
    - MachOKitUI 锁在本库 0.24 与 MachOKitExtensions 1.x，不受影响。
- **落地模块**：`Package.swift`（MachOObjCSection 的下限）、`Sources/Executables/swift-section/Version.swift`、`AgentPlugins/swift-section/` 的两个 `plugin.json`、`Changelogs/0.26.0.md`、本账本。
- **验证**：都在 JHs-Mac-Studio-Ultra 上，Xcode 27.2，只走远端依赖（MachOKitExtensions 3.0.0、MachOObjCSection 0.8.208、swift-demangling 0.7.4），scratch 是新的。
  - debug 全量 `swift test --skip IntegrationTests`：2,905 个测试全部通过，原始退出码 0。
  - release 全量：只有 `SpecializedRuntimeTypeNameTests` 的 5 条失败，是已知的 release 必红（第 139 节）。
  - 渲染 A/B：基线是 `next`（依赖 MachOKitExtensions 2.0.0、MachOObjCSection 0.8.207），候选是发版提交（上面三个远端版本）；两侧 release 预构建后带 `--skip-build`、`--no-baseline-cache` 跑，84 对逐字节一致。脚本要 Python 3.10 以上，系统自带的 3.9 跑不起来，用的是 Homebrew 的 3.14。
  - `claude-isolated plugin validate` 对插件目录与 marketplace（`--strict`）都通过。
- **关联文档**：[Changelogs/0.26.0.md](../../Changelogs/0.26.0.md)。
- **对应版本**：0.26.0。

## 143. Tuist 开发 workspace

- **时间段**：2026-11-20，五个仓库同名的分支 `feature/tuist-workspace`。在 JHs-Mac-Studio 上写，在 JHs-Mac-Studio-Ultra 上构建与测试。
- **动机**：日常开发时第三方依赖（swift-dependencies 一族、swift-syntax、Capstone……）每次清空 DerivedData 都要重编。照 RuntimeViewer 的做法加一条只供开发用的 Tuist 路：第三方依赖走本机二进制缓存，本库与五个上游库从源码编，上游库可切换为本地检出。
- **关键决策**：
  - `Package.swift` 仍是唯一定义；Tuist 拒绝的两种测试形态（依赖可执行 target、依赖不属于任何 product 的 target）由清单末尾一段只在 `TUIST_MAPS_LOCAL_PACKAGE_TESTS=1` 时生效的适配块处理，MachOKitExtensions、MachOObjCSection、swift-demangling 加同一段，本地模式下六个包都带测试；`SwiftSectionCommandTests` 与 CLI 手写在 `Tuist/CommandLine/Project.swift`。
  - Tuist 的静态 framework 链接与 SwiftPM 不同：测试与 CLI 要 `-ObjC`，只有加载期 constructor 的 `SwiftSymbolsRegistration` 要整个 `-force_load`；这些名单由 `TuistScript.sh` 读清单与源码算出，不手抄。
  - 与 RuntimeViewer 的 Tuist 本地依赖模式共用一份占用记录，两边互斥。
- **落地模块**：`TuistScript.sh`、`Tuist.swift`、`Workspace.swift`、`mise.toml`、`Tuist/`、`Package.swift` 末尾、`.gitignore`、原生 workspace 补齐三个成员；三个上游库的 `Package.swift`；RuntimeViewer 的 `TuistScript.sh`。
- **文档**：提案 [0099-tuist-workspace](../Evolutions/0099-tuist-workspace.md)；使用指南 [TuistDevelopment.md](TuistDevelopment.md)；`AGENTS.md` 构建一节；术语表两条。
- **验证**：Ultra，Xcode 27.2。远程模式的测试 scheme 与原生 `swift test --skip IntegrationTests` 逐 bundle 对照全部通过；本地模式全量 2,943 个通过；Tuist 编的 `swift-section` 与原生编的对 SymbolTestsCore 的 `dump`、`interface` 逐字节相同；清空 DerivedData 编 CLI 不走缓存 63 秒、走缓存 46 秒。四个清单在 Xcode 26.6 下也能解析。
- **对应版本**：0.28.0；只影响开发，不进发版产物。

## 144. 静态链接也带上符号语言注册

- **时间段**：2026-11-20，`feature/registration-link-anchor`（本库与 MachOObjCSection 同名）。
- **动机**：Swift 与 ObjC 两种符号语言由 C 文件里的 `static` 加载期 constructor 登记（第 141 节），文件里没有别的符号。SwiftPM 与 Xcode 自带的包集成整块链接 target，constructor 总会带上；从静态归档链接的使用方（Tuist 的静态 framework、静态库）只拉被引用的成员，`-ObjC` 也不拉它，注册表就是空的。本库的 Tuist workspace 当时靠脚本给它加 `-force_load` 绕过（第 143 节），RuntimeViewer 的 Tuist workspace 漏了，用链接探针实测证实；用户要求在库里根治。
- **关键决策**：注册用的 C 文件另外导出一个什么都不做的锚点函数，由定义该语言、注册该语言的那个 Swift 文件在注册函数里调用。那个 Swift 文件定义了 extension，带 `-ObjC` 的链接一定拉进它；本库的 Swift 索引扫描每次都用它的识别规则，用到索引也会拉进它。它对锚点的引用再把 C 文件连同 constructor 拉进来。constructor 照旧负责在任何代码查询之前完成注册。没有改成显式注册（使用方调用一个函数）：那要所有使用方都记得调用。
- **落地模块**：`Sources/Symbols/SwiftSymbolsRegistration/`（锚点与头文件）、`Sources/Symbols/SwiftSymbols/SymbolLanguage+Swift.swift`；MachOObjCSection 的 `MachOObjCSectionC/symbol_language_registration.c` 与 `SymbolLanguage+ObjectiveC.swift`。本库 `TuistScript.sh` 对带 constructor 的 target 加 `-force_load` 的通用规则保留作保险。
- **文档**：`Modules/SwiftSymbols.md` 注册一条、`TuistDevelopment.md` 已知的坑、`AGENTS.md` 的 MachOSymbols 一条（别删那个调用）。
- **验证**：都在 JHs-Mac-Studio-Ultra 上，Xcode 27.2。
  - `SwiftSymbolLanguageRegistrationTests` 4 个通过，含新的 `languageFileRefersToTheRegistrationAnchor`：它钉住引用的两端，因为 SwiftPM 整块链接，单元测试看不到静态归档漏掉成员。MachOObjCSection 的 `ObjectiveCSymbolLanguageTests` 5 个通过。两个库的改动用 Xcode 26.6 也编得过。
  - 静态归档链接：用 `swift build` 编出的 11 个 SwiftSymbols 目标文件打成归档，只带 `-ObjC` 链接。注册文件带锚点时 constructor 被拉进来；换回改动前的注册文件，其余不变，constructor 不在。
  - RuntimeViewer 的 Tuist workspace 改动前没有这两个 constructor，它先在清单里对 15 个链到本库的 target 加了 `-force_load`。改后 App、插件、两个注入载荷、`runtime-viewer-cli` 与 10 个测试 bundle 里都有，见它 0053 的决策日志；它跟上本库与 MachOObjCSection 的 `next` 之后，那些 `-force_load` 可以去掉。
- **对应版本**：0.28.0。

## 145. 夹具套件开头由 `@FixtureSuite` 宏生成

- **时间段**：2026-11-20，`feature/fixture-suite-macro`。在 JHs-Mac-Studio 上写，在 JHs-MacBook-Pro 上构建与测试（Ultra 当时负载过高，按规则分流）。
- **动机**：`MachOSwiftSectionTests` 里 170 个夹具套件开头都手抄同样的 5 行（遵循 `FixtureSuite`、`testedTypeName`、`registeredTestMethodNames`）。被测类型名抄错一个字母，覆盖率守护就静默地对不上源码里的类型。
- **关键决策**：
  - 宏实现放进只给测试用的新宏 target `SwiftSectionTestingMacros`，声明放在 `SwiftSectionTestingSupport`；生产代码用的 `SwiftSectionMacros` 插件不带测试用的宏。
  - 宏与协议同名，照 Observation 的 `Observable` 先例。被测类型名与 baseline 默认从类名推出；5 个例外用参数写明，参数只收字面量，给变量就报错，不静默退回默认值。
  - `SuiteBehaviorScanner` 按源码读被测类型名，改为同时认宏的参数与类名词干；没有宏的类照旧读静态成员。
  - `CoroFunctionPointerTests` 自己编夹具、没有 baseline，保持手写。
  - 与 [0101-swift6-mode-and-upcoming-features](../Evolutions/0101-swift6-mode-and-upcoming-features.md) 同批落地：本分支先快进合入 `next`，Swift 6 那一支合在它之上。
- **落地模块**：`Package.swift`（宏 target 与它的测试 target）、`Sources/TestSupport/SwiftSectionTestingMacros/`、`SwiftSectionTestingSupport` 的宏声明、`SwiftSectionFixtureSupport` 的 `SuiteBehaviorScanner`、`Tests/MachOSwiftSectionTests/Fixtures/**` 下的 170 个套件、`Tests/SwiftSectionTestingMacrosTests/`、扫描器的样例与测试。
- **文档**：提案 [0100-fixture-suite-macro](../Evolutions/0100-fixture-suite-macro.md)；[FixtureTestingAndContinuousIntegration.md](FixtureTestingAndContinuousIntegration.md)「套件头由 `@FixtureSuite` 生成」一节；`AGENTS.md` 添加夹具测试的一条。没有新术语。
- **验证**：JHs-MacBook-Pro。
  - 宏的 6 个展开测试与扫描器的 9 个测试通过。
  - `swift test --skip IntegrationTests` 里覆盖率不变式通过；另有 150 组失败，在同一台机器、同一份夹具上切到 `next` 跑同一批逐条相同，是那台机器的环境（夹具按 CI 的 ad-hoc 签名重编、与 baseline 的产物不一致，没装 iOS 26.5 模拟器运行时），不是本次引入的。
  - 合并后的构建与全量测试在与 Swift 6 那一支合并后的结果上统一跑，结果见第 146 节。
- **对应版本**：0.28.0；只影响测试，不进发版产物。

## 146. MachO 系列库统一 Swift 6 语言模式并开启三项 upcoming feature

- **时间段**：2026-11-20，六个仓库同名的分支 `feature/swift6-mode-and-upcoming-features`。在 JHs-Mac-Studio 上写，在 JHs-Mac-Studio-Ultra 上构建、测试与收尾。
- **动机**：MachOKit（fork）还停在 swift-tools-version 5.10、Swift 5 语言模式，其余五个包早已是 Swift 6 模式、严格并发按错误执行。用户要求把整个系列迁到 Swift 6，并量一量开启 Swift 7 默认特性的改动量。
- **关键决策**：
  - MachOKit 升到 tools 6.0 进 Swift 6 模式，切换后零错误。不用 6.2：fork 的 CI 用 Swift 6.0 读清单，编译器不认识的特性名会被忽略，CI 证实了这一点。
  - 六个包的每个 Swift target 开启 `ExistentialAny`、`MemberImportVisibility`、`InferIsolatedConformances`，由清单末尾的一个循环统一追加（本库复用清单里已有的常量）。`NonisolatedNonsendingByDefault`、`InternalImportsByDefault`、`ImmutableWeakCaptures`、`StrictMemorySafety` 量过后不做。
  - 源码与测试都交给 `swift package migrate --build-system native` 改。它写的 `internal import` 改回普通 import；Swift 6.4 写出的 `any P?` 改成 Swift 6.3 也认的 `(any P)?`；直接 import `Semantic` 的文件里，裸写的 `Error` 会被 `Semantic.Error` 遮住，改写成 `Swift.Error`。
  - 与 `@FixtureSuite` 宏（第 145 节）同批落地：宏先进 `next`，本支合在其上，宏的测试补了 `SwiftSyntaxBuilder` 的 import。MachOKitExtensions 落地前 rebase 到含 C++ 类索引的 `main`，那批代码补了两个 import 与一处 `any`。
- **落地模块**：六个包的 `Package.swift`；MachOKit 的 49 个文件与其余五个包里约 900 处补 import 与 `any`；本库预修了 `migrate` 跑不起来的 4 处硬错误。
- **文档**：提案 [0101-swift6-mode-and-upcoming-features](../Evolutions/0101-swift6-mode-and-upcoming-features.md)；MachOKitExtensions 与 MachOObjCSection 的提案索引各一行 cross-repository。不配使用指南，没有新术语，`AGENTS.md` 不加条目：漏写 `any` 或漏 import，编译器当场报错。
- **验证**：都在 JHs-Mac-Studio-Ultra 上。
  - 六个包用 Xcode 27.2 与 26.6 都编过，含全部测试目标。MachOKit 的 fork CI 在 Xcode 16.2 与 Linux Swift 6.0.3 上通过。
  - 测试：swift-semantic-string、swift-demangling、MachOKitExtensions 全过；MachOKit（跳过 `AotCachePrintTests`）只剩基线上同样失败的 5 个环境用例；MachOObjCSection 跳过读用户本机文件的 `MachOObjCSectionTests` 类后全过，那个类在基线上同样崩溃。
  - 本库：与第 145 节合并后，Xcode 26.6 下 `swift test --skip IntegrationTests` 555 个 suite、2,915 个测试全过。渲染 A/B（三条腿，基线 `next`）84 对逐字节一致，是在合并宏之前做的；宏只改测试，没有重跑。Tuist 工作区 `warm` 与 `build` 成功。
- **对应版本**：0.28.0；各仓库随下一次正常发版带出。

## 147. 交叉引用索引存得下 `__text` 之前的函数

- **时间段**：2026-11-20，`fix/reference-index-functions-below-text`，在 JHs-Mac-Studio-Ultra 上写与验证。
- **动机**：RuntimeViewer 在 iOS 27 真机上给 `Preferences` 预建交叉引用索引，`CodeReferenceIndex.Builder.add` 的断言「a reference outside the image's __text」每次都触发。原因是主可执行文件的符号表把 `__mh_execute_header`（Mach header 本身，地址 0x100000000）记在 `__text` 下，函数表把它当成一个函数起点，扫描把 header 连同 load commands 当作 `__text` 之前的一个函数来读（这是有意的，见 `FunctionStartOutsideTextTests`）。索引的偏移却从 `__text` 起点算，这个函数里只要扫出一条引用就存不下：Debug 构建触发断言，Release 构建把 -0x3440 截断成 0xFFFFCBC0 存进去，查询时还原出的函数地址差 4 GiB。与 slide 无关，离线读同一个文件也一样。2026-11-19 拆分分层时修过同一个根因（读指令时下溢），但只覆盖了整表那条路；索引早一个月加进来，没跟着改。
- **关键决策**：
  - 偏移改从镜像最低的函数起点算（函数表的起点有序，取第一个；没有起点或它不低于 `__text` 时仍是 `__text` 起点），断言照留：这样一来它恒成立。
  - header 被当作代码扫出的引用本身是假的，整表那条路也有。这次不改：要不要把 `__mh_execute_header` 排除出函数起点，是 MachOKitExtensions 的事，得先查清 macOS 缓存里另外那几个起点落在 `__text` 之外的镜像是怎么回事，用户决定以后再说。
- **落地模块**：`CrossReferenceAnalyzer.referenceIndex(ofImageAt:reportingProgress:)`、`Models/CodeReferenceIndex.swift`（注释与断言文案）。
- **文档**：Modules/CrossReferenceAnalysis.md 的 `CodeReferenceIndex` 一段与测试清单。没有新术语，`AGENTS.md` 不加条目。
- **验证**：都在 JHs-Mac-Studio-Ultra 上，Xcode 27.2。
  - 新测试 `FunctionStartOutsideTextTests.anIndexKeepsTheReferencesOfAFunctionBelowText`：编一个可执行文件，在 `__text` 前的填充区写一条 `bl`。修复前触发同一条断言，进程 SIGTRAP 退出；修复后通过，索引与整表逐键相同。
  - `CrossReferenceAnalysisTests` 整个目标 124 个测试，只有 3 个失败，原因是新 worktree 里没有 `SymbolTestsCore` 夹具；链上夹具后重跑这两个套件（5 个测试）通过。
  - 没跑全量，也没做渲染 A/B：只改了交叉引用索引存偏移的起点，不碰 demangle、打印、索引器与读取层。
- **对应版本**：0.28.0。

## 148. 长类型按括号拆成多行（`MultilineTypeFormatting`）

- **时间段**：2026-11-21，`feature/multiline-type-formatting`，在 JHs-Mac-Studio-Ultra 上写与验证。
- **动机**：RuntimeViewer 里 SwiftUI 视图的 `typealias Body = SwiftUI.ModifiedContent<…>` 印成一行几千个字符，看不出泛型的层级；dump、interface 的长成员签名同样如此。社区工具 TypeAliasFormatter 能按括号排版，但只吃纯文本，丢掉着色、链接与 region。
- **关键决策**：
  - 规则由用户在澄清提问里选定：一行放得下的类型不动；放不下的类型（最外层泛型参数列表的 `>` 落在行宽之后）整个照 TypeAliasFormatter 的结构规则拆——多参数泛型每个参数一行，单参数泛型、元组、函数类型与参数列表、`[…]` 只在里面有拆开的部分时才拆。适用于所有类型位置。
  - 做成调用方在出口调用一次的纯格式化函数，不改打印器、不加打印配置：类型来自两套打印器，公开打印入口互相调用，嵌套定义契约只允许缩进随层级变化。
  - 行宽不计行首缩进，同一个声明在任何嵌套深度拆得一样，`marksNestedDefinitions` 的契约格式化后仍成立；插入的换行与缩进沿用相邻括号或逗号的 identifier，region 不会被切断。
  - 括号只在 `.standard` 组件里认，字符串、反引号、行注释、`->` 不算；括号不配对的行（dump 的 `< infix` 运算符）原样保留。`<…>` 里写着 `where`、`A: P` 或 `==` 的是泛型签名，不按参数拆——这条是对系统 SwiftUI 实测时发现后补的。
- **落地模块**：`SwiftDeclarationRendering`（`MultilineTypeFormatting` 与三个 internal 扩展）、`SwiftSectionKit`（`InterfaceRequest` / `DumpRequest` 的 `multilineTypeFormatting`）、`swift-section`（`MultilineTypeOptionGroup`：`--multiline-types`、`--maximum-line-width`）、`Package.swift` 与 Tuist 命令行工程的依赖。
- **文档**：提案 [0102-multiline-type-formatting](../Evolutions/0102-multiline-type-formatting.md)；术语表新增 long type / multiline type formatting；`SwiftSectionKit.md`（中英两份）、[Modules/SwiftSectionKit.md](Modules/SwiftSectionKit.md)、agent 插件的 swift-section skill、`AGENTS.md` 的模块清单。不另写实现说明：规则与取舍都在提案和类型的文档注释里。
- **验证**：都在 JHs-Mac-Studio-Ultra 上，Xcode 26.6。
  - 定向测试全过：`MultilineTypeFormattingTests`、`MultilineTypeFormattingPreservationTests`、`NestedDefinitionRegionContractTests`（含新变体，进程内与文件两种读取器）、`MultilineTypeFormattingRequestTests`、`DumpAndInterfaceRequestTests`、`MultilineTypesFlagTests`、`CommandRequestMappingTests`、`CommandLineStreamWriteScanTests`。
  - 没跑全量：机器负载高，两次开跑都停掉了，用户决定以定向测试交付。`swift test` 没法把进程限制在指定核数——`SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH` 只限同时跑几个测试，测试内部建索引照样铺满全部核。功能默认关闭、打印器未改，关闭时的输出由构造保证不变；渲染 A/B 不适用。
  - 对系统 SwiftUI 实测（debug 构建的 CLI）：`dump --sections types` 23.0 秒对 23.3 秒，65,207 行变 77,333 行；`interface` 124,716 行变 145,625 行，CPU 时间多约 4 秒（这一组与别的测试同时跑，墙钟不作数）。实测时发现并修掉了 dump 泛型签名被误拆的问题。
  - `swift-section` 实跑：`--multiline-types --maximum-line-width 60` 拆开 fixture 的长字段；只给宽度时退出码 64。`claude plugin validate` 两项通过；Codex 的 `validate_plugin.py` 本机没有，未跑。
- **对应版本**：0.28.0。RuntimeViewer 的开关与调用是它自己的后续改动。

## 149. 跨引用测试的整份 cache 扫描限并发，Tuist 里扫描模块在 Debug 下开优化

- **时间段**：2026-11-21，`feature/cross-reference-test-scan-load`，在 JHs-Mac-Studio-Ultra 上写与验证。
- **动机**：在 Tuist workspace 里跑 Debug 测试，xctest 长时间占满 28 核：`CrossReferenceAnalysisTests` 的 124 个测试要 841 秒，xctest 累计 CPU 约 234 分钟。采样定位到两个原因：四个测试辅助函数用不设上限的 `DispatchQueue.concurrentPerform` 扫描整份 dyld cache；`-Onone` 下扫描热路径的区间循环走未特化的 `IndexingIterator.next()`，每条指令查一次元组类型元数据，28 个线程争元数据缓存的同一把锁。
- **关键决策**：
  - 测试 target 新增 `ImageScanConcurrency`：全进程共用一个 `DispatchSemaphore` 名额（`max(2, 核心数 / 2)`），每次调用最多开名额那么多个工作线程，靠共享游标取下标。名额必须全进程共用：Swift Testing 并行跑套件，按调用限宽会叠加回满核。不许嵌套调用。四处扫描改走它，`ParallelScanSourceTests` 禁止这个 target 里再直接调 `concurrentPerform`，`AGENTS.md` 加了对应条目。
  - Debug 提速只改 Tuist 开发 workspace，不改 MachOKitExtensions 源码：`Tuist/Package.swift` 让 `MachOCodeReferences`、`ARM64InstructionDecoding` 在所有配置下用 `-O`。本包 `CrossReferenceAnalysis` 保持可调试；复测时它与 `ObjCCodeReferences` 已不占显著时间，不扩大名单。原生 workspace、`swift test` 与 CI 不变。
  - 开头约 35 秒仍满核：那是 Swift Testing 自己按核心数并行跑二十多个测试，不是这四处扫描。用户决定不限制测试运行器的并行度。
- **落地模块**：`Tests/CrossReferenceAnalysisTests`（`ImageScanConcurrency`、`ImageScanConcurrencyTests`、`ParallelScanSourceTests`，四处调用点）、`Tuist/Package.swift`。
- **文档**：提案 [0103-cross-reference-test-scan-load](../Evolutions/0103-cross-reference-test-scan-load.md)；[FixtureTestingAndContinuousIntegration.md](FixtureTestingAndContinuousIntegration.md) 新增「整份 cache 扫描共用一份并发名额」，[TuistDevelopment.md](TuistDevelopment.md) 新增「扫描模块在 Debug 下也开优化」；`AGENTS.md` 的测试规则。没有新术语，不另写实现说明。
- **验证**：都在 JHs-Mac-Studio-Ultra 上，Xcode 27.2，Tuist workspace 的 Debug 配置。
  - `-only-testing:CrossReferenceAnalysisTests`：841 秒降到约 91–93 秒，xctest 累计 CPU 约 14 030 秒降到约 829–843 秒（约 17 倍）。
  - `MachOSwiftSection Tests` 整个 scheme：3005 个通过、0 失败、7 个跳过，634 秒。`next` 上 `SwiftSectionTestingMacrosTests` 因 `Unable to resolve module dependency: 'SwiftSectionTestingMacros'` 编不过，测量与全量时临时套用了 `feature/shared-macho-testing-support` 里 `Package.swift` 的两行修复，没有提交。
  - 不涉及打印与读取层，渲染 A/B 不适用。
- **对应版本**：0.28.0；只改测试与开发 workspace，不影响库的发布内容。

## 150. 测试支持的通用部分迁入 MachOKitExtensions

- **时间段**：2026-11-20 至 2026-11-21，两个仓库同名分支 `feature/shared-macho-testing-support`；MachOKitExtensions 一侧随 3.2.0 发布。在 JHs-Mac-Studio-Ultra 上实现与测试。
- **动机**：MachOKitExtensions 接过 Mach-O 层以后，两个包的测试各写一套辅助并在分叉（取本机 cache、选 slice、现编 dylib、归档 cache 路径、跨读取器写法、包装读取器）。按 0003 定下的归属，`MachO` 前缀的模块归 MachOKitExtensions。
- **关键决策**：
  - MachOKitExtensions 新增 `MachOFixtureSupport`（不依赖 Testing）与 `MachOTestingSupport`（依赖 Testing）两个 product；本包两个 support target 依赖并 re-export 它们，搬走的文件删除，SymbolTests 的名字、本包命名的 cache、按本包名字的 `ExclusiveImageAccess` 初始化作为 extension 留下。
  - `MachOSwiftSectionFixtureTests` 改为 `MachOFixtureTests` 的子类；测试基类仍是「继承基类拿到镜像」的写法，`@MainActor` 照旧。
  - 486 处跨读取器调用里 478 处改成成对传入、单个闭包的重载；41 处现编改用 `FixtureCompiler`，约 66 处选 slice 改用 `HostSlice`，27 处只读本机 cache 的地方改用 `FullDyldCache.cachedHost`。
  - `.print()` 的静默开关改成运行时环境变量 `MACHO_TESTING_SILENT=1`（CI 与 Tuist 的测试 scheme 都设了）。
  - Tuist：own-remote 的包也扫描 import Testing 的 target，给 MachOKitExtensions 的 `MachOTestingSupport` 补宏插件路径；清单末尾的适配段把依赖宏 target 的测试也拿掉（0100 带来的 `SwiftSectionTestingMacrosTests` 让 Tuist workspace 编不过）。
  - 同一批里 MachOKitExtensions 还换掉了全部 `NSLock`（改用 FrameworkToolbox 的 `Mutex`，因此不再支持 Linux），并把 `Sources/` 按层分组（它的提案 0007）。
- **落地模块**：`Package.swift`、`Sources/TestSupport/`、`Tests/` 下约 180 个测试文件、`TuistScript.sh`、`Workspace.swift`、`.github/workflows/macOS.yml`。
- **文档**：提案 [0104-shared-macho-testing-support](../Evolutions/0104-shared-macho-testing-support.md)；[FixtureTestingAndContinuousIntegration.md](FixtureTestingAndContinuousIntegration.md)「测试支持的通用部分在 MachOKitExtensions」；[TuistDevelopment.md](TuistDevelopment.md)；`AGENTS.md` 的测试一节与 `Sources/` 一节。没有新术语。
- **验证**：Ultra，Xcode 27.2。`swift test --skip IntegrationTests` 每一部分后都是 2,914 个通过、退出码 0（改动前 2,916：删 4 个随代码搬走的测试，加 2 个）；所有测试 target 与可执行文件都编过；`./TuistScript.sh test` 远程模式 `TEST SUCCEEDED`（2,953 个测试），编过 MachOKitExtensions 的 `MachOTestingSupport`；MachOKitExtensions 一侧全量测试与 TSTables、Espresso 普查通过。合进 `next` 前在合并了第 149 节的结果上重跑：`swift test --skip IntegrationTests` 2,971 个通过，`./TuistScript.sh test` 远程模式 3,003 个通过、0 失败、7 个跳过，退出码都是 0。
- **对应版本**：0.28.0；依赖 MachOKitExtensions 3.2.0。

## 151. 类型索引独立成 swift-type-indexing 包，并接入 MachOObjCSection 与 RuntimeViewer

- **时间段**：2026-11-23 至 2026-11-24，六个仓库：新仓库 swift-type-indexing（`main`，0.1.0、0.1.1），swift-apinotes fork（0.3.0），swift-semantic-string（0.7.0），MachOObjCSection（0.8.209），本仓库与 RuntimeViewer 的 `feature/swift-type-indexing-package`。在 JHs-Mac-Studio 上写、在 JHs-Mac-Studio-Ultra 上编译与测试。
- **动机**：RuntimeViewer 把 UIKit 的桥接类型显示成 `__C.UICellConfigurationState`。二进制只记 ObjC 运行时名，改名只在 SDK 的 API notes 里；本仓库已有的 `TypeIndexing` RuntimeViewer 用不上，而且 API notes 的改名规则有误。
- **关键决策**：
  - `TypeIndexing` 整体搬进独立包 swift-type-indexing，模块名不变；新包不依赖本仓库与 MachOObjCSection，补私有类归属的那一层改为协议 `DeclaredTypeNameSource`，由 MachOObjCSection 的 `ObjCTypeIndexing` 实现。本仓库只留适配层 `SwiftTypeNameResolution`（`TypeDatabaseTypeNameResolver`、`SwiftInterfaceBuilderTypeNameProvider`）。
  - 搬家同时修两处：API notes 里只有 `SwiftPrivate` 的类型加 `__` 前缀、有 `SwiftName` 的直接用它；只装 Command Line Tools 时也找得到 sourcekitd。新增 `SDKPlatform.macCatalyst`，先搜 iOSSupport。
  - MachOObjCSection 按 API notes 在头文件里标 `NS_SWIFT_NAME` / `NS_REFINED_FOR_SWIFT`；验收时两个宏改用 Xcode 的宏色，为此 swift-semantic-string 加 `SemanticType.macro`（冻结编码 22）。`swift-section objc` 加同类开关。
  - 验收时发现 SourceKitService 涨到 80 GB：每个生成的模块接口从不 `editor.close`。swift-type-indexing 0.1.1 改为读完即关、同时最多 2 个，本仓库与 RuntimeViewer 的下限都抬到 0.1.1。
- **落地模块**：`Package.swift`（删 `TypeIndexing` target 与其测试，加 swift-type-indexing）、`Sources/Output/SwiftTypeNameResolution/`、`Sources/Executables/swift-section/`（`interface` 与 `objc interface` 的开关）、`Sources/Commands/SwiftSectionKit/`。
- **文档**：提案 [0105-swift-type-indexing-package](../Evolutions/0105-swift-type-indexing-package.md)；实现说明搬到 swift-type-indexing 的 `Documentations/Internal/TypeIndexingPipeline.md`；[SupplementaryTypeMappings.md](../SupplementaryTypeMappings.md)；术语表新增「type index（类型索引）」。
- **验证**：实现时本仓库的相关测试与夹具测试通过，RuntimeViewer Core 与应用层整套测试在 Ultra 上跑过（红的都是已知基线或满载超时，单独重跑通过）。落地验证见提案决策日志最后一行。
- **对应版本**：0.28.0；依赖 swift-type-indexing 0.1.1、MachOObjCSection 0.8.209、swift-semantic-string 0.7.0。

## 152. C 导入类型的名字统一成 Swift 名，并能切换回 C 名

- **时间段**：2026-11-24，本仓库与 RuntimeViewer 的 `feature/c-imported-type-name-spelling`，叠在第 151 节的分支上。在 JHs-Mac-Studio 上写、在 JHs-Mac-Studio-Ultra 上编译与测试。
- **动机**：RuntimeViewer 显示 AttributeGraph 的 `AGWeakAttribute` 时，声明行是描述符给的 Swift 名 `AnyWeakAttribute`，扩展头与成员类型却是 mangled 的 `__C.AGWeakAttribute`。
- **关键决策**：
  - 新增 `CImportedTypeNameSpelling`（`.swiftName` 默认、`.cName`）：Swift 名模式让声明、成员类型与扩展头一致——解析器找得到模块就带模块，本镜像描述符改过名的写裸名；C 名模式一律照 mangling 写，不问解析器。
  - 描述符的名字只在可信时采用（`CImportedTypeSwiftNameTable.trustsUserFacingName`）：ABI 名以描述符名字结尾的不信，导入成成员的类型（描述符只存 `Key`）由此退回 C 名。
  - 扩展头一并修，只动根在 `__C` 的扩展，其余逐字节不变。
  - `marksCImportedTypeNames` 在名字上标出另一种写法（注释结构的一种 kind，分隔符用 `|`，因为 swift-semantic-string 不许 kind 里有控制字符），RuntimeViewer 据此在声明行尾画可点击的标签。
- **落地模块**：`Sources/Output/SwiftPrinting/`（`CImportedTypeNameSpelling`、`CImportedTypeSwiftNameTable`、`AnnotationRegionKind+CImportedTypeName`、`SwiftDeclarationPrinter+Headers` 等）、`Sources/Executables/swift-section/`（`--c-imported-type-name-spelling`）、`Sources/Commands/SwiftSectionKit/`、`Tests/SwiftInterfaceTests/CImportedTypeNameSpellingTests.swift`（现场编译的桥接头 dylib）。
- **文档**：提案 [0106-c-imported-type-name-spelling](../Evolutions/0106-c-imported-type-name-spelling.md)；README 与 swift-section 插件 skill；术语表新增「C-imported type name spelling（C 导入类型名拼写）」，可信规则写在那里，不另写实现说明。
- **验证**：相关测试 43 条全过；全量 22 个目标中只有 `IntegrationTests` 报读不到本机没有的文件（`Xcode-26.3.0.app`、iOS 18.5 模拟器运行时），与基线同类。落地验证见提案决策日志最后一行。
- **对应版本**：0.28.0。

## 153. 被 SDK 搬过家的 Swift 类型，按现在声明它的模块打印

- **时间段**：2026-11-25，本仓库与 swift-type-indexing 的 `feature/moved-swift-type-modules`。在 JHs-Mac-Studio 上写（swift-type-indexing 在本机编译测试）、在 JHs-Mac-Studio-Ultra 上编译与测试本仓库（沙盒里带 swift-type-indexing 功能分支的拷贝）。
- **动机**：`CGFloat` 在 SDK 里由 CoreFoundation 声明，二进制里却叫 `CoreGraphics.CGFloat`；macOS 15 起约 370 个 SwiftUI 类型搬进 SwiftUICore，二进制仍写 `SwiftUI.View`。原因是 `@_originallyDefinedIn` 让 mangling 永远用旧模块。interface 照 ABI 印出的名字能编过，但和 SDK 对不上。
- **关键决策**：
  - 搬家记录来自 SDK 的文本 `.swiftinterface`（扫描全部模块、只看第 0 列），不经 sourcekitd：sourcekitd 的接口不留属性，也只覆盖二进制直接链接的模块。
  - 是否改写看二进制编译所用的 SDK 版本，按平台取搬家版本（Catalyst 回退 iOS，visionOS 换算 iOS 版本），macOS 14 的 SwiftUI 不改。
  - 打印器新角色 `MovedTypeModuleResolving`，按最外层类型提问，嵌套类型、模块选择器与扩展头都跟着最外层；`__C` 永不参与。
  - 独立开关 `interface --resolve-moved-type-modules`，默认关闭（输出会随宿主 SDK 变化）；与 `--resolve-c-module-names` 同开时共用一个 provider 与一个数据库（`SDKTypeNameResolutions`）。dump、diff、snapshot、evolution 不改。
- **落地模块**：swift-type-indexing 的 `MovedTypeIndex`、`TypeDatabase.declaringModuleName(ofMovedTypeNamed:originallyDefinedIn:builtAgainst:)`；本仓库 `Sources/Output/SwiftPrinting/`（`MovedTypeModuleResolving`、`NodePrintable`、`TypeNodePrintable`、`SwiftDeclarationPrinter+Headers`）、`Sources/Output/SwiftTypeNameResolution/`（`TypeDatabaseMovedTypeModuleResolver`、`SDKTypeNameResolutions`）、`Sources/Commands/SwiftSectionKit/Swift/InterfaceRequest.swift`、`Sources/Executables/swift-section/Commands/InterfaceCommand.swift`。
- **文档**：提案 [0107-moved-swift-type-modules](../Evolutions/0107-moved-swift-type-modules.md)；术语表新增「moved type」；swift-type-indexing 的 `TypeIndexingPipeline.md` 新增「搬家记录」一节；插件 skill 与 `Modules/SwiftInterface.md`。
- **验证**：Ultra（Xcode 26.6）全量 `swift test --skip IntegrationTests` 2969 个测试全过；TipKit 与 DeveloperToolsSupport 在 macOS 27.2 与 14.6 cache 上的前后对比见提案决策日志。
- **对应版本**：0.28.0；依赖 swift-type-indexing 0.2.0（2026-11-25 发版）。

## 154. 私有 CF 类型按导出 `GetTypeID` 的镜像解析所属模块

- **时间段**：2026-11-25，本仓库的 `feature/private-cf-type-modules`。在 JHs-Mac-Studio 上写，在 JHs-Mac-Studio-Ultra 上编译、测试与对系统镜像做前后对照。
- **动机**：`interface --resolve-c-module-names` 只认得 SDK 里有头文件的 C 导入类型；私有 CF 类型（`CGSVGDocumentRef`、`AGGraphRef`、`RIO…Ref`）在 0106 之后只印描述符给的裸名，看不出属于哪个框架。macOS 27.2 的 cache 里 Swift 用到 66 个 CF 类，20 个是私有的。
- **关键决策**：
  - 模块按「哪个镜像导出 `<名字>GetTypeID`」定：46 个公开 CF 类验证全对。只读根镜像与直接依赖。
  - 走 swift-type-indexing 现成的 `DeclaredTypeNameSource` 注册表，不另写打印器解析器；打印器、swift-type-indexing、CLI 参数都不改。
  - `TypeDatabase` 按镜像路径去重、静默丢掉第二个来源，所以一个依赖的 ObjC 名字与 CF 类型合成一个 `ImageDeclaredTypeNames`。
  - `GetTypeID` 只负责定位；「是不是 CF 类型」由根镜像的 foreign class 描述符（C 导入、从 C typedef 升格来的 class）决定，挡掉 `CFRef` 这类非类型名字与同名的 `swift_wrapper` typedef。
- **落地模块**：`Sources/Output/SwiftTypeNameResolution/`（`CFDeclaredTypeNames`、`ImageDeclaredTypeNames`、`SwiftInterfaceBuilderTypeNameProvider.declaredTypeNameSources(root:dependencies:)` 与 `cfTypedefNames(referencedBy:)`）、`Sources/Executables/swift-section/Commands/InterfaceCommand.swift` 的帮助文字。
- **文档**：提案 [0108-private-cf-type-modules](../Evolutions/0108-private-cf-type-modules.md)；插件 skill 第 8 节；`AGENTS.md` 的 SwiftTypeNameResolution 一条。没有新术语，不另写使用指南或实现说明。
- **验证**：Ultra（Xcode 26.6）全量 `swift test --skip IntegrationTests` 2978 个测试全过；两条回归测试（去重、foreign 描述符闸门）都先红后绿。macOS 27.2 系统镜像前后对照：SwiftUICore 300 行、AppKit 16 行、RealityIO 976 行变化，全是私有 CF 类型带上了模块，耗时测不出变化。
- **对应版本**：0.28.0。RuntimeViewer 发版后接入（把 `ObjCDeclaredTypeNames` 换成 `ImageDeclaredTypeNames`）。

## 155. C 导入类型的拼写补齐：同名类型去掉 `__C`，布局注释跟着打印器的拼写

- **时间段**：2026-11-25，本仓库的 `feature/consistent-c-imported-type-spelling`，在 JHs-Mac-Studio-Ultra 上写、编译与测试。
- **动机**：打 macOS 27.2 的 AttributeGraph（显示 C 导入类型、模块选择器、展开字段偏移）时，同一个类型写法混用：`struct AGDescriptionOption {` 的扩展头是 `extension __C::AGDescriptionOption`；`var base: AnyWeakAttribute` 下面的注释写 `identifier (__C.AGAttribute)`，也不带 `::`。
- **关键决策**：
  - 名字表收「没有 ABI 名」的描述符：编译器只在 Swift 名与 C 名不同时才写 ABI 名（IRGen `computeIdentity`），所以这样的描述符证明两个名字是同一个。只收直接位于 `__C` / `__C_Synthesized` 的、非相关实体的；import info 读不出来的不收。
  - 本镜像没有描述符的类型（只在签名里出现、没人要它的 metadata）照旧写 `__C::`。查别的镜像的描述符（`AGSubgraphRef` 在 SwiftUICore 里记作 `Subgraph`）另开提案。改了名但不可信的（`AGTreeValue` → `TreeValue`）不动。
  - 展开字段偏移树的行存类型节点，interface 打印器经自己的 `typeDemangleResolver` 印它，与字段声明同拼写（C 名开关、模块选择器、`any`、语法糖、私有类型不带判别符）；dump 不打开开关，照旧 `.default`。离线与进程内两条后端一起改，进程内的全进程缓存行也带节点，渲染时不再 demangle。
- **落地模块**：`Sources/Output/SwiftPrinting/`（`CImportedTypeSwiftNameTable.knownSwiftName(ofDescriptorNamed:importInfo:isDirectlyInImportedModule:)`、`SwiftDeclarationPrinter+Headers` 打开开关）、`Sources/Output/SwiftDeclarationRendering/`（`DeclarationRenderConfiguration.fieldLayoutTypeName(printedName:typeNode:)`、两条后端改成异步渲染、`NestedFieldOffsetLevel` 带节点）、`Sources/Analysis/SwiftLayout/NestedFieldOffsetTree.swift`（`NestedFieldOffset.typeNode`）、`swift-section interface --c-imported-type-name-spelling` 的帮助文字。
- **文档**：提案 [0109-consistent-c-imported-type-spelling](../Evolutions/0109-consistent-c-imported-type-spelling.md)；术语表「C-imported type name spelling」；插件 skill 第 8 节；SwiftLayout 模块文档的关键契约、[FieldLayoutRendererReaderSpecialization.md](FieldLayoutRendererReaderSpecialization.md)。
- **顺带发现**：符号索引的建索引死锁（同一镜像 15 个以上并发建索引时占满大栈线程池），`next` 上就有，记在提案后续项，没在本分支修。
- **验证**：Ultra（Xcode 26.6）全量 `swift test --skip IntegrationTests` 2997 个测试，只有已知的负载偶发 `BoundedConcurrentMapTests` 一条超时，单独重跑全过；每步的行为测试先红后绿。macOS 27.2 的 AttributeGraph 前后对照 `__C` 从 73 处降到 60 处；SwiftUICore 打开展开字段偏移的 interface 慢 4%（7.10 → 7.39 秒），进程内缓存多占约 2.1 MB（[ReviewAdjudications](ReviewAdjudications.md) A91）。
- **对应版本**：0.28.0。

## 156. IntegrationTests 的演进套件合并：Swift 与 ObjC 共用一套版本轴

- **时间段**：2026-11-26，本仓库的 `feature/unify-evolution-integration-suites`。在 JHs-Mac-Studio 上写，在 JHs-Mac-Studio-Ultra 上编译。
- **动机**：IntegrationTests 的四套演进手检套件（Swift 报告、Swift 联合接口、ObjC 报告、ObjC 联合头文件）各自把同几条版本轴再定义一遍：SwiftUI 加 SwiftUICore 的两条轴各写了四次，51 份归档 cache 的清单挂在 Swift 接口套件上、别的套件去借它的类属性，ObjC 侧为了把 `__swift5_*` 换成 `__objc_*` 多出一层基类；四条管线又各把单镜像与镜像组写两遍。两个 Swift 侧 `DyldCacheTests` 的注释写着读 AppKit，实际读的是 SwiftUI。
- **关键决策**：
  - 一个套件实例为 Swift 与 ObjC 各存一条轴，按镜像带不带该语言的元数据筛版本，主镜像不带的版本不上这条轴。
  - 单镜像与镜像组仍走构建器的两个入口（`comparesImageGroups`）：镜像组入口给版本描述写镜像名、不带 provenance，一律走它会改变输出。
  - 每种输出保留一对显式的一行测试，不用参数化测试：51 版归档轴一点就跑全部管线要几个小时。
  - 默认三版本轴上 Swift 一侧沿用实际读的 SwiftUI、ObjC 一侧沿用 AppKit，拆成两个套件，改正过时的注释。原有 43 个「轴 × 输出」组合与输出文件名不变，只改测试名。
- **落地模块**：`Tests/IntegrationTests/Evolution/`（`EvolutionAxis.swift`、`EvolutionDumpTests.swift`、`EvolutionTests.swift`）与 `SwiftInterfaceTestSupport.swift` 的 `write(_:forImageGroup:)`；删去 `SwiftDiffing/ABIEvolutionTests.swift`、`SwiftInterface/SwiftEvolutionInterfaceBuilderTests.swift`、`ObjCDiffing/ObjCAPIEvolutionTests.swift`。
- **文档**：提案 [0110-unify-evolution-integration-suites](../Evolutions/0110-unify-evolution-integration-suites.md)；[ABIEvolutionDesign.md](ABIEvolutionDesign.md) 的集成套件一段。没有新术语，不另写使用指南或实现说明。
- **验证**：只编译、没运行（IntegrationTests 不让 agent 跑）：Ultra 上 Xcode 26.6 与 27.2 的 `swift build --build-tests` 都通过。改前改后的输出是否逐字一致，待维护者挑一条轴比对。
- **对应版本**：0.28.0（只改测试目标）。

## 157. IntegrationTests 的 diff 与接口套件合并：三类手检输出共用一套骨架

- **时间段**：2026-11-26，本仓库的 `feature/unify-diff-and-interface-integration-suites`。在 JHs-Mac-Studio 上写，在 JHs-Mac-Studio-Ultra 上编译。
- **动机**：0110 合并演进套件之后，单版本接口与两版本 diff 两类手检套件还各写各的。diff 自带三个「新旧两版」基类，读 cache 只开主文件，和演进套件、CLI 都不一样，`DyldCacheTests` 的注释写 SwiftUI、实际读 AppKit；接口套件为了开一个「只印导出声明」把整份配置抄了一遍，还用 `machO is MachOImage` 判读取器；两类都只出 Swift，AppKit 的 ObjC 部分只有演进套件看得到。
- **关键决策**：
  - 三类输出进同一个目录 `Tests/IntegrationTests/InspectionDumps/`，共用 `InspectionDumpTests`：输出目录、索引配置、计时、`DumpOutput` 与 `deliver`、泛型的 `preparedObjCIndexer`。
  - diff 与演进共用版本轴：diff 读轴上首尾两个版本的主镜像；cache 对改用 `MultiVersionDyldCacheImageTests`，整份打开；模拟器与 Xcode 两个两版基类搬进轴文件、各自给出轴；轴类型去掉 `Evolution` 前缀。
  - 单版本接口不走版本轴：它要读进程内的 `MachOImage`，而轴与演进构建器只收 `MachOFile`。
  - 每类一个输出种类枚举加一个 `dump` 入口。AppKit 的接口套件加整镜像的 ObjC 头文件（`objc dump` 的管线，四种注释全开），AppKit 的 diff 套件加 ObjC 变更列表与 JSON，Swift diff 报告加 JSON。套件类名保留（它们是维护者临时改读别的镜像的探针），测试名改成「种类 + 去向」；接口 14 个、diff 24 个，演进 43 个不变。
- **落地模块**：`Tests/IntegrationTests/InspectionDumps/`（`InspectionDumpTests.swift`、`VersionAxis.swift`、`InterfaceDumpTests.swift`、`InterfaceTests.swift`、`DiffDumpTests.swift`、`DiffTests.swift`，以及从 `Evolution/` 移来的 `EvolutionDumpTests.swift`、`EvolutionTests.swift`）；`Package.swift` 给 IntegrationTests 加 `ObjCDeclarationRendering`。删去 `SwiftInterface/SwiftInterfaceBuilderTests.swift`、`SwiftInterface/SwiftDiffableInterfaceBuilderTests.swift`，`SwiftInterface/SwiftInterfaceTestSupport.swift` 移成 `InspectionDumpTests.swift`。
- **文档**：提案 [0111-unify-diff-and-interface-integration-suites](../Evolutions/0111-unify-diff-and-interface-integration-suites.md)；[ABIEvolutionDesign.md](ABIEvolutionDesign.md) 的集成套件一段改了目录。没有新术语，不另写使用指南或实现说明。
- **验证**：只编译、没运行（IntegrationTests 不让 agent 跑）：Ultra 上 Xcode 26.6 与 27.2 的 `swift build --build-tests` 都通过，新文件没有警告。diff 的 cache 对改为整份打开，输出可能与改前不同；改前改后的比对待维护者做。维护者在接口套件里未提交的实验（读 AttributeGraph、显示 C 导入类型、类型名解析）落地前先单独提交，合并时按新结构处理，只留在历史里。
- **对应版本**：0.28.0（只改测试目标）。

## 158. `@objc @implementation` 只剩 ivar 的存储属性按 ObjC 类型还原 Swift 类型

- **时间段**：2026-11-26，本仓库的 `feature/objc-ivar-type-recovery`。在 JHs-Mac-Studio 上写，在 JHs-Mac-Studio-Ultra 上编译和测试。
- **动机**：RuntimeViewer 看 Mac Catalyst 的 UIKitCore，`_UISplitViewControllerAdaptiveLayoutTransition` 的 24 个存储属性在 Swift 接口里全是「Swift type not recoverable」注释，而 ObjC 头文件一侧已经显示出其中 12 个的类型。
- **关键决策**：
  - 按编译器写 ivar encoding 的规则（IRGen `buildIvar`）分流：完整 encoding 只写给能原样表示成 ObjC 的类型，所以就是 Swift 类型本身，不桥接、`id` 是 `AnyObject`；`?` 是桥接类型，读 ObjC 属性的 `T` 特性按导入规则还原，只认桥接表里的类与裸 `id`（`unowned` 的存储也写 `?`）；`weak` 的存储对类也写 `?`，读属性、不桥接，写 `T?`；空 encoding 仍是注释。
  - 对象可空性未知写 `T!`，`readonly` 写 `let`；block、指向结构体的指针、位域、无名结构体还原不出。`NS_ENUM` 的 `q`、`^v`、`#` 之类的同码异型照导入规则打，与 ObjC 一侧一致。
  - C 基本类型可按 `SwiftDeclarationPrintConfiguration.cTypeReplacements` 改写（`double` → `CGFloat`），调用方用 `applyTransformers(_: Transformer.ObjCConfiguration)` 把 ObjC 一侧的 C Type Replacement 交进来；只换类型本身。
- **落地模块**：`SwiftObjCInterop`（新增 `ObjCInstanceVariableSwiftType`，`ObjCImportedTypes` 加 `triviallyRepresentedTypeNode` / `bridgedTypeNode` / `Position.weakStorage`）、`SwiftPrinting`（还原的声明、`cTypeReplacements`，新依赖 `ObjCOutputTransformer`）、`SwiftDump`（ivar 行与来源注释）；夹具 `ObjCImplementationFixture` 加 `AdaptiveTransitionWidget`。
- **文档**：提案 [0112-objc-ivar-type-recovery](../Evolutions/0112-objc-ivar-type-recovery.md)；[ObjCImplementationClassRecognition.md](ObjCImplementationClassRecognition.md) 与 [Modules/SwiftObjCInterop.md](Modules/SwiftObjCInterop.md) 补了还原规则。没有新术语，不另写使用指南。
- **验证**：Ultra 上相关的五个套件全过；整套测试的失败全是构建槽位检出里缺 `SymbolTestsCore` fixture，没有别的原因。
- **对应版本**：0.28.0。RuntimeViewer 抬依赖并把 ObjC 的 C 类型替换交给 Swift 打印之后，App 里才看得到 `CGFloat` 一类的替换。

## 159. IntegrationTests 手检套件按来源分，框架交给具名配置

- **时间段**：2026-11-26，本仓库的 `feature/source-based-inspection-dump-suites`。在 JHs-Mac-Studio 上写，在 JHs-Mac-Studio-Ultra 上编译。0111 的后续，按用户要求直接做、不写提案。
- **动机**：0111 之后，手检套件的类型名还是很长（`EvolutionTestSuite.SwiftUIImageGroupArchivedDyldCacheTests`），而且按框架开套件：同一种版本来源，SwiftUI、AppKit、镜像组各一个类，测试在每个类里重写一遍。
- **关键决策**：
  - 套件只按版本或镜像的来源分，挂在三个短命名空间下：`Interface.SystemCache` / `ArchivedCache` / `File` / `InProcessImage` / `XcodeFile`，`Diff.SimulatorFiles` / `Caches` / `ArchivedCaches` / `XcodeFrameworks`，`Evolution.Caches` / `ArchivedCaches` / `SimulatorFiles`。不写限定某个框架的套件。
  - 读哪个框架交给具名配置：`CacheImagesConfiguration`（`.swiftUI`、`.swiftUICore`、`.appKit`、`.swiftUIGroup`、`.appKitGroup`；列多个镜像就是镜像组，不再单开套件）、`SimulatorFilePairConfiguration`（`.swiftUICore`、`.swiftUI`）、`XcodeFrameworkPairConfiguration`（`.dvtProductsUI`）。三个轴基类各读一个 `configuration` 类属性，原来的 `cacheImageName(s)`、`oldFileName` 一类属性删掉。接口套件的镜像本来就是基类的一个类属性，照旧。要看别的框架，加一份配置、把套件指过去。
  - 每个套件把这一类的输出各写一遍，Swift 与 ObjC 都写：接口 20 个、diff 24 个、演进 25 个测试；测试函数名与输出文件名不变。默认配置取覆盖面最广的：演进的两个 cache 套件读 SwiftUI 加 SwiftUICore，diff 与接口的 cache 套件读 AppKit。AppKit 的演进、SwiftUI 的模拟器 diff 不再默认跑，要看时改配置。
  - pack 门面那个测试改成取前三个版本、不足三个时打印一行说明；配置是镜像组时，它只印各版本的主镜像，不再与 `swiftInterfaceString` 逐字相同。
- **落地模块**：`Tests/IntegrationTests/InspectionDumps/`：`InterfaceTests.swift`、`DiffTests.swift`、`EvolutionTests.swift`；原来的 `VersionAxis.swift` 按职责拆成五个文件——`VersionAxis.swift`（轴的值类型）、`VersionAxisDumpTests.swift`（协议与共享的 ObjC 快照）、`MultiVersionDyldCacheImageTests.swift`、`CrossVersionMachOFileTests.swift`、`CrossVersionXcodeFrameworkTests.swift`（每个轴基类与它的配置类型一个文件）。
- **文档**：[ABIEvolutionDesign.md](ABIEvolutionDesign.md) 的集成套件一段改用新的套件与配置名。没有新术语，不另写使用指南或实现说明；提案 0111 是落地时的快照，不改。
- **验证**：只编译、没运行（IntegrationTests 不让 agent 跑）：Ultra 上 Xcode 26.6 与 27.2 的 `swift build --build-tests`。
- **对应版本**：0.28.0（只改测试目标）。

## 160. 交叉引用召回补漏：按 Swift 类型查询、GOT 槽地址、selector 引用、ivar 读法与取函数地址

- **时间段**：2026-11-26，四个仓库的 `feature/cross-reference-recall-gaps`（MachOKitExtensions、MachOObjCSection、本仓库、RuntimeViewer）。在 JHs-Mac-Studio 上写，在 JHs-Mac-Studio-Ultra 上编译测试。提案 [0113](../Evolutions/0113-cross-reference-recall-gaps.md)，愿景《不依赖 IDA 的逆向》第 1 阶段的补漏。
- **动机**：0097 落地时没有做全面核对。按 2026-11-18 的方法（Finder 26.5.2 与 ControlCenter 26.7，120 个目标，独立生成的标准答案）补测，`swift-section refs` 0.25.0 找到 527 条代码引用里的 476 条（90.3%），IDA 一次查询 97.0%。
- **关键决策**：
  - CLI 加 `refs --type <mangling>`（也收 `$s…Mn` / `$s…Ma` / `$s…N` 符号）与 `--type-image`，照 RuntimeViewer 按类型查引用的那条路；只收准确的 mangling，不收点分名字——mangling 会对重复的词做替换。
  - 核心层：`adrp; add` 或 `adr` 算出的地址落在引用槽（GOT、classref、cache 共用 GOT 池）或会话观察的槽（ivar 偏移变量、superref、selref）上时，就在这条指令上记，寄存器带「已记过」的位，之后零位移的载入不重记。前者补上优化 Swift 代码交给元数据访问器的类 GOT 槽，后者补上两条路径各算一个 ivar 地址、在载入处汇合的情况。
  - 取函数地址记成对函数的引用（`--function` 与调用层级因此穿过 block 与闭包）；会话协议加 `leaveFunction()`。
  - ObjC 层：从 `__objc_selrefs` 载入、没用来发送的 selector 记成 `CodeReferenceTarget.selector`，归在 selector 的表键下；cache 里的镜像因构建器改写了 selref 载入而没有，记为后续项。
  - `__objc_superrefs` 的载入仍不算类引用（0097 的理由不变），是剩下的 13 条漏报。
  - 测量脚本收进 `Scripts/CrossReferenceRecall/`，从当次对话记录取回后按完整命名改写，复现核对通过。
- **落地模块**：MachOKitExtensions 的 `MachOCodeReferences`（`ReferenceScanner`、`RegisterFile`、`CodeReferenceRecognition`）；MachOObjCSection 的 `ObjCCodeReferences`；本仓库的 `CrossReferenceAnalysis`（`CodeReferenceTarget.selector`、`ReferenceCollector`、`CodeReferenceIndex`、符号化）、`SwiftSectionKit`（`CrossReferenceSubject.swiftType`）、`swift-section refs`；RuntimeViewer 的 `CrossReferenceQuery`（三处 switch，暂不显示 selector 引用）。
- **文档**：Modules/CrossReferenceAnalysis.md（引用种类、类引用、吞吐、测试锚点）、MachOKitExtensions 的 `MachOCodeReferences.md`、MachOObjCSection 的 `ObjCCodeReferences.md`、CLI 的 skill 与 README、愿景的复测段；术语表登记「selector 引用」。不另写使用指南或实现说明。
- **验证**：同一组样本 514/527（97.5%），多报 0；吞吐（release，与三个仓库的 `next` 交替）整表慢 1.9%，两条调用者查询慢 1.9% 与 2.4%；三个库的全量测试与 RuntimeViewer 交叉引用模块，失败的几条在 `next` 上同样失败；本仓库合并时带进了 0112，在合并结果上重跑全量测试（跳过 IntegrationTests）全部通过。
- **对应版本**：0.28.0（依赖 MachOKitExtensions 3.4.0、MachOObjCSection 0.10.102）。

## 2026-11-27 没有 Swift 的镜像不再把 category 打成遵循

- **时间段**：2026-11-27，`fix/objc-written-category-conformances`。在 JHs-Mac-Studio 上写，在 JHs-Mac-Studio-Ultra 上编译测试。
- **动机**：RuntimeViewer 打开 OS X 10.9.5 的 AppKit（磁盘上的文件，没有任何 Swift），Swift 一栏列出 `__C.NSAttributedString`、`__C.NSFileVersion`、`__C.NSString`、`__C.NSURL` 四个 conformance。来源是 0079：`ObjCProtocolAdoptionIndex` 收下镜像里每个带协议的 category，当成 extension 别的模块的类时生成的，没区分 ObjC 代码写的。`dump` 的 `protocolConformances` 段、`interface` 的 `extension X: P {}` 与 RuntimeViewer 读的是同一份。
- **关键决策**：
  - 看 `objc_image_info`：flags 第 8–15 位为 0（objc4 的 `containsSwift()` 为假）就一个 category 都不收。两个读取器各加 `containsSwift()`；没有 `__objc_imageinfo` 时照旧全收。
  - 先试过按 category 名过滤（Swift 默认取模块名，同一个类第二个起加序号），没有采用：链接器把同一个类的 category 合成一个，名字取第一个、协议取并集，AppKit 27.2 的 `NSString (AppKit)` 带着 ObjC 头文件声明的 `NSPasteboardWriting`、`NSPasteboardReading`，SwiftUICore 的 `NSObject (CoreAX)` 名字是 ObjC 的却含 Swift 成员；描述符里的模块名又是 ABI 名（SwiftUICore 的是 `SwiftUI`），category 用的是真实名。用户定了先只修没有 Swift 的镜像，有 Swift 的镜像维持原样。
  - 同类排查：另外两处遍历 category 的（`ObjCClassMethodIndex` 的方法表、`ObjCImportedContainerIndex` 的 ObjC 导入声明）本来就该看全部 category，不动。
- **落地模块**：SwiftObjCInterop（`ObjCImplementationClassReading.containsSwift()`、`ObjCImageInfo.containsSwift`、`ObjCProtocolAdoptionIndex`），SwiftSectionTestingSupport（`ObjCWrittenCategoriesFixture`）。
- **文档**：[SwiftDeclaredObjCProtocols.md](SwiftDeclaredObjCProtocols.md)（数据来源、已知局限、验证）、[Modules/SwiftObjCInterop.md](Modules/SwiftObjCInterop.md)、CLI skill 的输出说明。
- **验证**（JHs-Mac-Studio-Ultra，macOS 27.2.1，Xcode 27.2，本地依赖）：`ObjCWrittenCategoryConformanceTests` 修复前没有 Swift 的镜像两条红（文件与进程内）、混编镜像两条绿，修复后四条全绿。全量 `swift test --skip IntegrationTests` 没有进程崩溃，1258 处失败全部是构建槽位里没有 SymbolTestsCore / SymbolTestsHelper 夹具（已知环境缺口）；现编夹具的 ObjC 相关套件（`ObjCProtocolDefinitionIndexingTests`、`SwiftDeclaredObjCProtocol*`、`CustomObjCClassName*`、`ClassesWithoutClassObjects*`、`ObjCMemberDumpTests`）都通过。`interface` 修复前后对比（同机系统缓存，基线是只含测试提交的同一分支）：BaseBoard、ViewBridge、FuseBoard、RunningBoardServices、FrontBoardServices 的 9、7、4、3、2 个空 `extension __C.X: P {}` 全部消失，别无差异；AppKit 与 SwiftUICore 输出逐字节相同。
- **后续**：有 Swift 的镜像里分开 ObjC 代码写的 category 遵循，要逐个协议看实现其要求的方法是不是 Swift 的（符号或 thunk）。
- **对应版本**：0.28.0。

## 2026-11-29 代码库体检的十二条修复

- **时间段**：2026-11-29，`fix/codebase-audit-2026-11-29`。在 JHs-Mac-Studio-Ultra 上写、编译、测试。体检报告 [CodebaseAudit20261129](Reviews/CodebaseAudits/CodebaseAudit20261129.md)。
- **动机**：第二轮体检（改动集加轮转深审 `SwiftInspection`、`SwiftSpecialization`、`SwiftLayout`）确认十条严重 bug、四条待确认。用户批准全修，待确认的四条先写复现测试、能变红的才修。
- **关键决策**：
  - 第 1 条（同名 private 类型布局撞键）只在 `SwiftLayout` 内带上 private discriminator（`LayoutTypeNaming`），不改全局的 `NodeTypeNaming.nominalQualifiedName`：ObjC 运行时名总带判别符，剥过符号的描述符不一定带，全局换会让 ObjC 一侧的查找反而落空。恢复不出判别符时同一镜像里重名的键标为歧义（新失败原因 `.ambiguousTypeName`），不任取一个。
  - 第 2 条（`unowned` 印成 `weak`）：编译器对 `weak` 与 `unowned(unsafe)` 都写 `W`、存储都写 `?`，二进制里分不开，照实标注另一种读法；有访问器符号、知道类型时按是否 `Optional` 分。顺带更正提案 0112 的一条前提。
  - 第 6–10 条（畸形二进制）在底层统一设上限：ABI 层的 `ContextDescriptorParentChain.maximumLength`（256）给六处父链循环共用，`GenericContext` 读父级时只读父级自己的参数；布局的加法带溢出检查（新失败原因 `.sizeOverflow`）；类的父类链按描述符防环；关联类型 witness 递归限 64 层；enum 逐 case 投影限 65,536 个；`getEnumTagCounts` 照 C++ 的无符号回绕。
  - 第 12 条（新同步入口持锁 demangle）与第 14 条（锁内派发事件）造不出能变红的测试，按约定不修。
  - 测试支持新增 `CompiledFixtureCopies`（剥符号的拷贝、改写字节的拷贝），每份拷贝换一个新 `LC_UUID`：库的按镜像缓存按 UUID 认文件，拷贝与原库同 UUID 时并行测试会串用对方的索引（全量里实测撞上过）。
- **落地模块**：`MachOSwiftSection`（`ContextDescriptorParentChain`、`MachOSwiftSectionError.parentChainTooLong`、`GenericContext`、`getEnumTagCounts`）、`SwiftInspection`（`NodeTypeNaming` 的判别符选项、`GenericParameterDepthLayout`、`EnumLayoutCalculator.maximumProjectedCaseCount`）、`SwiftLayout`（`LayoutTypeNaming`、`ImageReference` 的歧义名、`ImageUniverse`、`BasicLayout` 的溢出检查、解析器的两处防环）、`SwiftObjCInterop`（`ObjCInstanceVariableSwiftType.ambiguity`、`ObjCTypeEncodingParser.maximumNestingDepth`）、`CrossReferenceAnalysis`（文件模式认导入的运行时入口、槽目标、protocol 引用与 C 字符串的映射检查）、`SwiftSectionKit`（`symbolicate --in-image`）、`SwiftPrinting` 与 `SwiftDump`（ivar 的歧义注释、`unowned(unsafe)`）、`SwiftDeclaration` 与 `SwiftIndexing`（父链上限）、测试支持。
- **文档**：[Modules/SwiftLayout.md](Modules/SwiftLayout.md)、Modules/CrossReferenceAnalysis.md、[Modules/SwiftObjCInterop.md](Modules/SwiftObjCInterop.md)、提案 [0112](../Evolutions/0112-objc-ivar-type-recovery.md) 的决策日志、体检报告的「修复」一节。CLI 的参数与输出格式没变，skill 不用改；没有新术语。
- **验证**（JHs-Mac-Studio-Ultra，macOS 27.2，Xcode 27.2，本地兄弟依赖）：每条修复都先在只加了新测试的 `next` 上跑红（崩溃的六条是子进程 SIGBUS / SIGSEGV / SIGTRAP，其余是断言失败），修复后转绿。全量测试的对比见体检报告。这台机器上已没有 Xcode 26.6，fixture 与全量都用 Xcode 27.2 编，`MachOSwiftSectionTests` 的 195 处偏移不符在 `next` 上同样出现；CI 的 Xcode 26.6 结果要等推送后看。
- **对应版本**：0.28.0。

## 161. 0.28.0 发版

- **时间段**：2026-12-01。在 JHs-Mac-Studio 上改、提交与发版，在 JHs-Mac-Studio-Ultra 上测试。
- **动机**：0.26.0 之后攒下第 143–160 节与 11-27、11-29 两批修复；其中 0113 用到 MachOKitExtensions 与 MachOObjCSection 还没发版的接口，`next` 只能带本地兄弟依赖编译，下游的远程构建与 CI 都编不过。
- **关键决策**：
  - **① 发版顺序**：MachOKitExtensions 3.4.0 → MachOObjCSection 0.10.102 → 本库 0.28.0。MachOObjCSection 的 0.10.101 在 11-26 已打好 tag；把它的 `main` 快进过去后 `ci.yml` 红了六条 selector 引用测试。原因是那个仓库提交了 `Package.resolved`，钉着 MachOKitExtensions 3.3.0，而 manifest 的下限只写 3.0.0：这批识别要 3.4.0 才生效，配 3.3.0 编得过、只是悄悄认不出。在 Ultra 上对照证实（同一份代码配 3.3.0 红六处，配 3.4.0 全过）。用户决定把它的下限抬到 3.4.0、重新生成锁文件，发 0.10.102，本库的下限跟着到 0.10.102。
  - **② 版本号跳过 0.27.0**：插件版本在 `next` 上已经两次升到 0.28.0，`version-check.yml` 要求 CLI 与插件同号，插件版本又不能回退（已安装的用户只在版本号变大时更新）。
  - **③ MachOObjCSection 的范围改为 `"0.10.102" ..< "0.11.0"`**：fork 合入上游 0.10.0 之后从 0.10.100 起编号，原来的 `"0.8.209" ..< "0.9.0"` 会把新版本排除在外；下限在 0.10.100 之上，上游自己的 0.10.0 tag 也落在范围外。
  - **④ 发版前的检查用 Xcode 27.2**：三台机器里只有公司那台还装着 Xcode 26.6，而 MachOKitExtensions 这类大工程不在那台编；用户决定在 Ultra 上用 27.2 跑完全量即可，26.6 的结果看 MachOObjCSection 与本库的 CI。
  - **⑤ 提案取号**：11-06 落地、一直没编号的两份提案在发版前补为 0114、0115。
  - **⑥ 绕开 Swift 6.3 的优化器崩溃**：发版 PR 的 release CI（Xcode 26.6）在 IntegrationTests 里崩溃——优化器的 CopyPropagation 处理 `DiffDumpTests.dump(_:to:)` 为 `Diff.SimulatorFiles` 生成的特化版本时 signal 6。这段是 0111 在 11-26 加的，之后没人用 26.6 做过 release 编译。用户选择给它标 `@_optimize(none)`、靠 CI 验证，不在本机用 26.6 复现：它只是维护者的手检输出，不优化没有损失。下一轮同样崩在形状相同的 `EvolutionDumpTests.dump(_:to:)`（`Evolution.Caches` 的特化），于是把它和同形状、还没轮到的 `InterfaceDumpTests.dump(_:of:to:)` 一起标上。同一轮 debug 任务红的是已知的构建顺序竞争（`no such module 'swift_section'`），重跑即过。
- **落地模块**：`Package.swift`（两个依赖的下限）、`Sources/Executables/swift-section/Version.swift`、`Changelogs/0.28.0.md`、`README.md` 的安装示例、本账本各节的「对应版本」。两个 `plugin.json` 已是 0.28.0，不用改。
- **验证**（JHs-Mac-Studio-Ultra，macOS 27.2，Xcode 27.2，只走远端依赖、新 scratch）：MachOKitExtensions 待发版的提交跑全量，只红 `ImagePointerSlotsTests` 一条（JavaScriptCore 的 35,667 个指针槽里有 4 个对不上），3.3.0 上同样红，是这台系统的环境问题。MachOObjCSection 0.10.102 的 `ci.yml`（Xcode 26.6）通过。本库在 0.10.101 上跑全量（跳过 IntegrationTests；0.10.102 只改了 manifest 与锁文件），只有 `MachOSwiftSectionTests` 一个测试包红，195 处偏移不符，即用 Xcode 27.2 编 fixture 的已知漂移；Xcode 26.6 的结果看发版 PR 的 CI。
- **对应版本**：0.28.0。

## 162. dump 沿 witness 找到实现，列出它引用的函数与类型

- **时间段**：2026-12-04，`feature/witness-implementation-references`。在 JHs-Mac-Studio 上写，在 JHs-Mac-Studio-Ultra 上编译、测试与测量。提案 0116-witness-implementation-references，属于愿景《不依赖 IDA 的逆向》。
- **动机**：Apple 的系统框架剥掉全部 Swift 本地符号，internal 协议（例如 iOS 27.2 UIKitCore 的 `Arrangement_Internal`）在 dump 里只剩每条要求的种类：要求名（`Tq`）、witness thunk（`TW`）和实现都没有名字，旧版模拟器的单文件同样不留。手工经 IDA 追到实现后发现，实现调用的有名函数足以说明要求的用途，于是让 dump 自己读出来。
- **关键决策**：
  - `dump --emit-witness-implementations`：每个函数类 witness 打出「入口 → 实现」，入口第一条指令是尾调用时跟过去一次；实现没有名字时列出它引用的函数（无名的打 `sub_…`）、Swift 类型、ObjC 类与 ivar、selector、字符串，去掉 retain / release 一类运行时辅助调用。
  - 读代码交给 `CrossReferenceAnalysis`，由 SwiftSectionKit 的 `CrossReferenceWitnessImplementations` 实现渲染层的新协议 `WitnessImplementationProviding`，打印前把整个镜像一次算好；`SwiftDump` 不新增依赖，进程内宿主可以换自己的实现。
  - 求 witness 入口的规则放在 `SwiftDeclarationRendering`（`ConformanceWitnessSites`），dumper 与 provider 共用：非 resilient 的读槽位（`SlotResolver`），resilient 的读记录，async 与被调方分配的 coroutine 再解一层函数指针记录；要求在别的镜像、flags 读不到时先当代码再当记录，解出负偏移的视为不是函数。
  - 相同代码折叠放在同一地址的符号只打个数：逐个列出时 SwiftUI 的遵循一节从 3.8 秒涨到 394 秒、输出 2 GB。
- **落地模块**：`SwiftDeclarationRendering`（`WitnessImplementations.swift`、`DeclarationRenderConfiguration.witnessImplementationProvider`）、`SwiftDump`（`ProtocolConformanceDumper`、`WitnessImplementationLines`）、`SwiftSectionKit`（`CrossReferenceWitnessImplementations`、`DumpRequest.emitsWitnessImplementations`，依赖加上 `MachOAddressResolution`）、`swift-section`（`--emit-witness-implementations`）、`SwiftSectionTestingSupport`（`WitnessImplementationProviderDouble`、`StrippedWitnessFixture`）。
- **文档**：[Modules/SwiftSectionKit.md](Modules/SwiftSectionKit.md)、Modules/CrossReferenceAnalysis.md、插件 skill 与 README 的 CLI 说明。
- **验证**（JHs-Mac-Studio-Ultra，macOS 27.2，Xcode 27.2，27.2 编的 fixture）：新增 `WitnessImplementationDumpTests`（12 条）、`WitnessImplementationRequestTests`（7 条），映射测试加上新开关。全量 `swift test --skip IntegrationTests` 与同一份 fixture 下的 `next` 基线失败清单逐行相同。UIKitCore 上四个 witness 的地址与被调函数和手工用 IDA 追的一致；成本（release，只 dump 遵循一节）：UIKitCore 0.63 → 1.21 秒，SwiftUI 3.81 → 5.85 秒、峰值 RSS 283 → 442 MB。
- **后续**：交叉引用分析不报「直接按地址取非泛型类的元数据」（`swift_allocObject` 之前的 `adrp`/`add`），见提案的后续项。
- **对应版本**：0.29.0。

## 2026-12-04 代码库体检的十二条修复

- **时间段**：2026-12-04，`fix/codebase-audit-2026-12-04`。在 JHs-Mac-Studio-Ultra 上写、编译、测试。体检报告 [CodebaseAudit20261204](Reviews/CodebaseAudits/CodebaseAudit20261204.md)。
- **动机**：第三轮体检（改动集加轮转深审 `MachOSwiftSection`、`SwiftDeclaration`、`SwiftIndexing`、`SwiftThunkAnalysis`）确认十二条严重 bug、两条待确认。用户批准修第 1–13 条，第 14 条（事件派发持锁调用 handler）与 `Node+TypeKind` 整树搜索登记为不修（A97、A98）。
- **关键决策**：
  - 第 5 条（代码折叠让 `@objc(selector)` 归错）写复现时改判为疑似误报：默认工具链（`-O`、`-Osize`）从不折叠 `To` thunk——它们的地址被 ObjC 方法表取用——IMP 上出现两个 `To` 符号的前提不成立。没修，用户确认后登记为误报 A99。
  - 第 9 条按 `CLAUDE.md` 的规则把读不懂的 kind 读成 `nil`：五个公开属性改为可选（`FieldDescriptor.kind`、`GenericPackShapeDescriptor.kind`、`GenericValueDescriptor.type`、`GenericRequirementDescriptor.content`、`ProtocolConformanceDescriptor.typeReference`），需要解析的入口改抛新错误。提案 0085 决策日志里「另开一次改动」的那两处 `preconditionFailure` 就此去掉。
  - 第 2 条修正了上轮第 1 条修复的一个前提：ObjC 运行时名确实带判别符，但建表时转成的限定名把它丢了；`instanceStart` 表改为精确名加「唯一的普通名」两级。
  - 第 3 条的「`==` 两个参数都是本类型」逐层比较声明、不看泛型实参：第一版只比结构，认不出 `Outer<A>.Inner`，被接口快照抓到。
  - 第 12 条的总步数预算（16 × 1024）跨跟进共享，单次运行的 1024 步上限不变。
  - 第 14 条只写明约束（handler 不得阻塞、不得回调库），不改派发机制。
- **落地模块**：`MachOSwiftSection`（五个 kind 属性、`MachOSwiftSectionError` 的四个新错误、`AssociatedTypeDescriptor.actualSize`、`MangledName`、`MultiPayloadEnumDescriptor`）、`SwiftInspection`（`SymbolicDemangler.buildGenericSignature` 接受未知要求）、`SwiftObjCInterop`（`SwiftDeclaredObjCProtocolIndex.moduleName(of:)`）、`SwiftLayout`（`SwiftClassInstanceStartIndex`）、`SwiftDeclaration`（合成成员去重、`MemberDefinitionBuilder.VariableIdentity`、`SwiftIndexEvents.Handler` 的文档注释）、`SwiftThunkAnalysis`（`AccessorThunkOwnerLayout.packShapeClassCount`、accessor 参数槽、`ThunkTypeEvaluator` 总预算、`MetadataNaming`、`ObjCMethodThunkReferences`）、`SwiftDeclarationRendering`（`ConformanceWitnessSites`、未知值参数类型）、`CrossReferenceAnalysis`（`location(ofAddress:readInImageAt:)`）、`SwiftSectionKit`（witness provider）。
- **文档**：[Modules/SwiftLayout.md](Modules/SwiftLayout.md)、[EventBasedDegradationReporting.md](EventBasedDegradationReporting.md)、[ReviewAdjudications](ReviewAdjudications.md) 的 A97、A98、体检报告的「修复」一节与账本。CLI 的参数与输出格式没变，skill 不用改；没有新术语。
- **验证**（JHs-Mac-Studio-Ultra，macOS 27.2，Xcode 27.2，按远端版本解析依赖）：新增 20 条测试，每条修复都先在只加了测试的代码上跑红（子进程 SIGTRAP、看门狗或计数上限的退出码、断言失败），修复后转绿。全量测试与修复前的 `next` 对照，两边都只有 `MachOSwiftSectionTests` 用 27.2 编 fixture 带来的 195 处偏移不符。CI 的 Xcode 26.6 结果要等推送后看。
- **对应版本**：0.29.0。公开 API 有类型变化（见第 9 条），发版说明要写进去。

## 163. fixture 测试改为遍历快照与现编，fixture 改名 SwiftFixture，基准换 Xcode 27.2

- **时间段**：2026-12-05 至 12-06，`feature/fixture-walk-snapshots`。在 JHs-Mac-Studio-Ultra 上写、编译、测试。提案 [0117-fixture-walk-snapshots](../Evolutions/0117-fixture-walk-snapshots.md)，Implemented。
- **动机**：ABI 模型的基线把描述符位置写成固定数字，换编译器就整片变红（Xcode 27.2 编的 fixture 上 195 处，全是位置）；生成器、基线、套件三件套约 3.2 万行，基线由库自己读出、只能发现「变了」；fixture 由 Xcode 工程编进每台机器各一份、不进 git 的 `DerivedData`。fixture 的旧名 SymbolTests 也早已说明不了它的用途。
- **关键决策**：
  - 一个遍历器（`ABIRecordWalker`）把 fixture 的全部 ABI 记录读成文本快照，文件与镜像两种读取方式要求逐字相同；位置写成符号加偏移，没有符号的段写成段内序号。覆盖检查改为扫描遍历器源码，运行时才有的 metadata 留在 17 个手写套件，结构关系集中到 `Semantics/`。
  - fixture 由测试在运行时用 `xcrun swiftc` 现编（`SwiftFixtureBuild`），按源码、参数、编译器与 SDK 的哈希缓存；编译参数与源文件顺序照 Xcode，产物逐符号相同。
  - 本机「Xcode 27.2 下约 56 处红」不是工具链所致：本地 swift-demangling `next` 按上游规则拒绝空的类型 mangling 与超过 `Int32.max` 的数字，而本库把无关联值枚举 case 的空类型名交给了 demangler。空名现在给出 demangler 以前返回的 `.suffix`，ABI 快照的 payload key 与用户存下的基线保持一致。
  - fixture 改名 `SwiftFixture` / `SwiftFixtureDependency`；快照基准、CI 与 release 换成 Xcode 27.2，包的最低要求升到 Swift 6.4；运行时 metadata 快照按 macOS 大版本与小版本比对。
- **落地模块**：测试支持（`SwiftSectionFixtureSupport` 的 `ABIRecordWalk/`、`Coverage/`、`SwiftFixtureBuild`）、`MachOSwiftSectionTests`、`SwiftDeclaration`（`FieldRecord.demangledTypeNode(in:)`）；删除 `baseline-generator`、`regen-baselines` 插件、`SwiftSectionTestingMacros`、约 150 个基线套件与 fixture 的 Xcode 工程。
- **文档**：[FixtureTestingAndContinuousIntegration.md](FixtureTestingAndContinuousIntegration.md) 重写相关各节，AGENTS.md、README、术语表（「ABI 记录遍历」「符号位置」「SwiftFixture」）、其余现行实现说明里的 fixture 名字；已裁决清单 A100–A103。
- **验证**（JHs-Mac-Studio-Ultra，macOS 27.2，Xcode 27.2）：见提案落地步骤里每一步的实测；dump 与 interface 快照在 Swift 6.4 上除改名外与 6.3 时逐字相同。CI 改到 `xcode-27` runner 后还没跑过；`main` 的 ruleset 已把两项必需检查改成 `(xcode-27, 27.2, debug)` 与 `release`。
- **对应版本**：0.29.0。下次发版要求 Swift 6.4 / Xcode 27；swift-demangling 的那批改动要按 0.8.0 发（0.28.0 接受 `..< 0.8.0`）。（后来的实际情况：它随 0.7.5 发出，见第 180 节。）

## 164. 函数清单与带注解的反汇编

- **时间段**：2026-12-06 至 12-07，`feature/function-catalog-and-annotated-disassembly`（本库、MachOKitExtensions、swift-capstone、RuntimeViewer 同名分支）。12-06 在 JHs-Mac-Studio-Ultra 上写，12-07 转到 JHs-Mac-Studio 继续；编译与测试都在 Ultra 上。提案 0118-function-catalog-and-annotated-disassembly，属于愿景《不依赖 IDA 的逆向》第 2 阶段。
- **动机**：第 1 阶段只给出引用列表，看不到指令流，agent 读一段代码仍要进 IDA 调 `disasm` / `decompile`。现成的工具各缺一块：`otool -tV` 读不了 cache 里的镜像，对剥了符号的文件也不分函数；`dyld_info -disassemble` 给 cache 桩起的名字是错的。愿景第 7 阶段的测量也要先有注解汇编。
- **关键决策**：
  - 函数清单：边界只取 `LC_FUNCTION_STARTS` 与符号表（实测 unwind info 不多出起点）；名字来自符号表、导出表、ObjC 方法表与 Swift 元数据；没有名字的函数报唯一调用者与取了它地址的函数，不声称它是 `.cold` 或 block。
  - 注解反汇编用 swift-capstone 解码（打开 Apple 专有指令，数据与解不出的字印成 `.long`），名字按注释式摆放：操作数照 Capstone 原样，跳转与调用的目标也留着地址，函数名、类、槽、selector、字符串、数据写进行尾注释。12-06 先定混合式（调用目标换成名字），12-07 用户看过 Swift 函数后改定。swift-capstone 因此不加符号化接口，愿景第 2 条照此改写。
  - 与语言无关的解码、地址操作数与落点放进 MachOKitExtensions 的新模块 `MachODisassembly`（`@_spi(Internals)`），MachOKitExtensions 因此依赖 swift-capstone；Swift 与 ObjC 的名字由本库 `CrossReferenceAnalysis` 补上。
  - swift-capstone 与 `otool -tV` 整镜像对拍：八个样本共 930 万个字、248 万个地址操作数，地址差异为 0；PAuth_LR 指令丢 label 操作数的问题记为后续项。
  - 最近符号不再跨节，正好命中符号起点的地址（`__mh_execute_header`）仍报那个符号；Swift 把大字符串常量存成「地址减 32」，减法算出的地址不起字符串名。
- **落地模块**：MachOKitExtensions（新模块 `MachODisassembly`，`MachOCodeReferences` 的最近符号与落点，3.6.0）、swift-capstone（`OtoolAgreementTests`，只加测试）、`CrossReferenceAnalysis`（`disassembly(of:)`、`FunctionDisassembly.annotatedText`、无名函数上下文、`DisplayNameSpeller`）、`SwiftSectionKit`（`FunctionsRequest`、`DisassembleRequest`）、`swift-section`（`functions`、`disassemble`）；RuntimeViewer 的两条引擎命令、CLI 子命令与 MCP 工具。
- **文档**：Modules/CrossReferenceAnalysis.md、[Modules/SwiftSectionKit.md](Modules/SwiftSectionKit.md)、agent 插件 skill 的 `references/disassembly.md`、README 的 CLI 章节、术语表（「注解反汇编」「注释式注解」「无名函数上下文」）、已裁决清单 A104、A105；MachOKitExtensions 的 `MachODisassembly.md`、swift-capstone 的 `OtoolAgreement.md`；愿景的第 2 条与第 2 阶段。
- **验证**：（JHs-Mac-Studio-Ultra，macOS 27.2，Xcode 27.2）每一步的实测见提案落地步骤。落地时合进 `next` 的结果按远端发布版依赖（MachOKitExtensions 3.6.0）、全新 scratch 跑 `swift test --skip IntegrationTests`：21 个测试包 2,675 条全过；MachOKitExtensions 发版前的全量只有已知的环境红 `ImagePointerSlotsTests`；swift-capstone 与 `otool -tV` 的对拍地址差异为 0。RuntimeViewer 的构建与测试见提案第 12 步。
- **后续**：注解汇编对比 Hex-Rays 伪代码的测量（提案第 13 步）没做；经 vtable 与 witness table 的间接调用只印偏移等其余各项见提案的后续项。
- **对应版本**：没有随本库发布：0.29.0 发版前移出了本仓库（第 178 节）。本库 `next` 要求 MachOKitExtensions `from: "3.6.0"`（已发布）。

## 165. ObjC 合并头文件把 struct ivar 的变化标在各字段上（MachOObjCSection 0.10.103）

- **时间段**：2026-12-06 至 12-07，MachOObjCSection 的 `feature/objc-evolution-ivar-field-annotations`；本库只抬依赖下限、同步文档。在 JHs-Mac-Studio-Ultra 上写、编译、测试。提案在 MachOObjCSection：[0019-objc-evolution-ivar-field-annotations](https://github.com/MxIris-Reverse-Engineering/MachOObjCSection/blob/next/Documentations/Evolutions/0019-objc-evolution-ivar-field-annotations.md)，Implemented。
- **动机**：`objc evolution --interface` 合并出的头文件里，类型是内联展开的 struct 或 union 的 ivar（典型是位域标志字）一变，整个 struct 就被压成一行写进注释，动辄几百上千个字符，看不出是哪个位域变了。
- **关键决策**：
  - 变化下放到每个有名字的字段：字段按名字跨版本对应，各有自己的位图，删掉的字段留在它最后出现的位置；字段有名字的嵌套 struct 递归处理。
  - ivar 那一行保留不带两边的 `modified in …`，守住「每条 lineage 恰好一条标注」。struct 的第一行或最后一行本身变了（多是 macOS 12 的类型编码去掉了 struct 标签名），才在 ivar 行写出这两行的新旧两边，字段照常逐个比较。
  - 字段全无名字、或某一版没有展开的 struct 仍整体标注。字段的标注不是 lineage，文本报告、JSON 与快照都不变。
  - 0.10.103 同时带出 MachOObjCSection 12-05 体检的修复：读损坏的二进制不再 trap 或卡死，dyld cache 文件查过镜像后能够释放，`unsigned char` ivar 与带多个协议的类型名照实渲染。其中 cache 查找表那条有一个局部常量与同名方法撞名，Swift 6.3（MachOObjCSection CI 用的 Xcode 26.6）编不过，发版前改名修好。
- **落地模块**：本库只改 `Package.swift`（MachOObjCSection 下限 0.10.103）；代码都在 MachOObjCSection 的 `ObjCInterface`。
- **文档**：[ObjCCommandLine.md](../ObjCCommandLine.md) 与中文版「带标注的头文件」一节、agent 插件 skill 的 `references/objc.md` 各补一条；没有新术语（MachOObjCSection 的术语表已注明字段标注不是 lineage）。
- **验证**（JHs-Mac-Studio-Ultra，macOS 27.2）：MachOObjCSection 发版前对导出的 `next` 按远端依赖跑它 CI 那组测试，Xcode 26.6 与 27.2 各 403 条全过；它 `main` 上的 CI 两次排不到运行器，第三次通过后才打 tag。本库在 `next`（含第 164 节）加上新下限的导出副本上，按远端发布版依赖（MachOObjCSection 0.10.103、MachOKitExtensions 3.6.0）、Xcode 27.2 跑 `swift test --skip IntegrationTests`：21 个测试包 2,675 条全过，原始退出码 0。
- **对应版本**：0.29.0。发版说明要写：`objc evolution --interface` 把 struct / union ivar 的变化标在各字段上，并且读损坏的二进制不再中止。

## 166. 模块文档补齐，改为「模块总结 + 类型文档」，加上手指南

- **时间段**：2026-12-08，`docs/module-reference` 分支，只改文档。
- **动机**：要让别的开发者能快速上手。原有的模块文档只覆盖 10 个模块，另有 12 个模块（加测试支持）标着「待写」；项目地图的核对基准停在 2026-10-31，落后 552 个提交；没有一篇讲「怎么开始」的文档。
- **关键决策**：
  - 模块文档只写总结（定位、从哪读起、子系统一览、重要类型、关键契约要点、测试锚点），重要类型单独成篇，放 `Modules/<模块>/<类型名>.md`。判据：模块的入口或门面类型、跨文件契约落在它身上的类型、新人最常改的类型；小模块可以没有类型文档。
  - 每篇新文档都有「从哪读起」：一条调用链加入口函数，告诉新人先看哪里。
  - 之前写的 9 篇原本一篇写全，同批拆成同样的结构：原文每条事实搬进总结或类型文档，搬的时候对照代码改正过时的说法。术语表里按节名引用它们的地方改指类型文档；提案是决策记录，里面的旧节名与旧路径保持原样。
  - 总索引不重排，只在顶部加阅读路线。
- **落地**：新增 14 篇模块总结（SwiftIndexing、SwiftPrinting、MachOSwiftSection、MachOSwiftSectionC、SwiftSectionMacros、SwiftInspection、SwiftSpecialization、SwiftAttributeInference、SwiftDeclarationRendering、SwiftDump、SwiftOutputTransformer、SwiftTypeNameResolution、SwiftDiffing、Utilities）与测试支持一篇（TestSupport，含 reader-benchmark），类型文档共 62 篇（含旧文档拆出的 33 篇）；新增 [GettingStarted.md](GettingStarted.md)；[ProjectMap.md](ProjectMap.md) 核对基准前移到 `124a0222`；[Modules/README.md](Modules/README.md) 改写作约定、覆盖表加「类型文档」一列；[Documentations/README.md](../README.md) 顶部加阅读路线并登记全部新文档。
- **写文档时发现的**：`MetadataRequest.isBlocking` 读写的是运行时的 `NonBlocking_bit` 却没有取反，`.completeAndBlocking` 实际发出非阻塞请求，`GenericSpecializer` 与 `RuntimeMetadataTypeBuilder` 都受影响；已在同批修好，`MetadataRequestTests` 改为对照运行时定义钉住原始值（[MetadataWrapper.md](Modules/MachOSwiftSection/MetadataWrapper.md)）。`CLAUDE.md` 的模块层级图把 `SwiftDump` 画在 `SwiftDeclaration` 之下、把模板模块写成 `OutputTransformer`，也已改正。若干死代码与过时注释没有处理，见各类型文档的「契约与陷阱」。
- **对应版本**：不涉及代码，不影响版本。

## 167. 读出被 machine outliner 拆开的 accessor thunk

- **时间段**：2026-12-08，本库 `feature/outlined-accessor-thunks` 与 MachOKitExtensions `feature/reexported-dependency-traversal`。在 JHs-Mac-Studio 上写，编译与测试都在 JHs-Mac-Studio-Ultra 上。提案 [outlined-accessor-thunks](../Evolutions/0119-outlined-accessor-thunks.md)，In Progress（编号落地时取）。
- **动机**：macOS 27.2 的 ControlCenter 是第一个 app 样本，它的 interface 有 5 行 `accessor function at N`，来自 4 个 kind-9 accessor thunk。它按体积优化编出，编译器的 machine outliner 把版本检查的四个参数、给 accessor 传的实参、甚至 opaque 描述符的地址都挪进了没有栈帧的 [outlined helper](../Glossary.md#outlined-helper)；其中一个 thunk 的两支是经 `swift_getOpaqueTypeMetadata2` 取的 SwiftUI opaque 类型，实参还用 128 位的 `q` 寄存器搬运。现编的 `-Osize` 小探针又暴露出第四个阻塞点：只链接 SwiftUI 的 macOS 二进制找不到 SwiftUICore 导出的符号，连不经 outliner 的 `-O` 构建也读不出。进度看板写的「kind-9 剩 0 处」只覆盖了 Apple 框架。
- **关键决策**：
  - 版本检查经 helper 认：thunk 里的 `bl H` 前面没有四个立即数时，解码 `H`；`H` 不写栈指针、以 `b X` 离开、那条 `b` 之前（跳过 arm64e 的返回地址校验）是四条写 `w0`–`w3` 的立即数，就认定是版本检查。不跟的是 `X`，`H` 照常跟进，它在立即数之前取的实参保留下来。只解码环境认不出名字的目标。
  - 跟进被调函数后按它动没动过栈指针分两种：没动过的整份采纳寄存器、SIMD 字与栈模型，动过的照旧按 AAPCS64 只取 `x0`。不全部采纳，因为开栈帧的函数用写回式 `stp` 保存寄存器，求值器会作废整个栈模型，采纳反而丢掉 AAPCS 保证不变的值。尾调用到既认不出也跟不进的目标、或跟进到开过栈帧的函数时，也改为先作废调用方保存的寄存器，否则被整份采纳的 helper 会把过时的 `x1`–`x17` 带回来。整份采纳只限被调方经 `ret` 或尾调用离开的那次求值：撞上 `brk`、建模不了的条件分支、跳出解码范围或步数用完的半途状态不是调用方会处在的状态，先换相反策略重跑，两次都没离开就按 AAPCS 处理（代码审查发现：只看栈指针时，这类半途状态会被采纳，印出真实但错误的类型）。
  - opaque 描述符的实参槽位去掉最后一层：描述符的泛型上下文含 opaque 结果类型自己那一层和挂在它上面的见证表，运行时的实参缓冲区不含。提案原写直接沿用 accessor 的槽位数法，实测会数错（非泛型 struct 的 `body` 读出一个类型加一张见证表，实际为空）。
  - opaque 类型节点的分层从命名声明推，不从描述符层次推：编译器给声明链上每个泛型上下文都写一个实参列表，没有参数的写空列表，描述符层次表达不了空层（协议扩展里的非泛型函数按描述符得 `[[Text]]`，编译器写 `[[Text], []]`）。推断不了的形状留占位。这也是对提案的偏离。
  - 依赖查找跟随 re-export 放进 MachOKitExtensions（`DependencyTraversal.directAndReexported`），本库只选遍历方式：依赖解析是 `MachODependencies` 那一份共享实现的职责。不用 `.transitive`，因为 SwiftUI 的传递闭包有几百个镜像，而 dyld 解析 bind 只搜 re-export 链。代价是多一轮 MachOKitExtensions 发版（3.7.0）。
  - 顺带补上漏掉的入口名 `___swift_instantiateConcreteTypeFromMangledNameAbstractV2`（探针 `background` 那一支经它实例化类型）。
- **落地模块**：MachOKitExtensions 的 `MachODependencies`（`DependencyTraversal.directAndReexported`）；本库 `SwiftThunkAnalysis`（`CapstoneThunkDecoder` 与 `ThunkInstruction` 的 SIMD 寄存器、`ThunkTypeEvaluator`、`AccessorThunkAnalyzer`、`ThunkTypeExpression` 的 `opaqueType` 与 `ThunkCallee.opaqueTypeMetadata`、`MachOThunkEnvironment`、`DependencyImageResolver`、`ThunkTypeNodeBuilder`），`SwiftInspection` 的 `SymbolicDemangler.opaqueTypeDescriptorReferenceIndex` 改为 package 可见。渲染层不改代码。
- **文档**：[AccessorThunkResolutionExplained.md](AccessorThunkResolutionExplained.md) 新增「按体积优化编出的 thunk」一节与「只链接 SwiftUI 的根：跟随 re-export」一小节，更新代码地图、验证、已知降级与术语对照；[OpaqueTypeResolutionProgress.md](OpaqueTypeResolutionProgress.md) 加三行样本与第 8 批；[Modules/SwiftThunkAnalysis.md](Modules/SwiftThunkAnalysis.md) 的能力表与解码契约；术语表登记 outlined helper；MachOKitExtensions 的 `DependencyResolution.md` 讲三种遍历。CLI 没有新 flag，agent 插件 skill 不用改。
- **验证**（JHs-Mac-Studio-Ultra，macOS 27.2，Xcode 27.2；候选经 `swift package edit` 指向 MachOKitExtensions 功能分支）：每一步先只提交测试、跑红再实现，见提案落地步骤。ControlCenter `interface -a arm64e`：占位 5 行 / 7 处 → 0，分支注释 1 → 6 组。渲染 A/B 84 对里 82 对逐字节相同，不同的 2 对是 iOS 26.5 模拟器 WidgetKit 的 dump 与 interface，各 7 行 `typealias Body` 从未展开的按名引用变成具体类型；cache 与 `MachOImage` 两条腿全部相同。全量 `swift test --skip IntegrationTests` 2,718 条全过，原始退出码 0。
- **对应版本**：MachOKitExtensions 3.7.0（本库下限 `from: "3.7.0"`）；0.29.0。发版说明要写：按体积优化编出的 app 里，availability-conditional 的 opaque `Body` 不再印成 `accessor function at N`，并带上 SE-0360 分支注释；只链接 SwiftUI 的独立二进制里，按名字引用的 SwiftUI opaque 类型会展开成具体类型。

## 168. 普查 517 个二进制：opaque 展开的代换越过声明边界、ObjC 读取耗尽文件描述符

- **时间段**：2026-12-09，本库 `fix/opaque-substitution-scope`，MachOObjCSection `fix/shared-file-mapping`（已发 0.10.104）。在 JHs-Mac-Studio 上写，编译、测试与普查都在 JHs-Mac-Studio-Ultra（macOS 27.2）上。
- **动机**：提案 [0119](../Evolutions/0119-outlined-accessor-thunks.md) 落地后，用 `next` 的 release CLI 对宿主上链接 SwiftUI 的 247 个独立 app 与扩展、dyld cache 里 270 个框架跑 `interface`，看还有没有同类问题。系统 app 的占位全部清零；另外查出两个与 thunk 无关的缺陷，以及第三方 app 里一批同类的 thunk 缺口（另写提案）。
- **关键决策**：
  - 泛型参数代换只作用在类型实参上，不进它所在类型提到的声明：`opaqueReturnTypeOf` 下的声明、函数 / 构造器 / subscript / 属性 / 闭包声明里除 context 以外的部分、extension context 的泛型签名。边界判断写成一处（`Node+GenericSubstitutionScope.swift`，SwiftInspection），五个做代换的地方共用：opaque 展开、特化打印的 `GenericArgumentBinding`、静态布局的 `GenericArgumentEnvironment`、property wrapper 实参代换、进程内字段布局。越界时 SwiftUI 的 `popover` / `popoverCore` 一类展开到下一层，把嵌套引用所指函数签名里的 `qd__` 换成了具体类型，重新 mangle 出一个不存在的描述符名，按名查不到而停在未展开，打印出的 `@_opaqueReturnTypeOf("$s…")` 也是错的。
  - MachOObjCSection 读 ObjC 元数据改走 MachOKit 打开文件时的那份映射（`fileBytes`），删掉自己的第二份映射与三处 `try!`：一个 macOS 27 的 dyld cache 有 80 多个文件，每个文件多占一个描述符，默认上限 256 下读 AVKit、PaperKit 等 10 个框架的 interface 必然以 SIGTRAP 退出。本库下限抬到 `"0.10.104" ..< "0.11.0"`。
- **验证**：普查里独立二进制的未展开引用以 Luma（46 → 0）、VMPal（43 → 0）为准核对；opaque 修复的渲染 A/B 84 对逐字节相同；ObjC 修复下 10 个框架在默认上限下全部退出码 0、与放宽上限时的输出逐字节相同，AppKit、Foundation、SwiftUI、WebKit 与两个独立 app 的 `objc dump` 改动前后逐字节相同。回归测试：`NestedOpaqueDeclarationInterfaceTests`、四个模块各一份的 `…DeclarationScopeTests` / `WrappedPropertySubstitutionScopeTests`，MachOObjCSection 的 `SharedFileMappingTests`。
- **留下的**：第三方 app 里约 1079 处 kind-9 占位（函数类型、元组、关联类型、旧版按名实例化、按名 bind 的 metadata 符号、栈保护、没认出的版本检查形状）另写提案；几处「树里是否还有泛型参数」的判断也会数进声明签名（`GenericInstantiation.containsGenericParameter` 等），未验证。
- **对应版本**：MachOObjCSection 0.10.104；0.29.0。

## 169. importer 合成的错误结构体在引用处丢了名字

- **时间段**：2026-12-09，本库 `fix/related-entity-type-names`。在 JHs-Mac-Studio 上写，编译与测试在 JHs-Mac-Studio-Ultra（macOS 27.2）上。
- **动机**：RuntimeViewer 里看 macOS 27.2 的 AppState，importer 为 `NS_ERROR_ENUM` 合成的 `ASDError` 的扩展头印成 `extension __C_Synthesized.: @retroactive Swift.Equatable {}`，错误码枚举的 `_ErrorCodeProtocol` 见证印成 `typealias _ErrorType = __C_Synthesized.`。这个结构体的 mangling 借枚举名包成 `relatedEntityDeclName`（`related decl 'e' for ASDErrorCode`），类型打印器（`TypeNodePrintable.printType`）只认名字位置上的普通标识符，把它交给 `printName`，后者没有这种节点的分支，什么也不写。typealias 那处从提案 [0023](../Evolutions/0023-type-import-info-identity.md) 让描述符推出的树带上这个节点起就是空的；扩展头从提案 [0106](../Evolutions/0106-c-imported-type-name-spelling.md) 让 C 导入类型的扩展头改走类型打印器起也空了（之前经 Demangling 打印器，印得出 `related decl …`）。
- **关键决策**：
  - 拼 Swift 名时写描述符的名字（`ASDError`），与声明行同名（用户定的）：C 导入类型的名字表收直接位于 `__C_Synthesized` 的相关实体，撤回 0106 的非目标「相关实体不改」与 [0109](../Evolutions/0109-consistent-c-imported-type-spelling.md) 的「相关实体不收」。相关实体的 ABI 名是枚举的，不是对结构体的改名；0023 以为要靠 importer 的命名规则（去掉 `Code` 后缀）才能得到 Swift 名，其实本镜像的描述符就带着它。
  - 拼 C 名、或本镜像没有它的描述符时，照 Demangling 打印器写 `__C_Synthesized.related decl 'e' for ASDErrorCode`，枚举名带实体种类，RuntimeViewer 照旧把整段当作这个类型的引用。`printNameInBase` 也补上这个节点，别的路径遇到它不再印成空。
- **落地模块**：SwiftPrinting（`CImportedTypeSwiftNameTable.knownSwiftName`、`TypeNodePrintable.printType`、`NodePrintable.printRelatedEntityDeclName`）。
- **文档**：提案 0023、0106、0109 的决策日志各加一行后续修正，0106 的非目标标注撤回；术语表「C-imported type name spelling」与 [Modules/SwiftPrinting/SwiftDeclarationPrinter.md](Modules/SwiftPrinting/SwiftDeclarationPrinter.md) 补上相关实体的拼法。
- **验证**（JHs-Mac-Studio-Ultra，macOS 27.2，Xcode 27.2）：新套件 `CImportedRelatedEntitySpellingTests`（fixture 是带 `NS_ERROR_ENUM` 的 Swift 库，用到合成结构体的 `Hashable` 与错误码枚举的 `_ErrorCodeProtocol`）先单独提交、跑红，输出与 AppState 的现象一致，字段类型与构造器参数也缺名字；修复后与 C 导入类型的另外四个套件一起全过，`swift test --skip IntegrationTests` 退出码 0。AppState 的 `interface` 修复前后整体对比，只有缺名字的 14 行变了（`extension ASDError: …`、`typealias _ErrorType = ASDServerError` 等）；拼 C 名时没有一处名字停在 `__C_Synthesized.`。
- **对应版本**：0.29.0。发版说明要写：`NS_ERROR_ENUM` 合成的错误结构体在扩展头与类型引用里不再缺名字，拼 Swift 名时与它的声明同名。

## 170. 读出第三方 app 里在运行时拼类型的 accessor thunk

- **时间段**：2026-12-09，本库 `feature/runtime-built-thunk-types`；依赖的两个 MachOKitExtensions 修复各走一条 bug 修复分支、各发一版。在 JHs-Mac-Studio 上写，编译、测试与普查都在 JHs-Mac-Studio-Ultra（macOS 27.2，Xcode 27.2）上。提案 [runtime-built-thunk-types](../Evolutions/0120-runtime-built-thunk-types.md)，Implemented。
- **动机**：第 168 节的普查之后，系统 app 的 kind-9 占位已经清零，但第三方 app 与扩展里还有成片的 `accessor function at N`（Paste、Context、RuntimeViewer 各一百多处），cache 框架里也还有。RuntimeViewer 的离线模式读的正是这类 `MachOFile`。这些 thunk 多半不是「版本二选一」，而是在运行时把类型拼出来：函数类型、元组、关联类型、ObjC 类、按名 bind 来的 metadata 数据符号，以及被剥了符号的 `__swift_instantiateConcreteTypeFromMangledName*` 本地副本；cache 里另有 opaque 描述符与常量 metadata 落在别的镜像、`fmov` 搬运。
- **关键决策**：
  - 普查做成脚本 `Scripts/AccessorThunkSurvey/survey.py`，作为每一步的验收工具：按二进制计数，`--compare` 逐行归类，出现「读出变占位」或「换了类型」就失败。第一次重跑就改了基线：上一轮普查的 CLI 在 110 多个 cache 镜像上耗尽文件描述符、输出被截断，cache 的占位其实是 231 处而不是 48；第三方按修好 lazy bind 之后算是 1051 处。
  - 两个读取器缺口当作 MachOKitExtensions 的 bug 修复、各发一版，不进提案：3.7.1 补读 `LC_DYLD_INFO` 的 lazy bind 流，3.7.2 补读没有链式 fixup 的文件的 rebase opcode（`resolveRebase(fileOffset:)` 答出与链式 fixup 同含义的偏移）。部署目标低于 macOS 12 的 app 用旧格式记录指针，没有它们，调用目标与本镜像常量 metadata 都读不出；元组建模之后，LinearMouse、Ducky、UTM 剩下的约 49 处正卡在 rebase opcode 上。
  - 剥了符号的 helper 副本按形状认，不去建模它内部的相对指针算术与 `swift_getTypeByMangledNameInContext*`：建模一遍也只是回到「`x1` 指向一条 mangled name」这个已有路径早就会读的事实。global actor 兼容垫片（经 `dispatch_once` 与 `dlsym` 找入口）同样按整条链的形状认。判据全部精确，任何一处不符就不认。
  - 每一类都守「认不出就留占位」：flags 字的任何一个未定义位、可微函数、inverted protocols、raw identifier 的标签、不属于同一协议的两个描述符，整个结果答 `nil`，不给「去掉那一位的类型」。full metadata 的 +8 只对 runtime 自己定义的几个符号（`$sytN`、`$sypN`、`$syXlN`、builtin）成立，编译器发的 `…N` 只认 +0，否则会读成真实但错误的类型。
  - 公开 API 只做加法：`ThunkTypeExpression`、`ThunkCallee`、`ThunkOperation`、`ThunkTypeEvaluator.Value` 加 case，`ThunkEvaluationEnvironment` 加带默认实现的要求，新增 `ThunkBoundDataSymbol`；`.boundSymbol` 保留给 opaque 描述符。下游没有人 switch 这些枚举。
  - 跟进规则：同一个函数只有带着完全相同的 `x0`–`x7` 再进入才算递归，深度上限 3 → 4；序言里往栈上的前序写回按位移挪栈指针、保留栈内容（提案没写，开了栈帧的 Extended 回部署 helper 要读调用方栈上的参数数组）。
  - cache 里别的镜像按它的导出名命名，不建那个镜像的符号索引；数据地址的持有镜像不能只问 `CacheImageLocator`（它只看 `__TEXT`），改为核对 segment、再到依赖镜像里按 segment 找。
  - 没认出版本检查的 thunk，两遍求值读出不同类型时整个答空（`selectionNotRecognized`），不再取先跑的那一遍：那是给一个没人判定过的条件印出真实的类型。唯一认得出的二选一是 noncopyable 字段的门，直接答 `$sytN + 8` 的那支是编译器给旧 runtime 的替身，取另一支。
- **实现中加的修复步骤**：
  - 剥了符号的副本先 `mov x8, x0` 再读缓存字（Context），第一版判据不收：识别时把 `x0` 的拷贝也当缓存参数，读之前被改写就不认（提案步骤 7a）。
  - 解码器的函数边界：往回跳的 `b` 结束函数——剥了符号的 V1 副本把慢路径放在 `ret` 之后、`b` 回共用收尾，旧规则读进了下一个函数（Ducky；C1 检查点的修复）。
  - 有版本检查的 thunk 只读出一支时，旧输出把那一支印成不带条件的 `typealias`（Eudic 把 macOS 13 以前的类型当成了答案）。改为整个留占位，这条规则在 `AccessorThunkReader` 起名之后统一执行（提案步骤 7b）。
  - 上一条让 14 个系统 widget 扩展暂时变回占位，回退支是 `ldr q0, [sp]; fmov x0, d0`；`fmov` 的建模从原定的 cache 那一步提前（提案步骤 7c）。
  - 静态链接又被剥了符号的库（swift-sharing）里，关联类型描述符没有符号：从本镜像协议描述符的要求表与关联类型名表认出它，拼成编译器本来会给的符号名再交给求值器（提案步骤 8a，新类型 `ProtocolRequirementDescriptorIndex`）。
  - cache 对比里 NotesUI 一行 `@objc static func shared()` 丢了 `@objc`：二分到函数边界那条修复，基线的 `@objc` 是旧边界读过函数结尾、碰巧撞上一个页基址得来的假证据，判为不是回归、不修，守护测试钉住、裁决记入 [ReviewAdjudications A112](ReviewAdjudications.md)（提案步骤 12a）。
  - 版本检查的形状识别不看被调函数与平台值，UTM 一次函数类型调用的四个立即数被认成「platform 1946157056」的检查：现在要求平台是 Mach-O 认得的、被调函数不是已认出的运行时入口。
  - 整体自审第 1 轮修了 8 条，每条都先有变红的测试：
    - 没认出版本检查、两遍读出不同类型时整个 thunk 答空；求值器跟进叫不出名的函数时同理，被调函数在两个类型之间选就按未知处理；noncopyable 标志槽为 0 的门认出旧 runtime 的替身、取另一支，为此 `dataSymbol(at:)` 改成按 segment 找别的 cache 镜像。
    - thunk 第一条是 `b X`、`X` 无名时一律改读 `X`：`X` 在解码窗口内时，解码器会把中间的相邻函数连同它的版本检查读进来；ObjC IMP 的引用读取同样只引用 `X`。
    - 一条 `fmov` 测试原来测不到低位字未知的情形，改成真能变红。
    - `survey.py --compare` 遇到渲染失败（基线退出码 0、这次非 0）、只在一边、缺输出文件的二进制也算失败：被截断的输出看上去只是占位变少了。
    - 泛型值类型的 metadata record（编译器预特化的 `Box<Int>`）答 `nil`：经描述符只读得出 `Box`。
    - 读探针镜像的套件都声明 `ExclusiveImageAccess`，加源码扫描 `ProbeImageExclusivityScanTests`。
    - `@objc(Name)` 改过名的 Swift 类经 `ObjCRuntimeNames.classNode(forRuntimeName:in:)` 回退到 Swift 名，不再印成不存在的 `__C.Name`。
    - 依赖镜像只认与根出自同一份 cache 的：根在归档 cache、依赖被找到宿主 cache 时，两份 cache 的地址范围重叠。
  - 另有两条不修、一条误报：`movk` 一律按 64 位合并（读 flags 的一方只取低 32 位），实现时就这样定的，不修（提案正文随后改）；全局 actor 垫片预筛的嵌套识别实测最多两层、不到渲染时间的 1%，不修（[ReviewAdjudications](ReviewAdjudications.md) A114）；`offset(forAddress:)` 遇到最高位置位的地址会 trap 是误报，本包依赖的 MachOKitExtensions 版本早已答 `nil`（A113）。
  - 上面「没认出版本检查就答空」一加，14 个 thunk 变回占位（Ghostty、Photos、cache 里 7 个镜像）：都是真实的版本检查，之前印出的是不带条件的满足支。加提案步骤 11a，调用已认出名字的检查函数时按求值器当时的寄存器值读四个参数（outlined helper 写 `w0`、`w1` 后 `ret`、thunk 再写 `w2`、`w3` 的写法，与 Ghostty 在共用函数体里检查的写法），读回其中 11 个；剩下 3 个（Photos 两个、AgenticFeedbackUI 一个）的检查函数没有名字，不猜，留占位。
- **落地模块**：`SwiftThunkAnalysis`（`CapstoneThunkDecoder` 与 `ThunkInstruction` 的 `movk` / `fmov`、`ThunkTypeExpression`、`ThunkTypeEvaluator`、新的 `ThunkFunctionTypeDecoding` 与 `RuntimeHelperShapes`、`AccessorThunkAnalyzer`、`AccessorThunkReader`、`MachOThunkEnvironment`、`DependencyImageResolver`、新的 `ProtocolRequirementDescriptorIndex`、`ThunkTypeNodeBuilder` 与 `MetadataNaming`）；`SwiftObjCInterop` 加 `ObjCRuntimeNames.classRuntimeNamesByClassObjectOffset(in:)`（package）。渲染层不改代码。顺带修了两个测试的剥符号副本：`cp` 加 `strip -x` 做出的副本与原件同一个 install name 与 `LC_UUID`，每镜像缓存把两份当成一个镜像，剥了符号那份借到了完整版的符号名（[FixtureTestingAndContinuousIntegration.md](FixtureTestingAndContinuousIntegration.md)）。
- **文档**：[AccessorThunkResolutionExplained.md](AccessorThunkResolutionExplained.md) 新增「在运行时拼类型的 thunk」一节（每种形状认什么、读成什么、认不出时怎样，带真实样本），改写第二至四步、frameless callee、代码地图、验证、已知降级与术语对照；[OpaqueTypeResolutionProgress.md](OpaqueTypeResolutionProgress.md) 加第 9 批、三行普查与探针样本、待办；自审第 1 轮与第 11a 步之后，导读补了「没认出的选择：两遍读出不同类型」与「在调用处按寄存器值认」，已知降级、看板与模块文档同步；[Modules/SwiftThunkAnalysis.md](Modules/SwiftThunkAnalysis.md) 与 `AccessorThunkAnalyzer`、`AccessorThunkReader`、`CapstoneThunkDecoder` 三篇类型文档；`ObjCClassHierarchy` 类型文档提一句新函数；术语表登记 runtime helper copy。CLI 没有新 flag、输出格式不变，agent 插件 skill 不用改。
- **验证**（JHs-Mac-Studio-Ultra）：每一步先只提交测试、跑红再实现，见提案落地步骤。普查对基线：第三方 app 与扩展 1051 → 2（剩 Telegram 内嵌的 `SharedCore.framework`，默认搜索路径推不出；TestFlight 1142412 是三支嵌套的版本检查，自审第 2 轮起按首要原则不认——旧读法丢了中间那支，碰巧对），cache 框架 231 → 1（AgenticFeedbackUI，检查函数被剥了名），系统 app 0 → 2（Photos 两处，同一原因；原来的 0 处是把满足支印成了不带条件的 `typealias`）；每次对比的 `retyped` 行都逐条对着机器码判读过，新读法全对（旧读法是只剩一支的无条件类型，或自相矛盾的「always:」注释），没有 `regressed`。现编探针带符号与剥了符号两份的全部字段读出，非泛型字段与 runtime 的答案一致。总检查点 C3（自审之前）：渲染 A/B 84 对逐字节一致（归档 cache、模拟器运行时、`MachOImage` 三条读取路径），全量 `swift test --skip IntegrationTests` 2874 个测试全部通过。C3 之后的自审修复与第 11a 步只跑了 `SwiftThunkAnalysisTests` 等相关套件与三个语料，渲染 A/B 与全量测试在最终验证时重跑。
- **留下的**：app 内嵌框架不在默认搜索路径里；检查函数被剥了名的版本检查认不出（Photos、AgenticFeedbackUI，可以按函数体的形状认）；ObjC 成员的 IMP 内联了实现、两边只共有一个无名地址时联结不上（NotesUI，需要新的证据种类，另立提案）；MachOKitExtensions 的 `SharedCacheRegistry` 不认领晚注册的缓存组，第一个镜像的每镜像缓存留到进程结束；一个 `Body` 里多处带条件的引用时，分支注释多出一行「always:」；Keyboard Cowboy 两个同名私有 `@objc protocol SBApp` 共用一张成员表，输出随哈希种子变；自审第 3 轮登记不修的四处分析层读法，都只会多留占位（[ReviewAdjudications](ReviewAdjudications.md) A116）。
- **对应版本**：MachOKitExtensions 3.7.1（lazy bind）、3.7.2（rebase opcode，本库下限在功能分支上抬到 3.7.2）；0.29.0。发版说明要写：第三方 app 里存闭包、元组、关联类型、ObjC 类的字段与 witness，不再印成 `accessor function at N`。

## 171. 索引瘦身：Swift 符号索引紧凑存放，ObjC 一侧跟上按需解析

- **时间段**：2026-12-09，本库 `feature/index-memory-slimming`，同名分支横跨 swift-demangling、MachOKitExtensions、MachOObjCSection 与 RuntimeViewer。在 JHs-Mac-Studio 上写，编译与测试都在 JHs-Mac-Studio-Ultra 上。提案在 RuntimeViewer：`0127-index-memory-slimming`「索引瘦身：ObjC 成员打印时才解析，Swift 符号索引紧凑存放」，In Progress（编号落地时取）。
- **动机**：RuntimeViewer 的语料优先（它的提案 0124）之后，仍保留索引的镜像每个都还很大；主程序往下 5 层依赖全部保留索引时，引擎进程常驻约 364 MB。
- **关键决策**：
  - 符号索引三处只改存放、不改结果：按偏移的行索引冻结时平铺成 MachOKitExtensions 的 `SymbolRowOffsetTable`；每行的根节点下标存成 `RootNodeIndexTable`（`UInt32`，`UInt32.max` 表示没有树，靠 swift-demangling 的 `@_spi(Storage)` `NodeIndex(rawValue:)`）；`symbolRowsByKind` 冻结时按元素数重建。单行符号表的一次分配做在 MachOKitExtensions，本库的拆表调用点不用改。
  - `ExtensionDefinition` 与 `TypeDefinition` 把少用的成员数组装进按需分配的盒子，第一次写入非空值时才分配；属性保留 `public package(set)`，源码兼容。判据是「写入过成员」而不是「`index(in:)` 过」：indexer 在 `prepare()` 阶段就会往扩展里写成员。
  - MachOObjCSection 的索引器改为只留记录、成员打印时按需解析之后，删掉没有宿主注册过的 `ObjCInterfaceIndexerClassHierarchyProvider` 与 `SwiftDeclarationIndexer.registerObjCClassHierarchyProvider(_:)`；`ObjCClassHierarchy.init(classInfoChain:categoryInfos:isAncestorChainComplete:)` 是有测试的公开接口，留下并移进 `ObjCClassHierarchy+ClassInfoChain.swift`，SwiftIndexing 不再依赖 `ObjCMetadataSource`。`swift-section objc dump` 整次命令共用一个 `ObjCResolutionSession`，输出不变。
- **落地模块**：`SwiftSymbols`（`SwiftSymbolIndexStore`、`RootNodeIndexTable`）、`SwiftDeclaration`（两个定义的成员盒子）、`SwiftIndexing`、`SwiftSectionKit`（`ObjCDumpRequest`、`ObjCInterfaceSession`）。
- **文档**：[`SwiftSymbolIndexStore`「紧凑存放」](Modules/SwiftSymbols/SwiftSymbolIndexStore.md#紧凑存放)、[`TypeDefinition`](Modules/SwiftDeclaration/TypeDefinition.md) 与 [`ExtensionDefinition`](Modules/SwiftDeclaration/ExtensionDefinition.md) 的成员盒子一节；[SymbolIndexStoreMemoryOptimization.md](SymbolIndexStoreMemoryOptimization.md) 补记；provider 删除后 [ObjCMemberRecovery.md](ObjCMemberRecovery.md)、[ClassesWithoutClassObjects.md](ClassesWithoutClassObjects.md)、[Modules/SwiftIndexing.md](Modules/SwiftIndexing.md)、[ObjCClassHierarchy.md](Modules/SwiftObjCInterop/ObjCClassHierarchy.md) 跟着改；术语表的 bucket 一条。CLI 的输出与 flag 不变，agent 插件 skill 不用改。
- **验证**：RuntimeViewer 的验收（Ultra，Release）：5 层依赖、457 个镜像全部保留索引时，引擎进程结束读数从约 364 MB 降到约 227 MB（含 MachOObjCSection 一侧）。本库全量 `swift test --skip IntegrationTests` 在本地依赖模式下 21 个测试包全过；新测试 `SymbolIndexCompactStorageTests`、`DefinitionMemberStorageTests`、`ObjCDumpResolutionSessionTests`，`DeclarationModelInstanceSizeTests` 的上限收紧到 336 / 176 字节。
- **对应版本**：0.29.0。2026-12-11 依赖下限抬到 swift-demangling 0.7.5、MachOKitExtensions 3.8.0、MachOObjCSection 0.10.105（各自带上这次的改动）；2026-12-12 收尾时补上本节节号。发版说明要写：`registerObjCClassHierarchyProvider(_:)` 与 `ObjCInterfaceIndexerClassHierarchyProvider` 已删除（源码破坏性）；符号索引与声明模型更省内存，输出不变。

## 172. 注解汇编对比 Hex-Rays 伪代码的测量

- **时间段**：2026-12-13，直接在 `next` 上，JHs-Mac-Studio-Ultra。提案 0118 落地时留下的第 13 步。
- **动机**：愿景《不依赖 IDA 的逆向》规定改 `reverse-engineering` skill 的默认流程之前先量一次：注解汇编与 Hex-Rays 伪代码各多长、各把函数里的名字说对多少。
- **关键决策**：
  - 标准答案只数四类事实（调用、selector、字符串、ObjC 类引用），由两方独立分析共同决定：本库的 `disassemble --json` 与 IDA 反汇编器的引用（不是被测的反编译器）；ControlCenter 另用 `otool -tV` 的调用注释作第三方。同一地址上的不同符号都算对；IDA 把消息发送解析到的方法实现只作佐证，不单独算事实。分歧由人裁决，记在 `adjudications.tsv`；结构性错误由脚本列候选、人确认，记在 `structural-verdicts.tsv`。
  - Hex-Rays 一侧的文本用 MCP 插件自己的函数在 APFS 克隆的库上生成，与 agent 经 MCP 调 `decompile` 拿到的一字不差；原库不写，脚本会核对它在测量期间没被改动。
  - 27.2 没有 SwiftUI 与 CoreFoundation 的 IDA 库，用户同意用 SwiftUICore 与 Foundation 的 C 函数代替。
  - 用户看过结果后决定暂不切换 skill 的默认流程（第 7 阶段搁置）。
- **落地位置**：`Scripts/AnnotatedDisassemblyMeasurement/`（取样、两侧采集、标准答案、计分，`samples.json` 与两份裁决表随脚本提交）。
- **文档**：结果写进 愿景「我们选的方向」第 1 条，并划掉「待确认」那一项；0118 的后续项与决策日志、[文档索引](../README.md) 的 0118 一行跟着更新；脚本的 `README.md` 记方法与结果。没有新术语。
- **验证**：40 个函数，标准答案 945 条事实（两方一致 898 条、单一来源 45 条、人工裁决 2 条）。名字类事实注解汇编 945/945；Hex-Rays 对 870、错 1（IDA 给 cache 共用的 selector 存根起错名）、缺 74（45 条在 IDA 切出函数的异常落地块里）。Hex-Rays 的结构性错误 6 个：丢 2 处 `@catch`，3 个浮点返回值被压成一个或整个丢失，1 个反编译失败。篇幅：注解汇编约 7.8 万 token，Hex-Rays 按 MCP 默认约 5.3 万、整个 MCP 响应约 6.5 万。
- **对应版本**：只有脚本与文档，不进发版说明。

## 173. 注解反汇编的紧凑写法

- **时间段**：2026-12-13，本库与 RuntimeViewer 的 `feature/compact-annotated-disassembly`，JHs-Mac-Studio-Ultra。提案 0121-compact-annotated-disassembly，愿景《不依赖 IDA 的逆向》下的一步。
- **动机**：第 172 节的测量里注解反汇编名字全对，但篇幅是 Hex-Rays 伪代码（MCP 默认输出）的 1.46 倍；用户暂不切换默认流程，先把篇幅压下来再重测。
- **关键决策**：
  - 加一种文本样式而不是改默认：`FunctionDisassembly.AnnotatedTextStyle`（`aligned` 默认、`compact`），`annotatedText(swiftSymbols:style:context:)`。紧凑样式每行以函数内偏移开头（`+0x1c`，带 `0x` 免得被读成十进制）、不补齐列，函数内的跳转写成偏移，函数外的照旧是完整地址；发送注释里 `-[X sel]` 前重复的 `_objc_msgSend$sel` 去掉。这是 0118「Capstone 原文一字不改」在紧凑样式下唯一的例外。
  - 用户在「每行偏移」与「只在跳转目标处标签」之间选了前者：任一条指令都能按位置引用，起点加偏移就是 `refs` 报的绝对地址。
  - `swift-section disassemble --compact` 与 `--json` 同用是用法错误（JSON 每条指令的 `text` 始终是对齐样式）；RuntimeViewer 的 `--compact` 可与它的 `--json` 同用（那里只有一个 `text` 字段）。
  - RuntimeViewer 同批接上：`RuntimeEngine.disassembly(of:inImageAt:style:)`、引擎命令缺省为对齐、命令行协议升到 5、MCP `Disassemble(compact:)`。
- **落地模块**：`CrossReferenceAnalysis`（渲染器）、`SwiftSectionKit`（`DisassembleRequest.textStyle`）、`swift-section`；测量脚本 `Scripts/AnnotatedDisassemblyMeasurement/` 加紧凑一栏。
- **文档**：agent skill 的 `references/disassembly.md` 紧凑一节，`FunctionDisassembly.md`「紧凑样式」，SwiftSectionKit 指南，术语表「compact annotated text（紧凑注解文本）」，愿景第 1 条的实测；RuntimeViewer 的指南、Wiki、模块地图、`runtime-viewer-cli` skill 与插件 1.6.0。
- **验证**：紧凑文本 220,663 字符，是 Hex-Rays 带行地址的 1.04 倍、MCP 完整响应的 0.85 倍，945 条事实按行首偏移全部找到；对齐输出不变。本库全量 `swift test --skip IntegrationTests` 通过；RuntimeViewer 的命令行与 MCP 测试通过，独立 host 下两边入口逐字相同。三轮独立自审：修了 3 条（2 条带回归测试），1 条（RuntimeViewer 规则要求命令行改动与 skill、插件版本同一提交）留到它的合并方式。
- **对应版本**：没有随本库发布：0.29.0 发版前移出了本仓库（第 178 节）。发版说明要写：`swift-section disassemble --compact`。RuntimeViewer 一侧已合进它本地的 `next`、待推送，锁文件随之更新。

## 174. 拆分 CrossReferenceAnalysis：Swift 识别层与注解反汇编各成一个 target

- **时间段**：2026-12-13 至 2026-12-14，本库与 RuntimeViewer 的 `feature/split-cross-reference-analysis`，JHs-Mac-Studio-Ultra。提案 0122-split-cross-reference-analysis，愿景《不依赖 IDA 的逆向》「我们选的方向」第 6 条的分层。
- **动机**：紧凑写法（第 173 节）之后，交叉引用的门面、Swift 的引用识别与单函数反汇编的呈现全在 `CrossReferenceAnalysis` 一个 target 里，只查交叉引用的使用方也得链接 Capstone。
- **关键决策**：
  - 拆成三块：`SwiftCodeReferences`（Swift 识别层，包内 target、没有 product，与 MachOObjCSection 的 `ObjCCodeReferences` 平级、不 import 它）、`CrossReferenceAnalysis`（门面）、`AnnotatedDisassembly`（`disassembly(of:)`、`FunctionDisassembly` 与注解文本，新 product，Capstone 依赖跟着移过去）。用户在两块、三块、四块之间选了三块。
  - 使用方多写一行 `import AnnotatedDisassembly`，不把门面做成转出一切的伞模块：伞模块会让只查引用的使用方继续链接 Capstone。
  - 识别层录下的公开枚举 `SwiftTypeName` 随识别层搬走，门面 `@_exported import` 转出，`import CrossReferenceAnalysis` 照样拼得出。门面以 `@_spi(Internals) import SwiftCodeReferences` 引入识别层：扩展 SPI 类型 `CodeImage` 的成员本身也是 SPI。
  - 函数清单与名字拼写（`DisplayNameSpeller`、`SwiftSymbolSpelling`）留在门面的 `Naming/`，反汇编经 `package` 成员用它们；测试跟着被测代码拆出 `AnnotatedDisassemblyTests`，两个测试目标共用的分析器进新的 `CrossReferenceTestingSupport`。
- **落地模块**：`SwiftCodeReferences`（新）、`CrossReferenceAnalysis`、`AnnotatedDisassembly`（新）、`CrossReferenceTestingSupport`（新）、`SwiftSectionKit`、`swift-section`、`Tuist/CommandLine/Project.swift`；RuntimeViewer 的 `RuntimeViewerCore/Package.swift`、三处 import 与 `Tuist.swift`。
- **文档**：模块总结 SwiftCodeReferences、AnnotatedDisassembly（新），FunctionDisassembly 搬进新模块的目录；`AGENTS.md` 的模块关系、CrossReferenceAnalysis、[模块索引](Modules/README.md)、[TestSupport](Modules/TestSupport.md)、[ProjectMap](ProjectMap.md)、`README.md` 的 product 表、SwiftSectionKit 指南跟上；已裁决清单 A117、A118。没有新术语。
- **验证**：拆分前用 release CLI 记下 `refs` / `functions` / `symbolicate` 与 40 个函数的反汇编（对齐、紧凑、JSON），每步之后与最终代码重跑，156 个文件逐字节相同；单编门面不再编 Capstone。全量 `swift test --skip IntegrationTests` 22 个测试包 2,941 条通过，与 Utilities 改名合在一起再跑 2,944 条通过。RuntimeViewer 在沙盒里对着本库功能分支编过，`runtime-viewer-cli` 与 `swift-section` 的反汇编逐字相同。三轮独立自审共 22 条，全是文档、依赖声明与注释对不上：修 18 条，2 条登记已裁决清单，2 条记为提案后续项；第 3 轮的修复没有复审。
- **对应版本**：没有随本库发布：0.29.0 发版前移出了本仓库（第 178 节）。发版说明的 Breaking 一节要写：`CrossReferenceAnalyzer.disassembly(of:)` 与 `FunctionDisassembly` 移到新 product `AnnotatedDisassembly`，用到的文件要 `import AnnotatedDisassembly`；`SwiftTypeName` 改由 `SwiftCodeReferences` 定义、门面转出，写成 `CrossReferenceAnalysis.SwiftTypeName` 的要改；`CrossReferenceAnalysis` 不再依赖 Capstone。RuntimeViewer 随本库 `next` 改钉，同批推送。

## 175. 工具模块改名 SwiftSectionUtilities，只给本包用

- **时间段**：2026-12-13 至 2026-12-14，`feature/package-scoped-utilities`，JHs-Mac-Studio-Ultra；12-14 与第 174 节的拆分一起推上 `next`。改动小，用户决定直接做、不写提案。
- **动机**：`Utilities` 还有 5 个 `public` 接口（`offsetEnumerated()`、`or(_:_:)`、两个 `concurrentMap`、`@Layout` 宏），经 `MachOSwiftSection` 的 `@_exported import Utilities` 进了每个 `import MachOSwiftSection` 的下游模块。这个 target 名字也太通用：SwiftPM 要求整张依赖图里的 target 名字互不相同，`Utilities` 很容易和别的包撞上。
- **关键决策**：
  - 改名 `SwiftSectionUtilities`，照 `SwiftSectionMacros`、`SwiftSectionKit` 的前缀；目录随之改成 `Sources/Support/SwiftSectionUtilities/`。日志 subsystem `com.machoswiftsection.utilities` 不改，RuntimeViewer 按它过滤日志流。
  - 剩下的 `public` 全部改成 `package`，删掉 `MachOSwiftSection` 的再导出，用到它的文件各自 import。SwiftPM 拦不住下游写 `import SwiftSectionUtilities`（模块就在构建目录里），能做到的是导入了也什么都用不了。
  - `@Layout` 改成 `package` 后仍贴在 ABI 层的 `public` 布局协议上，编译通过，这些文件保持普通的 `import`。试过只把其中一个文件改成 `package import`，编译器报 `ambiguous implicit access level`（同一模块的其余文件是普通 `import`），所以没有改用按文件的访问级别 import。
  - 新增 `PackageScopedUtilitiesScanTests` 守住两条：模块里没有 `public` / `open` 声明，`Sources/` 里没有模块再导出它。
- **落地模块**：`SwiftSectionUtilities`（原 `Utilities`）、`MachOSwiftSection` 的 `Exported.swift`，以及用到它的各模块的 import。
- **文档**：[SwiftSectionUtilities.md](Modules/SwiftSectionUtilities.md)（由 `Utilities.md` 改名并重写「谁能用它」与契约），[模块索引](Modules/README.md)、[文档索引](../README.md)、[MachOSwiftSection.md](Modules/MachOSwiftSection.md)、[SwiftSectionMacros.md](Modules/SwiftSectionMacros.md)、[ProjectMap.md](ProjectMap.md)、[SelfContainedABILayer.md](SelfContainedABILayer.md) 的 0.25.0 更新注、体检账本的模块表和 `AGENTS.md` 跟着改。没有新术语。
- **验证**：JHs-Mac-Studio-Ultra，Xcode 27.2，按远端版本解析依赖。`swift build --build-tests` 全部目标编过（去掉再导出后补了 11 个文件的 import）；全量 `swift test --skip IntegrationTests` 21 个测试包全过，变基到 2026-12-13 的 `next` 之后重跑是 2944 条，其中 1 条是测试里登记过的已知问题。RuntimeViewerCore（删掉那 4 处 import 之后）在沙盒里对着这次的本库编过，其余依赖按远端解析。
- **对应版本**：0.29.0。发版说明的 Breaking 一节要写：`Utilities` 模块改名 `SwiftSectionUtilities`，且不再对外可用，`import MachOSwiftSection` 不再带出 `offsetEnumerated()`、`or(_:_:)`、`concurrentMap` 与 `@Layout`。下游 RuntimeViewer 已跟上：`RuntimeViewerCore` 里 4 处没用到的 `import Utilities` 在它的 `feature/swift-section-utilities-rename` 上删掉，新旧版本的本库都能编；`Tuist.swift` 的 `sourceDependencyTargetNames` 里的 `"Utilities"` 改成了 `"SwiftSectionUtilities"`，与它把本库的 pin 移到含这次改名的 `next` 同批推送（随第 174 节的拆分一起）。这一处不能早于改钉：`./TuistScript.sh check` 对照的是钉住版本的清单。

## 176. 泛型类型 extension 里的类型归回被扩展类型

- **时间段**：2026-12-13，本库 `fix/extension-extended-type-unbound`，JHs-Mac-Studio-Ultra。显而易见的 bug 修复，没有提案。
- **动机**：RuntimeViewer 的 SwiftUI 侧边栏里有一个名为 `A?` 的 Swift Enum Extension，装着 7 个私有类型（`Child`、`ChildTableColumn`、`MakeList`……），旁边另有一个 `Swift.Optional`。它们是 SwiftUI 在 `extension Optional where Wrapped: Commands`（以及 `TableColumnContent`、`ToolbarContent` 等）里声明的类型。同一原因还让 `ForEach`、`TupleContent`、`_ConditionalContent`、`ReorderableStyleConfiguration` 的 extension 各出现两条，让 SwiftUI 自己的 `Section`、`Tab`、`OutlineGroup` 等多出一条 extension、嵌套类型不在类型自己的页面上，`MutableBox`（class）被归成 enum extension。
- **关键决策**：
  - 根因是 extension 描述符的 extended context：IRGen 写的是 `getSelfInterfaceType()`，泛型类型带着自己的参数（`Optional<A>`、`Outer<A>.Inner`、`Box<Int?>`）。索引器拿它直接当 synthetic extension 的键，而成员符号和类型描述符给的是不带实参的名字，`ExtensionName` 按树结构比较，于是拆成两组。打印时 `Optional` 先套语法糖，`removeBoundGeneric` 管不到，名字就成了 `A?`。改为建键前去掉每一层的泛型实参（嵌套类型与嵌套协议两处），约束留在泛型签名里，`where` 子句照旧。
  - 去实参的逻辑原本是 `GenericSpecializer` 的私有函数，搬到 SwiftDeclaration 作 `Node.unboundNominal()`，两边共用。`SymbolicDemangler.extendedNominalNode(fromExtendedContext:)` 照运行时只剥最外层，`Outer<A>.Inner` 剥不干净，没有用它。
  - `Node.typeKind` 改为只看最外层的 nominal。它原先在整棵树里找第一个 enum，`MutableBox<Optional<…>>` 和嵌在 enum 里的 struct（`Swift.Unicode.Scalar`）都判成 enum；`GenericSpecializer` 与 `ConformanceProvider` 两处为绕开它而写的注释一并改掉。
  - 侧边栏里嵌套类型名字中的 `<>`（`Swift.Optional<>.Child`）是打印 extension 上下文时另一处问题，没在这次修，见第 177 节。
- **落地模块**：`SwiftDeclaration`（`Node+UnboundNominal`、`Node+TypeKind`）、`SwiftIndexing`（`SwiftDeclarationIndexer.extendedTypeNode(forExtendedContext:)`）、`SwiftSpecialization`（改用共用实现）。
- **文档**：[SwiftDeclarationIndexer](Modules/SwiftIndexing/SwiftDeclarationIndexer.md)「类型与嵌套」与测试表、[SwiftDeclaration](Modules/SwiftDeclaration.md) 的扩展文件列表。没有新术语。
- **验证**：新测试 `ExtendedTypeExtensionKeyTests`（即时编译的 dylib 加手搭树；落在索引上的 7 条修复前全红、修复后全绿）。macOS 27.2.1 上与 `next` 对比 `interface`：SwiftUI 只有 6 个 `extension A? where …` 改成 `extension Swift.Optional where …`；SwiftUICore 另有 `extension [A] where …` 改成 `extension Swift.Array where …`；SwiftUICore 的一个 `_ConditionalContent` extension 与 Foundation 的一个 `Synchronization.Mutex` extension 原先被嵌套类型那一趟和符号扫描各建一块、键不同合不上，现在并成一块（提案 0007 的同容器合并）。其余逐行相同，只是同一类型的 extension 排到了一起。SwiftFixture 的 interface 快照随之重录，只有 `GenericRequirementTest` 的约束 extension 挪到它的同类旁边。
- **对应版本**：0.29.0。发版说明要写：嵌在泛型类型约束 extension 里的类型不再单列在 `A?`、`[A]` 一类名字下，而是归到被扩展的类型，同一个 extension 也不再分成两块打印；extension 的 struct / enum / class 归类不再被上下文或泛型实参带偏。

## 177. extension 上下文的名字不再带空尖括号

- **时间段**：2026-12-14，本库 `fix/extension-context-names-without-signature`，修复在 swift-demangling 的 `fix/remove-bound-generic-extension-signature`，JHs-Mac-Studio-Ultra。显而易见的 bug 修复，没有提案。
- **动机**：约束 extension 里声明的类型，名字印成 `Swift.Optional<>.Child`：RuntimeViewer 侧边栏里如此，`interface` 的 extension 头部也是（`extension Swift.Optional<>.ChildTableColumn: AttributeGraph._AttributeBody {}`）。修复前 SwiftUI 有 72 处、SwiftUICore 98 处、Foundation 63 处。[PrinterNodeKindParity](PrinterNodeKindParity.md) 2026-09-14 就把它记成「确认为真、该修、等单独批次」。
- **关键决策**：
  - 根因：`SymbolicDemangler` 从描述符拼 extension 上下文时，签名里只有约束、没有 `DependentGenericParamCount`；`.interfaceTypeBuilderOnly` 隐藏 where 子句，签名就只剩 `<>`。编译器自己的符号带参数个数，同一个类型从符号打印是 `Swift.Optional<A>.Child`。
  - 修在 swift-demangling：`removeBoundGeneric` 打印 extension 上下文时连签名一起不印，与它对 bound generic 去掉实参是同一个意思。两种来源都印成 `Swift.Optional.Child`，与上一节按不带实参的类型建键一致。这个选项上游没有，只在 interfaceType 系列预设里，`.default` 与 `.simplified` 跟工具链逐字比对的结果不变（swift-demangling 的新测试钉住）。
  - 没有改成给拼出来的签名补参数个数：那样名字会变成 `Swift.Optional<A>.Child`，仍然和类型自己的名字、上一节的键对不上。
  - 名字对上以后，SwiftUI 里这类类型的一致性 extension 也拿到了成员。见证按「符号里一致性节点的第一个子节点（`.interfaceTypeBuilderOnly` 打印）等于 extension 名」挑选，extension 名带 `<>` 时永远挑不中；协议要求在别的镜像时会退回用要求自己的名字顶上，在同一镜像（SwiftUI 在共享缓存里，`Hashable` 也是）就什么都不留，extension 只印 `{}`。小夹具只复现得出修复前的空块：`-O` 夹具修复后仍为空，它的见证 thunk 把一致性类型印成 `Container<A><A where …>.Nested`，没查下去。同一夹具里类型自己的计算属性（`label`）修复前后都不显示，是另一处既有缺口，也没查。
  - `dump` 不用 `removeBoundGeneric`，快照里同来源的 `GenericRequirementTest<>.init` 一类名字没变，不在这次范围。
- **落地模块**：swift-demangling 的 `NodePrinter.printExtension` 与 `DemangleOptions.removeBoundGeneric` 的文档注释；本库没有源码改动，只加了测试和文档。
- **文档**：[PrinterNodeKindParity](PrinterNodeKindParity.md)「不在这一批里的」改成已修，上一节补了指向本节的说明。没有新术语。
- **验证**：swift-demangling 的 `RemoveBoundGenericExtensionSignatureTests` 修复前 3 条红 2 条，修复后全绿，整套测试（含语料对照）通过。本库新增 `ConstrainedExtensionNestedTypeNameTests`（即时编译的 dylib：`Optional` 与本镜像泛型类型的约束 extension 里各一个遵循本镜像协议的类型），在一棵依赖链接指向修复前 swift-demangling 的临时树里 3 处断言全红，修复后全绿。全量 `swift test --skip IntegrationTests` 通过，快照没有变化。macOS 27.2.1 上与修复前对比 `interface`：Foundation 只有 63 处 `<>.` 去掉；SwiftUI 与 SwiftUICore 另有 67 个原先为 `{}` 的一致性 extension 和 6 个只差成员的 extension 拿到了成员（`hashValue`、`hash(into:)`、`PropertyKey` 的 `defaultValue` 等），它们的类型名修复前都带 `<>`；没有内容丢失或挪位。SwiftUICore 剩下 1 处 `<>`，是空参数包 `AnimatableValues<>`，本来就该这样。
- **对应版本**：0.29.0 与 swift-demangling 0.7.6（写下时两边都还没发版）。本库钉的 swift-demangling 版本还不含修复，抬到含修复的版本之前，用远端依赖跑 `ConstrainedExtensionNestedTypeNameTests` 会失败；CI 的测试清单里没有它。发版说明要写：约束 extension 里的类型不再印成 `Optional<>.Child` 这样的名字，它们的一致性 extension 也列出成员了。下游 RuntimeViewer 的 Swift 关系快照里 4 个 `Foundation.Measurement<>…` 名字随之变化，已在它的 `fix/relationships-baseline-extension-names` 上重录。

## 178. 反汇编与代码交叉引用移出本仓库

- **时间段**：2026-12-14 至 2026-12-15，本库 `feature/remove-disassembly`，代码在 JHs-Mac-Studio 改，编译与测试先在 JHs-Mac-Studio-Ultra、后在 JHs-Mac-Studio；12-15 合进 `next`。随一份在本仓库之外的提案落地。
- **动机**：反汇编、代码交叉引用与地址符号化不再作为开源库的能力维护，整块移出本仓库。dump / interface 读 thunk 与渲染注释所需的地址解析、指令解码与 Capstone 是它们自己要用的，留在本库，行为不变。
- **关键决策**：
  - 删掉四个模块 `CrossReferenceAnalysis`、`SwiftCodeReferences`、`AnnotatedDisassembly`、`CrossReferenceTestingSupport`，`CrossReferenceAnalysis` 与 `AnnotatedDisassembly` 两个 product，`SwiftSectionKit` 里的 `ReferencesRequest`、`SymbolicateRequest`、`FunctionsRequest`、`DisassembleRequest` 与 witness 实现提供者，`swift-section` 的 `refs`、`symbolicate`、`functions`、`disassemble` 四个子命令，以及对应的测试目标、`Scripts/CrossReferenceRecall/`、`Scripts/AnnotatedDisassemblyMeasurement/` 与插件 skill 的 `references/cross-references.md`、`references/disassembly.md`。本库因此不再依赖 MachOKitExtensions 的 `MachOCodeReferences`、`MachODisassembly` 与 MachOObjCSection 的 `ObjCCodeReferences`。
  - dump 列 witness 实现的那一行留下注入口：`DumpRequest` 的布尔开关 `emitsWitnessImplementations` 换成公开的工厂闭包 `witnessImplementationProviderFactory`，由宿主提供实现，本库不带；工厂抛错时报一条警告、照常打印，抛 `CancellationError` 时 dump 随之停下。`swift-section dump` 去掉 `--emit-witness-implementations`。witness 位置的几个成员（`WitnessSite`、`WitnessRecordKind`、`ConformanceWitnessSites`）与 `SymbolicDemangler.processScopedMemoHoldsType` 从 `package` 开成 `@_spi(Internals) public`，供本仓库之外的实现读取。
  - 文档按代码同一规则处理：模块文档随代码移出；已发版功能的提案 0097、0098、0113 留作历史，正文不改；只在 `next` 上的 0116、0118、0121、0122 与 Deferred 的注解反汇编异常范围草案从本库删除，编号不再复用。账本、历史提案与已裁决清单里指向已删文件的链接改成纯文字。
- **落地模块**：`Package.swift`、`SwiftSectionKit`、`swift-section`、`SwiftDeclarationRendering`（`WitnessImplementations.swift`）、`SwiftInspection`（`SymbolicDemangler`）、`SwiftSectionTestingSupport`（删 `StrippedWitnessFixture`）、`SwiftThunkAnalysisTests`（接下原在 `CrossReferenceAnalysisTests` 的 `ARM64InstructionDecodingTests`，补 `ARM64InstructionDecoding` 与 `Capstone` 依赖：这个模块仍在本库的 thunk 读取里用着）、`Tuist/Package.swift`、`Tuist/CommandLine/Project.swift`、插件 skill。
- **文档**：`AGENTS.md` 的模块关系与模块条目、[文档索引](../README.md)、[提案索引](../Evolutions/README.md)、[模块索引](Modules/README.md)、[SwiftSectionKit](Modules/SwiftSectionKit.md)、[ProjectMap](ProjectMap.md)、[术语表](../Glossary.md)、[SwiftSectionKit 调用指南](../SwiftSectionKit.md)（含中文版）、[FixtureTestingAndContinuousIntegration](FixtureTestingAndContinuousIntegration.md)、[TuistDevelopment](TuistDevelopment.md)、仓库 `README.md`；术语表删掉只属于交叉引用与反汇编的词条。
- **验证**：Ultra 全新 scratch 全量 `swift test --skip IntegrationTests` 通过（新增 `DumpRequestWitnessProviderTests` 的五个工厂测试——含返回 `nil` 与 `CancellationError` 两条——以及 `SubcommandTableTests`、`WitnessSitesInternalsInterfaceTests`）；`swift-section --help` 不再列出四个子命令，`dump --emit-witness-implementations` 以退出码 64 报未知选项。文档链接检查对比 `next` 没有新增断链，插件 skill 里的每个标志都出现在对应子命令的 `--help` 里。合进 `next` 前在 JHs-Mac-Studio 上对最终代码再跑一次全量（按远端版本解析依赖）：2,696 个测试、失败 0、跳过 24；并入当时最新的 `next` 后重跑，2,697 个里只有 `next` 新加的 `ConstrainedExtensionNestedTypeNameTests` 红——第 177 节写明远端 swift-demangling 不含修复时它会红，不含本次改动的 `next` 上同样 3 处失败。
- **对应版本**：0.29.0。发版说明的 Breaking 一节要写：`CrossReferenceAnalysis`、`AnnotatedDisassembly` 两个 product 与 `refs`、`symbolicate`、`functions`、`disassemble` 四个子命令不再提供；`DumpRequest.emitsWitnessImplementations` 换成 `witnessImplementationProviderFactory`，`swift-section dump --emit-witness-implementations` 删除。RuntimeViewer 用着这些 product，它钉住的提交仍在 `next` 的历史里、照常可解析；它一旦更新依赖就会拉到删过的 `next` 而编不过，那时要钉回删除之前的提交。

## 179. 源码构建只编 arm64，经带预编译 swift-syntax 的 workspace

- **时间段**：2026-12-15，本库 `feature/distribution-workspace-install`，代码在 JHs-Mac-Studio 改，构建在 JHs-Mac-Studio-Ultra 试跑；当天合进 `next`。
- **动机**：`build-executable-product.sh` / `install.sh` 从头编要先编 swift-syntax（宏依赖它），是整次构建里最慢的一段；通用二进制又要把整张依赖图编两遍，而用到它的机器都是 Apple 芯片。
- **关键决策**：
  - 新增 `MachOSwiftSection-Distribution.xcworkspace`，只放本包和 `PrecompiledLibraries/swift-syntax`（预编译的 swift-syntax 本地包，顶替依赖图里的 swift-syntax），叫法照 RuntimeViewer 的 `-Distribution`。不挂兄弟仓库：`MachOSwiftSection.xcworkspace` 挂的兄弟主检出版本对不上，安装用的构建只按 `Package.swift` 解析远端版本，脚本也会 `unset USING_LOCAL_DEPENDENCIES`。
  - 构建脚本默认用这个 workspace 跑 xcodebuild（Release、只编 arm64、跳过宏与插件校验），每次先删掉 workspace 的 `Package.resolved` 重新解析，相当于原来的 `swift package update`；`--swift-build` 或只装了 Command Line Tools 的机器改走 SwiftPM。workspace 编失败就报错退出，不自动改走 SwiftPM 再编一遍。产物都要过 `lipo -archs` 等于 `arm64` 的检查，再 ad hoc 签名；构建目录默认在 `.build/`，`BUILD_DIRECTORY` 可改。
  - GitHub 发版工作流不变，照旧发通用二进制：只有 Intel 机器下载的二进制受影响，Homebrew 在用户机器上从源码编。
- **落地模块**：`build-executable-product.sh`、`install.sh`（转发 `--swift-build`）、`MachOSwiftSection-Distribution.xcworkspace`。
- **文档**：`README.md` 的「Build from Source」、`AGENTS.md` 的构建命令（agent 用 `BUILD_DIRECTORY` 指到自己的目录）。
- **验证**：Ultra 上全新构建目录各跑一次，workspace 方式 226 秒、`--swift-build` 339 秒，产物都只含 arm64，`--help` 退出码 0；workspace 那次没有拉 swift-syntax 源码，也没有编 `SwiftParser`。
- **对应版本**：只改源码构建方式，不影响库与 CLI 的行为，不进发版说明。

## 180. 0.28.1 与 0.29.0 发版，修 dump 与 interface 的两处输出错误

- **时间段**：2026-12-22。在 JHs-Mac-Studio 上改、提交与发版，在 JHs-Mac-Studio-Ultra 上编译、测试。显而易见的 bug 修复，没有提案。
- **动机**：梳理未完成的工作时，发现已发布的 0.28.0 出了兼容问题，issue #139、#140 在 macOS 27.2 的系统框架上仍能复现；0.28.0 之后又攒下第 162–179 节，下游要等它们发版。
- **关键决策**：
  - **① 0.28.0 全新解析依赖后编不过，用 0.28.1 修**：它用到的 `SweptSymbolTable.rowsByOffset` 在 MachOKitExtensions 3.8.0 里没了，`ObjCInterfaceIndexer.classGroup` 在 MachOObjCSection 0.10.105 里没了，两个依赖的上限却都放得很宽；swift-demangling 0.7.5 又开始拒绝空类型名，能编过的组合，`interface` 也会丢掉带无关联值 case 的枚举。0.28.1 从 0.28.0 的 tag 切出，只把三个依赖的上限收到这些版本以下。没有改回 swift-demangling 的行为：那是照上游补的守卫，而且改了它 0.28.0 仍然编不过。0.29.0 要求 Swift 6.4，还在用 Xcode 26 的人只能停在 0.28.x，所以这一版不能省。
  - **② 类级别槽位的关键字只印一次**：`dump` 的 vtable 段从描述符得出 `class`，成员名的 mangling 又带着 `static`，方法印成 `class func static`、getter 印成 `class static`。不只是 issue 里说的空槽位，有实现的也一样；现在打印槽位的成员名前去掉那个 `static`，成员列表不变。三份 dump 快照记着错的写法，一并改正。
  - **③ 别的模块加的 `wrappedValue` 不算 property wrapper 的证据**：SwiftUICore 给 `Swift.Optional` 写了带 `wrappedValue` 的 extension，于是镜像里每个 `_x: T?` 都被当成 wrapper 的存储。规则放在 `WrappedValueAccessorSymbol`，本镜像符号与跨镜像导出表两条路共用；声明在 extension 里的 wrapper（AppKit 的 `NSView.Invalidating`）照旧认得。
  - **④ 发版工作流改为一次编两个架构**：换到 Xcode 27.2 之后，原来「先编 x86_64、再编 arm64、按架构各自的目录合成」走不通。Swift 6.4 默认的构建系统把各架构的产物放进同一个 `.build/out/Products/Release`，旧路径不存在；单独编 x86_64 时又把宏也按 x86_64 编，在 Apple 芯片的机器上直接失败。改成 `swift build --arch arm64 --arch x86_64` 一次编出通用二进制，按 `--show-bin-path` 取产物并核对两个架构都在；`--build-system native` 也能编，但 Swift 6.4 已标为弃用，没有采用。PR 的 CI 不跑这个工作流，是发版 PR 上的自动审查提醒后在 Ultra 上照着跑出来的。
  - **⑤ 防止已发布的版本再被兄弟库弄坏，靠约定，不靠收紧上限**：兄弟库（MachOKitExtensions、MachOObjCSection、swift-demangling）已发布的 `@_spi` 接口，在小版本里只标废弃，到下一个破坏性版本才删除或做不兼容的修改。本库的依赖范围正好开放到那个版本，所以不用改。没有选「每次发版把兄弟库锁在当前小版本」：那样兄弟库每发一个小版本，本库都要跟着发版才用得上。用户在 0.29.0 发布后定下，写进 `AGENTS.md` 和三个兄弟库自己的文档。MachOObjCSection 的普通公开接口也照此办理：①里的 `classGroup` 就是公开接口而不是 SPI，只管 SPI 防不住它；那个仓库原先允许公开接口的破坏性改动随第三段版本号递增发布，由这条约定取代。
- **落地模块**：`.github/workflows/release.yml`、`SwiftDump`（`ClassDumper`）、`SwiftDeclarationRendering`（`PropertyWrapperTypeCatalog.swift`）、`Package.swift`（swift-demangling 下限抬到 0.7.6，带第 177 节的修复）、版本号与两个 `plugin.json`、`Changelogs/0.28.1.md`、`Changelogs/0.29.0.md`；0.28.1 只有清单、版本号与更新日志，不合进 `main`。
- **文档**：[ClassDumper](Modules/SwiftDump/ClassDumper.md)、[SwiftDeclarationRendering](Modules/SwiftDeclarationRendering.md)，提案 [0041](../Evolutions/0041-interface-hides-compiler-synthesized-members.md) 与 [0117](../Evolutions/0117-fixture-walk-snapshots.md) 各补一条后续情况；第 162–179 节的「对应版本」改成 0.29.0。没有新术语；插件 skill 只改了一处版本号。
- **验证**：（JHs-Mac-Studio-Ultra，macOS 27.2）0.28.0 按最新依赖全新解析编译失败；0.28.1 的三条上限在 Xcode 26.6 上编过，只放开 swift-demangling 的上限时，小夹具的 `interface` 三个枚举全部打不出来（`unexpected(at: 0)`）。新增 `TypeLevelVTableSlotKeywordTests`、`WrappedValueAccessorSymbolTests`，扩充 `WrappedPropertyRecoveryTests`、`StrippedWrappedPropertyRenderingTests`，在只缺两处修复的源码上跑红，修复后全绿。全量 `swift test --skip IntegrationTests`（Xcode 27.2，远端依赖）2,703 个测试通过。修复前后对比 SwiftUICore、SwiftUI、AppKit、Foundation 的 `dump` 与 `interface`：`dump` 只有 87 处重复关键字去掉（73 / 13 / 0 / 1），`interface` 只有 SwiftUICore 变了，去掉的 32 个 wrapper 标注全是 `Optional`。
- **对应版本**：0.28.1、0.29.0。

## 181. 进程内也读出泛型 View 的 `Body`：从镜像的磁盘文件读 accessor thunk

- **时间段**：2026-12-23，本库 `feature/in-process-accessor-thunks-from-file` 与 MachOKit fork `fix/release-descriptors-after-mapping`。在 JHs-Mac-Studio 上写，编译与测试在 JHs-Mac-Studio-Ultra 与 JHs-MacBook-Pro 上。提案 [0123](../Evolutions/0123-in-process-accessor-thunks-from-file.md)。
- **动机**：RuntimeViewer 在进程内读，泛型 View 的 `Body` 印成 `accessor function at N`，而 `swift-section` 离线读得出。进程内只会让 runtime 执行 thunk：泛型类型没有 metadata 可问，另一支看不到，字段记录没接。两份内部文档还写着「会回落离线读法」，代码里没有这回事。
- **关键决策**：
  - **从文件读，不另写读内存的环境**：离线读取器靠 bind 名与 rebase 认出 thunk 调了谁，内存里这些已经是地址。按地址找到已加载镜像，再找到 UUID 相同的磁盘文件，把地址换成文件里的偏移，之后走同一段代码。
  - **runtime 答得出的以 runtime 为准**，文件补另一支：它化简得更彻底，也是程序真正拿到的类型。
  - **文件读取串行**：进程内打印允许并行，`MachOFile` 不行。`LoadedImageThunkAnswers` 用全进程一把锁，每个 thunk 只读一次，换大栈线程在拿锁之前。最初是每个镜像一把，自审指出两个镜像的表会同时读同一个文件。
  - **文件一侧的缓存有主人**：每个已加载镜像的文件在进程里只开一份，由用到它的各张表共有，最后一张没了就清掉；放手要转到一个队列上做，因为注册表是在自己的锁里清除的。
  - **先让 MachOKit 映射完就关描述符**：打开系统缓存原来常驻 82 个，注入别的 app 时占的是那个 app 的 256 个额度。
  - **给常量 metadata 起名只解那一个名字**：以前为它建整个镜像的反混淆索引，SwiftUI 要两秒。
- **落地模块**：`SwiftThunkAnalysis`（`LoadedImageFile`、`MetadataNaming`、`MachOThunkEnvironment`）、`SwiftDeclarationRendering`（`AccessorThunkReferenceReader`、`LoadedImageThunkAnswers`、`InProcessAccessorFunctionResolution`、`Node+OpaqueType`）、`Package.swift`（MachOKit 下限 0.55.107）、CI 的单线程池步骤。
- **文档**：[AccessorThunkResolutionExplained](AccessorThunkResolutionExplained.md)「进程内怎么读」重写，[AccessorFunctionReferenceRendering](AccessorFunctionReferenceRendering.md)、[OpaqueTypeResolutionProgress](OpaqueTypeResolutionProgress.md) 改正写反的两处，[SwiftDeclarationRendering](Modules/SwiftDeclarationRendering.md) 与 [SwiftThunkAnalysis](Modules/SwiftThunkAnalysis.md) 登记新类型，`AGENTS.md` 补三条约定。没有新术语；`swift-section` 的行为不变，插件 skill 不用改。
- **对应版本**：0.30.0。

## 182. 存储属性也带上 `@objc`

- **时间段**：2026-12-24，`fix/stored-property-objc-attribute`。在 JHs-Mac-Studio 上写，编译与测试在远端。显而易见的 bug 修复，没有提案。
- **动机**：核对 RuntimeViewer 里 ShaderGraph 的 `SGInput` 时发现，`create(name:type:)` 的 `@objc(inputWithName:type:)` 是对的，同一个类的 `type` 与 `name` 却没有 `@objc`，而方法表里有 `-type`、`-setType:`、`-name`。`dump` 的 accessor 行一直标着，只有 interface 漏。
- **关键决策**：
  - **旧的理由是错的**：`FieldDefinition.objcMember` 写死为 `nil`，注释说存储属性不以字段名进 ObjC 方法表。它的 accessor 就是以属性名进表的，于是方法表的事实 join 给了每一种成员，唯独漏了字段。
  - **字段自己带 `attributes` 与 `objcMember`**，按折回字段的 accessor 符号 join，手写的 selector 也一样还原。不参加名字档：那一档只推断覆写，而 Swift 不许用存储属性覆写；祖先有同名 selector 也不算覆写。
  - **同一个缺口的另外三处一并补上**：剥过符号的镜像里，`@objc dynamic var` 没有 vtable 条目、又没有 `@objc` 证据，被标成 `final`（`dump` 自己算 `final`，有同样的误标，也改为查 ObjC 方法表）；`@Observable` 折叠印出的属性丢了 `@objc`；Swift 类按 ObjC 声明打印时，存储属性的 accessor 被列进「没有 Swift 成员对应的 ObjC 方法」。
  - **`@objc` 按 accessor 判，不按名字判**：`final` 还原原先拿 thunk 的成员名去比字段名，同类里有个同名的 `@objc` 方法，存储属性就丢了 `final`。SwiftUI 的 `PasteboardDataProvider` 既有 `operationQueue` 又有 `@objc func operationQueue(for:)`，正是这样。interface 与 `dump` 都改了。interface 的 `Tq` 负证据也把方法与属性的名字记在一个集合里，同名方法有 vtable 条目时照样压掉属性的 `final`，改成每种成员各记各的。
  - **导出判定改读字段的 `attributes`**，不再各自查一遍 `To` 符号：符号被剥掉时，方法表那一档的证据它原来看不到。
- **落地模块**：`SwiftDeclaration`（`FieldDefinition`、`ObjCMemberMatcher`、`ThunkAttributeMatcher`、`TypeDefinition` 的索引步骤）、`SwiftPrinting`（字段打印、`@Observable` 折叠、`+ExportFilter`、`ObjCImplementingSwiftMembers`）、`SwiftDump`（`ClassDumper`）。
- **文档**：[ObjCMemberRecovery](ObjCMemberRecovery.md)、[InterfaceHeaderAndExportStatusAnnotations](InterfaceHeaderAndExportStatusAnnotations.md)、[TypeDefinition](Modules/SwiftDeclaration/TypeDefinition.md)。没有新术语；插件 skill 没有写到这一点，不用改。
- **对应版本**：0.30.0。

## 183. 修复 2026-12-25 代码库体检的 18 条发现

- **时间段**：2026-12-26，`fix/codebase-audit-2026-12-25`。在 JHs-Mac-Studio-Ultra 上写与测。显而易见的 bug 修复，没有提案。
- **动机**：三个输出模块第一次整模块深审，发现 interface 与 dump 在正常的系统框架上静默印错，另有一处让宿主崩溃；其中一条半是上一轮体检的修复带来的。
- **关键决策**：
  - **vtable 槽号分两种起点**，新增 `VTableOffsetBase` 与模型上的 `vtableOffsetBase`：父类来自 resilient 模块时，沿父类描述符加出起点；单独的文件里只有父类的名字、加不出来，注释写明是相对值，而不是删掉注释——相对值仍然说明方法的先后。起点不读运行时存下的那个字：它在类第一次被用到之前是空的，第一版这样写，同一个镜像并行打印与逐个打印的结果就不一样。
  - **哪些参数是 pack 从类型的描述符读**（`ParameterPackIndex`），打印时交给打印器。第一版把标记补进从描述符还原的签名，审查时发现签名也是嵌套类型名字的一部分，补了标记的类型和自己成员的符号对不上、成员全丢，已撤回；符号里的约束多半也不带这个标记，靠它本来就不够。
  - **ABI snapshot 格式版本升到 15**：几类原来丢掉的成员现在记进快照，约束 extension 里的类型的变量换了归属，拿旧基线比会误报。
  - **存储属性按类型认自己的访问器**：字段记录没有 private 判别符，只有名字，所以同名的几组访问器按类型比，比不出时看访问器种类。
  - **thunk 分析给「调用返回了什么没人知道」单独一个值**（`unreadCallResult`）：缓存探测测的是读出来的字，没认出的版本检查测的是调用的返回值，两者从此分得开；单次查找的回退也靠它确认返回值没被换掉。跟进的函数在调用方栈帧里返回一个读出来的字，另记成 `wordReturnedByCall`：对条件它仍是一个字，对返回它是这次调用的结果。
  - **「不是存储属性的访问器」只在类型能断定不同时才判**：优化后存储属性自己的访问器会消失，剩下的同名计算属性只能靠类型认；字段记录与符号对同一类型的写法可能不同，所以只比普通具名类型的名字，其余照旧归给字段。判错的代价不对称：漏判少印一个计算属性，错判会把存储属性印两遍。
- **落地模块**：`MachOSwiftSection`、`SwiftInspection`、`SwiftLayout`、`SwiftThunkAnalysis`、`SwiftDeclaration`、`SwiftIndexing`、`SwiftDeclarationRendering`、`SwiftPrinting`、`SwiftDump`、`SwiftDiffing`。
- **关联文档**：[CodebaseAudit20261225](Reviews/CodebaseAudits/CodebaseAudit20261225.md)、[PrinterNodeKindParity](PrinterNodeKindParity.md)、[ClassDumper](Modules/SwiftDump/ClassDumper.md)、[GenericArgumentSubstitution](GenericArgumentSubstitution.md)
- **对应版本**：0.30.0。

## 184. 单独文件里排在零填充内存之后的目标

- **时间段**：2026-12-26，本库 `fix/late-segment-relative-offsets-implementation` 与 MachOObjCSection `fix/late-segment-method-lists-implementation`。在 JHs-Mac-Studio-Ultra 上写与测。显而易见的 bug 修复，没有提案。
- **动机**：Xcode 自带的 GameServices 把 `__DATA_DIRTY` 排在 `__DATA` 后面，而 `__DATA` 末尾有一段零填充内存：它占地址，不占文件字节。从那里往后，「离镜像起点多远」就不再等于「在文件的哪个位置」。本库有两处把前者当成了后者，读到别的函数、或者读不出来。dyld cache 与进程内读取不受影响，它们只有一种算法。
- **关键决策**：
  - **相对字段一律经读取器换算**：`ReadingContext.advanceAddress(_:by:)`（MachOKitExtensions 3.13.0）知道跨段怎么走。`implementationAddress(in:)` 一族以前是「先算偏移、再转成地址」，等于没有用到读取器，现在直接由读取器走过去。`_symbolic` 符号的引用、async 函数记录的入口也走同一条路。新增 `KeyPathComputedPropertyBody.identifierAddress(in:)` / `getterAddress(in:)` / `setterAddress(in:)` 与 `GenericValueMetadataPattern.valueWitnessesAddress(in:)`。
  - **不带读取器的偏移属性标弃用，不删**：`implementationOffset`、`defaultImplementationOffset`、`identifierOffset`、`getterOffset`、`setterOffset`、`valueWitnessesOffset`。它们没有读取器可问，改不对；下一个破坏性版本删除。
  - **绝对指针也有同一个毛病**：rebase 给出的是离镜像起点的距离。常量 metadata 靠描述符起名的那一处改用 `resolveRebasedPointer(fileOffset:)`。MachOObjCSection 里所有指针共用的 `resolveRebase` 更隐蔽：它把距离交给 `fileOffset(of:)`，库从地址 0 起，结果碰巧对；可执行文件开头 4 GB 的 `__PAGEZERO` 盖住了每一个这样的距离，被原样还回来，整个镜像一个类都读不出。
  - **目标自己在零填充内存里的，读成 0**：MachOObjCSection 原来照样换算出一个文件偏移，落在后一个段里。Xcode 27.2 的 IDEFoundation 有 226 个 Swift 字段的偏移变量是这样，ivar 偏移印成了 `__LINKEDIT` 里的字节。MachOObjCSection 0.10.108 带上了这一处与另两处修复，读不出的偏移印成 `offset: unknown`，本库下限随之抬到 0.10.108。
  - **留给上游的一处**：cache 镜像的偏移与真实地址数值范围重叠（共享区比它的起始地址还大），MachOKitExtensions 的 `Pointer.resolve` 却把偏移交给收地址的 `resolveOffset(at:)`，靠「这个数不落在任何映射里」才对。没有见到真实例子，本库这边已改成不依赖它。
- **落地模块**：`MachOSwiftSection`、`SwiftInspection`、`SwiftObjCInterop`、`SwiftThunkAnalysis`、`SwiftDeclaration`、`SwiftDeclarationRendering`、`SwiftDump`。
- **关联文档**：[SelfContainedABILayer](SelfContainedABILayer.md)，MachOKitExtensions 的 `Documentations/Internal/ReadingContextAbstraction.md`。没有新术语；命令行没有变化，插件 skill 不用改。
- **对应版本**：0.30.0。

## 185. 离线算出 `nil` 的具体字节

- **时间段**：2026-12-26，`feature/optional-none-encoding`。在 JHs-Mac-Studio-Ultra 上写与测。提案 [0125](../Evolutions/0125-optional-none-encoding.md)。
- **动机**：swift-decompiler 要把「和某个数比」还原成 `if let` / `== nil`，需要知道 `Optional<T>` 靠哪几个字节区分 `nil`、`nil` 是什么值。静态布局引擎只数得出 extra inhabitant 有几个，不知道是哪些取值，离线的枚举布局注释因此写着「fixed bytes: not computed」。
- **关键决策**：
  - **答错比不答严重**：使用方会照着字节改写代码，所以每一种说不准的情形都返回原因。取值按 IRGen 的规则另走一遍类型，和布局引擎对个数；对个数拦不住布局本身算错，于是另有 `StoredFieldRecords.swift` 在回答之前检查记录够不够。
  - **没有记录的存储，藏在多深都拒绝**，连大小也不给：布局引擎会不声不响地把它当成空的。
  - **记成 `OpaquePointer` 的字段两种读法都算**：编译器把 C++ foreign reference 也记成它，两种答案一致才给。
  - **顺带改对布局引擎的两处老错误**：泛型实参里的 metatype 按指针算；struct 的整体布局记录在声明它的镜像里、或它带泛型实参时也采用。
  - **命令行不加选项**：`--emit-enum-layout` 原本就承诺这些字节。
- **落地模块**：`SwiftLayout`（`ExtraInhabitantBridge`、`ExtraInhabitantRun`、`FixedBytePattern`、`StoredFieldRecords`、`StaticLayoutCalculator+OptionalLayout`、`StaticTypeLayoutResolver`、`GenericArgumentEnvironment`、`EnumLayoutBridge`）、`SwiftInspection`（投影说明的措辞）、`SwiftSectionFixtureSupport`（`ExtraInhabitantWitness`）。
- **文档**：[RuntimeEnumCaseProjection](RuntimeEnumCaseProjection.md) 第 4 节、[StaticTypeLayoutResolver](Modules/SwiftLayout/StaticTypeLayoutResolver.md)、[StaticLayoutCalculator](Modules/SwiftLayout/StaticLayoutCalculator.md)，公开的 [SwiftEnumLayout](../SwiftEnumLayout.md) 中英两份，插件 skill；不修的两条见 [ReviewAdjudications](ReviewAdjudications.md) A127、A128。
- **验证**：标准库、Foundation、SwiftUICore 的全部非泛型 struct 与枚举答出 4,131 个，与运行时的 value witness 不符的 0 个；Foundation 与 SwiftUICore 的输出里 96 处「not computed」全部有了具体字节，默认输出逐字节不变。
- **对应版本**：0.30.0。

## 186. 找回约束 extension 里的类型丢掉的成员

- **时间段**：2026-12-26，`feature/members-of-types-in-constrained-extensions`。在 JHs-Mac-Studio-Ultra 上写与测。
- **动机**：修体检发现时撞见的老问题，至少从 0.24.0 起就有：在带约束的 extension 里声明的类型，`interface` 与 `dump` 只印存储字段。Foundation 的 `Measurement.FormatStyle.ByteCount` 少了公开的 `init` 与 `format(_:)`，输出里没有任何提示。
- **关键决策**：
  - **比较类型只问是不是同一个声明，不问两边怎么写约束**（`NodeReference.namesSameDeclaration(as:)`）。照编译器的规则重写签名走不通：标记协议的约束描述符里没有，省略规则又要做约束推理。
  - **只放宽查找，不动名字和键**：`TypeName`、extension 头、ABI 快照的键都不变，快照里只会多出成员。
  - **`dump` 的查找名改按索引的键印**：原来的印法带着 extension 的签名、不带 `__C`，这类类型在 `dump` 里连桶都找不到；导入的 ObjC 类的 extension 里的类型也因此一并找回。
- **落地模块**：`SwiftSymbols`、`SwiftDeclaration`、`SwiftDump`。
- **关联文档**：提案 [0124](../Evolutions/0124-members-of-types-in-constrained-extensions.md)、[SwiftSymbolIndexStore](Modules/SwiftSymbols/SwiftSymbolIndexStore.md)
- **对应版本**：0.30.0。

## 187. 类型关系查询下沉到库里

- **时间段**：2026-12-25 至 2026-12-27，MachOObjCSection、本库与 RuntimeViewer 三个仓库同名的 `feature/type-relationship-queries`。提案 [0126](../Evolutions/0126-type-relationship-queries.md) 由本库维护唯一一份。
- **动机**：RuntimeViewer 能查一个类型的继承链、子类与遵守者，跨镜像、跨 ObjC 与 Swift，`swift-section` 不能，两个库也没有对应的接口。同一件事还有几份实现：Swift 类的父类在 RuntimeViewer 和本库的泛型特化里各走查一遍，RuntimeViewer 自己的继承链又有两套，答案不一致。
- **关键决策**：
  - **每个库只放自己看得见的事实**：单个镜像的 ObjC 关系表放 MachOObjCSection，Swift 关系表与跨镜像的关系图放本库的新模块 `TypeRelationships`。ObjC 表由调用方点名才建，也不做跨镜像聚合，避开它当初被移出那个库的两个原因。
  - **图是只装名字的值类型**：宿主取一份副本走完，不持锁；命令行搜整个 cache 时建完一个镜像的表就能放掉索引。
  - **先等价搬迁再修毛病**：先录下 RuntimeViewer 的全部答案作基准，搬完逐条对上，再修漏掉的遵守者（别的镜像用分类或 extension 加的）、漏掉的泛型 Swift 子类、`@objc` 协议两面答案不同、同名私有协议混成一个。边搬边改的话，出了差异分不清是修好了还是搬坏了。
  - **父类只走查一遍**：`SwiftIndexing` 的 `ClassInheritanceTable` 每个镜像读一次，泛型特化与关系表都用它。特化的类层级缓存因此会随子 indexer 的增减更新，原来建好就不变。
  - **往上查跟到依赖，往下查只搜点名的镜像**：父类链有尽头，子类没有。`relationships` 默认只搜一个镜像，可追加，也可搜整个 cache，输出写明搜过哪些，免得把「这个镜像里没有」读成「没有」。
- **落地模块**：新模块 `TypeRelationships`；`SwiftIndexing`（`ClassInheritanceTable`、`MangledNameTable`、`ImageTableStorage`）、`SwiftObjCInterop`（`SwiftClassObjectIndex` 的运行时名表，`ClassHierarchyDumper` 废弃）、`SwiftSpecialization`（`IndexerConformanceProvider`）、`SwiftSectionKit` 的 `Relationships/`、`swift-section` 的 `hierarchy` 与 `relationships`；CI 名单加十一个套件，都不读系统文件。MachOObjCSection 的 `ObjCRelationshipTable`；RuntimeViewer 删掉自己的关系表与走查，改查图。
- **文档**：新增 [TypeRelationships](Modules/TypeRelationships.md)；更新 [SwiftDeclarationIndexer](Modules/SwiftIndexing/SwiftDeclarationIndexer.md)、[ConformanceProvider](Modules/SwiftSpecialization/ConformanceProvider.md)、[ObjCClassHierarchy](Modules/SwiftObjCInterop/ObjCClassHierarchy.md)、[SwiftSectionKit](Modules/SwiftSectionKit.md) 与两份 `SwiftSectionKit` 指南、README、插件 skill。新术语：关系图与关系表、代表与另一面。
- **验证**：三个仓库的全量测试、渲染 A/B 与开销的数字在提案的「实测结果」，每一步的命令与结果在「落地步骤」。
- **对应版本**：0.30.0。

## 188. 0.30.0 发版，CI 搬到维护者的 Mac 上

- **时间段**：2026-12-27，在 JHs-Mac-Studio-Ultra 上。用户批准直接收尾并依次发两个库的新版本：RuntimeViewer 3.1.0 要等类型关系查询下沉的这一版。CI 的改动是工具链调整，没有提案。
- **动机**：0.29.0 之后攒下第 181–187 节。发版当天 GitHub 的 macOS 机器一下午都没分到，MachOObjCSection 0.10.108 的 CI 连着 9 次没跑成。
- **关键决策**：
  - **上游先发**：MachOObjCSection 0.10.109 带 `ObjCRelationshipTable`，本库下限抬到它。它的 `next` 上另有两批没发过版的功能（借用 struct 字段名、认出类型编码里的 C++ 结构），用户同意一起发；打标签前用它的 CI 所用的 Xcode 26.6 跑了测试，并确认已发布的 0.29.0 换上它仍能编过，因为 0.29.0 的依赖范围是开放的。
  - **CI 与发版改跑自托管 runner**：做法、为什么 fork 的 PR 只是分流、怎么退回 GitHub 的机器，都写在 [FixtureTestingAndContinuousIntegration](FixtureTestingAndContinuousIntegration.md)。
  - **ABI snapshot 格式从 13 到 15**：旧基线要重录，写进更新说明的 Breaking 一节。
- **落地模块**：`.github/workflows/macOS.yml`、`.github/workflows/release.yml`、`Package.swift`（MachOObjCSection 下限 0.10.109）、版本号与两个 `plugin.json`、`Changelogs/0.30.0.md`、插件 skill 里的版本标注。
- **文档**：[FixtureTestingAndContinuousIntegration](FixtureTestingAndContinuousIntegration.md)、[ProjectMap](ProjectMap.md)、`AGENTS.md`。没有新术语。
- **验证**：新 runner 上发版 PR 的 debug 与 release 各跑 21–23 分钟，全部通过；发布的二进制含两个架构，`--version` 与 `hierarchy` 试跑正确。
- **后续**：CI 名单里还缺提案 0125 的 `OptionalLayoutTests`（发版 PR 的自动审查指出）。同时被点名的 `RelationshipRequestTests`、`TypeRelationshipsRequestTests` 要读本机系统的 libobjc 与缓存，按名单的规矩不放。
- **对应版本**：0.30.0。

## 189. 节头里的大小放不进 `Int` 时报错，不再停下进程

- **时间段**：2026-12-27，`fix/section-size-of-damaged-files`。在 JHs-Mac-Studio-Ultra 上写与测。
- **动机**：swift-disassembler 的体检读一个改坏的文件时崩在本库：`__swift5_types` 的大小写成 `0xffffffffffffffff`，`section.size` 转成 `Int` 时终止进程。同一次体检在 MachOKit 与 MachOObjCSection 里还找到四处，各在自己的仓库修。
- **关键决策**：
  - **读 MachOKit 的无符号字段**（`unsignedAddress`、`unsignedOffset`、`unsignedSize`），放不进 `Int`、或起点加大小超过 `Int` 时抛新的 `MachOSwiftSectionError.sectionOutOfRange`。只是超出文件的，照旧在读取时报越界。
  - **进程内不改**：镜像已由 dyld 装载，节头不会是坏的。
- **落地模块**：`MachOSwiftSection`（`MachOFile+Swift.swift`、`MachOSwiftSectionError`）。
- **对应版本**：0.30.0 之后，未发版

## 190. 没有字段记录的类型不再当成 0 字节

- **时间段**：2026-12-28，`fix/layout-without-field-records`。在 JHs-Mac-Studio 上写，在 JHs-Mac-Studio-Ultra 上测。
- **动机**：核对 issue #147（`Binding<Decimal>` 少算 4 字节，0.30.0 已修好）时发现，依赖里有用 `-disable-reflection-metadata` 编的库，它的 struct 被算成 0 字节，后面的字段偏移全错而没有提示；多 payload 的 enum、`@objc` enum 与先在那里找到描述符的 C struct 同样如此。
- **关键决策**：
  - **报不知道，不猜**：新增 `LayoutUnknownReason.fieldRecordsUnavailable`。没有 payload 的普通 enum 本来碰巧算对，但与 `@objc` enum 分不开，也报不知道。
  - **有别的依据就用**：空 struct 看描述符里的字段个数，父类看类对象里的实例大小，C 类型看范围内任何一个镜像的整体记录。
- **落地模块**：`SwiftLayout`；`SwiftDeclarationRendering` 多一句原因的文字。
- **关联文档**：[`StaticTypeLayoutResolver`](Modules/SwiftLayout/StaticTypeLayoutResolver.md#没有字段记录的类型)。
- **对应版本**：0.30.0 之后，未发版

## 191. 从二进制恢复访问级别

- **时间段**：2026-12-28 至 12-29，`feature/access-level-recovery`。在 JHs-Mac-Studio 上写，在 JHs-Mac-Studio-Ultra 上测；用户试用后在 Ultra 上改了没有标注的含义，最终代码在 JHs-Mac-Studio 上全量测试。提案 [0127](../Evolutions/0127-access-level-recovery.md)。
- **动机**：interface 看不出哪些声明能从外面用；文档一直说 `public` 以下的级别恢复不出来，实测不是这样。
- **关键决策**：
  - **六种结果，外加没有结果**：`public`、`internal`、`fileprivate`、只知道不公开的 `nonpublic`、范围由外层限定的 `limitedByEnclosingDeclaration`、没有依据的 `undetermined`；`nil` 只表示这里本来就不写级别。第一版把后三种情况都留空，用户试用后分不出，也容易当成 `internal`。`public` 是上限，`package` 与 `@usableFromInline` 分不开，`@_spi` 不留痕迹。
  - **`private` 与 `fileprivate` 不分**：同一份源码只换这个关键字，编出来逐字节相同。统一印 `fileprivate`。
  - **property descriptor 只看有没有**：链接器会藏掉导出，符号还在。
  - **类成员只看 method descriptor**：没开 library evolution 的 `open` 类连 `private` 方法的本体都导出。
  - **规则放在 `SwiftInspection`**：dump 不依赖声明模型，两边问同一套规则，说法不会不一致。
  - **成员按类与模块判断，不按镜像**：类的 vtable 槽位由规则从实现地址认；开没开 library evolution 看这个模块有没有 dispatch thunk；没有声明的模块是复制进来的代码，不下否定结论。
  - **泛型参数可以是 `~Copyable` 的类型**，成员的符号写在 extension 里，要去那里找，否则公开的存储属性会全部读成「不公开」。
- **落地模块**：`SwiftSymbols`（`SymbolExportLookup`、`hidesVisibleDeclarations`、字段偏移、`read` 访问器与 property descriptor 的索引）、`SwiftInspection`（`AccessLevelRecovery`、`RecoveredAccessLevel`、从 `ExportStatus` 搬来的 `DescriptorExportVerdict`）、`SwiftDeclaration` 与 `SwiftIndexing`（各定义的 `accessLevel`、`setterAccessLevel`）、`SwiftPrinting`、`SwiftDump`、`SwiftSectionKit` 与 `swift-section`（`--emit-access-levels`）。
- **文档**：新增 [AccessLevelRecovery](Modules/SwiftInspection/AccessLevelRecovery.md)；改正 roadmap 的 L-16、术语表、两份导出状态的说明与 interface 文件头里「不可恢复」的说法；README 与插件 skill。新术语：恢复的访问级别。
- **对应版本**：0.30.0 之后，未发版

## 192. 单个类型的接口、成员与地址

- **时间段**：2026-12-29，`feature/member-addresses-and-type-interface`（本库、MachOObjCSection、RuntimeViewer 同名分支）。提案 [0128](../Evolutions/0128-member-addresses-and-type-interface.md)。
- **动机**：RuntimeViewer 能只看一个类型、列它的成员地址，`swift-section` 不能；这套规则只在 RuntimeViewer 里，还分成两段互不检查的代码，成员列表漏掉 extension、遵守与默认实现里的。
- **关键决策**：
  - **归组规则只留一份**：`SwiftInterfaceEntryCatalog` 定哪个 extension、哪条遵守归哪个条目，契约测试核对「条目合起来恰好是整份 interface」。先等价搬迁、逐字节对上基准，再修两处不一致。
  - **成员的键由一处算出**：打印器的标记（`marksMembers`）与成员列表用同一个键，宿主能在文本与成员之间来回找。只保证在一块定义里唯一。
  - **接口印的地址成员列表都有**，因此协议要求与 `static` 存储也在列表里，各有标识；`members` 命令不列协议要求。
  - **Objective-C 的成员归 MachOObjCSection**，类型叫 `ObjCInterfaceMember`、标记叫 `objcMember(_:)`，与本库的名字错开。
  - **类型列表从关系图取**：两种语言合并、每个类型一次、带嵌套与分类；只被扩展的类型也记进关系表。
- **落地模块**：`SwiftInterface`（`Entries/`、`Members/`、`printEntries(_:of:)`）、`SwiftPrinting`（`marksMembers`）、`SwiftDeclaration`（`MemberIdentifier`）、`SwiftIndexing`（同一类型的几条记录只挂一次）、`TypeRelationships`（`declaredTypes(inImageAt:)`、`declaringImage(among:)`）、`SwiftSectionKit` 与 `swift-section`（`members`、`interface --type`）。
- **文档**：新增 [SwiftInterfaceEntryCatalog](Modules/SwiftInterface/SwiftInterfaceEntryCatalog.md)；改 SwiftInterface、TypeRelationships、SwiftSectionKit 三篇模块文档、SwiftSectionKit 指南、README 与插件 skill。新术语：接口条目、成员的键。
- **输出变化**：同一嵌套类型有几条记录时，`interface` 不再重复印它（libswiftCore 有 15 处，例如 `Dictionary.Iterator` 印了五遍）；`hierarchy` 与 `relationships` 认得只被扩展的类型。其余逐字节不变。
- **对应版本**：0.30.0 之后，未发版；MachOObjCSection 那半随它的 0.10.110 发版

## 193. 演进手检接上 macOS 11 之前的系统

- **时间段**：2026-12-30，`feature/extracted-system-roots`。
- **动机**：想看 Mac Catalyst 从头到现在的演进。它从 macOS 10.14 开始，而归档里 11.0 之前没有 dyld shared cache，只有从安装器解包出来的框架文件；版本轴只认 cache，两段接不起来。
- **关键决策**：
  - **版本来源是协议，不是枚举**：`SystemImagesSource` 打开一个系统，`SystemImages` 按名字交出镜像；cache 与解包目录各自遵循，以后再有别的来源不用改版本轴。
  - **名字之外还要说装在哪**：Mac Catalyst 的 SwiftUI 与系统的同名，只按名字找会拿到系统那份，所以配置带 `installLocation`。
  - **胖文件取 x86_64**：10.14 的框架是 x86_64 加 i386，`HostSlice` 在 arm64 进程里找不到可用的切片。
  - **可用性按 macOS 拼写**：轴上的标签是 macOS 版本号，写成 `macCatalyst` 会与它自己的版本号对不上。
- **接缝处的假变化**：10.15 是 x86_64、11.0 起是 arm64e，`BOOL` 的类型编码一边是 `c`、一边是 `B`。UIKitCore 从 10.15.7 到 11.0.1 报 21,683 条 modified，改正后剩 258 条。修在 MachOObjCSection 的比较逻辑里，要等它发版、本库抬下限才生效。
- **落地模块**：`SwiftSectionFixtureSupport`（`SystemImages.swift`）、`IntegrationTests`（`Evolution.ArchivedSystems`）。产品代码没有改动；`swift-section evolution` 混用两种来源仍要先各存快照。
- **文档**：[TestSupport](Modules/TestSupport.md)、[ABIEvolutionDesign](ABIEvolutionDesign.md)。
- **对应版本**：只有测试，不随版本发布

## 194. 读取 Swift 3.0–4.2 的元数据

- **时间段**：2026-12-30 至 2026-12-31，`feature/legacy-swift-metadata`。提案 [0129-legacy-swift-metadata](../Evolutions/0129-legacy-swift-metadata.md)。
- **动机**：macOS 10.12–10.14.3 的系统框架读出来是 0 个类型，还不报错；放进演进，10.14.4 的全部类型都显示成新增。标准库从 3.0 到 5.0 的变化正好落在这一段。
- **关键决策**：
  - **转写成 5.x 布局的等价文件，不逐处兼容**：5.x 的读取路径不用加判断；3.0 缺的父上下文、字段表也只在一处补齐。
  - **只补有依据的内容**，补不出的按类别登记成「没有记录」，不印成「没有」，也不让演进把它报成变化。
  - **系统库不代表编译器**：10.12 的系统库没有反射记录，是编译时关掉的；同一代编译器编的第三方 app 有，照样要读。
  - **旧名字在转写时就改成后来的写法**，不留给比较层去配：访问器、C 类型的名字、遵循与受约束扩展的签名。改过以后打印、关系图与比较一起变对。只有文件里真没有的（闭包能否逃逸、追溯标志）才由比较忽略。
  - **C 类型的 C 名查表**：旧文件不记录，涉及的类型有限，表从几个系统都有的声明里配对得出，并有脚本复核。
  - **副本的 UUID 由内容派生**：按镜像的缓存用路径加 UUID 认文件，给了不同的依赖镜像时内容不同，不能共用缓存。
  - **不支持的布局明确报错**：Swift 1.x、2.x、4.1，x86_64 以外的旧文件，dyld shared cache 里的旧镜像。
- **落地模块**：新模块 `LegacySwiftMetadata`（对外的 product）；`SwiftInspection`（`unrecordedSwiftFacts`、`canRecoverFinalMembers(in:)`、认旧符号名）、`SwiftDeclaration`、`SwiftPrinting` 与 `SwiftDump`（没有记录的字段类型、协议要求、外层）、`SwiftDiffing`（`ABIUnrecordedFacts`、两层配键、槽位）、`SwiftInterface`、`TypeRelationships`、`SwiftLayout`（负载类型未知的 enum 不算布局）、`SwiftSectionKit` 与 `swift-section`、`SwiftSectionFixtureSupport`（汇编现编的旧布局样本）。
- **输出变化**：Swift 5.0 之前的文件从空输出变成有内容，或者报错。5.1 之前编译的 `lazy` 属性印成 `lazy var x`，以前印的是编译器给存储起的名字 `var x.storage`；这一条也改变 macOS 10.14.4–10.14.6 的输出。快照格式升到 16，旧快照（包括 5.x 文件的）要重新生成。
- **文档**：新增 [LegacySwiftMetadata](Modules/LegacySwiftMetadata.md) 与它的三篇类型文档；[ABIEvolutionDesign](ABIEvolutionDesign.md) 第八批、[ABIDiffDesignAndLimitations](ABIDiffDesignAndLimitations.md) 第 6 条、相关模块文档、README 与插件 skill。新术语：转写、没有记录的信息。
- **已知不足与后续**：见 [模块文档](Modules/LegacySwiftMetadata.md#已知的不足)与提案的「后续项」。
- **对应版本**：0.30.0 之后，未发版

## 经 vtable thunk 派发的重写

- **时间段**：2027-01-02，`fix/override-through-vtable-thunks`。
- **动机**：全仓体检发现，重写与被重写的方法 ABI 不同时（泛型父类被具体化、参数改成可选），成员丢 `override`，没有自己 vtable 条目的还被印成 `final`，与源码相反。Xcode 27.3 的 IDENoticesKit、IDEFoundation 与系统的 SwiftUICore 里都有。同类的两处一起修：dump 拿描述符地址上的符号名当豁免名单，`case wrappedValue` 让 enum 印成 `@propertyWrapper`。
- **根因**：override descriptor 指向的是 vtable thunk（`…TV`），它的符号树外面多包一层，join key 没有剥掉。async 的 `Tu` 当初是同一种错，只补了那一种。
- **关键决策**：
  - **认成员的规则只留一份**：`OverrideSymbolMatcher` 从 SwiftDeclaration 下移到 SwiftInspection，声明模型与 dump 都问它，两边不会再各说各的。
  - **折叠地址上按被重写方法的名字挑**：以前拿符号表里的第一个，真 `final` 可能被印成 `override`，槽位也会张冠李戴（`IDEWorkspaceGroupEditingAdapter` 的三个方法就错开了）。描述符写明被重写的是谁，重写必须与它同名。
  - **有自己 vtable 条目的重写照那一条判访问级别**，槽位注释也留自己的；经 thunk 进入的槽只有按父类调用的人才走。
- **输出变化**（修前修后逐行比，interface）：IDENoticesKit 1 处、IDEFoundation 8 处、SwiftUICore 10 个成员由 `final` 或无修饰变成 `override`，或换回自己的槽位；AppKit 两个 `CodingKeys` 去掉 `@propertyWrapper`。dump 不带注释的输出逐字节不变。
- **没有修**：重写的方法被优化内联进 thunk、自己的符号不在时，成员仍不出现在 interface 里。
- **落地模块**：SwiftInspection（`OverrideSymbolMatcher`、`OverridingMemberAttribution`、`AccessLevelRecovery.hasVTableEntryOfItsOwn`）、SwiftDeclaration（`classDispatchLookups`、`ClassDispatchLookups`、`MemberAccessLevels`）、SwiftDump（`ClassDumper`）、SwiftAttributeInference。
- **文档**：[FinalKeywordAndLazyAccessorTypeRecovery](FinalKeywordAndLazyAccessorTypeRecovery.md)、[InterfaceHeaderAndExportStatusAnnotations](InterfaceHeaderAndExportStatusAnnotations.md)、SwiftInspection、SwiftAttributeInference、`ClassDumper`、`AccessLevelRecovery` 的模块文档。
- **对应版本**：0.30.0 之后，未发版

## 维护约定

1. **每个非平凡批次结束时必须在本文追加/更新一节**（新工作弧新增一节；延续既有弧则在该节
   补记）。一节至少包含：时间段、动机、关键决策与取舍、落地模块、关联文档链接、对应版本。
2. 设计细节写在 `Documentations/Internal/` 的独立设计文档里，本文只放指针；单任务的
   过程复盘写 [`TaskReports/`](TaskReports/)；面向用户的 per-release 说明写
   [`Changelogs/`](../../Changelogs/)。
3. 版本发布时（bump `Version.swift` + tag），同步核对本文各节的「对应版本」标注。
4. **节号在落地时取**（与提案编号同规则，2026-08-24 起）：在分支上写作期间节标题不预占编号
   （用日期+标题占位即可），合入长寿命共享分支的落地 commit 里按目标分支本文的最大节号 +1
   定号——多线并行下预占编号必撞（第 46 节曾经历 28→42→46 两次让位）。
