# Fixture 测试体系与 CI 的设计来历

> 本文整合自 2026-03 → 2026-05 的四份设计 spec 与 CI 落地记录（原存于已删除的
> `docs/superpowers/` 目录，完整原文见 git 历史）。**现行操作规程以
> [AGENTS.md](../../AGENTS.md) 的「Fixture-Based Test Coverage (MachOSwiftSection)」与
> 「Build and Test Commands」章节为准**；本文记录的是设计动机、机制原理与踩坑史——
> 代码和规程里看不出来的那部分。

整个体系分三层，按落地时间排列：

1. **快照层**（2026-03）：`SwiftDumpTests` / `SwiftInterfaceTests` 对 fixture 输出做逐字节快照；
2. **集成/E2E 层**（2026-04）：对解析出的 `TypeDefinition` 模型与 `SwiftInterfaceBuilder` 输出做结构化断言；
3. **ABI 覆盖层**（2026-05 起是每个类型一个基线套件，2026-12 改为遍历快照）：`ABIModelSnapshotTests` 把 fixture 里 ABI 层读得到的每条记录写成文本快照，两种读取方式互相比对；`ABIModelCoverageTests` 保证 `Models/` 的每个公开成员都被遍历器读到、被手写套件声明，或在白名单里写明原因。

三层共用同一个 fixture：`Tests/Projects/SwiftFixture` 下的源码编出的 `SwiftFixture.framework`（嵌着 `SwiftFixtureDependency.framework`），2026-12 起由测试在运行时现编。2026-12-06 之前它叫 SymbolTests（模块 `SymbolTestsCore` / `SymbolTestsHelper`）。这个名字是项目早期取的，已说明不了它如今的用途（ABI 记录、dump、interface、索引都读它），所以改名；旧文档、任务报告与已落地的提案里仍是旧名。

## 为什么 fixture 只用 SwiftFixture

CI 上可复现性是唯一判据：

| 来源 | CI 可复现？ | 漂移维度 |
|---|---|---|
| 系统 dyld cache | 否——随每个 macOS 补丁变 | macOS 版本、cache 布局、框架更新 |
| Xcode 自带框架 | 否——随每个 Xcode 发布变 | Xcode / swiftlang 版本 |
| `SwiftFixture`（检入源码编译） | **是**——检入的源码 + 跑测试的那个工具链 | 仅工具链版本（差异按记录记进工具链覆盖文件） |

坍缩到单一确定性来源后：快照直接进 git、无外部 fixtures 包、无自动重录 workflow，快照 diff 就是「本库对某 Swift 构造发出的元数据变了」的直接信号。系统 cache / Xcode 框架的旧快照套件在快照层落地时删除，那些二进制仅供本地手动探查。

## fixture 怎么编、怎么找（2026-12 起测试时现编）

`SwiftFixtureBuild`（`Sources/TestSupport/SwiftSectionFixtureSupport/SwiftFixtureBuild.swift`）在第一个读 fixture 的测试里用 `xcrun swiftc` 先编 `SwiftFixtureDependency`、再编链接它的 `SwiftFixture`，拼成与原来 Xcode 产物相同的 framework 布局：`SwiftFixture` 的 `Versions/A/Frameworks/` 里嵌着 `SwiftFixtureDependency`，install name 都是 `@rpath/<P>.framework/Versions/A/<P>`，`SwiftFixture` 带 `@loader_path/Frameworks` 的 rpath，所以 dlopen 它时 dyld 找到的是嵌入的那份依赖；另在旁边放一份顶层的 `SwiftFixtureDependency`，供直接读依赖文件的测试用。编译参数照搬原 Xcode 工程的构建日志：`-O`、整模块、library evolution、Swift 5 模式加 `SWIFT_APPROACHABLE_CONCURRENCY` 展开的六个 upcoming feature、macOS 26、`-g`。`-g` 不能去：它带来的 STABS 条目决定 dump 快照里成员的顺序。

产物按「两个源码目录的全部文件内容 + 编译参数 + `xcrun swiftc --version` + SDK 版本」的 SHA-256 缓存，默认在 `Tests/Projects/SwiftFixture/.build/<key>/`（不进 git），环境变量 `SWIFT_FIXTURE_CACHE` 可以改到别处，agent 用它把产物放进自己的构建目录。源码一改、换一个工具链，键就变，下次读 fixture 时自动重编；所以过去「fixture 过期」「新 worktree 里没有 fixture」「编译设置和生成基线时不同」三种漂移都不再存在。一次构建先拿进程内锁，再对 `<key>.lock` 取 `flock`，编到 `<key>.partial-<pid>-<uuid>` 后整目录改名；拿到锁后先看别的进程是否已经编好，所以并行的测试进程与 exit test 的子进程都复用同一份。编不过时编译器输出写进 `<key>.failure.log`，`FixtureLoadError` 把它带出来。在 Ultra 上用 Swift 6.4 编一次约 6 秒。

**编出来要和 Xcode 逐符号相同**，dump 快照才不变：同一地址上挂着多个符号（相同代码折叠）时，dump 写哪一个取决于符号顺序。两处必须照 Xcode 的做法：`-num-threads`（Xcode 传的是核数）让整模块优化按源文件拆成多个目标文件，函数合并（`…Tm`）与符号顺序都跟着这个拆分走，数值只决定并行度、不影响产物；源文件按**不区分大小写**的顺序传入（`Generics.swift` 在 `GenericValueParameters.swift` 之前），目标文件按这个顺序链接。2026-12-05 用 Xcode 27.2 编同一份源码对照：两处都对齐以后，符号表与 `nm -n` 的顺序完全一致，只差 Xcode 自动生成的 `_SwiftFixtureVersionNumber` / `_SwiftFixtureVersionString` 两个 C 符号。

`MachOFileName.SwiftFixture` / `.SwiftFixtureDependency` 都指向现编产物，任何测试都不该自己拼 fixture 的路径；手动跑 `swift-section` 时用 `Tests/Projects/SwiftFixture/.build/latest/`，它链到最近一次用到的构建。

**基准工具链是 Xcode 27.2（Swift 6.4）**，CI 与两台开发机都用它（2026-12-06 起；之前是 CI 的 Xcode 26.6，而两台 Mac 那时已只剩 27.2，基准只能借 CI 的产物或一份旧 fixture 重录）。在别的工具链上录快照，只会把与基准不同的记录写进那个工具链的覆盖文件，基准不动。所以一个不分工具链的变化——往 fixture 里加类型、改描述函数——要在基准工具链上录。手边没有基准工具链时有两个办法：一是用 CI 的产物——快照对不上时，测试把读到的文本留在快照旁边的 `<族>.swift-<版本>.actual.txt`（不进 git），CI 失败时作为 `abi-model-snapshot-actual-*` 产物上传，拿它替换基准，再在本机录一遍，覆盖文件就缩回只剩工具链特有的记录；二是手里有一份基准工具链编的 fixture 时，另建一个只为这次录制用的缓存目录，把它放在当前键名的子目录里、`compiler-version.txt` 写基准版本，用 `SWIFT_FIXTURE_CACHE` 指过去录制：现编器以这个文件为准报告编译器版本，录制就写进基准。录完删掉这个目录——放在平时用的缓存里，之后所有读 fixture 的测试都会悄悄读这份旧二进制。

在此之前（2026-03 至 2026-12）fixture 由 `Tests/Projects/SymbolTests/SymbolTests.xcodeproj` 编进不进 git 的 `DerivedData`，路径相对 `#filePath` 锚定、和 `xcodebuild` 的 CWD 对齐才找得到，CI 另有补符号链接的步骤；那套机制随 Xcode 工程一起删除，经过见提案 [0117-fixture-walk-snapshots](../Evolutions/0117-fixture-walk-snapshots.md)。

## Fixture 源码约定

- 每个 `.swift` 文件 = 一个语言/ABI 特性类目，以 `public enum <文件名> { … }` 做命名空间，
  内部全 `public`（保证 descriptor 落进二进制）。快照测试按「根命名空间 == 文件名」过滤归属。
- 现编器编目录里的全部 `.swift` 文件——新文件放进目录即入编译。
- 偏差与边界（约定的例外要么改写成约定、要么在此登记）：
  - `AsyncSequence.swift` / `Codable.swift` / `StringInterpolation.swift` 的 enum 名与文件名不同
    （`AsyncSequenceTests` / `CodableTests` / `StringInterpolations`），为避开 stdlib 同名类型；
  - `GlobalDeclarations.swift` 只有全局声明、不发 TypeContextDescriptor，per-category dump 有意为空，
    覆盖靠全模块 interface 快照；
  - `NeverExtensions.swift` 全是 `extension Never`，descriptor 归属 `Swift.Never`，
    用显式 Never 谓词而非命名空间归属——唯一的非命名空间归属规则。
- ProtocolConformance 按**遵循方类型**的根命名空间归属（与浏览 dump 输出的习惯一致）。
- 2026-04-13 的扩展批把 fixture 从 18 个文件扩到 54+，分三类：通用语言特性（KeyPaths、
  Codable 合成、property observers …）、扩展特性（protocol composition、class-bound generics、
  marker protocols …）、以及**专为二进制元数据形态设计**的一批——后者与目标 section 的对应关系
  是选 fixture 样本时的检索表：

| 文件 | 目标 section / descriptor |
|---|---|
| `FieldDescriptorVariants.swift` | `__swift5_fieldmd` 字段形态全集 |
| `GenericRequirementVariants.swift` | `TargetGenericRequirementDescriptor` 全 requirement kind（含 `~Copyable`/`~Escapable`） |
| `VTableEntryVariants.swift` | class `VTableDescriptorHeader` 各 entry flag |
| `ConditionalConformanceVariants.swift` | `__swift5_proto` 条件 requirement 表 |
| `DefaultImplementationVariants.swift` | `__swift5_protos` 默认实现扩展（含 `where Self:` 约束） |
| `FrozenResilienceContrast.swift` | 同布局 `@frozen` vs resilient 的 descriptor 形态对照 |
| `AssociatedTypeWitnessPatterns.swift` | `__swift5_assocty` 五种 witness 模式 |
| `BuiltinTypeFields.swift` | builtin 类型字段 |

后续 2026-05-05 批又为 sentinel 消化加了 default-override table、resilient class、
ObjC class wrapper、canonical specialized metadata、foreign types、value generics 等形态
（见下文 ABI 覆盖层）。

### 测试支持的通用部分在 MachOKitExtensions（2026-11-21）

与 Swift 无关的测试支持搬到了 MachOKitExtensions 3.2.0 的两个 product，本包的 `SwiftSectionFixtureSupport` / `SwiftSectionTestingSupport` re-export 它们（提案 [0104-shared-macho-testing-support](../Evolutions/0104-shared-macho-testing-support.md)，契约见 MachOKitExtensions 的 `Documentations/Internal/TestingSupport.md`）：

- **夹具基类**：`MachOSwiftSectionFixtureTests` 是 MachOKitExtensions `MachOFixtureTests` 的子类，只说明夹具是 SwiftFixture（`fixtureFileName` / `fixtureImageName`），读取器、上下文和跨读取器写法都来自基类；编不出夹具时，`FixtureLoadError` 带出编译器的输出。
- **跨读取器写法**：两边只差被测对象时用成对传入、单个闭包的重载（`acrossAllReaders(file, image) { … }`、`acrossAllContexts(file, image) { subject, context in … }`）；带 `inProcess:` 或两边确有不同时才写三个闭包。
- **现场编译**：用 `FixtureCompiler`（同一份请求每个进程只编一次，产物放在进程退出时删掉的临时目录，install name 是 `@rpath/lib<名字>.dylib`），保留原来的源文件名——private 判别符由文件名哈希得出。产物是共享缓存，要改写（`CompiledFixture.load` 的 `rewrite`）就先复制一份。还有约 25 处要的能力它没有（模块名与产物名不同、`-emit-module` 等额外输出、编完再 strip），仍手写，列在提案的后续项里。
- **选 slice**：`HostSlice` 按本进程的 CPU 挑，故意读别的架构的测试照旧手写。
- **本机 cache**：只读的测试经 `FullDyldCache.cachedHost` 共用一份打开，要新实例的写明原因。
- **静默输出**：`.print()` 改由运行时环境变量 `MACHO_TESTING_SILENT=1` 控制；CI 与 Tuist 的测试 scheme 都设了它，`SILENT_TEST` 编译条件仍留给本包自己的 target。

### 现场编译的 fixture 为什么都带一个 class（2026-08-26 至 2026-09-26）

测试里现场编译的 dylib 几乎都带一个用不上的 class（`FixtureAnchor`、`Anchor` 之类），这是在绕 MachOKit 0.52.103 之前的一个越界读。`dyld_chained_starts_in_image` 里没有 fixup 的段，`seg_info_offset` 是 0，dyld 会跳过它；MachOKit 却照样在偏移 0 处读 `dyld_chained_starts_in_segment`，把镜像级的头部当成这一段的 starts。只含 struct 的模块编出来没有 `__DATA` 段，只有三个段，误读出来的 `page_count` 正好落在真实段的 `page_size`（0x4000）上，于是往后多读 32 KB，越过文件映射的末尾就是 SIGSEGV / SIGBUS，而且时有时无。

2026-08-26 第一次碰到时，只在测试侧加了 class 来绕开，AGENTS.md 也写成了一条规则。直到 0.20.0 发版验证时发现 Homebrew 配方自带的测试（`dump` 一个只有 struct 的 dylib）大约每五次崩一次，0.19.0 的正式版同样如此，才在 MachOKit fork 里修掉（`0ef5c24`，发布为 0.52.103，本库的下限随之抬高）。现有 fixture 里的 class 保留不删：已经不需要了，但删掉它们会改动已经钉住的快照与布局。

### 现场编译 fixture 时要显式指定语言模式（2026-09-27）

`swiftc` 输出 module interface（`-emit-module-interface-path`）时必须显式指定语言模式：Swift 6.3（Xcode 26.6）对缺省只给一条 warning，Swift 6.4（Xcode 27）改成了 error，fixture 编不出来，测试在读二进制之前就失败。`ProjectedOpaqueMemberWitnessTests` 因此在 Xcode 27 下 4 条全红，补上 `-swift-version 5`（与不指定时的默认模式相同）后能编了。CI 还在 Xcode 26.6 上，而且不跑这个套件，所以没有暴露。新写现场编译 fixture 的测试，一律带上语言模式。

### 编完再 strip 的副本要有自己的镜像身份（2026-12-09）

每镜像缓存（符号索引、ObjC 层次等）按 `MachOFile.identifier` 分键，文件的键是 install name（`LC_ID_DYLIB`，不是文件路径）加 `LC_UUID`。`cp` 出来再 `strip -x` 的副本两样都和原件相同，读副本时会拿到原件留下的符号索引：`DescriptorOnlyVTableMemberTests.unnamedSlotIsSkipped` 剥过符号的那份照样印出了 `func hidden()`。它只在单独跑这个套件时红：`SharedCacheRegistry` 只认领 indexer 登记那一刻已注册过的缓存组，一个还没建过任何每镜像缓存的进程里，第一个 indexer 什么都认领不到，释放时也就什么都不清；全量跑时别的套件早已把各组注册好，原件的缓存随 indexer 清掉，副本读不到它。认领规则的这个缺口在 MachOKitExtensions，没有在这里修。

所以副本一律给它自己的身份：只当文件读的用 `CompiledFixtureCopies.strippedCopy(of:)`，它换一个新的 `LC_UUID`（`MergedAccessorFixtureTests`）；还要 dlopen 的，换 UUID 会让签名失效，改用 `install_name_tool -id <副本路径>` 换 install name，编译时加 `-Xlinker -headerpad_max_install_names` 给更长的名字留出空间，之后的 `strip -x` 会重新签名（`DescriptorOnlyMemberFixture`）。两处都有一条测试断言两份文件的 `identifier` 不同。各变体分别编译、输出路径不同的 fixture（`LocalTypeFixture`、`ExtensionContextExportFixture`）install name 本来就不同，不受影响。

编过之后还有第二处差异：Swift 6.4 生成的 interface 用 module selector 写带模块名的类型（`ProbeProjectionClient::Client`，SE-0491），6.3 写的是点号，本库的 interface 打印器写的也是点号。拿编译器生成的 interface 当标准答案的断言，比较之前要把 `::` 归一成 `.`，`ProjectedOpaqueMemberWitnessTests` 读编译器写法的地方就是这样做的。

## 集成/E2E 层（2026-04-10）

两层分工：`SwiftFixtureIndexingTests` 加载二进制后在 **`TypeDefinition` 模型层**断言
（类型/字段/conformance/override/嵌套/关联类型/属性推断/vtable 与 PWT 排序）；
`SwiftFixtureEndToEndTests` 走 `SwiftInterfaceBuilder` 在**输出字符串层**断言
（`@propertyWrapper` 等 attribute 出现、vtable offset 注释升序、`@retroactive` / `override` 关键字在场）。
同批为 attribute 推断加了专用 fixture 类型（`PropertyWrapperStruct` / `ResultBuilderStruct` /
`DynamicMemberLookupStruct` / `DynamicCallableStruct` / `ObjCAttributeClass`）。

## ABI 覆盖层：遍历快照（2026-12 起）

`ABIRecordWalker`（`Sources/TestSupport/SwiftSectionFixtureSupport/ABIRecordWalk/`）按记录族把 fixture 里 ABI 层读得到的**全部**记录读成 `ABIRecord`：每个记录族从 `machO.swift` 的一个全镜像列表出发（上下文描述符、协议、遵循、关联类型、builtin 类型、字段描述符、捕获描述符、多 payload 枚举、可访问函数），只能经符号找到的记录（`…MV` 属性描述符、`…Tu` async 函数指针）单列一族，运行时 metadata 一族经 fixture 类型的 metadata accessor 读镜像。每个 ABI 模型类型一个 `describe…(_:)`，把这个类型的每个公开成员读成一个字段；抛错的成员记成 `<error: …>`，遍历照常往下走，所以「某种读法开始抛错」表现为快照差异，而不是整族中断。

`ABIModelSnapshotTests` 对每个记录族：文件与镜像两种读取器各遍历一次，渲染后要求逐字相同，再与 `Tests/MachOSwiftSectionTests/ABIModelSnapshots/__Snapshots__/ABIModelSnapshotTests/<族>.txt` 比对。运行时 metadata 只能由镜像读取，测试里遍历两次、要求两次相同，挡住会变的值；它读的是宿主进程里的 Swift 运行时，所以只在快照旁 `runtimeMetadata.host-macos.txt` 记下的 macOS 大版本与小版本（如 `27.2`）上与快照比对，在别的版本上只做稳定、无失败读取、标题唯一这几项检查，而且只在基准工具链上录制时才改写这个版本号。2026-12-06 前只比大版本；基准换成 Xcode 27.2 以后 CI 也跑 macOS 27，但它的镜像是 27.0，而 Swift 运行时随系统小版本更新，所以改为连小版本一起比。

**位置写成符号**：快照里不出现裸的十六进制位置。`FixturePositionSymbolizer` 把一个位置写成包含它的那条记录的符号加偏移（`_$s12SwiftFixture7StructsO10StructTestVMn + 0x1c`）；所在段的记录没有自己的符号（`__swift5_capture`、`__swift5_acfuncs`、`__swift5_types` 等）时写成「段名[第几条] + 偏移」，记录起点由遍历器边读边记。旧基线的 195 处红全是位置，改写法以后换编译器、往 fixture 里加类型，都只影响真正变了的记录。值的种类也按旧约定分开：计数、大小用十进制（`.signed` / `.unsigned`），flag 字与原始值用十六进制（`.bits`）；`layout` 经 `Mirror` 读出全部标量字段，相对指针与绝对指针字段跳过——它们指向哪里，由描述函数调模型的解析成员去读。

**工具链覆盖**：基准快照在基准工具链（2026-12-06 起 Xcode 27.2，Swift 6.4；之前是 Xcode 26.6，Swift 6.3）上录。另一个工具链确实编出了不同的元数据时，只为那几条记录写一份 `<族>.swift-<主>.<次>.txt`：比对前按记录标题用它替换基准里的同名记录，正文只有 `  <absent>` 的表示这个工具链上没有这条记录。在非基准工具链上设 `SNAPSHOT_TESTING_RECORD=all`，只会写出与基准不同的记录。2026-12-05 用 Xcode 27.2（Swift 6.4）现编的 fixture，3 个记录族共 35 条记录与基准不同（`nonisolated(nonsending)` 函数类型的新写法、相同代码折叠后同址符号的选择），曾记在 `.swift-6.4.txt` 里；基准换成 6.4 后这三份覆盖并进基准、删除，目前没有覆盖文件。dump 与 interface 快照在 6.3 与 6.4 之间除改名外逐字相同。

**录制**：快照比对是自己实现的（工具链覆盖要按记录替换，swift-snapshot-testing 只能整文件比），但沿用它的变量：`SNAPSHOT_TESTING_RECORD=all` 全部重录，否则只补录缺失的。录完必须人工 review diff，再不带变量跑一遍。

**覆盖检查**（`ABIModelCoverageTests`）：期望集合仍由 `PublicMemberScanner` 扫 `Models/` 得出（重载按 `MethodKey` 合并）；「已覆盖」是两个来源的并集——`WalkerCoverageScanner` 读遍历器源码，收集每个 `describe…(_ value: T)` 函数体里在参数上读到的成员（`value.member`、`T.staticMember`、`T(label:)`、`value[…]`），以及手写套件经 `HandWrittenCoverage` 用字面量声明的成员（扫描器核对每个声明的成员确实在那个文件里被读到）。期望减去白名单、减去已覆盖，必须为空。遍历器读一个已不存在的成员时编译就失败，所以只对手写声明再查一遍「名字是否仍存在」。白名单 `CoverageAllowlistEntries` 的条目现在只表示「没有任何测试能覆盖它」，仍带 `SentinelReason`。

**留下来的手写测试**：运行时才有、fixture 产生不了的 metadata（tuple、function、existential、metatype 等 16 个类型）仍是手写套件，遵循 `HandWrittenCoverage`；`CoroFunctionPointerTests` 自己编夹具，同样手写。快照表达不了的关系——记录的大小、实现地址等于实现偏移、从合成 raw value 解码 flag、名字与 kind 的谓词——按主题放在 `Tests/MachOSwiftSectionTests/Semantics/`；进程内（指针形式的 `InProcessContext`）读取与文件读取一致的几处检查也在那里，遍历器只比文件与镜像两种读法。

### 来历：2026-05 的四支柱与它为什么被换掉

2026-05-03 落地的 ABI 覆盖层是「四支柱」：每个模型类型一个手写的 SwiftSyntax 生成器（`baseline-generator` 可执行 target，`regen-baselines` 插件驱动）只走 MachOFile 读 fixture，把值写成 `__Baseline__/<Type>Baseline.swift` 字面量；每个类型一个 `@FixtureSuite` 套件跨读取器比对、再与字面量比；`BaselineFixturePicker` 给两边挑同一批样本；`MachOSwiftSectionCoverageInvariantTests` 拿生成器里手写的注册名单对照公开成员，`SuiteBehaviorScanner` 按测试函数体里的调用痕迹判定行为。2026-05-05 review 发现 157 个套件里 88 个从不跨读取器读、687 个「已覆盖」方法里 277 个只是挂在名单里的 sentinel，于是把 sentinel 类型化（`SentinelReason`）、加了 liarSentinel / unmarkedSentinel 两道检查、扩 fixture、把运行时 metadata 改为进程内真测；2026-11-20 又用 `@FixtureSuite` 宏生成套件头（提案 [0100](../Evolutions/0100-fixture-suite-macro.md)）。

到 2026-12 它暴露出三个结构性问题：基线里的位置是固定数字，换编译器就整片变红（Xcode 27.2 编的 fixture 上 195 处，全是位置，约 1,000 个非位置值一个没错），本机全量从此带着已知红；基线由库自己读出、只能发现「变了」；生成器、基线、套件三件套约 3.2 万行，加一个公开方法要走六步，170 个套件里还有 42 个只为满足覆盖检查而存在。动 fixture 又要重生成全部基线，新测试于是纷纷改用现编的小 fixture。遍历快照把这三处一起解决，经过与取舍见提案 [0117-fixture-walk-snapshots](../Evolutions/0117-fixture-walk-snapshots.md)。

## CI（2026-04-18 设计 + 落地反馈）

- **白名单而非黑名单**：CI 只跑不依赖开发机环境（Xcode 框架、模拟器 runtime、系统 dyld cache、
  运行时加载镜像）的 fixture 套件。白名单正面表达意图（「CI 只跑可复现的 fixture 测试」），
  黑名单会让新测试被默默包含。代价是新增可上 CI 的套件要记得进名单。
- **过滤器是一条锚定 regex**：`\.(SuiteA|SuiteB|…)(/|$)`——前导 `\.` 锚住模块前缀，尾部 `(/|$)`
  是词边界，防一个套件名作为子串匹配进另一个（当年的 `STCoreTests` 与 `STCoreE2ETests` 就是这样）（多个 `--filter` 分开传没有
  这层保护）。当前名单与 runner/Xcode 版本以 [`.github/workflows/macOS.yml`](../../.github/workflows/macOS.yml)
  为活权威（名单在过滤层落地后已多次扩充）。
- **首轮 CI 踩过的五个坑**（都已修进 workflow，重配 CI 时先对照这张表）：

| 坑 | 修法 |
|---|---|
| `xcodebuild` 因缺开发者证书失败 | `CODE_SIGNING_ALLOWED=NO` |
| `generic/platform=macOS` 产 universal slice，x86_64 `.swiftinterface` 验证失败（项目 ARM-only） | `ARCHS=arm64` |
| Xcode 26.2（Swift 6.2.3）发出的 `.swiftinterface` 含 `nonisolated(nonsending)` 后自己拒绝验证（编译器 bug） | 跳到 Xcode 26.4（Swift 6.3 修复）——这就是当年 pin 26.4 而非需求档案里 26.2 的原因 |
| 远端依赖 pin 版本缺新 API | 升 `Package.swift` pin |
| runner 上 fixture 产物路径与本地布局不同 | "Normalize SymbolTestsCore fixture path" 符号链接步骤 |

- **2026-12 起 CI 不再单独编 fixture**：测试自己用 runner 上的工具链现编（3 核 runner 上多花十几秒），构建、缓存、补符号链接与失败时上传 xcodebuild 日志的四个步骤一起删除；上表的证书、`ARCHS` 与产物路径三行随之成为历史。快照测试 `ABIModelSnapshotTests` 与覆盖检查 `ABIModelCoverageTests` 进入 CI 名单，成为合并闸门——它们不再随编译器版本漂移。

- **无自动重录 workflow**：快照漂移永远由开发者本地重录、人工 review 后与触发变更同 PR 提交。
  重录要删掉旧的快照文件再跑，让 `record: .missing` 补写：两个快照套件都带 suite trait
  `.snapshots(record: .missing)`，它盖过 `SNAPSHOT_TESTING_RECORD=all` 环境变量，设了也不重录
  （[TaskReports/2026-08-22](TaskReports/2026-08-22-final-keyword-and-lazy-accessor-recovery.md) 的勘误）。CI 的 `xcode-version` 永远显式 pin，不用 `latest-stable`——
  任何 bump 都应是有意的、可 review 的变更（工具链升级可能合法地改变发出的元数据与 section 顺序，
  后者由 linker 决定，同工具链内稳定）。

### CI 跑在维护者的 Mac 上（2026-12-27）

GitHub 的 macOS 机器不够用时，job 一直分不到机器，约 15 分钟后被记成失败；2026-12-27 从下午起连续多次都是这样，发版只能干等。`macOS.yml` 与 `release.yml` 因此改跑维护者 Mac Studio Ultra 上的 self-hosted runner，标签 `machoswiftsection-ci`，只登记在本仓库。

- **一次一个 job**：debug 与 release 先后跑，不再并行。
- **必需检查的名字没变**：`main` 的规则按名字认检查，名字取自 matrix 的 `os`、`xcode-version`、`configuration`，所以 `os: [xcode-27]` 仍留着，改它要连 ruleset 一起改。
- **fork 来的 PR 仍去 GitHub 的机器，但这只是分流，不是防护**：PR 带着自己的一份 workflow，想要哪台都能写。真正拦住它的是仓库设置「所有外部贡献者的运行都要批准」。批准之前先看它改了什么，尤其是 `.github`。
- **限时写在排队后面**：那台机器的构建要排队，等待也算进 job 的 `timeout-minutes`，所以 job 放宽到 12 小时，45 分钟的限时由 `gtimeout` 从构建真正开始时算起。急着发版时把仓库变量 `QUEUED_BUILD_ALLOW_LOCAL` 设成 1，构建就不排队，发完删掉。
- **不动那台机器自己的设置**：Xcode 用 `DEVELOPER_DIR` 只给这个 job 选，不跑 `setup-xcode`（它会 `sudo xcode-select`）；`gh` 用 job 自己的配置目录；`actions/cache` 只在 GitHub 的机器上用。

那台机器关着时 job 会一直排队。要退回 GitHub 的机器，把两处 `runs-on` 改回 `xcode-27`，并让 `release.yml` 重新用 `setup-xcode`、去掉 `queued-build`。

### GitHub 的 runner 只有 3 核：测试不能拿不设超时的等待占住 cooperative thread（2026-09-29）

GitHub 的 `macos-26` runner 是 3 核、7 GB 内存。Swift Concurrency 的 cooperative pool 按核心数开线程，所以那时 CI 上同一时刻只有 3 个 cooperative thread；本机 10 核就有 10 个，现在跑 CI 的 Ultra 有 28 个，这类问题只剩下面的单线程步骤能发现。Swift Testing 把所有测试（同步测试也一样）都放在这个 pool 上跑。

0.21.0 的发版 PR 上，debug 和 release 两个 job 都在测试开始几秒后整体停住，一直挂到手动取消（约 70 分钟）。诊断 run 用看门狗抓到的现场：所有测试同时开始、一个都没结束，进程 CPU 0%，没有 swap；3 个 cooperative thread 全部停在 `semaphore_wait_trap`，分别来自 `SharedCacheTests.swift` 里的三个测试：

| 测试 | 在等什么 |
|---|---|
| `reentrancyFromTask` | build 闭包里起的 `Task` 跑完——而这个 `Task` 要从同一个 pool 里分一个线程 |
| `concurrentCallsForSameKeyShareOneBuild` | 丢给 `DispatchQueue.global()` 的 block 跑起来 |
| `registeringOverAnInFlightBuildWinsAndTheBuilderStillAnswersItsWaiters` | 同上 |

那两个 GCD block 从头到尾没有被调度：进程里有一个空闲的 workqueue 线程，却没有任何线程在执行它们。三个等待都不设超时，于是三个线程永远等下去，其余所有测试也再分不到线程。main 上只有前两个测试，总还剩一个线程能推进；第三个是 0053（`SharedCache` 组合化）那批新加的，正好凑满 3 个。本机 10 个线程永远占不满，所以本地复现不出来。

**规则**：测试不能让 cooperative thread 去等一件自己也需要线程才能完成的事，除非这个等待设了超时。需要一个一直在跑的对手方时，用 `Thread { … }.start()`——线程一启动就存在，不依赖任何线程池有没有空位（`30bf459b` 已经这样改过 `concurrentCallsForDifferentKeysRunInParallel`）；需要从同步 build 闭包里等一个 `Task` 时，让这个 build 跑在自己的 `Thread` 上，再用 continuation 把结果交回异步测试。

**CI 上的两道防线**：

- **单线程 pool 跑一遍 SharedCache 套件**：workflow 在主测试之后用 `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`（libdispatch 把 cooperative pool 压到 1 个线程）复用已编译产物再跑 `SharedCacheResolveTests` 和 `SharedCacheResolveSwiftConcurrencyTests`，几秒钟。违反上面规则的测试在 1 个线程下每次都会卡住，而不是等三个凑巧撞在一起才卡；这一步自己带 5 分钟超时，把卡住变成失败。修复前的 `reentrancyFromTask` 在这个模式下单跑就会卡住，这就是它的复现。两个 `differentKeysParallelVia…` 测试被跳过：它们要证明两个 build 同时在跑，天生需要两个线程，而且等待都设了 30 秒超时。
- **45 分钟的限时**：健康的 job 是 8–26 分钟。以前没有设，卡住的 run 要挂满 GitHub 默认的 360 分钟。

**排查这类卡住的办法**：`swift test` 的控制台输出是分块缓冲后才进日志的，只看日志分不清是哪个测试卡住。当时用的诊断 workflow 在 PR #128 的提交 `e473b89d` 里，可以照搬：测试放后台跑并打开 `--event-stream-output-path`（每个事件单独写一行），超过 12 分钟就列出「已开始但没结束」的测试、内存状态，并对 `swiftpm-testing-helper` 做 `sample`（它带 `get-task-allow`，不需要 sudo）。

## 整份 cache 扫描共用一份并发名额（2026-11-21，已移出本仓库）

这条规则管的是 `CrossReferenceAnalysisTests`：它的几处测试要把整份 dyld shared cache 的上千个镜像各扫一遍，原先各自按镜像数开满并发，2026-11-21 在 28 核的 Ultra 上让 xctest 持续占 2300% 以上的 CPU，于是改成并行扫描一律走全进程共用的名额 `ImageScanConcurrency`（`max(2, 核心数 / 2)`）。这个测试目标 0.29.0 起随反汇编与代码交叉引用移出本仓库，规则跟着它走了，本库剩下的测试不并行扫整份 cache。设计来历与测量数据见提案 [0103-cross-reference-test-scan-load](../Evolutions/0103-cross-reference-test-scan-load.md)。

## 相关文档

- [AGENTS.md](../../AGENTS.md) —— 覆盖体系的现行操作规程（给 `Models/` 加公开成员的流程、快照录制、快照变红时的排查）
- [Reviews/2026-05-06-generic-specializer-bug-review.md](Reviews/2026-05-06-generic-specializer-bug-review.md) —— 同期 GenericSpecializer 审查（复现测试纪律的样板）
- [ProjectEvolutionLog.md](ProjectEvolutionLog.md) §6–§7 —— 这两个工作弧在演进账本里的条目
- 原始四份 spec 与逐步执行 plan 的完整原文：git 历史中的 `docs/superpowers/`（2026-09-01 移除）
