# MachOSwiftSection 项目地图

- **核对基准**: `124a0222`（`next`，提交于 2026-12-08）——下面每个说法都对照过这个 commit，之后的改动从这里讲起。标「未核对」的是这次没能对着代码确认的
- **怎么用**: 这一页只讲项目现在长什么样、东西在哪。细节顺着链接去 [模块参考](Modules/README.md)、[术语表](../Glossary.md)、[提案](../Evolutions/README.md)；给 agent 的约定与陷阱在仓库根的 [`AGENTS.md`](../../AGENTS.md)。

## 这是什么

一个 Swift 库加一个命令行工具 `swift-section`：不把二进制加载进进程，直接从 Mach-O 文件或 dyld shared cache 里读出 Swift 和 Objective-C 的类型、协议、遵循、字段布局，再还原成 dump、`.swiftinterface`，或者在两个、多个版本之间做 ABI diff 与 evolution；另外能读 arm64 机器码，回答「谁引用了它」、列出函数、反汇编。它自带 demangler（包括 symbolic reference），读取逻辑照着 Swift runtime 自己的实现移植。规模：`Sources/` 827 个 Swift 文件、约 10.6 万行；`Tests/` 约 7.5 万行。

## 产物与进程

| 产物 | 入口 | 是什么 |
|---|---|---|
| 20 个库 product | `Package.swift:1525` | 每层一个，下游按需挑；`SwiftSectionKit` 是「CLI 能做的全部事情」那一个 |
| `swift-section` | `Sources/Executables/swift-section/SwiftSectionCommand.swift:4` | CLI 包装层，11 个子命令（`dump`、`interface`、`diff`、`snapshot`、`evolution`、`transformer`、`objc`、`refs`、`symbolicate`、`functions`、`disassemble`）；只做 flag 映射、错误措辞、输出流路由和退出码，逻辑都在 `SwiftSectionKit` 的 request 里 |
| `reader-benchmark` | `Package.swift:1037` | 维护者用的计时工具，不是 product：分别经 `MachOImage` 与 `MachOFile` 给一个 image 建索引、打印 interface |
| `SwiftFixtureBuild`、`ABIRecordWalker` | `Sources/TestSupport/SwiftSectionFixtureSupport/SwiftFixtureBuild.swift:19`、`Sources/TestSupport/SwiftSectionFixtureSupport/ABIRecordWalk/ABIRecordWalker.swift:17` | 测试时现编 SwiftFixture fixture；把 fixture 的全部 ABI 记录写成快照（`SNAPSHOT_TESTING_RECORD=all` 重录） |
| SwiftFixture fixture | `Tests/Projects/SwiftFixture/{SwiftFixtureDependency,SwiftFixture}/` | 测试时用 `swiftc` 现编，按源码、参数、编译器与 SDK 缓存在 `Tests/Projects/SwiftFixture/.build/`（`SWIFT_FIXTURE_CACHE` 可改）；最近一次产物链接在 `.build/latest/`（`SwiftFixtureBuild.swift:282`） |
| agent 插件 | `AgentPlugins/swift-section/` | 装进 Claude Code（`.claude-plugin/`）和 Codex（`.codex-plugin/`），教 agent 用这个 CLI |
| `swift-section-mcp` | `MCP/Sources/swift-section-mcp/` | 独立子包；2026-06-10 之后没动过，现在还能不能编过未核对 |

谁调谁：

```text
swift-section CLI ──► SwiftSectionKit requests ──┐
                                                 ├──► library ──► MachOFile  ──► Mach-O file / dyld shared cache file on disk
RuntimeViewer · MachOKitUI · swift-decompiler ───┘           └──► MachOImage ──► image already loaded in the host process
```

- 两种 reader 共用一套模型：`Sources/ABI/MachOSwiftSection/MachOFile+Swift.swift:14` 和 `Sources/ABI/MachOSwiftSection/MachOImage+Swift.swift:14` 给出同一个 `machO.swift` 入口。
- 只有 `MachOImage` 能调运行时，所以有些事实分两条路得到：字段布局注释在进程内读 live metadata，离线由 SwiftLayout 算（`Sources/Output/SwiftDeclarationRendering/FieldLayoutRenderer.swift:117`）。
- 上游是同组织的兄弟仓库：MachOKit（fork）、MachOKitExtensions、MachOObjCSection、swift-demangling、swift-semantic-string、swift-capstone、swift-type-indexing。兄弟目录存在且设了 `USING_LOCAL_DEPENDENCIES=1` 才用本地副本，否则静默用远端版本（`Package.swift:42`）。

## 模块分层

子节点是父节点的依赖，只画本仓库的 target（`Package.swift:484` 起）：

```text
swift-section                           CLI wrapper
└─ SwiftSectionKit                      one request per subcommand
   ├─ SwiftDump                         the `dump` output path, no declaration model
   ├─ SwiftTypeNameResolution           `__C` names and moved type modules via swift-type-indexing (macOS only)
   ├─ SwiftPrivateDiscriminators        source file names behind private discriminators (uses SwiftIndexing)
   ├─ CrossReferenceAnalysis            refs / symbolicate / functions (arm64 code; Swift layer: SwiftCodeReferences)
   ├─ AnnotatedDisassembly              disassemble: Capstone + unwind tables, annotated by CrossReferenceAnalysis
   └─ SwiftInterface                    orchestrator: single version / diff / evolution
      ├─ SwiftPrinting                  declaration model → Swift source (+ SwiftAttributeInference)
      ├─ SwiftSpecialization            generic specialization (uses SwiftIndexing)
      ├─ SwiftIndexing                  image → declaration model
      └─ SwiftDiffing                   ABI comparison over the model, no Mach-O access
SwiftDeclaration                        shared declaration model: Model/ (public) + Indexing/ (build-time only)
└─ SwiftDeclarationRendering            comment engine shared by dump and interface
   ├─ SwiftLayout                       static field offsets, type and enum layouts
   └─ SwiftThunkAnalysis                kind-9 accessor thunks, ObjC member tables (Capstone)
      └─ SwiftObjCInterop               the Objective-C side of Swift types (MachOObjCSection enters here)
         └─ SwiftInspection             runtime-metadata analysis, symbol attribution
            ├─ SwiftSymbols             the Swift symbol index (SwiftSymbolIndexStore)
            ├─ SwiftOutputTransformer   Swift comment-kind token templates
            └─ MachOSwiftSection        ABI model: the `__swift5_*` sections and their descriptors
               └─ MachOBase             reading / resolving / pointers (external, MachOKitExtensions)
```

- 外部模块：`MachOBase`、`MachOFoundation`（= `MachOBase` + `MachOSymbols` + `MachODependencies`）、`MachOCaches`、`MachOReading`、`MachOResolving`、`MachOPointers`，以及交叉引用用的 `MachOCodeReferences`、`MachOAddressResolution`、`ARM64InstructionDecoding`、`MachODisassembly`，都是 MachOKitExtensions 的 product；`ObjCCodeReferences` 是 MachOObjCSection 的；`OutputTransformer`（通用的 `Transformer` 命名空间）在 swift-semantic-string，本仓库只有扩展它的 `SwiftOutputTransformer`（`Package.swift:440`、`:558`）。`SwiftSectionUtilities`（原 `Utilities`）仍在本仓库，全部是 `package`、没有模块再导出它，只给本包用。
- 交叉引用在本仓库是三个模块：`SwiftCodeReferences`（Swift 识别层）依赖 `SwiftInspection`、`MachOSwiftSection` 与 `MachOCodeReferences`、`ARM64InstructionDecoding`；门面 `CrossReferenceAnalysis` 依赖它与 `ObjCCodeReferences`、`MachOCodeReferences`；`AnnotatedDisassembly` 在门面之上，只有它依赖 `MachODisassembly`（Capstone）与读异常表的 `MachOUnwindTables`。三个都不依赖声明模型。
- 每个模块一句话的说明在 `AGENTS.md`，详细的在 [模块参考](Modules/README.md)。
- `Sources/` 按职责分 9 组目录，新 target 要在 `Package.swift` 里写 `path:`（[提案 0055](../Evolutions/0055-group-sources-by-layer.md)）。分组不等于依赖层次：`Sources/Output/SwiftDeclarationRendering` 反而被 `Sources/Declaration/SwiftDeclaration` 依赖。`SwiftDeclaration` 内部按可见性分 `Model/` 与 `Indexing/` 两半（[提案 0114](../Evolutions/0114-swift-declaration-model-indexing-layout.md)）。
- ABI 层自包含：`MachOSwiftSection` 不碰符号索引和 demangler，只依赖 `MachOKit`、`MachOBase`、`SwiftSectionUtilities`、自己的 C target 和宏（`Package.swift:534`）；符号归属在 `SwiftInspection` 里做。
- dump 和 interface 是两条独立的打印路径：dump 按 descriptor 逐个打印、不建声明模型，只有 `SwiftSectionKit` 用它；interface 先建模型再打印。两者共用 `SwiftDeclarationRendering` 的注释引擎。

## 关键流程

### `swift-section dump <binary>`

1. `DumpCommand.run()` 把 flag 映射成 `DumpRequest` — `Sources/Executables/swift-section/Commands/DumpCommand.swift:92`（映射在 `:69`）
2. `DumpRequest.run` 装上 accessor thunk 的解析器，加载二进制 — `Sources/Commands/SwiftSectionKit/Swift/DumpRequest.swift:162`
3. `MachOSource.load()` 打开文件，或从 dyld shared cache 里取出那个 image，得到 `MachOFile` — `Sources/Commands/SwiftSectionKit/Inputs/MachOSource.swift:59`
4. 不建声明模型；`--emit-private-source-files` 另建一个索引器，`--emit-witness-implementations` 另建一个 `CrossReferenceAnalyzer` 读 witness 的代码 — `Sources/Commands/SwiftSectionKit/Swift/DumpRequest.swift:212`、`:225`
5. 默认按段走：类型、协议（含 Swift 声明的 `@objc` 协议）、遵循、关联类型、`@objc @implementation` 类；`--preferred-binary-order` 改成按在二进制里的位置交错 — `Sources/Commands/SwiftSectionKit/Swift/DumpRequest.swift:265`、`:338`
6. 类型列表直接读 `__swift5_types` — `Sources/ABI/MachOSwiftSection/MachOFile+Swift.swift:18`
7. 每个类型交给对应的 dumper，比如 class 交给 `ClassDumper` — `Sources/Output/SwiftDump/Dumpable/Class+Dumpable.swift:16`、`Sources/Output/SwiftDump/Dumper/ClassDumper.swift:14`
8. 结果写进 `SwiftSectionOutput`；CLI 的实现把产品送 stdout、诊断送 stderr — `Sources/Commands/SwiftSectionKit/Swift/DumpRequest.swift:559`、`Sources/Commands/SwiftSectionKit/Output/SwiftSectionOutput.swift:14`、`Sources/Executables/swift-section/Output/StandardStreamOutput.swift:19`

### `swift-section interface <binary>`

1. `InterfaceCommand.run()` 把 flag 映射成 `InterfaceRequest` — `Sources/Executables/swift-section/Commands/InterfaceCommand.swift:124`（映射在 `:94`）
2. 建 `SwiftInterfaceBuilder` — `Sources/Commands/SwiftSectionKit/Swift/InterfaceRequest.swift:223`
3. `prepare()` 交给索引器 — `Sources/Output/SwiftInterface/SwiftInterfaceBuilder.swift:105`、`:125`
4. 索引器在 large-stack executor 上依次建类型、协议（含 `@objc` 协议）、遵循、extension、全局变量与函数的定义；类型的字段和成员这时还不填 — `Sources/Declaration/SwiftIndexing/SwiftDeclarationIndexer.swift:274`、`:439`
5. `printRoot()` 先算出导出过滤的范围，再按块打印 — `Sources/Output/SwiftInterface/SwiftInterfaceBuilder.swift:141`、`:151`
6. 打印一个类型之前才 `index(in:)`：字段、成员、要跨几种符号才推得出的事实在这一步填上，每个定义只跑一次 — `Sources/Output/SwiftPrinting/SwiftDeclarationPrinter.swift:335`、`Sources/Declaration/SwiftDeclaration/Indexing/TypeDefinition/TypeDefinition+Indexing.swift:18`
7. 打印器渲染成 `SemanticString`（带语义标注的字符串，宿主据此着色） — `Sources/Output/SwiftPrinting/SwiftDeclarationPrinter.swift:323`
8. 长类型按括号折行（`MultilineTypeFormatting`，只在输出这一步做一次），交给输出 — `Sources/Commands/SwiftSectionKit/Swift/InterfaceRequest.swift:256`、`:265`

### `swift-section evolution <v1> <v2> …`

1. `EvolutionCommand.run()` 把 flag 映射成 `ABIEvolutionRequest` — `Sources/Executables/swift-section/Commands/EvolutionCommand.swift:107`（映射在 `:59`）
2. 默认按 CPU 核数并发处理各个输入 — `Sources/Commands/SwiftSectionKit/Swift/ABIEvolutionRequest.swift:79`、`:89`
3. 输入是 JSON 快照就直接解码，格式版本对不上就报错 — `Sources/Commands/SwiftSectionKit/Swift/ABISnapshotLoading.swift:29`、`Sources/Output/SwiftDiffing/ABISnapshotDocument.swift:111`
4. 输入是二进制就走和 interface 同一个索引器，再把每个定义都 `index(in:)` 一遍、冻结成 `ABISnapshot` — `Sources/Commands/SwiftSectionKit/Swift/ABISnapshotLoading.swift:39`、`Sources/Output/SwiftInterface/SwiftDiffableInterfaceBuilder.swift:59`、`:108`
5. `ABIEvolutionBuilder` 把 N 份快照对齐，每个声明一条 lineage — `Sources/Commands/SwiftSectionKit/Swift/ABIEvolutionRequest.swift:106`、`Sources/Output/SwiftDiffing/ABIEvolutionBuilder.swift:9`
6. `ABIEvolutionReporter` 写出报告 — `Sources/Commands/SwiftSectionKit/Swift/ABIEvolutionRequest.swift:112`、`Sources/Output/SwiftDiffing/ABIEvolutionReporter.swift:30`
7. 带 `--interface` 时改走另一条：合并成一份带演进注释的 interface — `Sources/Commands/SwiftSectionKit/Swift/ABIEvolutionRequest.swift:80`、`:129`

## 地标

- `Package.swift` — 23 个库 target（另有宏与 3 个测试支持 target）的声明与依赖（`:484` 起）、product 清单（`:1525`）；近三个月 98 个提交改过它，是改得最勤的文件
- `Sources/Symbols/SwiftSymbols/SwiftSymbolIndexStore.swift:15` — Swift 符号索引：在 MachOKitExtensions 的 `SymbolSweep` 采集上 demangle、按成员种类分桶
- `Sources/ABI/MachOSwiftSection/MachOFile+Swift.swift:14` — ABI 模型的入口 `machO.swift`
- `Sources/Analysis/SwiftInspection/SymbolicDemangler.swift:31` — 带 symbolic reference 的名字怎么还原成完整的名字
- `Sources/Declaration/SwiftIndexing/SwiftDeclarationIndexer.swift:46` — 从一个 image 建出声明模型
- `Sources/Declaration/SwiftDeclaration/Model/Definitions/TypeDefinition.swift:17` — 一个类型在声明模型里的样子；填它的步骤在同模块 `Indexing/TypeDefinition/` 的 11 个文件里
- `Sources/Output/SwiftPrinting/SwiftDeclarationPrinter.swift:20` — 把声明模型打印成 Swift 源码；近三个月改动最多的源文件（31 个提交）
- `Sources/Output/SwiftInterface/SwiftInterfaceBuilder.swift:19` — interface 的编排：prepare、导出过滤、按块打印
- `Sources/Commands/SwiftSectionKit/Inputs/MachOSource.swift:15` — 所有 request 共用的唯一加载器
- `Sources/Output/SwiftDiffing/ABISnapshotDocument.swift:94` — 快照格式版本（现在是 13）；改了 key 的写法就要升，旧快照随之读不进

## 术语

完整的项目术语见 [术语表](../Glossary.md)，这里只列读代码前必须知道的十个。

- **image**：一个 Mach-O 二进制单位——一个框架、一个可执行文件，或 dyld shared cache 里的一员。
- **`MachOFile` / `MachOImage`**：两种 reader。前者离线读磁盘上的文件或 cache 文件，后者读当前进程已加载的 image，能调运行时。
- **descriptor**：`__swift5_*` 段里描述类型、协议、遵循的记录，彼此用相对指针相连；`MachOSwiftSection` 就是它们的 Swift 封装。
- **symbolic reference**：mangled name 里直接指向某个 descriptor 的相对指针；普通 demangler 解不开，由 `SymbolicDemangler` 负责。
- **`Node` / `NodeReference`**：demangle 出来的语法树；`NodeReference` 是共享存储里的节点引用，它自带的相等性按所在 store 算，跨 store 比较要用 `StructuralNodeReferenceKey`。
- **materialize**：从 descriptor 读出完整的 wrapper。一次操作最多一次，用局部变量传下去，不缓存回定义上。
- **export status**：一个声明的符号在不在导出表里，`--exported-only` 和 `// not exported` 注释都看它；四种「下不了结论」的情况（image 没有导出信息、算不出 descriptor 的符号名、声明没有自己的符号、C 导入的声明）一律不算未导出（`Sources/Declaration/SwiftDeclaration/Model/ExportStatus.swift:36`）。
- **snapshot / lineage**：snapshot 是一个版本冻结下来的 ABI，可以存成 JSON 基线；lineage 是一个声明跨 N 个版本的在场情况与事件。
- **marking mode**：全量打印一遍，把受选项控制的内容标上可见条件，由宿主按当前选项投影；RuntimeViewer 的 Find 用它建语料。
- **reference route**：一条交叉引用是怎么到达目标的——直接调用、本 image 的 stub、stub island、cache 共用的 stub、经指针槽等，与目标是什么无关；`refs` 每行的第五列就是它。

## 在做的事

- **没发版**：0.28.0（2026-12-01）之后 `next` 上有 74 个非合并提交，包括 [提案 0116](../Evolutions/0116-witness-implementation-references.md)（dump 沿 witness 找到实现、列出它引用的函数与类型）、[提案 0117](../Evolutions/0117-fixture-walk-snapshots.md)（ABI 测试改成遍历 fixture 记快照、fixture 测试时现编）、[提案 0118](../Evolutions/0118-function-catalog-and-annotated-disassembly.md)（函数清单与带注解的反汇编，即 `functions` / `disassemble` 子命令），以及 `objc evolution --interface` 把 struct ivar 的变化标到各字段上（随 MachOObjCSection 0.10.103）。
- **刚合入、没发版**：[提案 0119](../Evolutions/0119-outlined-accessor-thunks.md)（读出被 machine outliner 拆开的 accessor thunk）已合进 `next`，配套的 MachOKitExtensions 3.7.0 已发布，`next` 的下限是 `from: "3.7.0"`。
- **等批准**：[静态布局引擎读取 accessor thunk 背后的字段类型](../Evolutions/draft-static-layout-through-accessor-thunks.md)（2026-09-16 起草，没开始实现）。
- **跨仓库进行中**：嵌套坐标字段的精确访问大小，由 swift-decompiler 维护唯一的提案（链接见 [提案索引](../Evolutions/README.md)）。
- **开着的 PR**：没有。没合进 `next` 的远端分支只有上面那个功能分支，以及只多了发版合并提交的 `origin/main`。
- **开着的 issue**：#137（成员只剩 `@objc` thunk 时被丢掉；修复已随 0.25.0 发出，issue 还没关）、#139（interface 把手写的 `_x` 字段当成 property wrapper 的 backing storage）、#140（dump 给被删实现的 class 方法印出 `class func static`）、#99（vtable 里的 class 方法印成 `static`）、#83（个别框架生成 interface 失败）。
- **已知没做**：image group 演进还没接命令行（[提案 0082](../Evolutions/0082-image-group-evolution.md) 的后续项，`SwiftSectionKit` 与 CLI 里都还没有它的入口）；只带上下文 `where` 子句的方法，函数头会多印一个泛型参数表（[演进账本](ProjectEvolutionLog.md)第 118 节记录，现在是否仍如此未核对）。
- **文档缺口**：[模块参考](Modules/README.md) 正在补写，哪些模块还没有以它的索引为准。
- **审查记录**：全仓体检报告在 `Documentations/Internal/Reviews/CodebaseAudits/`（最近一次 2026-12-04），不修与误报的裁决在 [ReviewAdjudications.md](ReviewAdjudications.md)；仓库根 `Roadmaps/` 下还有更早几轮 review 的发现清单。

## 复杂度热点

- **符号索引的几套成员索引**（`Sources/Symbols/SwiftSymbols/SwiftSymbolIndexStore.swift:296`–`:302`）：实现符号、method descriptor、protocol witness、`@objc` thunk 四套成员索引并列，同一个成员可能同时出现在几套里。名字键去掉了 private discriminator，同名的私有类型共用一个桶，所以按单个类型查要用带 node 的重载（`:1284`）。难在哪一套回答哪一种问题，只能从注释和提案里拼出来。
- **`TypeDefinition` 索引的步骤顺序是承重的**（`Sources/Declaration/SwiftDeclaration/Indexing/TypeDefinition/TypeDefinition+Indexing.swift:34`）：`final` 的还原要读 `applyThunkAttributes` 和 `applyObjCMembers` 挂上的 `@objc` 证据，又必须早于 `orderedMembers` 拷贝成员值；wrapped property 的还原要等字段和成员变量都齐。各步骤分散在同目录 11 个文件里，换了顺序照样编译通过，输出却静默变错。
- **dyld shared cache 里的四种偏移口径**（MachOKitExtensions 仓库的 `Sources/Analysis/MachOAddressResolution/ImageAddressSpace.swift:43`，对照本机兄弟检出的 `main` 核对）：本库的 offset 是「未滑动的虚拟地址减 shared region 起点」；另外三种（subcache 文件偏移、`MachOFile.fileOffset(of:)`、`FullDyldCache.address(of:)`）看着能用却不对，而且算错时给出的是一个落在邻近 image 里、看起来合理的地址，不报错。
- **泛型参数的层号**（`Sources/Analysis/SwiftInspection/GenericParameterDepthLayout.swift:30`）：一层只算真正声明了参数的上下文，不能数祖先链；opaque type 还要把声明它的函数（debug 构建里还有属性）算进去。八个读取点曾各自数错，现在统一从这里取。
- **ObjC 成员的三档证据**（`Sources/Analysis/SwiftThunkAnalysis/ObjCMembers/ObjCMembers.swift:33`）：IMP 处的 `To` 符号、符号被剥后反汇编 thunk、只按名字推断。第三档只记录、用不用由使用方决定，而且不能写进 `attributes`——紧接着的 `final` 还原会把它当成 `@objc dynamic` 的证据。
- **类型声明头写了两遍**（`Sources/Output/SwiftPrinting/SwiftDeclarationPrinter+Headers.swift:13`、`Sources/Output/SwiftDump/Dumper/ClassDumper.swift:14`）：interface 从 descriptor 直接渲染不带地址的声明头，dump 在自己的 dumper 里另渲染一份带地址、可绑定泛型参数的，注释写明两边是有意分开的。两者都在近三个月改动最多的文件里（26 个、14 个提交）；声明头的拼写问题常常只出在一边（#140 只在 dump），修一处之前要先看另一处是否也要改。
- **交叉引用分在三个包里**（`Sources/Analysis/CrossReferenceAnalysis/CrossReferenceAnalyzer.swift:35`，近三个月 26 个提交）：扫描机器码的核心在 MachOKitExtensions 的 `MachOCodeReferences`，ObjC 的识别在 MachOObjCSection 的 `ObjCCodeReferences`，本仓库有 Swift 那层（`SwiftCodeReferences`）、对外的门面（`CrossReferenceAnalysis`）与门面之上的注解反汇编（`AnnotatedDisassembly`），各层靠 recognizer 接起来。读这里的一个结果要跨三个仓库找代码，而改扫描本身要先在 MachOKitExtensions 发版，本仓库才能用上。
- **`GenericSpecializer` 一个文件两条路**（`Sources/Declaration/SwiftSpecialization/GenericSpecializer.swift:31`，2147 行，仓库里最大的源文件）：同一个类型里既有进程内经 metadata accessor 特化的路径（`:784`、`:1311`、`:1851` 三段 `where MachO == MachOImage` 扩展），也有离线 `MachOFile` 的路径，读的时候要时刻分清当前这段代码只在哪种 reader 上编译。
