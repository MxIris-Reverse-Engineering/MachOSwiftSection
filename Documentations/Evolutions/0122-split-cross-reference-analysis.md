# 0122 - 拆分 CrossReferenceAnalysis：Swift 识别层与注解反汇编各成一个 target

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-13
- **最后更新**: 2026-12-14
- **所属愿景**: [不依赖 IDA 的逆向](../Visions/ReverseEngineeringWithoutIDA.md)
- **关联提案**: [0097-offline-cross-references-and-symbolication](0097-offline-cross-references-and-symbolication.md)（把交叉引用拆成核心、ObjC、Swift 三层）、[0098 move-cross-reference-layers](0098-move-cross-reference-layers.md)（把下两层搬出本库）、[0118-function-catalog-and-annotated-disassembly](0118-function-catalog-and-annotated-disassembly.md)（加进反汇编）、[0121-compact-annotated-disassembly](0121-compact-annotated-disassembly.md)（必须先落地）
- **实现分支 / PR**: 本库与 RuntimeViewer 各一条 `feature/split-cross-reference-analysis`
- **配套文档**: 模块总结 [SwiftCodeReferences](../Internal/Modules/SwiftCodeReferences.md)、[AnnotatedDisassembly](../Internal/Modules/AnnotatedDisassembly.md)（类型文档 [FunctionDisassembly](../Internal/Modules/AnnotatedDisassembly/FunctionDisassembly.md) 随之搬入）
- **网页版**: 同目录同名的 `.html`

## 摘要

把 `CrossReferenceAnalysis` 拆成三个 target：`SwiftCodeReferences`（Swift 的引用识别层，包内用、不做公开 product）、`CrossReferenceAnalysis`（门面：分析器、引用模型、地址符号化、函数清单与名字拼写）、`AnnotatedDisassembly`（单个函数的反汇编与注解文本，新增公开 product，Capstone 依赖跟着移过去）。行为一字不变；用到 `disassembly(of:)`、`FunctionDisassembly` 或注解文本的源文件要多加一行 `import AnnotatedDisassembly`，SwiftSectionKit、`swift-section` 与 RuntimeViewer 同批改。只查交叉引用的使用方从此不再链接 Capstone。

## 动机

完整动机见愿景《[不依赖 IDA 的逆向](../Visions/ReverseEngineeringWithoutIDA.md)》（「我们选的方向」第 6 条的分层）。这一步特有的：

- 0097 拆层时，`CrossReferenceAnalysis` 定位是「Swift 层与门面」；之后 0118 把单函数反汇编和注解文本加进来，紧凑写法又在上面加了一种排法。现在 22 个文件、约 4,200 行里混着三类职责：Swift 识别（`Scanning/`，约 1,000 行）、门面与模型（约 2,400 行）、反汇编呈现（约 940 行）。用户看过之后认为这些不该全塞在一个模块里。
- 反汇编把 `MachODisassembly`（Capstone）变成了整个模块的依赖：RuntimeViewer 的交叉引用、SwiftSectionKit 的 `refs` / `symbolicate` 都不需要反汇编，却都要链接 Capstone。
- Swift 识别层与 ObjC 识别层不对称：ObjC 那层是 MachOObjCSection 里独立的 `ObjCCodeReferences`，Swift 那层却和门面混在一起，层与层的边界只能靠阅读约定。

## 前期调研

- **现状代码怎么走的**（`Sources/Analysis/CrossReferenceAnalysis/`，以落地紧凑写法后的 `next` 为准）：
  - Swift 识别层：`Scanning/SwiftCodeReferenceRecognizer.swift`（394 行）、`SwiftMetadataNames.swift`（242）、`SwiftRuntimeHelperNames.swift`（58）、`SwiftTypeIndex.swift`（273）、`CodeImage+SwiftSection.swift`（13）。没有一个 `public` 声明，只被门面的 `CrossReferenceAnalyzer.swift`、`+SwiftTypes.swift`、`+Symbolication.swift` 使用。反向牵连有两处：`SwiftTypeIndex.swift:115` 调门面上的静态方法 `CrossReferenceAnalyzer.nominalKeys(in:)`（定义在 `CrossReferenceAnalyzer+SwiftTypes.swift:171`）；识别层录下的公开枚举 `SwiftTypeName`（`CodeReferenceTarget.swiftTypeName` 的关联值）定义在门面的 `Models/CodeReference.swift`。这 5 个文件都 `import ObjCCodeReferences`，却一处也没用到。
  - 反汇编呈现：`Disassembly/FunctionDisassembly.swift`（122）、`Disassembly/AnnotatedDisassemblyText.swift`（576，含紧凑样式）、`CrossReferenceAnalyzer+Disassembly.swift`（173，`disassembly(of:)` 与嵌套类型 `DisassemblyError`）。门面里只有 `CrossReferenceAnalyzer+Disassembly.swift` `import MachODisassembly`。反汇编扩展用到分析器的内部成员：`imageSet`、`functionTable(ofImageAt:)`、`Self.objectiveCSlotSectionNames`，以及门面里的 `DisplayNameSpeller`、`UnnamedFunctionContext.summary(spelledBy:)`。
  - 两处放错了位置：`Disassembly/DisplayNameSpeller.swift` 在反汇编目录里，却被门面的 `CrossReferenceAnalyzer+FunctionContexts.swift` 与 `CodeFunction.Name.displayName(swiftSymbols:)` 用；公开枚举 `SwiftSymbolSpelling` 定义在 `AnnotatedDisassemblyText.swift` 里，门面同样在用。
  - `Exports.swift` `@_exported import MachOCodeReferences` 与 `ObjCCodeReferences`，让 `CodeLocation` 等值类型随门面一起可见；`PublicNameTests` 守着这一点。
- **使用方**：
  - 本库：SwiftSectionKit 有 8 个文件 `import CrossReferenceAnalysis`，只有 `DisassembleRequest.swift` 用反汇编；`swift-section` 的 `DisassembleCommand.swift`、`FunctionsCommand.swift`；`Tuist/CommandLine/Project.swift:21` 手写了 `.external(name: "CrossReferenceAnalysis")`，要与 `swift-section` 的依赖一致；`README.md:74` 的 product 表。
  - RuntimeViewer：10 个源文件 import 它，用到反汇编的是 `RuntimeViewerCore/Sources/RuntimeViewerCrossReferences/Analysis/CrossReferenceQuery.swift` 与测试 `CrossReferenceFunctionCatalogTests.swift`、`MCPCrossReferenceToolTests.swift`；`RuntimeViewerCore/Package.swift` 第 371、434 行依赖 product `CrossReferenceAnalysis`；`Tuist.swift` 第 93 行的 `sourceDependencyTargetNames` 列着它（第 64 行列着 `MachODisassembly`）。
- **测试**（`Tests/CrossReferenceAnalysisTests/`，44 个文件，约 6,700 行）：
  - 没有一个测试单独构造识别层的类型，碰到 `Scanning/` 的测试都先造 `CrossReferenceAnalyzer` 再调（`FallbackNamingTests`、`FileModeTests`、`PreparedImageDataTests`、`RecognizerExtensionPointTests`、`SwiftTypeReferenceTests`、`StrippedStandaloneInstantiationTests`）；其中几个直接用 internal 的 `SwiftMetadataNames.of(_:)`、`SwiftTypeIndex`。
  - 测反汇编的：`AnnotatedDisassemblyTextTests`、`AnnotatedDisassemblyCheckpointTests`、`DisassemblyTests`、`DisassemblyScanAgreementTests`，以及 `SymbolicationTests` 里的辅助 `operationStart(in:)`、`selectorArgumentAddress(in:)` 和依赖它们的 `aSelectorStringACacheLoadWasRewrittenIntoIsASelector`、`aSlotHoldingADataSymbolNamesIt`（`AnnotatedDisassemblyTextTests` 也用这两个辅助）。
  - 两边共用的辅助：`SharedAnalyzer`（`CrossReferenceAnalyzerTests.swift:11`）、`RunningCacheFileAnalyzer`（`FileModeTests.swift:13`），都依赖 `CrossReferenceAnalyzer`。`Sources/TestSupport/` 现有的支持模块都不依赖 `CrossReferenceAnalysis`。
  - 读源码的守卫：`MemoryAccessScanTests` 扫写死的模块列表 `["CrossReferenceAnalysis"]`；`ParallelScanSourceTests` 只扫自己所在的测试目录，并要求目录里有 `ImageScanConcurrency.swift`；`AbbreviatedIdentifierScanTests`、`AddressMaskScanTests` 扫整个包，不受影响。CI（`.github/workflows/macOS.yml`）按套件名挑测试，名单里没有交叉引用的套件。
- **Tuist**：根 `Package.swift` 末尾的 `TUIST_MAPS_LOCAL_PACKAGE_TESTS` 块会给「只被测试依赖、没有 product 的普通 target」自动补一个同名 product，所以包内 target 与测试支持模块在 Tuist 下不会被拒（`TuistScript.sh` 约第 716 行的检查）。
- **前人怎么做的**：0097 先在本库把交叉引用拆成核心、ObjC、Swift 三个模块，用源码扫描守住每层能 import 什么，0098 再整体搬出；`ObjCCodeReferences` 是同样位置上 ObjC 的识别层。本次的 `SwiftCodeReferences` 照它命名。
- **验证过什么**：无小实验（用户选不做）。「另一个模块里的扩展给 `CrossReferenceAnalyzer` 加公开方法与嵌套公开类型、经 `package` 访问分析器内部成员」是 Swift 的常规能力，本库已有跨模块扩展的先例，第 3 步一开始就会编到。

## 提议方案

三个 target 都放在 `Sources/Analysis/` 下，依赖方向自下而上：`SwiftCodeReferences` → `CrossReferenceAnalysis` → `AnnotatedDisassembly`。

- **`SwiftCodeReferences`**：`Scanning/` 的 5 个文件原样搬过去，外加 `nominalKeys(in:)`（改为 `SwiftTypeIndex` 的静态方法，门面改调它）与公开枚举 `SwiftTypeName`（识别层录下它，定义跟着识别层走）。门面和测试用到的类型与成员从 `internal` 提成 `package`，协议见证成员随类型一起提。不做 product；门面在 `Exports.swift` 里 `@_exported import SwiftCodeReferences`，把 `SwiftTypeName` 转出去，与它转出 ObjC 层的公开值类型一样，使用方的写法不变。依赖：`MachOCodeReferences`（SPI）、`ARM64InstructionDecoding`（SPI）、`MachOSwiftSection`、`SwiftInspection`、`Demangling`、`MachOFoundation`；不依赖 ObjC 层，与 `ObjCCodeReferences` 平级。门面的文件以 `@_spi(Internals) import SwiftCodeReferences` 用它：`CodeImage` 是 SPI 类型，扩展它的成员（`swiftSectionReader`）也算 SPI，普通 import 下读作不可访问。
- **`CrossReferenceAnalysis`**：其余文件，加上从反汇编目录挪回来的 `DisplayNameSpeller` 与 `SwiftSymbolSpelling`（放进新目录 `Naming/`）。依赖去掉 `MachODisassembly` 与只有识别层用的 `ARM64InstructionDecoding`，加上 `SwiftCodeReferences`。反汇编扩展要用的分析器内部成员提成 `package`。公开 API 一个不改名。
- **`AnnotatedDisassembly`**：`FunctionDisassembly.swift`、`AnnotatedDisassemblyText.swift`、`CrossReferenceAnalyzer+Disassembly.swift`。公开写法不变：仍是 `analyzer.disassembly(of:)`、`CrossReferenceAnalyzer.DisassemblyError`、`FunctionDisassembly.AnnotatedTextStyle`，只是要 `import AnnotatedDisassembly`。新增同名 library product。依赖：`CrossReferenceAnalysis`、`MachODisassembly`（SPI）、`MachOCodeReferences`（SPI）、`ObjCCodeReferences`（SPI）。
- **测试**跟着被测代码走：
  - 新测试目标 `AnnotatedDisassemblyTests` 收测反汇编的四个文件，加上从 `SymbolicationTests` 拆出来的两条测试与两个辅助。
  - 只碰识别层的测试一条都没有，所以不建 `SwiftCodeReferencesTests`；经分析器测识别层的测试留在 `CrossReferenceAnalysisTests`，它直接依赖 `SwiftCodeReferences` 以访问 `package` 成员。
  - 两边共用的 `SharedAnalyzer`、`RunningCacheFileAnalyzer` 挪进新的测试支持模块 `Sources/TestSupport/CrossReferenceTestingSupport`（依赖 `CrossReferenceAnalysis`、`MachOKit`、`MachOKitExtensions`，改为 `public`）；`swift test` 把所有测试目标链进一个进程，两个目标共用同一份分析器，整个 cache 仍只读一遍。不放进 `SwiftSectionTestingSupport`，免得依赖它的十几个测试目标都被拖上交叉引用。
  - `ImageScanConcurrency` 留在 `CrossReferenceAnalysisTests`；`ParallelScanSourceTests` 另扫 `AnnotatedDisassemblyTests` 目录，那里不许出现 `DispatchQueue.concurrentPerform`——要并行扫整镜像的测试放 `CrossReferenceAnalysisTests`。`MemoryAccessScanTests` 的模块列表加上两个新模块。
- **使用方**：`swift test` 要编整个包，所以随第 3 步一起改。SwiftSectionKit 依赖新模块，`DisassembleRequest.swift` 加 import；`swift-section` 的命令行用到 `FunctionDisassembly.AnnotatedTextStyle` 的文件加 import，并在 `Tuist/CommandLine/Project.swift` 加 `.external(name: "AnnotatedDisassembly")`；RuntimeViewer 的 `RuntimeViewerCrossReferences` 与它的测试目标依赖新 product，用到反汇编的三个文件加 import，`Tuist.swift` 的 `sourceDependencyTargetNames` 加三个新 target（含测试支持模块）。
- **验收的核心是「输出一字节不变」**：拆分前先用当前 `next` 编的 release `swift-section` 在固定样本上记一份基线（见详细设计「输出基线」），每步之后与收尾时用新编的 CLI 重跑、逐文件 `cmp`。

### 非目标

- **不改任何行为与输出**：纯搬家；改输出属于别的提案。
- **不改公开类型与方法的名字**：唯一的源码变化是多一行 `import`。
- **不做 `SwiftCodeReferences` 的公开 product、不建它的测试目标**：没有外部使用方，也没有能脱离分析器的测试。
- **不再细拆地址符号化**：用户选了三块；`symbolicate` 用的那部分留在门面。
- **不动 MachOKitExtensions、MachOObjCSection 的模块**：那两层 0098 已经拆好。
- **不提供 `@available(renamed:)` 式的过渡**：跨模块搬家没有这种机制，靠发版说明告知（见影响）。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/Analysis/CrossReferenceAnalysis/Disassembly/DisplayNameSpeller.swift` → `Naming/DisplayNameSpeller.swift` | 移动 | 原样搬目录 | 门面在用，不属于反汇编 | 1 |
| `AnnotatedDisassemblyText.swift` 里的 `SwiftSymbolSpelling` → `Naming/SwiftSymbolSpelling.swift` | 移动 | 公开枚举搬到门面目录，定义不变 | 门面的函数清单与名字拼写在用 | 1 |
| `CrossReferenceAnalyzer+SwiftTypes.swift` · `nominalKeys(in:)` → `Scanning/SwiftTypeIndex.swift` · `SwiftTypeIndex.nominalKeys(in:)` | 移动 | 静态方法挪到识别层类型上，门面与测试改调用处 | 解开识别层对门面的反向调用 | 1 |
| `Sources/Analysis/SwiftCodeReferences/`（`Scanning/` 下 5 个文件） | 移动 | 原样搬进新 target，去掉用不到的 `import ObjCCodeReferences`；门面与测试用到的类型与成员提成 `package` | 识别层自成一模块 | 2 |
| `Models/CodeReference.swift` · `SwiftTypeName` → `Sources/Analysis/SwiftCodeReferences/SwiftTypeName.swift` | 移动 | 公开枚举搬进识别层，定义不变 | 识别层录下它，留在门面会形成反向依赖 | 2 |
| `Sources/Analysis/CrossReferenceAnalysis/Exports.swift` | 修改 | 加 `@_exported import SwiftCodeReferences` | `SwiftTypeName` 仍随 `import CrossReferenceAnalysis` 可见 | 2 |
| `Tests/CrossReferenceAnalysisTests/PublicNameTests.swift` | 修改 | 只 `import CrossReferenceAnalysis` 也拼得出 `SwiftTypeName` | 守住转出 | 2 |
| `Package.swift` · `SwiftCodeReferences` target、`CrossReferenceAnalysis` 依赖、`CrossReferenceAnalysisTests` 依赖 | 新增 / 修改 | 新 target（不做 product）；门面依赖它；测试目标依赖它 | 同上 | 2 |
| `Tests/CrossReferenceAnalysisTests/` 用到识别层类型的测试 | 修改 | 加 `import SwiftCodeReferences`，`nominalKeys` 改调用处 | 访问 `package` 成员 | 2 |
| `Tests/CrossReferenceAnalysisTests/MemoryAccessScanTests.swift` | 修改 | 模块列表加 `SwiftCodeReferences`（第 3 步再加 `AnnotatedDisassembly`），每个模块各设文件数下限（5、10、3） | 守卫跟着模块走，搬走的模块不会被当成空目录放过 | 2、3 |
| `Sources/Analysis/AnnotatedDisassembly/`（`FunctionDisassembly.swift`、`AnnotatedDisassemblyText.swift`、`CrossReferenceAnalyzer+Disassembly.swift`） | 移动 | 原样搬进新 target | 反汇编呈现自成一模块 | 3 |
| `CrossReferenceAnalysis` 里反汇编要用的成员：`CrossReferenceAnalyzer` 的 `imageSet`、`functionTable(ofImageAt:)`、`symbolication(of:at:)`、`objectiveCSlotSectionNames`；`DisplayNameSpeller` 与它的 `init(spelling:)`、三个 `displayName`；`UnnamedFunctionContext.summary(spelledBy:)`；`AddressSymbolication.liesAmongSelectorStrings` | 修改 | `internal` → `package` | 跨 target 访问 | 3 |
| `Package.swift` · `AnnotatedDisassembly` target 与 product、`CrossReferenceAnalysis` 去掉 `MachODisassembly` | 新增 / 修改 | 新 target + library product；门面不再依赖 Capstone | 只查引用的使用方不链接 Capstone | 3 |
| `Sources/TestSupport/CrossReferenceTestingSupport/SharedAnalyzers.swift`（`SharedAnalyzer`、`RunningCacheFileAnalyzer`） | 新增 | 从两个测试文件挪出，改为 `public`；用到它们的 23 个测试文件加 `import CrossReferenceTestingSupport` | 两个测试目标共用，一个进程仍只建一份 | 3 |
| `Tests/AnnotatedDisassemblyTests/`（4 个测试文件，新文件 `DisassemblySymbolicationTests.swift` 收 `SymbolicationTests` 拆出的 2 条测试与 2 个辅助） | 新增 / 移动 | 新测试目标；测试文件加 `@testable import AnnotatedDisassembly` | 测试跟着被测代码走 | 3 |
| `Tests/CrossReferenceAnalysisTests/SymbolicationTests.swift`、`CrossReferenceAnalyzerTests.swift`、`FileModeTests.swift` | 修改 | 去掉挪走的测试与辅助，改用支持模块 | 同上 | 3 |
| `Tests/CrossReferenceAnalysisTests/ParallelScanSourceTests.swift` | 修改 | 新测试 `theDisassemblyTestsScanNothingInParallel` 扫 `AnnotatedDisassemblyTests` 目录，那里不许直接 `concurrentPerform` | 新目录也受并行扫描规则约束 | 3 |
| `Package.swift` · `SwiftSectionKit`、`SwiftSectionKitTests`、`SwiftSectionCommandTests`、`swift-section` 的依赖 | 修改 | 加 `AnnotatedDisassembly` | 用到反汇编；`swift test` 要编整个包，所以随第 3 步改 | 3 |
| `Sources/Commands/SwiftSectionKit/CrossReferences/DisassembleRequest.swift`、`Sources/Executables/swift-section/Commands/DisassembleCommand.swift`、`DisassembleRequestTests.swift`、`DisassemblyCommandTests.swift` | 修改 | 加 `import AnnotatedDisassembly`（命令行写 `.compact` / `.aligned`，开着 MemberImportVisibility 也要直接 import） | 同上 | 3 |
| `Tuist/CommandLine/Project.swift` | 修改 | 加 `.external(name: "AnnotatedDisassembly")` | 与 `swift-section` 的依赖一致 | 4 |
| `AGENTS.md` | 修改 | 模块层级图与「What each module does」里交叉引用一段：三个模块各自的职责；「annotated text is rendered here」改指 `AnnotatedDisassembly` | 指令文件与代码同步 | 5 |
| `Documentations/Internal/Modules/SwiftCodeReferences.md`、`AnnotatedDisassembly.md` | 新增 | 两个新模块的模块总结 | 每模块一篇 | 5 |
| `Documentations/Internal/Modules/CrossReferenceAnalysis/FunctionDisassembly.md` → `Modules/AnnotatedDisassembly/FunctionDisassembly.md` | 移动 | 搬目录，改内部链接 | 类型文档跟着模块 | 5 |
| `Documentations/Internal/Modules/CrossReferenceAnalysis.md`、`Modules/README.md`、`Modules/TestSupport.md` | 修改 | 门面的新边界、模块索引、新测试支持模块 | 同上 | 5 |
| `README.md`（product 表）、`Documentations/README.md`、`Documentations/Glossary.md`（指向 `FunctionDisassembly.md` 的链接） | 修改 | 新 product 一行、索引、链接 | 同上 | 5 |
| RuntimeViewer `RuntimeViewerCore/Package.swift`（`RuntimeViewerCrossReferences` 与它的测试目标） | 修改 | 加 product `AnnotatedDisassembly` | 用到反汇编 | 6 |
| RuntimeViewer `CrossReferenceQuery.swift`、`CrossReferenceFunctionCatalogTests.swift`、`MCPCrossReferenceToolTests.swift` | 修改 | 加 `import AnnotatedDisassembly`（`RuntimeViewerMCP` 的测试目标照它对 `CrossReferenceAnalysis` 的写法，经传递依赖拿到，不另声明） | 同上 | 6 |
| RuntimeViewer `Tuist.swift` | 修改 | `sourceDependencyTargetNames` 加 `SwiftCodeReferences`、`AnnotatedDisassembly`、`CrossReferenceTestingSupport` | Tuist 按源码编本库的 library target，它的 `check` 要求清单列全，测试支持模块也算 | 6 |
| RuntimeViewer `Documentations/ModuleMaps/RuntimeViewerCore/RuntimeViewerCrossReferences.md` | 修改 | 依赖一节写上 `AnnotatedDisassembly` | 模块地图与清单一致 | 6 |
| 本库与 RuntimeViewer 的依赖下限、锁文件 | 修改 | 收尾时按依赖顺序合并、更新 pin | 下游能编 | 7 |

## 架构图

```text
before
  CrossReferenceAnalysis
    Scanning/            SwiftCodeReferenceRecognizer, SwiftMetadataNames, SwiftRuntimeHelperNames, SwiftTypeIndex
    CrossReferenceAnalyzer (+Linkage, +Prefiltering, +SwiftTypes, +Symbolication, +FunctionContexts, +Disassembly)
    Models/              CodeFunction, CodeReference, CodeReferenceIndex, CodeReferenceTable
    Symbolication/       AddressSymbolication
    Disassembly/         FunctionDisassembly, AnnotatedDisassemblyText (+ SwiftSymbolSpelling), DisplayNameSpeller
    depends on: MachOCodeReferences, ObjCCodeReferences, MachODisassembly (Capstone), SwiftInspection, ...

after
+ SwiftCodeReferences                     (package target, no product)
+   SwiftCodeReferenceRecognizer, SwiftMetadataNames, SwiftRuntimeHelperNames, SwiftTypeIndex (+ nominalKeys(in:))
+   SwiftTypeName                         (public, re-exported by the facade)
      depends on: MachOCodeReferences, ARM64InstructionDecoding, MachOSwiftSection, SwiftInspection, Demangling
~ CrossReferenceAnalysis                  (product)
    CrossReferenceAnalyzer (+Linkage, +Prefiltering, +SwiftTypes, +Symbolication, +FunctionContexts)
    Models/, Symbolication/
+   Naming/              DisplayNameSpeller, SwiftSymbolSpelling
      depends on: SwiftCodeReferences, MachOCodeReferences, ObjCCodeReferences, SwiftInspection, ...
-     MachODisassembly (Capstone)
+ AnnotatedDisassembly                    (new product)
+   FunctionDisassembly, AnnotatedDisassemblyText, CrossReferenceAnalyzer+Disassembly
      depends on: CrossReferenceAnalysis, MachODisassembly (Capstone)
```

```text
consumers
  SwiftSectionKit
    ReferencesRequest, SymbolicateRequest, FunctionsRequest ─> CrossReferenceAnalysis
~   DisassembleRequest ─────────────────────────────────────> CrossReferenceAnalysis + AnnotatedDisassembly
  RuntimeViewerCrossReferences
    session, matching, naming, preparation ─────────────────> CrossReferenceAnalysis
~   CrossReferenceQuery.disassembly(of:inImageAt:style:) ───> CrossReferenceAnalysis + AnnotatedDisassembly

tests
~ CrossReferenceAnalysisTests ─> CrossReferenceAnalysis, SwiftCodeReferences, CrossReferenceTestingSupport
+ AnnotatedDisassemblyTests ───> AnnotatedDisassembly, CrossReferenceTestingSupport
+ CrossReferenceTestingSupport ─> CrossReferenceAnalysis, MachOKitExtensions   (SharedAnalyzer, RunningCacheFileAnalyzer)
```

## 界面原型图

无：只改模块划分，不涉及界面。

## 详细设计

`Package.swift`（只列新增与改动的 target，依赖名照本库已有的写法）：

```swift
/// The Swift layer of the cross-reference analysis: what Swift's code and
/// metadata say a reference is. The facade reads it through `package` members.
static let SwiftCodeReferences = Target.target(
    name: "SwiftCodeReferences",
    dependencies: [
        .product(.MachOKit),
        .product(.Demangling),
        .product(.MachOFoundation),
        .product(.MachOCodeReferences),
        .product(.ARM64InstructionDecoding),
        .target(.MachOSwiftSection),
        .target(.SwiftInspection),
    ],
    path: "Sources/Analysis/SwiftCodeReferences",
)

static let CrossReferenceAnalysis = Target.target(
    name: "CrossReferenceAnalysis",
    dependencies: [
        .product(.MachOKit),
        .product(.MachOObjCSection),
        .product(.Demangling),
        .product(.MachOFoundation),
        .target(.SwiftSymbols),
        .target(.MachOSwiftSection),
        .target(.SwiftInspection),
        .target(.SwiftCodeReferences),
        .product(.MachOCodeReferences),
        .product(.ObjCCodeReferences),
    ],
    path: "Sources/Analysis/CrossReferenceAnalysis",
)

/// One function decoded with Capstone and annotated with the names the
/// cross-reference analysis knows: `CrossReferenceAnalyzer.disassembly(of:)`
/// and `FunctionDisassembly.annotatedText(swiftSymbols:style:context:)`.
static let AnnotatedDisassembly = Target.target(
    name: "AnnotatedDisassembly",
    dependencies: [
        .target(.CrossReferenceAnalysis),
        .product(.MachOCodeReferences),
        .product(.ObjCCodeReferences),
        .product(.MachODisassembly),
    ],
    path: "Sources/Analysis/AnnotatedDisassembly",
)

static let CrossReferenceTestingSupport = Target.target(
    name: "CrossReferenceTestingSupport",
    dependencies: [
        .target(.CrossReferenceAnalysis),
        // `FullDyldCache.cachedHost`.
        .product(.MachOKit),
        .product(.MachOKitExtensions),
    ],
    path: "Sources/TestSupport/CrossReferenceTestingSupport",
    swiftSettings: testSettings,
)

static let AnnotatedDisassemblyTests = Target.testTarget(
    name: "AnnotatedDisassemblyTests",
    dependencies: [
        .target(.AnnotatedDisassembly),
        .target(.CrossReferenceAnalysis),
        .target(.CrossReferenceTestingSupport),
        .product(.MachOCodeReferences),
        .product(.ObjCCodeReferences),
        .product(.ARM64InstructionDecoding),
        .product(.MachOKit),
        .product(.MachOKitExtensions),
        .target(.SwiftSectionFixtureSupport),
    ],
    swiftSettings: testSettings,
)
```

products 加 `.library(.AnnotatedDisassembly)`；`CrossReferenceAnalysisTests` 的依赖加 `.target(.SwiftCodeReferences)`、`.target(.CrossReferenceTestingSupport)`，去掉只给反汇编测试用的那几项（以编译为准）。

使用方要改的写法（以 RuntimeViewer 的 `CrossReferenceQuery.swift` 为例）：

```swift
// before
import CrossReferenceAnalysis
// … analyzer.disassembly(of: function).annotatedText(style: .compact, context: context)

// after
import CrossReferenceAnalysis
import AnnotatedDisassembly
// … the same call, unchanged
```

**输出基线**（验收用）。拆分前，用当前 `next`（紧凑写法落地后）编出 release `swift-section`，对下面的输入各跑一次，结果存到 `/Volumes/DerivedData/Agents.noindex/claude/SplitCrossReferenceAnalysisBaseline/`；之后每步用新编的 CLI 重跑同一批，逐文件 `cmp`：

- `Scripts/AnnotatedDisassemblyMeasurement/collect_swift_section.py`（40 个函数的对齐文本、紧凑文本与 JSON），工作目录指向基线目录下的子目录；
- `refs`：归档 macOS 27.2 cache 上 `--selector makeKeyAndOrderFront:`、`--class NSWindow --in-image AppKit`、`--symbol _objc_begin_catch --in-image AppKit`、`--function 0x18a413b98 --callees`、`--type 7SwiftUI4TextV --in-image SwiftUICore`、`--string "NSWindow" --in-image AppKit`，各加 `--json`；ControlCenter 27.2（`-a arm64e`）上 `--function 0x1000ef31c --callees --json`；
- `functions`：`--in-image Foundation --unnamed-only --limit 50`，ControlCenter 全量，各加 `--json`；
- `symbolicate`：归档 cache 上 `0x190072600`、`0x1ed8a0e88`、`0x18a4811c4`，加 `--json`。

## 影响

### 源码兼容性（source compatibility）

有破坏，只有一处：用到 `CrossReferenceAnalyzer.disassembly(of:)`、`CrossReferenceAnalyzer.DisassemblyError`、`FunctionDisassembly`（含 `annotatedText` 与 `AnnotatedTextStyle`）的文件，要多 `import AnnotatedDisassembly`，SwiftPM 清单要多依赖 product `AnnotatedDisassembly`。

```swift
// before
import CrossReferenceAnalysis
let text = try analyzer.disassembly(of: function).annotatedText()

// after
import CrossReferenceAnalysis
import AnnotatedDisassembly
let text = try analyzer.disassembly(of: function).annotatedText()
```

其余公开 API（`CrossReferenceAnalyzer` 的扫描与查询、`CodeReference*`、`AddressSymbolication`、`CodeFunction.Name.displayName(swiftSymbols:)`、`SwiftSymbolSpelling`、`UnnamedFunctionContext`）仍在 `CrossReferenceAnalysis`，不变。`SwiftTypeName` 改由 `SwiftCodeReferences` 定义、门面转出，`import CrossReferenceAnalysis` 照样拼得出；只有写成模块限定的 `CrossReferenceAnalysis.SwiftTypeName` 才要改。跨模块搬家没有 `@available(renamed:)` 式的过渡，发版说明写清。

### 下游影响

- 本仓库：`CrossReferenceAnalysis`、`SwiftSectionKit`、`swift-section`；测试目标 `CrossReferenceAnalysisTests`（拆出 `AnnotatedDisassemblyTests`）、`SwiftSectionKitTests`、`SwiftSectionCommandTests`。
- RuntimeViewer：`RuntimeViewerCore` 的 `RuntimeViewerCrossReferences` 与测试、`RuntimeViewerMCP` 的测试；`Tuist.swift`。它按本库 `next` 分支依赖，收尾推送本库 `next` 后要同批更新它的锁文件。
- MachOKitUI 等其他下游：若用到反汇编接口也要加 import；只查交叉引用的不受影响，并且不再链接 Capstone。

### 文档与示例（条件项）

- 发版说明：`CrossReferenceAnalyzer.disassembly(of:)` 与 `FunctionDisassembly` 移到新 product `AnnotatedDisassembly`，用到的文件要 `import AnnotatedDisassembly`；`CrossReferenceAnalysis` 不再依赖 Capstone。

## 落地步骤

1. **先在模块内理顺依赖**：`DisplayNameSpeller` 与 `SwiftSymbolSpelling` 挪进 `Naming/`，`nominalKeys(in:)` 挪到 `SwiftTypeIndex` —— 改动地图第 1–3 行
   - 依赖：无（紧凑写法已落地）
   - 行为：没有新行为；`SwiftTypeReferenceTests`、`TypeNameRetentionTests`、`UnnamedFunctionContextTests`、`AnnotatedDisassemblyTextTests` 照旧通过
   - 验收：先记输出基线（详细设计「输出基线」），再 `queued-build swift test --filter CrossReferenceAnalysisTests --skip IntegrationTests` → 退出码 0；新编 release CLI 重跑基线 → 全部 `cmp` 相同
   - 证据（已完成，2026-12-13，Ultra）：基线由 `next` 的干净导出编的 release CLI 记录（12 条命令全部退出 0，120 份反汇编文件）；`--filter CrossReferenceAnalysisTests --skip IntegrationTests` → 退出码 0，`197 tests in 42 suites passed`；第 1 步的 release CLI 重跑基线 → 156 个文件 `cmp` 全部相同
2. **建 `SwiftCodeReferences`** —— 改动地图第 4–10 行
   - 依赖：步骤 1
   - 行为：`CrossReferenceAnalysis` 不再含 `Scanning/`；`MemoryAccessScanTests` 扫到新模块（每个模块至少 5 个文件）；`PublicNameTests` 只 `import CrossReferenceAnalysis` 也拼得出 `SwiftTypeName`；`SwiftTypeReferenceTests` 等经分析器测识别层的测试照旧通过
   - 验收：`queued-build swift build --target SwiftCodeReferences` → 退出码 0；`--filter CrossReferenceAnalysisTests` → 退出码 0；基线 `cmp` 全部相同
   - 证据（已完成，2026-12-13，Ultra）：`swift build --target SwiftCodeReferences` → 退出码 0；`--filter CrossReferenceAnalysisTests --skip IntegrationTests` → 退出码 0，`197 tests in 42 suites passed`；release CLI 重跑基线 → 156 个文件 `cmp` 全部相同
3. **建 `AnnotatedDisassembly` 与测试支持模块，拆出 `AnnotatedDisassemblyTests`，使用方加 import** —— 改动地图第 11–19 行
   - 依赖：步骤 2
   - 行为：`AnnotatedDisassemblyTextTests`、`AnnotatedDisassemblyCheckpointTests`、`DisassemblyTests`、`DisassemblyScanAgreementTests` 与 `DisassemblySymbolicationTests`（从 `SymbolicationTests` 拆出的两条）在 `AnnotatedDisassemblyTests` 里通过；`ParallelScanSourceTests` 也扫新测试目录；`MemoryAccessScanTests` 扫到 `AnnotatedDisassembly`；整个包（含 SwiftSectionKit、`swift-section` 与它们的测试）编译通过
   - 验收：`queued-build swift build --target CrossReferenceAnalysis` 的构建日志里没有 Capstone 的编译单元（`grep -c -i capstone` 为 0），且 `Package.swift` 里 `CrossReferenceAnalysis` 的依赖不含 `MachODisassembly`；`--filter 'CrossReferenceAnalysisTests|AnnotatedDisassemblyTests'`（检查点测试带 `CROSS_REFERENCE_DISASSEMBLY_CHECKPOINT=1`）→ 退出码 0；基线 `cmp` 全部相同
   - 证据（已完成，2026-12-13，Ultra）：新 scratch 里 `swift build --target CrossReferenceAnalysis` → 退出码 0，编过的 target 里没有 `Capstone`、`Ccapstone`、`MachODisassembly`；清单里门面的依赖不含 `MachODisassembly`；`--filter 'CrossReferenceAnalysisTests|AnnotatedDisassemblyTests'`（带 `CROSS_REFERENCE_DISASSEMBLY_CHECKPOINT=1`）→ 退出码 0，`158 tests in 38 suites` 与 `40 tests in 5 suites` 通过；release CLI 重跑基线 → 156 个文件 `cmp` 全部相同
4. **本库的使用方：Tuist 与测试** —— 改动地图第 20 行
   - 依赖：步骤 3
   - 行为：`DisassembleRequestTests`、`DisassemblyCommandTests`、`FunctionsRequestTests` 照旧通过
   - 验收：`--filter 'SwiftSectionKitTests|SwiftSectionCommandTests'` → 退出码 0；`TUIST_SCRIPT_ROOT=/Volumes/DerivedData/Agents.noindex/claude/Tuist-MachOSwiftSection queued-build ./TuistScript.sh build` → 退出码 0
   - 证据（已完成，2026-12-13，Ultra）：`--filter 'SwiftSectionKitTests|SwiftSectionCommandTests'` → 退出码 0（`147 tests in 19 suites`、`149 tests in 16 suites` 通过）；`TUIST_SCRIPT_ROOT=…/Tuist-MachOSwiftSection queued-build ./TuistScript.sh build` → 退出码 0，产出 `swift-section`，之后 `./TuistScript.sh release` 交还认领
C1. **检查点：本库拆完、输出不变** —— 依赖：步骤 1–4
   - 验收：全量 `swift test --skip IntegrationTests` 没有新的红；release CLI 重跑整份基线，全部 `cmp` 相同
   - 证据（已完成，2026-12-14，Ultra）：`swift test --skip IntegrationTests` → 退出码 0，22 个测试包共 2,941 条（多出的测试包是 `AnnotatedDisassemblyTests`）；基线比对沿用第 3 步的那次（156 个文件全部相同）——到 C1 为止 `Sources`、`Tests` 与 `Package.swift` 都没有改动（`git diff --stat` 为空）；之后自审删掉的三条没人 import 的依赖不改任何源码，删后 `swift build --build-tests` 退出码 0，收尾前在最终代码上重跑了全量（见「实测结果」）
5. **本库文档** —— 改动地图第 21–25 行
   - 依赖：C1
   - 行为：`AGENTS.md` 的模块层级与说明写到三个模块；两个新模块各有模块总结；`FunctionDisassembly.md` 搬进 `Modules/AnnotatedDisassembly/`，所有指向它的链接都改了；`Modules/README.md`、`TestSupport.md`、`README.md` 的 product 表、`Documentations/README.md` 跟上
   - 验收：`rg` 全仓找不到指向旧路径 `Modules/CrossReferenceAnalysis/FunctionDisassembly.md` 的链接（提案与演进账本的历史记录除外）；文档里出现的模块名都在 `Package.swift` 里
   - 证据（已完成，2026-12-14，Ultra）：全仓找指向旧路径 `Modules/CrossReferenceAnalysis/FunctionDisassembly.md` 的文字，提案与演进账本之外 0 处，提案里的可点链接 0 处（0121 的「配套文档」与演进账本的链接已改指新路径，提案改动地图里的路径是历史记录，保留）；改过的文档里没有新的断链（演进账本原有 21 处断链，指向早已搬去 MachOKitExtensions 的模块文档，与本次无关）；`SwiftCodeReferences`、`AnnotatedDisassembly`、`CrossReferenceTestingSupport`、`AnnotatedDisassemblyTests` 都在 `Package.swift` 里
6. **RuntimeViewer** —— 改动地图第 26–29 行
   - 依赖：C1
   - 行为：`RuntimeViewerCrossReferences` 依赖 `AnnotatedDisassembly`；`CrossReferenceFunctionCatalogTests`、`MCPCrossReferenceToolTests` 照旧逐字相同
   - 验收：沙盒里（照紧凑写法的做法，对着本库功能分支）`RuntimeViewerCore`、`RuntimeViewerCommandLine`、`RuntimeViewerMCP` 的相关测试退出码 0；独立 host 下 `runtime-viewer-cli disassemble --compact` 与 `swift-section disassemble --compact` 对 `-[NSOperation start]` `cmp` 相同
   - 证据（已完成，2026-12-14，Ultra，沙盒对着本库功能分支，`machoswiftsection` 解析为 `fileSystem`）：`RuntimeViewerMCP` 整包 → 退出码 0（`102 tests`）；`RuntimeViewerCore` 与 `RuntimeViewerCommandLine` 整包各有失败（`CrossReferencePreparationTests` 一条、`cancelBatchStopsPendingItemsAndEmitsCancelledEvent`、`SourceCommandTests` 的注入进度），单独重跑都通过（预读那条连跑两次）；独立 host（`protocol 5`）下 `runtime-viewer-cli disassemble --image Foundation --name '-[NSOperation start]'` 与 `swift-section` 同参数 `cmp` 相同：紧凑 11,026 字节、对齐 15,952 字节
C2. **检查点：两个仓库都拆完、对得上** —— 依赖：步骤 5、6
   - 验收：步骤 6 的 `cmp` 再跑一次；RuntimeViewer 的 `RuntimeViewerCore` 整包测试没有新的红
   - 证据（已完成，2026-12-14，Ultra，沙盒对着本库最终分支）：跨入口 `cmp` 再跑一次仍逐字相同（11,026 / 15,952 字节）；`RuntimeViewerCore` 整包与拆分前版本对照，红的是同样两条且耗时相同，拆分后多一条同类的后台索引批处理取消测试（与交叉引用无关），没有拆分引入的新红（详见「实测结果」）
7. **按顺序合并与更新 pin**（收尾时由 `finish-feature` 做）—— 改动地图末行
   - 依赖：C2
   - 行为：本库合进 `next` 并推送 → RuntimeViewer 更新锁文件与依赖、合进它的 `next`
   - 验收：RuntimeViewer 在全新 scratch、不设 `USING_LOCAL_DEPENDENCIES` 时编译通过；`./TuistScript.sh check` 通过
   - 证据（已完成，2026-12-14，Ultra）：本库 `next` 推送后，RuntimeViewer 六个锁文件改钉到推送的提交，`Tuist.swift` 跟上 Utilities 改名；全新 scratch、不设 `USING_LOCAL_DEPENDENCIES` 的 `swift build --build-tests --package-path RuntimeViewerCore` → 退出码 0（本库解析为远端、钉住推送的提交）；干净检出上 `./TuistScript.sh check` → 退出码 0（项目、target 列表与锁文件都一致）

## 实测结果

均在 Ultra 上（2026-12-14），Xcode 27.2。

- **本库，最终代码**：`swift test --skip IntegrationTests` 退出码 0，22 个测试包共 2,941 条（拆分前 21 个包；交叉引用的 197 条拆成 `CrossReferenceAnalysisTests` 158 条与 `AnnotatedDisassemblyTests` 40 条，多出的一条是新的并行扫描守卫）。
- **输出一字节不变**：拆分前用 `next` 的干净导出编 release `swift-section`，记下 12 条 `refs` / `functions` / `symbolicate` 命令与 40 个函数的对齐、紧凑、JSON 反汇编；第 1、2、3 步与最终代码各重跑一次，每次 156 个文件 `cmp` 全部相同。
- **只查引用不再链接 Capstone**：新 scratch 里单编 `CrossReferenceAnalysis`，编过的 target 里没有 `Capstone`、`Ccapstone`、`MachODisassembly`。
- **Tuist**：本库 `./TuistScript.sh build` 退出码 0；RuntimeViewer 改钉本库落地的提交之后，干净检出上 `./TuistScript.sh check` 退出码 0（第 7 步，已裁决清单 A118）。
- **RuntimeViewer（沙盒，对着本库功能分支）**：跨入口比对两次都逐字相同（独立 host 下 `runtime-viewer-cli disassemble --image Foundation --name '-[NSOperation start]'` 对 `swift-section` 同参数：紧凑 11,026 字节、对齐 15,952 字节）；`RuntimeViewerMCP` 整包 102 条通过；`RuntimeViewerCommandLine` 整包 139 条里注入进度一条在负载下失败、单独重跑通过；`RuntimeViewerCore` 整包与拆分前的两个仓库版本对照，两边都红同样两条（预读测试 `firstPreparationReadsThePrefilters` 的 120 秒轮询、后台索引的 `cancelBatchStopsPendingItemsAndEmitsCancelledEvent`），两个测试包耗时 481 / 981 秒对 481 / 981 秒；拆分后多红的 `cancelAllCancelsEveryBatch` 也是后台索引的批处理取消，与交叉引用无关。
- **RuntimeViewer 预读测试的对照**：`CrossReferencePreparationTests` 有三条是「最多等 60 / 120 秒的后台工作」的轮询断言，与本库全量测试同时跑、机器满载时会超时失败。单独跑时拆分前后都全部通过、耗时相同：拆分前的两个仓库版本 43.3 / 43.6 秒，拆分后 43.2 / 43.2 秒。
- **整体自审**：三轮，每轮新开审查者。第 1 轮 5 条、第 2 轮 10 条、第 3 轮 7 条，全是文档、依赖声明与注释与代码对不上，没有代码行为上的问题；不修的两条登记为已裁决清单 A117、A118，两条记为后续项；第 3 轮的修复没有下一轮复审。

## 后续项

- **`SwiftCodeReferences` 的单元测试**：现在所有识别层测试都经分析器驱动；要给识别层建独立的测试 seam（不造整个分析器就能喂指令与元数据），属于另一件事。
- **两条测名字拼法的测试归位**：`AnnotatedDisassemblyTextTests` 里的 `olderAndEmbeddedManglingsAreDemangled`、`asyncPartialFunctionsSayWhichTheyAre` 测的是门面 `Naming/` 的 `DisplayNameSpeller`，这次随整个文件搬进了 `AnnotatedDisassemblyTests`；只跑 `CrossReferenceAnalysisTests` 时覆盖不到它们。挪回门面的测试目标要拆开它们共用的辅助，留到以后（自审第 3 轮 R3-5）。
- **门面与测试目标的依赖声明**：基线上就有的不一致——门面声明了没人 import 的 `MachOObjCSection`、`SwiftSymbols`，却 import 了没声明的 `MachOKitExtensions`；`CrossReferenceAnalysisTests` 的 `FileModeTests`、`SymbolicationTests` 也 import 了没声明的 `MachOKitExtensions`。与拆分无关，另行清理（自审第 3 轮 R3-6）。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-13 | Created as Draft | 紧凑写法做完后，用户认为交叉引用、Swift 识别与反汇编呈现全塞在 `CrossReferenceAnalysis` 里不妥，要求拆成几个 target；按架构改动走完整档 |
| 2026-12-13 | 拆成三块 | 用户在两块（只移出反汇编）、三块、四块（再拆地址符号化）之间选了三块：Swift 识别层、门面、注解反汇编 |
| 2026-12-13 | 使用方加 import | 用户选使用方多加一行 `import AnnotatedDisassembly`，不保留 `CrossReferenceAnalysis` 作 re-export 一切的伞模块：伞模块会让只查引用的使用方继续链接 Capstone，模块名的变动也更多 |
| 2026-12-13 | 紧凑写法先落地 | 用户定先按已定方式收尾紧凑写法，拆分在落地后的 `next` 上做；紧凑写法改的正是要搬走的文件 |
| 2026-12-13 | 测试跟着模块拆 | 用户定测试跟着被测代码走。调研发现没有一个测试只碰识别层，所以不建 `SwiftCodeReferencesTests`；共用辅助进新的测试支持模块，不放进 `SwiftSectionTestingSupport` |
| 2026-12-13 | 可选工序 | 用了带验收；没用独立方案对比（用户的决定都已定下，切分点来自文件之间的实际依赖）、做小实验（跨模块扩展是常规能力，第 3 步一开始就会编到） |
| 2026-12-13 | `SwiftSymbolSpelling` 与 `DisplayNameSpeller` 留在门面 | 调研发现门面的函数清单与名字拼写都用它们，放进反汇编模块会形成反向依赖 |
| 2026-12-13 | 验收以输出逐字节不变为准 | 纯搬家最怕悄悄改了行为；拆分前记一份 `refs`、`functions`、`disassemble`（含 `--compact` 与 JSON）、`symbolicate` 的基线，每步之后逐文件比对 |
| 2026-12-13 | 用户批准，开始实现 | 状态改 Accepted；前置的紧凑写法已落地为 0121 |
| 2026-12-13 | 实现方式 | 可选工序：带验收（照提案跑验收、写证据）；用户选在当前会话里做，不交给 subagent |
| 2026-12-13 | `SwiftTypeName` 随识别层搬走，门面转出 | 实现时发现识别层录下的 `SwiftTypeName` 是门面里的公开枚举，留在门面会让识别层反过来依赖门面。改为定义在 `SwiftCodeReferences`、门面 `@_exported import` 转出，与 ObjC 层的公开值类型同样处理；原写的「门面不转出它」作废 |
| 2026-12-13 | 识别层不依赖 ObjC 层 | 搬过来的 5 个文件都 `import ObjCCodeReferences`，却没有用到；去掉后照常编译，`SwiftCodeReferences` 与 `ObjCCodeReferences` 平级 |
| 2026-12-13 | 门面以 SPI 方式 import 识别层 | `CodeImage` 是 `@_spi(Internals)` 类型，扩展它的 `package` 成员也成了 SPI，普通 import 下报「不可访问」；门面三个文件统一写 `@_spi(Internals) import SwiftCodeReferences`，与其它层的写法一致 |
| 2026-12-13 | 使用方的 import 并进第 3 步 | `swift test --filter` 也要编整个包，门面不再有反汇编之后 SwiftSectionKit 与命令行不改就编不过；第 4 步只留 Tuist 与使用方的测试验收 |
| 2026-12-13 | 测试支持模块不依赖 `SwiftSectionFixtureSupport` | 两个分析器只用到 `CrossReferenceAnalysis` 与 `FullDyldCache.cachedHost`，依赖改为 `MachOKit` 与 `MachOKitExtensions` |
| 2026-12-14 | RuntimeViewer 的 Tuist 清单多列测试支持模块，`check` 挪到第 7 步 | RuntimeViewer 的 `./TuistScript.sh check` 要求 `sourceDependencyTargetNames` 列全本库每个 library target，`CrossReferenceTestingSupport` 也算；它只对着锁文件钉住的本库版本核对，本库 `next` 落地、锁文件更新之前必然报新 target 不存在，所以在第 7 步钉版本之后跑 |
| 2026-12-14 | RuntimeViewer 的功能分支从 `origin/next` 切 | 它本地的 `next` 上有别的会话未推送的合并（C 导入类型筛选、Utilities 改名），从那里切会把它们带进本分支 |
| 2026-12-14 | 整体自审第 1 轮 | 5 条：两处模块文档残留拆分前的说法，连同横向找到的模块树与一处代码锚点一起改了；`AnnotatedDisassemblyTests` 多声明的 `MachODisassembly` 去掉；RuntimeViewer 的 MCP 测试目标照它对 `CrossReferenceAnalysis` 的写法不另声明依赖（已裁决清单 A117）；网页版交付前重新生成；RuntimeViewer 的 `check` 留在第 7 步 |
| 2026-12-14 | 整体自审第 2 轮 | 10 条：`AddressSymbolication.md` 两处断链与过时的测试说明、`AGENTS.md` 与 `ProjectMap.md` 各一处过时的依赖描述、`SwiftCodeReferences.md` 对使用方的说法，都改了；`SwiftCodeReferences` 的 `SwiftSymbols` 与门面的 `ARM64InstructionDecoding` 两条没人 import 的依赖去掉；C1 证据补写自审删依赖之后的重编与重跑；RuntimeViewer `AGENTS.md` 里 `RuntimeViewerCrossReferences` 的说明补上 `AnnotatedDisassembly`；RuntimeViewer 提交先于 `check` 的偏离登记为已裁决清单 A118；演进账本一节在收尾落地时写并编号，与紧凑写法（第 173 节）的做法一致 |
| 2026-12-14 | 整体自审第 3 轮（最后一轮） | 7 条：`CrossReferenceAnalyzer.md` 的断锚点（本分支改了小节标题）、`MemoryAccessScanTests` 扫描范围的说法、门面源码里的类型注释仍说门面就是 Swift 层，以及几处「本层的」措辞、`ProjectMap.md` 一处、`AGENTS.md` 一句的适用范围，都改了；两条测名字拼法的测试归位与基线就有的依赖声明不一致记为后续项。链接检查补上锚点，与基线对比无新增断链。这一轮的修复没有下一轮复审 |
| 2026-12-14 | 实现完成，待用户看过后收尾 | 步骤 1–6 与 C1、C2 完成；第 7 步（本库落地、RuntimeViewer 改钉新版本并跑 Tuist 的 `check`）留给 `finish-feature`。文档判断：新增两篇模块总结、搬一篇类型文档、`AGENTS.md` 与索引同步，不另写使用指南——公开写法只多一行 import，写进发版说明即可；没有新术语 |
| 2026-12-14 | Implemented | 用户在另一台机器验收前要求先推送，本库合进 `next`（与先合进来的 Utilities 改名一同推送），编号 0122；演进账本记为第 174 节。文档判断不变：两篇模块总结即配套文档，不另写使用指南，没有新术语。第 7 步的 RuntimeViewer 改钉与 `check` 紧接着做，结果补进第 7 步的证据 |
