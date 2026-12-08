# `GenericParameterDepthLayout`

> 类型参考文档（type reference），属于 [SwiftInspection 模块](../SwiftInspection.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftInspection/GenericParameterDepthLayout.swift`、`GenericArgumentBinding.swift`。本文也讲 `GenericArgumentBinding`，两者是同一个坐标系的两面。

## 它是什么

mangling 里每次提到一个泛型参数都带 `(depth, index)`：`τ_1_0`，打印成 `A1`。`GenericParameterDepthLayout` 回答前一半：**一个泛型上下文的参数怎么分层**。它的全部内容是 `parameterCountsByDepth`，每层几个参数，从外往里，不含零。

这件事描述符不直接记。generic context 只存一张累计的参数表（外层在前），哪里是层的分界没写；父链也说不清，原因有两个：

- 不声明参数的类型照样是泛型（`Outer<A>.Middle` 继承了 `A`），有 generic context，却**不开新层**：`Outer<A>.Middle.Inner<B>` 里的 `B` 在第 1 层。
- extension 不声明参数，但它的上下文带着被扩展类型的全部参数，可能**跨好几层**：`extension Outer.SecondMiddle where A == Int` 一个上下文同时覆盖 `Outer` 的第 0 层和 `SecondMiddle` 的第 1 层。

所以一层由「添加了参数的类型或 opaque type 上下文」以及「被扩展类型里声明参数的每一层」打开，这和编译器的 generic signature、runtime `_buildDemanglingForContext` 挂实参的层次一致。曾经有八处读者各自数祖先或数列表位置，结果五处把 `Outer<A>.Middle.Inner<B>` 的 `B` 叫成 `A2`（而每个字段和需求里都是 `A1`），另外三处在 opaque type 与 thunk 路径上从错的层代换实参、在跨两层的 extension 上 trap、或让泛型 extension 里声明的类型没了名字。现在全仓只从这里取层号。

## 用法与生命周期

值类型，现算现用，没有缓存。

```swift
// A type, an extension, or any context whose anonymous ancestors add nothing.
let depthLayout = try GenericParameterDepthLayout.make(for: descriptorWrapper, in: machO.context)

// An opaque type: its anonymous ancestors do add parameters.
let opaqueLayout = GenericParameterDepthLayout.make(
    forOpaqueType: opaqueTypeDescriptor,
    genericContext: genericContext,
    in: machO.context
)

// Flat position in the cumulative list <-> (depth, index).
let position = depthLayout?.position(ofParameterAt: flatIndex)   // (depth: 1, index: 0) → "A1"
let flatIndex = depthLayout?.flatIndex(depth: 1, index: 0)
let argumentsByDepth = depthLayout?.grouped(flattenedArguments)  // nil if the count differs
```

调用方遍布打印与分析层：`SwiftPrinting` 的头部、`SwiftDump` 的各 dumper、`SwiftDeclarationRendering` 的泛型子句与 opaque type、`SwiftInterface` 的 opaque type provider、`SwiftThunkAnalysis`、`SwiftSpecialization`、`SwiftObjCInterop` 的无 class object 类索引，以及本模块的 `RuntimeMetadataTypeBuilder`。

## 类型与 extension：`make(for:ownedBy:in:)`

1. 沿父链收集带 generic context 的类型和 extension 祖先，规则与 `TargetGenericContext` 收 `parentParameters` 时相同，所以两边一一对应。
2. 对每一层（祖先们加自己），用累计参数数之差算出这一层新加了几个参数，加了零个就跳过（这就是 `Middle` 不开层的原因）。
3. 这一层是 extension 时，把它的被扩展类型 demangle 出来，用 `GenericArgumentBinding.argumentListsByLevel(ofInstantiatedTypeNode:)` 数出每层的参数个数；总数对得上就按这些层拆开，否则算一层。

**拿不准时退回父链给出的形状，不往前猜。** 祖先数与 `parentParameters` 对不上、或者被扩展类型拆出来的总数不等于这一层新加的数，这一层就算一层。父链成环（只有畸形二进制）时祖先按空处理，不会死循环（上限是 `ContextDescriptorParentChain.maximumLength`）。

这个函数只对**匿名祖先从不添加参数**的上下文成立：Swift 不允许在泛型函数里声明类型，所以对类型是对的。opaque type 不是。

## opaque type：`make(forOpaqueType:genericContext:in:)`

opaque type 的父链上有类型没有的东西：**添加参数的匿名上下文**。

- 泛型函数或 subscript 的匿名上下文添加声明自己的参数，占一层，位于声明所在的类型或 extension 之下。
- 属性的匿名上下文：debug 构建（`-g` 且未优化，driver 会加 `-enable-anonymous-context-mangled-names`）里 IRGen 把 opaque type 挂在属性的匿名上下文下。它带着属性所在类型或 extension 的 generic signature，**位置却在那个类型的父上下文里**，类型本身不在链上。按类型的规则跳过匿名上下文，会把 `KeychainStorage<Value>.publisher` 读成顶层声明、把它的 opaque 参数 `τ_1_0` 读成第 0 层，RuntimeViewer 的 debug 构建因此 trap 过。

所以这里每个添加参数的祖先都开一层，匿名的也算，与 runtime 给 opaque type 数层的 `_gatherGenericParameterCounts` 一致；extension 照旧按被扩展类型的层拆；最后 opaque 参数自己占一层。

**唯一一次添加多层的情况**是 extension 里声明的属性：extension 位于模块下，属性的上下文一次添加被扩展类型的全部参数（`extension Outer.Inner { var values: some Sequence<B> }` 同时加了 `A` 和 `B`）。这时从属性的 mangled name 里取出被扩展类型，拼出它的 `…Mn` 描述符符号：先在描述符所在镜像的符号索引里找，进程内的镜像再退到 `dlsym`（别的模块声明的类型是 public 的，描述符一定导出）；找到描述符就按它的层拆。**找不到描述符就答 `nil`**——剥过符号的镜像里的 internal 类型、或从文件读时别的镜像声明的类型——少数一层会把类型的某个参数读成 opaque 参数，宁可不答。

## `GenericArgumentBinding`

一次实例化给参数绑定的实参，按层存放：`argumentsByDepth[depth][index]` 就是参数 `(depth, index)` 的实参，每个都包着 `.type`（提案 [0069](../../../Evolutions/0069-offline-generic-specialization.md)）。实参是类型**节点**而不是 metadata：离线读取器手里只有节点，而节点正是渲染器代换进字段类型、静态布局引擎拿去布局的东西。

- **与实例化的类型节点互转。** demangler 恰好只给声明参数的层包 `boundGeneric*`，不声明的层是普通 nominal，所以 `init?(instantiatedTypeNode:)` / `argumentListsByLevel(ofInstantiatedTypeNode:)` 从外往里读出的第 i 个列表就是第 i 层的实参。走到 extension 时转向它的被扩展类型（extension 里声明的类型，外层实参挂在那上面），走到模块、函数或其它上下文就停。只取每层直接的 `TypeList` 子节点，不会把嵌套实参自己的列表捡进来。反方向是 [`SymbolicDemangler.instantiatedTypeNode(for:binding:in:)`](SymbolicDemangler.md#实例化的名字instantiatedtypenodeforbindingin)。
- **`substituting(in:)`** 把节点里本绑定覆盖的每个泛型参数换成实参，供显示：`A?` 成 `Swift.Int?`，`A.Element` 成 `[Swift.Int].Element`（仍是 dependent member，能读遵循记录的调用方再往下投影）；绑定没覆盖的参数原样保留。它会进到 metatype 里（`A.Type` 成 `Swift.Int.Type`），静态布局引擎自己的代换则不进，因为 metatype 的存储取决于实例的语法种类，那是布局的事、不是命名的事。demangler 给的树是 DAG（同一个 substitution 的每次回引是同一个实例），所以遍历按对象身份记忆化，没有要换的子树原样返回同一个实例。
- **必须包括非 key 参数**：被 same-type 需求固定的参数也要有实参，否则累计表对不上。

`ExtendedExistentialTypeResolution` 也借它代换 constrained existential 的泛化实参（只有一层）。

## 契约与陷阱

- **层号只从这里取。** 不数父链，不用 `TargetGenericContext.depth`，不按列表位置算；新写一处要 `A1` / `A2` 的代码，先拿一个 `GenericParameterDepthLayout`。
- **opaque type 用 `make(forOpaqueType:genericContext:in:)`。** 用 `make(for:)` 读 opaque type 会跳过添加参数的匿名祖先，debug 构建里的属性 opaque type 全错层。
- **答 `nil` 就是不知道。** 两个 `make` 都选择不答而不是猜，调用方要自己准备拿不到层号时的退路。
- **`grouped(_:)` 要求个数正好等于 `parameterCount`**，否则答 `nil`。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `OpaqueParameterDepthTests`（SwiftInterfaceTests） | fixture 的属性 opaque type 挂在匿名上下文下；各种 opaque type 的分层，含 extension 属性按描述符拆层、找不到描述符答 `nil`；文件与进程内读出同样的约束 |
| `RuntimeMetadataTypeBuilderTests.nestedGenericBehindNonDeclaringLevelResolvesItsRequirement`（SwiftInspectionTests） | 不声明参数的中间层不开层，`A1: Hashable` 找得到实参 |
| `InstantiatedTypeNameTests`（SwiftSpecializationTests） | 实参挂在各自的层上，与 runtime 的名字一致；固定参数按 same-type 需求命名；约束 extension 逐层绑定 |
| `BoundInstantiationLayoutTests`（SwiftLayoutTests） | 按 `GenericArgumentBinding` 静态布局与 runtime 的字段偏移一致，含不声明参数的中间层与固定参数 |
| `AccessorThunkTypeInGenericExtensionTests`（SwiftThunkAnalysisTests） | 泛型 extension、same-type 约束 extension 里声明的类型在 thunk 路径上有名字 |
| `ParentChainCycleTests`（SwiftInspectionTests） | 父链成环时读成不可读，深度计算不会死循环 |

## 相关文档

- [SwiftInspection.md](../SwiftInspection.md)：所属模块的总结。
- [OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md)：离线特化的整体实现，本类型是它的坐标系。
- [GenericArgumentSubstitution.md](../../GenericArgumentSubstitution.md)：渲染层另一套「从 metadata 读实参」的代换。
- [Glossary.md](../../../Glossary.md) 的 depth 条目；提案 [0069](../../../Evolutions/0069-offline-generic-specialization.md)。
