# `StaticLayoutCalculator`

> 类型参考文档（type reference），属于 [SwiftLayout 模块](../SwiftLayout.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftLayout/StaticLayoutCalculator.swift`，配套 `AggregateFieldLayout.swift`、`LayoutResolutionError.swift`、`BasicLayout.swift`、`GenericArgumentEnvironment.swift`、`ClassBoundGenericParameterAnalysis.swift`、`NestedFieldOffsetTree.swift`、`StaticLayoutCalculator+OptionalLayout.swift`、`FixedBytePattern.swift`。

## 它是什么

`StaticLayoutCalculator<MachO>` 是 SwiftLayout 唯一的公开入口：给一个类型描述符或一个 mangled name，它不加载进程、不调用 metadata accessor，算出 struct / class 每个存储属性的偏移（`AggregateFieldLayout`），或一个类型的整体布局（`StaticTypeLayout`），或一个 enum 的逐 case 投影（`EnumLayoutCalculator.LayoutResult`）。递归求解交给它持有的 [`StaticTypeLayoutResolver`](StaticTypeLayoutResolver.md)，类型在哪个镜像由它持有的 [`ImageUniverse`](ImageUniverse.md) 回答。

调用方是 `SwiftDeclarationRendering` 的 `MachOFileStaticFieldLayoutProvider`（`StaticFieldLayoutProvider.swift`）：`MachOFile` 路径的字段偏移、type layout、enum layout 注释都经它算出；`MachOImage` 路径读进程内活的 metadata，不经过本类型（[FieldLayoutRendererReaderSpecialization.md](../../FieldLayoutRendererReaderSpecialization.md)）。

## 用法

```swift
// One image: types resolve only within the file.
let calculator = try StaticLayoutCalculator(machO: machOFile)

// Or a dependency closure: types of other images resolve too.
let imageUniverse = try ImageUniverse.dependencyClosure(
    root: machOFile,
    searchPaths: [.systemDyldSharedCache]
)
let closureCalculator = StaticLayoutCalculator(imageUniverse: imageUniverse)

let layout = try closureCalculator.fieldLayout(of: typeDescriptor)
for field in layout.fields {
    switch field.resolution {
    case .computed:
        print(field.fieldName, field.offset)
    case .unknown(let reason):
        print(field.fieldName, "unknown", reason)
    }
}
```

## 入口一览

四个层次的字段布局请求共用一条按字段推进的路径（`accumulateFieldLayout`，泛型环境默认 `.empty`）：

| 入口 | 用途 |
|---|---|
| `fieldLayout(of:)` | 非泛型描述符；泛型描述符不给实参时也走这里，类约束参数仍能解出 |
| `fieldLayout(of:genericArguments:)` | 给定 depth-0 实参的泛型实例化（`Foo<Int>`） |
| `fieldLayout(forInstantiationMangledName:)` | 二进制里的 bound generic mangled 引用；描述符按限定名在 universe 里找，跨模块的实例化按定义它的镜像布局 |
| `fieldLayout(of:genericArgumentBinding:)` | 按 `GenericArgumentBinding` 绑定了全部层的实例化，离线泛型特化用；嵌套在特化父类型里的类型（`Outer<Int>.Inner<String>`）只有这个入口能算 |

整体布局与投影的入口：`typeLayout(ofStruct:)`、`typeLayout(forMangledTypeName:)`、`typeLayout(forDescriptor:)`、`typeLayout(forMangledTypeName:inContextOfDescriptor:)`（在描述符的上下文里算，带上 requirement signature 的事实），`enumCaseLayoutResult(forDescriptor:)`，`nestedFieldOffsetTree(forMangledTypeName:baseOffset:depthLimit:)`，以及 `projectingConcreteMembers(in:)`（转给 universe，见 [`ImageUniverse`](ImageUniverse.md#关联类型-witness-投影)）。按 binding 的那一种另有三个配套入口：`typeLayout(forMangledTypeName:inContextOfDescriptor:genericArgumentBinding:)`、`enumCaseLayoutResult(forDescriptor:genericArgumentBinding:)`、`nestedFieldOffsetTree(…genericArgumentBinding:)`，渲染层据此给特化后的定义出全部布局注释（[OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md)）。

问「`nil` 是哪几个字节」的入口（`StaticLayoutCalculator+OptionalLayout.swift`，反编译器用）：

| 入口 | 用途 |
|---|---|
| `optionalLayout(forMangledTypeName:inContextOfDescriptor:genericArgumentBinding:)` | 收字段记录里的类型名；不是 `Optional` 返回 `nil` |
| `optionalLayout(forWrappedTypeNode:inContextOfDescriptor:genericArgumentBinding:)` | 收 `Optional` 里面那个类型的节点 |
| `extraInhabitantPattern(at:ofTypeNode:inContextOfDescriptor:genericArgumentBinding:)` | 一个类型的第 k 个 extra inhabitant |

`StaticOptionalLayout` 分开给两样：`testedNonePattern` 是编译器判断 `nil` 时看的字节，`storedNoneBytes` 是知道布局的代码写 `nil` 后整个值的字节。大小算得出而字节算不出时，大小照给，`noneEncoding` 是 `.unresolved(原因)`；大小也算不出才抛 `ExtraInhabitantError.layoutUnknown`，里面带着 `LayoutUnknownReason`。规则与依据见 [RuntimeEnumCaseProjection.md](../../RuntimeEnumCaseProjection.md) 第 4 节。

## 逐字段降级

**每个字段独立降级，一个字段解不出来不会毁掉整个类型。** 解析失败在内部抛 `LayoutResolutionError.unknown(reason)`，在聚合边界被接住、变成这个字段的 `FieldResolution.unknown(reason:)`。这之后的字段偏移不再可信，一律标 `.precedingFieldUnresolved`，但每个字段**自己的**类型布局仍尽量算出，渲染层还能报出它的 size / stride。渲染层把原因印成 `Field offset: unknown (<reason>)`。

`LayoutUnknownReason` 是可判读的枚举：`resilientFieldUnresolved`、`missingDependencyImage`、`objCAncestorUnresolved`、`unsupportedTypeKind`、`typeDescriptorNotFound`、`ambiguousTypeName`、`genericParameterUnsubstituted`、`cyclicLayout`、`demangleFailure`、`precedingFieldUnresolved`、`foreignTypeFieldOffsetsUnavailable`、`fieldRecordsUnavailable`、`sizeOverflow`。新增一种解不出来的情形时加一个原因，不要让它退化成静默的 0 或跳过。

类的父类起点解不出（父类型不在范围里、ObjC 祖先找不到）时，类里没有一个偏移可信，所有字段都标成同一个原因；各字段自己的类型布局照样算。

## 累加规则

`BasicLayout` 是运行时 `performBasicLayout` 的离线移植。它同时负责值聚合的 **extra inhabitant 数 = 各字段取最大**（`swift_initStructMetadata` 的规则），`accumulateFieldLayout` 也照这条累加。这条曾经缺失，导致任何以「带 extra inhabitant 的 struct」为 payload 的 single-payload enum 被算大一个字节，并沿着后续字段一路串错。

另外两条从编译器搬来的细节：

- 零尺寸字段报告的偏移是 0，不是累加器的位置。这照的是 IRGen 给编译期字段偏移向量写的值（`ElementLayout::completeEmpty`）；运行时实例化的 metadata 会报累加器位置，对没有存储的字段两者没有区别。
- `@_rawLayout(like:)` 的人造字段记录按 raw storage 折进聚合，见 [`StaticTypeLayoutResolver`](StaticTypeLayoutResolver.md#raw-layout)。

**畸形二进制只降级，不崩溃。** 字段偏移与 size 的加法带溢出检查，单个值不超过 `BasicLayout.maximumValueSize`（2^48，48 位地址空间），超出报 `.sizeOverflow`（[2026-11-29 代码库体检](../../Reviews/CodebaseAudits/CodebaseAudit20261129.md)第 7–10 条，其余几条见 [`StaticTypeLayoutResolver`](StaticTypeLayoutResolver.md#畸形输入)）。

## C 导入 struct 的交叉校验

`fieldLayout(ofStruct:…)` 遇到 foreign（C 导入）struct 描述符时，拿结构化累加的结果跟镜像 `__swift5_builtin` 段里的整体记录**交叉校验**：Swift 的 field record 看不见 C 的位域和填充。

- 两边 size / stride / alignment 一致：保留逐字段偏移，extra inhabitant 数取 builtin 记录的。
- 不一致：以 builtin 的整体事实为准，每个字段降级为 `.unknown(.foreignTypeFieldOffsetsUnavailable)`。宁可说不知道，也不报一串自信的错偏移（`__C.NSDecimal._mantissa` 曾被算在 0，实为 4）。
- 有一种不一致已证明安全（issue #116，`#pragma pack` 的 `__C.CMTime`，整体对齐 4 而结构化算出 8）：每个结构化字段都正好落在前序字段尺寸之和、且该和等于 builtin 的整体尺寸时，两种布局都没有藏填充的余地，逐字段偏移可信，整体事实仍取 builtin（`fieldOffsetsProvenByTightPacking`）。
- 自己的镜像没有 builtin 记录时用范围内别的镜像的；都没有就无从比对，结构化结果照用。

## 类的字段起点

类的第一个字段从父类实例的 size（不是 stride）开始；根类从 `HeapObject` 的 16 字节开始。父类是 ObjC 类时，起点取 ObjC 类的 `instanceSize`，再按 ObjC runtime 的 ivar 滑移规则修正：起点的读法与那张 `instanceStart` 表见 [`ImageUniverse`](ImageUniverse.md#objc-祖先)。父类是泛型实例时，先把本类的实参代进父类引用（`class Sub<T>: Base<T>` 实例化为 `Sub<Int>` 时父类读作 `Base<Int>`）。

## 泛型实参从哪来

`GenericArgumentEnvironment` 做具体 bound generic 的字段代换。**实参按 nominal parent 链逐层收集**，所以特化父类型的嵌套类型（`Environment<Bool>.Content` 这种自身没有实参列表的节点）也能绑上父层的实参。遇到 extension 上下文会走进它的被扩展类型继续收集（约束 extension 里声明的类型，外层实参挂在那里），遍历与 SwiftInspection 的 `GenericArgumentBinding.argumentListsByLevel(ofInstantiatedTypeNode:)` 共用；`make(forBinding:)` 直接从按层分组的实参建环境。代换是手写的自顶向下递归，不是 `Node.Rewriter` 的自底向上：pack expansion 是上下文相关的，展开第 `i` 份时 pack 参数指的是 pack 的第 `i` 个元素。拿去算布局的代换一律用 `substitutingForLayout(in:)`：它把实参里的 metatype 标成 thick，用了 `substituting(in:)`，`Pair<Int.Type>` 会少算 8 个字节。细节见 [GenericArgumentSubstitution.md](../../GenericArgumentSubstitution.md)。

`ClassBoundGenericParameterAnalysis` 管**完全不给实参**的情形：从 requirement signature 里挖出签名本身就钉死的事实——类约束参数（`T: AnyObject`、`T: SomeClass`、类约束协议，必是一个对象引用）与具体 same-type 约束（`Value == Date`，来自受约束的 extension）。加上「参数的 metatype 字段永远是 thick」这条，泛型类型在无特化的情况下也能解出可观比例的字段。这些事实经 `augmented(withRequirementFacts:)` 加进环境，struct、class 两个入口都在算之前加上。

**实参永远赢过推断。** 签名挖出来的事实只是无实参时的兜底；一旦有真实实参，用实参。

## 嵌套展开树

`nestedFieldOffsetTree(…)` 把一个字段的类型往下展开：进入嵌套的 struct 与 enum payload，停在类引用（一个指针）和解不出的类型，结果是更浅的树而不是报错。环路保护见 [NestedFieldOffsetCycleGuard.md](../../NestedFieldOffsetCycleGuard.md)。

**类型名有两份，本模块只给事实。** `NestedFieldOffset.typeName` 是 `.default` 拼写，同时是防环的键和 dump 印的文字；`typeNode` 是替换过泛型实参的节点，interface 的打印器用自己的拼写印它（C 导入类型的 Swift 名、模块选择器、`any`、语法糖），和字段声明一致（提案 [0109-consistent-c-imported-type-spelling](../../../Evolutions/0109-consistent-c-imported-type-spelling.md)）。本模块在打印层之下，拿不到打印器，所以不要在这里换 `typeName` 的拼写。

## 线程

`StaticLayoutCalculator` 是 struct，但它持有的 resolver 与 universe 都有可变状态且不加锁（[`ImageUniverse`](ImageUniverse.md#线程) 说明了为什么）。跨任务共用时由持有者加锁：`MachOFileStaticFieldLayoutProvider` 把每次调用都放在一把 `NSLock` 下。

## 测试

| 套件（`Tests/SwiftLayoutTests/`） | 钉住什么 |
|---|---|
| `StaticLayoutVsRuntimeTests`、`WholeTypeLayoutVsRuntimeTests` | 与活的 metadata 逐字段、逐类型对账 |
| `BasicLayoutTests` | 对齐、尾部填充只进 stride、类从父类实例尺寸开始 |
| `ForeignStructTopLevelLayoutTests` | C 导入 struct 的交叉校验与紧排证明 |
| `GenericInstantiationLayoutTests`、`TopLevelGenericInstantiationLayoutTests`、`BoundInstantiationLayoutTests`、`ExtensionContextInstantiationLayoutTests` | 四种实参来源 |
| `ClassBoundParameterLayoutTests`、`SameTypePinnedParameterLayoutTests` | 无实参时签名给出的事实 |
| `NestedFieldExtentTests`、`RecursiveNestedFieldOffsetTreeTests`、`NestedFieldOffsetOpaqueWitnessTests` | 嵌套展开树 |
| `MalformedBinaryLayoutTests` | 畸形输入只降级 |

## 相关文档

- [SwiftLayout.md](../SwiftLayout.md)：所属模块的总结。
- [StaticFieldOffsetComputation.md](../../StaticFieldOffsetComputation.md)：静态字段偏移的最初设计。
- [StaticLayoutEngine.md](../../StaticLayoutEngine.md)：引擎主文档。
- [OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md)、[GenericArgumentSubstitution.md](../../GenericArgumentSubstitution.md)。
