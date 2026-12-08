# `ImageUniverse`

> 类型参考文档（type reference），属于 [SwiftLayout 模块](../SwiftLayout.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftLayout/ImageUniverse.swift`、`ImageUniverse+DependencyClosure.swift`、`ImageUniverse+AssociatedTypeWitnessProjection.swift`，配套 `ImageReference.swift`、`LazilyBuiltIndex.swift`、`LayoutTypeNaming.swift`、`SwiftClassInstanceStartIndex.swift`、`ObjCClassIndex.swift`、`ObjCProtocolIndex.swift`、`SharedCacheEvictionGroup+SwiftLayout.swift`。

## 它是什么

`ImageUniverse<MachO>` 是布局引擎能解析类型的镜像集合，也是四个解析 seam 的统一查找面：类型、协议、ObjC 类实例尺寸、关联类型 witness。它可以是单镜像，也可以是**依赖闭包**。[`StaticTypeLayoutResolver`](StaticTypeLayoutResolver.md) 和各桥接只调 `resolve…` 这几个入口，所以 universe 从一个镜像长到几百个时，求解器的代码一行不变。

每个镜像自己的索引放在 `ImageReference` 里，universe 把各镜像的索引按解析顺序合进闭包级的表。

## 用法

```swift
// One image.
let single = try ImageUniverse.singleImage(machOFile)

// An offline closure: install paths, then the dyld shared caches.
let closure = try ImageUniverse.dependencyClosure(
    root: machOFile,
    searchPaths: [.systemDyldSharedCache]
)

// A host that already resolved the closure shares it.
let shared = try ImageUniverse.dependencyClosure(dependencyClosure)

let calculator = StaticLayoutCalculator(imageUniverse: closure)
```

工厂一共四个：`singleImage(_:)`；`dependencyClosure(root:dependencyImages:)`（调用方自己找好全部依赖，最底层、好测）；`dependencyClosure(_:)`（拿一个已解析的 `DependencyClosure`，给要把闭包和 interface 生成、`__C` 归属共用的宿主）；以及按 reader 分开的两个便捷工厂：`MachOImage` 经进程内的 dyld 递归解析每个 `LC_LOAD_DYLIB`，`MachOFile` 按搜索路径找（显式文件在前、dyld shared cache 在后，`@rpath` 一类不展开）。找不到的依赖跳过，它的类型逐字段降级，不让整个闭包失败。

**闭包本身由 `MachODependencies`（MachOKitExtensions）提供，本类型只是薄封装。** `LayoutDependencySearchPath` 是搬走后留下的废弃别名，新代码写 `DependencySearchPath`（提案 [0017-macho-dependencies-module](../../../Evolutions/0017-macho-dependencies-module.md)）。闭包在布局里怎么用见 [StaticLayoutDependencyClosure.md](../../StaticLayoutDependencyClosure.md)。

## 四种查找

| 查找 | 入口 | 用途 |
|---|---|---|
| 类型 | `resolveType(byQualifiedTypeName:)` | 字段类型的限定名 → 定义它的镜像与描述符 |
| 协议 | `resolveProtocol(byQualifiedTypeName:)` | existential 或泛型参数是否类约束 |
| ObjC 类 | `resolveObjCClassInstanceSize(byBareName:)` | ObjC 祖先的实例尺寸，Swift 子类字段的起点 |
| 关联类型 witness | `resolveAssociatedTypeWitness(conformingName:protocolName:associatedTypeName:)` | `DependentMemberTypeBridge` 与 witness 投影 |

**索引是惰性的，而且四种查找各折各的。** 镜像按解析顺序（根镜像在前，依赖按广度优先）一个个折进来，名字一解析出来就停：类型查找只把镜像折进类型索引，协议、ObjC 类、witness 查找各自折进自己的索引。所以几百个镜像的系统闭包不会被急切 demangle 一遍，一次类型查找也不会顺带读路过的每个镜像的 ObjC 协议表（提案 [0088-machofile-performance](../../../Evolutions/0088-machofile-performance.md)）。真正查不到的名字会把这一种的全部镜像折一遍，之后这一种的查找都是 O(1)。

**先写入者赢。** 根镜像与靠前的依赖遮住靠后的：一个名字在多个镜像里有定义时，取解析顺序最早的那个。

另外两条是为了不白折整个闭包：

- **协议查找每折进一个镜像就同时查 Swift 协议描述符和 ObjC 协议记录**，哪张先认出就停，同名时 Swift 描述符优先。Swift 声明的 `@objc` 协议没有描述符，原先先问描述符、落空后才查记录，等于每个这种协议都要把整个闭包折一遍：RuntimeViewer 离线读 Dock 的 DockHelper 时，一个字段就让一个根读了五百多个镜像。
- **witness 查找遇到类约束泛型参数的替身直接答没有。** 替身是 `GenericArgumentEnvironment.classBoundParameterPlaceholderQualifiedName`（即 `Swift.AnyObject`），没有哪个名义类型叫这个名字，任何镜像都不会有它的遵循记录；照常去查要先把整个闭包折进 witness 索引才能答出「没有」。SwiftUI 的布局里只有一个这样的成员，就把 552 个依赖镜像的 witness 表全建了一遍。

## `ImageReference`：每个镜像的七张表

`ImageReference` 是一个镜像加上引擎要的每镜像索引：builtin 布局、类型描述符、协议类约束、ObjC 类实例尺寸、关联类型 witness 记录、Swift 声明的 `@objc` 协议名、Swift 类的 `instanceStart`。

- **每张表各自第一次被读时才建**（`LazilyBuiltIndex`）。读失败的表当空表，不再连累整个镜像；没有 Swift 类型 section 的纯 ObjC / C 依赖贡献零个类型。
- **建表在锁外**：建表要 demangle，demangle 可能切到大栈线程，持锁时不能这么做。两个读者同时首次读会各建一份，留下先建完的那份。
- **同一个镜像的 `ImageReference` 经 `ImageReference.shared(for:)` 按镜像缓存，所有 universe 共用**。RuntimeViewer 一个根接一个根地对同一批系统框架布局，一个根还有打印器和 witness 投影两个 universe；共用之后本机 cache 里的 SwiftUI 打开布局注释，打印阶段从 2000 亿条指令降到 1530 亿（提案 [0088-machofile-performance](../../../Evolutions/0088-machofile-performance.md)）。缓存是 `SharedCache`，清除组 `.layoutImageIndexes`，不跟随别的组。包装别的 reader 的类型与被包装者共用镜像 key，但拿到的是自己的一份。

## 键带 private discriminator

类型、协议、builtin 记录、witness 的键与查询一律经 `LayoutTypeNaming` 取名。它是 `NodeTypeNaming`（SwiftObjCInterop）的名字，只差一点：private 声明保留 mangling 里的判别符（`(Storage in _0F2B…)`）。两边都从描述符 demangle（字段类型经 symbolic reference 指向描述符），所以要么都带、要么都不带。

不带时两个文件里同名的 private 类型共用一个键，后建的覆盖先建的，一个字段被按另一个类型布局，错的偏移还标成已计算（[2026-11-29 代码库体检](../../Reviews/CodebaseAudits/CodebaseAudit20261129.md)第 1 条）。剥过符号的镜像恢复不出判别符，同一镜像里仍重名的键记进 `ImageReference.ambiguousQualifiedTypeNames`，查询报 `.ambiguousTypeName`，不再任取一个，也不再往后面的镜像找。

## ObjC 祖先

Swift 类的父类是 ObjC 类时，ObjC 类没有 Swift 描述符，类型索引看不见它；字段起点从 ObjC 一侧读。

- **`ObjCClassIndex`** 读 `__objc_classlist` 里每个类的 `class_ro_t.instanceSize`（Swift 子类第一个字段的起点），已被 dyld realize 的类读 `class_rw_t` 那一侧。不用 `instanceStart`：那是 ObjC 类自己第一个 ivar 的起点，在磁盘上的 shared cache 里还是 0。按不带模块的裸名建 key。父类引用 demangle 成 `__C.<Name>` 时先查这张表，再查 Swift 类型，否则会为一个不可能在 Swift 里定义的名字把整个闭包折一遍。
- **它还索引每个静态发出的 Swift 类自己的 `instanceStart`**（`SwiftClassInstanceStartIndex`）。实际祖先比编译器假设的大时，ObjC runtime 会把这个类的全部 ivar 整体滑移（objc4 的 `moveIvars`），差值按类自己字段的最大对齐向上取整；dyld cache 里的镜像带的已是滑移后的终值，直接用。是否在 classlist 里决定走哪套规则：不在的类（泛型类、父类 resilient 而需单例初始化的类）由 Swift runtime 布局，起点就是父类实例尺寸。源码改过 ObjC 名（`@objc(MyController)`）的类在表里按名字找不到，改问 SwiftObjCInterop 的 `SwiftClassObjectIndex`（提案 [0052-objc-custom-class-name](../../../Evolutions/0052-objc-custom-class-name.md)）。
- **`instanceStart` 表也带判别符。** 运行时名总带判别符，剥过符号的描述符不一定带，所以每个类另按不带判别符的名字登记一次，只在没有别的类同名时才答；描述符那侧的名字在类型索引里已判歧义时一概不答。这张表原先只按不带判别符的名字作键、先登记的胜出，两个文件里同名的 private 类会拿到对方的 `instanceStart`，字段偏移整体算错（[2026-12-04 代码库体检](../../Reviews/CodebaseAudits/CodebaseAudit20261204.md)第 2 条）。

**`ObjCProtocolIndex`** 认存在类型里的 Swift 声明 `@objc` 协议（它没有 protocol descriptor，只在 `__objc_protolist` 里有记录）：每条 `_TtP<模块><名字>_` 记录（本镜像的，加上它引用的别的模块协议的副本），并上 SwiftObjCInterop 的 `SwiftDeclaredObjCProtocolIndex` 给出的本镜像协议。改过名的与嵌套在类型里的（`_TtPC…`）只有后者认得出（提案 [0079-swift-declared-objc-protocols](../../../Evolutions/0079-swift-declared-objc-protocols.md)）。认出来就够了：这种协议总是类约束、不带 Swift witness table。原生 ObjC 协议（`NSCopying`）demangle 成 `__C` 引用，在查找之前就按结构处理掉，到不了这张表。

两个 ObjC 索引都要按具体 reader 读（`objc.classes64`、`objc.protocols64` 不是协议泛型的），`MachOImage` 与 `MachOFile` 各一个构建函数。

## 关联类型 witness 投影

witness 这个 seam 有一个返回**节点**而非布局的公开入口 `projectedAssociatedTypeWitness(base:associatedTypeReference:)`（提案 [0045-opaque-reference-spelling-and-member-projection](../../../Evolutions/0045-opaque-reference-spelling-and-member-projection.md)）：`SwiftDeclarationRendering` 用它把展开后的 opaque archetype 的成员（`IndexingIterator<[Int]>.Element`）投影成 witness 类型，逻辑与 `DependentMemberTypeBridge` 一致，只是不往下算布局。base 不是具体的名义类型、引用没带协议、闭包里没有那条遵循记录时答 `nil`。

`projectingConcreteMembers(in:)` 在它之上把整棵节点里所有 base 已具体的成员投影掉、投影结果再投影（最多 8 跳）：展开偏移树用它命名和展开字段（`[Swift.Int].Element` 显示为 `Swift.Int` 并继续展开，与运行时的遍历一致），离线泛型特化用它代换字段类型与约束检查的两侧。

## 线程

`ImageUniverse` 声明为 `@unchecked Sendable`，只是为了让持有它的整条流水线能放进 `Sendable` 的容器；它**自己不加锁**：惰性折叠会在查找中原地改各张闭包级的表。跨任务直接共用是持有者的责任：`SwiftDeclarationRendering` 的 `MachOFileStaticFieldLayoutProvider` 把每次计算都放在一把 `NSLock` 下。哪天有调用方要不经外层锁跨任务共用，把同步下沉到这个类里，或把流水线改成 actor。每个镜像的 `ImageReference` 是另一回事：它的表各有自己的锁，可以被多个 universe 同时读。

## 测试

| 套件（`Tests/SwiftLayoutTests/`） | 钉住什么 |
|---|---|
| `ImageUniverseLazyFoldingTests` | 四种查找各折各的，命中即停，每张表第一次读才建 |
| `DependencyClosureTests`、`DependencyClosureLayoutTests`、`CacheRootDependencyLayoutTests` | 闭包的组装与跨镜像布局 |
| `SameNamedPrivateTypeLayoutTests` | 同名 private 类型各用各的描述符与 `instanceStart`，剥过符号时报歧义 |
| `ObjCAncestorLayoutTests`、`ObjCAncestorSlideLayoutTests`、`SimulatorRuntimeObjCAncestorLayoutTests` | ObjC 祖先的起点与滑移 |
| `SwiftDeclaredObjCProtocolExistentialLayoutTests`、`NestedParentArgumentAndObjCProtocolLayoutTests` | `@objc` 协议的识别不折整个闭包 |

## 相关文档

- [SwiftLayout.md](../SwiftLayout.md)：所属模块的总结。
- [StaticLayoutDependencyClosure.md](../../StaticLayoutDependencyClosure.md)：依赖闭包在布局解析里的用法。
- MachOKitExtensions 的 [DependencyResolution.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/DependencyResolution.md)：依赖闭包本体。
- [SwiftObjCInterop.md](../SwiftObjCInterop.md)：`NodeTypeNaming`、`SwiftClassObjectIndex`、`SwiftDeclaredObjCProtocolIndex`。
- [SwiftDeclaredObjCProtocols.md](../../SwiftDeclaredObjCProtocols.md)。
