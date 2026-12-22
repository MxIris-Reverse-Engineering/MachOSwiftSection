# `ConformanceProvider`

> 类型参考文档（type reference），属于 [SwiftSpecialization 模块](../SwiftSpecialization.md)，随代码维护。读者：维护者。
> 文件：`Sources/Declaration/SwiftSpecialization/ConformanceProvider.swift`。

## 它是什么

`ConformanceProvider` 是 `GenericSpecializer` 读遵循事实的协议：哪些类型遵循某个协议、某个类型遵循哪些协议、某个类有哪些子类、它的直接父类是谁、某条遵循是不是带条件。候选列表和离线约束检查都只从这里取证据，所以 provider 知道多少，候选就有多少、离线检查能证明多少。

同一个文件里有四样东西：

- `ConformanceProvider` 协议，以及 `subclasses(of:)`、`superclassLink(of:)`、`isConditionalConformance(of:to:)` 三个保守的默认实现。
- `IndexerConformanceProvider<MachO>`：基于 `SwiftDeclarationIndexer` 的实现，`GenericSpecializer(indexer:)` 自动造的就是它。依赖 SPI 的 indexer，所以自己也是 `@_spi(Support)`。
- `CompositeConformanceProvider`：把多个 provider 合并成一个。
- `EmptyConformanceProvider`：什么都不知道，给测试或没有遵循信息时用。

## 用法与生命周期

```swift
// The usual way: the specializer builds an IndexerConformanceProvider itself.
let specializer = GenericSpecializer(indexer: preparedIndexer)

// A custom provider, combining several sources.
let provider = CompositeConformanceProvider(providers: [
    IndexerConformanceProvider(indexer: preparedIndexer),
    hostSuppliedProvider,
])
let customSpecializer = GenericSpecializer(
    machO: machOImage,
    conformanceProvider: provider,
    indexer: preparedIndexer
)
```

`IndexerConformanceProvider` 不复制 indexer 的数据，每次查询读 indexer 的 `all…` 聚合属性（`allConformingTypesByProtocolName`、`allConformingProtocolNamesByTypeName`、`allAllTypeDefinitions`、`allConformanceExtensionDefinitions`），所以它看到的是整棵 indexer 树：标准库、Foundation 里的遵循要靠 `addSubIndexer` 挂上来（[SwiftDeclarationIndexer](../SwiftIndexing/SwiftDeclarationIndexer.md#子-indexer-与-all-聚合)）。唯一自己缓存的是类层级，见下一节。

## 各个查询的语义

| 方法 | 回答 | 「不知道」怎么表达 |
|---|---|---|
| `types(conformingTo:)` / `conformances(of:)` / `doesType(_:conformTo:)` | 被索引镜像里记录的遵循 | 查不到就是空 / `false`，与「不遵循」不分 |
| `subclasses(of:)` | 基类本身（排第一）加全部直接与间接子类 | 空数组表示 provider 没有这个类的信息，**不是**「没有子类」；`findCandidates` 遇到空就不缩候选 |
| `superclassLink(of:)` | `.inherits(from:)`、`.root` 或 `.unknown` | `.unknown`：provider 不描述这个类，通常是 ObjC 类或没被索引的镜像里的类 |
| `isConditionalConformance(of:to:)` | 记录的遵循是否带条件（`Array: Hashable where Element: Hashable`） | 默认 `false`，按「记录即遵循」读 |

`isConditionalConformance` 在 `IndexerConformanceProvider` 里读的是 indexer 为这条遵循造的 conformance extension 上保存的遵循描述符：flags 里 `numConditionalRequirements` 大于 0 即带条件。遵循记录按类型的未绑定名字存，条件被丢掉了，所以离线检查遇到带条件的记录只给警告（[OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md#离线执行与约束检查)）。

`superclassLink` 是离线基类检查一步步往上走的链：走到基类通过，走到 `.root` 才算违反，碰到 `.unknown` 只给警告。曾经拿 `subclasses(of:)` 的子树当证据，ObjC 类（如 `NSOperation`）不在索引的类层级里，于是每个 Cocoa 类下面的 Swift 类都被判成违反，而运行时是接受的。

## 类层级缓存

`subclasses(of:)` 和 `superclassLink(of:)` 读同一份类层级：遍历 indexer 里每个 class 定义，读它的父类节点，一次建出「父类名 → 直接子类」和「类名 → 父类链接」两张表，存在私有的 `SubclassCache` 里，建一次用到底。

- **按打印名做 key，不按 `TypeName`。** 同一个类经两条来源 demangle（参数需求的右侧、子类的 `superclassType`），一边解析了 symbolic reference 一边没有时，两棵节点树哈希不同；打印名在两条路上一致。这和 indexer「一律按结构相等的名字做 key」的规矩相反，是有意的。
- **父类节点的 kind 写死 `.class`**，不用 `Node.typeKind`：后者取子树里第一个 nominal kind，把嵌在 struct 里的类标成 `.struct`。`superclassType` 只存在于 class 描述符上，所以写死是安全的。`GenericSpecializer.baseClassConstraintTypeName` 出于同样理由也写死。
- **建表先换到大栈，再拿锁。** 建表要给每个类 demangle 父类、打印两个名字；宿主（RuntimeViewer 从 actor 里）同步调用 specializer 时跑在 512 KB 的协作线程上，每次 demangle 都会单独跳一次大栈线程，而那时锁正被持有。所以未命中时先 `StackSafeExecutor.withLargeStack` 一次跳过去，在大栈上拿锁、建表；命中只短暂拿锁，不跳（[ReviewAdjudications A61](../../ReviewAdjudications.md) 列了同类的持锁 demangle）。
- **class wrapper 读不出来要报事件**：建表时为每个类构造一次 `Class` wrapper（父类引用可能在 trailing objects 里），失败就发 `renderingDegraded`（source 为 `.subclassMap`），只跳过这一个类。父类节点读不出来则静默跳过，那个类的链接保持 `.unknown`；父类节点为空记为 `.root`。

## `CompositeConformanceProvider` 的合并规则

列表类查询按 provider 顺序合并并去重；`doesType` 与 `isConditionalConformance` 任一 provider 说是就是；`typeDefinition(for:)` 与 `imagePath(for:)` 取第一个有答案的；`superclassLink` 取第一个不是 `.unknown` 的（一个类只在一个镜像里，至多一个 provider 知道它的父类）。

## 契约与陷阱

- **indexer 必须先 `prepare()` 完再交给 provider。** 类标着 `@unchecked Sendable`，但不防准备过程中的并发读。
- **候选和 witness table 都要子 indexer。** 只索引了目标镜像时，`Int`、`String` 这类标准库类型不在候选里，进程内路径也找不到 `Hashable` 的协议描述符来查 witness table。测试环境（`GenericSpecializationTestingEnvironment`）挂的是 Foundation 与 libswiftCore。
- **类层级只连得起 Swift 类。** ObjC 父类下面的 Swift 类不会出现在 `subclasses(of:)` 里，`baseClass` 候选列表因此可能漏掉它们，进程内与离线一样。
- **缓存建好就不再更新。** 第一次查询之后再给 indexer 挂子 indexer，类层级不会反映出来，和 indexer 自己的 `all…` 聚合缓存是同一类约束。
- 自写 provider 不实现三个可选方法也能工作，只是候选不按基类缩、离线检查证明不了基类与条件。

## 测试

| 套件（`Tests/SwiftSpecializationTests/`） | 钉住什么 |
|---|---|
| `ClassHierarchyBuildStackTests` | 类层级在大栈上建，不在协作线程上持锁跳栈 |
| `SubclassMapMaterializationFailureTests` | 一个类的 wrapper 读不出来时发事件，且只影响它自己那一项 |
| `OfflineConditionalConformanceTests` | 带条件的遵循不被当作证明 |
| `OfflineObjectiveCBaseClassTests` | 父类链经过 ObjC 中间类时不判违反基类需求，并能离线特化 |
| `GenericSpecializationTests` | `baseClassRequirementNarrowsCandidates` 钉住候选按基类及其子类缩小；同一节的 `baseClassPreflight…` 测试覆盖进程内预检 |

## 相关文档

- [SwiftSpecialization.md](../SwiftSpecialization.md)：所属模块的总结。
- [GenericSpecializer.md](GenericSpecializer.md)：候选与检查的使用方。
- [SwiftDeclarationIndexer.md](../SwiftIndexing/SwiftDeclarationIndexer.md)：子 indexer 与 `all…` 聚合。
- [OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md)：离线检查的分档。
