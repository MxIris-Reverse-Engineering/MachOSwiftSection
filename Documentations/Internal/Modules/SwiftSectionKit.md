# SwiftSectionKit 模块（及 swift-section 可执行文件）

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftSectionKit/`](SwiftSectionKit/) 目录下。提案：[0058-swift-section-kit](../../Evolutions/0058-swift-section-kit.md)、[0059-dump-declaration-identity](../../Evolutions/0059-dump-declaration-identity.md)、[0060-evolution-interface-available-annotations](../../Evolutions/0060-evolution-interface-available-annotations.md)（只涉及 `ABIEvolutionRequest`）、`type-relationship-queries`（落地前是 [0126-type-relationship-queries](../../Evolutions/0126-type-relationship-queries.md)，只涉及 `Relationships/`）。调用方指南：[SwiftSectionKit.md](../../SwiftSectionKit.md)。

## 模块定位

SwiftSectionKit 是 `swift-section` 每个子命令的库版本：一个子命令对应一个请求类型，`run(output:…)` 执行，产物和诊断交给调用方注入的 `SwiftSectionOutput`。它位于依赖图的最顶层，在 `SwiftInterface`、`SwiftDump`、`SwiftDiffing`、`TypeRelationships`、`SwiftTypeNameResolution`、swift-type-indexing 的 `TypeIndexing` 和 MachOObjCSection 的 ObjC 产品之上；对外是一个 product。

**`swift-section` 可执行文件是它的包装层**（`Sources/Executables/swift-section/`），只做五件事：

1. 声明 flag：`--help` 文本就是 flag 声明本身。
2. 在 `validate()` 里校验 flag 组合。
3. 把 flag 映射成请求（`makeRequest()`），顺带把命令行拼写（模板名、逗号列表、`a=b` 替换）解释成库的值类型。
4. 把库的错误翻译回命令行的历史文案（`CommandLineErrorTranslation`）：usage 错误必须仍是 `ValidationError`，退出码 64。
5. 决定诊断写哪个流（`StandardStreamOutput`）以及退出码。

**命令的新逻辑一律写进 SwiftSectionKit**，可执行文件里只放「命令行怎么拼写」的东西；放进去的别的东西不起一个进程就测不到。

这样分的直接收益是可测：请求是 `Equatable` 的值，输出端可以换成内存记录器，时间与生成器名可以注入，所以每个子命令都能在测试进程里端到端跑完再断言。拆分之前，79 个 CLI 测试没有一个调用过 `run()`。

## 从哪读起

1. 包装层一侧，读任一命令（如 `Commands/DumpCommand.swift`）的 `makeRequest()` 与 `run()`：flag → 请求 → `request.run(output: StandardStreamOutput(…), environment: .commandLine)`。
2. 库一侧，读 [`DumpRequest`](SwiftSectionKit/DumpRequest.md) 的 `run(output:environment:)`：经 [`MachOSource`](SwiftSectionKit/MachOSource.md) 加载，逐个顶层声明交给 [`SwiftSectionOutput`](SwiftSectionKit/SwiftSectionOutput.md)。
3. 要接到下层：`interface` / `diff` / `evolution` 经 SwiftInterface（[`DumpRequest`](SwiftSectionKit/DumpRequest.md#interface--diff--evolution-怎么接-swiftinterface) 有对照表）。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 输出端 | `Output/`：`SwiftSectionOutput`、`SwiftSectionProduct`、`DumpedDeclaration`、`SwiftSectionDiagnostic`、`ProductDestination` | 产物、诊断、索引事件三路分开；写文件由请求自己做 |
| 环境 | `Environment/SwiftSectionEnvironment`（含 `GeneratorIdentity`） | 注入生成器名与当前时间 |
| 输入 | `Inputs/`：`Architecture`、`MachOSource`、`MachOSource+LegacySwiftMetadata`、`SnapshotSource` | 唯一的镜像加载器；Swift 5.0 之前的布局先转写；snapshot 文档或二进制 |
| Swift 侧请求 | `Swift/`：`DumpRequest`、`InterfaceRequest`、`ABISnapshotRequest`、`ABIDiffRequest`、`ABIEvolutionRequest`、`TransformerRequests`；共用的 `ABISnapshotLoading`、`DependencySearchPathUsage`、`CommentTransformerApplication`、`PrivateDeclarationSourceFileRecovery` | `dump`、`interface`、`snapshot`、`diff`、`evolution`、`transformer` |
| ObjC 侧请求 | `ObjC/`：`ObjCInterfaceSession`（含 `ObjCDeclarationKind`）、`ObjCDumpRequest`、`ObjCInterfaceRequest`、`ObjCAPIRequests`（snapshot / diff / evolution 与 `ObjCAPISnapshotLoading`）、`SDKSwiftImportNotesSource` | `objc` 的五个子命令；`--mark-sdk-swift-names` 读 SDK 的 API notes |
| 类型关系请求 | `Relationships/`：`TypeHierarchyRequest`、`TypeRelationshipsRequest`（含 `RelationshipSearchScope`，搜整个 cache 用的 `DyldSharedCacheImages`、`IndexingFailureHandler`）、`ObjCIndexingFailureDetector`；共用的 `RelationshipReport`（含 `RelationshipReportDocument`）、`RelationshipGraphLoader`、`TypeRelationshipsRequestError` | `hierarchy`、`relationships` |
| 单个类型的请求 | `Members/`：`MembersRequest`、`MembersReport`（含 `MembersReportDocument`）、`ImageTypeLookup`；`Swift/InterfaceRequestError` | `members`、`interface --type` |
| CLI 包装层 | `Sources/Executables/swift-section/`：`Commands/`、`ObjC/`（各命令的 `makeRequest()` + `run()`）、`Models/`（选项组、`CommandLineSupport`：flag → `MachOSource`、错误翻译、`ExpressibleByArgument`）、`Output/StandardStreamOutput` | flag 映射、错误翻译、流路由、退出码 |

## 重要类型

- [`SwiftSectionOutput`](SwiftSectionKit/SwiftSectionOutput.md)：输出端协议与命令行实现 `StandardStreamOutput`。三路分开、换行语义、写文件不经过输出端、诊断的流路由只在包装层、`fwrite`、`write(_:declaring:)`。
- [`MachOSource`](SwiftSectionKit/MachOSource.md)：唯一的镜像加载器，以及 `SnapshotSource` 这种输入；写不进它的 flag 组合留在包装层。
- [`DumpRequest`](SwiftSectionKit/DumpRequest.md)：以 `dump` 为例讲全部请求的共同约定、环境、`dump` / `interface` 的开关（含 witness 实现的注入口 `witnessImplementationProviderFactory`：本库不带实现，由宿主提供）、对 SwiftInterface 的接线，以及拆分前后的两类行为差异。

## 单个类型的请求

`MembersRequest` 与给了 `typeName` 的 `InterfaceRequest` 都从 `ImageTypeLookup` 起步：在一个镜像的两张关系表上按名字找类型，规则与 `TypeHierarchyRequest` 相同，再把每个类型对到 Swift 条目（`SwiftInterfaceEntryCatalog.entries(for:)`）与 Objective-C 的类、协议、分类。

- **只读这一个镜像。** 别的镜像的类型也找得到，给出的是本镜像给它加的 extension 与分类。
- **两面各给一个结果。** 注册给 Objective-C 的 Swift 类，Swift 成员与 Objective-C 成员分成两个结果，名字也不同；只有一面的类型，两种语言写的 extension 都归它。没有 class object 的类（泛型类等）在关系图里没有另一面，Objective-C 那个结果的名字取自 `ObjCInterfaceIndexer` 收的补充类。
- **`interface --type` 找到类型却没有 Swift 条目时抛 `InterfaceRequestError.noSwiftDeclaration`**，带着镜像里它的 Objective-C 声明的名字；包装层据此写出该用哪条 `objc interface`。
- **没有代码的成员不列**：`members(in:)` 给出的协议要求在这里去掉，它们的地址是描述符里的记录。
- **协议的默认实现按 extension 分组**，不并进协议那一块，虽然打印器把它们印在一起。
- **索引要重做一遍整个镜像**，两个命令都是；`interface --type` 只省打印。

## 类型关系请求

两个请求方向相反。往上有尽头，所以 `TypeHierarchyRequest` 跟到依赖里去：载入给定镜像、按名字选类型、补上依赖里声明的层级，然后渲染。往下没有尽头，任何镜像都可能有一个子类，所以 `TypeRelationshipsRequest` 只搜调用方点名的镜像或一整个 cache，不补依赖，并在报告里写明搜了哪些。

两边共用的：

- **`RelationshipGraphLoader` 一次只留一个镜像的索引**：索引完把表放进 `RelationshipGraph` 就放掉。没有类对象的 Swift 类（泛型类等）由 Swift 表回答，按 `objc dump` 印出的名字也查得到；ObjC 索引仍要传 `suppliedClasses`，否则剥掉本地符号的镜像里，指向这些类的 class stub 的分类认不出目标，会被当成没读出来。
- **镜像有哪种语言的元数据才建哪种索引**：`hasSwiftRelationshipMetadata` 与 `hasObjCRelationshipMetadata` 各看几个节。内核镜像必须这样处理：它没有 ObjC 元数据，而 `ObjCInterfaceIndexer` 会把内核的高位段地址当有符号数读，进程直接停掉（`objc dump` 对内核文件仍是这样）。
- **ObjC 一侧读漏了什么由 `ObjCIndexingFailureDetector` 对数对出来**：`ObjCInterfaceIndexer` 把读不出的列表当空的、跳过读不出的声明，不抛错也不发事件。所以比两次数：各列表节放得下多少条、库读出多少条；列出多少个类、协议、分类，进度事件报了读出多少个（名字为空的不算：协议名读不出时库照样收下它，名字留空）。目标类为空的分类不算漏：那是弱链接的类在这个系统里没有，运行时也忽略它，例如 macOS 27.2 的 AudioDSPGraph 给 `RPBHost` 加的分类。少了就给一条 `could not be read in full` 警告，点名的镜像与补进来的依赖也给。
- **Swift 的第二份类型列表单独查**：`~Copyable` 的类型登记在 `__swift5_types2`，`contextDescriptors` 读不出它时当空的，索引器也不发事件，所以由 `RelationshipGraphLoader` 用 `hasUnreadableSecondTypeList` 问一次。
- **遵守记录的类型没有名字，不算漏**：索引器跳过它，只发 `nameExtractionWarning`。那是弱链接的类型在这个系统里没有，运行时也忽略；macOS 27.2 的 868,768 条里有 3 条，都在 CloudAttestation，另有 1 条是 `Error` 遵守自己。
- **不报的几种**，都只有损坏的镜像才有：一个 ObjC 声明读出来了，但它的父类或遵守的协议没读出来，索引里它与本来就没有的一样；一个 Swift 协议的 requirement 读不出，`SwiftRelationshipTable` 只写日志，它就没有 refine 的协议；一个 Swift 类的父类引用读不出，`ClassInheritanceTable` 记成 `.unreadable`、不发事件，有 class object 的类能从 ObjC 一侧补回来，没有的就像根类；一条遵守记录的协议名读不出，与类型没有名字一样只发 `nameExtractionWarning`，系统里一条都没有。
- **输出路径先查再索引**：`ProductDestination.checkCanBeWritten()` 在索引之前就抛出写报告时会抛的那个错误，写得进去时什么也不写。看的是目录能不能加文件：报告是先写临时文件再替换，所以目录不许加文件时，已有的可写文件和 `/dev/null` 也写不进去。
- **镜像的键**：cache 镜像用 install name，单独的文件用磁盘路径，因为文件的 install name 可能是 `@rpath/…`，可执行文件则没有。点名要搜的文件再按解开符号链接后的路径去重，同一个文件换个路径写两次只索引一次；cache 镜像不解链接，那个 cache 可能是别的系统的。
- **JSON 里的树直接是 `RelationshipNode`**，走查返回的和请求自己拼的（父类链、一层列表、协议树里的遵守者）都是它。文本两边不同，由各自的 `hierarchyText` / `relationshipsText(isRecursive:)` 写。

`TypeHierarchyRequest`：

- **依赖靠导出表找，不靠索引找**：`RelatedType.declaringImage(among:)`；依赖是 Swift 3.0–4.0 的文件时拿转写过的副本去找，因为导出表里是当时的名字，规则见 [TypeRelationships](TypeRelationships.md#哪个镜像声明了一个类型)。ObjC 协议不找，连依赖都不去定位：引用它的镜像都带拷贝。
- **名字只在给定镜像里查一次，在补依赖之前**。补完再查，依赖里的同名类型会混进来，结果就随「恰好载入了谁」变。
- **类的层级从 `superclassChain(of:)` 拼，不直接用 `ancestors(of:)`**：后者停在没有镜像声明的父类，前者还能给出它上面几层。协议部分取 `ancestors(of:)` 里的协议节点。

`TypeRelationshipsRequest`：

- **名字在全部搜过的镜像里查，索引完再查**。被查的类型只被引用、没有镜像声明时照样回答（在 AppKit 里查 `NSObject` 的子类），报告的头一行写 `not declared in the images searched`，不为它去索引依赖。
- **要搜的镜像先全部打开，再开始索引**。有一个打不开就抛 `searchImageNotReadable`，不会先白白索引完前面的，也不会少搜一个却给出看似完整的报告。
- **搜整个 cache（`.entireDyldSharedCache`）时镜像逐个打开**：`DyldSharedCacheImages` 只列路径与打开的办法，`RelationshipGraphLoader.searchImages(_:)` 处理完一个、放掉索引和 `MachOFile` 才打开下一个。点名搜的镜像要先全部打开（见上一条），几千个不能这样做。旧系统（iOS 12 及以前）的 cache 会把同一个镜像按符号链接的路径重复列出，按地址去重。
- **没有任何关系元数据的镜像不建索引**，但算搜过：`hasRelationshipMetadata` 是上面两个判断合起来，看的是 ObjC 类、协议、分类列表与 Swift 类型、协议、遵守记录这几个节。图里没有它们的表，所以搜过哪些镜像由 loader 自己记，不问图。
- **读失败不只看有没有抛错**：Swift 索引器读不出某个节时照样继续，只发一个 `extractionFailed` 事件，表里就悄悄少一块。`IndexingFailureHandler` 听着这些事件，这样的镜像保留读到的部分，计入「没读全」；ObjC 一侧的见上面的 `ObjCIndexingFailureDetector`。它只把出错的事件转给宿主，不然每个镜像十来行小结，几千个镜像就是几万行。
- **没读全的镜像不算搜过**：文本首行写 `; N more could not be read in full`，JSON 里 `searchedDyldSharedCache.incompletelyReadImagePaths` 与 `searchedImagePaths` 不重叠。和 cache 一起搜的单独文件走同一条检查（`searchFile(_:)`），没读全时首行不再写它的名字，只计数。
- **实测**：macOS 27.2 的 4,115 个镜像在 M3 Ultra 上 396 到 527 秒，随机器忙闲变化（CPU 时间 430 到 475 秒）；其中 798 个没有元数据、直接跳过，没有读不全的。一趟 396 秒的分布：建 Swift 索引 345 秒、ObjC 索引 37 秒、Swift 建表 12 秒，查询与打印 0.01 秒，`--recursive --json` 也只有 1.6 秒，所以图不需要跨镜像的合并索引。最慢的 UIKitCore（Catalyst）6 秒。
- **内存**：peak memory footprint 556 到 567 MB。关系表压小之前是 590 到 665 MB，下面的分布是那时量的：前 200 个镜像后 142 MB、1,000 个后 305 MB、2,000 个后 429 MB、4,000 个后约 560 MB，越往后越平。结尾的约 560 MB 里 300 MB 上下是图里的名字表；另外约 250 MB 是缓存：索引一个镜像时会去读它链接的镜像，为那些镜像建的符号表、demangle 结果与布局索引不属于任何 indexer，`SharedCacheRegistry` 照规矩不淘汰（1,368 个镜像有这样的条目）。声明索引本身没有留下的。每 100 个镜像调一次 `evictImagesWithoutLiveOwners()`，峰值少约 90 MB、多花约 30 秒，还会清掉宿主自己的条目，所以没有这样做。常驻内存有 6 GB 多，那是映射进来的 cache 文件，不是分配的内存。
- **请求的镜像来自 cache 时，`.file` 的路径先当 install path 在那个 cache 里找**，找不到才读文件：系统框架在磁盘上没有自己的文件。同一个 cache 文件不重复打开。
- **`isRecursive` 对协议是两种关系叠在一起**：每个协议下面先列遵守它的类型，再列细化它的协议。细化关系来自 `descendants(of:)`，遵守者每个协议各问一次 `conformers(to:)`。
- **遵守不沿细化关系向上推导**：只列记录里写着遵守这个协议的类型。编译器会替 Swift 类型把隐含的遵守也写成记录，Objective-C 的类只记自己写出的协议，所以采纳了子协议的类要在 `--recursive` 的树里那个子协议下面找。
- **没有结果也是结果**：块里写一行 `// No subclasses in the image searched` 之类，「没有」只对搜过的镜像成立。struct 与 enum 不报错，写明它们没有这两种关系：同一个名字可以既是类又是 struct，报不报错不该看有没有同名的类。

## 关键契约

- **库只报告，不退出**：退出码由包装层决定（[`DumpRequest`](SwiftSectionKit/DumpRequest.md#请求的共同约定)）。
- **请求是 `Equatable` 的值，依赖是 `run` 的参数**，非法组合用 enum 写不出来（[同上](SwiftSectionKit/DumpRequest.md#请求的共同约定)）。
- **请求不碰进程流**：库模块里出现 `print` / `fputs` / `FileHandle.standard*` 会让源码扫描变红（[`SwiftSectionOutput`](SwiftSectionKit/SwiftSectionOutput.md#写流统一走-fwrite)）。
- **诊断原文逐字节保持，写哪个流只由包装层定**（[同上](SwiftSectionKit/SwiftSectionOutput.md#诊断--级别--原文)）。
- **输出端必须线程安全**：`diff` / `evolution` 从多个任务同时调用它。
- **读 Swift 元数据的请求经 `loadForSwift`，不直接用 `load()`**：Swift 5.0 之前的布局要先转写，不转写读出来是 0 个类型且不报错（[`MachOSource`](SwiftSectionKit/MachOSource.md#swift-50-之前的布局)）。
- **读单个镜像一律经 `MachOSource`**，胖二进制永远要求显式架构（[`MachOSource`](SwiftSectionKit/MachOSource.md)）。
- **stdout、stderr、退出码、`--help` 与拆分前逐字节一致**，只有两类有意的例外（[`DumpRequest`](SwiftSectionKit/DumpRequest.md#与拆分前的行为差异)）。

## 加一个 flag / 子命令

1. 在请求类型上加字段（带默认值，保持源码兼容），在 `run` 里实现。互斥的就并进已有的 enum。
2. 在命令里加 `@Option` / `@Flag`，在 `makeRequest()` 里映射；需要拒绝的组合写进 `validate()`。
3. 库的新错误用中性措辞；命令行要另一种说法或要 `ValidationError` 的退出码 64，就在 `CommandLineErrorTranslation` 里加一条。
4. 测试两头各一条：库侧对 fixture 断言行为，包装层断言 flag 到字段的映射。
5. 同批改插件 skill（`AgentPlugins/swift-section/skills/swift-section-cli/`）与 README 的 CLI 章节。

## 测试锚点

- `Tests/SwiftSectionKitTests/`：每个请求对 SwiftFixture 或现编 fixture 端到端跑，加纯逻辑（`MachOSourceTests`、`InterfaceAnnotationStyleTests`、从 CLI 搬来的 `ObjCDumpDiagnosticsTests`）。测试用的输出端 `RecordingOutput` / `DeclarationRecordingOutput` 在 `Support/`。`RelationshipRequestTests`（`hierarchy`）与 `TypeRelationshipsRequestTests`（`relationships`）共用现编的三个镜像（`TypeHierarchyFixture`），断言报告全文与索引了哪几个镜像。`EntireDyldSharedCacheSearchTests` 把现编的镜像当作 cache 里的来搜，本机 cache 只搜头几个镜像。各套件钉住什么列在类型文档里：请求的见 [`DumpRequest`](SwiftSectionKit/DumpRequest.md#测试)。
- 旧布局：`LegacySwiftMetadataRequestTests`（每个 Swift 请求都读得了、诊断、错误、头部的 UUID、`members` 等降级到 ObjC 一侧）、`LegacyClassMemberRequestTests`（`final` 与 `override`）、`LegacyFieldRequestTests`。
- `Tests/SwiftSectionCommandTests/`：包装层。`CommandRequestMappingTests`（flag → 请求）、`CommandLineErrorTranslationTests`（库错误 → 历史文案与退出码）、`StandardStreamOutputTests` 与同文件的 `CommandLineStreamWriteScanTests`（见 [`SwiftSectionOutput`](SwiftSectionKit/SwiftSectionOutput.md#测试)），以及各 `…FlagTests` / `…ValidationTests` 与原有的解析测试。
- `PrintFailureEventTests.libraryModulesWriteToNoProcessStream`（SwiftInterfaceTests）：豁免名单只有 `swift-section` 和 `SwiftSectionTestingSupport`，`SwiftSectionKit` 自动被扫描。

## 相关文档

- [调用方指南 SwiftSectionKit.md](../../SwiftSectionKit.md)：宿主怎么用这些请求。
- [SwiftInterface.md](SwiftInterface.md)、[SwiftDump.md](SwiftDump.md)、[SwiftDiffing.md](SwiftDiffing.md)：请求下面的模块。
- [EventBasedDegradationReporting.md](../EventBasedDegradationReporting.md)：索引事件那一路怎么落地。
- 插件 skill `AgentPlugins/swift-section/skills/swift-section-cli/SKILL.md`：给用户 agent 的 CLI 说明，CLI 改动同批更新。
