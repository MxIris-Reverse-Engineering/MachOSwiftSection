# SwiftLayout 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftLayout/`](SwiftLayout/) 目录下。

## 模块定位

SwiftLayout 是**静态聚合布局引擎**：不加载进程、不调用 metadata accessor，直接从 Mach-O 文件算出 struct / class 的存储属性偏移与类型的整体布局（size / stride / alignment / extra inhabitants / bitwise-takable）。它是离线 ABI 分析路径的底座：`swift-section dump` 和 `interface` 读文件（而非进程内镜像）时，字段偏移注释、type layout 注释、enum layout 注释全部由它算出来。

它在模块图里是 `SwiftObjCInterop`、`SwiftInspection` 与 `MachOSwiftSection` 的**平级消费者**（另加 `MachOObjCSection` 用于取 Objective-C 祖先类的实例尺寸），上游是 `SwiftDeclarationRendering` 的 [`FieldLayoutRenderer`](SwiftDeclarationRendering/FieldLayoutRenderer.md)。同一个 renderer 按 reader 分叉：`MachOImage` 路径读进程内活的 metadata，`MachOFile` 路径走本模块静态计算，两条腿产出同一套注释。

**能力边界一句话**：凡是二进制里带着的事实，它都能算；凡是需要泛型实参而二进制没记的，它诚实降级成 `FieldResolution.unknown(<原因>)`，绝不编一个看起来合理的偏移出来。

## 从哪读起

1. 读 [`StaticLayoutCalculator`](SwiftLayout/StaticLayoutCalculator.md) 的「入口一览」与「逐字段降级」：`fieldLayout(of:)` → `accumulateFieldLayout` 是整个引擎的主干，每个字段在这里成败。
2. 一个字段的类型怎么算，看 [`StaticTypeLayoutResolver`](SwiftLayout/StaticTypeLayoutResolver.md) 的 `layout(forTypeNode:in:)` 分派表；加一种能算的类型、修一个叶子的数值都在这里。
3. 类型在哪个镜像、跨镜像查找为什么这么慢或这么快，看 [`ImageUniverse`](SwiftLayout/ImageUniverse.md)。写测试照 `Tests/SwiftLayoutTests/StaticLayoutVsRuntimeTests.swift`：同一个 fixture 类型静态算一遍、读活的 metadata 一遍，逐字段比。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 入口与累加 | `StaticLayoutCalculator`、`AggregateFieldLayout`、`LayoutResolutionError`、`BasicLayout` | 四个层次的请求共用一条按字段推进、逐字段降级的路径 |
| 递归求解 | `StaticTypeLayoutResolver`、`StaticTypeLayout` | mangled name → 整体布局，按 `Node.Kind` 分派，带记忆化与环路保护 |
| 已知布局表 | `KnownLayoutTable`、`BuiltinTypeLayoutIndex` | 标准库的冻结布局，与镜像 `__swift5_builtin` 段里编译器内嵌的整体布局 |
| 各类型形态的桥接 | `EnumLayoutBridge`、`ExistentialLayoutBridge`、`DependentMemberTypeBridge` | enum、existential 容器、实例化后剩下的关联类型 |
| extra inhabitant 的字节 | `ExtraInhabitantBridge`、`ExtraInhabitantRun`、`FixedBytePattern`、`StaticLayoutCalculator+OptionalLayout` | 与布局求解器各走一遍、只对个数；`nil` 与 empty case 是哪几个字节 |
| 泛型实参环境 | `GenericArgumentEnvironment`、`ClassBoundGenericParameterAnalysis` | 有实参时代换；没有实参时从 requirement signature 挖出钉死的事实 |
| Objective-C 互操作 | `ObjCClassIndex`、`ObjCProtocolIndex`、`SwiftClassInstanceStartIndex` | ObjC 祖先的实例尺寸与 ivar 滑移，Swift 声明的 `@objc` 协议 |
| 镜像查找面 | `ImageUniverse`、`ImageUniverse+DependencyClosure`、`ImageUniverse+AssociatedTypeWitnessProjection`、`ImageReference`、`LazilyBuiltIndex`、`SharedCacheEvictionGroup+SwiftLayout` | 四种查找按镜像惰性折叠，每镜像的七张表跨 universe 共用 |
| 命名与嵌套展开 | `LayoutTypeNaming`、`NestedFieldOffsetTree` | 带 private discriminator 的索引键；字段往下展开的偏移树 |

## 重要类型

- [`StaticLayoutCalculator`](SwiftLayout/StaticLayoutCalculator.md)：唯一的公开入口。字段布局、整体布局、enum 投影、嵌套展开树，以及按 `GenericArgumentBinding` 绑定全部层的离线特化入口；C 导入 struct 与 builtin 记录的交叉校验也在这里。
- [`StaticTypeLayoutResolver`](SwiftLayout/StaticTypeLayoutResolver.md)：内部的递归求解器。分派表、叶子的 extra inhabitant 数、builtin 段、raw layout、`Builtin.Borrow`、三个桥接。
- [`ImageUniverse`](SwiftLayout/ImageUniverse.md)：四个解析 seam 的统一查找面，单镜像或依赖闭包；带 `ImageReference` 的每镜像索引、索引键的判别符规则、ObjC 祖先与 `@objc` 协议、关联类型 witness 投影。

## 关键契约

- **降级是产品的一部分，不是失败**：每个字段带可判读的原因独立降级，新情形加原因枚举，不要静默成 0（[逐字段降级](SwiftLayout/StaticLayoutCalculator.md#逐字段降级)）。
- **实参永远赢过推断**：签名挖出来的 same-type 约束、类约束参数只是无实参时的兜底（[泛型实参从哪来](SwiftLayout/StaticLayoutCalculator.md#泛型实参从哪来)）。
- **extra inhabitant 的字节只在个数对得上时才答**：加一种新类型要在 `ExtraInhabitantBridge` 加规则，并在 `ExtraInhabitantFixture` 加一个形状，由 value witness 与 `nil` 字面量两份真值核对（[RuntimeEnumCaseProjection.md](../RuntimeEnumCaseProjection.md) 第 4 节）。
- **官方离线实现不是标准答案**：跟运行时对不上时以活的 value witness table 为准，不以 RemoteInspection 的 `TypeLowering.cpp` 为准（[契约](SwiftLayout/StaticTypeLayoutResolver.md#契约)）。
- **索引的键带 private discriminator**：一律经 `LayoutTypeNaming` 取名，剥过符号仍重名的报 `.ambiguousTypeName`（[键带 private discriminator](SwiftLayout/ImageUniverse.md#键带-private-discriminator)）。
- **畸形二进制只降级，不崩溃**：加法带溢出检查，父类链、witness 递归、enum case 数都有上限（[畸形输入](SwiftLayout/StaticTypeLayoutResolver.md#畸形输入)）。
- **跨模块偏移按「这一次具体部署」算**：resilient 类的字段偏移是拿依赖的那个实际二进制算出来的，不是抽象的 ABI 契约。
- **嵌套展开树的类型名有两份，本模块只给事实**：不要在这里换 `typeName` 的拼写（[嵌套展开树](SwiftLayout/StaticLayoutCalculator.md#嵌套展开树)）。
- **流水线不加锁**：跨任务共用由持有者加锁（[线程](SwiftLayout/ImageUniverse.md#线程)）。

## 测试锚点

`Tests/SwiftLayoutTests/`。与运行时对账的是 `StaticLayoutVsRuntimeTests`（逐字段）与 `WholeTypeLayoutVsRuntimeTests`（整体五元组）；两张写死的表以二进制为准由 `StandardLibraryLeafLayoutTests` 钉住；extra inhabitant 的字节由 `ExtraInhabitantVsRuntimeTests`、`OptionalLayoutTests`、`StaticEnumCaseBytesTests` 与编译器、运行时对账；其余套件按类型分在三篇类型文档的「测试」一节。

## 相关文档

- [StaticLayoutEngine.md](../StaticLayoutEngine.md)：引擎主文档，各阶段的推导、精确数值、逐条与运行时对照的审计记录。
- [StaticLayoutDependencyClosure.md](../StaticLayoutDependencyClosure.md)：依赖闭包在布局解析里的用法。
- [StaticFieldOffsetComputation.md](../StaticFieldOffsetComputation.md)：静态字段偏移的最初设计。
- [GenericArgumentSubstitution.md](../GenericArgumentSubstitution.md)、[OfflineGenericSpecialization.md](../OfflineGenericSpecialization.md)：泛型实参代换与离线特化。
- [NestedFieldOffsetCycleGuard.md](../NestedFieldOffsetCycleGuard.md)：嵌套展开的环路保护。
- [EnumLayoutAuditFixes.md](../EnumLayoutAuditFixes.md)：枚举布局逐行审计（`SwiftInspection` 侧，本模块复用其计算器）。
- [FieldLayoutRendererReaderSpecialization.md](../FieldLayoutRendererReaderSpecialization.md)：渲染层如何按 reader 分叉消费本模块。
- MachOKitExtensions 的 [DependencyResolution.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/DependencyResolution.md)：依赖闭包本体（`MachODependencies` 自 0.25.0 起由 MachOKitExtensions 提供）。
