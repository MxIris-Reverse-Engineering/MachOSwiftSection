# SwiftAttributeInference 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。

## 模块定位

SwiftAttributeInference 从一个已索引的 `TypeDefinition` 推断源码里写在类型上、二进制却不直接记录的属性：`@propertyWrapper`、`@resultBuilder`、`@dynamicMemberLookup`、`@dynamicCallable`、`@globalActor`，以及被改名的类的 `@objc(Name)` / `@_objcRuntimeName(Name)`。它只读声明模型，不读 Mach-O，也不写模型。

调用方是 interface 的类型头：`SwiftPrinting` 的 `SwiftDeclarationPrinter.printTypeDefinition` 路径和 `SwiftInterface` 的 diff 渲染 `printTypeHeader`，每次打印都调一次 `TypeAttributeInferrer().infer(for:)`，结果留在局部变量里，每个属性单独一行印在声明前，带参数的（改名的类名）由 `TypeDefinition.attributeArgument(for:)` 补上括号。`dump` 不走这里。

## 从哪读起

1. 读 `TypeAttributeInferrer.infer(for:)`：六个 `infer…` 各对应一种属性，判据都是 `static` 函数，可以单独测。
2. 想知道成员级的 `@objc` / `@nonobjc` / `dynamic` 从哪来，不要看本模块的 `MemberAttributeInferrer`，去 `SwiftDeclaration` 的 `ThunkAttributeMatcher` 与 `MemberDefinitionBuilder`（见下文「关键契约」）。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 类型级推断 | `TypeAttributeInferrer.swift` | 看类型自己的成员、遵循和 ObjC 改名事实，推出类型上的属性 |
| 成员级判据 | `MemberAttributeInferrer.swift` | thunk 节点与方法描述符 flags 的两个判据；库内没有调用方 |

## 每种属性的证据

| 属性 | 证据 | 推断不了 / 会误判的情形 |
|---|---|---|
| `@propertyWrapper` | 类型自己有名为 `wrappedValue` 的存储字段或计算属性；enum 的字段是它的 case，不算 | 只看名字：碰巧有 `wrappedValue` 成员的普通类型也会被标上 |
| `@resultBuilder` | 有名为 `buildBlock` 的 static 方法 | 只靠 `buildPartialBlock` 的 builder 看不出来 |
| `@dynamicMemberLookup` | 有一个 subscript（实例或 static），自己的第一个参数标签是 `dynamicMember` | 标签从 subscript 节点自己的 `labelList` 读，不在整棵树里搜：局部类型的上下文是声明它的函数，整树搜索会先碰到函数的标签（提案 [0062](../../Evolutions/0062-local-type-context-names.md)） |
| `@dynamicCallable` | 有名为 `dynamicallyCall` 的实例或 static 方法 | 不核对参数标签 `withArguments:` / `withKeywordArguments:` |
| `@globalActor` | `conformingProtocolNames` 里有 `GlobalActor` 或以 `.GlobalActor` 结尾的名字 | 按字符串后缀比较，别的模块里同名的协议也会命中；遵循来自 indexer 在本镜像读到的遵循记录 |
| `@objc(Name)` / `@_objcRuntimeName(Name)` | `TypeDefinition.customObjCClassName`，由 `index(in:)` 从 class metadata 读出：哪个拼写取决于类的对象模型 | 只覆盖改了 ObjC 名字的类；没改名的 ObjC 子类不在这里出 `@objc`（提案 [0052](../../Evolutions/0052-objc-custom-class-name.md)，[CustomObjCClassNames.md](../CustomObjCClassNames.md)） |

**只看类型自己的成员。** `buildBlock`、`subscript(dynamicMember:)`、`dynamicallyCall` 写在 extension 里时看不到：indexer 把 extension 放在自己的桶里，不挂在定义上，这样的类型印出来不带属性。早先的版本还读 `TypeDefinition.extensions`，但那里从来没有东西，提案 [0066](../../Evolutions/0066-concurrent-definition-printing.md) 删掉了这些读取。

`@frozen`、`@MainActor` 这类别的类型属性不由本模块推断。

## 重要类型

- `TypeAttributeInferrer`：唯一被库使用的类型，无状态，`infer(for:)` 返回排好序的 `[SwiftAttribute]`（按 `SwiftAttribute` 的 raw value 排）。
- `MemberAttributeInferrer`：`detectFromThunkNode(_:)` 认 `.objCAttribute` / `.nonObjCAttribute` 子节点，`detectFromMethodFlags(_:)` 认 `MethodDescriptorFlags.isDynamic`。库内没有调用方，同样的事实由 `SwiftDeclaration` 在索引时直接写进成员的 `attributes`：`ThunkAttributeMatcher` 匹配 `@objc` / `@nonobjc` / `distributed` thunk，`MemberDefinitionBuilder` 读 `isDynamic`。
- `SwiftAttribute`（`SwiftDeclaration`）：属性的枚举，类型级与成员级共用。

## 关键契约

- **推断结果不存回定义**：打印不写定义，这是多个任务能同时打印同一定义的前提（提案 [0066](../../Evolutions/0066-concurrent-definition-printing.md)）。每次打印推断一次，代价是几次线性扫描。
- **推断前定义要先 `index(in:)`**：成员与 `customObjCClassName` 都是索引时填的，没索引的定义推不出任何成员级证据。打印器在打印头部之前会索引；测试要手动调。
- **源码层面的事实要进索引，不要加在这里**：本模块只做「看成员下结论」的轻判断。需要跨镜像、读 Mach-O 的推断（比如字段类型是不是别的镜像的 property wrapper）放在定义的 `index(in:)` 里，见 [SwiftDeclarationIndexer](SwiftIndexing/SwiftDeclarationIndexer.md#契约与陷阱)。

## 测试锚点

- `Tests/SwiftAttributeInferenceTests/TypeAttributeInferrerTests.swift`：各判据的正反例，用手造的定义和节点；`detectDynamicMemberLookupEmptyLabelList` 钉住空标签列表不误判。
- `Tests/SwiftAttributeInferenceTests/MemberAttributeInferrerTests.swift`：两个成员级判据。
- `SwiftFixtureIndexingTests`（`Tests/SwiftIndexingTests/`）的 `propertyWrapperAttr`、`resultBuilderAttr`、`dynamicMemberLookupAttr`、`dynamicCallableAttr`、`structTestNoTypeAttr`：在 SwiftFixture 的真实类型上索引后推断。

## 相关文档

- [SwiftDeclaration.md](SwiftDeclaration.md)：`TypeDefinition`、`SwiftAttribute`，以及成员级属性的来源。
- [SwiftPrinting.md](SwiftPrinting.md)：类型头怎么打印。
- [CustomObjCClassNames.md](../CustomObjCClassNames.md)：改名类的两种属性拼写。
