# `InterfaceUnionWalker`

> 类型参考文档（type reference），属于 [SwiftInterface 模块](../SwiftInterface.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftInterface/InterfaceUnionWalker.swift`、`InterfaceVersionRendering.swift`。

## 它是什么

`InterfaceUnionWalker<Strategy: InterfaceUnionEmitting>` 是 diff 与 evolution 两条比较渲染路径的公共结构核心：N 个版本进，按块分组的行出。两版本 diff（[`SwiftDiffableInterfaceBuilder`](SwiftDiffableInterfaceBuilder.md) 与它的 renderer）把轴设成 `[old, new]`，N 版本 evolution（[`AnySwiftEvolutionInterfaceBuilder`](AnySwiftEvolutionInterfaceBuilder.md)）把轴设成全部版本，两者只在「呈现策略」上分叉。统一来自提案 [0014](../../../Evolutions/0014-unify-interface-renderers.md)（两个比较渲染器合用一套结构走查）。它是 `internal` 的，宿主看不到，只经两条路径的公开入口间接使用。

## 结构归 walker，呈现归策略

分工是这个类型的全部要点。

**`InterfaceUnionWalker` 拥有结构**：

- **匹配**：N 个版本按 `ABIKey` 匹配，键的构造与 `ABIDiffer` 冻结进 snapshot 的是同一套，所以渲染视图与数据视图的匹配永远一致。
- **并集排序**：最新版本的声明顺序做脊柱，最新版本里没有的声明按「最后携带它的版本」的顺序追加（从新往旧扫）；两版本轴上就退化成「新侧顺序在前，只在旧侧的按旧侧顺序追加」。
- **每版本键 first-wins**，与 `ABIDiffer.keyed` 一致，**含发射**：同键后来者不会被发射第二次。
- **extension 容器**：extension 桶按 `ABIDiffer.extensionContainerKey` 拆成每个 (target, protocol, where, retroactive) 一个容器（`ExtensionUnionContainer`），与 `ABIDiffer.extensionContainerSnapshots` 同一粒度、同一个键。
- **成员**：经 `UnionRenderableMember` 构造，identity 键与 payload 键取自 differ 冻结的同一 `MemberRecord` 投影，这正是成员与它的 diff 裁决或 lineage 接上的地方；类别调度走 `MemberCategory.allCases`，与打印器的类别顺序一致，也不会悄悄漏掉一个类别。
- **顶层块顺序**：全局变量、全局函数（每个全局成员自成一块）→ 根类型 → 根协议 → 四个 extension 桶。空块丢弃。特化变体、Swift 声明的 `@objc` 协议与 category 遵循不在其中，它们只出现在单版本接口里。
- **类型体组装顺序**镜像 `printTypeDefinition`：嵌套类型、嵌套协议、存储字段或枚举 case、各成员类别、`deinit`。只有一处不同：单版本 interface 里 class 的 vtable 成员按槽号排在最前（提案 [0054](../../../Evolutions/0054-interface-descriptor-only-vtable-members.md)），多版本渲染没有统一的槽号顺序可依（各版本的 vtable 可能不同），仍全按类别。协议体是 associated type 加各成员类别。

**`InterfaceUnionEmitting` 策略拥有呈现**，五个定制点：

| 定制点 | 做什么 |
|---|---|
| `resolveTypeHeader` / `resolveProtocolHeader` | 从各版本的元素解析出容器头；返回 `nil` 则整个声明连体丢弃，因为没有 header 行的成员与括号不是合法 Swift。返回 `nil` 之前每个失败都必须已经作为事件派发 |
| `resolveExtensionHeader` | 包装预先拼好的 extension 头（extension 头取自容器的代表定义，不会失败） |
| `memberUnits` | 一个匹配上的成员发出零到多个 unit；diff 把 modified 发成两个（旧 `-`、新 `+`），evolution 至多一个 |
| `assembleContainer` | 用解析好的头与已经发出的 body unit 组装成一个扁平行列表 |

真正双侧的语义（diff 的 `HeaderOutcome` 配对）留在 diff 策略，注解锚定留在 evolution 策略，**绝不上提进 walker**。header 先解析：没有一个版本能渲染出头时，body 根本不算。

## 版本抽象缝：`InterfaceVersionRendering`

walker 不认识 `MachO`，它面对的是 `any InterfaceVersionRendering`。reader 泛型在这里擦除且无损：walker 对 printer 的全部消费就是「把这个成员渲染成 `SemanticString`」，没有任何 `MachO` 类型的值跨过这道缝。

- **`InterfaceVersionUnit`**：一个版本 = 一个 `SwiftDiffableInterfaceBuilder` + 一个共享其事件 dispatcher 的 printer。dispatcher 共享是修过的坑：裸 `.init(in:)` 的 printer 没有 sink，diff 路径曾整条静默吞掉失败；现在宿主传给 builder 的 handler 也覆盖打印。
- **`InterfaceVersionGroupUnit`**：一个版本由一组 image 组成时（提案 [0082](../../../Evolutions/0082-image-group-evolution.md)，SwiftUI 与 SwiftUICore 这样被拆开的模块），缝后面是每个 image 一个 `InterfaceVersionUnit`，模型是各 image 的声明合在一起。三处要按 image 路由：
  - walker 渲染一个定义之前先用 `renderingUnit(for:)` 取索引它的那个 image 的单元，成员跟着所属定义走。打印器从建它的那个 image 读事实，用错 image 会丢属性、地址与 opaque 解析。
  - 全局声明经 `globalRenderingUnits` 按 image 逐个列。
  - 一个 image 在另一个 image 定义的类型上声明的普通 extension（没有协议、没有 `where`）不进 extension 桶，经 `foldedExtensionDefinitions(of:)` 在类型体里渲染，判据与 SwiftDiffing 的并回一致。

  单 image 的单元对这三处都回答「自己」或空，diff 路径的输出不受影响。

## 成员一律在 printer level 0 渲染

变量与下标的 printer 会按 `level` **绝对**烘焙 accessor 块内部的缩进（accessor 是 `(level+1)*4`，闭括号是 `level*4`），而两个格式层又按 unit 的缩进层级给每一行自缩进；用真实 level 渲染会让 `get` / `}` 缩进两次。diff 路径在统一前正带着这个缺陷，现在由 `DiffMemberIndentationTests` 钉住。函数与字段忽略这个参数。

## 契约与陷阱

- 匹配键只用 `ABIDiffer` 的那一套（`ABIKey.makeUnwrappingType`、`extensionContainerKey`、`MemberRecord` 投影），不要另造：渲染视图和 change list / lineage 报告靠同一个键才不打架。
- 策略专属的语义留在策略里，walker 只管结构。
- 新增成员类别加在 `MemberCategory` 上，walker 自动走到。
- 组成员渲染要走 `renderingUnit(for:)`，不要直接用版本的第一个 image。

## 测试

| 套件（`Tests/SwiftInterfaceTests/`） | 钉住什么 |
|---|---|
| `DiffMemberIndentationTests` | 成员在 level 0 渲染，accessor 块不双重缩进 |
| `DiffRendererHeaderFailureTests` | header 失败时整个声明丢弃、失败作为事件派发 |
| `ImageGroupEvolutionTests` | 一组 image 的路由、并回与搬家 |
| `SwiftEvolutionInterfaceBuilderTests` | evolution 路径整体，经 walker |

## 相关文档

- [SwiftInterface.md](../SwiftInterface.md)：所属模块的总结。
- [`SwiftDiffableInterfaceBuilder`](SwiftDiffableInterfaceBuilder.md)、[`AnySwiftEvolutionInterfaceBuilder`](AnySwiftEvolutionInterfaceBuilder.md)：两个策略所在的路径。
- [`ABIDiffer`](../SwiftDiffing/ABIDiffer.md)、[ABIDiffDesignAndLimitations.md](../../ABIDiffDesignAndLimitations.md)：键方案。
- 提案 [0014](../../../Evolutions/0014-unify-interface-renderers.md)；[DiffableInterfacePlan.md](../../DiffableInterfacePlan.md) 是统一之前 diff 接口的原始实现计划（历史文档）。
