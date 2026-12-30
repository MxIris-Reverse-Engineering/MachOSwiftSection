# 测试支持模块（TestSupport）

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`TestSupport/`](TestSupport/) 目录下。

## 模块定位

`Sources/TestSupport/` 是只给测试 target 用的三个 target，不进任何对外 product：

- **SwiftSectionFixtureSupport**：不依赖 `Testing`，非测试代码也能 import。放 SwiftFixture 的现编器与名字、ABI 记录遍历和覆盖扫描器、dump / interface 快照用的取文本函数、进程内 metadata 指针，再导出 MachOKitExtensions 的 `MachOFixtureSupport`。
- **SwiftSectionTestingSupport**：依赖 `Testing`。放夹具基类 `MachOSwiftSectionFixtureTests`、`ExclusiveImageAccess` 的 fixture 名字版、按名字找定义的 `declaredNameForTesting`、二十来个现场编译的小 fixture、各种替身与契约检查，再导出 `MachOTestingSupport` 和 `MachOFixtureSupport`。拆成两个 target 是为了让不需要 `Testing` 的代码不把它带进链接。
- **SwiftSectionTestingSupportC**：一个 C++ 文件，`dlopen` 工具链的 `libswiftDemangle.dylib` 取出节点树文本（相当于 `swift demangle --expand`），Swift 一侧是 `SwiftSectionFixtureSupport` 的 `stdlib_demangleNodeTree(_:)`。目前没有测试调用它。

与 Swift 无关的那一半（夹具基类 `MachOFixtureTests`、`MachOFileTests` 等、`FixtureCompiler`、`CompiledFixtureCopies`、`HostSlice`、`ExclusiveImageAccess` 本身、`.print()`）在 MachOKitExtensions，本包经再导出拿到，改它要先在那边发版（提案 [0104](../../Evolutions/0104-shared-macho-testing-support.md)）。测试体系的设计来历、CI 与踩坑史在 [FixtureTestingAndContinuousIntegration.md](../FixtureTestingAndContinuousIntegration.md)，本文只做导读。

## 从哪读起

1. **读 SwiftFixture 的文件和镜像**：继承 `MachOSwiftSectionFixtureTests`，直接用 `machOFile`、`machOImage`、`fileContext`、`imageContext`、`inProcessContext`，样板是 `ReadingContextRelocationTests`（MachOSwiftSectionTests）。只读文件就继承 `MachOFileTests` 并覆写 `fileName` 为 `.SwiftFixture`，样板是 `SwiftFixtureIndexingTests`（SwiftIndexingTests）。fixture 怎么编出来见 [`SwiftFixtureBuild`](TestSupport/SwiftFixtureBuild.md)。
2. **要一个 SwiftFixture 没有的形态**：别往 SwiftFixture 里加（会动一大片快照），照本模块的 `…Fixture` 枚举现场编一个，样板是 [`GenericSpecializationFixture`](TestSupport/GenericSpecializationFixture.md)。
3. **给 `Sources/ABI/MachOSwiftSection/Models/` 加公开成员**：读 [`ABIRecordWalker`](TestSupport/ABIRecordWalker.md) 的「加一个公开成员」。
4. **在声明模型里找定义**：按全名 `name` 或 `declaredNameForTesting` 比，见下文「关键契约」。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| SwiftFixture 的现编与名字 | `SwiftFixtureBuild.swift`、`MachOFileName+SwiftFixture.swift`、`MachOImageName+SwiftFixture.swift`、`FixtureLoadError.swift` | 测试时用 `xcrun swiftc` 编出 fixture 并按内容缓存；`MachOFileName.SwiftFixture` / `.SwiftFixtureDependency` 指向产物 |
| 夹具基类与互斥 | `MachOSwiftSectionFixtureTests.swift`、`ExclusiveImageAccess+FixtureNames.swift` | 指明夹具是 SwiftFixture、把读不到夹具翻译成带编译输出的 `FixtureLoadError`；`ExclusiveImageAccess` 接受 fixture 名字 |
| ABI 记录遍历 | `ABIRecordWalk/`（`Describers/`、`Families/`） | 把 fixture 里 ABI 层读得到的全部记录读成文本快照，文件与镜像两种读法互相比对 |
| 覆盖扫描 | `Coverage/` | 读源码判断 `Models/` 的每个公开成员有没有被 describer 读到、被手写套件声明，或在白名单里写明原因 |
| dump / interface 快照 | `SnapshotDumpableTests.swift`、`SnapshotInterfaceTests.swift`、`DumpableTests.swift`、`DemangleOptions.swift` | 按 fixture 的分类命名空间取 dump 文本、整个镜像的 interface 文本；`DemangleOptions.test` 是快照录制用的打印选项 |
| 运行时 metadata 指针 | `InProcess/InProcessMetadataPicker.swift` | tuple、函数、metatype 等只在运行时才有的 metadata，经 `unsafeBitCast(T.self, …)` 取指针给手写套件 |
| 现场编译的小 fixture | `SwiftSectionTestingSupport/*Fixture.swift`、`GenericSpecializationFixtureIndexers.swift`、`GenericSpecializationTestingEnvironment.swift` | 每个枚举一份源码，编成 dylib 给一组测试读；特化的两个测试环境 |
| 读取器包装与替身 | `ForwardingMachOReader.swift`、`+MachOReaderWrapper.swift`、`WitnessImplementationProviderDouble.swift`、`SwiftIndexEventCollector.swift` | 模仿宿主包装类型的读取器、witness 实现查询的替身、收集索引事件 |
| 契约检查 | `CommentStructureContract.swift`、`DefinitionName+DeclaredNameForTesting.swift` | 标了注释结构的打印与没标的逐字相同；定义自己的短名 |
| 一个系统的镜像从哪读 | `SystemImages.swift` | 版本轴的一个版本可以来自归档 cache（`DyldSharedCachePath`），也可以来自解包出来的旧系统目录（`ExtractedSystemRoot`，macOS 11 之前框架还是磁盘上的文件）；Swift 4.2 布局的镜像交出来的是转写后的副本，Swift 3.0–4.0 的目前仍原样交出；`ImageInstallLocation` 区分系统自己的框架与 `/System/iOSSupport` 下 Mac Catalyst 的同名框架 |
| 旧布局的样本 | `LegacyMetadata/`：`LegacyMetadataFixture`、`Swift4_2Assembly`、`Swift3Assembly`（及它的几个扩展）、`Swift4_2ExampleLibraries`、`LegacySystemRoot` | 5.0 之前的编译器在现在的机器上跑不起来，记录用汇编写、由现在的 clang 编成 x86_64 的 dylib；`LegacySystemRoot` 把几个样本装成一个旧系统的目录，测依赖镜像 |
| 其他 | `DyldSharedCachePath+NamedCaches.swift`、`URL+.swift`、`SwiftStdlibDemangle.swift` | 本包测试点名的归档 cache；建目录；调运行时的 `swift_demangle` |

## 重要类型

- [`SwiftFixtureBuild`](TestSupport/SwiftFixtureBuild.md)：测试时现编 SwiftFixture，按源码、参数、编译器与 SDK 的哈希缓存，进程内锁加 `flock` 让并行进程共用一份。
- [`ABIRecordWalker`](TestSupport/ABIRecordWalker.md)：ABI 覆盖层的核心，连同 `ABIRecordBuilder`、`FixturePositionSymbolizer`、`ABIModelSnapshotStore`、覆盖扫描器、`HandWrittenCoverage` 与白名单一起写在这篇。
- [`GenericSpecializationFixture`](TestSupport/GenericSpecializationFixture.md)：泛型特化的现编 fixture 和两个测试环境，同一份二进制给离线和运行时两条路径比对。
- `MachOSwiftSectionFixtureTests`：读取器、上下文与 `acrossAllReaders` / `acrossAllContexts` / `usingInProcessOnly` 都来自 MachOKitExtensions 的 `MachOFixtureTests`；这里只覆写 `fixtureFileName` / `fixtureImageName`，并把 `MachOFixtureError` 翻译成 `FixtureLoadError`，fixture 编不过时错误描述里带编译器输出。
- `ExclusiveImageAccess.init(_:)` 的 `MachOFileName` / `MachOImageName` 版：键都是去掉扩展名的镜像名，所以按文件点名和按镜像点名的两个套件互相排斥；用名字常量而不是字符串，拼错就编译失败。
- `declaredNameForTesting`：从节点取定义自己的名字（`Outer.Inner` 答 `Inner`，函数里的局部类型答它自己的名字，private 类型不带 discriminator）；认不出的节点形状答完整的 `name`，宁可比不上也不错配。
- `ForwardingMachOReader<Base, Declaration>`：把每个读取要求原样转给 `base`，形状同 MachOKitUI 的 `MachOImageSource`；`Declaration` 取 `DeclaredWrapper` 时遵循 `MachOReaderWrapper`，取 `UndeclaredWrapper` 时模仿 `MachOReaderWrapper` 出现之前的旧包装（提案 [0075](../../Evolutions/0075-wrapped-reader-recognition.md)）。
- `SwiftIndexEventCollector`：挂成事件处理器收集 `SwiftIndexEvents.Payload`。它取代了用 `dup2` 重定向 stderr 的旧做法：`swift test` 把所有测试 target 链进一个进程，两个套件同时重定向会互相卡死。

## 关键契约

- **按全名 `name` 或 `declaredNameForTesting` 找定义，不用 `currentName`**：局部类型的 `currentName` 是外层函数签名的尾巴，曾把一个局部 `Hashable` 枚举当成第二个 `Int`（[ReviewAdjudications A52](../ReviewAdjudications.md)）。
- **断言镜像级全局状态的套件要声明 `ExclusiveImageAccess`，碰同一镜像的每个套件也都要声明**：只声明一边什么都排斥不了；`.serialized` 只管同一容器内的顺序，不顶用。
- **不要让 cooperative thread 不设超时地等一件自己也需要线程池才能完成的事**：当时的 CI runner 只有 3 核，2026-09-29 三个这样的测试卡死了整个测试进程。
- **Swift Testing 的测试体跑在 512 KB 的 cooperative thread 上**：直接驱动 demangler 或打印器深递归的测试，自己包一层 `LargeStackTaskExecution.run`。
- **`swift test` 进程从不校验 pointer authentication**，「arm64e 下套件通过」不算验证，要起真的 arm64e 子进程（`Arm64eSignedVWTPointerTests`）。
- **SwiftFixture 不开 CoroutineAccessors**：它会改写每个属性的 accessor，几乎所有快照都要变；要 `…Twc` 的套件自己编 fixture。
- **新加 fixture 源文件要配一个 dump 快照测试**：在 `SwiftFixtureDumpSnapshotTests` 里加 `<分类>Snapshot` 并登记进手写的 `registeredTestMethodNames`，`SwiftFixtureCoverageInvariantTests` 拿这张名单与 fixture 目录的文件逐一对照，多一个少一个都失败。
- **两个静默变量**：`MACHO_SWIFT_SECTION_SILENT_TEST=1` 在 `Package.swift` 里变成本包测试 target 的 `SILENT_TEST` 编译条件；`MACHO_TESTING_SILENT=1` 在运行时由 MachOKitExtensions 的 `.print()` 读。
- **快照变红先排除环境**：工具链不同、本地兄弟依赖没生效，按 `CLAUDE.md` 的「a snapshot test just went red」一节逐项查。

- **旧布局样本里，每个 section 开头自带一个标签**：按地址数符号的记录不要放在第一条，前面垫一条 `.long 0`。怎样给新的一代写样本见 [LegacySwiftMetadata](LegacySwiftMetadata.md#加一代布局)。
- **演进手检的轴**：`Evolution.ArchivedSystems` 用 `MultiVersionDyldCacheImageTests.archivedMacOSSystems`，从 10.14 起（Mac Catalyst 的第一版）。10.12 与 10.13 不在 `extractedMacOSVersions` 里，加进去之前要先让 `ExtractedSystemRoot` 也转写 3.0–4.0 的镜像，否则这两版读出来没有 Swift。

## 测试锚点

- `Tests/SwiftSectionTestingSupportTests/`：`SwiftFixtureBuildTests`（现编与缓存）、`ExclusiveImageAccessKeyTests`、`DeclaredNameForTestingTests`、`DyldSharedCachePathTests`、`SystemImagesTests`、`PublicMemberScannerTests`、`WalkerCoverageScannerTests`、`ContinuousIntegrationTestFilterTests`（CI workflow 的 `--filter` 里每个套件名都真实存在，改名后 CI 不会悄悄少跑）。
- `Tests/MachOSwiftSectionTests/ABIModelSnapshots/`：`ABIRecordWalkSupportTests`、`FixturePositionSymbolizerTests`，以及用这套设施的 `ABIModelSnapshotTests`、`ABIModelCoverageTests`。

## reader-benchmark

`Sources/Executables/reader-benchmark/` 是维护者用的计时程序，不是 product，也不属于测试支持，放在这里说明。它在普通进程里按同一份配置量一个镜像的 Swift interface：`--reader image` 经 `dlopen` 加载后用 `MachOImage` 读，`--reader file` 用 `MachOFile` 读本机 dyld shared cache 里的镜像（`--image-name`）或给定文件（`--file-path`，可加 `--architecture`、`--dependency-search-path`）。`--mode index` 只量 `SwiftDeclarationIndexer.prepare()`（RuntimeViewer 加载镜像时等的那一步），默认的 `--mode interface` 分开量 `SwiftInterfaceBuilder.prepare()` 与 `printRoot()`。每一段报告墙钟、所有线程合计的 CPU 时间和 instructions retired（`proc_pid_rusage`），最后报告峰值内存；`--json` 输出一个 JSON 对象，`--layout-comments` 打开 RuntimeViewer 默认开的那几类布局注释，`--output-path` 写出 interface 供逐字节比对。

```bash
swift run -c release reader-benchmark --reader file --image-name SwiftUI --layout-comments
swift run -c release reader-benchmark --reader image --image-name SwiftUI --layout-comments
```

不在测试进程里量，是因为测试进程里 swift-dependencies 每次读 `@Dependency` 都要 `dlsym` 一次找测试上下文，曾占渲染耗时的一半，还随加载的镜像数变化。一次运行只量一种读取器一遍：每镜像缓存活过一遍，同一进程里量第二遍量的是热缓存，要重复就重新起进程。它用 `print` 输出是有意的，标准输出就是它的产品（[ReviewAdjudications A85](../ReviewAdjudications.md)）。来历见提案 [0088](../../Evolutions/0088-machofile-performance.md)（离线读取追平进程内）。

## 相关文档

- [FixtureTestingAndContinuousIntegration.md](../FixtureTestingAndContinuousIntegration.md)：测试体系的主文档。
- [SystemFrameworkRenderingVerification.md](../SystemFrameworkRenderingVerification.md)：大重构后必做的渲染 A/B 验证。
- MachOKitExtensions 的 [TestingSupport.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/TestingSupport.md)：再导出的通用部分。
- 提案 [0117-fixture-walk-snapshots](../../Evolutions/0117-fixture-walk-snapshots.md)（遍历快照与测试时现编）、[0104-shared-macho-testing-support](../../Evolutions/0104-shared-macho-testing-support.md)。
