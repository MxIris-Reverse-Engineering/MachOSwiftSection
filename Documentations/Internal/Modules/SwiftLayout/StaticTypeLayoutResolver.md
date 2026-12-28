# `StaticTypeLayoutResolver`

> 类型参考文档（type reference），属于 [SwiftLayout 模块](../SwiftLayout.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftLayout/StaticTypeLayoutResolver.swift`，配套 `StaticTypeLayout.swift`、`KnownLayoutTable.swift`、`BuiltinTypeLayoutIndex.swift`、`EnumLayoutBridge.swift`、`ExistentialLayoutBridge.swift`、`DependentMemberTypeBridge.swift`、`ExtraInhabitantBridge.swift`、`StoredFieldRecords.swift`、`ExtraInhabitantRun.swift`。

## 它是什么

`StaticTypeLayoutResolver<MachO>` 是「mangled name 或 demangle 出的节点 → `StaticTypeLayout`」的递归求解器，[`StaticLayoutCalculator`](StaticLayoutCalculator.md) 的每个字段都经它算出自己的类型布局。它是模块内部类型（不公开），但给引擎加一种能算的类型、修一个叶子的数值，改的都是这里，所以单独成篇。

它带着一个 `ImageReference`（「当前类型定义在哪个镜像」）往下递归；字段类型在别的镜像时，经 [`ImageUniverse`](ImageUniverse.md) 换到那个镜像，求解器本身的代码不随单镜像还是依赖闭包而变。

## `StaticTypeLayout` 带什么

size、stride、alignment（以 mask 存）、extra inhabitant 数、bitwise-takable，对应运行时 value witness table 的 `TargetTypeLayout`。另带两个 value witness 事实：

- **bitwise-borrowable**（能否按位借用）：只有 `@_rawLayout` 类型及含它的聚合为否，其余等同 takable。
- **addressable-for-dependencies**（值的地址是否是生命周期依赖的一部分）：`Builtin.FixedArray` 永远是，聚合从任一字段继承。

聚合的折叠规则照运行时：borrowable 取 AND，addressable 取 OR，enum 的 payload 同理。两者目前只服务一个消费者：下文的 `Builtin.Borrow`。

## 按节点分派

`layout(forTypeNode:in:)` 按 `Node.Kind` 分派：

| 节点 | 去处 |
|---|---|
| `builtinTypeName` | 叶子：冻结表 → 镜像的 builtin 记录 → 兜底表，见下一节 |
| `builtinFixedArray`、`Swift.InlineArray` | `fixedArrayLayout`；`InlineArray` 与它唯一的存储字段布局相同，直接算，单镜像也能答 |
| `builtinBorrow` | `borrowLayout`，见 [`Builtin.Borrow`](#builtinborrow) |
| `class`、`boundGenericClass` | 一个指针，不往下展开；这也是切断布局环路的地方 |
| `structure`、`boundGenericStructure` | `structureLayout`：冻结表、`InlineArray`，再查 builtin 记录，最后按描述符结构化地算。记录先查使用方镜像，那里有 C 类型的；再查声明方镜像，那里有带 `@_alignment`、`@_rawLayout` 的 Swift struct 的。带泛型实参的照查：编译器只在布局与实参无关时才给泛型 struct 发记录。C 类型在这两处都没有记录时，查范围内其余的镜像 |
| `enum`、`boundGenericEnum` | `EnumLayoutBridge` |
| `typeAlias` | 被 ClangImporter 提升的 C typedef，按它的描述符算 |
| `tuple` | 逐元素累加；替换后仍残留的 pack expansion 降级 |
| `functionType` | thick function（函数指针加上下文，16 字节）；`@differentiable` 的函数另带导数，不止一个函数值，报 `.unsupportedTypeKind` |
| `cFunctionPointer`、`objCBlock`、`escapingObjCBlock` | 一个字，饱和的托管指针 extra inhabitant 数 |
| `weak`、`unowned`、`unmanaged` | 引用存储，见下一节的叶子数值 |
| `metatype` | 实例是具体值类型时 thin（0 字节）；是类、泛型参数或关联类型时 thick（一个 metadata 指针），所以未代换参数的 metatype 字段无实参也能算。具体值类型的 metatype **顶替一个类型参数**时也是 thick：作泛型实参、`InlineArray` 的元素、关联类型的 witness。代换之后从节点树上看不出这一点，所以 `GenericArgumentEnvironment.substitutingForLayout(in:)` 代换时顺手给它标上 `@thick`；要打印的代换用 `substituting(in:)`，不标 |
| `protocolList…`、`constrainedExistential`、`symbolicExtendedExistentialType`、`existentialMetatype` | `ExistentialLayoutBridge` |
| `dependentGenericParamType` | 未代换的泛型参数，报 `.genericParameterUnsubstituted` |
| `dependentMemberType` | `DependentMemberTypeBridge` |
| 其他 | `.unsupportedTypeKind` |

## 叶子与已知布局表

`KnownLayoutTable` 是标准库类型的冻结布局，按完整限定名查。它在走结构化 struct 路径**之前**查：`Array` / `Dictionary` / `Set` 的内存布局（一个 buffer 指针）与实参无关，绝不能靠展开内部存储字段推出来。

**精度这件事上，叶子的 extra inhabitant 数是最容易出错、后果最隐蔽的一环**：托管指针族（以及 task / job 指针 `Builtin.RawUnsafeContinuation`、`Builtin.Job`）饱和到 `0x7FFF_FFFF`，unsafe pointer 族只保留 null（XI 1），`weak` 引用字 XI 0 且非 bitwise-takable，`unowned`（safe）引用字恰好 XI 1，`unowned(unsafe)` 与托管指针一样饱和；带 witness table 的 existential 在前两种下取 witness table 字的饱和值，在 `unowned(unsafe)` 下仍取引用字的，所以 `Optional` 照样少一个。single-payload enum 的大小取决于空 case 能否塞进 payload 的 extra inhabitant，所以数值偏一点就会挪动真实的字段偏移。这些值都逐条对着活的 value witness table 和 IRGen / runtime 源码核过，`WholeTypeLayoutVsRuntimeTests` 对每个 fixture 类型断言完整的五元组。数值本身与推导见 [StaticLayoutEngine.md](../../StaticLayoutEngine.md)。

两张写死的表——`KnownLayoutTable` 和 builtin 叶子的兜底表（`builtinPrimitiveLayout(forName:)`）——都以二进制为准：`StandardLibraryLeafLayoutTests` 用 libswiftCore 自己的字段记录与叶子记录把冻结表的每一项重算一遍，兜底表里 libswiftCore 也有记录的叶子逐个对记录，没有记录的叶子对活的 value witness table，任何一项对不上测试就红。运行时仍然先查冻结表：它不需要找到 libswiftCore，单镜像场景也能回答，而这些 `@frozen` 类型在 64 位 Apple 平台上算出来本来就和表一样。

## builtin 段

`BuiltinTypeLayoutIndex` 读镜像的 `__swift5_builtin` 段：编译器为「反射推不出结构的类型」内嵌的整体布局，也就是**导入的 C 值类型**（每个反射引用它的镜像都发一份）和 **multi-payload enum**（声明它的模块发）。求解器在走自己的结构化 struct / enum 路径之前先查它；这张表只按不带实参的名字建 key，所以只给非实例化的节点查。

libswiftCore 的 builtin 段还多一类记录：编译器 builtin 叶子类型（`Builtin.Int1`、`Builtin.BridgeObject`、`Builtin.FPIEEE16`……）的布局，也就是每个标准库类型最终落到的那一层。编译器只在编译标准库时收集它们，所以只有 libswiftCore 有；索引按 builtin 名建 key，libswiftCore 里的字段直接用这些记录。其它镜像里的 builtin 字段（`_Concurrency` 的 `Builtin.Job` / `Builtin.Executor`、actor 的人造存储字段）没有记录，由兜底表回答。

C 导入 struct 的结构化结果与 builtin 记录对不上时怎么办，见 [`StaticLayoutCalculator`](StaticLayoutCalculator.md#c-导入-struct-的交叉校验)。

## 没有字段记录的类型

用 `-disable-reflection-metadata` 编的镜像不发 `__swift5_fieldmd` 与 `__swift5_builtin`，类型描述符里指向字段记录的相对指针是 0。**要靠字段记录算大小或偏移的，一律经 `fieldRecords(of:in:)` 读，不要直接写 `descriptor.fieldDescriptor(in:).records(in:)`**：照着 0 读下去会落回描述符自己身上，读出「0 个字段」，这个类型就成了 0 字节，它后面的字段偏移全错，又没有任何提示。

- **struct、enum**：报 `.fieldRecordsUnavailable(qualifiedTypeName:)`。描述符自己数着字段个数，数目是 0 的 struct 确实是空的，照旧算 0 字节；`~Copyable` 的除外，它可能是 `@_rawLayout`。
- **没有 payload 的 enum 也报不知道**：`@objc` enum 与原始值一样大（`Int` 是 8 字节），普通的只占一个 tag；两者都没有记录时，描述符里分不出是哪一种。
- **class**：子类只需要知道父类实例在哪里结束，类对象的 `class_ro_t.instanceSize` 直接写着，所以照样算得出。没有类对象的（泛型类、祖先是泛型的、父类 resilient 的）才报不知道。
- **C 类型**：每个用到它的镜像都有一份描述符，按名字先找到的那份可能正好在这种镜像里。别的镜像有整体记录就用那条（`ImageUniverse.recordedLayout(ofImportedTypeNamed:)`），都没有才报不知道。

## raw layout

`@_rawLayout(like: T)` 结构体没有存储属性，Swift 6.4 起编译器在它的字段描述符里多发一条**人造记录**（flag `isArtificial`，名字 `_rawLayout`，类型 = like 类型），专门让离线工具能算出大小。引擎把这条记录当作「like 类型的 size / stride / alignment，但 **0 个 extra inhabitant**、不可按位借用、addressable-for-dependencies」折进聚合（`isRawLayoutStorageRecord` / `rawLayoutStorage(likeTypeLayout:)`）。raw storage 是不透明的，`Optional<_Cell<UnsafePointer<Int>>>` 因此是 9 字节而不是 8，与运行时一致（上游 RemoteInspection 在 6.4 修的正是这一处）。`movesAsLike` 二进制里没有记录，bitwise-takable 沿用 like 类型，只影响 flag 不影响偏移。6.4 之前编译的二进制没有这条记录，这类类型仍会被算成空结构体：那是二进制里确实没有事实，不是引擎能补的。提案：[0040-raw-layout-artificial-field-handling](../../../Evolutions/0040-raw-layout-artificial-field-handling.md)。

`@_rawLayout` 是任何模块都能开的实验特性，另外两种写法走的不是人造记录：`size:alignment:` 与非泛型的 `likeArrayOf:count:` 只留下 `__swift5_builtin` 描述符（IRGen 对 `@_alignment` / `@_rawLayout` 类型一律发的不透明尺寸记录），`structureLayout` 对非实例化的 `.structure` 节点本来就先查 `BuiltinTypeLayoutIndex`，所以这两种写法的大小、对齐与 0 个 extra inhabitant 都正确（`RawLayoutBuiltinDescriptorLayoutTests` 用现场编译的模块钉住）。

两个已知缺口：

- **泛型的 `likeArrayOf:count:` 什么都不留**，引擎会把它算成 0 字节、后续字段偏移随之出错，且与空泛型 struct 无法区分。这是上游只给标量 `like:` 发人造记录留下的缺口，目前只能记录。
- 运行时实例化泛型 raw layout 元数据时（`swift_initRawStructMetadata` / `…2`）照抄 like 类型的 extra inhabitant 数，与编译期布局（0 个）和 6.4 的 RemoteInspection 不一致；引擎对齐的是编译期布局，那才决定字段偏移。

部署目标低于 27 时非拷贝字段类型藏在 accessor thunk 后面、引擎算不出的缺口见 [draft-static-layout-through-accessor-thunks](../../../Evolutions/draft-static-layout-through-accessor-thunks.md)。

## `Builtin.Borrow`

`Builtin.Borrow<T>`（Swift 6.4，`Swift.Ref` / `MutableRef` 的唯一存储字段，mangling `BW`）的布局移植自 `stdlib/public/runtime/Borrow.cpp` 的 `swift_getBorrowRepresentation`：referent 超过 4 个指针宽、或 addressable-for-dependencies、或不可按位借用时退化为一个 `Builtin.RawPointer`（8 字节、XI 1），否则与 referent 同 size / stride / alignment / XI；borrow 自身恒可按位 take 与 borrow、不 addressable。本机没有 6.4 运行时可对账，`BorrowLayoutTests` 用规则算出的字面值断言。提案：[0039-builtin-borrow-support](../../../Evolutions/0039-builtin-borrow-support.md)。

## 三个桥接

- **`EnumLayoutBridge`**：no-payload 与 single-payload 走运行时 `getEnumTagCounts` 公式；multi-payload 优先查 builtin 整体记录，缺记录时复用 `SwiftInspection` 的 [`EnumLayoutCalculator`](../SwiftInspection/EnumLayoutCalculator.md) 结构化地算，extra inhabitant 数也从那里精确取得。泛型 multi-payload enum 按**编译器自己的记录**分流：实参无关的那类（builtin + `__swift5_mpenum` 记录齐全）走 spare bits，实参相关的那类走运行时的 tagged 公式。
- **`ExistentialLayoutBridge`**：existential 容器与 existential metatype，从运行时反射 lowering（`TypeLowering.cpp` 的 `ExistentialTypeInfoBuilder`）移植。opaque 容器是 `32 + 8N` 字节，类约束的是 `8 * (1 + N)`，单独的 `any Error` 是一个装箱引用。类约束性逐协议判定，协议经 universe 的协议查找（[`ImageUniverse`](ImageUniverse.md#四种查找)）；Swift 声明的 `@objc` 协议不发 Swift protocol descriptor，靠 `__objc_protolist` 兜底。协议的类约束解不出时字段降级。
- **`DependentMemberTypeBridge`**：具体实例化后仍留下的关联类型字段（`C.Index`），查 `__swift5_assocty` witness 再把 base 自己的实参代进去。

## 记忆化与环路

结果按限定名记忆化（实例化按名字加实参的 key），另有一组正在计算的 key 防环。值类型的环只能经由类引用形成，而类引用不往下展开，所以这组 key 只是兜底。

## 畸形输入

**畸形输入只降级，不崩溃。** 引擎读不可信的输入：类的父类链按描述符（镜像加偏移）记录正在计算的类，绕回自己报 `.cyclicLayout`；关联类型 witness 递归不超过 `maximumDependentMemberTypeDepth`（64）层；`Builtin.FixedArray` 的总字节数不超过 `BasicLayout.maximumValueSize`；enum 的逐 case 投影不超过 `EnumLayoutCalculator.maximumProjectedCaseCount`（65,536）个 case（[2026-11-29 代码库体检](../../Reviews/CodebaseAudits/CodebaseAudit20261129.md)第 7–10 条）。

## 契约

- **官方离线实现不是标准答案。** RemoteInspection 的 `TypeLowering.cpp` 在几处比本模块保守或直接错（spare bits 的 XI 不结构化推导、`unowned` 的 XI 声称继承引用的计数、packs 直接拒绝）。跟运行时对不上时以**活的 value witness table** 为准，不是以那份 C++ 为准。
- **类引用到一个指针为止。** 不要为了「多给点信息」往类里展开，那是切断环路的地方。
- 加一种能算的节点：在分派表里加一支，叶子数值对着活的 value witness table 核，再在 `WholeTypeLayoutVsRuntimeTests` 或 `EdgeTypeKindLayoutTests` 里加一个 fixture 类型。

## 测试

| 套件（`Tests/SwiftLayoutTests/`） | 钉住什么 |
|---|---|
| `WholeTypeLayoutVsRuntimeTests` | 每个 fixture 类型的完整五元组与活的 value witness table 一致 |
| `StandardLibraryLeafLayoutTests`、`KnownLayoutTableTests`、`BuiltinTypeLayoutTests` | 两张写死的表以二进制为准 |
| `BorrowLayoutTests` | `Builtin.Borrow` 的两种表示 |
| `RawLayoutArtificialFieldLayoutTests`、`RawLayoutBuiltinDescriptorLayoutTests` | raw layout 的三种写法 |
| `MultiPayloadEnumStructuralTests`、`GenericSpareBitsEnumLayoutTests`、`MetatypeAndGenericEnumProjectionLayoutTests` | enum 桥接 |
| `ExistentialLayoutTests`、`ObjCProtocolExistentialTests`、`AssociatedTypeAndConstrainedExistentialLayoutTests` | existential 与关联类型 |
| `EdgeTypeKindLayoutTests`、`ValueGenericAndPackLayoutTests` | 少见的节点、value generic 与 pack |
| `MissingFieldRecordLayoutTests` | 没有字段记录的类型报不知道，不当成 0 字节 |
| `MalformedBinaryLayoutTests` | 畸形输入只降级 |

## 相关文档

- [SwiftLayout.md](../SwiftLayout.md)：所属模块的总结。
- [StaticLayoutEngine.md](../../StaticLayoutEngine.md)：各阶段的推导、精确数值、逐条与运行时对照的审计记录。
- [EnumLayoutAuditFixes.md](../../EnumLayoutAuditFixes.md)：枚举布局逐行审计（`SwiftInspection` 侧，本类型复用其计算器）。
