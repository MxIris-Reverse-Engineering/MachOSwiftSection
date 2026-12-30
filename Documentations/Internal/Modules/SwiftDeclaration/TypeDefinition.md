# `TypeDefinition`

> 类型参考文档（type reference），属于 [SwiftDeclaration 模块](../SwiftDeclaration.md)，随代码维护。读者：维护者。
> 文件：本体 `Sources/Declaration/SwiftDeclaration/Model/Definitions/TypeDefinition.swift`；索引代码 `Indexing/TypeDefinition/` 下的十二个扩展；`Indexing/DefinitionIndexing.swift`。

## 它是什么

`TypeDefinition` 是声明模型里的一个 nominal type（struct、enum、class）：名字、嵌套关系、字段、成员、从二进制里交叉推出来的源码事实，以及成员的打印顺序。`SwiftIndexing` 的 `SwiftDeclarationIndexer` 在 `prepare()` 里为每个类型描述符造一个；字段与成员则等定义第一次被打印时，由它自己的 `index(in:)` 补上。下游的打印、diff、特化、attribute 推断都读它。

本体文件只有存储属性、三个 `init`（两个 `package` 的指定构造器——一个收解析好的 `TypeContextWrapper`，一个给测试直接收描述符引用——和一个 `public` 的 `async` 便利构造器）、`materializedTypeContext(in:)` 与打印头部用的 `attributeArgument(for:)`，不含任何索引逻辑。索引代码全在 `Indexing/TypeDefinition/`（提案 [0114-swift-declaration-model-indexing-layout](../../../Evolutions/0114-swift-declaration-model-indexing-layout.md)）：新的索引步骤放进那里，不要写到 `TypeDefinition.swift` 旁边。

## 持有描述符引用，不持有解析好的 wrapper

`typeContextDescriptorWrapper` 存的是**描述符引用**，不是完整的 `TypeContextWrapper`；构造器收下完整 wrapper 只取它的引用，调用方解析好的 wrapper 在构造返回时就释放。完整 wrapper（连同 trailing objects）按需经 `materializedTypeContext(in:)` 重建（提案 [0002](../../../Evolutions/0002-declaration-model-descriptor-slimming.md)，声明模型瘦身）。`ExtensionDefinition.protocolConformanceDescriptor` 与 `ProtocolDefinition.protocolDescriptor` 是同一个规矩。

> **materialization 纪律**：一次操作（索引它、打印它、特化它）至多 materialize 一次，用局部变量串下去。**不要写成每次访问都重建的 computed property，也不要把结果缓存回定义上**——缓存等于按浏览顺序把瘦身省下来的内存重新攒回来。`DeclarationModelInstanceSizeTests` 盯着实例尺寸上限。

模型的设计张力就在这里：它要够打印一份完整接口，又不能钉住 Mach-O。索引完之后宿主可能只想拿一张类型表做界面，这时还抱着解析好的 wrapper 和整张符号表就说不过去了。

## 成员装在按需分配的盒子里

八个成员数组（`variables`、`functions`、`subscripts`、三个 `static…`、`allocators`、`constructors`）、`orderedMembers` 与 `deallocatorSymbol`、`destructorSymbol` 不是定义自己的存储属性，而是一个私有 `final class MemberStorage` 里的字段，定义只持有一个可选引用；对外仍是同名的 `public package(set)` 计算属性，没有盒子时读成空值（RuntimeViewer 提案 `0127-index-memory-slimming`「索引瘦身」）。没被打印过的类型从没写入成员，这十一个空字段原来也各占实例里的位置。`types`、`protocols`、`wrappedProperties`、`objcProtocolNames`、`fields` 留在定义本身。

写入空值不分配盒子；修改（`append` 之类）经 `_modify` 加 key path 下标落到盒子自己的数组上，不复制整个数组。`_modify` 带下划线，是因为正式的 coroutine accessor 在 Swift 6.4 里还是实验特性。`DefinitionMemberStorageTests` 钉住「没写过就没有盒子、读写如前」（测试经 `package` 的 `hasAllocatedMemberStorageForTesting` 查有没有盒子），`DeclarationModelInstanceSizeTests` 的上限随之收紧到 `TypeDefinition` 336、`ExtensionDefinition` 176 字节。**新加的成员数组放进盒子**，除非它在构建时就总会写入。

## 构造时定死的事实

有两样事实在构造时从描述符算一次、存成 `let`，`SwiftDeclarationIndexer.prepare()` 一返回整张表就都有值，宿主可以逐行标注而不必等任何定义被索引，也不必抱着 Mach-O：

- **`exportStatus`**：描述符的符号在不在镜像的 export trie 里。判定规则、四个「没有结论」的态与两个对外投影见 [`ExportStatus`](ExportStatus.md)。走便利构造器时，镜像的符号索引还没建就会当场建（`SwiftSymbolIndexStore.storage(in:)` 是 get-or-build）；走 `prepare()` 时索引早已建好，整趟判定不到准备时间的 1%。
- **`attachedMacros`**：源码给类型挂了哪些宏，从宏展开留在二进制里的东西认出来（提案 [0093-observable-macro-folding](../../../Evolutions/0093-observable-macro-folding.md)）。类里有类型正是 `Observation.ObservationRegistrar` 的 `_$observationRegistrar` 字段、又没有 SwiftData `@Model` 留下的 `_$backingData`，就记 `.observable`。规则只读字段记录（SwiftInspection 的 `ObservableMacroRecognition`），所以剥过符号的镜像照样认得出。`SwiftAttachedMacro` 用 struct 加静态成员而不是 enum，以后识别别的宏，宿主的 `switch` 不会编不过。

特化出来的定义（`isSpecialized == true`）沿用泛型定义的这两个值：同一个描述符，同一个事实。

## 每个定义只索引一次，可以被并发打印

七个定义（`TypeDefinition`、`ProtocolDefinition`、`ExtensionDefinition`、`ObjCProtocolDefinition` 与三种 ObjC 导入定义）的 `index(in:)` 都是**同步**函数，都经 `DefinitionIndexing` 执行（提案 [0066-concurrent-definition-printing](../../../Evolutions/0066-concurrent-definition-printing.md)）。进程级一把锁守着两样东西：一张「正在索引」的表（按 `ObjectIdentifier(定义)`），和每个定义自己的 `hasCompletedIndexing`。首个调用者认领后在自己的线程上跑完索引体；同时到来的调用者在认领者的 promise（复用 MachOCaches 的 `SharedCacheBuildPromise`，载荷是 `Result`）上阻塞等待，拿到同一个结果。索引体抛错时定义回到未索引、错误交给全部等待者，下次调用重试。`isIndexed` 是只读的计算属性，读的就是锁下的那个标志。用一把全局锁而不是每个定义一把，是因为每定义一把锁就是每定义一次堆分配，正是瘦身要省掉的。

阻塞等待不会死锁，靠两条前提，改索引时要守住：

- **索引体里没有 `await`**。函数签名是同步的，由编译器保证：认领者在认领与交付结果之间不会被挂起。
- **索引体不去索引别的定义**。它只经 `SharedCache` 一族读镜像，而这些缓存都在 `SwiftDeclaration` 之下的模块里，构建闭包按依赖方向根本够不到定义。认领或等待时如果当前线程正在跑某个索引体，`precondition` 直接 trap，免得等待成环。

打印期也不写定义：类型级 attribute 由打印器每次推断成局部变量，不存回 `TypeDefinition`。所以在 `MachOImage` 读者下，同一个 printer 实例可以被多个任务同时调用，包括同时打印同一个定义、父类型与它的嵌套子类型（`ConcurrentDefinitionPrintingTests`）。`MachOFile` 读者还没有放行：它的读取已经不再共用一个 `FileHandle` 的位置（改从 MachOKit 打开文件时做的映射 `fileBytes` 读），但还没有人对着上面这些检查在它上面跑过并行打印。`specialize(...)` 往泛型定义的 `specializedChildren` 追加时持有一把自己的锁（在 `SwiftSpecialization`，见 [`TypeDefinition+Specialization`](../SwiftSpecialization/TypeDefinition+Specialization.md)），可以与同一定义上对这个列表的读取并行。

## `index(in:)` 的十二个扩展

主干在 `+Indexing`，`index(in:)` 串起来的其余十一件互不相干的事每件一个文件，主干只剩调用顺序：

| 文件 | 负责 |
|---|---|
| `+Indexing` | `index(in:)` 主干、字段记录 → `FieldDefinition`、accessor 组回折到字段、源码给类起的 ObjC 运行时名字（`customObjCClassName`） |
| `+InitAccessors` | SE-0400 init accessor 初始化哪些字段的推断 → `VariableDefinition.initializedFieldNames`（规则在 SwiftInspection 的 `InitAccessorFieldInference`） |
| `+ClassDispatch` | vtable / override / defaultOverride 三张表 → `ClassDispatchLookups`；另为本类每个 `Tq` 能命名的 vtable 槽造一个替身成员符号 |
| `+MemberIndexing` | 六类成员与两个 `deinit` 符号；实现符号缺席的 vtable 成员用替身补上 |
| `+ThunkAttributes` | `@objc` / `@nonobjc` / `@distributed` 的交叉引用（经 `Building/ThunkAttributeMatcher`） |
| `+ObjCMembers` | 类自己的 ObjC 方法表 join 到成员上：`@objc`、`override`、显式 selector（经 `Building/ObjCMemberMatcher`） |
| `+FinalRecovery` | 提案 [0006](../../../Evolutions/0006-final-keyword-and-lazy-accessor-type-recovery.md) 的 `final` 恢复与它的四道门；这个类能不能作证先问 SwiftInspection 的 `Class.canRecoverFinalMembers(in:)`，Swift 5.0 之前的文件里多数类不能 |
| `+AccessLevels` | 成员与存储属性的访问级别（规则在 SwiftInspection 的 [`AccessLevelRecovery`](../SwiftInspection/AccessLevelRecovery.md)，填写在 `Building/MemberAccessLevels`） |
| `+SynthesizedMembers` | 自动合成成员（`Equatable`、`Hashable`、`Codable` 等）在类型体里的副本去重，保留 conformance extension 上那份 |
| `+WrappedProperties` | property wrapper 用法的恢复 |
| `+ObservableMacro` | `@Observable` 展开的恢复 → `observableMacroExpansion`（规则在 `Building/ObservableMacroExpansionRecovery`） |
| `+ObjCProtocols` | 类的 `class_ro_t` 列出的 ObjC 协议 → `objcProtocolNames`（经 `Building/ObjCProtocolNameBuilder`） |

主干的调用顺序：

```text
index(in:)
└─ DefinitionIndexing.index                  // once per definition, waiters share the result
   └─ runIndexingPass(in:)
      ├─ indexedFieldDefinitions(in:)        // field records → FieldDefinition
      ├─ classDispatchLookups(in:)           // vtable / override tables, Tq stand-ins
      ├─ indexMembers(...)                   // members from symbols, stand-ins supplemented
      ├─ foldStoredPropertyAccessors(...)    // accessor groups back onto their fields
      ├─ recoverInitAccessorFieldNames(...)
      ├─ applyThunkAttributes(...)           // @objc / @nonobjc / distributed
      ├─ customObjCClassName                 // @objc(Name) / @_objcRuntimeName
      ├─ applyObjCThunkAttributes(to:...)    // @objc on the stored fields
      ├─ applyObjCMembers(fields:in:)        // ObjC method table joins, stored fields included
      ├─ recoverFinalMembers(...)            // only when the dispatch tables allow it
      ├─ recoverAccessLevels(...)            // reads @objc and override, writes the members
      ├─ deduplicateSynthesizedProtocolMembers()
      ├─ orderedMembers                      // classOrdered or offsetOrdered
      ├─ recoverWrappedProperties(in:)
      ├─ recoverObservableMacroExpansion(in:)
      └─ applyObjCProtocolAdoption(in:)
```

**这个顺序是有约束的，不能随手调**：`final` 恢复要在 `applyThunkAttributes` 与 `applyObjCMembers` 之后（两者都给它 `@objc` 证据，它据此排除 `@objc dynamic`），且在 `orderedMembers` 之前（那一步会把成员值复制走）；访问级别的恢复同样夹在这两者之间，它拿 `@objc` 与 `override` 决定哪些成员不能凭符号没导出下结论；init accessor 的推断同样要在 `orderedMembers` 之前，紧跟在字段回折之后；合成成员去重要在 `applyThunkAttributes` 之后，带 attribute 的用户覆写才会和类型体里那份一起被去掉；wrapped property 恢复要在字段回折与成员构建都完成之后；`@Observable` 展开的恢复又要在它之后，wrapper 的存储字段不归宏。每个步骤方法的 doc comment 各自写明了自己依赖什么。

`Indexing/Building/` 里的构件按角色取后缀（提案 [0115-swift-declaration-type-naming](../../../Evolutions/0115-swift-declaration-type-naming.md)）：造出新东西的叫 `…Builder`，拿二进制里另一处的证据（thunk 符号、ObjC 方法表、override 描述符）对到已建好的成员上的叫 `…Matcher`，补回二进制丢掉的事实的叫 `…Recovery`；不用 `…Application`，它会被读成「应用程序」。`TypeDefinition+ThunkAttributes` 与 `ExtensionDefinition+ThunkAttributes` 共用 `ThunkAttributeMatcher`，两个 `+ObjCMembers` 共用 `ObjCMemberMatcher`。

## 成员从符号建，替身补上缺席的那些

成员定义是符号驱动的：`FunctionDefinition.symbol`、`Accessor.symbol` 都不是可选值，`MemberDefinitionBuilder` 的每个构造点都从一个 `DemangledSymbol` 出发。存进模型前一律 detach（见 SwiftSymbols 的 [`DemangledSymbol`](../SwiftSymbols/DemangledSymbol.md)）。有两个例外来源，二进制里没有实现符号，替身符号按实现符号的样子造，所以导出判定、ObjC 方法表 join、ABI 身份都不用分支。

**vtable 槽**（详见 [DescriptorOnlyVTableMembers.md](../../DescriptorOnlyVTableMembers.md)）。library evolution 模块只导出 public class 方法的 `Tj` / `Tq`，实现符号是 local 的；镜像的 local 符号被剥掉之后（系统 dyld shared cache 里的 AppKit、`strip -x` 过的二进制）这些成员没有符号可建。`classDispatchLookups` 为本类每个 `Tq` 能命名、实现指针非 null 的槽造一个替身符号：名字是 `Tq` 名去掉后缀（实现函数本来的 mangled name），偏移是实现偏移（async 方法再跳到函数入口）。`indexMembers` 经 `ClassDispatchLookups.supplementing(_:in:)` 只补真实符号没有声明的成员。ABI 墓碑、modify / read 协程、override 槽不补。打印时 class 的 vtable 成员（有槽号的成员）按槽号排在最前（`OrderedMember.classOrdered` 先取 `vtableOrdered`，其余按偏移）。

**优化构建**（详见 [ThunkOnlyObjCMembers.md](../../ThunkOnlyObjCMembers.md)，提案 [0077](../../../Evolutions/0077-thunk-only-objc-members.md)）。整模块优化会把 internal 成员的实现符号删掉，只留下同一个成员的另一个入口：`@objc` 成员只剩它的 ObjC thunk（`$s…To`，函数体内联在里面），class 的 initializer 只剩 initializing entry point（`…fc`，allocating entry point 内联进了调用方），Swift 6.4 连它也只剩函数签名特化副本（`…fcTf…`）。`StandInMemberSymbolBuilder` 从这几种入口造替身，规则与 `Tq` 替身相同：名字与成员树照实现符号的样子（thunk 去掉 `To` 与 `objCAttribute`，initializing entry point 把 `constructor` 改写成 `allocator`、`fc` 换成 `fC`，特化副本先去掉 `Tf…` 后缀再照 initializing entry point 处理），偏移是镜像里留下的那个入口。类成员经 `StandInMemberSymbolBuilder.TypeMembers`，extension 成员经 `supplementingExtensionMembers`，都排在真实符号与 `Tq` 替身之后，只补没人声明的成员；去重键 `declaredEntityKey(of:)` 三种替身共用。

## ObjC 方法表给出的成员事实

`FunctionDefinition` / `VariableDefinition` / `SubscriptDefinition` / `FieldDefinition` 各有一个 `objcMember: ObjCMember?`：这个成员实现的 ObjC 方法，含 selector、是否类方法、覆写的祖先（可空）、证据档位、selector 是否为源码里 `@objc(name)` 写出的。它由 `Building/ObjCMemberMatcher` 从 `SwiftThunkAnalysis.ObjCMembers` 的表 join 上来：函数按自己的符号名，属性与下标先按 getter 再按任一 accessor 符号，`init` 按 allocator 符号换 initializer 后缀。join 发生在两处：这里的 `applyObjCMembers`（`applyThunkAttributes` 之后、`recoverFinalMembers` 之前），以及 `SwiftDeclarationIndexer.indexExtensions()`（`__C` 类的 extension 与本镜像 Swift 类的 extension，见 [`ExtensionDefinition`](ExtensionDefinition.md)）。详见 [ObjCMemberRecovery.md](../../ObjCMemberRecovery.md)。

- **前两档**（`To` thunk 符号、thunk 代码引用到实现）是 join 上的：`isOverride` 与 `isClassMember` 都 OR 上 `objcMember?.isJoinedOverride`（覆写的类方法必须打 `class`）；联结上的成员缺 `.objc` 属性就补上（OS 框架 strip 掉了 `To` thunk 符号，方法表是 `@objc` 的唯一证据）；打印器在 `hasExplicitSelector` 时打 `@objc(selector)`。
- **第三档**（只按名字）：表联结不上的覆写方法**始终**按名字归属一次，结果照样写进 `objcMember`（`evidence == .selectorName`），但**不写 `attributes`**——紧跟其后的 `final` 还原会把 `@objc` 读成 `@objc dynamic` 的证据，而用不用这一档是消费者还没下的裁决。定义自己的 `isOverride` / `isClassMember` 只认前两档。
- **消费者的裁决**：`resolvedObjCMemberFacts(trustingSelectorNameEvidence:)`（`ResolvedObjCMemberFacts.swift`）按裁决一次性给出 `attributes` / `isOverride` / `isClassMember` / `isFinal`；打印器传 `SwiftDeclarationPrintConfiguration.infersObjCOverridesFromSelectorNames`。

这些事实**不进** ABI 快照。

类对 ObjC 协议的遵循没有 conformance record：`objcProtocolNames` 是类的 `class_ro_t` 列的协议（同模块 extension 写的也在里面），在 `index(in:)` 末尾读，去掉了某个 Swift 遵循隐含的 ObjC 协议；同样不进 ABI 快照。详见 [SwiftDeclaredObjCProtocols.md](../../SwiftDeclaredObjCProtocols.md)。

## property wrapper：`wrappedProperties`

`index(in:)` 在字段与成员都建好之后算出 property wrapper 的用法（提案 [0041-interface-hides-compiler-synthesized-members](../../../Evolutions/0041-interface-hides-compiler-synthesized-members.md)）。每个存储字段 `_x`，只要它的 nominal 类型有 `wrappedValue` accessor，就记一条 `WrappedPropertyDefinition`。查 `wrappedValue` 先查本镜像符号索引（internal wrapper 也算），再经 `SwiftDeclarationRendering.PropertyWrapperTypeCatalog` 查本镜像与依赖闭包各镜像的导出 trie（SwiftUI 的 `@State` 用在 app 里）。一条记录含：

- 属性名，`_x` / `$x` 的名字。
- attribute 类型节点：wrapper 恰一个泛型实参且等于被包装类型时省略实参。比较用 SwiftInspection 的 `StoredTypeMatching.declaredType(_:matchesStoredType:)`，撇开 `sending`：编译器 mangle 声明自身的函数类型时不写它，字段记录里照写。
- 来源：`x` 自己的 accessor 符号还在就是 `declaredMember`；被 strip 了就是 `synthesized(declaredTypeNode:hasSetter:)`，类型由 wrapper 的 `wrappedValue` 类型代入 `_x` 的泛型实参得到。

`fields` 与 `variables` 里的 `_x`、`$x` 原样保留——diff 与 snapshot 的记录来自它们——只有 interface 打印器改按这张表渲染。目录由 `SwiftDeclarationIndexer.prepare()` 用索引配置里的 `dependencySearchPaths` 登记，作为 eviction group `.propertyWrapperCatalog` 的缓存随索引器一起释放；没登记过的镜像退化成查系统 cache。

## `@Observable`：`observableMacroExpansion`

`@Observable` 分两层进模型（提案 [0093-observable-macro-folding](../../../Evolutions/0093-observable-macro-folding.md)）：类型级的 `attachedMacros` 在构造时定（见上文），宏生成的 `extension X: Observation.Observable {}` 由索引器记上 `ExtensionDefinition.generatingMacro`；展开的内容由 `index(in:)` 在 wrapped property 恢复之后算出，即 `observableMacroExpansion`：

- 哪些 `_x` 是被跟踪属性 `x` 的存储、来源（`x` 的 accessor 还在镜像里是 `declaredMember`，否则 `synthesized`）与认定它的证据。
- 哪些存储的 `var` 是 `@ObservationIgnored`。
- 宏生成的方法，按名字、参数标签与形状认：`access(keyPath:)`、`withMutation(keyPath:_:)` 是泛型、第一个参数是 `KeyPath`；`shouldNotifyObservers(_:_:)` 是泛型、两个参数。源码在同名下写的别的形状（无参的 `shouldNotifyObservers()`、`access(keyPath: String)`）是源码自己的，宏会在旁边另加自己的那份。以前只比名字与标签，这样的方法在折叠形态里被藏掉了（代码体检第 6 条）。

**`_x` 归不归 `x`**：成员 `x` 的类型与 `_x` 不同时不归（`weak` 之类的引用存储先剥掉，`sending` 照上面撇开；SwiftUI 的 `makeFileCoordinator` 就是这种）。证据依次是：`x` 的 init accessor；镜像里成员 `x` 的 setter 或 `_modify`；初始值表达式挂在 `x` 名下。`_x` 自己有初始值表达式、或 `_x` 有 accessor 而 `x` 一个都没有，把它排除；什么都没有时只凭存储字段名认作被跟踪，这一档会把 `@ObservationIgnored var _y` 读成被跟踪的 `y`。镜像带不带本地符号不分流：系统框架链接时 dead-strip，SwiftUI 带本地符号却没有 init accessor，缺了不代表没有。

初始值表达式不进成员桶；init accessor 进了（它是所属属性的 `AccessorKind.initAccessor`，见下文）。这里两者都用 `symbols(of: .initAccessor)` / `symbols(of: .initializer)` 按 kind 筛，先比名字再比上下文——按 kind 的索引对每个符号都记一行，进不进成员桶都不影响它。初始值表达式只在 accessor 定不下来时才查，每个类最多一次。和 wrapped property 一样，`fields`、`variables`、`functions` 原样保留，只有 interface 打印器按这份描述折叠。

## 访问器种类与 init accessor（Swift 6.4）

`AccessorKind` 除 get / set / read / modify 外还有 SE-0507 的 `borrowAccessor` / `mutateAccessor`（符号后缀 `vb` / `vz`）。只声明了这两种访问器的属性、下标与协议要求没有 getter 符号，所以 `MemberDefinitionBuilder` 把 getter 与 `borrow` 都当作「读访问器」来选声明节点；打印出的访问器块由 `hasBorrowAccessor` / `hasMutateAccessor` 决定（`{ borrow mutate }`），旁边编译器为满足协议合成的 getter / setter 不盖掉它们。`yielding borrow` / `yielding mutate`（SE-0474）还没有接。提案 [0070-borrow-accessors-and-suppressed-associated-types](../../../Evolutions/0070-borrow-accessors-and-suppressed-associated-types.md)。

SE-0400 的 init accessor 是 `AccessorKind.initAccessor`（符号后缀 `vi`，提案 [0094-init-accessor-recovery](../../../Evolutions/0094-init-accessor-recovery.md)）：

- 编译器把它的访问级别写死为 `internal`，只有 `@usableFromInline` 的才导出，所以优化过、链接时 dead-strip 的镜像里通常只剩导出的那几个，`hasInitAccessor == false` 不说明源码里没有。
- 它在同名那组 accessor 里排最后（`accessors.first` 代表属性，例如它的 witness table 偏移），不参与成员排序（`OrderedMember.minSymbolOffset`：镜像留不留它随构建而变），也不算 `final` 恢复的证据（它从不进 vtable）。
- 声明节点照旧取 getter 或 `borrow`；名字与某个存储字段相同的组照旧回折到字段上（同名的组不止一个时只折一个：两个文件可以各有一个 `private` 的同名属性，字段记录又不带判别符，所以取类型与字段相同的那组，其余仍是计算属性，见 `MemberDefinitionBuilder.storedPropertyIdentities`；枚举的字段是 case，不参加，`case title` 旁边的 `var title` 仍是属性）——SwiftUICore 为兼容旧客户端，在已改回存储属性的 `_GeometryActionModifier.value` 上留了一个同名函数。
- 二进制不记录 `@storageRestrictions`：`initializedFieldNames` 只在类型有名叫 `_<属性名>`、类型与属性相同的存储字段时给出 `["_<属性名>"]`，其余为 `nil`，`accesses:` 从不还原。类型照 `StoredTypeMatching` 比：`weak` / `unowned` 先剥掉，`sending` 撇开。比较的类型取 init accessor 自己的符号，不取 getter 的：getter 可能被 `@_silgen_name` 钉在旧 mangling 上（SwiftUICore 的 `_GeometryActionModifier2.value` 少了 `@Sendable`）。
- 规则在 SwiftInspection 的 `InitAccessorFieldInference.initializedFieldNames(ofInitAccessorSymbol:fieldNamed:)`；dump 直接读字段记录、对同一个符号套用同一条规则。`StoredTypeMatching` 也在 SwiftInspection，`@Observable` 展开的恢复与 wrapper attribute 的写法共用它。

这个推断**不进** ABI 快照；init accessor 本身进（`|acc:` 标签里的 `init`，快照格式 13）。

## 陷阱

- **`extensions` 没有人填**，一直是空的。要一个类型在本镜像里的 extension，按 `typeName.extensionName` 去查 indexer 的 `typeExtensionDefinitions` 与 `conformanceExtensionDefinitions`。
- **读成员前先 `index(in:)`**：`prepare()` 之后定义只有名字、嵌套、`exportStatus`、`accessLevel` 与 `attachedMacros`，成员的级别要索引之后才有。测试里手动调，打印器第一次打印时自动调。
- **源码层面的推断写在 `index(in:)` 里**，不挂在 `SwiftInterfaceBuilder` 上：RuntimeViewer 不经过 builder。
- **按名字查定义用完整的 `name` 或 `declaredNameForTesting`**，不用 `currentName`（打印名的最后一段，局部类型的会是所在函数签名的尾巴），见 [`DefinitionName` 一族](../SwiftDeclaration.md#名字按结构比较)。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `DeclarationModelInstanceSizeTests`（SwiftIndexingTests） | 定义的实例尺寸上限，防止把 materialize 的结果缓存回定义 |
| `DefinitionMemberStorageTests`（SwiftIndexingTests） | 成员盒子：没写入就不分配，读写与原来的存储属性相同 |
| `ConcurrentDefinitionPrintingTests`（SwiftPrintingTests） | 同一 printer 并发打印同一定义、父子定义 |
| `WrappedPropertyRecoveryTests`、`ObservableMacroRecognitionTests`、`ObservableMacroExpansionRecoveryTests`、`InitAccessorIndexingTests`（SwiftIndexingTests） | 三种源码事实的恢复 |
| `MemberIdentityRecoveryTests`、`OverrideRecoveryPredicateTests`、`SpecializedInitializerNameTests`（SwiftIndexingTests） | 成员身份、override 判定、特化 initializer 的名字改写 |
| `DescriptorOnlyVTableMemberTests`、`ThunkOnlyObjCMemberTests`、`ObjCMemberRecoveryTests`（SwiftInterfaceTests） | 两类替身成员与 ObjC 方法表事实 |
| `SymbolTableRetentionTests`（SwiftInterfaceTests） | 存进模型的符号已 detach |

## 相关文档

- [SwiftDeclaration.md](../SwiftDeclaration.md)：所属模块的总结。
- [`SwiftDeclarationIndexer`](../SwiftIndexing/SwiftDeclarationIndexer.md)：谁造定义、什么时候造。
- [DeclarationModelMemoryFootprint.md](../../DeclarationModelMemoryFootprint.md)、[DescriptorOnlyVTableMembers.md](../../DescriptorOnlyVTableMembers.md)、[ThunkOnlyObjCMembers.md](../../ThunkOnlyObjCMembers.md)、[ObjCMemberRecovery.md](../../ObjCMemberRecovery.md)、[SwiftDeclaredObjCProtocols.md](../../SwiftDeclaredObjCProtocols.md)。
