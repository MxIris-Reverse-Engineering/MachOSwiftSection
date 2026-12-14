# CrossReferenceAnalysis 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`CrossReferenceAnalysis/`](CrossReferenceAnalysis/) 目录下。

## 模块定位

CrossReferenceAnalysis 从 arm64 机器码里读出一个镜像的函数表，以及每个函数引用了什么：直接调用与尾调用、ObjC 消息发送、`super` 发送、经桩的跨库调用、间接调用、ObjC 类引用、Swift 类型引用、ivar、字符串、selector 与取函数地址。它读进程里加载的 `MachOImage`，也读磁盘上的 dyld shared cache 文件与独立 Mach-O 文件（文件模式），只支持 arm64 / arm64e。它还回答一个地址是什么（符号化），列出一个镜像的函数，以及无名函数的调用者与取地址者；一个函数带名字的反汇编在单独的 [AnnotatedDisassembly](AnnotatedDisassembly.md)。扫描用手写解码器，比 Capstone 快 25–50 倍，整个 macOS shared cache 两三秒扫完；本模块不链接 Capstone，只有 AnnotatedDisassembly 经它解码。

使用方：RuntimeViewer 的交叉引用功能（调用者、被调、类型引用、反汇编）；`swift-section` 的 `refs`、`symbolicate`、`functions` 与 `dump --emit-witness-implementations`（都经 [SwiftSectionKit](SwiftSectionKit.md)）；`disassemble` 经 AnnotatedDisassembly 用到本模块。

提案：[0072-cross-reference-analysis](../../Evolutions/0072-cross-reference-analysis.md)（本库这一层）、[0076-objc-runtime-send-entry-points](../../Evolutions/0076-objc-runtime-send-entry-points.md)（libobjc 的发送入口）、[0097-offline-cross-references-and-symbolication](../../Evolutions/0097-offline-cross-references-and-symbolication.md)（文件模式、拆层、引用种类与路线、符号化）、[0098-move-cross-reference-layers](../../Evolutions/0098-move-cross-reference-layers.md)（下两层搬出本库）、[0113-cross-reference-recall-gaps](../../Evolutions/0113-cross-reference-recall-gaps.md)（召回补漏）、[0118-function-catalog-and-annotated-disassembly](../../Evolutions/0118-function-catalog-and-annotated-disassembly.md)（函数清单与注解反汇编）、[0122-split-cross-reference-analysis](../../Evolutions/0122-split-cross-reference-analysis.md)（Swift 识别层与注解反汇编拆成单独的模块）；整体设计与实测数据在 RuntimeViewer 的 [0056-cross-references](https://github.com/MxIris-Reverse-Engineering/RuntimeViewer/blob/next/Documentations/Evolutions/0056-cross-references.md)。

依赖：MachOKit；MachOKitExtensions 的 `MachOCodeReferences`（核心层）；MachOObjCSection 的 `ObjCCodeReferences`（ObjC 层）与 `MachOObjCSection`（方法表、类的只读数据）；本库的 [`SwiftCodeReferences`](SwiftCodeReferences.md)（Swift 层）；`MachOSwiftSection`、`SwiftInspection`（Swift 元数据与 `SymbolicDemangler`）与 `Demangling`——给符号表没有名字的函数起名，以及认出扫描碰到的类与类型。

### 各层与识别器

交叉引用分成核心、ObjC、Swift 三个识别层与门面，门面之上还有注解反汇编（0097 第 2 步在本库里拆开，0098 把核心与 ObjC 层搬去各自的落脚处，0122 再把 Swift 层与反汇编拆出门面）。各层的代码一起演进，本文与 [`CrossReferenceAnalysis/`](CrossReferenceAnalysis/) 下的类型文档是它们的总说明；其余各层的文档只讲各自的边界与测试。

- **`MachOCodeReferences`**（核心层，在 MachOKitExtensions，原名 `CrossReferenceCore`，[实现说明](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/MachOCodeReferences.md)）：读取层、镜像集 `CodeImageSet`（镜像、路径、内存区间、按镜像缓存的函数表、链接关系与改名再导出）、函数表、指令扫描与寄存器跟踪、按导入名与链接关系预筛、导出表起名，以及识别器扩展点。不认识任何一种语言：源码里不许出现 `objc_` / `swift_` 开头的字面量（MachOKitExtensions 的 `SourceScanTests`）。离线的地址空间、桩链与槽解析在同包的 `MachOAddressResolution`（原 `CodeAddressResolution`，[实现说明](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/MachOAddressResolution.md)），手写的 A64 解码在 `ARM64InstructionDecoding`（[实现说明](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/ARM64InstructionDecoding.md)），反汇编在 `MachODisassembly`（[实现说明](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/MachODisassembly.md)），一个函数的 unwind 表与 LSDA 在 `MachOUnwindTables`（[实现说明](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/MachOUnwindTables.md)）。
- **`ObjCCodeReferences`**（ObjC 层，在 MachOObjCSection，原名 `CrossReferenceObjC`，[实现说明](https://github.com/MxIris-Reverse-Engineering/MachOObjCSection/blob/next/Documentations/Internal/ObjCCodeReferences.md)）：`objc_msgSend` 系列与 libobjc 专用入口、`__objc_stubs` 与 cache 共用 selector 桩的含义、selector 与接收者、classref / superref / 类对象、ObjC 方法列表起名、按 selector 与类预筛、libobjc 的运行时辅助函数名单。
- **`SwiftCodeReferences`**（Swift 层，本库的包内 target，[模块文档](SwiftCodeReferences.md)）：Swift 元数据访问器、值类型元数据、mangled name、Swift 元数据起名与类型索引、Swift 运行时的辅助函数名单。与 ObjC 层平级，不 import 它。
- **`CrossReferenceAnalysis`**（门面，本模块）：`CrossReferenceAnalyzer` 把三层拼起来，持有全部公开模型、Swift 类型查询与符号化，`@_exported import` 三个识别层模块，所以 `import CrossReferenceAnalysis` 照旧看得到 `CodeLocation`、`CodeReferenceKind`、`CodeReferenceRoute`、`IndirectCallEvidence`、`ReceiverClassHint`、`SwiftTypeName` 这些放在下层的类型。下层的其余接口——两个外部包的 `@_spi(Internals) public`、`SwiftCodeReferences` 的 `package`——不经 `@_exported` 漏出去，门面与测试按文件 `@_spi(Internals) import`。改扫描本身是改 MachOKitExtensions，要先在那边发版，本库才用得上。
- **`AnnotatedDisassembly`**（门面之上，[模块文档](AnnotatedDisassembly.md)）：一个函数的 Capstone 反汇编与注解文本，用到的门面成员是 `package`。单独成模块，只查引用的使用方就不链接 Capstone。

**识别器怎么接进扫描。** 核心层定义 `CodeReferenceRecognitionSession` 与 `CodeReferenceRecording` 两个 SPI 协议（`MachOCodeReferences` 的 `Recognition/CodeReferenceRecognition.swift`）。门面每次扫描为 ObjC 层、Swift 层各建一个会话，排成一列交给核心的 `ReferenceScanner`，核心只在五个时机问它们：进入函数（ObjC 会话在 `x0` 打「方法接收者」标记，`RegisterFile` 的标记位是通用的）、解析只有会话认得的调用目标（`__objc_stubs`）、调用点、算出地址、读槽。为了不拖慢扫描：每个不同的调用目标只问一次各会话的角色（`role(of:)`，结果记在扫描器的调用计划里），没有角色的调用——绝大多数——不经过任何会话；地址与槽按地址记住是哪个会话认领的，没人认领的下次直接跳过。会话产出的引用不经核心转手，记到各层的记录协议上，门面里的 `ReferenceCollector` 实现全部三个，造出公开的 `CodeReference` 并按查询的键过滤。**一种语言的识别写进那门语言的会话，不写进核心的扫描。**

**按镜像的缓存挂在函数表上。** 各层按镜像读的东西作为函数表的「附件」（`ImageFunctionTable.attachment(_:makingIt:)`）：核心层的导出表名字 `ExportedFunctionNames`、ObjC 层的节范围 `ObjCImageSections`、方法名 `ObjCMethodNames` 与 ivar 名 `ObjCInstanceVariableNames`、Swift 层的元数据名字 `SwiftMetadataNames`，随表一起留下或释放，`approximateByteCount` 把它们算进表里。附件只能 `unowned` 地持有表（[原因](CrossReferenceAnalysis/CrossReferenceAnalyzer.md#缓存内存与生命周期)）。类索引与 Swift 类型索引仍由各层的识别器按镜像记住。

## 从哪读起

1. 读 [`CrossReferenceAnalyzer`](CrossReferenceAnalysis/CrossReferenceAnalyzer.md) 开头的例子：预筛 `imageIndices(referencingSelector:among:)` → 过滤扫描 `references(to:inImageAt:)` → 起名 `functions(containing:)`，这就是一次跨镜像查询的全程。
2. 往下读一层：`references(to:inImageAt:)` 进 `CrossReferenceAnalyzer.scan(_:keeping:matching:followsBranches:_:)`，那里建两个会话交给核心的 `ReferenceScanner`；每种引用怎么认出来见 [`CodeReference`](CrossReferenceAnalysis/CodeReference.md)。
3. 改 Swift 一侧的识别去 `Sources/Analysis/SwiftCodeReferences/SwiftCodeReferenceRecognizer.swift`；改指令解码、寄存器跟踪或桩去 MachOKitExtensions，改发送与类引用去 MachOObjCSection。写测试照 `Tests/CrossReferenceAnalysisTests/` 里现编 fixture 的套件（`CompiledFixture`），扫多个镜像走 `ImageScanConcurrency`。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 门面与查询 | `CrossReferenceAnalyzer.swift`、`FileAnalysisError.swift`、`Exports.swift` | 三种构造、镜像与函数、整表与过滤扫描、常驻索引、预读与释放；`ReferenceCollector` 造出 `CodeReference` |
| 读取与地址空间 | 核心 `Memory/`、`Images/CodeImageSet`、`Images/CodeImage`（含 `ImageLinkEdit`） | 读镜像内存的唯一入口；进程内（整个 shared cache 加缓存外已加载的镜像）、一个 cache 文件或一组独立文件的镜像，各自的路径与安装名、`__TEXT` 区间、cache 的可执行与可读映射、运行时库里辅助函数的位置 |
| 函数表与起名 | 核心 `Scanning/ImageFunctionTable`、`ExportedFunctionNames`；ObjC `ObjCMethodNames`；Swift 层 `SwiftMetadataNames.swift` | 函数起点（`LC_FUNCTION_STARTS` 与 `__text` 里的符号取并集）、主名与代码合并留下的别名、辅助函数、镜像自带的 `__stubs` / `__auth_stubs`、GOT、各段的区间；符号表没有名字时依次从导出表、ObjC 方法表、Swift 元数据起名，起名时按需读，扫描不读 |
| 扫描 | 核心 `Scanning/ReferenceScanner`、`RegisterFile`、`Recognition/`；ObjC `ObjCCodeReferenceRecognizer`；Swift 层 `SwiftCodeReferenceRecognizer.swift`、`SwiftRuntimeHelperNames.swift` | 逐条解码、跟踪寄存器、解析调用目标；发送与类引用；Swift 类型引用；运行时辅助调用的名单 |
| 类与类型索引 | ObjC `ObjectiveCClassIndex`、`ObjCImageSections`；Swift 层 `SwiftTypeIndex.swift` | 镜像定义的类与元类、`__swift5_types` 的描述符与访问器，按需建、按镜像记住 |
| 结果模型 | `Models/`（`CodeLocation`、`CodeReferenceKind`、`CodeReferenceRoute`、`IndirectCallEvidence` 在核心层，`ReceiverClassHint` 在 ObjC 层，`SwiftTypeName` 在 Swift 层） | `CodeFunction`、`CodeReference`、`CodeReferenceTarget`、按目标分组的 `CodeReferenceTable`、紧凑的 `CodeReferenceIndex` |
| 预筛 | 核心 `Images/CodeImageSet+Linkage`、`Scanning/RenamedReexportIndex`；ObjC `+Prefiltering`；`CrossReferenceAnalyzer+Prefiltering.swift`、`+Linkage.swift` | 按导入名、链接关系、selector、类对象上的符号筛出可能引用主体的镜像 |
| Swift 类型查询 | `CrossReferenceAnalyzer+SwiftTypes.swift` | 类型的身份、按 key 找类型、类型预筛与按类型的扫描（`SwiftTypeQuery`） |
| 符号化 | `CrossReferenceAnalyzer+Symbolication.swift`、`Symbolication/AddressSymbolication.swift`；核心 `Symbolication/`（`AddressPlace`） | 一个未滑动地址在哪、是什么 |
| 无名函数上下文与显示名 | `CrossReferenceAnalyzer+FunctionContexts.swift`、`Naming/`（`DisplayNameSpeller`、`SwiftSymbolSpelling`） | 无名函数的调用者与取地址者；函数清单、上下文摘要与注解文本共用的名字拼法。反汇编本身在 [AnnotatedDisassembly](AnnotatedDisassembly.md) |

## 重要类型

- [`CrossReferenceAnalyzer`](CrossReferenceAnalysis/CrossReferenceAnalyzer.md)：唯一入口。三种构造与文件模式、查询一览、名字从哪来、预筛、Swift 类型查询、整表与常驻索引、内存与生命周期，以及全部吞吐实测。
- [`CodeReference`](CrossReferenceAnalysis/CodeReference.md)：扫描的产物。种类、目标、路线，以及每种引用扫描怎么认：两种桩布局、libobjc 的发送入口、链接器改写、寄存器跟踪、类引用、Swift 类型引用。
- [`AddressSymbolication`](CrossReferenceAnalysis/AddressSymbolication.md)：「这个地址是什么」的答案，核心层判断结构、门面补语言层的事实。
- [`FunctionDisassembly`](AnnotatedDisassembly/FunctionDisassembly.md)（AnnotatedDisassembly 模块）：注解反汇编与无名函数上下文，注释式文本与显示名的唯一规则。
- `CodeReferenceTable` / `CodeReferenceIndex`：一个镜像的全部引用，前者是整表、后者是给宿主常驻的紧凑版，两者回答相同。写在 [`CrossReferenceAnalyzer`](CrossReferenceAnalysis/CrossReferenceAnalyzer.md#结果怎么留整表与常驻索引)。

## 关键契约

- **位置必须带镜像**：`CodeLocation` 是（镜像位置，未滑动地址），镜像路径是 dyld 加载它的路径而不是安装名。见 [地址与镜像路径](CrossReferenceAnalysis/CrossReferenceAnalyzer.md#地址与镜像路径)。
- **分析器是快照**：之后才加载的镜像要新的分析器；它只留起过名的镜像的函数表，整镜像扫描用完即丢。见 [缓存、内存与生命周期](CrossReferenceAnalysis/CrossReferenceAnalyzer.md#缓存内存与生命周期)。
- **查调用者用过滤扫描，常驻用索引**：全缓存整表峰值约 1.5 GB，过滤扫描约 170 MB。见 [结果怎么留](CrossReferenceAnalysis/CrossReferenceAnalyzer.md#结果怎么留整表与常驻索引)。
- **预筛只许多留、不许漏**：Swift 符号按链接关系筛，C 与 ObjC 按导入并比对改名再导出的别名。见 [预筛](CrossReferenceAnalysis/CrossReferenceAnalyzer.md#预筛)。
- **按平台的掩码去掉指针签名**，不写常量（`AddressMaskScanTests`）。见 [两种桩布局](CrossReferenceAnalysis/CodeReference.md#两种桩布局)。
- **读任何目标之前先确认它已映射**：`__text` 里的数据会解成指向任意地址的跳转。见 [`CodeReference`](CrossReferenceAnalysis/CodeReference.md#读任何目标之前先确认它可读)。
- **寄存器跟踪只记确定的事**：不建模的指令一律作废它写的寄存器。见 [寄存器跟踪](CrossReferenceAnalysis/CodeReference.md#寄存器跟踪只记确定的事)。
- **Swift 类型按描述符位置归档**，不按 key；名字只从类型描述符读。见 [Swift 类型引用](CrossReferenceAnalysis/CodeReference.md#swift-类型引用)。
- **名字的解开是瞬时的**，不进全局 `NodeCache`（`TypeNameRetentionTests`）。
- **只有 `InProcessCrossReferenceMemory` 把地址变成指针**，所有读内存都经 `CrossReferenceMemory`（本库的 `MemoryAccessScanTests`）。
- **显示名只由本模块的 `DisplayNameSpeller` 拼，注解文本只在 AnnotatedDisassembly 渲染**，`swift-section` 与 RuntimeViewer 印同一种文本。见 [`FunctionDisassembly`](AnnotatedDisassembly/FunctionDisassembly.md#注解文本)。

## 测试锚点

`Tests/CrossReferenceAnalysisTests/`，大多只在 arm64 进程里跑、读本机的 shared cache，现编 fixture 的辅助代码在 `CompiledFixture`；反汇编的测试在 `Tests/AnnotatedDisassemblyTests/`。两个目标共用 `CrossReferenceTestingSupport` 的 `SharedAnalyzer`（进程里映射的 cache）与 `RunningCacheFileAnalyzer`（本机 cache 文件），一个进程只建一份。逐个套件的断言列在各类型文档的「测试」一节：查询、起名、预筛、索引、文件模式见 [`CrossReferenceAnalyzer`](CrossReferenceAnalysis/CrossReferenceAnalyzer.md#测试)，扫描见 [`CodeReference`](CrossReferenceAnalysis/CodeReference.md#测试)，符号化与反汇编见各自的类型文档。跨三层的几条：

- **层的边界**：下层搬走之后 SwiftPM 本身就不让它们 import 本库的模块，原来的 import 白名单测试删了。核心层源码里没有 `objc_` / `swift_` 开头的字面量、只有 `InProcessCrossReferenceMemory` 把地址变成指针、不写地址掩码常量，由 MachOKitExtensions 的 `SourceScanTests` 守着；ObjC 层只经 `CrossReferenceMemory` 读内存、不写 `swift_` 字面量，由 MachOObjCSection 的 `SourceScanTests` 守着；本库的 `MemoryAccessScanTests` 扫 `SwiftCodeReferences`、`CrossReferenceAnalysis` 与 `AnnotatedDisassembly`，每个模块各有文件数下限，搬走的模块不会被当成空目录放过。核心层不装任何语言层也能扫，见 MachOKitExtensions 的 `CoreOnlyScanTests`。
- `RecognizerExtensionPointTests`：测试里定义的会话（代替一切调用 libobjc 的调用）接进核心的扫描，核心不改就生效；只查 selector 时 Swift 会话不建任何镜像的类型索引。`PublicNameTests`：只 `import CrossReferenceAnalysis`、不用任何 SPI 也看得到放在下层的 `CodeLocation`、`CodeReference.Kind`、`ReceiverClassHint`、`IndirectCallEvidence`、`SwiftTypeName`。
- `AbbreviatedIdentifierScanTests`：`Sources` 与 `Tests` 里不许再用 `pc`、`lhs`、`rhs` 当名字（`Tests/Projects` 的 fixture 源码除外）。
- **并行扫描的预算**：扫多个镜像的测试一律经 `ImageScanConcurrency.concurrentPerform(iterations:execute:)`，整个测试进程共用一份「一半核数、至少两个」的预算，body 里不许再调它（提案 [0103-cross-reference-test-scan-load](../../Evolutions/0103-cross-reference-test-scan-load.md)）。`ImageScanConcurrencyTests` 钉住预算，`ParallelScanSourceTests` 扫源码不许裸用 `DispatchQueue.concurrentPerform`，只有按需运行的 `ScanThroughputBenchmarkTests` 例外；`AnnotatedDisassemblyTests` 没有预算，那里一律不许并行扫。

## 相关文档

- [SwiftSectionKit.md](SwiftSectionKit.md)：`refs`、`symbolicate`、`functions`、`disassemble` 的请求与 witness 实现 provider。
- [SwiftThunkAnalysis.md](SwiftThunkAnalysis.md)：同样读机器码，共用 `ARM64InstructionDecoding` 与 `MachOAddressResolution`。
- 术语表 [Glossary.md](../../Glossary.md) 的「cache-shared stub」「stub island」「识别器」「引用路线」「地址符号化」「selector 引用」「注解反汇编」「无名函数上下文」。
- 两次审查记录：[2026-10-17](../../../Roadmaps/2026-10-17-cross-reference-analysis-review-findings.md)、[2026-10-27](../../../Roadmaps/2026-10-27-cross-reference-analysis-second-review-findings.md)；已裁决清单 [ReviewAdjudications.md](../ReviewAdjudications.md) 的 A62、A63、A68、A78、A80。
- 愿景《[不依赖 IDA 的逆向](../../Visions/ReverseEngineeringWithoutIDA.md)》：召回的测量与后续阶段。
- agent 插件 skill 的 `references/cross-references.md` 与 `references/disassembly.md`：CLI 的用法。
