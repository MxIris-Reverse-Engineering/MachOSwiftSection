# `TargetGenericContext`

> 类型参考文档（type reference），属于 [MachOSwiftSection 模块](../MachOSwiftSection.md)，随代码维护。读者：维护者。
> 文件：`Sources/ABI/MachOSwiftSection/Models/Generic/GenericContext.swift`，以及同目录的 header、参数、需求、pack、value 各类型。

## 它是什么

flag 里带 `isGeneric` 的 context descriptor（类型、extension、匿名上下文、opaque type 都可能带）在定长部分之后，紧跟一段 generic context：header、参数列表、需求列表，以及按 flag 出现的 pack、条件 invertible protocol 和 value 参数。`TargetGenericContext<Header>` 是这段的读取结果，有两个别名：

```swift
public typealias GenericContext = TargetGenericContext<GenericContextDescriptorHeader>
public typealias TypeGenericContext = TargetGenericContext<TypeGenericContextDescriptorHeader>
```

两者只差 header：类型的 header（`TypeGenericContextDescriptorHeader`）在通用 header 前面多两个相对指针，指向实例化 cache 与默认实例化 pattern（`Generic/Pattern/` 里的类型）。`asGenericContext()` 把类型的版本转成通用版本，丢掉这两个指针。

它还顺带读出**父上下文**的 generic context，放在 `parentParameters` / `parentRequirements` / `parentTypePacks` / `parentValues` 里，最外层在前。

## 用法与生命周期

```swift
let context = machO.context

if let genericContext = try typeDescriptor.typeGenericContext(in: context) {
    let declaredHere = genericContext.currentParameters      // drops the inherited prefix
    let ownRequirements = genericContext.currentRequirements
    let trailingObjectsStart = typeDescriptor.offset + typeDescriptor.layoutSize + genericContext.size
}
```

入口是 descriptor 上的 `genericContext(in:)`（任何 `ContextDescriptorProtocol`）与 `typeGenericContext(in:)`（类型），flag 里没有 `isGeneric` 时都答 `nil`。也可以直接 `GenericContext(contextDescriptor:in:)`。`Struct` / `Enum` / `Class` 的初始化先读它，再用 `size` 跳到后面的 trailing objects，所以 `size` 算错会让整个类型后面的读取错位。

## 读取顺序

`init(contextDescriptor:in:)` 从 `contextDescriptor.offset + layoutSize` 开始，照运行时的 `TrailingGenericContextObjects` 顺序读：

1. header（`numParams`、`numRequirements`、`numKeyArguments`、`flags`）。
2. `numParams` 个 `GenericParamDescriptor`（每个 1 字节），之后对齐到 4。
3. `numRequirements` 个 `GenericRequirementDescriptor`。
4. `flags` 含 `hasTypePacks` 时：`GenericPackShapeHeader` 与 `numPacks` 个 `GenericPackShapeDescriptor`。
5. 含 `hasConditionalInvertedProtocols` 时：一个 `InvertibleProtocolSet`，再是**集合里每个置位各一个**的累计计数（`UInt16`），对齐到 4，然后是最后一个计数那么多条需求。计数不是一个数，是长度为置位个数的数组，只取最后一个。
6. 含 `hasValues` 时：`GenericValueHeader` 与 `numValues` 个 `GenericValueDescriptor`。

`size` 是读完后的位置减去起点。

## 父上下文与累计的列表

读完自己以后沿父链往上走，只看**类型和 extension** 两种父上下文、且只看 `isGeneric` 的：类型父上下文按 `TypeGenericContext` 读（它的 header 更长），extension 按通用的读。父上下文的 generic context 用私有的 `readingParents: false` 读，只取它自己声明的东西，不再往上走，所以整条链只走一遍。循环超过 `ContextDescriptorParentChain.maximumLength` 抛 `parentChainTooLong`。

编译器写出的 `parameters` 与 `requirements` 是**累计**的：嵌套类型的 descriptor 存的是作用域内可见的全部参数与需求，包括从外层继承来的（`GenMeta.cpp` 写的是完整的 canonical signature）。每个父上下文的列表也是它那一层的累计值。由此：

- `currentParameters` / `currentRequirements` / `currentTypePacks` / `currentValues` 只丢掉**最近一个**父上下文的个数（`parent….last?.count`）。用 `parentRequirements.flatMap { $0 }.count` 在两层以上的嵌套里会把继承的需求重复计数，悄悄丢掉本层新增的需求。
- `allParameters` / `allRequirements` 是父上下文各一项，本层有新增时再加一项。
- `uniqueCurrentRequirements(in:)` 按内容（参数的 mangled name、需求内容与 flag）去重，而不是按个数切；需求的排列与父上下文不一致时用它。

## `depth` 不是参数的层号

`depth` 是父链上**有 `isGeneric` 的类型或 extension 祖先**的个数，遍历快照仍记录它，但**不要拿它给参数命名或定位实参**。mangling 里的参数坐标 `(depth, index)` 只数**声明了参数**的上下文：`Outer<A>.Middle` 自己不声明参数，却带着 `isGeneric`（它继承了 `A`），所以在这里算一层，在 mangling 里不算；一个 extension 也可能一次带来几层参数。匿名上下文这里不看，而 opaque type 的父链上声明它的函数的匿名上下文会增加参数。

参数的层布局由 `SwiftInspection` 的 `GenericParameterDepthLayout` 给出（opaque type 走 `make(forOpaqueType:genericContext:in:)`），说明见 [OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md)「参数的层号（depth）只数声明了参数的上下文」。曾有八处读取按祖先个数或列表位置算层号：五处把 `Outer<A>.Middle.Inner<B>` 的 `B` 叫成 `A2`，而每个字段与需求读的都是 `A1`。

## 契约与陷阱

- 嵌套类型的 `parameters` 包含外层参数，判断「这个类型自己有几个参数」用 `currentParameters`。
- 本层新增的需求按最近一个父上下文的个数切，不要对父上下文求和。
- 需求的 kind 或 layout 认不得时，`GenericRequirementDescriptor` 不再停下进程：`content` 答 `nil`，`resolvedContent(in:)` 抛 `MachOSwiftSectionError.unknownGenericRequirement`。
- 一个 context descriptor 后面的 trailing objects 从 `offset + layoutSize + size` 开始，前提是先读了 generic context；没有 `isGeneric` 时 `size` 视作 0。

## 测试

| 套件（`Tests/MachOSwiftSectionTests/`） | 钉住什么 |
|---|---|
| `MetadataPredicateTests` 的三层嵌套用例 | `nestedThreeLevelParametersIsCumulative`、`nestedThreeLevelParentParametersAreCumulative`、`nestedThreeLevelCurrentRequirements`、`nestedThreeLevelFlatMapVersusLastDivergence`、`nestedThreeLevelUniqueCurrentRequirements`、`nestedThreeLevelAllEntriesPerLevel`：累计语义与 `current…` 的切法 |
| `MetadataPredicateTests` | `aTopLevelGenericStructHasOnlyItsOwnParametersAndRequirements`、`aParameterPackStructHasATypePackHeader`、`eachGenericRequirementHasTheKindItsDeclarationSays` |
| `InProcessContextReadingTests.aGenericContextReadInProcessMatchesTheFile` | 进程内读出的 generic context 与文件一致 |
| `MalformedDescriptorTests` | `aGenericRequirementOfAnUnknownKindHasNoContent`、`aLayoutRequirementOfAnUnknownLayoutHasNoContent`、`aPackShapeOfAnUnknownKindHasNoKind`、`aValueParameterOfAnUnknownTypeHasNoType` |
| `ABIModelSnapshotTests` 的 `contextDescriptors` 记录族 | 每个泛型 descriptor 的 generic context 全部成员，含 `depth` 与 `asGenericContext()` 后不变 |

层号本身由 `NestedParentArgumentAndObjCProtocolLayoutTests.parentChainArgumentsBindAtTheirDepths`（SwiftLayoutTests）等上层测试钉住。

## 相关文档

- [MachOSwiftSection.md](../MachOSwiftSection.md)：所属模块的总结。
- [ContextDescriptorWrapper.md](ContextDescriptorWrapper.md#trailing-objects-的读法)：generic context 是 trailing objects 的第一段。
- [OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md)、[GenericArgumentSubstitution.md](../../GenericArgumentSubstitution.md)：上层怎么用这些参数。
- 提案 [0069-offline-generic-specialization](../../../Evolutions/0069-offline-generic-specialization.md)。
