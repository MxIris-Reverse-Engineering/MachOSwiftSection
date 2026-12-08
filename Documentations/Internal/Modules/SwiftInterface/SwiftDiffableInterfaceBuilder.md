# `SwiftDiffableInterfaceBuilder`

> 类型参考文档（type reference），属于 [SwiftInterface 模块](../SwiftInterface.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftInterface/SwiftDiffableInterfaceBuilder.swift`；两侧 diff 渲染的 `SwiftDiffableInterfaceRenderer.swift`（含 `DiffUnionStrategy`）、`DiffMarking.swift`（含 `DiffMarker` / `DiffLine`）、`DiffContainerAssembler.swift`、`DiffFormat.swift`、`UnifiedDiffFormatter.swift`、`SwiftDeclarationPrinter+DiffRendering.swift`。

## 它是什么

`SwiftDiffableInterfaceBuilder<MachO: MachOFieldLayoutRenderable>` 是 [`SwiftInterfaceBuilder`](SwiftInterfaceBuilder.md) 的 ABI-diff 对应物：索引一个 binary 之后不打印，而是**冻结**成 `SwiftDiffing` 比较用的 `ABIModule` / `ABISnapshot`。它有两个用途：

- **纯数据路径的输入生产者**：`swift-section diff` / `snapshot` / `evolution` 的 change list、JSON、lineage 报告都从它的 `abiModule()` / `snapshot()` 起步（SwiftSectionKit 的 `ABISnapshotLoading`）。
- **两侧 diff 渲染的每一侧**：两个 builder 交给 `SwiftDiffableInterfaceRenderer`，产出整份接口逐行标 `+` / `-` / ` ` 的 `swift-section diff --interface`。

渲染路径和纯数据路径吃的是同一份冻结事实，这是两边永不打架的根基。evolution 也用它：[`AnySwiftEvolutionInterfaceBuilder`](AnySwiftEvolutionInterfaceBuilder.md) 每个版本建一个。

## 用法

```swift
let oldBuilder = SwiftDiffableInterfaceBuilder(eventHandlers: oldHandlers, in: oldMachOFile)
let newBuilder = SwiftDiffableInterfaceBuilder(eventHandlers: newHandlers, in: newMachOFile)
try await oldBuilder.prepare()
try await newBuilder.prepare()

// The data path.
let diff = ABIDiffer().diff(old: oldBuilder.abiModule(), new: newBuilder.abiModule())

// The rendered path.
let renderer = SwiftDiffableInterfaceRenderer(old: oldBuilder, new: newBuilder)
let annotatedInterface = await renderer.printAnnotatedInterface(format: .unified())
```

数据流：`SwiftDiffableInterfaceBuilder` ×2（`prepare`）→ `SwiftDiffableInterfaceRenderer`（包成 `[old, new]` 两元素轴）→ [`InterfaceUnionWalker`](InterfaceUnionWalker.md) + `DiffUnionStrategy` → 分类流 `[[DiffLine]]` → `DiffFormat` → 最终文本。

## 冻结：`prepare()`、`abiModule()`、`snapshot()`

**`prepare()` 必须自己驱动逐定义的 `index(in:)`**：成员索引平时由 printer 在第一次打印时惰性触发，differ 不打印，没人替它触发。所以它在 `indexer.prepare()` 之后对全部类型、协议与四桶 extension 逐个调 `index(in:)`（幂等，重入安全）；全局声明在 `indexer.prepare()` 里已经建完。整段跑在 `LargeStackTaskExecution.run` 里，逐定义索引是一次 diff 的大头，这样每个符号的 demangle 都在当前线程上完成。

`abiModule()` 是 indexer 属性的纯投影，另带两件来自符号索引的事实（提案 [0081](../../../Evolutions/0081-evolution-unobservable-presence.md)，看不见的版本）：镜像有没有 local Swift 符号（符号索引不可用时当作有，不声称镜像被剥过），以及成员是否导出的裁决。`snapshot()` 直通 `Codable` 快照，用来存基线、离线 diff。

## 两侧渲染：`SwiftDiffableInterfaceRenderer` 与 `DiffUnionStrategy`

`SwiftDiffableInterfaceRenderer<OldMachO, NewMachO>` 对两侧分别泛型，因为两个 binary 可以是不同的 reader（独立 dylib 对 dyld cache 里的镜像）；泛型在构造时就被擦除成两个 `InterfaceVersionUnit`，只剩类型检查上的意义。两个入口 `printAnnotatedInterface(format:)` 与 `@_spi(Support) annotatedDiffBlocks()` 都跑在大栈执行器上。渲染面是**全部**声明：public、package、internal、private 都印，private 判别符保留。

`DiffUnionStrategy` 是 walker 的两侧呈现策略：

- **三路成员发射**：unchanged 发新侧的 ` ` 行；added / removed 发单侧；modified 发 `-` 旧行加 `+` 新行。
- **同文塌缩**：payload 键（remangle）变了但两侧渲染逐字节相同（symbolic reference、被 `.default` 打印抹掉的私有判别符）时塌成一条上下文行；change list 里仍记录键变。
- **header 走 `HeaderOutcome` 三态**：absent / rendered / failed，**不是** `SemanticString?`。「本侧没有这个声明」和「有但渲染失败」曾被同一个值表示，混同的后果是空 header 顶着成员出场。两侧**总是都尝试**，单侧失败由另一侧顶替站位，失败在失败侧自己的 dispatcher 上派发。只有一侧失败、另一侧缺席或也失败时，没有可印的头，整个声明丢弃。

## 分类流与格式层

renderer 永不把 `+` / `-` 符号烤进文本，只产 `[[DiffLine]]`：外层是顶层声明块，内层是一块的行；每行是 marker、不含换行的裸单行内容与 `indentLevel`。`annotatedDiffBlocks()` 把它直接交给宿主（RuntimeViewer 自己着色、折叠）。

**`DiffFormat` 是唯一的符号化缝**：

| 格式 | 输出 |
|---|---|
| `inline`（默认） | git-diff 风格：marker 占第 0 列，再一格 gutter，内容从第 2 列起 |
| `markdownFenced` | ```` ```diff ```` 围栏，围栏长度随内容里最长的反引号串自适应 |
| `unified(contextLines:oldLabel:newLabel:)` | 真 unified diff，`git apply` 可消费，gutter 为空；`contextLines` 默认 3，`nil` 保留全部 |
| `perLine(…)` | 最小扩展点：逐行决定怎么拼 |

`UnifiedDiffFormatter` 独立成文件，负责行号与 hunk 分组。

**`DiffMarking` / `DiffContainerAssembler`** 是纯函数格式工具：

- `markLines`（急切拼成一串）与 `markedLines`（结构化）共享同一条逐行规则，防两路漂移；`splitIntoLines` 故意开 internal 给 evolution 的 `EvolutionMarking` 复用。
- assembler 管容器组装：added / removed 容器整体带 marker；共有容器 header 真变了才 `-` / `+` 成对，否则不变；空 body 内联成 ` {}`，没有单独的闭括号行。

**`SwiftDeclarationPrinter+DiffRendering`** 是 diff 专用的 `package` 打印入口：不带 body 的 type / protocol header，以及独立的 `deinit` / `associatedtype` 行。放在本模块而不是 `SwiftPrinting` 是刻意的，只服务 diff 路径的帮手不该混在共享渲染原语旁边；但 header 渲染要与 `printTypeDefinition` / `printProtocolDefinition` 的 header 部分**保持同步**（源码注释里有 keep-in-sync 标记）。evolution 路径也经 `InterfaceVersionUnit` 用这几个入口。

## 契约与陷阱

- 不打印就要自己调 `index(in:)`；直接拿 indexer 冻结、跳过 `prepare()` 的调用方会得到没有成员的 `ABIModule`。
- 格式化只发生在 `DiffFormat`；要换呈现，写一个新的 `DiffFormat`，不要在 renderer 里拼符号。
- header 失败要在失败侧自己的 dispatcher 上报，不要吞掉；`HeaderOutcome` 不要退化回 optional。
- 改了单版本 header 的渲染，同步检查 `+DiffRendering` 的 header 入口。

## 测试

| 套件（`Tests/SwiftInterfaceTests/`） | 钉住什么 |
|---|---|
| `DiffFormatTests` | 各格式的列位、围栏长度、unified hunk |
| `DiffMarkingTests` | 两条标记路径共用一条逐行规则 |
| `DiffContainerAssemblerTests` | 容器的 marker、header 成对、空 body 内联 |
| `DiffRendererHeaderFailureTests` | 单侧 header 失败由另一侧顶替、失败派发到失败侧 |
| `DiffMemberIndentationTests` | 成员在 level 0 渲染、accessor 块不双重缩进 |

SwiftSectionKit 一侧的 `ABIRequestTests` 端到端跑 `diff` / `snapshot` 的各种报告。

## 相关文档

- [SwiftInterface.md](../SwiftInterface.md)：所属模块的总结。
- [`InterfaceUnionWalker`](InterfaceUnionWalker.md)：两侧渲染下面的结构走查。
- [`ABIDiffer`](../SwiftDiffing/ABIDiffer.md)、[`ABISnapshotDocument`](../SwiftDiffing/ABISnapshotDocument.md)、[ABIDiffDesignAndLimitations.md](../../ABIDiffDesignAndLimitations.md)：冻结之后的比较。
- [DiffableInterfacePlan.md](../../DiffableInterfacePlan.md)：diff 接口的原始实现计划（历史文档，统一之前的形态）。
