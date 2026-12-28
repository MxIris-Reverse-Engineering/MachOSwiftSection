# `TypeDefinition`（特化扩展）

> 类型参考文档（type reference），属于 [SwiftSpecialization 模块](../SwiftSpecialization.md)，随代码维护。读者：维护者。
> 文件：`Sources/Declaration/SwiftSpecialization/TypeDefinition+Specialization.swift`。`TypeDefinition` 本身在 `SwiftDeclaration`（[SwiftDeclaration.md](../SwiftDeclaration.md)），本文只讲本模块嫁接上去的部分。

## 它是什么

`GenericSpecializer` 只产出结果（`SpecializationResult` 或 `StaticSpecializationResult`），把结果变成声明模型里一个能打印的定义，是这个跨模块 extension 的事：

- 四个 `specialize(...)` 重载，造一个 `isSpecialized == true` 的新 `TypeDefinition`，与原定义共用描述符。
- `specializedChildren`：原定义上累积的、由用户发起的特化。
- `nestedSpecializationDepthLimit`（16）：派生嵌套类型特化的递归上限。
- `SpecializationError`：结果和接收者对不上时抛的错误。

分在这里是为了让 `SwiftDeclaration` 不依赖特化机制：基础模型只保留 `isSpecialized`、进程内特化的 `metadata` 与离线特化的 `staticSpecialization`（二者互斥）。`specializedChildren` 用 associated object 存，因为跨模块 extension 不能加存储属性；它也不放在 indexer 上，indexer 对用户发起的特化一无所知。

## 用法与生命周期

```swift
let specializer = GenericSpecializer(indexer: indexer)
let request = try specializer.makeRequest(for: outerDefinition.typeContextDescriptorWrapper)
let selection: SpecializationSelection = ["A": .metatype(Int.self)]
let result = try specializer.specialize(request, with: selection)

// Only the receiver.
let specialized = try await outerDefinition.specialize(with: result, in: machOImage)

// The receiver and every nested type the same arguments can bind.
let specializedWithNestedTypes = try await outerDefinition.specialize(
    with: result,
    typeArgumentNodes: argumentNodes,
    derivingNestedSpecializationsWith: specializer,
    selection: selection,
    typeArgumentNodesByParameter: argumentNodesByParameterName,
    in: machOImage
)
```

| 重载 | reader | 可见性 | 做什么 |
|---|---|---|---|
| `specialize(with:typeArgumentNodes:in:)` | `MachOImage` | `public` | 只特化接收者 |
| `specialize(with:typeArgumentNodes:derivingNestedSpecializationsWith:selection:typeArgumentNodesByParameter:in:)` | `MachOImage` | `@_spi(Support)` | 另外派生嵌套类型的特化 |
| `specialize(with:in:)`（`StaticSpecializationResult`） | `MachOFile` | `public` | 离线，只特化接收者 |
| `specialize(with:derivingNestedSpecializationsWith:in:)` | `MachOFile` | `@_spi(Support)` | 离线，另外派生；选择随结果带着，名字来自实例化，不必另传 |

四个都是 `async`，主体跑在 `LargeStackTaskExecution.run` 里：RuntimeViewer 从 actor 调用派生重载，不包一层的话主体在 512 KB 协作线程上每次 demangle 都跳一次栈，有的还发生在 `DependentMemberProjection` 的每镜像锁下。

新定义造好后追加到接收者的 `specializedChildren`。`SwiftInterfaceBuilder` 打印完全部类型后，再遍历每个定义的 `specializedChildren` 逐个打印。

## 新定义从哪来

**进程内**（`makeSpecializedDefinition`）先校验结果确实是这个类型的：接收者是泛型；metadata 的种类与类型种类相容（struct 对 struct、class 对 class、enum 对 enum 或 Optional）；metadata 指向的描述符就是接收者的描述符（两边都按进程内读出的描述符比较）。任何一项不过抛 `SpecializationError`。

类型名：传了 `typeArgumentNodes` 时，用 `GenericInstantiation` 拼出与运行时同形的实例化名（`Outer<Int>.Inner<String>`，每个实参挂在声明它的那一层）；拼不出来时退回旧的 `boundGenericTypeName`，把全部实参放在最内层（`Outer.Inner<Int, String>`），并记一条错误日志，因为这个名字不对应任何实例化，而类型头印的是运行时名字，两者不一致。不传 `typeArgumentNodes` 时保持未绑定的名字 `Box<A>`。`typeName` 是 RuntimeViewer 侧边栏的显示名和标识，所以拼对它很重要（[OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md#实例化类型名)）。

**离线**（`makeStaticallySpecializedDefinition`）只校验接收者是泛型、结果的描述符偏移与接收者相同（两者从同一个文件读出，偏移可比），类型名直接取结果的 `typeName`，`staticSpecialization` 存结果的 `binding`。

两条路径都只做这一次 wrapper 物化（提案 [0002](../../../Evolutions/0002-declaration-model-descriptor-slimming.md) 的物化纪律），新定义沿用原定义的 `exportStatus`、`accessLevel` 和 `attachedMacros`：描述符相同，重新判一遍只会得出同样的结论，而用默认值构造会让每个特化都判不出导出状态。

## 嵌套类型的派生特化

派生重载在特化接收者后，对它的每个泛型 `typeChildren` 用同一个 specializer 建 request，看 request 的每个参数是否都能从外层选择里拿到实参：

- 能拿到（嵌套类型只继承外层参数，如 `Outer<A>.Inner`）就特化它，再递归它的嵌套类型。
- 嵌套类型自己声明了参数（`Outer<A>.Inner<B>`），外层选择里没有 `B`，跳过。
- 特化失败（缺 witness table、描述符对不上……）也跳过，兄弟照常派生：宁可侧边栏少一项，不要整棵树都没有。
- 深度到 `nestedSpecializationDepthLimit` 截断，记一条 info 级日志（subsystem `com.machoswiftsection.swift-interface`，category `TypeDefinition.nestedSpecialization`）。

派生出的定义赋给新定义的 `typeChildren`，`parent` 指回新定义。**它们不追加到嵌套泛型定义自己的 `specializedChildren`**：那里只放用户直接在它上面发起的特化，两种意图混在一起会打乱「手动特化留在用户放的地方」的约定。要找某个泛型类型的全部特化实例，得走两处：它自己的 `specializedChildren`，加上每个外层特化的 `typeChildren` 里描述符相同的那些。

## 契约与陷阱

- **`specialize(...)` 可以和读同一定义的 `specializedChildren` 并发。** 读与追加都在 `specializedChildrenAccess` 下进行；这是一把 `static` 锁，所有定义共用，特化很少、追加很快，不值得每个定义一把。不加锁时 RuntimeViewer 的 section actor 一边读、`specialize` 一边在 actor 外追加，两个同时追加会丢一个，读写重叠还可能 retain 一个刚被释放的数组（associated object 是非原子 retain，getter 首次读还会写）。
- **不去重。** 同一选择特化两次得到两个不同的定义，`metadata` 相等不代表定义相同。
- **新定义的成员不按实参打印**：成员按绑定后的名字查不到符号，两条路径一致（见 [OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md#已知限制与顺带发现)）。

## 测试

| 套件（`Tests/SwiftSpecializationTests/`） | 钉住什么 |
|---|---|
| `ConcurrentSpecializationTests` | 多个任务同时特化同一定义，每一个都留在 `specializedChildren` 里（exit test，修复前 512 次只留下四百多） |
| `GenericTypeNameSubstitutionTests` | `boundGenericTypeName` 的节点形状；端到端打印绑定头部与代换字段；派生不挪动嵌套类型已有的特化（`outerSpecializationDerivesNestedChildSpecializationsWithoutMovingExistingChildSpecializations`）；一个子类型失败不影响兄弟 |
| `NestedSpecializationDepthLimitTests` | 派生深度上限是 16 |
| `SpecializationEntryPointExecutorTests` | 进程内与离线的派生重载都跑在大栈执行器上 |
| `SpecializedExportStatusTests` | 特化后的定义沿用原定义的导出状态 |
| `SpecializedRuntimeTypeNameTests` | 私有类型的头部、字段与展开偏移注释保留模块和外层类型 |
| `OfflineSpecializationParityTests` | 离线与进程内特化后打印逐字节相同 |

## 相关文档

- [SwiftSpecialization.md](../SwiftSpecialization.md)：所属模块的总结。
- [GenericSpecializer.md](GenericSpecializer.md)：结果怎么产出。
- [SpecializedInterfaceBoundRenderingRestoration.md](../../SpecializedInterfaceBoundRenderingRestoration.md)：特化后的定义怎么印出绑定头部。
- [OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md)：离线特化后的定义与打印。
