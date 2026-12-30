# `AnySwiftEvolutionInterfaceBuilder`

> 类型参考文档（type reference），属于 [SwiftInterface 模块](../SwiftInterface.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftInterface/AnySwiftEvolutionInterfaceBuilder.swift`（含 `SwiftEvolutionInterfaceImage`、`SwiftEvolutionInterfaceBuilderError`）、`SwiftEvolutionInterfaceBuilder.swift`（pack 泛型 façade）、`SwiftEvolutionInterfaceRenderer.swift`、`EvolutionAnnotationIndex.swift`、`EvolutionLine.swift`（含 `EvolutionAnnotation`）、`EvolutionMarking.swift`（含 `EvolutionContainerAssembler`）。

## 它是什么

`AnySwiftEvolutionInterfaceBuilder` 把一个模块在 N ≥ 2 个有序版本上的 ABI 渲染成**一份**并集接口，声明尾注生命周期注解，比如 `// [●●○] removed in 26.0`（presence bitmap 加事件短语，legend 在文件头）。它是 `swift-section evolution --interface`（经 SwiftSectionKit 的 `ABIEvolutionRequest`）背后的类型，也是 lineage 报告的人读版本。设计决策记录在提案 [0013](../../../Evolutions/0013-swift-evolution-interface-builder.md)（含 API 全貌与决策日志）。

每个在轴上出现过的声明只渲染一次，用最后携带它的版本渲染；变过的声明带注解，全程在场且从未变化的不带。

## 用法

```swift
let builder = try AnySwiftEvolutionInterfaceBuilder(
    versions: machOFiles,                  // oldest first
    labels: ["17.0", "18.0", "26.0"],
    availabilityAnnotationPlatform: "iOS"  // nil keeps the bitmap comments only
)
try await builder.prepare()
let annotatedInterface = try await builder.printAnnotatedInterface()
```

版本少于两个、标签个数对不上时构造就抛 `ABIEvolutionError`（与 `ABIEvolutionBuilder` 共用）；渲染入口在 `prepare()` 完成之前调用抛 `SwiftEvolutionInterfaceBuilderError.notPrepared`。`prepare()` 之后 `evolution` 属性交出同一个 `ABIEvolution`，宿主可以直接拿来做 CI 裁决（`hasBreakingChange`）或显示 warnings。

## 承重决策：事实与文本分工

**注解事实只来自 `ABIEvolution`**。`prepare(maximumConcurrentPreparations:)` 索引各版本 → 冻结 snapshot → `ABIEvolutionBuilder` 建 lineage 矩阵；渲染期经 `EvolutionAnnotationIndex` 按键查询。**查不到即是「全程在场、从未变化」的裁决**：`ABIEvolution` 只物化有变化的 lineage，以及有版本看不见它的 lineage，查不到就渲染为无注解。唯一的例外是随类型一起看不见的扩展：它没有自己的 lineage，注解取自它扩展的类型。策略自己绝不重推事件，所以注解接口、lineage 报告、JSON 三个视图永不打架。

**渲染文本来自活模型**。每个声明由最后携带它的版本的 printer 渲染；modified 成员只显示最新一代，旧形态进注解短语 `modified in 26.0: old → new`，箭头两侧相同则塌回裸短语。header 解析是「最新可渲染」：从新到旧找第一个渲染成功的版本，每次失败都在该版本自己的 dispatcher 上派发，全部失败才整体丢弃，这是 diff 的整体丢弃规则推广到 N 侧。结构走查本身由 [`InterfaceUnionWalker`](InterfaceUnionWalker.md) 负责，`SwiftEvolutionInterfaceRenderer` 是它的 evolution 策略。

## 并行准备

各版本**并行**索引，窗口默认取核数，传 `1` 即旧的串行顺序（最旧的先），小于 1 按 1 算（提案 [0019](../../../Evolutions/0019-large-stack-executor-and-cross-version-parallelism.md)，大栈执行器与跨版本并行）。可以并行是因为各版本是不同文件、缓存按各自的 UUID 键控、描述符读取经内存映射，版本之间不共享可变状态；三份归档 SwiftUI cache 并行准备实测约是串行的两倍。窗口再大也没用：一次准备占住它的线程，执行器每个类别的 worker 数就是核数。结果与窗口无关，只有事件的到达顺序会在并行版本之间交错；由 `parallelPreparationMatchesSerialPreparation` 钉住。整段跑在 `LargeStackTaskExecution.run` 里，各版本的子任务继承执行器偏好。

每个版本可以挂专属的事件 handler：`eventHandlersPerVersion` 给每个版本（序号与标签）另建一组，CLI 借它给每个版本挂一个 `ConsoleEventHandler(label:)`，并行版本的诊断才分得清。handler 的调用由 dispatcher 在进程内串行化，共享的 handler 不会被并发调用。

## 公开面：两个类型

- **`AnySwiftEvolutionInterfaceBuilder`** 是类型擦除的主力，版本数是运行时的值，CLI 与让用户自选版本的宿主都走它。三个构造器：同构数组 `init(versions:labels:…)`、异构 pack `init(versions: repeat each Reader, labels:…)`、一组 image 的 `init(imageGroups:labels:…)`（见下文）。pack 在*函数*位不需要可用性门槛，所以异构构造器全平台可用。
- **`SwiftEvolutionInterfaceBuilder<each MachO>`** 是 pack 泛型 façade，给编译期就知道版本列表的调用方。类型位的 pack 需要 Swift 5.9 运行时，所以标 `@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, *)`。构造即擦除成 `erased`，只有一条渲染管线，行为逐字节一致，由 `packGenericFacadeMatchesTheErasedBuilder` 钉住。

两个类型并存的直接原因：pack 的元数在编译期固定，原理上服务不了运行时选版本；工具链也还不支持 `repeat each MachO == Element` 这种同元素约束，所以运行时 N 的数组构造器落不到 pack 类上（提案 [0013](../../../Evolutions/0013-swift-evolution-interface-builder.md) 决策日志 2026-08-26 一条）。

## 格式层：`EvolutionMarking`

`EvolutionMarking`（加 `EvolutionContainerAssembler`）把 `[[EvolutionLine]]` 变成最终文本：

- legend 头两行：轴，加 bitmap 位置对照。
- 注解列按块对齐，上限 72 列，超限换行缩一级。
- 锚点规则：成员注解锚**首行**（attribute 内联；computed property 的注解不能沉到 accessor 块的闭括号）；容器 header 锚**末行**（带 `{` 的那行）。
- 末尾的 warnings 段照 `ABIEvolutionReporter` 的措辞。

它与 `DiffMarking` 故意不合并：diff 的 marker 按行，evolution 的注解按 unit 锚定，是真正不同的语义；只复用 `DiffMarking.splitIntoLines`。

## 真 `@available` 属性

提案 [0060](../../../Evolutions/0060-evolution-interface-available-annotations.md)。两个 builder 都有 `availabilityAnnotationPlatform: String?`，默认 `nil` 表示关闭，输出与没有这项功能时逐字节相同。设了平台名之后，生命周期能**完整**写成一个属性的声明，上方多一行 `@available(<平台>, introduced: …, obsoleted: …)`：成员按自己的缩进放在声明行上方，容器放在 header 上方。

「能完整写成」要三条同时成立：

1. presence bitmap 只有一段连续的在场区间（`○ᵃ●ᵇ○ᶜ`；消失后又回来的 `●○●` 不行）。
2. 涉及的版本标签都能解析成 1–3 段的数字版本。
3. 至少有一个边界落在轴内（从第一个版本起就在场的声明没有「引入」这个事实）。

modified 事件在 `@available` 里没有对应写法，不进属性。有一条不满足就不发属性，bitmap 注释无论如何都承载完整事实。设了平台时 legend 多出第三行，说明 `introduced:` 指轴上第一个带有该声明的版本，不一定是真正引入它的系统版本。属性有意做成**补充**而不是替代：提案 [0013](../../../Evolutions/0013-swift-evolution-interface-builder.md) 否决的是用伪 `@available` **取代**注解格式。平台名从哪来（`--emit-available` 从每个输入的 `LC_BUILD_VERSION` 推断）是 SwiftSectionKit 的事，见 [SwiftSectionKit.md](../SwiftSectionKit.md)。

## 看不见的版本

提案 [0081](../../../Evolutions/0081-evolution-unobservable-presence.md)。镜像没有 local Swift 符号的版本（macOS 13.0–14.8 的 SwiftUI）看不到只靠非导出符号才出现的成员。规则本身在 SwiftDiffing（见 [ABIEvolutionDesign.md](../../ABIEvolutionDesign.md) 第六批），这里只负责画：

- 这类位置在 bitmap 里画 `◍`（看不见，但前后观测到的版本都有它，推断存在）或 `◌`（看不见、不作推断）。
- 跨过这类版本的变化写成 `removed between 12.7 and 15.0`；推断存在的区段另写 `inferred present in 13.0–14.8`；挨着轴端或两侧观测不同、又没有事件覆盖的区段写 `not observable in 13.0`；两侧都不在的区段只画 `◌`、不写短语。所有短语按轴的顺序排列。
- legend 多一行，列出这些版本和两个符号的含义。
- 看不见的区段挨着轴端或两侧观测不同时边界不确定，不发 `@available`；两侧都在按在场算，两侧都不在按不在算。
- 只因容器看不见而看不见的成员不单独标注，由容器的注解交代，与增删容器的成员一样；只在两侧都不在的区段看不见、又没有事件的成员也不标注。

事实同样只来自 `ABIEvolution`：这类 lineage 即使没有事件也会被物化（带 `presenceStates`），所以「查不到 = 全程在场、从未变化」的裁决仍然成立（扩展因为类型看不见而看不见时，查的是类型的 lineage）。SwiftSectionKit 着色用的 `InterfaceAnnotationStyle.lineKinds` 认 `… between` 短语，只标看不见版本的注释算 plain。

## 一个版本由一组 image 组成

提案 [0082](../../../Evolutions/0082-image-group-evolution.md)。`init(…, imageGroups:labels:…)` 收每个版本的 `SwiftEvolutionInterfaceImage` 列表（image 在轴上的名字加 reader），主 image 在前（SwiftUI 与 SwiftUICore）。

- 注解多一种短语 `moved in 15.0: SwiftUI → SwiftUICore`，与其他短语按版本顺序用 ` · ` 连接，同一版本里排在事件之后；只有搬家的声明也带注解。
- legend 在 bitmap 位置那行之后列出 `// Image group:` 与每个 image 的在场 bitmap，放在 `@available` 说明之前。
- 搬家不影响 `@available` 的判断。
- 组内的路由（每个定义由索引它的 image 渲染、普通 extension 并回类型体）在 [`InterfaceUnionWalker`](InterfaceUnionWalker.md#版本抽象缝interfaceversionrendering)；合并、并回与搬家的规则在 SwiftDiffing（见 [ABIEvolutionDesign.md](../../ABIEvolutionDesign.md) 第七批）。

## 结构化流

`@_spi(Support) annotatedBlocks()` 交出 `[[EvolutionLine]]`，宿主可以自己着色、折叠，是 diff 一侧 `annotatedDiffBlocks()` 的对应物。`EvolutionAnnotation` 是纯数据：presence bitmap 加 `LineageEvent` 列表；有看不见的版本时再加逐版本的 `presenceStates`，组内搬过家时再加 `imageMoves`；设了平台时流里也包含 `@available` 属性行。

## 限制

- 输入必须全是 binary：snapshot 没有可渲染的接口（SwiftSectionKit 在加载前就检查，见 [`MachOSource`](../SwiftSectionKit/MachOSource.md#snapshotsource)）。
- 协议的 `pwtslot:` 记录不渲染：它没有对应的声明，与 `diff --interface` 一致；变化仍见于 lineage 报告与 JSON。

## 测试

| 套件（`Tests/SwiftInterfaceTests/`） | 钉住什么 |
|---|---|
| `SwiftEvolutionInterfaceBuilderTests` | 整条管线；`parallelPreparationMatchesSerialPreparation`、`packGenericFacadeMatchesTheErasedBuilder` |
| `EvolutionMarkingTests` | legend、注解列对齐与换行、锚点、`@available` 的三个条件 |
| `UnobservablePresenceTests` | 看不见的版本的符号与短语 |
| `ImageGroupEvolutionTests` | 一组 image 的路由、搬家短语与 legend |

## 相关文档

- [SwiftInterface.md](../SwiftInterface.md)：所属模块的总结。
- [`ABIEvolutionBuilder`](../SwiftDiffing/ABIEvolutionBuilder.md)、[ABIEvolutionDesign.md](../../ABIEvolutionDesign.md)：注解事实的来源。
- [`InterfaceUnionWalker`](InterfaceUnionWalker.md)、[`SwiftDiffableInterfaceBuilder`](SwiftDiffableInterfaceBuilder.md)：共用的走查与每个版本的 builder。
- 提案 [0013](../../../Evolutions/0013-swift-evolution-interface-builder.md)、[0014](../../../Evolutions/0014-unify-interface-renderers.md)。
