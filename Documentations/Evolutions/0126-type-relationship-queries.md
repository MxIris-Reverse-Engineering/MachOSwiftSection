# 0126 - 类型关系查询下沉：继承链、子类、遵守者只留一份实现

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-25
- **最后更新**: 2026-12-27
- **所属愿景**: 无
- **关联提案**:
  - MachOObjCSection [0003](https://github.com/MxIris-Reverse-Engineering/MachOObjCSection/blob/main/Documentations/Evolutions/0003-objc-relationship-tables-return-to-application.md)（把 ObjC 反向表退回应用；本提案以「调用方要才建」的形式放回库，修订它的结论）
  - RuntimeViewer 0007、0008（反向表在应用侧的重建与两个包装索引器的由来；本提案取代它们的关系表部分）
  - 第二份 [0128](0128-member-addresses-and-type-interface.md)（成员地址与单类型接口下沉）：排在本提案之后
- **实现分支 / PR**: 三个仓库同名的 `feature/type-relationship-queries`，都从各自的 `next` 切
- **配套文档**: 实现说明 [TypeRelationships](../Internal/Modules/TypeRelationships.md)、[SwiftSectionKit](../Internal/Modules/SwiftSectionKit.md)；使用指南 [SwiftSectionKit](../SwiftSectionKit_zh.md)、[README](../../README.md)
- **网页版**: 同目录同名的 `.html`

本提案涉及三个仓库，由本库维护唯一一份；MachOObjCSection 与 RuntimeViewer 的提案索引只放链接。下文简称：MOS = MachOObjCSection，MSS = MachOSwiftSection，RV = RuntimeViewer。

## 摘要

RV 能查一个类型的继承链、子类、遵守者，并画成跨镜像、跨 ObjC 与 Swift 的层级树，`swift-section` 不能，MSS 与 MOS 也没有对应的接口。本提案把这套查询移进两个库，RV 改为调用库、删掉自己的实现，行为先保持逐条不变，再单独修掉已知的毛病。`swift-section` 新增 `hierarchy` 与 `relationships` 两个命令，写法与 RV 的命令行一致。

## 动机

- **命令行做不到**：`swift-section` 的七个子命令都是导出、对比、跨版本演变。想知道「谁遵守某协议」，现在只能 `dump --sections protocolConformances` 再 `grep`，查不到传递子类，也看不到 ObjC 一侧。
- **同一件事已经有几份实现**：父类到子类的 Swift 反向表，RV 有一份（`RuntimeSwiftInterfaceIndexer.prepare()`），MSS 的泛型特化里还有一份（`IndexerConformanceProvider.buildClassHierarchy()`）；Swift 类的继承链在 RV 里有两套（进程内跑 metadata accessor 的 `ClassHierarchyDumper`，以及静态走父类名的 `superclassChain`）。
- **RV 的这部分只是二进制分析**：约 2,200 行代码里，和引擎、通信、界面有关的只有把结果换成 `RuntimeObject` 的那一层，其余任何使用 MSS 的程序都用得上。

## 前期调研

- **RV 现状**（`RVC` = `RuntimeViewerCore/Sources/RuntimeViewerCore`，RV `next` 58599487）
  - `RVC/Sections/Swift/RuntimeSwiftInterfaceIndexer.swift`（691 行）：包装 `SwiftDeclarationIndexer`，在 `prepare()` 里急切地建九张按 mangled 名或限定名作键的表，再经 `subIndexers` 跨镜像汇总。
  - `RVC/Sections/ObjC/RuntimeObjCInterfaceIndexer.swift`（436 行）与 `RuntimeObjCRelationshipTables.swift`（89 行）：包装 `ObjCInterfaceIndexer`，从 `ObjCIndexingEvent` 事件流折叠出子类表与采纳者表，另建协议细化表。
  - `RVC/Relationships/RuntimeRelationshipsResolver.swift`（189 行）答一层（直接子类、直接遵守者）；`RuntimeTypeRelationshipsResolver.swift`（857 行）答树，内含跨语言边界、协议多份拷贝的选择、按名字找候选、按镜像裁剪。
  - ObjC 与 Swift 两面的配对在 `RVC/Sections/Swift/RuntimeSwiftSection.swift` 的 `makeObjCClassPairs()` 与 `makeObjCProtocolPairs()`：class object 就是 Swift 类的 metadata，经它指向的 nominal type descriptor 找到 Swift 类型，所以 `@objc(自定义名)` 的类也配得上。
  - 两个 section factory 在镜像载入、卸载时登记与注销；引擎总是成对调用（`RVC/Engine/RuntimeEngine.swift:657`）。
- **MSS 已有的部分**
  - `SwiftDeclarationIndexer.conformingTypesByProtocolName`：协议到遵守类型，按镜像。
  - `Class.superclassNode(in:)`（`Sources/Output/SwiftDeclarationRendering/Extensions/ResilientSuperclass+Dump.swift:35`）：先读 mangled 父类名，读不到再读 resilient superclass。RV 只读前者。
  - `SwiftClassObjectIndex`（`Sources/Analysis/SwiftObjCInterop/`）走过同一条「class object → descriptor」的路，但只记改过名的类。
  - `SwiftSectionKit` 已依赖 MOS 的 `ObjCIndexing`；`ObjCInterfaceSession` 建 ObjC 索引时会传 `suppliedClasses`（泛型 Swift 类等没有 class object 的类），RV 不传。
- **MOS 已有的部分**：`prepare()` 走查类与 category 时已经读出父类名、采纳的协议、`isSwiftStable`，并留在 `ObjCClassRecord` 等轻量记录里。缺的只是反向表。
- **0003 当时为什么移走**：表在 `prepare()` 里无条件建，只印接口的调用方也要付钱；跨镜像聚合没人读，又没有注销操作，造成内存泄漏。两条都不妨碍「调用方要才建、聚合放在别处」。
- **为什么表不从记录重建**：记录存在字典里，迭代顺序每个进程不同；`categoryRecords` 以 `类名(分类名)` 为键，同名分类会互相覆盖。走查时按 `__objc_classlist` 的顺序记，才能与 RV 现在的结果一致。
- **RV 现有结果的毛病**（前三条读代码得出、录基准时逐条确认，第 4–6 条是录基准时发现的，第 7 条是用库重放基准时发现的）
  1. **漏掉由别的镜像的 category 加上的遵守**：这类事件带的是 category 所在镜像的路径，`materializeObjCReference(_:)` 按它去找类，找不到就丢弃。实例：AppKit 的 category 让 Foundation 的 `NSString`、`NSAttributedString` 与 CoreFoundation 的 `NSURL` 采纳 `NSPasteboardWriting`（`swift-section objc dump --cache-image-name AppKit --sections categories` 可见），查 `NSPasteboardWriting` 的遵守者时它们不出现。
  2. **漏掉泛型 Swift 子类**：对 ObjC 父类只查 ObjC 表，依据是「每个 `class Foo: NSObject` 都有 class_t 记录」，泛型类没有。实例：`SwiftUI.NSHostingView<A> : NSView` 不出现在 `NSView` 的子类里。
  3. **继承链有两套实现**：`RuntimeEngine.hierarchy(for:)`（RV 命令行的 `hierarchy` 与旧版对端的回退在用）与 `superclassChain(for:)`（Inspector 在用）走不同的代码。前者以类自身的短名开头，后者不含类自身；前者在两种读取器之间也不一致：进程内跑 metadata accessor，泛型类返回空；离线走父类名，碰到第一个 ObjC 父类就停。进程内还给纯 Swift 类多列一层 runtime 的根类 `Swift._SwiftObject`。
  4. **离线时 Swift 类配不上它的 ObjC 一面**（步骤 1 录基准时发现）：`makeObjCClassPairs()` 从缓存文件读 class object 里的 descriptor 指针时没有解码，一个都对不上。于是 `counterpart(for:)` 没有答案，注册给 ObjC 的 Swift 类从子类与遵守者里消失。两种读取器的基准只差这一处和第 3 条。
  5. **`@objc` 协议两面的答案不同**（步骤 1 录基准时发现）：从 Swift 一面问，`relationships(for:)` 与 `refinedProtocolTree(for:)` 返回空，同一个协议的树查询却有结果，因为只有树查询会先换到 ObjC 一面。实例：`AppKit.NSRefreshControlHosting`。
  6. **没索引的 ObjC 父类有两种写法**（同上）：祖先树里叫 `__C.CALayer`，父类链里叫 `CALayer`。
  7. **同一镜像里限定名相同的两个私有协议当成一个**（步骤 6 重放基准时发现）：RV 按限定名找协议，后登记的盖掉先登记的。实例：SwiftUI 有两个都叫 `RootRendererHost` 的私有协议，`NSHostingView` 两个都遵守，祖先树里却是同一个出现两次，另一个从不出现。查遵守者时 RV 每个镜像只取其中一个协议的，库把同名的合在一起；两种都不对，步骤 9 一起改。
- **索引一个镜像的开销**（Mac Studio Ultra，三条命令同时跑，粗量）：AppKit 的 ObjC 索引 4.2 秒，Foundation 的 ObjC 索引 2.4 秒，Foundation 的 Swift 遵守记录导出 2.3 秒，峰值内存都在 125 MB 以内。整个系统缓存要索引几千个镜像，没有实测。
- **并行工作**：RV 的 `feature/generation-options-completion` 也改了 `RuntimeSwiftSection.swift`（+86 行，生成选项相关），不碰关系与配对的代码，2026-12-25 已合进 RV 的 `next`，本提案从它之后切分支。
- **下游**：在已知的四个下游项目的主检出里按相关符号名搜索，没有调用方；没有查它们的 worktree 与已发布版本。

## 提议方案

**每个库只放自己看得见的事实。** 单个镜像的 ObjC 关系表放 MOS，单个镜像的 Swift 关系表放 MSS，把两种表合成一张图、跨镜像跨语言走查也放 MSS，因为只有它同时看得见两边。RV 与 `swift-section` 都是这张图的使用者。

**ObjC 表由调用方点名才建。** `ObjCInterfaceIndexer` 多一个默认关闭的 `recordsRelationships`；打开后 `prepare()` 在原有走查里顺带记下关系，完成后从 `relationshipTable` 取。没打开的调用方不多付时间和内存。调用方不再需要自己装事件处理器，RV 包装器里「处理器忘了装，关系就全空」的隐患随之消失。事件流保持原样，它还承担进度汇报。

**Swift 表从索引好的 `SwiftDeclarationIndexer` 建一次。** 内容是每个类型遵守的协议、每个类的父类、协议细化关系，以及 ObjC 与 Swift 两面的配对。读父类的那趟走查单独放在 `SwiftIndexing`，泛型特化也改用它，不再自己走一遍。

**图是值类型。** 宿主把表插入、按镜像移除；查询前取一份副本，之后同步走完，不持锁，也不受期间载入新镜像的影响。表里只有名字，不持有索引器，所以命令行搜整个缓存时，每个镜像建完表就能放掉索引。

**结果用名字和镜像表示，不带宿主的类型。** 每个结果是「种类 + 名字 + 限定名 + 声明它的镜像」；没有已索引镜像声明它的，镜像为空，仍然留在链和树里。RV 拿结果回自己的 section 换成 `RuntimeObject`，图标、属性标记、显示名都由 RV 决定。

**RV 的走查规则原样搬，每条规则有名字、有测试：**

- 同一条路径上重复出现的类型剪掉，不同路径上的都保留；深度上限 64；任务取消时抛 `CancellationError`，不返回走了一半的结果。
- 每个编译时见过某 ObjC 协议的镜像都带一份它的完整拷贝，图里只算一个；代表哪一份，先看引用它的镜像自己有没有，再看查询限定的镜像，最后按路径取第一个。
- 一个注册给 ObjC runtime 的 Swift 类只算一个，以 Swift 一面为准；`@objc` 协议反过来，以 ObjC 一面为准，因为采纳它的记录只在 ObjC 元数据里。
- 找不到 Swift 一面时，列表丢掉这一条，祖先链退回 ObjC 一面，否则链会断。
- 父类没有任何已索引镜像声明时，用子类自己的 class object 记录的父类链把上面几层名字补齐。

**留在 RV 的**：按名字搜候选（带正则时间预算的匹配器属于全文搜索，还要匹配侧边栏的显示名）、进度、借用共享缓存镜像时的跨引擎拼接、线上消息。候选选出以后，「它代表哪个类型」交给图。

**先搬后修。** 搬迁阶段以 RV 现有结果为准，差一条都算搬错；全部对上之后，再逐条修「前期调研」列出的第 1、2、3、5、7 处毛病，每处先有变红的测试。继承链那套重复实现在这一步删除。另外两处不搬，换上新表就没有了：第 4 处是读指针的错，新表两种读取器都读得对；第 6 处只是写法，图里统一用 runtime 名。所以搬迁时进程内基准只许差 `__C.CALayer` 那一行，其余逐条不变；离线基准随步骤 7、8 各重录一次，步骤 8 之后与进程内基准只许差 `hierarchy` 一节。

**命令行：**

- `swift-section hierarchy <类型>`：类印父类链，协议印它细化的协议树，struct 与 enum 印遵守的协议；`--protocols` 让类的每一层也列出采纳的协议。往上查始终跟到依赖镜像：链断在某个父类时，在依赖闭包里用导出表找到声明它的镜像，只索引那一个。
- `swift-section relationships <类型>`：类印直接子类，协议印遵守者；`--recursive` 展开成树（类的传递子类，协议的细化协议与各自的遵守者）。
  - 默认只搜命令指定的镜像；`--search-image <名字或路径>` 可重复，追加镜像；`--search-entire-cache` 搜整个 dyld 共享缓存。
  - 输出开头写明搜了哪些镜像，免得把「这个镜像里没有」读成「没有」。
- 类型可以写 ObjC runtime 名、Swift 限定名、单独的类型名或 mangled 名，按这个顺序取第一种有命中的；同名的有几个就全部列出，各标所在镜像。被查的类型不必声明在被搜的镜像里（在 AppKit 里查 `NSObject` 的子类）。
- 两个命令都支持 `--json` 与 `--output-path`。

### 非目标

- C++ 类的层级：RV 从 MachOKitExtensions 读，归宿不是这两个库。
- 调用者、被调用者、反汇编：已移出本仓库。
- RV 的界面、线上消息、建表时机：不变，避免与旧版对端不兼容。
- 按正则或子串搜类型名的命令：属于全文搜索，`dump` 与 `grep` 已够用。
- 把协议遵守按细化关系向上推导（遵守子协议即遵守父协议）：RV 现在不推导，有测试钉住，保持一致。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| **RuntimeViewer** | | | | |
| `RuntimeViewerCoreTests/RelationshipBaselineTests.swift` | 新增 | 录下两种读取器的祖先树、后代树、遵守者、父类链、配对、镜像裁剪 | 搬迁前后的等价依据 | 1 |
| `RVC/Relationships/RuntimeRelationshipGraphStore.swift` | 新增 | 持有一份 `RelationshipGraph`，供两个 factory 登记、两个 resolver 取副本 | 两种语言的表要进同一张图 | 7 |
| `RVC/Relationships/RuntimeRelationshipsResolver.swift` | 修改 | 改为查图，只做 `RelatedType` → `RuntimeObject` | 只留映射 | 7 |
| `RVC/Relationships/RuntimeTypeRelationshipsResolver.swift` | 修改 | 删走查、身份、拷贝选择、裁剪；保留候选匹配与映射 | 同上 | 7 |
| `RVC/Sections/ObjC/RuntimeObjCInterfaceIndexer.swift` | 修改 | 删反向表与跨镜像查询，`recordsRelationships: true` 建上游 | 表由库提供 | 7 |
| `RVC/Sections/Swift/RuntimeSwiftInterfaceIndexer.swift` | 修改 | 删九张表，`prepare()` 末尾建 `SwiftRelationshipTable`；保留特化用的汇总 | 同上 | 7 |
| `RuntimeObjCRelationshipTables`、`RuntimeObjCClassReference`、`RuntimeObjCProtocolReference`、`RuntimeSwiftTypeReference`、`RuntimeSwiftProtocolReference`、`RuntimeSwiftRefinedProtocol` | 删除 | 整个文件 | 被库里的类型取代 | 7 |
| `RuntimeObjCRelationshipTablesTests.swift` | 删除 | 用例移到 MOS | 被测代码搬走 | 2、7 |
| `RVC/Sections/ObjC/RuntimeObjCSectionFactory.swift`、`RVC/Sections/Swift/RuntimeSwiftSectionFactory.swift`、`RVC/Engine/RuntimeEngine.swift` | 修改 | 登记、移除时同步到 graph store | 图的生命周期跟随 section | 7 |
| `RVC/Sections/Swift/RuntimeSwiftSection.swift` | 修改 | 删 `makeObjCClassPairs` / `makeObjCProtocolPairs`，配对查 `SwiftRelationshipTable` | 配对只留一份 | 8 |
| `RVC/Images/RuntimeImageReading.swift` 及两个实现 | 修改 | 删 `objcRuntimeName`（步骤 8）、`classHierarchy`（步骤 10） | 不再需要按读取器区分 | 8、10 |
| `RVC/Engine/RuntimeEngine.swift` · `_hierarchy(for:)` | 修改 | ObjC 与 Swift 类改由 `superclassChain` 得出 | 继承链只留一套 | 10 |
| `RuntimeViewerCore/Package.swift` | 修改 | 依赖 `TypeRelationships`（步骤 7）；抬高两个库的下限，MachOKit 一起改钉到 0.57.100（步骤 14） | 接入新版 | 7、14 |
| RV 的 `Tuist.swift` | 修改 | 源码依赖清单加 `TypeRelationships` | 不加，Tuist 的检查脚本会报错 | 14 |
| `Documentations/Evolutions/README.md`、0007、0008 | 修改 | 加指向本提案的链接 | 读旧提案的人知道后续 | 14 |
| **MachOObjCSection** | | | | |
| `Sources/ObjCIndexing/ObjCRelationshipTable.swift` | 新增 | 单镜像关系表与它的构造器 | ObjC 事实归 MOS | 2 |
| `Sources/ObjCIndexing/ObjCInterfaceIndexer.swift` | 修改 | `init` 加 `recordsRelationships`，`prepare()` 走查时记录，新增 `relationshipTable` | 点名才建 | 2 |
| `Sources/ObjCIndexing/ObjCRelationshipTable.swift` | 修改 | 加 `categoryAdoptedProtocolNames(ofClassNamed:)` 与 `categoryAdopterNames`：本镜像的分类给某个类加了哪些协议、给哪些类加了协议 | 祖先树要并入别的镜像加的遵守 | 9 |
| `Tests/ObjCIndexingTests/ObjCRelationshipTableTests.swift` | 新增 | 从 RV 移来的等价性质，加「默认不建」 | 固定行为 | 2 |
| `Documentations/`（提案索引、0003 的后续链接、索引层实现说明、术语表） | 修改 | 说明表为什么又回来、怎么用 | 0003 的结论被修订 | 14 |
| **MachOSwiftSection** | | | | |
| `Sources/Declaration/SwiftIndexing/ClassInheritanceTable.swift` | 新增 | 单镜像父类表，惰性建、随 `prepare()` 重置 | 父类只解一次 | 3 |
| `Sources/Declaration/SwiftIndexing/MangledNameTable.swift` | 新增 | mangled 名 → `TypeName` / `ProtocolName` | RV 与关系表都要按 mangled 名查 | 4 |
| `Sources/Declaration/SwiftIndexing/ImageTableStorage.swift` | 新增 | 两张惰性表共用的存储：首次使用时建、重新索引就换新 | 换大栈与加锁的顺序只写一次 | 4 |
| `Sources/Declaration/SwiftIndexing/SwiftDeclarationIndexer.swift` | 修改 | 挂上面两张表 | 与索引同寿命 | 3、4 |
| `Sources/Declaration/SwiftSpecialization/ConformanceProvider.swift` · `IndexerConformanceProvider` | 修改 | `buildClassHierarchy()` 改为合并各镜像的 `ClassInheritanceTable` | 删掉第二份走查 | 3 |
| `Sources/Analysis/SwiftObjCInterop/SwiftClassObjectIndex.swift` | 修改 | 加一张惰性表：非泛型 Swift 类的 descriptor 偏移 → runtime 名 | 配对只走一趟 class list | 4 |
| `Sources/Analysis/SwiftObjCInterop/SwiftClassWithoutClassObjectIndex.swift`、`ObjCImplementationClassIndex.swift` | 修改 | 给出没有 class object 的类采纳的 ObjC 协议，类数据与指向 class stub 的分类都读 | 这种采纳不留 Swift 遵守记录 | 9 |
| `Sources/ABI/MachOSwiftSection/MachOFile+Swift.swift`、`MachOImage+Swift.swift` | 修改 | 只有 `__swift5_types2` 的镜像也读得出类型；`__swift5_types2` 读不出时问得到 | 命令行要说得出有没有读全 | 13 |
| `Sources/Declaration/TypeRelationships/` · `SwiftRelationshipTable`、`RelatedType`、`RelationshipNode`、`RelationshipGraph`（含 `+Queries`、`+Trees`、`+Scope`） | 新增 | 新模块，对外 product | 跨语言、跨镜像的唯一实现 | 5、6、9 |
| `Sources/Analysis/SwiftObjCInterop/ClassHierarchyDumper.swift` | 修改 | 标 `deprecated`，指向 `RelationshipGraph.superclassChain(of:)` | 已随版本发布的 SPI，不在小版本里删 | 10 |
| `Sources/Commands/SwiftSectionKit/Relationships/` · `TypeHierarchyRequest`、`TypeRelationshipsRequest`、`RelationshipSearchScope`、`RelationshipReport`、`RelationshipGraphLoader` | 新增 | 两个命令的逻辑：载入、补依赖镜像、渲染文本与 JSON | 命令逻辑一律在库里 | 11、12、13 |
| `Sources/Executables/swift-section/Commands/HierarchyCommand.swift`、`RelationshipsCommand.swift`、`SwiftSectionCommand.swift` | 新增 / 修改 | flag 声明与映射，登记子命令 | 命令行入口 | 11、12、13 |
| `Package.swift` | 修改 | 新 target、product、测试 target，抬高 MOS 下限 | — | 5、14 |
| `Tests/TypeRelationshipsTests/`、`Tests/SwiftSectionKitTests/RelationshipRequestTests.swift`、`Tests/SwiftSectionCommandTests/` | 新增 / 修改 | 见各步行为清单 | — | 3–13 |
| `AGENTS.md`、`Documentations/Internal/Modules/TypeRelationships.md`、`SwiftIndexing.md`、`SwiftSpecialization.md`、`SwiftSectionKit.md`、两份 `SwiftSectionKit` 指南、`Glossary.md`、`ProjectEvolutionLog.md`、`README.md`、`AgentPlugins/swift-section` 的 skill | 新增 / 修改 | 模块清单、依赖树、用法、「关系图」「关系表」两个术语 | 文档与代码同批 | 5、14 |

## 架构图

What moves, and where the single implementation ends up:

```text
RuntimeViewer
  RuntimeRelationshipsResolver           ~ maps RelatedType -> RuntimeObject
  RuntimeTypeRelationshipsResolver       ~ candidate matching + mapping
+ RuntimeRelationshipGraphStore            holds one RelationshipGraph
  RuntimeObjCInterfaceIndexer            ~ thin wrapper
- RuntimeObjCRelationshipTables
  RuntimeSwiftInterfaceIndexer           ~ thin wrapper
-   nine reverse / forward tables
  RuntimeSwiftSection
-   makeObjCClassPairs / makeObjCProtocolPairs

MachOSwiftSection
  SwiftSectionKit
+   TypeHierarchyRequest
+   TypeRelationshipsRequest
+ TypeRelationships                        (new module, product)
+   RelationshipGraph                      cross-image, cross-language walks
+   SwiftRelationshipTable                 one image, Swift side + ObjC pairing
  SwiftSpecialization
    IndexerConformanceProvider           ~ reads ClassInheritanceTable
-     own superclass walk
  SwiftIndexing
+   ClassInheritanceTable
+   MangledNameTable
  SwiftObjCInterop
    SwiftClassObjectIndex                ~ names every non-generic Swift class object

MachOObjCSection
  ObjCIndexing
    ObjCInterfaceIndexer                 ~ recordsRelationships (off by default)
+   ObjCRelationshipTable                  one image, ObjC side
```

One query, from an image to an answer:

```text
MachOImage / MachOFile
  |-- ObjCInterfaceIndexer.prepare() ----> ObjCRelationshipTable --.
  |                                                                |  insert(_:)
  '-- SwiftDeclarationIndexer.prepare()                            v
        |-- ClassInheritanceTable --.                       RelationshipGraph (value)
        |-- MangledNameTable -------+--> SwiftRelationshipTable ---^      |
        '-- SwiftClassObjectIndex --'                                     | copy, then walk
                                                                          v
                     RelatedType / RelationshipNode  <---- directSubclasses, conformers,
                        |                    |             superclassChain, ancestors,
                        v                    v             descendants, refinedProtocols
                 RuntimeViewer          SwiftSectionKit
                 RuntimeObject          text / JSON
```

## 界面原型图

无。RV 的界面不变，命令行输出样例见「详细设计」。

## 详细设计

### MachOObjCSection · `ObjCIndexing`

```swift
extension ObjCInterfaceIndexer {
    // The existing initializer gains one defaulted parameter:
    //   recordsRelationships: Bool = false
}

public final class ObjCInterfaceIndexer<MachO: ObjCMetadataSource>: @unchecked Sendable {
    /// The image's class inheritance and protocol adoption, complete once
    /// `prepare()` returns; `nil` unless the indexer was created with
    /// `recordsRelationships: true`.
    public private(set) var relationshipTable: ObjCRelationshipTable?
}

/// What one image's Objective-C metadata says about how its classes and
/// protocols relate, by runtime name, both ways round.
public struct ObjCRelationshipTable: Sendable {
    /// A class on the subclass or adopter side of a relationship.
    public struct ClassReference: Hashable, Sendable {
        public let className: String
        /// The image that recorded the relationship. For an adoption a category
        /// adds, that is the category's image, not the class's.
        public let imagePath: String
        /// Whether the class object marks a Swift class of the stable ABI.
        public let isSwiftStable: Bool
    }

    public let imagePath: String

    /// In `__objc_classlist` and `__objc_protolist` order.
    public var classNames: [String] { get }
    public var protocolNames: [String] { get }
    /// The classes, whichever image declares them, that a category of this image
    /// makes adopt a protocol.
    public var categoryAdopterNames: [String] { get }

    public func containsClass(named className: String) -> Bool
    public func isSwiftStableClass(named className: String) -> Bool
    public func superclassName(ofClassNamed className: String) -> String?
    public func adoptedProtocolNames(ofClassNamed className: String) -> [String]
    /// The protocols this image's categories make the class adopt, whichever
    /// image declares the class.
    public func categoryAdoptedProtocolNames(ofClassNamed className: String) -> [String]
    /// `nil` when the image carries no copy of the protocol.
    public func adoptedProtocolNames(ofProtocolNamed protocolName: String) -> [String]?
    /// The class's superclasses past the last one this image declares, nearest
    /// first, read off the class objects.
    public func superclassNamesBeyondImage(ofClassNamed className: String) -> [String]

    public func directSubclasses(ofClassNamed className: String) -> [ClassReference]
    /// Inline adoptions first, then those categories add.
    public func adopters(ofProtocolNamed protocolName: String) -> [ClassReference]
    public func refiningProtocolNames(ofProtocolNamed protocolName: String) -> [String]
}
```

- 记录点就是现有三种事件的发射点，顺序相同；`ClassReference` 按三个字段去重，不按类名去重。
- `superclassNamesBeyondImage` 只对父类不在本镜像的类读一次指针链，不解析成员。

### MachOSwiftSection · `SwiftIndexing`（`package` / SPI）

```swift
/// The superclass of every class one image declares, read once.
package struct ClassInheritanceTable: Sendable {
    package enum Superclass: Sendable {
        case root
        /// The class's superclass reference could not be read.
        case unreadable
        case inherits(InheritedClass)
    }

    package struct InheritedClass: Sendable {
        /// The superclass as the class spells it, generic arguments included.
        package let typeName: TypeName
        /// `nil` for a name the remangler does not accept.
        package let mangledName: String?
        /// The mangled name without generic arguments: the generic class itself.
        package let nominalMangledName: String?
        /// The printed name, which leaves generic arguments out.
        package let qualifiedName: String
        /// The runtime name, for a superclass imported from Objective-C.
        package let objcClassName: String?
    }

    package let superclassesByClassName: OrderedDictionary<TypeName, Superclass>
}

extension SwiftDeclarationIndexer {
    package var classInheritanceTable: ClassInheritanceTable { get }
    /// This image's table and those of the sub-indexers at any depth, unbuilt.
    package var allClassInheritanceTableSources: [ClassInheritanceTableSource] { get }

    /// Every type and protocol of the image with its mangled name, both ways.
    package var mangledNameTable: MangledNameTable { get }

    @_spi(Support) public func typeName(forMangledName mangledName: String) -> TypeName?
    @_spi(Support) public func protocolName(forMangledName mangledName: String) -> ProtocolName?
}
```

- 惰性建、加锁一次：先经一次 `StackSafeExecutor.withLargeStack` 换到大栈，再拿锁走查，持锁期间不再换线程。沿用 `IndexerConformanceProvider.classHierarchy()` 现在的写法与理由。
- 父类统一用 `Class.superclassNode(in:)` 读。wrapper 读不出时照旧发 `.renderingDegraded(source: .subclassMap)` 事件，由声明这个类的镜像自己的 indexer 发，每张表一次。
- `SwiftClassObjectIndex.runtimeNamesByClassDescriptorOffset(in:)`（`package`，`SwiftObjCInterop`）给出每个非泛型 Swift 类的 runtime 名。筛选用 `isSwift` 而不是 RV 的 `isSwiftStable`：为旧系统编的文件，class object 带的是旧 ABI 标记，RV 的写法离线会漏掉它们。
- `IndexerConformanceProvider` 合并自己与各 sub-indexer 的表，键仍是打印名。每张表放在一个有身份的存储里，重新索引就换新的；provider 比较存储的身份决定要不要重新合并，镜像增减时不必重走全部类。

### MachOSwiftSection · `TypeRelationships`（新的公开 product）

```swift
/// A class, protocol, struct or enum as a relationship names it.
public struct RelatedType: Hashable, Sendable, Codable {
    public enum Kind: String, Hashable, Sendable, Codable, CaseIterable {
        case objcClass, objcProtocol
        case swiftClass, swiftStruct, swiftEnum, swiftProtocol
    }

    public let kind: Kind
    /// The runtime name of an Objective-C type, the mangled name of a Swift one.
    public let name: String
    /// The name as source spells it, qualified by its module (`SwiftUI.View`);
    /// the runtime name of an Objective-C type.
    public let qualifiedName: String
    /// The image declaring the type; `nil` when no image of the graph does.
    public let imagePath: String?

    /// A type as a host knows it, to ask a graph about.
    public init(kind: Kind, name: String, qualifiedName: String, imagePath: String?)
}

public struct RelationshipNode: Hashable, Sendable, Codable {
    public let type: RelatedType
    public let children: [RelationshipNode]

    public init(type: RelatedType, children: [RelationshipNode] = [])
}

/// What one image's Swift metadata says about how its types relate, and which
/// of its types are also Objective-C ones.
public struct SwiftRelationshipTable: Sendable {
    public let imagePath: String

    /// Reads a prepared indexer. `imagePath` is the path the host knows the
    /// image by, which is the key a graph files the table under.
    @_spi(Support) public init<MachO>(indexer: SwiftDeclarationIndexer<MachO>, imagePath: String) async throws

    public func objcClassName(ofSwiftClassNamed mangledName: String) -> String?
    public func swiftClassName(ofObjCClassNamed runtimeName: String) -> String?
    public func objcProtocolName(ofSwiftProtocolNamed mangledName: String) -> String?
    public func swiftProtocolName(ofObjCProtocolNamed runtimeName: String) -> String?
    /// The runtime names of the `@objc` protocols the image declares in Swift.
    public var objcProtocolNames: [String] { get }
}

/// The type relationships of a set of images, across images and across the
/// boundary between Objective-C and Swift.
///
/// A value: copy it and query the copy, and images added meanwhile change
/// nothing about the answer.
public struct RelationshipGraph: Sendable {
    public init()

    /// Files a table under its image path, in place of the one already there.
    public mutating func insert(_ table: ObjCRelationshipTable)
    public mutating func insert(_ table: SwiftRelationshipTable)
    public mutating func removeObjCTable(forImagePath imagePath: String)
    public mutating func removeSwiftTable(forImagePath imagePath: String)
    public var imagePaths: [String] { get }

    /// The types `name` names: by runtime or mangled name, else by qualified
    /// name, else by the last component of it. Every type is returned once, as
    /// its representative. A type the images only refer to is included, with no
    /// image path.
    public func types(named name: String) -> [RelatedType]

    /// The type a node of the graph stands for `type` with: one copy of an
    /// Objective-C protocol, the Swift side of a Swift class, the Objective-C
    /// side of an `@objc` protocol.
    public func representative(of type: RelatedType, preferring imagePaths: Set<String>? = nil) -> RelatedType
    /// The same class or protocol on the other side of the language boundary.
    public func counterpart(of type: RelatedType) -> RelatedType?

    public func directSubclasses(of type: RelatedType) -> [RelatedType]
    /// The types that declare a conformance to `type` themselves. A conformance
    /// to a protocol refining it does not count.
    public func conformers(to type: RelatedType) -> [RelatedType]

    /// Nearest first; a superclass no image declares keeps its name.
    public func superclassChain(of type: RelatedType) throws -> [RelatedType]
    /// A class's superclasses and the protocols each level adopts, a protocol's
    /// refined protocols, or the protocols a struct or enum conforms to.
    public func ancestors(of type: RelatedType) throws -> [RelationshipNode]
    public func refinedProtocols(of type: RelatedType) throws -> [RelationshipNode]
    /// Every transitive subclass of a class, or every protocol refining a
    /// protocol, nested by level.
    public func descendants(of type: RelatedType) throws -> [RelationshipNode]

    /// The nodes for types of `imagePaths`, and those leading to one.
    public func nodes(_ nodes: [RelationshipNode], leadingInto imagePaths: Set<String>) -> [RelationshipNode]
}
```

- `throws` 只抛 `CancellationError`；走查是同步函数，每下一层查一次 `Task.checkCancellation()`。
- 子类、遵守者、后代每层按限定名排序（不分大小写，同名再比原文）；RV 映射后按自己的显示名重排，因为嵌套协议在侧边栏里印短名。祖先树与细化协议保持 metadata 的记录顺序，父类在最后：排过之后这个顺序就找不回来了，RV 现在也不排。
- 图里有一张名字索引（`RecordedNameIndex`）：每个名字在哪些镜像里有记录。查询只问这些镜像，否则类型和镜像一起变多时，走查按平方增长。
- 列表按给定的那一面回答，树先换到代表再走；没有镜像声明的类型照样按名字回答。
- 用 Swift 声明的 `@objc` 协议，没有偏好的镜像时代表取声明它的镜像那份；Objective-C 写的协议看不出出自哪个镜像，按路径取第一份。
- `ancestors` 在没有镜像声明的父类处结束；`superclassChain` 用最后一个有声明的类的 class object 往上补齐，单独的文件只读得到最近的一个名字。
- 单独的文件里，父类是别的镜像的 Swift 类时，class object 绑定的是它的 metadata 符号（`_$s…CN`），图从中取出 mangled 名找 Swift 一面。
- 修完毛病之后（步骤 9）的三条规则：
  - 遵守记录指的类型不在记录所在镜像时，到图里其他镜像找声明它的那个；都没有就留下名字、镜像为空。祖先树的每一层也并入其他镜像给它加的遵守。
  - 查 ObjC 类的子类时，除 ObjC 表外再并入 Swift 表里父类 runtime 名相同的类，同一个类型只留一条。
  - 一条关系指向的 Swift 协议先按 mangled 名找，找不到才按限定名；祖先树与遵守者两个方向的答案一致。

### MachOSwiftSection · `SwiftSectionKit`

```swift
public enum RelationshipSearchScope: Sendable, Hashable {
    /// The request's own image, and these.
    case images(additional: [MachOSource] = [])
    /// Every image of the dyld shared cache the request's image comes from, or
    /// of the running system's when it is a file, which is searched as well.
    case entireDyldSharedCache
}

public enum RelationshipReport: Sendable, Hashable {
    case text
    case json
}

public struct TypeHierarchyRequest: Sendable, Equatable {
    public var typeName: String
    public var source: MachOSource
    public var dependencySearchPaths: [DependencySearchPath]
    public var includesAdoptedProtocols: Bool
    public var report: RelationshipReport
    public var destination: ProductDestination

    public func run(output: some SwiftSectionOutput) async throws
}

public struct TypeRelationshipsRequest: Sendable, Equatable {
    public var typeName: String
    public var source: MachOSource
    public var searchScope: RelationshipSearchScope
    public var isRecursive: Bool
    public var report: RelationshipReport
    public var destination: ProductDestination

    public func run(output: some SwiftSectionOutput) async throws
}

public enum TypeRelationshipsRequestError: Error, LocalizedError, Sendable, Equatable {
    case typeNotFound(name: String, searchedImagePaths: [String])
    /// An image to search besides the request's own could not be read.
    case searchImageNotReadable(MachOSource, reason: String)
}
```

- ObjC 索引照 `ObjCInterfaceSession` 传 `suppliedClasses`，RV 维持不传。泛型类等没有 class object 的 Swift 类，父类、子类与采纳的 ObjC 协议都由 Swift 表给出，传不传答案都一样；命令行传它，是为了让指向 class stub 的分类读得出来，不被误报成「没读全」。
- 搜整个缓存时一次只处理一个镜像：同一缓存里的 `MachOFile` 没有放开并行读。没有 ObjC 类、协议、分类列表也没有 Swift 类型与遵守记录的镜像直接跳过。进度走 `reportProgress`。
- 类型没找到时退出码非零，错误里带上搜过的镜像。追加的镜像读不出来也是错误，在开始索引之前就报，不悄悄少搜一个。
- 查 struct 或 enum 不报错，写明它没有这两种关系：同一个名字可以既是类又是 struct。没有结果时写出「没有」，并说明只对搜过的镜像成立。
- `relationships` 没有 `--dependency-search-path`：它不读依赖。

输出样例（名字取自 macOS 27.2，内容为示意）：

```text
$ swift-section hierarchy NSButton --uses-system-dyld-shared-cache -n AppKit
NSButton           AppKit
  NSControl        AppKit
    NSView         AppKit
      NSResponder  AppKit
        NSObject   libobjc.A.dylib

$ swift-section relationships NSView --uses-system-dyld-shared-cache -n AppKit --search-image SwiftUI
// Searched 2 images: AppKit, SwiftUI
NSView (Objective-C class, AppKit)
  NSControl              AppKit
  SwiftUI.NSHostingView  SwiftUI
  ...
```

JSON 是一个对象：`formatVersion`、`searchedImagePaths`、`results`；每个结果有 `type`（`RelatedType` 的编码）与 `nodes`（`RelationshipNode` 的编码）。

## 影响

### 源码兼容性（source compatibility）

- **MOS、MSS：纯新增。** `ObjCInterfaceIndexer.init` 只多一个带默认值的参数；把它当函数值传的写法会受影响，已知下游没有这种用法。
- **RV：内部重构。** `RuntimeEngine` 的公开方法、命令与线上消息的编码都不变。

### 下游影响

- RV：步骤 7、8、10 改写，步骤 14 改钉。
- `swift-section` 用户：多两个子命令；已有命令的输出逐字节不变，只有一个例外：类型全都不可复制的镜像（只有 `__swift5_types2`），`dump` 与 `interface` 原来一个类型都读不出，现在读得出。
- 已知的另外四个下游项目：不用改。

### 文档与示例

Release note 要写：`swift-section` 新增 `hierarchy` 与 `relationships`；新 product `TypeRelationships`；`ClassHierarchyDumper` 废弃。

## API 演进与废弃策略

- `ClassHierarchyDumper`（`@_spi(Internals)`，已随版本发布）标 `@available(*, deprecated, message:)`，下一个破坏性版本删除。
- MOS 的三种关系事件保留，不标废弃：外部调用方可能在用，保留没有成本。

## 落地步骤

三个仓库各开功能分支，用本地依赖联调；全部做完再按 MOS → MSS → RV 的顺序发版改钉，中途不发带已知毛病的版本。

1. **RV 录基准** —— `RelationshipBaselineTests`
   - 依赖：无
   - 行为：
     - 进程内与离线两种读取器各录一份
     - 锚点覆盖 ObjC 类、注册给 ObjC 的 Swift 类、泛型父类、ObjC 协议、`@objc` 协议、Swift 协议、struct
     - 每个锚点录祖先树、后代树、直接子类、遵守者、父类链、配对，另录一组限定镜像的查询
     - 「前期调研」的前四处毛病各有一条用例，写明现在的错误结果；第 5、6 处录在快照里（第 7 处到步骤 6 才发现，用例随步骤 9 补）
     - 快照只在录制时的 macOS 版本上比较，别的版本上取消并报警告
   - 验收：未改实现的 `next` 上跑该套件两遍 → 退出码 0，两遍的快照文件逐字节相同
   - 证据：`swift test --filter RelationshipBaselineTests` 录制之后又跑两遍，退出码都是 0，各 5 个用例，六份快照逐字节未变；故意改坏一份快照后退出码 1，指出文件、行号与差异
2. **MOS 的 ObjC 关系表** —— `ObjCRelationshipTable`、`ObjCInterfaceIndexer`
   - 依赖：无
   - 行为：
     - 不打开 `recordsRelationships` 时 `relationshipTable` 为 `nil`
     - 类内声明的采纳排在分类加上的之前，两者在同一次查询里返回
     - 只有 `isSwiftStable` 不同的两条都保留，三个字段全同的合成一条
     - 分类加上的采纳记分类所在镜像的路径
     - `superclassNamesBeyondImage` 对父类就在本镜像的类，返回越过镜像之后的那几层
     - 打开与不打开，`objc` 接口渲染的输出相同
   - 验收：`swift test --filter ObjCIndexingTests` 退出码 0；对 AppKit 建表，`NSView` 的直接子类数与事件流折叠出的一致
   - 证据：`swift test --filter ObjCIndexingTests` 退出码 0，58 个用例；AppKit 的全部类与协议，从缓存文件与已加载镜像各读一遍，都与事件流折叠的结果一致，`NSView` 的直接子类 326 个
3. **MSS 的父类表，特化改用它** —— `ClassInheritanceTable`、`IndexerConformanceProvider`
   - 依赖：无
   - 行为：
     - 根类、读不出、有父类三种状态分得开
     - 绑定了泛型实参的父类同时给出绑定名与泛型类本身的名字
     - wrapper 读不出的类仍发降级事件，且走查仍在大栈上
     - 特化候选、`subclasses(of:)`、`superclassLink(of:)` 与改前相同
     - 加入新的 sub-indexer 后结果包含它的类
   - 验收：`swift test --filter SwiftSpecializationTests --filter SwiftIndexingTests --skip IntegrationTests` 退出码 0，已有用例不改断言
   - 证据：同一条命令退出码 0，157 与 136 个用例；fixture 70 个类与四个系统框架 1,425 个类改前改后逐字节相同；937 个父类的四个名字与 RV 的算法差异 0
4. **MSS 的名字表与 class object 名表** —— `MangledNameTable`、`SwiftClassObjectIndex`
   - 依赖：无
   - 行为：
     - 按 mangled 名查回类型与协议，`@objc` 协议也在内
     - 非泛型 Swift 类按 descriptor 查到 runtime 名，`@objc(自定义名)` 的类也查得到
     - 泛型类与它的静态特化不进表
     - `MachOImage` 与 `MachOFile` 答案相同
   - 验收：`swift test --filter SwiftObjCInteropTests --filter SwiftIndexingTests --skip IntegrationTests` 退出码 0
   - 证据：同一条命令退出码 0，67 与 145 个用例；AppKit、SwiftUI、Foundation 的 817 个类两种读取器答案相同，进程内与 RV 的算法差异 0；系统缓存里 52,890 个 Swift 类与参考实现差异 0；名字表与 RV 的算法逐条相同
5. **新模块骨架：Swift 关系表与图的增删查名** —— `TypeRelationships`、`Package.swift`、模块文档
   - 依赖：2、3、4
   - 行为：
     - 建表不持有索引器：表还在，索引器可以释放
     - 插入同一镜像的表替换旧表，移除一种语言不影响另一种
     - `types(named:)` 依次按 runtime / mangled 名、限定名、末段名命中
     - 只被引用、没有镜像声明的类型也查得到，镜像为空
     - `counterpart` 来回各走一次得到自己
   - 验收：`swift test --filter TypeRelationshipsTests --skip IntegrationTests` 退出码 0
   - 证据：同一条命令退出码 0，27 个用例；改坏六处实现后退出码 1，六处都有用例变红；AppKit 与 SwiftUI 的表两种读取器逐条相同（6,082 与 34,837 行），类配对与步骤 4 的名表一条不差（356 与 346）。依赖升到 MachOKit 0.57.100 之后随步骤 6 重跑，仍全部通过
6. **图的走查与裁剪** —— `RelationshipGraph+Queries`、`+Trees`、`+Scope`
   - 依赖：5
   - 行为：
     - 从 RV 搬来的规则各一条用例：环剪断、两条路径各保留、深度上限、取消时抛错
     - 协议多份拷贝只算一个，选哪份与镜像插入顺序无关
     - 列表丢掉找不到 Swift 一面的类，祖先链保留它的 ObjC 一面
     - Swift 类越过 ObjC 父类继续往上，父类未索引时用 class object 的记录补齐
     - 裁剪后只留目标镜像的类型和通向它们的节点
   - 验收：同上套件退出码 0；用现编的双镜像 fixture，不依赖系统框架
   - 证据：`swift test --filter TypeRelationshipsTests --filter SwiftIndexingTests --filter SwiftObjCInteropTests --filter SwiftSpecializationTests --filter Scan` 退出码 0，其中新增 29 个用例；改坏十三处实现后退出码 1，每处都有用例变红

C1. **检查点：库能独立回答 RV 的全部关系问题** —— 依赖：步骤 6
   - 验收：写一个只用两个库的测试，在 Foundation、AppKit、SwiftUI 上重放步骤 1 的锚点 → 两种读取器都与进程内基准逐条相同，只有 `hierarchy` 一节与 `__C.CALayer` 那一行例外
   - 证据：主会话重跑 `swift test --filter TypeRelationshipsTests --filter Scan`（含一次性的重放测试）退出码 0；两种读取器各比 125 节、5,525 行，逐条相同，例外只有没比的 `hierarchy` 25 行与 `__C.CALayer` 1 行。五个镜像上查 `NSObject` 的全部后代（3,538 个节点）约 50 毫秒，debug 构建

7. **RV 改查图** —— RV 的 graph store、两个 resolver、两个包装索引器、两个 factory
   - 依赖：C1
   - 行为：
     - 进程内基准除 `__C.CALayer` 一行外逐条相同，已有的关系与 Inspector 测试不改断言
     - 离线基准重录，与进程内基准只差 `hierarchy` 与还没换掉的 `counterpart`
     - 载入中的镜像不影响正在进行的查询
     - 卸载镜像后它的类型不再出现，表随之释放
   - 验收：RV 核心包中名字含 `Relationship`、`Hierarchy`、`IndexAggregate` 的套件退出码 0
   - 证据：`swift test --filter Relationship --filter Hierarchy --filter IndexAggregate`（另加接口快照与全文搜索两组）退出码 0，76 个用例；进程内快照只差 `CALayer` 那一行，离线重录后与进程内只差 `hierarchy` 与 `counterpart`；改坏四处都有用例变红。五个镜像 18,448 个类型的全部答案改前改后逐行比过，差异都来自库的选择规则。源码加 595 行、删 2,070 行
8. **RV 的配对改用库** —— `RuntimeSwiftSection`、`RuntimeImageReading`
   - 依赖：7
   - 行为：
     - 进程内的侧边栏两面互跳、`isObjCProtocol` 标记、关系行的 Swift 一面都与改前相同
     - 离线也配得上：重录后与进程内基准只差 `hierarchy`，步骤 1 里那条用例改成两种读取器同一个答案
   - 验收：`RuntimeObjectCounterpartTests`、`SwiftDefinedObjCProtocolTests`、基准套件退出码 0
   - 证据：`swift test --filter Counterpart --filter SwiftDefinedObjCProtocol --filter Relationship --filter Hierarchy`（另加索引、接口快照与全文搜索几组）退出码 0，113 个用例；五个镜像的 2,276 对配对两种读取器逐条相同；离线与进程内的快照只差 `hierarchy`。改坏五处都有用例变红。源码加 23 行、删 133 行

C2. **检查点：搬迁完成且没有变慢变大** —— 依赖：步骤 7、8
   - 验收：RV 核心包全量测试没有新增失败；载入 Foundation、AppKit、SwiftUI 后的常驻内存与载入时间，和基准提交各跑三次对比 → 增幅都不超过 5%
   - 证据：`RuntimeViewerCore` 全量 `swift test` 退出码 0，1,478 个用例，没有失败。release 构建载入三个镜像各跑三次取平均：CPU 时间 19.3 → 17.6 秒；常驻内存 710 → 745 MB（+4.9%）；堆内存 121.7 → 128.5 MB（+5.6%），多出的约 7 MB 是关系表。步骤 9 合入时压小了表，全部做完后重量：18.2 秒、698 MB、124.9 MB（+2.6%），都在 5% 以内

9. **修：漏掉的遵守者、泛型子类与 `@objc` 协议的 Swift 一面** —— `RelationshipGraph+Queries`
   - 依赖：C2
   - 行为：
     - 分类给别的镜像的类加上协议，该类出现在遵守者里
     - 泛型 Swift 类出现在它的 ObjC 父类的子类里
     - 同一个类经两张表都查到时只列一次
     - `@objc` 协议从哪一面问，遵守者与细化协议都相同
     - 别的镜像用 Swift 扩展或分类加上的遵守，在遵守者与祖先树两个方向都出现
     - 类从哪一面问，子类与后代都相同
     - 同一镜像里限定名相同的两个私有协议各算各的，`NSHostingView` 的祖先树里两个 `RootRendererHost` 都在
     - 声明该类的镜像不在图里时，库给出名字、镜像为空；RV 造不出对象，仍不列
     - 没有 class object 的 Swift 类，采纳的 ObjC 协议在遵守者与祖先树两个方向都出现，写在同一模块的 extension 上、文件剥了本地符号时也一样；按它在 ObjC 一侧的名字问，答案与 Swift 一面相同
     - 两个镜像声明同名类型时各算各的，子类、遵守者与别的镜像加上的协议都不串；从 C 导入的类型与同名的 `@objc` 协议仍算一个
     - Swift 一侧读不出父类时，用 class object 记的父类
   - 验收：先在 RV 看到步骤 1 里那两条用例变红，修后变绿；实测 `NSPasteboardWriting` 的遵守者含 `NSString`，`NSView` 的子类含 `NSHostingView`
   - 证据：库的套件与 RV 的关系套件退出码 0，改坏二十九处都有用例变红；`NSPasteboardWriting` 的遵守者含 `NSString`，`NSView` 的子类含 `SwiftUI.NSHostingView`。RV 里五个镜像全部类型的答案新旧对比，差异都归得进这几条，剩余 0 条
10. **修：继承链只留一套** —— RV 的 `_hierarchy(for:)`、`RuntimeImageReading.classHierarchy`；MSS 的 `ClassHierarchyDumper` 标废弃
    - 依赖：C2
    - 行为：
      - `hierarchy(for:)` 仍以类自身开头，其后与 `superclassChain` 逐层一致，两种读取器相同
      - C++ 类的链不变
      - 泛型类在进程内也给出父类链（旧路径返回空），离线读取器越过第一个 ObjC 父类继续往上（旧路径停在那里）
    - 验收：`RuntimeInspectorHierarchyTests` 与新增的一致性用例退出码 0；与旧路径在 AppKit、SwiftUI 上逐类对比，差异只有七种：类名写法、进程内的泛型类、进程内 C 导入的 CF 类（原来为空，现在给出自身）、进程内纯 Swift 类少一层 `Swift._SwiftObject`、同样的类从 ObjC 一面问少一层 `_TtCs12_SwiftObject`、离线越过 ObjC 父类之后的几层、进程内没有 class object 的类在父类镜像没索引时停在那个父类
    - 证据：`RuntimeInspectorHierarchyTests`、`RelationshipBaselineTests` 等 188 个用例退出码 0；逐类查五个镜像的全部类，`hierarchy` 与父类链逐层一致。5,772 个类里进程内变了 1,612 个、离线 988 个，都在七种之内
11. **`swift-section hierarchy`** —— `TypeHierarchyRequest`、`HierarchyCommand`
    - 依赖：C1
    - 行为：
      - 类、协议、struct、enum 各印各的形状，`--protocols` 加上每层采纳的协议
      - 父类在依赖镜像里时只索引声明它的那个镜像
      - 依赖找不到时这一层只印名字，命令照样成功
      - 镜像的 ObjC 一侧没读全时在 stderr 上报，写明漏了哪个列表、几条
      - 没有 ObjC 元数据的镜像（例如内核）也能查，不会停掉进程
      - 同名类型全部列出，各标镜像
    - 验收：`swift run swift-section hierarchy NSButton --uses-system-dyld-shared-cache -n AppKit` → 末行为 `NSObject   libobjc.A.dylib`，退出码 0
    - 证据：退出码 0，末行 `NSObject   libobjc.A.dylib`；协议、struct、`--protocols`、`--json` 各跑过一次，不存在的类型退出码 1。`SwiftSectionKitTests`、`SwiftSectionCommandTests` 与守卫套件退出码 0，改坏七处都有用例变红。release 构建查 `NSButton` 4.7 秒，`SwiftUI.NSHostingView` 10 秒、峰值 170 MB
12. **`swift-section relationships`** —— `TypeRelationshipsRequest`、`RelationshipsCommand`
    - 依赖：9
    - 行为：
      - 输出写明搜了哪些镜像
      - `--search-image` 按名字在同一缓存里找，按路径读文件，找不到报错
      - 被查类型可以不在被搜镜像里声明
      - `--json` 可以解码回 `RelatedType` 与 `RelationshipNode`
      - 类型找不到时退出码非零
      - 输出路径写不进去时，在开始索引之前就报错
    - 验收：`swift run swift-section relationships NSView --uses-system-dyld-shared-cache -n AppKit --search-image SwiftUI --json` → `results` 里有 `NSHostingView`
    - 证据：`SwiftSectionKitTests`、`SwiftSectionCommandTests` 与守卫套件退出码 0，改坏八处都有用例变红；查 `NSView`，AppKit 一个镜像 4.7 秒、加 SwiftUI 8.7 秒、343 个直接子类。步骤 9 合入后重跑，`results` 里有 `SwiftUI.NSHostingView`
13. **搜整个缓存** —— `RelationshipSearchScope.entireDyldSharedCache`
    - 依赖：12
    - 行为：
      - 单个镜像读失败只跳过它并报诊断
      - Swift 或 ObjC 任一侧没读全的镜像单独计数，一起搜的单独文件也算
      - 任一时刻只有一个镜像的索引在内存里
      - 进度写到 stderr，不混进产物
    - 验收：在 Ultra 上搜 `NSControl` 的子类 → 跑完、退出码 0、峰值内存不超过 4 GB；耗时记进「实测结果」。超过 10 分钟就停下，把数字交给用户决定要不要先做更轻的只读关系的走查
    - 证据：Ultra 上搜 `NSControl` 的子类退出码 0，4,115 个镜像（798 个没有元数据、不建索引，读不出的 0 个），527 秒，峰值 footprint 616 MB；加 `--recursive --json` 430 秒，1,006 个节点，能解码。同名类型分开之后重跑，990 个节点：少的 17 个是 iOSSupport 里与 macOS 同名的类，父类其实是 `UIButton`、`UILabel` 等；多的 1 个是 SwiftUI 的一个私有类。相关套件退出码 0，改坏十三处都有用例变红

C3. **检查点：同一个问题，RV 与命令行答案相同** —— 依赖：步骤 10、12
    - 验收：步骤 1 的锚点分别问 RV 核心包与 `swift-section relationships --recursive --json`，镜像集合相同 → 类型集合相同
    - 证据：同样五个镜像，release 构建的命令行对照 RV 核心包录下的答案，退出码 0；20 个锚点、30 个问题（子类、细化协议、遵守者，最多的一个 771 条）没有一处不同。命令行另外列出 3 个声明镜像不在这五个里的类型，RV 造不出对象、照步骤 9 的规则不列

14. **文档、skill、发版改钉** —— 各仓库的文档行与 `Package.swift`
    - 依赖：C3、11、13
    - 行为：skill 里写到的 flag 都能在 `--help` 里找到；两个库的模块清单与索引有新模块
    - 验收：MSS 全量测试（跳过 IntegrationTests）与渲染 A/B 通过，已有命令输出逐字节相同；RV 改钉后全新解析依赖能编过
    - 证据：MSS 全量退出码 0，3,073 个用例；渲染 A/B 退出码 0，96 对逐字节相同；插件校验通过，skill 里的 flag 都在 `--help` 里。RV 改钉到两个库的正式版本后，全新解析依赖，核心包 1,494 个用例通过，官方版 App 编过；Tuist 检查里锁文件一致，红的一处是 RV 工程文件在 `next` 上早有的设置

## 实测结果

Mac Studio（M3 Ultra），macOS 27.2.1，Xcode 27.2；三个仓库对着彼此的功能分支编译。

| 全量测试 | 用例 | 结果 |
|---|---|---|
| MSS（跳过 IntegrationTests） | 3,073 | 退出码 0 |
| MOS | 500 | 退出码 1，两处红基线就有：一组老的 XCTest 要读仓库外的文件，读不到就停掉进程，同组后面的用例因此没有跑；`cAndCPlusPlusStoreLeavesObjectiveCNamesOut` 的计数对不上 |
| RV 核心包 | 1,494 | 退出码 0 |

| RV 载入 Foundation、AppKit、SwiftUI（release，三次平均） | 改前 | 改后 | 变化 |
|---|---|---|---|
| CPU 时间 | 19.3 秒 | 18.2 秒 | −5.6% |
| 常驻内存 | 710 MB | 698 MB | −1.8% |
| 堆内存 | 121.7 MB | 124.9 MB | +2.6% |

- **已有命令的输出**：`dump` 与 `interface` 改前改后 96 对逐字节相同，两份存档缓存 24 对、五个模拟器 48 对、已加载镜像 24 对。
- **搜整个缓存**：4,115 个镜像里搜 `NSControl` 的全部后代（990 个），release 构建两趟平均 466 秒（CPU 时间 444 秒），峰值 footprint 563 MB，没有读不全的镜像。
- **没做的验证**：没有实际附加到别的进程；RV 改钉后没有编 Release 归档、Mac Catalyst 与 iOS，也没有启动 App 看界面，由它的 3.1.0 发版流程覆盖。

## 后续项

- **第二份提案《成员地址与单类型接口下沉》**：`memberAddresses(for:)`、`printedDefinitions(for:)` 的归组规则、`SwiftDefinedObjCProtocols` 的标记，以及 `swift-section members` 与 `interface --type`。与关系查询没有依赖，分开做能先交付本提案，每份的改动也更小。
  - 起草时一并考虑另一个只读离线文件的宿主提的四样需求，范围由用户定：
    - 成员带名字、种类、是否静态、未加 slide 的虚拟地址（不减 shared region 起点）；重载分得开，同一地址的几个成员都列出来，getter 与 setter 各算一个。身份用「所属条目 + 符号名」，Objective-C 用正负号加 selector，地址只当属性。
    - interface 文本里每个成员占的范围由库直接给，不靠调用方解析注释：用现有的 `AnnotationRegion` 标记，默认关闭，标识与成员列表用同一个键。
    - 一个镜像的类型列表：Objective-C 与 Swift 合成一份，配对的只算一个，带嵌套与分类。库给事实，排序、分组、显示名与图标留给宿主。
    - 哪个镜像声明了某个类型：给一个 `RelatedType`（或种类加名字）和一组候选镜像，不建索引就答得出，用来从 interface 里跳到还没读过的镜像。候选可以是一个 Mach-O 的依赖，也可以是整个系统缓存。`RelationshipGraphLoader.dependencyImage(declaring:)` 已经这样从导出表里找，只是没有公开。
  - 起草前要在 RV 里核实的两处（读代码得出，没有运行验证）：
    - 归组规则分在两处：「一个条目印哪些定义」与「镜像里有哪些条目」，某个 extension 可能印两遍或一遍都没有，应当一起下沉。
    - `memberAddresses(for:)` 没走归组规则：类型条目不收 extension 与 conformance 里的成员，协议不收默认实现，析构函数也不在，而 interface 都会印。
- **只读关系的轻量走查**：搜整个缓存七到九分钟，其中建 Swift 索引占近九成，ObjC 索引只占一成。要更快得给 Swift 一侧做一条只读类型名与遵守记录的路，只做 ObjC 的省不了多少。
- **搜整个缓存时不必点名镜像**：现在仍要用 `-n` 给一个，虽然给哪个都一样。
- **点名搜索时，Swift 一侧多半没有提示**：`hierarchy` 与 `--search-image` 只报 ObjC 一侧漏掉的，以及读不出的 `__swift5_types2`。Swift 索引器遇到读不出的节会发事件，命令行的事件处理器不印，别的命令也一样；只有搜整个缓存时会报。
- **附加到别的进程时，类型的另一面查不到**：被附加进程只收到系统类型的一面，不知道另一面的名字，三种情形会漏（已裁决清单 A131）。基线上这几种情形一条都查不到。可行的做法是在图里给没有镜像声明的类型推出另一面的名字，命令行只搜单个文件时也受益。
- **点名搜索没读全时，JSON 与首行看不出来**：只有 stderr 上的警告；搜整个缓存时两处都有。
- **`objc dump` 遇到内核文件会停掉进程**：`ObjCInterfaceIndexer` 把内核的高位段地址当有符号数读。基线就有；`hierarchy` 与 `relationships` 靠「没有 ObjC 元数据就不建索引」避开了，其余 `objc` 子命令没有试。
- **别的子命令算完才发现输出路径写不进去**：`dump`、`interface`、`snapshot`、`diff`、`evolution` 与 `objc` 的对应命令都是这样。基线就有；`ProductDestination.checkCanBeWritten()` 可以直接拿去用。
- **「一个协议细化了哪些协议」有三份相近的读取代码**：`ProtocolFactsResolver`、`ObjCProtocolAdoptionIndex` 与这次的 `SwiftRelationshipTable+Builder`。前两份各有自己的输出形状，这次没有合并。
- **聚合 indexer 的合并缓存可能过期**：`allAllTypeDefinitions` 等缓存不会因为某个 sub-indexer 自己再加 sub-indexer 而失效。基线就有，与本提案无关。
- **RV 的 Find 关系树里，两个同名类型的先后不固定**：候选类型只按显示名排，相同时按扫描先后，而那个次序来自字典。实例是 `SwiftUI.Coordinator`。基线就有；排序里再比一次 `name` 就行。
- **RV 有一条计时用例会偶尔变红**：`RuntimeDriverKitSharedCacheTests.mainFileURLIsCachedWithoutReopeningHostSharedCache` 要求 1,000 次调用不超过 5 毫秒，机器忙时实测 5.1–5.6 毫秒。与本提案无关。
- **RV 用上搜整个缓存**：RV 只搜已载入的镜像，要不要提供入口是产品问题，不在本提案内。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-25 | Created as Draft | 用户问 `swift-section` 有没有 RV 那样的继承与遵守查询，随后决定把 RV 有而两个库没有的二进制分析功能下沉，只维护一份实现 |
| 2026-12-25 | 范围 | 二进制分析全部下沉；引擎、通信、全文搜索、注入、界面留在 RV；C++ 与整镜像导出不做 |
| 2026-12-25 | 拆成两份提案 | 先做关系查询，成员地址与单类型接口随后；否了一份全包，步骤太多、中途不好单独交付 |
| 2026-12-25 | 可选工序 | 用了带验收、独立方案对比，没用小实验 |
| 2026-12-25 | 独立方案对比 | 差异 9 处：查证吸收 5 处，问用户 3 处，用户的要求已回答 1 处；没有转小实验的 |
| 2026-12-25 | 表与图分属两库 | ObjC 表放 MOS、Swift 表与图放 MSS；否了全放 MSS，只用 MOS 的下游会拿不到 ObjC 关系 |
| 2026-12-25 | ObjC 表在走查时记录 | 否了从轻量记录事后重建：记录的迭代顺序不稳定，同名分类会互相覆盖 |
| 2026-12-25 | 搜索范围默认只有指定镜像 | 另可追加镜像或搜整个缓存；否了默认带上依赖闭包，子类与遵守者多半在依赖它的镜像里而不是它依赖的镜像里 |
| 2026-12-25 | 命令与 RV 命令行同名 | 否了 `ancestors` / `descendants` / `conformers` 三个命令，两个工具保持一套记法 |
| 2026-12-25 | 先等价搬迁再修毛病 | 否了边搬边改：结果有差异时分不清是修好了还是搬坏了 |
| 2026-12-25 | Accepted | 用户批准，开始实现；每步交给 subagent，互不依赖的步骤同时做 |
| 2026-12-26 | 父类的 mangled 名可以为空 | remangle 失败时留空而不是丢掉这个父类；在 AppKit、SwiftUI、SwiftUICore、Foundation 上一个都没有 |
| 2026-12-26 | 读不出的类由声明它的镜像上报 | 表按镜像建，降级事件跟着走；只在聚合 indexer 上挂处理器的宿主收不到 sub-indexer 的这类事件 |
| 2026-12-26 | 离线配不上的毛病不搬 | 录基准时发现的第四处毛病出在读指针，新表本来就读得对；离线基准在搬迁时重录，改以进程内基准为准 |
| 2026-12-26 | 录基准发现的另外两处 | `@objc` 协议两面答案不同，先照搬、步骤 9 修；没索引的父类写成 `__C.` 开头，不搬，图里统一用 runtime 名 |
| 2026-12-26 | 旧 ABI 标记的 Swift 类也算 | RV 只认 `isSwiftStable`，离线读为旧系统编的二进制会漏类；本机系统缓存里没有这种类，不影响基准 |
| 2026-12-26 | 建表入口标 `@_spi(Support)` | `SwiftDeclarationIndexer` 本身在这个 SPI 里，公开的 init 用不了它；宿主写 `@_spi(Support) import TypeRelationships` |
| 2026-12-26 | `RelatedType` 有公开的逐字段 init | 宿主要拿自己手里的名字去问图 |
| 2026-12-26 | `types(named:)` 每个类型只返回代表 | 协议不按拷贝各列一条，Swift 类给 Swift 一面，与 RV 选候选的规则一致 |
| 2026-12-26 | 图里的镜像按路径排序 | 几个镜像都能回答时取路径最小的，答案与载入顺序无关；RV 取先登记的那个，只在两个镜像声明同名类时不同 |
| 2026-12-26 | 祖先树与细化协议不排序 | 保持 metadata 的记录顺序，与 RV 相同；其余列表与层级照旧按限定名排 |
| 2026-12-26 | 同名私有协议先照搬、步骤 9 修 | 重放基准时发现的第 7 处毛病；库按 mangled 名找本来就分得清，搬迁时改成与 RV 相同，免得基准多一处例外 |
| 2026-12-26 | 第 1 处毛病两个方向一起修 | 别的镜像加上的遵守不只来自分类，也来自 Swift 扩展，祖先树同样漏；只修遵守者会让两个方向的答案不一致 |
| 2026-12-26 | 步骤 11 改为依赖 C1 | 它只用步骤 6 定下的接口，与 RV 那几步没有共同的文件，和步骤 7 同时做；步骤 9 只改答案、不改接口 |
| 2026-12-26 | 两个请求的 `run` 不收 `environment` | 用不到它；库里现有的请求也是用得到才收 |
| 2026-12-26 | `RelationshipNode` 有公开的 init | 命令行的报告要拼走查不直接产出的层级，否则得另写一个形状相同的类型 |
| 2026-12-26 | 名字只在给定镜像里查一次 | 在补依赖之前查；补完再查，依赖里的同名类型会混进来，结果随碰巧载入了谁而变 |
| 2026-12-26 | RV 的 ObjC 聚合索引删掉 | 它只服务关系查询；Swift 一侧的聚合留给泛型特化 |
| 2026-12-26 | 搬迁允许的差异多四类 | 对照全部类型时发现：没索引的 ObjC 父类一律去掉 `__C.`；几个镜像都有描述符的 C 类型按自己镜像的记录回答；不限镜像时 `@objc` 协议的代表是声明它的镜像那份；显示名完全相同的几项先后不同。都比原来合理，不加补丁去还原 |
| 2026-12-26 | 遵守者找不到声明镜像时留下名字 | 名字就记在被搜的镜像里，丢掉等于瞒报；命令行默认只搜一个镜像时最常遇到。RV 的列表造不出对象会自己略过，显示不变 |
| 2026-12-26 | 步骤 9 的库部分提前在单独的分支上做 | 与步骤 8、12 没有共同的文件；迁移检查点 C2 通过之后才合进来，不影响等价对照 |
| 2026-12-26 | 搜整个缓存的内存上限按 footprint 算 | 常驻内存把映射进来的缓存页也算进去，搜整个缓存时必然很大，说明不了问题；两个数都记 |
| 2026-12-26 | `--search-entire-cache` 与 `--search-image` 互斥 | 范围是二选一的枚举；两个都给多半是写错了，报用法错误 |
| 2026-12-27 | 检查点 C2 按通过处理，另压关系表 | 常驻内存与时间都在 5% 以内；堆内存最稳定，却略超 5%，不拿它不在验收口径里当理由，在库里收掉多余容量后重量 |
| 2026-12-27 | 图里加一张名字索引 | 修完第 1 处毛病后每一层都要问全部镜像，多放 400 个镜像时查 `NSObject` 的后代要 2.3 秒；有了索引降到 0.06 秒，按镜像数线性增长 |
| 2026-12-27 | 退回限定名只在 mangled 名没有声明时用 | 五个系统镜像里需要退回的是 0 条；留着这条路是防两个镜像把同一个协议的 mangled 名拼得不一样 |
| 2026-12-27 | MOS 的关系表多两个公开接口 | `categoryAdoptedProtocolNames(ofClassNamed:)` 给祖先树用，`categoryAdopterNames` 给名字索引用 |
| 2026-12-27 | 继承链合一允许的差异由四种加到六种 | 动手前逐类比出另外两种：进程内的 CF 类原来为空，注册给 ObjC 的纯 Swift 类从 ObjC 一面问也列出 Swift 的根类。两种都直接来自「以类自身开头、其后与父类链一致」这条规则 |
| 2026-12-27 | 读不全的镜像不算搜过 | 索引器读不出某个节时照样继续，表里就悄悄少一块；单独计数并点名，否则报告看着完整，其实漏了 |
| 2026-12-27 | 搜整个缓存时不主动清缓存 | 为被链接的镜像建的缓存约 250 MB，每 100 个镜像清一次只省 90 MB、多花 30 秒，还会清掉宿主自己的条目 |
| 2026-12-27 | 继承链再放行一种差异 | 旧路径跑 metadata accessor，不管父类的镜像索引没索引都走得到顶；没有 class object 的类，新路径只读得到第一个没有镜像声明的父类。只索引 AppKit 与 SwiftUI 时 4,098 个类里有 28 个变短，与 Inspector 一直以来的答案一致 |
| 2026-12-27 | 类的两面答案相同也算在步骤 9 里 | 原来从 Swift 一面问，看不到以 ObjC 类身份继承它的子类；与 `@objc` 协议的两面是同一类毛病 |
| 2026-12-27 | Swift 的根类从哪一面问都不算父类 | 直接继承它的类，从 ObjC 一面问原来仍会列出 `_TtCs12_SwiftObject`，两面不一致 |
| 2026-12-27 | ObjC 一侧没读全靠对数发现 | `ObjCInterfaceIndexer` 把读不出的列表当空的，不抛错也不发事件；拿列表节放得下的条数与读出的条数比，不必给那个库加接口 |
| 2026-12-27 | 弱链接的类在系统里不存在时，它的分类不算漏 | 运行时也忽略这种分类；macOS 27.2 里只有 AudioDSPGraph 一个，算进去会让每次搜整个缓存都报「没读全」 |
| 2026-12-27 | 输出路径先查再索引，看目录能不能加文件 | 报告先写临时文件再替换，目录不许加文件时，已有的可写文件也写不进去 |
| 2026-12-27 | 没有 class object 的 Swift 类只由 Swift 表回答 | 它采纳的 ObjC 协议不留 Swift 遵守记录，两个方向都查不到；ObjC 表里有没有它取决于宿主传没传 `suppliedClasses`，那份记录里别的镜像的父类写的还是 Swift 名。改由 Swift 表读：类声明上写的在类数据里，类有 resilient 祖先时 extension 上写的在一个指向 class stub 的分类里 |
| 2026-12-27 | 声明类型的镜像是类型身份的一部分 | macOS 与 iOSSupport 的两份 SwiftUI 有五千多个同名类型，原来会互相混进子类与遵守者。从 C 导入的类型例外：用到它的每个镜像都有一份描述符，说的是同一个类型 |
| 2026-12-27 | 查祖先慢了约两成，照收 | 每个类型多核对一次同名的是不是自己；走完五个镜像的 18,000 多个类型共 0.28 秒，单个类型约 15 微秒，建表时间与内存基本不变 |
| 2026-12-27 | 遵守记录里类型没有名字的不算漏读 | 全系统 868,768 条里只有 4 条：3 条是弱链接、系统里没有的类型，1 条是 `Error` 遵守自己，运行时也忽略 |
| 2026-12-27 | C 类型照 ObjC 协议拷贝的规矩处理 | 用到它的每个镜像都有一份描述符。原来只有祖先树把它们当一个，按名字查、列子类与遵守者时每个镜像各列一条 |
| 2026-12-27 | 只有不可复制类型的镜像也读得出类型 | 读取时先要 `__swift5_types`，没有就连 `__swift5_types2` 也不读，命令行却报「读全了」。老毛病，但改动很小，也关系到这两个命令说的话对不对，一起修了；`dump`、`interface` 同样受益 |
| 2026-12-27 | 两个镜像用 Swift 声明的同名 `@objc` 协议算一个 | 运行时一个名字只有一个协议，采纳它的镜像也不说是谁的。macOS 与 iOSSupport 的 WidgetKit、StoreKit、AVKit 里就有；原来按名字查会列两条，下面却是同一份合并的遵守者 |
| 2026-12-27 | 实现完成 | 完整验证通过，待用户看过后收尾；发版与 RV 改钉另等用户决定 |
| 2026-12-27 | 状态改为 Implemented，编号取 0126 | 用户批准直接收尾，并在 MachOObjCSection 0.10.108 之后依次发两个库的新版本，RV 随后改钉。使用指南与实现说明已随实现写好，不另写；新术语（关系图与关系表、代表与另一面）已登记 |
| 2026-12-27 | RV 改钉到两个库的正式版本 | 随 MOS 0.10.109 与 MSS 0.30.0。MachOKit 0.57 有不兼容改动，两个配套的包跟着挪到首个支持它的提交，其余 pin 不动；已合进 RV 的 `next` |
