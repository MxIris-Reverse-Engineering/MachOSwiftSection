# `ObjCClassHierarchy`

> 类型参考文档（type reference），属于 [SwiftObjCInterop 模块](../SwiftObjCInterop.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftObjCInterop/ObjCClassHierarchy.swift`；本文连带讲 `ObjCClassMethodIndex.swift`、`ObjCAncestorResolver.swift`、`SwiftClassObjectIndex.swift`、`SwiftClassWithoutClassObjectIndex.swift`、`ObjCRuntimeNames.swift`。

## 它是什么

`ObjCClassHierarchy` 是成员恢复需要知道的、ObjC 一侧关于一个类的全部事实（提案 [0047](../../../Evolutions/0047-objc-ancestor-override-recovery.md)、[0048](../../../Evolutions/0048-objc-member-selector-recovery.md)）：

- `className`：`class_ro_t` 名，ObjC 声明的类是裸名（`NSGlassEffectView`），Swift 类是 mangled 运行时名（`_TtC7SwiftUI21CustomMarkedSliderCell`）；
- `methods`：类自己的方法，实例与类方法都有，含同一镜像里以它为目标的 category（Swift 带 `@objc` 成员的 `extension` 编出来就是一个），IMP 以偏移或地址给出（`ImplementationLocation`）；
- `ancestors`：父类链，近的在前，每个祖先带它实现的 selector 集合（自己的方法表，加上链接器或 dyld 附加到它上面的 category）与它采纳的协议的 selector；
- `adoptedProtocolSelectors`：类自己与它的 category 采纳的 `@objc` 协议的 selector，连同这些协议继承的、必需与可选的都算；
- `isAncestorChainComplete` / `unresolvedAncestorName`：链在根类之前断了没有、断在谁那里。

类自己表里的一个 selector，祖先也实现了，就是 override；某个采纳的协议声明了，就是 witness，selector 取协议要求的。祖先采纳的协议也算：遵循是继承的，子类的成员满足祖先协议的要求时同样取要求的 selector（`NSTableView` 的 `NSDraggingSource` 之于子类的 `draggingSession(_:movedTo:)`）。

**链断了不推翻已有的判断。** 读到的那些祖先给出的结论照旧成立，只是「不是 override」降级成「证明不了是 override」；`AdoptedProtocolSelectors.isComplete` 为假时，集合里没有的 selector 是**未知**，不是没有。消费者据此决定能不能下「不是继承来的」这种否定结论（见 [`ObjCMembers`](../SwiftThunkAnalysis/ObjCMembers.md#显式-selector-的判定)）。

这个值刻意与读取器无关：已经索引过镜像 ObjC 元数据的宿主经 `ObjCClassHierarchyProviding` 用自己手里的东西造它，否则由 `ObjCClassMethodIndex` 直接从 Mach-O 读。

## 接缝：`ObjCClassHierarchyProviding`

```swift
final class HostIndexer: ObjCClassHierarchyProviding {
    func objcClassHierarchy(forClassNamed runtimeName: String) -> ObjCClassHierarchy? {
        // Build it from the host's own ObjC index; nil hands the class
        // back to the library's reader.
    }
}

ObjCClassHierarchyProviderStore.shared.register(hostIndexer, for: machO)
```

- **按镜像登记**：消费它的是 `TypeDefinition.index(in:)`，看不到 indexer 的配置，所以宿主按镜像装、消费方按镜像取，和 `PropertyWrapperTypeCatalogStore` 同一个形状。
- **弱持有**：provider 通常是宿主自己的索引器对象，宿主丢掉镜像后 store 不能是它活着的原因；provider deinit 了的登记读作不存在。协议因此是 class-constrained。
- **回退**：没人登记的镜像、provider 答 `nil` 的类，都由库自己的读取器回答。
- 现有的 provider：本库与 RuntimeViewer 里目前都没有登记 provider 的宿主，镜像都由库自己的读取器回答。原来 SwiftIndexing 有一个包装 `ObjCIndexing.ObjCInterfaceIndexer` 的 `ObjCInterfaceIndexerClassHierarchyProvider` 和 indexer 上转手登记的 `registerObjCClassHierarchyProvider(_:)`，都没有调用方；MachOObjCSection 的索引器改为只留记录、成员打印时按需解析之后（RuntimeViewer 提案 `0127-index-memory-slimming`「索引瘦身」），适配器每问一个类都要现解析整条父类链，两者一起删除。宿主要接 ObjC 索引器，自己实现这个协议：从 `classInfoChain(forName:in:)` 取 info 链，经 SwiftIndexing 的 `ObjCClassHierarchy.init(classInfoChain:categoryInfos:isAncestorChainComplete:)` 一行转换（见 [SwiftIndexing.md](../SwiftIndexing.md)）。

## 库自己的读取器：`ObjCClassMethodIndex`

每个镜像的急切部分只有两趟：扫 `__objc_classlist`，每个 class object 只读 `class_ro_t` 的名字，建「运行时名 → class object」表，以及 Swift 类的「全名 → 运行时名」表（`TypeDefinition` 知道自己的全名，ObjC 一侧按 `_TtC…` 归档）；扫 `__objc_catlist`，每个 category 只读目标类名。

**方法表按类惰性读取并记住**，所以镜像里的 clang 类不花钱，NSView 的两千个 selector 对 AppKit 的 173 个 Swift 子类只读一次。别的镜像里的祖先记在**那个镜像**的存储里（AppKit 与 SwiftUI 的类共用 libobjc 的 `NSObject`），按 class object 的偏移做 key：ObjC 读取器每跨一次父类都新造一个 `MachOFile`，按 UUID 归档的标识让共享缓存仍找到同一条。一个镜像被两个 dyld cache 收录时不能串用（`DyldCacheTwinImageTests`）。记忆还按 `ObjCAncestorResolver.identity` 区分：先装一个什么镜像都没有的 resolver、后换默认的，不能读回前一个的断链。

给别的镜像定义的类写的 category（SwiftUI 对 `NSView` 的）得到一个以目标类名命名的层级：category 的方法，加上读取器跟得过类指针时那个类的祖先。没有自己方法的类返回 `nil`，祖先也不走。

**跨镜像的父类怎么跟**：cache 镜像与进程内镜像直接沿父类指针进入别的镜像；独立文件的父类是 bind，交给镜像的 `ObjCAncestorResolver` 按名字到依赖镜像里找（提案 [0049](../../../Evolutions/0049-objc-ancestor-dependency-closure.md)），哪个依赖镜像都没定义时链停在那里并如实说明。宿主 provider 交来的层级同样断在 bind 处，`completingAncestors(of:in:)` 经同一个 resolver 补全，所以接缝与读取器在独立文件上得到同一条链。

## 按 Swift 名字找类

`runtimeNames(forSwiftClassQualifiedName:in:)` 把一个 Swift 全名换成运行时名，三处来源都算数：

- **`_TtC…` 运行时名**：demangle 出全名，由上面的急切表回答。
- **改过运行时名的类**（`SwiftClassObjectIndex`，提案 [0052](../../../Evolutions/0052-objc-custom-class-name.md)）：源码用 `@objc(Name)` 或 `@_objcRuntimeName(Name)` 改了名，运行时名 demangle 不出任何东西。它经类**元数据**配回描述符，从不经名字：静态发出的元数据就在 `__objc_classlist` 里，class object 就是 Swift 元数据，flag word 与描述符指针直接读（描述符指针是绝对指针，在文件里是 rebase 或 chained fixup、arm64e 上带签名，所以按字段自己的指针类型解析，`descriptor(in:)` 会拿到 cache 镜像存的未解码值）；父类在别的 resilience domain 的类（Resilient 策略）没有 class object，经描述符的单例元数据初始化找到 `ResilientClassMetadataPattern`，它带着同样的 flag word 和指向 `class_ro_t` 模板的相对指针。泛型类与有泛型祖先的类编译器不许改名，不找。只记录 `HasCustomObjCName` 位为真的类。**按名字查 Swift 类的 ObjC 侧查找，查不到时都回退到它**；只是祖先的镜像从不问 Swift 名字，也就从不建它。`@objc(Name)` 与 `@_objcRuntimeName(Name)` 怎么区分、为什么只在查不到时回退，见 [CustomObjCClassNames.md](../../CustomObjCClassNames.md)。
- **没有 class object 的 Swift 类**（`SwiftClassWithoutClassObjectIndex`，提案 [0078](../../../Evolutions/0078-objc-classes-without-class-objects.md)）：泛型类、Resilient 策略的类、Singleton 策略的类（实际上是有泛型祖先的类）不进 `__objc_classlist`，它们的 `class_ro_t` 从 Swift 元数据读出来。成员表读它们，SwiftIndexing 把它们作为 `ObjCSuppliedClass` 交给 MachOObjCSection 的索引器。泛型类的名字是不带私有鉴别符的全名加泛型参数（`Module.Box<A>`），两个文件里同名的 private 泛型类因此同名：两个都登记在全名下，成员表据此认定有歧义、不归属任何成员，按名字查不到任何一个（体检第 5 条：此前只留第一个，它的成员表被套到两个定义上）。它的 category：有泛型祖先的类的 `@objc` extension 指向它的元数据，能找到；有 resilient 祖先的类指向它的 stub，又列在 `__objc_catlist2` 里，现在读不到；泛型类的 extension 里 Swift 不许写 `@objc` 成员。见 [ClassesWithoutClassObjects.md](../../ClassesWithoutClassObjects.md)。

一个全名对应几个运行时名，就是同名 private 类，调用方不归属任何一个。

**反方向**，从运行时名读回 Swift 节点，走 `ObjCRuntimeNames`：`_TtP…` / `_TtC…`、改过的名字，以及别的写法。从文件里读，给别的镜像的 Swift 类写的 category 指向的不是 `_TtC…`，而是它绑定到的类元数据符号 `_$s…CN`；三种写法都由 SwiftInspection 的 `NodeTypeNaming.swiftClassNode(fromRuntimeName:)` 认，`dump` 的 category 行与 ObjC 成员表的所属名也用它。**不要写 `hasPrefix("_Tt")` 判断**：2026-11-16 体检第 4 条之前，这种 category 在 interface 里印成 `extension __C._$s…`，它的 witness 也一条都找不到。

`ObjCRuntimeNames.classRuntimeNamesByClassObjectOffset(in:)`（package）给出一个镜像 `__objc_classlist` 里每个 class object 的运行时名，按 class object 的偏移索引：SwiftThunkAnalysis 读 accessor thunk 时，类引用 rebase 到本镜像自己的类上，`swift_getObjCClassMetadata` 拿到的只是一个地址，靠它认出是哪个类（提案 [runtime-built-thunk-types](../../../Evolutions/0120-runtime-built-thunk-types.md)）。SwiftThunkAnalysis 因此不直接依赖 MachOObjCSection；表由它按镜像缓存。

`SwiftClassObjectIndex.runtimeNamesByClassDescriptorOffset(in:)`（package）按描述符的偏移给出 `__objc_classlist` 里每个非泛型 Swift 类的运行时名，改没改过名都在内；TypeRelationships 用它配对一个类的两面。它与改名类的索引是两张各自惰性的表：每个类都要读描述符和名字，只查改名类的调用方不该付这笔钱。没有 class object 的类不在里面，静态特化出的泛型类实例也略去。那些类采纳的 Objective-C 协议另由 `SwiftClassWithoutClassObjectIndex.adoptedProtocolRuntimeNamesByDescriptorOffset(in:)`（package）给出，同样按描述符的偏移：先是类数据里列的，再是指向它的 class stub 的分类里列的（类有 resilient 祖先时，同模块的 extension 采纳的协议在那里）。筛选用 `isSwift` 而不是 `isSwiftStable`：为旧系统编的文件里，class object 带的是旧 ABI 的标记。

## `ObjCAncestorResolver`

按 ObjC 运行时名把独立文件 bind 出去的父类（或 category 的目标类）跟进文件的依赖镜像。bind 名就是类名（`_OBJC_CLASS_$_UIView`、`_OBJC_CLASS_$__TtC7SwiftUI9Something`），依赖镜像正是类的定义处：按闭包的广度优先顺序逐个问，先查 export trie（精确的预检，省掉每个不含这个类的镜像读 class list），再查 `ObjCClassMethodIndex` 的名字表，第一个命中者胜；re-export 条目（伞框架的）过得了预检、查不到 class list，真正的定义镜像在闭包后面。依赖镜像在第一次查找时解析一次，每个结论（命中或落空）按名字记住；一个 resolver 服务整条链的每一跳。它还按名字找依赖镜像里 category 的 selector 和 Swift 声明的 `@objc` 协议。

`ObjCAncestorResolverStore` 按镜像存 resolver：

- indexer 在 `prepare()` 时按配置的 `dependencySearchPaths` 登记一个（`registerDependencyClosureConsumers()`，与 `PropertyWrapperTypeCatalog` 共用一个惰性解析的闭包），CLI 的 `dump` 按 `--dependency-search-path` 登记一个；
- 没人登记的文件，第一次用时建一个只看本机 dyld shared cache 的默认 resolver，并发的第一次查找共享一次构建；
- 进程内镜像的默认 resolver 走已加载镜像（`init(inProcessRoot:)`）。它从不跟 bind（进程内的父类指针都是真的），但两件事要它：非 cache 镜像的 category 由运行时附加进 `class_rw_ext_t`，读取器看不到，要从那些镜像的 `__objc_catlist` 折进来；没有 class object 的 Swift 类只有描述符里的父类名字，要按名字到已加载镜像里找。

这样独立文件的链也能一路走到 libobjc 的 `NSObject`，和 cache 里的镜像一样。

## 缓存与淘汰

| 缓存 | 分组 | 是否声明跟随 `swiftSymbolStore` |
|---|---|---|
| `ObjCClassMethodIndex`、`SwiftClassObjectIndex`、`SwiftClassWithoutClassObjectIndex`、`ObjCClassHierarchyProviderStore` 的登记 | `objcHierarchy` | 是 |
| `ObjCAncestorResolverStore` | `objcAncestorResolver` | 是 |

`ObjCClassHierarchyProviderStore` 存的是登记不是构建的值，所以不是 `SharedCache`，手动以 `objcHierarchy` 分组加入登记表。`ObjCClassHierarchies.removeCache(for:)` 是显式淘汰 `objcHierarchy` 与 `objcAncestorResolver` 的形式；平常由声明 indexer 的最后一个活实例按登记表的归属规则淘汰。

## 测试

- SwiftObjCInteropTests：`SwiftClassObjectIndexTests`、`SwiftClassWithoutClassObjectIndexTests`（含同名 private 泛型类的歧义）；运行时名表由 `SwiftClassRuntimeNameTests.swift` 里的三个套件钉住（改名类与 SwiftFixture 的全部类，两种读取器答案相同；现编的静态特化、旧 ABI 标记，以及两张表各建各的）。
- SwiftInspectionTests 的 `DyldCacheTwinImageTests`：同一构建在两个 dyld cache 里不串用 `ObjCClassMethodIndex` 的缓存。
- SwiftIndexingTests 的 `PerImageCacheEvictionTests`：淘汰。
- SwiftLayoutTests 的 `ObjCAncestorLayoutTests`、`SimulatorRuntimeObjCAncestorLayoutTests`、`ObjCAncestorSlideLayoutTests`：独立文件经依赖闭包走到的祖先链给出的 `instanceStart`。
- 端到端：SwiftDumpTests 的 `CustomObjCClassNameDumpTests`，SwiftInterfaceTests 的 `CustomObjCClassNameInterfaceTests`、`ClassesWithoutClassObjectsInterfaceTests`、`ObjCMemberRecoveryTests`。

## 相关文档

- [SwiftObjCInterop.md](../SwiftObjCInterop.md)：所属模块的总结。
- [ObjCMemberTable](ObjCMemberTable.md)、[`ObjCMembers`](../SwiftThunkAnalysis/ObjCMembers.md)：层级的消费者。
- [ObjCMemberRecovery.md](../../ObjCMemberRecovery.md)、[CustomObjCClassNames.md](../../CustomObjCClassNames.md)、[ClassesWithoutClassObjects.md](../../ClassesWithoutClassObjects.md)。
