# `FieldLayoutRenderer`

> 类型参考文档（type reference），属于 [SwiftDeclarationRendering 模块](../SwiftDeclarationRendering.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftDeclarationRendering/FieldLayoutRenderer.swift`、`RuntimeFieldLayoutBackend.swift`、`StaticFieldLayoutBackend.swift`、`StaticFieldLayoutProvider.swift`、`NestedFieldOffsetLevel.swift`、`FieldLayoutRenderable+MachOReaderWrapper.swift`、`MultiPayloadEnumDescriptorCache.swift`。

## 它是什么

`FieldLayoutRenderer<MachO>` 生成一个 nominal type 的**由 metadata 推出的注释**：每个存储字段上方的 `// Field offset:`、`// Type Layout:` 和展开的嵌套偏移树，enum 上方的布局摘要与 spare bit，以及每个 case 的 payload 布局与 `/* Enum Layout */` 块。dump 的 `StructDumper` / `ClassDumper` / `EnumDumper` 和 interface 的 `SwiftDeclarationPrinter` 都用它，所以两条路径印出的这些注释是同一份代码出的。它是 `package` 的。

它本身只是一层外观（facade）：每个入口原样转给 `MachO` 对 `FieldLayoutRenderable` 的静态 witness。`MachOImage` 的 witness 读进程里的 live metadata（`RuntimeFieldLayoutBackend`），`MachOFile` 的 witness 经 SwiftLayout 离线计算（`StaticFieldLayoutBackend`）。为什么这样设计、正确性怎么验证的，见 [FieldLayoutRendererReaderSpecialization.md](../../FieldLayoutRendererReaderSpecialization.md)；本文只写结构和契约。

## 用法与生命周期

每渲染一个类型建一个，用完即弃。字段偏移向量只取一次，再逐字段要注释：

```swift
let fieldLayoutRenderer = FieldLayoutRenderer(
    type: .struct(structType),
    metadata: specializedMetadata,          // nil unless the caller has one
    genericArgumentBinding: binding,        // an offline specialization, or nil
    machO: machO,
    configuration: renderConfiguration
)
let fieldOffsets = fieldLayoutRenderer.fieldOffsets
for (index, record) in fieldRecords.enumerated() {
    let mangledTypeName = try record.mangledTypeName(in: machO.context)
    try await fieldLayoutRenderer.storedFieldComments(
        forFieldAtIndex: index,
        mangledTypeName: mangledTypeName,
        fieldOffsets: fieldOffsets
    )
    // ... the field declaration itself
}
```

enum 走另外三个入口：先 `enumLayout`（async，一次），再 `enumPrefixComments(enumLayout:)` 印在 case 之前，最后对每个 case 调 `enumCaseComments(forCaseAtIndex:mangledTypeName:enumLayout:)`。

`init` 里做两件只做一次的事：

- **metadata 从哪来。** 调用方给了就用（特化定义的 metadata）；泛型类型不给就是 `nil`；非泛型类型在 `autoResolveAccessorMetadata` 为 `true`（默认，interface 用）时经 metadata accessor 解析，只有进程内能成功。dump 的 dumper 传 `false`：dump 的约定是「没有 metadata 上下文就没有偏移」，不能替它自动补。
- **离线的聚合布局。** `MachO.precomputedStaticAggregateFieldLayout(...)` 只对 `MachOFile`、只在至少一个布局开关产出内容且配置里有 provider 时，算出整张 `AggregateFieldLayout`（每个字段的偏移和类型布局）；有 `genericArgumentBinding` 时算的是那份实例化。enum 没有字段偏移向量，返回 `nil`，它的布局在 `enumLayout` 里惰性算。

## 两个后端

### 读者选择：`FieldLayoutRenderable`

`FieldLayoutRenderable` 只有七个静态 witness（一个造 provider、一个预算聚合布局、五个渲染），**不**继承 `MachOSwiftSectionRepresentableWithCache`：会渲染字段注释和能读 Swift section 是两种能力，需要两样的地方写组合 `MachOFieldLayoutRenderable`（提案 [0038](../../../Evolutions/0038-field-layout-renderable-decoupling.md)）。witness 吃 `FieldLayoutRenderState` 而不是 `FieldLayoutRenderer<Self>`：`MachOFile` / `MachOImage` 都不是 final class，协议要求里不能写嵌在泛型里的 `Self`。

宿主自己的包装读者（如 MachOKitUI 的 `MachOImageSource`）声明 `MachOReaderWrapper` 和空实现的 `FieldLayoutRenderable` 即可：`FieldLayoutRenderable+MachOReaderWrapper.swift` 的默认实现把每个 witness 转给 `Base`，包着 `MachOImage` 就读 live metadata，包着 `MachOFile` 就离线算。

### 进程内：`RuntimeFieldLayoutBackend`

- **字段偏移**读 struct / class metadata 的偏移向量。读取上下文跟着 metadata 的来源走：非泛型类型的 metadata 经 `machO.context` 解析，特化 metadata 是进程内地址，经 `InProcessContext` 读。读错上下文会把偏移当地址解引用。
- **字段类型**用 `RuntimeFunctions.getTypeByMangledNameInContext` 解析成 `Any.Type`：非泛型类型直接用裸名字，泛型类型以特化 metadata 为上下文代入实参（`resolveFieldMetatype`）。末字段的结束偏移、类型布局、嵌套树都要这个 metatype，它只在用得上时解析一次。
- **嵌套偏移树**由 `walkNestedExpandedFieldOffsets` 逐层走。每层从 metatype 读出什么（字段名、类型名、相对偏移、子 metatype）由 `NestedFieldOffsetLevel` 表示，按 metatype 在**全进程**记忆一次（`NestedFieldOffsetLevelMemo`，提案 [0067](../../../Evolutions/0067-nested-field-offset-memoization.md)）；行的位置、树前缀、深度与环守卫留在遍历里。环按「当前路径上已打开的类型」判断，不是全局去重：同一个 `String` 出现在两个字段下要展开两次；深度上限 `nestedFieldOffsetExpansionDepthLimit`（16）只兜底无环但很深的情况。`indirect` case 列出但不下钻（[NestedFieldOffsetCycleGuard.md](../../NestedFieldOffsetCycleGuard.md)）。
- **嵌套字段的泛型实参**不问 runtime，而是按 ABI 从父 metadata 的实参向量里手工读（`substitutingGenericParameters`、`staticallyBoundMetatype`），type / value / pack 三种参数各读各的槽，越界就退回不代入（[GenericArgumentSubstitution.md](../../GenericArgumentSubstitution.md)）。
- **enum 布局**：multi-payload enum 的 `__swift5_mpenum` 描述符经 `MultiPayloadEnumDescriptorCache` 按 demangle 出的类型 node 查。它每镜像扫一次 section，单个描述符读坏只让它自己的 enum 查不到，不连累其他 enum。泛型 enum 只有带着特化 metadata 时才有布局可印。

### 离线：`StaticFieldLayoutBackend` 与 `StaticFieldLayoutProvider`

离线后端不读进程，所有数字都来自配置里注入的 `StaticFieldLayoutProvider`。库自带的实现是 `MachOFileStaticFieldLayoutProvider`，包一个 `StaticLayoutCalculator<MachOFile>`；`StaticLayoutDependencyResolution` 决定它只看本镜像（`.singleImage`）还是沿依赖闭包解析跨模块的字段、父类与协议（`.dependencyClosure`，默认是系统 dyld shared cache）。provider 要在**会话级**建一次再注入，建依赖闭包很贵：interface 打印器在 `staticFieldLayoutProvider()` 里加锁建一次并记住，`DumpRequest` 在开了任一布局开关时建一个（[StaticLayoutEngine.md](../../StaticLayoutEngine.md)、[StaticLayoutDependencyClosure.md](../../StaticLayoutDependencyClosure.md)）。

- **字段偏移向量在第一个解析不了的字段处截断**：降级字段和它后面的字段都不印偏移，而不是印错的；降级字段改印 `// Field offset: unknown (原因)`，让读者分得清「算不出来」和「开关没开」。
- **嵌套树**由 provider 的 `nestedFieldOffsetTree(...)` 一次算好，深度上限与进程内共用同一个常量。
- **spare bit 分析**线性扫本镜像的 `__swift5_mpenum`，不经 `MultiPayloadEnumDescriptorCache`。
- **离线特化**（提案 [0069](../../../Evolutions/0069-offline-generic-specialization.md)）：`genericArgumentBinding` 不为空时，四类查询都换成带 binding 的重载。这些重载在协议扩展里有返回空的默认实现，旧 provider 照样编译，降级成不印注释而不是印未特化的注释（[OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md)）。

## 契约与陷阱

- **不要在 renderer 外面按读者类型分支。** 选后端靠 `MachO` 的静态 conformance；宿主新增读者类型时声明 `FieldLayoutRenderable`，不要加 `as? MachOFile`。
- **`MachOFile` 没有 provider 就什么都不印，而且不报错。** 这是有意的（离线拿不到 metadata 时以前也是这样），所以「离线 dump 没有偏移注释」先查 provider 有没有注入。
- **`typeLayoutTransformer` 只对进程内生效。** 它的输入是 runtime 的 `TypeLayout`，离线的 `StaticTypeLayout` 造不出这个值，离线路径恒印默认格式（`DeclarationRenderConfiguration.staticTypeLayoutComment(_:)`）。
- **宿主在渲染中途加载新镜像后要调 `RuntimeFieldLayoutMemo.removeAll()`。** 记忆里的层记着当时哪些字段类型解析不了，镜像加载后不会自己变，树会停在本可以继续展开的地方。RuntimeViewer 每加载一个镜像调一次；其他时候不需要调。
- **深度上限命中时写的日志**沿用拆分前的 subsystem `com.machoswiftsection.swift-dump`、category `TypedDumper.nestedFieldOffsetExpansion`，宿主按它们过滤，不要改。
- 注释的开关、区域标记和类型名拼写都经 [`DeclarationRenderConfiguration`](DeclarationRenderConfiguration.md)，后端不自己拼注释文字。

## 测试

| 套件（`Tests/SwiftDeclarationRenderingTests/`） | 钉住什么 |
|---|---|
| `FieldLayoutRendererReaderSpecializationTests` | 离线偏移与 `StaticLayoutCalculator` 一致；没有 provider 时离线偏移为 `nil`；离线的字段、类型布局与 enum 布局注释 |
| `NestedFieldOffsetMemoizationTests` | 记忆化后的嵌套树与不记忆的逐字相同（含经 resolver 拼写类型名）；一层只建一次，`removeAll()` 期间建好的层不存 |
| `RecursiveNestedFieldOffsetExpansionTests` | 有环的字段图展开成有界的树、同一路径上不重复类型、`indirect` case 是叶子、无环嵌套照常展开完 |
| `RuntimeEnumLayoutRenderingTests` | 进程内 single-payload enum 的空 case 位模式、`indirect` single-payload 、`String` payload |
| `MultiPayloadEnumDescriptorCacheTests` | 索引 fixture 的每个描述符；一个读坏的描述符不丢后面的；每个 multi-payload enum 都印出布局 |

另有 `NestedFieldOffsetExpansionDepthLimitTests`（SwiftDumpTests）钉住深度上限为 16，`CImportedTypeNameSpellingTests`（SwiftInterfaceTests）钉住嵌套树的类型名跟打印器拼写一致。

## 相关文档

- [SwiftDeclarationRendering.md](../SwiftDeclarationRendering.md)：所属模块的总结。
- [FieldLayoutRendererReaderSpecialization.md](../../FieldLayoutRendererReaderSpecialization.md)：按读者特化的设计、验证与已知限制。
- [SwiftLayout.md](../SwiftLayout.md)、[StaticLayoutEngine.md](../../StaticLayoutEngine.md)、[StaticFieldOffsetComputation.md](../../StaticFieldOffsetComputation.md)：离线布局引擎。
- [NestedFieldOffsetCycleGuard.md](../../NestedFieldOffsetCycleGuard.md)、[GenericArgumentSubstitution.md](../../GenericArgumentSubstitution.md)、[RuntimeEnumCaseProjection.md](../../RuntimeEnumCaseProjection.md)：进程内路径的专题。
