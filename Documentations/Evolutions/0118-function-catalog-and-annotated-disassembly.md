# 0118 - 函数清单与带注解的反汇编

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-06
- **最后更新**: 2026-12-07
- **所属愿景**: [不依赖 IDA 的逆向](../Visions/ReverseEngineeringWithoutIDA.md)（第 2 阶段）
- **关联提案**: [0097-offline-cross-references-and-symbolication](0097-offline-cross-references-and-symbolication.md)（离线交叉引用与符号化，本提案的地基）、[0098 move-cross-reference-layers](0098-move-cross-reference-layers.md)（核心层与 ObjC 层的归属）、[0113-cross-reference-recall-gaps](0113-cross-reference-recall-gaps.md)（召回补漏，取函数地址记成引用）、[0116-witness-implementation-references](0116-witness-implementation-references.md)（另一个按函数读引用的使用方）
- **实现分支 / PR**: `feature/function-catalog-and-annotated-disassembly`（本库、MachOKitExtensions、swift-capstone、RuntimeViewer 同名分支；worktree 分别是各仓库 `.worktrees/<仓库名>-FunctionCatalogAndAnnotatedDisassembly`）；2026-12-07 落地进 swift-capstone `next`、MachOKitExtensions `main`（3.6.0）、本库 `next`、RuntimeViewer `next`
- **配套文档**: 实现说明——本库 [Modules/CrossReferenceAnalysis.md](../Internal/Modules/CrossReferenceAnalysis.md)（反汇编与无名函数上下文一节）、MachOKitExtensions 的 `Documentations/Internal/MachODisassembly.md`、swift-capstone 的 `Documentations/Internal/OtoolAgreement.md`；使用指南——agent 插件的 `AgentPlugins/swift-section/skills/swift-section-cli/references/disassembly.md`
- **网页版**: 同目录同名的 `.html`

## 摘要

给 arm64 / arm64e 的 Mach-O 加两类查询：**函数清单**和**带注解的反汇编**。函数清单列出一个镜像的每个函数：起点、大小、名字，以及名字从哪来（符号表、导出表、ObjC 方法表、Swift 元数据）；没有名字的函数，注明它唯一的调用者是谁、哪些函数取了它的地址。带注解的反汇编用 swift-capstone 解码一个函数，名字按**注释式**摆放（2026-12-07 从混合式改定）：操作数照 Capstone 原样印，跳转和调用的目标也留着地址；到达的函数名，以及类、槽、selector、字符串、数据这些地址，都写在行尾注释里。两类查询都能用在独立文件、dyld shared cache 文件（包括归档的旧版本）和进程内镜像上，入口是 `swift-section functions` / `swift-section disassemble`、SwiftSectionKit 的两个请求，以及 RuntimeViewer 的 CLI 与 MCP 各两个工具。不认识任何语言的那部分——解码、地址操作数的计算、地址落在哪——放进 MachOKitExtensions 的新模块 `MachODisassembly`，MachOKitExtensions 因此新依赖 swift-capstone；Swift 与 ObjC 的名字由本库的 `CrossReferenceAnalysis` 补上。swift-capstone 加一套与 `otool -tV` 整镜像对拍的测试。最后一步拿几十个函数比较注解汇编和 Hex-Rays 伪代码，结果写进愿景，作为第 7 阶段（改 skill 的默认流程）的依据。

## 动机

完整动机见愿景《[不依赖 IDA 的逆向](../Visions/ReverseEngineeringWithoutIDA.md)》。这里只写第 2 阶段特有的部分。

- **第 1 阶段只给了引用列表，没有指令流。** `swift-section refs --function <addr> --callees` 能说出一个函数调用了谁、读了哪个类，但看不到分支、条件、参数怎么来的。agent 要读懂一段代码，仍然要去 IDA 调 `disasm`（2026-11-18 的统计里 9,454 次）或 `decompile`（27,447 次）。
- **现成的反汇编工具都缺一块。**
  - `otool -tV`（Xcode 27.2，llvm-otool cctools-1040、LLVM 21）读不了 dyld shared cache 里的镜像；对剥了符号的独立文件也不划函数边界——系统计算器（`/System/Applications/Calculator.app`）的 `__text` 从头到尾连成一片，没有一个函数标签；它能给导入桩和 GOT 槽起名（`; symbol stub for: _objc_allocWithZone`、`; literal pool symbol address: _OBJC_CLASS_$_NSCache`），但 `adrp` + `add` 算出的代码地址不起名。
  - `dyld_info -disassemble` 能读 cache，但给 cache 桩起的名字是错的（愿景「现状与代价」：macOS 26.7 SwiftUICore 有 15.3 万条 `bl` 目标名字错）。
  - IDA 要先建库，一个库只装得下几个 cache 镜像。
- **第 7 阶段的测量要先有注解汇编。** 愿景「我们选的方向」第 1 条规定：改 `reverse-engineering` skill 的默认流程之前，先拿几十个函数比较注解汇编与 Hex-Rays 伪代码的篇幅与正确率。这一项至今挂在愿景的「待确认」里，没有注解汇编就没法测。
- **swift-capstone 从没和标准答案对拍过。** 愿景「我们选的方向」第 2 条要求它拿 `otool -tV` 整镜像对拍，重点是 arm64e 的 PAC 指令、LSE 原子指令和 Apple 专有指令。它现有的 940 行测试全是手写字节的单元用例，没有 PAC 用例（`swift-capstone:Tests/CapstoneTests`）。反汇编文本要给 agent 当地面真值读，解码器本身得先可信。

## 前期调研

### 现状代码怎么走的

**函数边界**（MachOKitExtensions，`main`，3.4.0）

- `ImageFunctionTable`（`MachOKitExtensions:Sources/Analysis/MachOCodeReferences/Scanning/ImageFunctionTable.swift:19`，`@_spi(Internals) public final class`）是唯一的函数表。边界只有两个来源：`LC_FUNCTION_STARTS`（`ImageLinkEdit.functionStartAddresses(textAddress:)` 自己解 ULEB128，`Images/CodeImage.swift:232`；只保留落在 `__text` 里的，`ImageFunctionTable.swift:200-204`）和符号表里 `n_sect` 为 `__text` 的已定义符号（`:182-198`），归并成排好序的 `starts`（`:206-236`）。
- 函数的结束地址是下一个起点，最后一个是 `__text` 的末尾（`end(ofFunctionAt:)`，`:280-282`）。
- ObjC 方法表的 IMP、unwind info、block、`.cold` 都不参与定边界。MachOKit fork 有 `functionStarts`（`MachOKit:Sources/MachOKit/Protocol/MachORepresentable.swift:154`），但没有任何 `__unwind_info` / `__eh_frame` 的解析。

**函数命名**（本库）

- `CrossReferenceAnalyzer.codeFunction(at:in:)`（`Sources/Analysis/CrossReferenceAnalysis/CrossReferenceAnalyzer.swift:192`）按顺序试四个来源：符号表、导出 trie（`ExportedFunctionNames`）、ObjC 方法表的 IMP（MachOObjCSection 的 `ObjCMethodNames.methodsByAddress`）、Swift 元数据（`SwiftMetadataNames`）。都没有就 `name == nil`，不造 `sub_xxx` 之类的名字（`Models/CodeFunction.swift:43-45`）。
- 公开入口：`functions(inImageAt:) -> [CodeFunction]`（`CrossReferenceAnalyzer.swift:151`）、`function(containing:)`（`:157`）、`functions(containing:)`（`:168`）、`locations(ofSymbolNamed:among:)`（`CrossReferenceAnalyzer+Linkage.swift:11`）。
- `CodeFunction.Name` 有三种：`.symbol(String)`（原样，Swift 名是 mangled 的）、`.objectiveCMethod(className:selector:isClassMethod:)`、`.swiftMetadata(mangledName:)`；`spelling` 拼成一个字符串（`Models/CodeFunction.swift:12-35`）。本库的 `refs` / `symbolicate` 输出一律是这个原样拼写，不 demangle（`Sources/Commands/SwiftSectionKit/CrossReferences/CrossReferenceFormatting.swift:140-144`）；RuntimeViewer 自己 demangle（`RuntimeViewer:RuntimeViewerCore/Sources/RuntimeViewerCrossReferences/Analysis/CrossReferenceNaming.swift:14-26`）。

**地址符号化**

- 核心层 `AddressPlace`（`MachOKitExtensions:Sources/Analysis/MachOCodeReferences/Symbolication/AddressPlace.swift:10`）回答一个未滑动地址是什么：`.function(index:)`、`.trampoline(hops:target:)`（桩及其去向）、`.otherCode`、`.slot(SlotContent?)`、`.string(StringLiteralReference)`、`.data(nearestSymbol:)`、`.unmapped`。入口 `CodeImageSet.place(ofUnslid:inImageAt:slotSectionNames:)`（`:52`）。
- 门面 `symbolication(of:inImageAt:) -> AddressSymbolication`（`Sources/Analysis/CrossReferenceAnalysis/CrossReferenceAnalyzer+Symbolication.swift:20`），`Meaning` 有 `.function(start:name:offset:)`、`.stub(hops:target:)`、`.pointerSlot(kind, target:)`、`.cString`、`.constantString`、`.symbol(name:offset:)`、`.data`、`.unmapped`（`Symbolication/AddressSymbolication.swift:8-60`）。

**扫描与引用**

- `ReferenceScanner.scanFunction(at:)`（`MachOKitExtensions:Sources/Analysis/MachOCodeReferences/Scanning/ReferenceScanner.swift:142`）从起点线性解码到下一个起点，只认 `bl`、`b`、条件跳转、`adrp` / `adr`、`add` 立即数、`ldr`（含字面量与 32 位）、`mov`、`movz` / `movk`、`blr` / `br` 及其认证版本、`ret`，其余一律作废它写的寄存器（`:170-245`）。
- `RegisterFile`（`Scanning/RegisterFile.swift:13`）跟踪每个寄存器是地址、从槽读来的值还是未知；向前分支把快照带到目标，汇合处取交集（`:51`、`:325-347`）。
- 没有任何识别会话认领的地址生成被提前丢掉（`ReferenceScanner.swift:383-394`）；`adrp` + `add` 的引用记在 `add` 那条指令上。
- 门面的 `CodeReference`（`Sources/Analysis/CrossReferenceAnalysis/Models/CodeReference.swift:65-87`）带 `instructionAddress`、`kind`、`target`（14 种：函数、导入符号、消息发送及接收者提示、super 发送、Swift 类型、ObjC 类、ivar、selector、C 字符串、CFString、间接调用……）、`route`。`references(madeBy:)`（`CrossReferenceAnalyzer.swift:220`）按指令顺序返回一个函数的全部引用。**按 `instructionAddress` 就能把引用贴到反汇编行上**。
- 整个镜像的扫描（`referenceTable(ofImageAt:)`）会把「取了某个函数起点的地址」记成对该函数的 `.reference`（收集器的 `findsFunctionAddressReferences` 对整镜像为真，`CrossReferenceAnalyzer.swift:527-529`）。

**命令与请求**

- `swift-section refs` / `symbolicate`（`Sources/Executables/swift-section/Commands/ReferencesCommand.swift`、`SymbolicateCommand.swift`）共用输入选项组 `CrossReferenceInputOptionGroup`（`Models/CrossReferenceInputOptionGroup.swift:10-19`）：位置参数的文件、`--dyld-shared-cache`、`--uses-system-dyld-shared-cache` 三选一，`-a`、可重复的 `--in-image`。
- 请求在 `Sources/Commands/SwiftSectionKit/CrossReferences/`：`CrossReferenceInput` 只有文件、cache 文件、宿主 cache 三种（`CrossReferenceInput.swift:11-19`），`ReferencesRequest.function(at:imageName:)` 把一个地址解析成所在函数（`ReferencesRequest.swift:472-492`），输出格式 `CrossReferenceOutputFormat`（`ReferencesRequest.swift:41`）。JSON 键排序、地址写成十六进制字符串（`CrossReferenceFormatting.swift:4-37`），「JSON 名字即契约」（`:44-46`）。

**RuntimeViewer（`next`）**

- 只用进程内的分析器（`RuntimeViewer:RuntimeViewerCore/Sources/RuntimeViewerCrossReferences/Analysis/CrossReferenceSession.swift:177`）。
- 引擎命令 `callees` / `callers` / `typeReferences` / `symbolicate`（`RuntimeEngine+CrossReferences.swift:9,30,47,98`），CLI 子命令（`RuntimeViewerCommandLine/Sources/RuntimeViewerCommandLineInterface/CommandLine/Subcommands.swift:172,217,250,283`），MCP 工具（`RuntimeViewerMCP/Sources/RuntimeViewerMCPBridge/MCPBridgeServer.swift:533-596`，`@MCPTool`、`hints: [.readOnly]`、30 秒超时）。线协议版本 `CommandLineProtocol.version = 3`（`Protocol/WireMessage.swift:15`）。

**Capstone 在本库的用法**

- 只有 `CapstoneThunkDecoder`（`Sources/Analysis/SwiftThunkAnalysis/Instructions/CapstoneThunkDecoder.swift`）用它：每次调用新建一个默认选项的 `Disassembler<AArch64>()`，不开 `.appleProprietary`。依赖声明在 `Package.swift:303-326`（`from: "7.0.0"`，只转发 `AARCH64` trait），Tuist 的编译条件在 `Tuist/Package.swift:45-54`。
- 手写解码器与 Capstone 的对拍已经有三处：`ARM64InstructionWordTests.capstoneAgreesWithTheEncoders`（`Tests/CrossReferenceAnalysisTests/ARM64InstructionDecodingTests.swift:119-139`）、`CrossReferenceAnalyzerTests.callSitesMatchCapstone`（`Tests/CrossReferenceAnalysisTests/CrossReferenceAnalyzerTests.swift:266-315`，AppKit 里抽约 400 个函数比调用点）、`RegisterFileTests.capstoneNamesNoOtherWrittenRegister`（`Tests/CrossReferenceAnalysisTests/RegisterFileTests.swift:141-151`）。

### 上游或依赖是否已具备能力

- **swift-capstone 7.0.0**（`next` 上又有 5 个提交，0004 收尾）：`Disassembler<Architecture>` 是 `~Copyable`、非 `Sendable` 的结构体，选项在构造时定死（`init(mode:syntax:details:unsignedImmediates:skipData:mnemonics:)`，`swift-capstone:Sources/Capstone/Disassembler.swift:48`）；`forEachInstruction(in:address:limit:_:)` 借出 `InstructionView`（`:105`），能拿到 `address`、`bytes`、`mnemonic`、`operandsText`（即 `op_str`，只读）、`alias`、`isData`、`isIllegal`，以及 AArch64 的结构化操作数（`AArch64+InstructionView.swift:7-112`）。`bl`、`b`、`adrp`、`adr` 的操作数是已经算好的绝对地址（`immediateValue`），字面量 `ldr` 的 `memory.displacement` 就是绝对地址（本库 `ARM64InstructionDecodingTests.swift:133-138` 验证过）。
- **没有符号化钩子，C 层也没有。** capstone 6 的 `CS_OPT_*` 只有 SYNTAX、DETAIL、MODE、MEM、SKIPDATA、MNEMONIC、UNSIGNED、ONLY_OFFSET_BRANCH、LITBASE（`capstone:include/capstone/capstone.h:385-395`）；AArch64 的 `tryAddingSymbolicOperand` 全被注释掉（`capstone:arch/AArch64/AArch64Disassembler.c:954` 等五处），标签只打印数字（`AArch64InstPrinter.c:2045-2075`）。所以名字只能由我们自己的代码按结构化操作数算出地址、再改写文本或加注释。
- **Apple 专有指令要开 `.appleProprietary`**，否则解码停在第一条 AMX 之类的指令上（`swift-capstone:README.md:88-90`）。`cas` / `casp` 的基址寄存器被错列为「写」（本库 `RegisterFileTests.swift:131-136`）。
- **速度**：手写解码器单线程解 AppKit 约 187 MiB/s，比 Capstone 快 25–50 倍（`Documentations/Internal/Modules/CrossReferenceAnalysis.md:262`）。反汇编一次只解一个函数，几十到几千条指令，Capstone 的速度不是问题。
- **MachOKitExtensions 不依赖 swift-capstone**（`MachOKitExtensions:Package.swift:152-191`：MachOKit fork、AssociatedObject、swift-fileio、FrameworkToolbox）。
- **demangle**：swift-demangling 有 `DemangleOptions.simplified`（`swift-demangling:Sources/Demangling/Main/Demangle/DemangleOptions.swift:73`：sugar、限定名、缩短 thunk / partial apply / value witness / archetype），印出 `Calculator.Engine.reset()` 这种不带参数类型的短名。

### 前人怎么做的

- **`otool -tV`**：保留反汇编器的原文，名字一律写在行尾 `;` 注释里（`; symbol stub for: _objc_allocWithZone`、`; literal pool for: "…"`、`; Objc message: _objc_msgSendSuper2`）。
- **IDA**：把地址操作数整体换成名字（`BL _objc_msgSend`、`ADRP X8, _OBJC_CLASS_$_NSCache@PAGE`），本函数内的目标叫 `loc_XXXX`。agent 在 IDA 里调 `disasm` 读到的就是这种写法。
- **用户选定的写法（2026-12-06）**是两者的混合：跳转与调用的目标换成名字（像 IDA，省掉一串地址），其余地址写行尾注释（像 otool，不改写 capstone 的内存操作数文本）。
- **2026-12-07 用户改定为注释式**：跳转与调用也照 `otool` 留着地址，目标的名字写进注释；操作数一律不改写。下文「注释式文本」是现行写法。

### 验证过什么

- **小实验：unwind info 能不能比 `LC_FUNCTION_STARTS` 多找出函数起点？** 做法：在本机（macOS 27.2.1）的两个系统 app 上，把 `dyld_info -function_starts` 的起点和 `llvm-objdump --unwind-info` 里每条 compact unwind 条目的函数地址做集合比较。结论：**unwind 没有多出任何函数**，唯一一条 unwind 独有的地址是 `__text` 的结尾哨兵；unwind 条目还少得多，因为相邻、编码相同的函数被并成一条。证据：`xcrun dyld_info -arch arm64e -function_starts <app>` 对 `xcrun llvm-objdump --arch=arm64e --unwind-info <app>` → Finder 起点 49,476、unwind 条目 36,599、unwind 独有 1（`0x100821531`，`__text` 止于 `0x100821530`）；ControlCenter 起点 45,663、unwind 条目 24,909、unwind 独有 1（同为结尾哨兵）。脚本在 `/tmp/spikes/function-boundaries/`，没有分支。
- **小实验：`.cold` 片段没了符号还认不认得出来？** 做法：Xcode 27.2 的 `DVTFoundation`（arm64 切片，保留了本地符号）里，把 `nm` 列出的 `.cold.N` 函数和 `otool -tV` 全文里引用它们的指令对起来。结论：`.cold` 片段很常见（DVTFoundation 29,841 个代码符号里 2,807 个，9.4%；IDEFoundation 69,828 个里 3,725 个；Swift 写的 SourceEditor 只有 3 个），但**全部经 `bl` 进入**——它们是 LLVM hot/cold splitting 外提出来的普通函数，不是跳进来的片段；2,650 个（94%）恰好只被一个函数调用，那个函数就是名字的前缀。去掉符号以后，它和「只有一个调用者的普通函数」在代码上分不开。所以本提案不声称「这是 `.cold`」，只报「唯一调用者」。证据：`xcrun nm -arch arm64 DVTFoundation` 与 `xcrun otool -arch arm64 -tV DVTFoundation`（100 万行）→ `ops reaching cold fragments: {'bl': 2807}`、`exactly one referencing function 2650`、`the one referencing function is the name prefix: 2650`。
- **小实验：block 的 invoke 函数靠什么认？** 做法：同一个 `DVTFoundation`，对每个 `_block_invoke` 函数，在 `otool -tV` 全文里配对 `adrp` + `add` 算出代码地址，看有没有哪个函数取了它的地址。结论：1,918 个 block invoke 里，1,377 个（72%）的地址被 `adrp` + `add` 取过，其中 1,375 个只在一个函数里取（就是造这个 block 的函数）；48 个只经 `bl` 进入；493 个（26%）代码里看不到取地址，应当是全局 block，它们的 invoke 指针在数据段的 block literal 里——那是第 3 阶段「数据 → 地址」的引用。所以「在哪个函数里被取了地址」覆盖约七成 block，本提案就报这一项，不声称「这是 block」。
- **`otool -tV` 对剥了符号的独立文件不划函数**：`xcrun otool -tV /System/Applications/Calculator.app/Contents/MacOS/Calculator` 的 `__text` 从 `0x100001e08` 起连成一片，没有函数标签。
- **x1 切片**：本机的 Finder 是 universal，含 `arm64e` 与 `arm64e.x1` 两个切片。x1 用了 FEAT_PAuth_LR（`pacibsppc` 等）与 FEAT_CPA（`addpt`），Capstone 5 解不出、Capstone 6 认得（项目记忆，2026-11-18 核对），但没有在整镜像上验证过——这正是对拍要覆盖的。

## 提议方案

四个仓库，每个只做属于自己那一层的事（分层见愿景「我们选的方向」第 6 条）。

1. **swift-capstone：与 `otool -tV` 整镜像对拍。** 新增一套按需运行的测试 `OtoolAgreementTests`：从系统里的几个独立二进制（含 `arm64e` 与 `arm64e.x1` 切片）和 Xcode 的框架取 `__text` 的原始字，用 `Disassembler<AArch64>`（开 `.appleProprietary`）逐条解码，按一份写明的规整规则和 `otool -tV` 的助记符、操作数比较，把差异分类报出来。**影响地址操作数的差异（分支目标、`adrp` / `adr` 的页、字面量地址）在本提案里修**；只是拼写不同的登记下来、不修。不加符号化接口：C 层没有回调，名字由我们这层摆。
2. **MachOKitExtensions：新模块 `MachODisassembly`。** 依赖 `MachOCodeReferences` 和 swift-capstone。`FunctionDisassembler` 用 Capstone 解码一个函数的字节，`LC_DATA_IN_CODE` 范围里的字印成 `.long`；再用 `RegisterFile` 走一遍同样的指令，给每条指令算出它的**地址操作数**——分支或调用的目标、`adrp` 配 `add` / `ldr` / `ldrsw` 补全的地址、字面量 `ldr` 的地址、从槽里读值时槽的地址——并问 `CodeImageSet.place(ofUnslid:)` 这个地址是什么。不认识任何语言：不拼 `objc_` / `swift_` 的名字，与核心层同受 `SourceScanTests` 约束。接口是 `@_spi(Internals) public`，与 `MachOCodeReferences` 一致。
3. **本库 `CrossReferenceAnalysis`：公开的门面。**
   - `disassembly(of: CodeFunction) throws -> FunctionDisassembly`：拿 `MachODisassembly` 的结果，按指令地址贴上 `references(madeBy:)` 的引用（消息发送、selector、ObjC 类、Swift 类型、ivar），地址操作数换成 `AddressSymbolication`，目标函数用四源命名链起名。
   - `FunctionDisassembly.annotatedText(swiftSymbols:)`：按注释式印成文本（2026-12-07 前是混合式），Swift 名默认 demangle（带模块名、标准库省掉 `Swift.`，见详细设计「显示名」）。文本渲染放在门面而不是 SwiftSectionKit，是为了让 `swift-section` 和 RuntimeViewer 印出同一种文本。
   - `unnamedFunctionContexts(inImageAt:)`：扫描本镜像（用一张临时函数表、只留指向无名函数的引用，不建整镜像引用表），给每个无名函数找出调用它的函数和取它地址的函数，不含它自己。无名函数不会被导出，调用者只可能在同一个镜像里，扫一个镜像就够。
4. **本库 SwiftSectionKit 与 `swift-section`：两个子命令。**
   - `swift-section functions <输入> --in-image <镜像> [--matching <文本>] [--unnamed-only] [--limit N] [--mangled-names] [--json]`
   - `swift-section disassemble <输入> (--function <地址> | --name <名字>)… [--in-image <镜像>] [--mangled-names] [--json]`
   - 输入与 `refs` 相同（`CrossReferenceInputOptionGroup`），逻辑在 `FunctionsRequest` / `DisassembleRequest` 里，命令只管 flag。agent 插件的 skill 同批更新。
5. **RuntimeViewer：CLI 与 MCP 各加两个工具。** 引擎命令 `functions` / `disassemble`，`runtime-viewer-cli functions|disassemble`，MCP 的 `Functions` / `Disassemble`（只读、带 `windowIdentifier`）。都走进程内分析器，文本用门面的 `annotatedText`。
6. **测量。** 挑约 40 个函数（AppKit 的 ObjC、SwiftUI 的 Swift、CoreFoundation 的 C、一个剥了符号的独立 app），比较注解汇编与 Hex-Rays 伪代码的篇幅和「事实」——调用目标、selector、字符串、类引用——的命名正误，结果写进愿景「我们选的方向」第 1 条，并从「待确认」里划掉。要不要切换 skill 的默认流程（第 7 阶段）由用户看了结果再定。

### 非目标

- **不声称「这是 `.cold`」「这是 block」。** 有符号时名字自己会说（`….cold.1`、`…_block_invoke`）；没有符号时只报「唯一调用者」和「在哪里被取了地址」，理由见「验证过什么」的两个小实验。
- **不读 unwind info 定边界**：实测它没有多出任何函数起点。它带的 LSDA（异常处理的着陆点）有价值，但属于控制流，留给第 4 阶段。
- **不修正函数的结束地址**：仍是下一个起点，函数之间的填充会印在前一个函数末尾。第 4 阶段建基本块时再看要不要收紧。
- **不做控制流**：跳转表恢复、基本块、跨块常量追踪都是第 4 阶段。`br xN` 经跳转表的目标不展开。
- **不做数据解码与数据引用**：全局 block literal、方法表 IMP、CFString 这类「数据 → 地址」的引用是第 3 阶段。注释里的字符串内容来自已有的 `AddressPlace`，不新增解码。
- **不反汇编整个镜像**：一次查询一个或几个函数。整镜像比较是第 5 阶段的事。
- **不加 `arm64e_x1` 的命令行架构选项**：这是已有的缺口（项目记忆 `arm64e-x1-cache-capstone-gap`），与本提案无关；对拍会覆盖 x1 切片的解码。
- **不修 Capstone 只在拼写上与 `otool` 不同的地方**：登记在对拍报告里。
- **RuntimeViewer 不加文件模式**：仍只有进程内引擎，与 0097 相同。
- **不切换 skill 的默认流程**：本提案只做测量。
- **不支持 x86_64**：愿景范围外。

## 改动地图

仓库前缀：`swift-capstone:`、`MachOKitExtensions:`、`RuntimeViewer:`；不带前缀的是本库。

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `swift-capstone:Tests/CapstoneTests/OtoolAgreement/OtoolAgreementTests.swift` · `OtoolAgreementTests` | 新增 | 按需运行（环境变量 `CAPSTONE_OTOOL_AGREEMENT=1` 且 `xcrun otool` 可用）的整镜像对拍：逐个样本解码 `__text`，与 `otool -tV` 比较，按类别汇总差异 | 愿景第 2 条要求的对拍；反汇编文本要可信 | 1 |
| `swift-capstone:Tests/CapstoneTests/OtoolAgreement/OtoolListing.swift` · `OtoolListing` | 新增 | 解析 `otool -t`（地址与原始字）和 `otool -tV`（助记符与操作数，去掉 `;` 注释）；规整规则（立即数的 `#`、十六进制大小写、别名拼写）集中在这里 | 规则写在一处，报告里引用规则名 | 1 |
| `swift-capstone:Documentations/Internal/OtoolAgreement.md` | 新增 | 怎么跑、样本清单、规整规则、差异类别与当次结果 | 维护者下次升级 capstone 时复跑 | 1 |
| `capstone`（MxIris fork）`arch/AArch64/*` | 修改（视对拍结果） | 只修影响地址操作数的解码错误，每处带上游风格的 MC 测试 | 地址操作数错了，注解就全错 | 1 |
| `MachOKitExtensions:Package.swift` | 修改 | 新增依赖 swift-capstone（本地兄弟目录 / 远端 `from: "7.0.0"`，只开 `AARCH64` trait）；新增 product 与 target `MachODisassembly`、测试 target `MachODisassemblyTests` | 愿景第 6 条：不依赖 Swift 元数据的新代码直接进 MachOKitExtensions | 2 |
| `MachOKitExtensions:Sources/Analysis/MachODisassembly/FunctionDisassembler.swift` · `FunctionDisassembler` | 新增 | `@_spi(Internals) public struct`：从 `ImageFunctionTable.instructionPointer(at:count:)` 取字，用 `Disassembler<AArch64>(mode: .appleProprietary, skipData: true)` 解码；data-in-code 与解不出的字印成 `.long` | 解码只此一处 | 2 |
| `MachOKitExtensions:Sources/Analysis/MachODisassembly/DecodedInstruction.swift` · `DecodedInstruction`、`OperandAddress` | 新增 | 一条指令：地址、原始字、助记符、操作数原文、是否数据；`OperandAddress`：地址、角色（`.branchTarget` / `.callTarget` / `.materialized` / `.load` / `.store` / `.literalLoad`）、`AddressPlace` | 与语言无关的结果值 | 2、3 |
| `MachOKitExtensions:Sources/Analysis/MachODisassembly/OperandAddressTracking.swift` · `OperandAddressTracking` | 新增 | 用 `RegisterFile` 按扫描器的同一套规则走一遍：`adrp` 记页，`add` / `ldr` / `ldrsw` / `ldp` 补全地址，字面量 `ldr`、`adr`、分支目标直接取；调用后作废调用者保存的寄存器 | `adrp` + `add` 的配对要寄存器追踪；与扫描器同规则，两边结果才对得上 | 3 |
| `MachOKitExtensions:Sources/Analysis/MachOCodeReferences/Scanning/RegisterFile.swift` | 可能修改 | 追踪需要、但目前不是 `@_spi(Internals)` 的成员改成 SPI | 跨模块使用 | 3 |
| `MachOKitExtensions:Tests/MachODisassemblyTests/*` | 新增 | 编译期 fixture（C 与汇编，都带符号；剥符号的情形由本库 `UnnamedFunctionContextTests` 覆盖）上的解码与地址操作数测试；本机 cache 门控的用例 | 每步的验收 | 2、3 |
| `MachOKitExtensions:Tests/…/SourceScanTests.swift` | 修改 | 把 `MachODisassembly` 加进「不拼语言名字」的扫描 | 守住分层 | 2 |
| `MachOKitExtensions:Documentations/Internal/MachODisassembly.md`、`Documentations/README.md` | 新增 / 修改 | 模块的实现说明与索引 | 文档与代码同批 | 9 |
| `Package.swift` | 修改 | `CrossReferenceAnalysis` 依赖 `MachODisassembly`；发版时抬 MachOKitExtensions 的下限 | 门面要用它 | 4、12 |
| `Sources/Analysis/CrossReferenceAnalysis/Disassembly/FunctionDisassembly.swift` · `FunctionDisassembly`、`DisassembledInstruction`、`OperandAddress` | 新增 | 公开的结果模型：一条指令带操作数原文、地址操作数及其 `AddressSymbolication`、本条指令上的 `CodeReference` | 门面的公开面 | 4 |
| `Sources/Analysis/CrossReferenceAnalysis/CrossReferenceAnalyzer+Disassembly.swift` · `disassembly(of:)` | 新增 | 调 `FunctionDisassembler`，贴引用，起名 | 入口 | 4 |
| `Sources/Analysis/CrossReferenceAnalysis/Disassembly/AnnotatedDisassemblyText.swift` · `annotatedText(swiftSymbols:)`、`SwiftSymbolSpelling` | 新增 | 注释式文本渲染与名字的显示规则（Swift 名 demangle） | `swift-section` 与 RuntimeViewer 共用一种文本 | 5 |
| `Sources/Analysis/CrossReferenceAnalysis/CrossReferenceAnalyzer+FunctionContexts.swift` · `UnnamedFunctionContext`、`unnamedFunctionContexts(inImageAt:)` | 新增 | 用一张临时函数表扫描本镜像、只留指向无名函数的 `.function` 引用，收集每个无名函数的调用者与取地址者（不建整镜像引用表） | 函数清单里无名函数的上下文 | 6 |
| `Tests/CrossReferenceAnalysisTests/DisassemblyTests.swift` | 新增 | 编译 fixture 上的门面行为 | 验收 | 4 |
| `Tests/CrossReferenceAnalysisTests/DisassemblyScanAgreementTests.swift` | 新增 | 抽样函数：每条引用落在一条解码出的指令上；直接调用的目标两边相同 | 两个解码器的对拍（愿景第 2 条） | 4 |
| `Tests/CrossReferenceAnalysisTests/AnnotatedDisassemblyTextTests.swift` | 新增 | 文本形状：调用目标写进注释、本函数内跳转只留地址、注释内容、`--mangled-names` | 验收 | 5 |
| `Tests/CrossReferenceAnalysisTests/UnnamedFunctionContextTests.swift` | 新增 | 剥了符号的 fixture：只有一个调用者的静态函数、被取地址的回调与 block | 验收 | 6 |
| `MachOKitExtensions:Sources/Analysis/MachOCodeReferences/Symbolication/AddressPlace.swift`（`nearestSymbol(toUnslid:inImageAt:)`、新 SPI `symbol(atRuntimeAddress:)`）；本库 `CrossReferenceAnalyzer+Symbolication.swift`、`Symbolication/AddressSymbolication.swift`、`Disassembly/AnnotatedDisassemblyText.swift`、`Documentations/Internal/Modules/CrossReferenceAnalysis.md` | 修改 | 最近符号只取地址所在节里的（符号表条目按 `n_sect` 判断所属的节），地址不在任何节里时只认正好从这里开始的符号（`__mh_execute_header`，自审第 3 轮补）；libobjc `__OBJC_RO` 里像 selector 的字符串起点报 `.cString`，渲染注 `selector`；槽里的数据符号记成 `.importedSymbol(name:)` | 第 5 步发现这三处注释会误导读者；它们也是 `symbolicate` 的基线问题 | 6A |
| `Sources/Commands/SwiftSectionKit/CrossReferences/FunctionsRequest.swift` · `FunctionsRequest`、`FunctionsResult` | 新增 | 列函数、过滤、上下文、文本与 JSON | 子命令的逻辑放在请求里（本库约定） | 7 |
| `Sources/Commands/SwiftSectionKit/CrossReferences/DisassembleRequest.swift` · `DisassembleRequest`、`DisassembleResult`、`FunctionSelector` | 新增 | 按地址或名字找函数，反汇编，文本与 JSON | 同上 | 8 |
| `Sources/Commands/SwiftSectionKit/CrossReferences/CrossReferenceFormatting.swift` | 修改 | 函数名的显示（demangle）与新 JSON 形状的共用部分 | 复用现有 JSON 约定 | 7、8 |
| `Sources/Commands/SwiftSectionKit/CrossReferences/CrossReferenceInput.swift` · `CrossReferenceRequestError` | 修改 | 新增 `functionNameNotFound`、`ambiguousFunctionName`、`imageRequired`、`limitNotPositive`、`noFunctionSelected` 与公开的候选类型 `FunctionCandidate`；地址不在任何函数里沿用已有的 `noFunction(address:)`，几个文件同一地址沿用 `ambiguousFunction` | 两个请求的失败 | 7、8 |
| `Sources/Executables/swift-section/Models/CommandLineSupport.swift` · `CommandLineErrorTranslation` | 修改 | 新 case 中属于用法错误的（`imageRequired`、`ambiguousFunctionName`）译成 `ValidationError`，退出码 64 | 用法错误保持 `ValidationError`（本库约定） | 7、8 |
| `Sources/Executables/swift-section/Commands/FunctionsCommand.swift`、`DisassembleCommand.swift` | 新增 | flag、`validate()`、`makeRequest()` | CLI 只是包装 | 7、8 |
| `Sources/Executables/swift-section/SwiftSectionCommand.swift` | 修改 | 注册两个子命令 | — | 7、8 |
| `Tests/SwiftSectionKitTests/FunctionsRequestTests.swift`、`DisassembleRequestTests.swift` | 新增 | 宿主 cache 与编译 fixture 上的端到端 | 验收 | 7、8 |
| `Tests/SwiftSectionCommandTests/DisassemblyCommandTests.swift` | 新增 | flag 到请求的映射、组合校验 | 验收 | 7、8 |
| `AgentPlugins/swift-section/skills/swift-section-cli/SKILL.md`、`references/disassembly.md` | 修改 / 新增 | 触发词、版本门槛、选择表、索引；新 reference 写用法、输出读法、易错点 | CLI 改动同批更新 skill（本库约定） | 9 |
| `Documentations/Internal/Modules/CrossReferenceAnalysis.md`、`Modules/SwiftSectionKit.md`、`AGENTS.md`、`Documentations/README.md`、`Documentations/Glossary.md` | 修改 | 新入口、新模块、新术语 | 文档与代码同批 | 9 |
| `RuntimeViewer:RuntimeViewerCore/Sources/RuntimeViewerCrossReferences/Analysis/CrossReferenceQuery.swift` | 修改 | 函数清单与反汇编的查询 | 引擎侧调用本库 | 10 |
| `RuntimeViewer:RuntimeViewerCore/Sources/RuntimeViewerCrossReferences/`（`RuntimeEngine+CrossReferences.swift`、`RuntimeCrossReferences+CommandNames.swift`、`+Commands.swift`、`RuntimeCrossReferences.swift`、新 Row 模型） | 修改 / 新增 | 引擎命令 `functions` / `disassemble` 及其注册、行模型 | 进程间调用 | 10 |
| `RuntimeViewer:RuntimeViewerCommandLine/Sources/RuntimeViewerCommandLineInterface/`（`Subcommands.swift`、`RuntimeViewerCommandLineTool.swift`、`Model/Command.swift`、`Execution/CommandExecutor.swift`、`Rendering/TextRenderer.swift`、`Rendering/JSONRenderer.swift`、`Protocol/WireMessage.swift`） | 修改 | 两个子命令；新增命令 case 让旧对端解不了时把线协议版本升到 4 | CLI 入口 | 10 |
| `RuntimeViewer:RuntimeViewerMCP/Sources/RuntimeViewerMCPBridge/MCPBridgeServer.swift`、`MCPBridgeProtocol.swift` | 修改 | `@MCPTool` 的 `functions` / `disassemble` 与响应类型 | MCP 入口 | 11 |
| `RuntimeViewer:` 测试（`MCPCrossReferenceToolTests`、`MCPBridgeProtocolCodableTests`、`CrossReferenceCommandTests`、`ProtocolCodingTests`、`CrossReferenceWireFormatTests`） | 修改 | 新命令与工具的用例 | 验收 | 10、11 |
| `RuntimeViewer:Documentations/Guides/CommandLineInterface.md`、`AgentPlugins/runtime-viewer/skills/runtime-viewer-cli/SKILL.md` | 修改 | 新命令与工具的用法 | 文档同批 | 10、11 |
| `Scripts/AnnotatedDisassemblyMeasurement/` | 新增 | 样本清单、标准答案的生成与计数脚本（写完先给用户看，再跑） | 第 7 阶段的依据可复跑 | 13 |
| `Documentations/Visions/ReverseEngineeringWithoutIDA.md` | 修改 | 测量结果写进「我们选的方向」第 1 条，「待确认」划掉一项；相关提案表的状态 | 愿景是活文档 | 13 |

## 架构图

改了什么（模块与依赖）：

```text
swift-capstone
    Capstone
  + Tests/CapstoneTests/OtoolAgreement          (opt-in, compares with `otool -tV`)

MachOKitExtensions
    ARM64InstructionDecoding
    MachOAddressResolution
    MachOCodeReferences  (ImageFunctionTable, RegisterFile, CodeImageSet.place)
  + MachODisassembly ──────────► MachOCodeReferences
        │                  + ──► Capstone (swift-capstone, AARCH64 trait)
        ├── FunctionDisassembler   (decode one function, .long for data)
        ├── OperandAddressTracking (RegisterFile: adrp+add/ldr, literal, branch)
        └── DecodedInstruction / OperandAddress (+ AddressPlace)

MachOObjCSection
    ObjCCodeReferences   (unchanged)

MachOSwiftSection
    CrossReferenceAnalysis ────► MachOCodeReferences, ObjCCodeReferences
                         + ────► MachODisassembly
      + disassembly(of:) -> FunctionDisassembly
      + FunctionDisassembly.annotatedText(swiftSymbols:)
      + unnamedFunctionContexts(inImageAt:)
    SwiftSectionKit
      + FunctionsRequest, DisassembleRequest
    swift-section
      + functions, disassemble

RuntimeViewer
    RuntimeViewerCrossReferences   + functions / disassemble engine commands
    runtime-viewer-cli             + functions / disassemble subcommands
    RuntimeViewerMCPBridge         + Functions / Disassemble tools
```

一次 `disassemble` 的数据流：

```text
swift-section disassemble --name '-[NSCache init]' --dyld-shared-cache <cache> --in-image Foundation
└─ DisassembleRequest.run(output:)
   ├─ CrossReferenceInput.makeAnalyzer()              -> CrossReferenceAnalyzer(dyldCache:)
   ├─ resolve the selector
   │    --function <address> -> symbolication(of:inImageAt:) -> function(containing:)
   │    --name <name>        -> functions(inImageAt:) where name or demangled name matches
   ├─ analyzer.disassembly(of: function)
   │    ├─ FunctionDisassembler.instructions(ofFunctionAt:in:)          [MachODisassembly]
   │    │    ├─ Disassembler<AArch64>.forEachInstruction   -> mnemonic, operand text, operands
   │    │    ├─ OperandAddressTracking (RegisterFile)      -> OperandAddress (address, role)
   │    │    └─ CodeImageSet.place(ofUnslid:)              -> function / stub / slot / string / data
   │    ├─ references(madeBy: function)                    -> selectors, classes, Swift types, ivars
   │    ├─ join by instruction address
   │    └─ symbolication + four-source naming of every target function
   └─ FunctionDisassembly.annotatedText(swiftSymbols: .demangled) -> product channel
```

一次 `functions` 的数据流：

```text
swift-section functions --dyld-shared-cache <cache> --in-image Foundation --unnamed-only
└─ FunctionsRequest.run(output:)
   ├─ analyzer.functions(inImageAt:)                 -> [CodeFunction] (names from 4 sources)
   ├─ analyzer.unnamedFunctionContexts(inImageAt:)   (only when an unnamed function is printed)
   │    └─ scan with a temporary function table, keeping .function(location) keys of unnamed functions -> callers, address takers
   └─ rows: address, size, name source, name or context
```

## 详细设计

### MachOKitExtensions：`MachODisassembly`

```swift
@_spi(Internals) import MachOCodeReferences
internal import Capstone

@_spi(Internals)
public struct DecodedInstruction: Sendable {
    public let address: UInt64
    public let word: UInt32
    /// Capstone's mnemonic, or `.long` for a word in a data-in-code range or one Capstone cannot decode.
    public let mnemonic: String
    /// Capstone's operand text, unchanged.
    public let operandText: String
    public let isData: Bool
    public let operandAddress: OperandAddress?
}

@_spi(Internals)
public struct OperandAddress: Sendable {
    public enum Role: Sendable, Hashable {
        /// `b`, `b.cond`, `cbz`, `cbnz`, `tbz`, `tbnz`.
        case branchTarget
        /// `bl`.
        case callTarget
        /// `adr`, or `adrp` completed by `add`.
        case materialized
        /// A load from an address `adrp` built: the slot or variable read.
        case load
        /// A store to an address `adrp` built: the variable written.
        case store
        /// `ldr` (literal).
        case literalLoad
    }

    public let address: UInt64
    public let role: Role
    public let place: AddressPlace
}

@_spi(Internals)
public struct FunctionDisassembler {
    /// `slotSectionNames` is handed to `CodeImageSet.place(ofUnslid:inImageAt:slotSectionNames:)`:
    /// the language layers' slot sections (`__objc_classrefs`, …) the core does not name.
    public init(images: CodeImageSet, slotSectionNames: Set<String> = [])

    /// The instructions of the function that starts at `start`, through the
    /// table's end of that function.
    public func instructions(
        ofFunctionAt start: UInt64,
        in table: ImageFunctionTable
    ) throws -> [DecodedInstruction]
}
```

- **解码选项**：`Disassembler<AArch64>(mode: .appleProprietary, details: true, skipData: true)`，每次调用新建（它是 `~Copyable`、非 `Sendable`）。地址传未滑动的虚拟地址，`adrp` / `bl` 的操作数按它算（`CapstoneThunkDecoder.swift:107-109` 的同一约定）。
- **数据**：`table.isInDataInCode(_:)` 为真的字直接印 `.long 0x…`（`DecodedInstruction.dataMnemonic`，操作数是八位小写十六进制，与 `otool` 一致），不交给 Capstone；Capstone 认不出的字（`isIllegal` 或被 `skipData` 跳过）也印 `.long`，`isData = true`——`otool` 会把 `isIllegal` 的字印成指令，这一点与它不同。data-in-code 范围之外的连续字一次解完；Capstone 中途停下时，剩下的字补成 `.long`。cache 镜像的 `LC_DATA_IN_CODE` 是空的，这一点照旧（`Documentations/Internal/Modules/CrossReferenceAnalysis.md:119`）。
- **失败**：`FunctionDisassemblyError`（`@_spi(Internals)`）有四种：起点不是函数起点（`noFunctionStart`）、读不到函数的字（`unreadableInstructions`）、Capstone 构造失败（`decoderUnavailable`，Capstone 的错误只转成文字，不把它的类型露在接口上）、函数表不出自本镜像集（`functionTableOfAnotherImageSet`，按路径、header 地址与 slide 核对，自审第 2 轮加；门面把它映射成 `noFunctionStart`）。起点在函数表的 `starts` 上二分查找，起点低于 `__text` 的（可执行文件的 `__mh_execute_header`）照样解码，`__text` 末尾之后的起点解出空数组（自审第 1 轮改定）。
- **`Sendable`，不是 `Hashable`**：`DecodedInstruction` 与 `OperandAddress` 带着 `AddressPlace`，后者含元组，做不成 `Hashable`。
- **地址操作数的规则**与 `ReferenceScanner` 一致：`adrp` 只记页、不出 `OperandAddress`；`add xD, xN, #imm` 在 `xN` 是已知页时补全为 `.materialized`；载入（`ldr*` / `ldur*` / `ldp` / `ldpsw` / `ldnp` / `ldraa` / `ldrab` 与 acquire、exclusive 系列）的基址是已知地址、没有 index 时出 `.load`，写入（`str*` / `stur*` / `stp` / `stnp` / `stlr*` / `stlur*` 与 exclusive 系列）同样出 `.store`——地址是基址加位移，post-index 用基址本身，SVE 排除，既读又写的原子指令（`ldadd`、`swp`、`cas`）两者都不算；没有 base 的 `mem` 操作数（字面量 `ldr`）出 `.literalLoad`；`adr` 直接 `.materialized`；分支与调用取 Capstone 算好的目标。`bl` 之后按 `RegisterFile.clobberCallerSavedRegisters` 作废，向前分支的快照与汇合规则沿用 `RegisterFile`。**`adrp` 那一行不带地址操作数**，补全它的那一行才带，与扫描器把引用记在 `add` 上一致。
- **落点**：先在本镜像里查（`inImageAt:` 本镜像）；是 `.unmapped`、且函数所在镜像属于 dyld shared cache 时，再在全集里查——cache 镜像要能落到别的镜像和镜像之间的 trampoline。独立文件（以及进程里不在 cache 中的镜像）各有各的未滑动地址空间、互相重叠，不回退（自审第 1 轮改定）。同一次调用内按地址缓存。
- **分支状态的规则是从扫描器复制来的**：向前分支的快照与汇合、循环头、无条件转移之后作废，在 `ReferenceScanner` 里是 `private` 的。`OperandAddressTracking` 照原样复制一份（注释注明出处），没有动扫描器的热路径；两份的一致由第 4 步的 `DisassemblyScanAgreementTests` 守住，改扫描器的这几条规则时要同步改它。
- **为什么不复用扫描器的回调**：扫描器在热路径上，只认少数指令、会提前丢掉没人认领的地址（`ReferenceScanner.swift:383-394`）；反汇编每条指令都要一个结果，而且一次只解一个函数，单独走一遍更简单，也不拖慢整 cache 扫描。两边规则一致由步骤 4 的对拍守住。

### 本库：门面的公开面

```swift
public struct FunctionDisassembly: Sendable {
    public let function: CodeFunction
    public let imagePath: String
    public let instructions: [DisassembledInstruction]
    /// Every function a stub, a slot or a `.function` reference of this function leads to,
    /// named the way ``CrossReferenceAnalyzer/functions(inImageAt:)`` names it.
    public let referencedFunctions: [CodeLocation: CodeFunction]
    /// The type keys of every Swift type this function references, for printing them.
    public let referencedSwiftTypeKeys: [CodeReferenceTarget: [String]]
}

public struct DisassembledInstruction: Sendable {
    public let address: UInt64
    public let word: UInt32
    public let mnemonic: String
    /// Capstone's operand text, unchanged; ``FunctionDisassembly/annotatedText(swiftSymbols:)``
    /// replaces a branch target in it.
    public let operandText: String
    public let operandAddress: OperandAddress?
    /// What the cross-reference scan recorded at this instruction, in scan order.
    public let references: [CodeReference]
}

public struct OperandAddress: Sendable {
    public enum Role: Sendable, Hashable {
        case branchTarget
        case callTarget
        case materialized
        case load
        case store
        case literalLoad
    }

    public let address: UInt64
    public let role: Role
    public let symbolication: AddressSymbolication
    /// The function a branch, a call or a materialized address lands in, named
    /// the way ``CrossReferenceAnalyzer/functions(inImageAt:)`` names it.
    public let function: CodeFunction?
}

public enum SwiftSymbolSpelling: Sendable, Hashable {
    /// `Calculator.Engine.reset()`: demangled with `DemangleOptions.simplified`, module names shown, `Swift.` left out.
    case demangled
    /// `$s10Calculator6EngineC5resetyyF`, as the symbol table spells it.
    case mangled
}

extension FunctionDisassembly {
    /// An unnamed function's header carries `context`'s summary: `(no name; only called from …)`.
    public func annotatedText(swiftSymbols: SwiftSymbolSpelling = .demangled, context: UnnamedFunctionContext? = nil) -> String
}

public struct UnnamedFunctionContext: Sendable, Hashable {
    /// The functions that call or tail-call it, named, in address order.
    public let callers: [CodeFunction]
    /// The functions that build its address, named, in address order.
    public let addressTakers: [CodeFunction]

    /// `only called from -[NSCache initWithName:]`, `address taken in -[NSOperation start]`,
    /// `called from 3 functions: A, B, C`, `no caller found` — the phrase the function
    /// list, a disassembly's header and RuntimeViewer print.
    public func summary(swiftSymbols: SwiftSymbolSpelling = .demangled) -> String
}

extension CrossReferenceAnalyzer {
    public func disassembly(of function: CodeFunction) throws -> FunctionDisassembly
    public func unnamedFunctionContexts(inImageAt imageIndex: Int) -> [CodeLocation: UnnamedFunctionContext]
}
```

调用点（先写调用点再定声明，`apple-style-api-design`）：

```swift
let analyzer = try CrossReferenceAnalyzer(dyldCache: cache)
let function = analyzer.function(containing: location)!
let disassembly = try analyzer.disassembly(of: function)
print(disassembly.annotatedText())
print(disassembly.annotatedText(swiftSymbols: .mangled))

let contexts = analyzer.unnamedFunctionContexts(inImageAt: imageIndex)
for function in analyzer.functions(inImageAt: imageIndex) where function.name == nil {
    if let context = contexts[function.location], context.callers.count == 1 {
        // "only called from …"
    }
}
```

- 名字按角色：`disassembly(of:)` 是无副作用的名词短语（`distance(to:)` 的形状）；`annotatedText(swiftSymbols:)` 同理。`OperandAddress` 在两层同名：MachOKitExtensions 那个是 `@_spi(Internals)`，门面这个是公开的，带语言层的名字；门面不再导出前者。
- `disassembly(of:)` 抛 `CrossReferenceAnalyzer.DisassemblyError`，照 `FileAnalysisError` 的写法：可扩展的 `Code` 结构体（`noFunctionStart`、`unreadableInstructions`、`decoderUnavailable`），带出错的函数与描述。只在函数不是函数表里的起点、或读不到它的字节时抛；Capstone 解不出的字不抛错，印 `.long`。
- `OperandAddress.function` 只在 `.branchTarget`、`.callTarget`、`.materialized` 三种角色、且地址落在某个函数体内时有值；经桩到达的最终目标留在 `symbolication` 里。`DisassembledInstruction` 不公开 `isData`，数据字靠助记符 `.long` 区分。三个模型都有 `public init`，与 `CodeFunction`、`AddressSymbolication` 一致。
- 符号化复用同一套转换：`symbolication(of:inImageAt:)` 的内部拆出 `symbolication(of:at: AddressPlace)`，反汇编直接用 `MachODisassembly` 算好的落点；槽节名复用 `objectiveCSlotSectionNames`。
- `UnnamedFunctionContext` 存带名字的 `CodeFunction`，不依赖分析器就能印；每个无名函数都有条目，什么都没找到的是空上下文（摘要印 `no caller found`），有名函数没有条目。计算用一张临时函数表，只留指向无名函数的 `.function` 键（与 `references(to:inImageAt:)` 同一种做法），不建整镜像的引用表，也不让函数表留在分析器里。摘要：恰好一个调用者、没人取地址时 `only called from X`；也有人取地址时去掉 `only`，两部分用 `; ` 连接；多于 3 个只列前 3 个加 `, …`；没有名字的调用者印十六进制地址。显示名规则在内部类型 `DisplayNameSpeller` 里，文本与摘要共用。`disassembly(of:)` 不算上下文（要扫整个镜像），由调用方算好传给 `annotatedText(swiftSymbols:context:)`。
- `annotatedText` 是同步的。demangle 在调用者的线程上跑；`FunctionsRequest` / `DisassembleRequest` 把请求体包进 `LargeStackTaskExecution.run`（`ReferencesRequest` 原来并没有包，提案起初写错了），RuntimeViewer 的引擎命令照它现有的交叉引用命令处理。

### 注释式文本

形状（示意，地址与名字不是实测值）：

```text
-[NSCache initWithName:]  Foundation  0x18a2b3c000  212 bytes  (ObjC method table)
0x18a2b3c000  pacibsp
0x18a2b3c004  stp   x29, x30, [sp, #-0x10]!
0x18a2b3c010  adrp  x8, 0x1e5a10000
0x18a2b3c014  ldr   x0, [x8, #0x868]          ; class NSCache (GOT slot)
0x18a2b3c018  bl    0x1c3f80a40               ; _objc_allocWithZone
0x18a2b3c01c  adrp  x1, 0x1e5a51000
0x18a2b3c020  ldr   x1, [x1, #0x2f0]          ; selector "initWithName:"
0x18a2b3c024  bl    0x1c3f80a60               ; _objc_msgSend; -[NSCache initWithName:]
0x18a2b3c028  cbz   x0, 0x18a2b3c070
0x18a2b3c02c  adrp  x2, 0x1c3f80000
0x18a2b3c030  add   x2, x2, #0x1a0            ; @"com.apple.cache"
0x18a2b3c034  b     0x18a2b3d200              ; Foundation.CacheEngine.reset()
```

头一行是「显示名、镜像文件名、起点、`N bytes`、名字来源（`symbol` / `ObjC method table` / `Swift metadata`）」；模型分不出符号表与导出表，统一写 `symbol`。助记符补到 6 列，注释从第 32 列起，超长时只隔一格，多项用 `; ` 连接并去重。选择子桩（`__objc_stubs`、cache 共用的选择子桩）在注释里写成 `_objc_msgSend$<selector>`，与 `otool` 和链接器的叫法一致。无名函数的头一行：`0x18a2b3c134  Foundation  388 bytes  (no name; only called from -[NSCache initWithName:])`，或 `(no name; address taken in -[NSOperation start])`。

**跳转与调用的目标怎么注**（`operandAddress.role` 是 `.branchTarget` 或 `.callTarget` 时，操作数原文不动——Capstone 把目标印成不带 `#` 的地址——注释第一项写目标）：

| 目标落在 | 注释 |
|---|---|
| 本函数内 | 不注：它落到的那一行就以这个地址开头 |
| 另一个有名函数的起点 | 它的显示名 |
| 另一个有名函数的中间 | `显示名+0x10` |
| 桩、stub island、cache 共用桩 | 跟到底以后的目标的显示名；导入名照原样 |
| 无名函数 | 不注：操作数里的地址可以直接交给 `functions` / `refs --function` |
| 映射之外 | `unmapped` |

调用的正是某个 Swift 类型的元数据访问器（`$s<类型>Ma`）、扫描在那里只记了这一个类型时，`type <类型>` 不再重复——`type metadata accessor for <类型>` 已经说了；记了不止一个类型，或者调用的是运行时函数（`___swift_instantiateConcreteTypeFromMangledNameV2`）时照写。

**显示名**：`.symbol` 是 Swift 的 mangled 名（`$s` / `_$s` 开头）时用 `DemangleOptions.simplified.union([.displayModuleNames, .showAsyncResumePartial]).subtracting(.displayStdlibModule)` demangle——带模块名（`Calculator.Engine.reset()`），标准库省掉 `Swift.`（`Array.append(_:)`、`type Int`；`.simplified` 本身就带 `.displayStdlibModule`，只是关着模块名才看不出来），async 函数拆出的各段保留它是哪一段（`(1) suspend resume partial function for …`、`(2) await resume partial function for …`；`.simplified` 会去掉，各段就都印成函数本身的名字），失败就用原样；`.swiftMetadata` 同样 demangle；`.objectiveCMethod` 印 `±[类 selector]`；C 符号原样（带前导下划线，与 `otool` 一致）。`--mangled-names` / `.mangled` 时一律原样。

**行尾注释**（一条指令可以有多项，用 `; ` 隔开；引用优先于符号化，因为引用知道语言）：

| 来源 | 注释 |
|---|---|
| `.messageSend(selector:receiver:)` | `-[NSCache initWithName:]`；接收者不知道时 `-[? initWithName:]` |
| `.superMessageSend(selector:className:)` | `-[super initWithName:] above NSObject` |
| `.selector(…)`，或地址落在 `__objc_methname` | `selector "initWithName:"` |
| `.objectiveCClass(name:…)` | `class NSCache`，经槽读的加 `(GOT slot)` |
| `.swiftType(descriptor:)` / `.swiftTypeName` | `type Foundation.CacheEngine` |
| `.objectiveCInstanceVariable` | `ivar NSCache._name` |
| `.cString` / 落在 C 字符串段 | `"…"`，转义控制字符，超过 80 个字符截断加 `…` |
| `.constantString` | `@"…"`，同上 |
| `.function`（取地址） | `&-[NSOperation start]` |
| `.pointerSlot(kind, target:)` | `slot -> 目标` |
| `.symbol(name:offset:)` | `_kCFAllocatorDefault+0x8` |
| `.store` 角色的地址 | `store _gCounter+0x8`（写入的目标，符号化规则同上） |
| `.indirect(evidence)` | `indirect: <证据>` |

**JSON**（`--json`）：`{"function": {...}, "instructions": [{"address", "word", "mnemonic", "operands", "text", "operandAddress": {"address", "role", "meaning"}, "references": [...]}]}`，地址一律十六进制字符串、键排序，`references` 的形状与 `refs --json` 相同。字段名定下即是契约（0097 的约定）。

### `functions` 的输出

```text
0x18a2b3c000    212  objc     -[NSCache initWithName:]
0x18a2b3c0d4     96  symbol   _CFCacheCreate
0x18a2b3c134    388  -        (only called from -[NSCache initWithName:])
0x18a2b3c2b8     44  -        (address taken in -[NSOperation start])
```

- 列：地址、字节数、名字来源（`symbol` / `objc` / `swift` / `-`；门面的 `CodeFunction.Name` 分不出符号表与导出表，都写 `symbol`）、显示名或上下文；列出的镜像多于一个时，地址后加一列镜像文件名。显示名的公开入口是 `CodeFunction.Name.displayName(swiftSymbols:)`。请求的属性：`displayNameSubstring`（`--matching`，区分大小写，匹配实际印出的拼写，无名函数永远不匹配）、`listsOnlyUnnamedFunctions`（`--unnamed-only`）、`swiftSymbolSpelling`（`--mangled-names`）。JSON 顶层是 `query`、`input`、`isTruncated`、`functions`，每个函数是 `image`、`address`、`size`、`name`、`nameSource`、`displayName`、`context`（`summary`、`callers`、`addressTakers`，后两者的元素是 `{address, name, displayName}`，`name` 是原样拼写、`displayName` 是显示名，无名时都为 null——自审第 2 轮统一）。上下文只在要印无名函数时才算（要扫一遍整个镜像的引用）。
- `--matching` 按显示名做子串匹配；`--unnamed-only` 只列无名函数；`--limit` 截断时在诊断通道写一行 note，与 `refs` 一致。
- dyld shared cache 输入必须给 `--in-image`，否则报 `imageRequired`（几千个镜像的清单没有意义）；独立文件输入可以不给，列出全部文件。

### `disassemble` 的函数选择

- `--function <地址>`：任一落在函数内的地址都行，解析成所在函数（复用 `ReferencesRequest.function(at:imageName:)` 的逻辑，`ReferencesRequest.swift:472-492`）。
- `--name <名字>`：与函数的原样拼写或 demangle 后的显示名**完全相等**；cache 输入必须给 `--in-image`。一个名字对上多个函数时报 `ambiguousFunctionName` 并列出候选地址。
- 两个 flag 都可重复，先输出全部 `--function`、再输出全部 `--name`（ArgumentParser 不保留两个 option 之间的相对顺序，`--help` 里写明），函数之间空一行。`--name` 用 `.unconditionalSingleValue` 解析，`-[NSOperation start]` 这种以 `-` 开头的值才不会被当成 option。名字匹配不比较折叠进来的同址名字；查的名字都以 `-[` / `+[` 开头时跳过 demangle。`ambiguousFunctionName` 的候选是 `{address, imagePath}`，一组文件里候选可能地址相同、文件不同。
- JSON 顶层固定为 `{query, input, functions: [{function, instructions}]}`，只有一个函数时也一样；`function` 的形状与 `functions` 子命令每一行相同；`word` 是八位十六进制字符串；`operands` 是 Capstone 原文，`text` 是文本输出里对应的那一行。共用的 JSON 片段收在 `CrossReferenceFormatting`（`nameSource`、`functionJSON`、`candidateList`，以及 `refs` 的引用 JSON 与 `symbolicate` 的 meaning），`refs`、`symbolicate`、`functions` 改用它们，输出不变。

### 测量（步骤 13）

- **样本**：约 40 个函数——AppKit 的 ObjC 方法 15 个、SwiftUI 的 Swift 函数 15 个、CoreFoundation 的 C 函数 5 个（都取自 `/Volumes/DyldSharedCaches` 下 macOS 27.2 的归档 cache）、ControlCenter（剥了符号的独立 app）5 个；短、中、长各占约三分之一，包括有 `@try` / `@catch`、多返回值、多参数这类愿景记过 Hex-Rays 会出错的形状。
- **对照**：我们的 `disassemble` 文本；同一构建 `.i64` 上 idalib MCP 的 `decompile`；独立 app 另加 `otool -tV`。
- **指标**：篇幅（字符数与行数；token 数用字符数除以 4 作近似，写明是近似）；「事实」的正误——每个函数的调用目标、selector、字符串、类引用，以 `refs --callees` 与 `otool -tV` 加人工核对为标准答案，数三类：命名正确、命名错误、缺失；另列 Hex-Rays 的结构性错误。
- **产物**：结果写进愿景「我们选的方向」第 1 条，「待确认」划掉这一项；脚本留在 `Scripts/AnnotatedDisassemblyMeasurement/` 以便复跑。

## 替代方案考量

- **全注释式（像 `otool -tV`，Capstone 原文一字不改）**：与 `otool` 最好对拍，但每条调用都多一串地址，篇幅最大。用户先选了混合式（2026-12-06），看过 Swift 函数后改选这一种（2026-12-07），即现行的「注释式文本」。
- **全替换式（像 IDA，`@PAGE` / `@PAGEOFF`）**：最短、最像 agent 熟悉的 IDA，但要自己重写内存操作数的文本，脱离了 Capstone 的原文，对拍也就失去意义。否。
- **给 Capstone 的 C 层加符号化回调（fork 上改）**：AArch64 的 `tryAddingSymbolicOperand` 在上游就被注释掉了，fork 上恢复它要长期背着与上游的差异；而混合式只需要换掉分支操作数末尾的一个立即数，在 Swift 层做就够；改定的注释式连这一步也不要。否。愿景第 2 条写的「提供把地址操作数换成名字的符号化接口」因此不在 swift-capstone 里做，改由 `annotatedText` 承担，落地时把这一点写回愿景。
- **把反汇编层先放在本库，量过再搬**（0097 的做法）：愿景第 6 条后来定下「不依赖 Swift 元数据的新通用代码直接写进 MachOKitExtensions」，先放本库只会多一次搬家。代价是 MachOKitExtensions 新依赖 swift-capstone（见「影响」）。否。
- **用手写解码器出文本**：它只认交叉引用用得到的十几种指令形态，出不了完整文本；愿景第 2 条定了文本用 Capstone。否。
- **读 unwind info 补边界**：实测没有多出任何函数起点。否。
- **按启发式标出 `.cold` 与 block**：`.cold` 去掉符号后和只有一个调用者的普通函数分不开；block 要读数据段里的 literal 才能确认（第 3 阶段）。只报调用者与取地址者，判断留给读者。否。
- **无名函数用 `sub_XXXX` 起名（IDA 的习惯）**：十六进制地址本身就能直接交给 `functions` / `refs`，多一个前缀没有信息量。否。
- **`disassemble` 支持整个镜像**：第 5 阶段（构建间逐函数比较）才需要，届时再定输出形状。否。

## 影响

### 源码兼容性（source compatibility）

**纯新增。** 本库新增公开类型与方法（`FunctionDisassembly`、`DisassembledInstruction`、`OperandAddress`、`SwiftSymbolSpelling`、`UnnamedFunctionContext`、`CrossReferenceAnalyzer.disassembly(of:)`、`unnamedFunctionContexts(inImageAt:)`、`FunctionsRequest`、`DisassembleRequest`）和两个子命令，不改任何现有签名。现有输出有三处变化，都是修正：`symbolicate`（以及 RuntimeViewer 的 symbolicate）对 cache 里 libobjc `__OBJC_RO` 中的 selector 字符串报 C 字符串，不再报远处符号加巨大偏移；槽里的数据符号报 `.importedSymbol(name:)`，不再是 `.unrecognized`；`symbolicate`、`functions`、`disassemble` 的镜像找不到时，错误提示不再提它们没有的 `--function-image`。MachOKitExtensions 新增一个 product，现有 product 不变；`nearestSymbol(toUnslid:inImageAt:)` 改为只取地址所在节里的符号（符号表条目按 `n_sect` 判断所属的节）。

`CrossReferenceRequestError` 新增五个 case（`functionNameNotFound`、`ambiguousFunctionName`、`imageRequired`、`limitNotPositive`、`noFunctionSelected`），另有公开的候选类型 `FunctionCandidate`：它是公开的 enum，下游若对它做了不带 `default` 的穷举 `switch` 会编不过。本库唯一的使用点 `CommandLineErrorTranslation`（`Sources/Executables/swift-section/Models/CommandLineSupport.swift:125-130`）是按个别 case 匹配的，不受影响；RuntimeViewer 的代码不 import SwiftSectionKit（只在 `Tuist.swift` 的产品清单里列出）。

### ABI 兼容性（条件项）

不适用 —— 本库以 SPM 源码分发，使用方每次重新编译。

### 下游影响

- **本仓库**：`CrossReferenceAnalysis` 多依赖 `MachODisassembly`，因而间接链接 Capstone；`SwiftThunkAnalysis` 已经链接它，`swift-section` 的体积与构建时间基本不变。Tuist 工作区（`Tuist/Package.swift` 已为 Capstone 设好编译条件）要确认新 product 映射得上，第 12 步用 `TuistScript.sh build` 验证（原定第 9 步，见决策日志）。
- **MachOKitExtensions 的所有使用方**（MachOObjCSection、MachOKitUI、RuntimeViewer、本库）：解析依赖图时多出 swift-capstone 与 capstone 两个包，只有用到 `MachODisassembly` 的才会编译它们。MachOObjCSection 的 `Package.resolved` 会多两项。
- **RuntimeViewer**：新增两个引擎命令、两个 CLI 子命令、两个 MCP 工具；线协议版本预计升到 4；钉住新的 MachOSwiftSection 版本。

### 文档与示例

- 本库：`Documentations/Internal/Modules/CrossReferenceAnalysis.md`（反汇编与无名函数上下文一节、已知局限）、`Modules/SwiftSectionKit.md`（两个请求）、`AGENTS.md`（`CrossReferenceAnalysis` 一条提到反汇编；Mach-O 基础设施一节加 `MachODisassembly`）、`Documentations/README.md`、`Documentations/Glossary.md`（「注解反汇编」「注释式注解」「无名函数上下文」）、agent 插件 skill、愿景。
- MachOKitExtensions：`Documentations/Internal/MachODisassembly.md`。
- swift-capstone：`Documentations/Internal/OtoolAgreement.md`。
- RuntimeViewer：`Documentations/Guides/CommandLineInterface.md`、`runtime-viewer-cli` skill。

## API 演进与废弃策略

- 没有被替代的旧 API。
- 发布前要想清楚的不可逆项：`OperandAddress.Role` 与 `SwiftSymbolSpelling` 是公开 enum，加 case 会破坏下游的穷举 `switch`。`Role` 列全了反汇编里会算出地址的全部形态（第 3 步补上了写入 `.store`），`SwiftSymbolSpelling` 只有两种拼写，判断为封闭集合；将来若要加，按破坏性变更处理。
- JSON 字段名是契约，定下后改名按破坏性变更处理（与 0097 相同）。
- 版本号：本库新增功能，随下一个 minor 发布；MachOKitExtensions 升 minor（3.5.0 已经被别的改动用掉，落地时发的是 3.6.0）；swift-capstone 只加测试时不发版，修了 capstone fork 时按它的版本规则发补丁。

## 落地步骤

1. **swift-capstone 与 `otool -tV` 整镜像对拍** —— 改动地图 swift-capstone 三行、capstone fork 一行
   - 依赖：无
   - 行为：`OtoolAgreementTests.decodesEverySampleLikeOtool`（样本：Finder、ControlCenter、Calculator 的 `arm64e` 与 `arm64e.x1` 切片，Xcode 的 `DVTFoundation` arm64 切片）；`OtoolAgreementTests.addressOperandsAgreeEverywhere`（分支目标、`adrp` / `adr` 的页、字面量地址逐条相等）；差异按类别汇总（助记符不同、操作数不同、Capstone 解不出、`otool` 解不出）
   - 验收：`CAPSTONE_OTOOL_AGREEMENT=1 swift test --filter OtoolAgreementTests` 退出码 0 → 报告里地址操作数差异为 0，其余差异有类别与计数；修了 fork 的，每处有对应的 MC 测试
   - 证据（已完成，2026-12-06，Ultra，主会话复跑）：`CAPSTONE_OTOOL_AGREEMENT=1 queued-build swift test --scratch-path /Volumes/DerivedData/Agents.noindex/claude/SwiftPM/swift-capstone-FunctionCatalog --filter OtoolAgreementTests` → 退出码 0，`Test run with 2 tests in 1 suite passed after 55.377 seconds`；八个样本（Finder、ControlCenter、Calculator 的 `arm64e` 与 `arm64e.x1`，`DVTFoundation` arm64，`/usr/lib/dyld` arm64e）共 9,304,376 个字、2,481,810 个地址操作数，每个样本 `Address differences: 0`、`Unexplained: 0`，`capstoneCouldNotDecode` 为 0；不设变量的全量 `swift test` 退出码 0，对拍套件 skipped。没有改 capstone fork。规整规则 8 条与差异类别写在 swift-capstone 的 `Documentations/Internal/OtoolAgreement.md`
2. **`MachODisassembly` 骨架：解码一个函数** —— MachOKitExtensions 的 `Package.swift`、`FunctionDisassembler`、`DecodedInstruction`、测试、`SourceScanTests`
   - 依赖：无（与步骤 1 可并行）
   - 行为：`FunctionDisassemblerTests.decodesEveryInstructionOfAFixtureFunction`；`.dataInCodeWordsPrintAsLong`；`.undecodableWordsPrintAsLongAndDecodingContinues`；`.appleProprietaryInstructionsDecode`；`SourceScanTests` 覆盖新模块
   - 验收：MachOKitExtensions 里 `swift test --filter MachODisassemblyTests` 退出码 0；对编译 fixture 的一个函数，助记符序列与 `otool -tv` 逐条相同
   - 证据（已完成，2026-12-06，Ultra，主会话复跑）：`queued-build swift test --scratch-path /Volumes/DerivedData/Agents.noindex/claude/SwiftPM/MachOKitExtensions-FunctionCatalog --filter MachODisassemblyTests` → 退出码 0，`Test run with 5 tests in 1 suite passed`；`--filter MachOCodeReferencesTests`（含扫到新模块的 `SourceScanTests`）→ 退出码 0，`Test run with 24 tests in 9 suites passed`。实现者先放返回空数组的桩，5 条全红，再换真实实现。fixture 函数 `_compiledFunction` 的 25 条助记符（`stp stp stp add cmp b.lt … ldp ldp ldp ret`）与 `otool -tv` 逐条相等。另加 `anAddressThatStartsNoFunctionIsRefused`。AMX 编码只验了 Capstone 一侧：Xcode 27.2 的 `otool` 与 `llvm-objdump`（`apple-m1`、`apple-m4`）都印成 `.long` / `<unknown>`
3. **地址操作数与地址落点** —— `OperandAddressTracking`、`OperandAddress`、`RegisterFile`（如需）、测试
   - 依赖：步骤 2
   - 行为：`OperandAddressTrackingTests.adrpCompletedByAddIsMaterialized`；`.adrpCompletedByLoadIsALoadFromTheSlot`；`.literalLoadsCarryTheirAddress`；`.callsAndBranchesCarryCapstonesTarget`；`.callsClobberCallerSavedRegisters`；`.everyAddressHasAPlace`（函数、桩及去向、槽、字符串、数据）
   - 验收：同上命令退出码 0；本机 cache 门控用例：在 `CoreFoundation` 里抽 100 个函数，每条 `bl` 的地址操作数都有 `place`，且不是 `.unmapped`
   - 证据（已完成，2026-12-06，Ultra，主会话复跑）：`queued-build swift test --scratch-path /Volumes/DerivedData/Agents.noindex/claude/SwiftPM/MachOKitExtensions-FunctionCatalog --filter MachODisassemblyTests` → 退出码 0，`Test run with 15 tests in 3 suites passed`（含本机 cache 门控的 `OperandAddressCacheTests.everyCallInASampleOfCoreFoundationLandsSomewhereMapped`：从函数表起每隔 count/100 个取一个，每条 `bl` 都是 `.callTarget`、落点都不是 `.unmapped`）；`--filter MachOCodeReferencesTests` → 退出码 0，`Test run with 24 tests in 9 suites passed`。实现前 9 条新测试全红（`failed … with 16 issues`）；追加的 `.store` 实现前 `storesThroughAKnownAddressCarryIt` 单独红。另加 `aMergePointKeepsOnlyWhatEveryPathAgreesOn`、`aLanguageLayersSlotSectionsReadAsSlots`、`storesThroughAKnownAddressCarryIt`
4. **门面 `disassembly(of:)`** —— 本库 `Package.swift`、`FunctionDisassembly.swift`、`CrossReferenceAnalyzer+Disassembly.swift`、`DisassemblyTests`、`DisassemblyScanAgreementTests`
   - 依赖：步骤 3
   - 行为：`DisassemblyTests.referencesAreAttachedToTheirInstructions`；`.targetFunctionsAreNamedFromFourSources`；`.unmappedFunctionThrows`；`DisassemblyScanAgreementTests.everyReferenceLiesOnADecodedInstruction`；`.directCallTargetsAgreeWithTheScan`
   - 验收：`USING_LOCAL_DEPENDENCIES=1 swift test --filter CrossReferenceAnalysisTests --skip IntegrationTests` 退出码 0；对拍用例在本机 cache 的 AppKit 抽 400 个函数，两项都是 100%
   - 证据（已完成，2026-12-06，Ultra）：实际命令按决策日志改为远端依赖加 edit：`QUEUED_BUILD_NO_SLOT=1 queued-build swift test --scratch-path /Volumes/DerivedData/Agents.noindex/claude/SwiftPM/MachOSwiftSection-FunctionCatalog --filter CrossReferenceAnalysisTests --skip IntegrationTests` → 退出码 0，`Test run with 148 tests in 38 suites passed after 814.666 seconds`（实现者跑）；主会话复跑两个新套件 `--filter 'DisassemblyTests|DisassemblyScanAgreementTests'` → 退出码 0，`Test run with 5 tests in 2 suites passed after 23.203 seconds`。实现前 5 条全红（`failed … with 10 issues`）。对拍在本机 AppKit 抽约 400 个函数，两项反例都是 0；其中直接调用 356 条，目标全部一致。四个命名来源都在实测里出现（例如 Matter 的 `-[MTRDelegateManager initWithOwner:]`、SiriAppIntents 的 Swift 元数据访问器）
5. **混合式文本** —— `AnnotatedDisassemblyText.swift`、`AnnotatedDisassemblyTextTests`（2026-12-07 改为注释式，见决策日志；下面的验收记录的是当时的写法）
   - 依赖：步骤 4
   - 行为：`AnnotatedDisassemblyTextTests.callTargetsAreReplacedByNames`；`.branchesInsideTheFunctionPrintAsOffsets`；`.unnamedTargetsKeepTheirAddress`；`.stubsPrintTheirFinalTarget`；`.messageSendsAreCommentedWithTheMethod`；`.stringsAreQuotedAndTruncated`；`.swiftNamesAreDemangledUnlessMangledIsAsked`；`.operandTextThatDoesNotEndWithTheTargetIsLeftAlone`
   - 验收：同上命令退出码 0；编译 fixture 上一个已知函数的完整文本与期望逐字相同
   - 证据（已完成，2026-12-06，Ultra）：`QUEUED_BUILD_NO_SLOT=1 queued-build swift test --scratch-path /Volumes/DerivedData/Agents.noindex/claude/SwiftPM/MachOSwiftSection-FunctionCatalog --filter AnnotatedDisassemblyTextTests --skip IntegrationTests` → 退出码 0，`Test run with 10 tests in 1 suite passed`（主会话复跑）；实现前 9 条全红（`failed … with 10 issues`）；全目标 `--filter CrossReferenceAnalysisTests` → 退出码 0，`Test run with 158 tests in 39 suites passed after 771.309 seconds`（实现者跑，含源码守卫）。fixture 函数 `_annotatedCaller` 的整段文本逐字相等，实现者另用 `otool -tV -p _annotatedCaller` 核对过指令与 `b.lt` 落在 `+0x34`。另加 `otherAddressesAreCommented` 覆盖注释表其余各行
6. **无名函数的上下文** —— `CrossReferenceAnalyzer+FunctionContexts.swift`、`UnnamedFunctionContextTests`
   - 依赖：步骤 4
   - 行为：`UnnamedFunctionContextTests.aStaticFunctionWithOneCallerNamesIt`（剥了符号的 C fixture，`-O`、`noinline`）；`.aCallbackNamesTheFunctionTakingItsAddress`；`.aStackBlockInvokeNamesTheFunctionBuildingTheBlock`；`.namedFunctionsAreLeftOut`
   - 验收：同上命令退出码 0；对 Xcode 的 `DVTFoundation` 先剥符号再查，`.cold` 函数里「唯一调用者等于名字前缀」的比例与小实验的 94% 相差不超过 2 个百分点
   - 证据（已完成，2026-12-06，Ultra，主会话复跑）：`--filter 'UnnamedFunctionContextTests|AnnotatedDisassemblyTextTests|DisassemblyTests'` → 退出码 0，`Test run with 24 tests in 3 suites passed`；`CROSS_REFERENCE_COLD_CALLER_INPUT=…/DVTFoundation … --filter ColdFunctionCallerMeasurementTests` → 退出码 0，`DVTFoundation: 2656 of 2807 .cold functions (94.6%) have exactly one caller, the function their name was split from; 13062 unnamed functions in the stripped copy`（剥符号用 `CompiledFixtureCopies.strippedCopy`，即 `strip -x`）；全目标 `--filter CrossReferenceAnalysisTests` → 退出码 0，`Test run with 170 tests in 41 suites passed after 786.781 seconds`（实现者跑）。实现前新测试全红（21 条里 16 个问题）

6A. **cache 里 selector 字符串与数据槽的符号化**（2026-12-06 插入）—— 改动地图「6A」行
   - 依赖：步骤 5
   - 行为：`SymbolicationTests.aSelectorStringACacheLoadWasRewrittenIntoIsASelector`（本机 cache：Foundation `-[NSOperation start]` 里给 `_NSMethodExceptionProem` 传 `_cmd` 的那条 `add x1` 的地址，符号化成 selector 字符串，不再是远处符号加大偏移）；`.aNearestSymbolOutsideTheAddressesSectionIsNotUsed`（最近的符号与地址不在同一个节时，不报 `symbol+offset`）；`.aSlotHoldingADataSymbolNamesIt`（GOT 槽里是 `___stack_chk_guard` 这类数据符号时，槽的目标带上名字）；`AnnotatedDisassemblyTextTests` 对这三种情况的期望
   - 验收：相关套件退出码 0；在本机 cache 上反汇编 `-[NSOperation start]`，`_cmd` 那一行注释是 `selector "start"`、读 `___stack_chk_guard` 槽的一行注释是 `slot -> ___stack_chk_guard`
   - 证据（已完成，2026-12-06，Ultra，主会话复跑）：MachOKitExtensions `--filter 'MachOCodeReferencesTests|MachODisassemblyTests'` → 退出码 0（`28 tests in 10 suites`、`15 tests in 3 suites`）；本库 `--filter 'SymbolicationTests|AnnotatedDisassemblyTextTests|CrossReferenceRequestTests'` → 退出码 0（`25 tests in 3 suites`、`11 tests in 1 suite`）；全目标 `CrossReferenceAnalysisTests` → 退出码 0，`175 tests in 41 suites passed after 796.545 seconds`（实现者跑）。本机 cache 的 `-[NSOperation start]`，进程内与 cache 文件两种读法文本逐字相同：`ldr x8, [x8, #0x7f0] ; slot -> ___stack_chk_guard`、`add x1, x8, #0x7d0 ; selector "start"`、`bl __NSMethodExceptionProem`；`swift-section symbolicate --uses-system-dyld-shared-cache 0x1f4d8e7d0` 给出 `libobjc.A.dylib  __OBJC_RO  C string "start"`（修前是 `__ZL14protoPrototype.2+0x62e2280`）。实现前新测试红（核心层 4 条里 3 条，门面层 5 条里 4 条）

C1. **检查点：门面在三种读法上都能用** —— 依赖：步骤 4、5、6、6A
   - 验收：一个临时可执行脚本（不提交）分别用进程内、归档 cache 文件（`/Volumes/DyldSharedCaches/macOS/27.2`）、独立文件（ControlCenter）各反汇编 20 个函数 → 每个函数里，`refs --callees` 报出的每个调用目标都在注释或替换后的名字里出现（100%）；三种读法对同一 cache 镜像的同一函数，文本逐字相同
   - 证据（已通过，2026-12-06，Ultra，主会话复跑）：验收写成按环境变量开关的测试 `AnnotatedDisassemblyCheckpointTests`（随分支提交，可复跑）：`CROSS_REFERENCE_DISASSEMBLY_CHECKPOINT=1 QUEUED_BUILD_NO_SLOT=1 queued-build swift test --scratch-path /Volumes/DerivedData/Agents.noindex/claude/SwiftPM/MachOSwiftSection-FunctionCatalog --filter AnnotatedDisassemblyCheckpointTests --skip IntegrationTests` → 退出码 0，`Test run with 3 tests in 1 suite passed after 5.217 seconds`。进程内 Foundation：20 个函数、176 次调用、176 次在该行被点名（8 次间接或其他不计入）；归档 27.2 cache 的 AppKit：20、141、141（1 次不计入）；独立文件 ControlCenter：20、141、141（19 次不计入）；Foundation 的 20 个函数（含 `-[NSOperation start]`）进程内与本机 cache 文件文本 20/20 逐字相同。「引用的目标在那一行被点名」与「`refs --callees` 报出的目标出现在文本里」等价，直接对门面的 `references(madeBy:)` 检查
7. **`FunctionsRequest` 与 `swift-section functions`** —— `FunctionsRequest.swift`、`CrossReferenceFormatting.swift`、`CrossReferenceRequestError`、`FunctionsCommand.swift`、`SwiftSectionCommand.swift`、两处测试
   - 依赖：步骤 6
   - 行为：`FunctionsRequestTests.listsAnImageInAddressOrder`；`.unnamedOnlyPrintsContexts`；`.matchingFiltersByDisplayName`；`.cacheInputWithoutImageIsRejected`；`.jsonAddressesAreHexStrings`；`DisassemblyCommandTests.functionsFlagsMapOntoTheRequest`
   - 验收：`swift test --filter SwiftSectionKitTests --skip IntegrationTests` 与 `--filter SwiftSectionCommandTests` 退出码 0；`swift run swift-section functions --uses-system-dyld-shared-cache --in-image Foundation --unnamed-only --limit 20` 输出 20 行，每行带上下文或注明没有调用者
   - 证据（已完成，2026-12-06，Ultra）：`SwiftSectionKitTests` → 退出码 0，`129 tests in 17 suites passed`；`SwiftSectionCommandTests` → 退出码 0，`137 tests in 16 suites passed`（实现者跑）；主会话复跑 `--filter 'FunctionsRequestTests|DisassemblyCommandTests|UnnamedFunctionContextTests'` → 退出码 0（9、4、11 条）。CLI：`QUEUED_BUILD_NO_SLOT=1 queued-build swift run --scratch-path … swift-section functions --uses-system-dyld-shared-cache --in-image Foundation --unnamed-only --limit 20` → 退出码 0，20 行都带上下文（如 `0x180bcf260     76  -        (address taken in ___NSMapTableCallback)`），诊断通道 `2279 functions in 1 of 1 image, the first 20 of 2279 reported`；去掉 `--in-image` → 退出码 64。实现前新测试红（`FunctionsRequestTests` 19 个问题）
8. **`DisassembleRequest` 与 `swift-section disassemble`** —— `DisassembleRequest.swift`、`FunctionSelector`、`DisassembleCommand.swift`、两处测试
   - 依赖：步骤 5
   - 行为：`DisassembleRequestTests.anAddressInsideAFunctionSelectsIt`；`.aNameSelectsByExactOrDemangledSpelling`；`.anAmbiguousNameListsTheCandidates`；`.severalFunctionsPrintInOrder`；`.jsonCarriesInstructionsAndReferences`；`DisassemblyCommandTests.disassembleFlagsMapOntoTheRequest`
   - 验收：同上两条命令退出码 0；`swift run swift-section disassemble --uses-system-dyld-shared-cache --in-image Foundation --name '-[NSCache init]'` 印出混合式文本，调用行是名字而不是地址
   - 证据（已完成，2026-12-06，Ultra）：`SwiftSectionKitTests` → 退出码 0，`139 tests in 18 suites passed`；`SwiftSectionCommandTests` → 退出码 0，`142 tests in 16 suites passed`（实现者跑）；主会话复跑 `--filter 'DisassembleRequestTests|DisassemblyCommandTests|FunctionsRequestTests|CrossReferenceRequestTests'` → 退出码 0（30 条、9 条）。Foundation 里没有 `-[NSCache init]`，验收改用 `-[NSOperation start]`：`swift-section disassemble --uses-system-dyld-shared-cache --in-image Foundation --name '-[NSOperation start]'` → 退出码 0，337 行，头一行 `-[NSOperation start]  Foundation  0x180bff334  1344 bytes  (symbol)`，调用行如 `bl    _objc_msgSend$isReady     ; -[NSOperation isReady]`、`bl    __NSMethodExceptionProem`，`add x1, x8, #0x7d0 ; selector "start"`、`ldr x8, [x8, #0x7f0] ; slot -> ___stack_chk_guard`。`--function` 落在函数中间、无名函数（头一行 `(no name; only called from Foundation.BundleCache.State.bundle(at:mode:options:filteredInfoKeyPaths:))`）、`--json` 都退出码 0；`--name` 不给 `--in-image` → 64；名字找不到 → 1。实现前 `DisassembleRequestTests` 10 条里 9 条红
9. **文档与 agent skill** —— `SKILL.md`、`references/disassembly.md`、模块文档、`AGENTS.md`、索引、术语表、MachOKitExtensions 与 swift-capstone 的说明
   - 依赖：步骤 7、8
   - 行为：skill 的五处（触发词、版本门槛、选择表、索引、reference）都有两个新子命令；skill 里提到的每个 flag 都存在
   - 验收：`grep -ohE -- '--[a-z][a-z0-9-]+'` 扫 skill，与两个子命令的 `--help` 对照，没有多出的 flag；`claude-isolated plugin validate AgentPlugins/swift-section` 通过；`TuistScript.sh build` 经 `queued-build` 退出码 0
   - 证据（已完成，2026-12-06，Ultra，主会话复跑）：`references/disassembly.md` 里的 flag 对照 `functions`、`disassemble`、`refs`、`symbolicate` 四个 `--help` → 没有多出的；`SKILL.md` 对照全部 17 个子命令的 `--help` 只多出正文里的前缀写法 `--enable-` / `--disable-` / `--emit-`（实现者跑）；`claude-isolated plugin validate AgentPlugins/swift-section` → `✔ Validation passed`，`claude-isolated plugin validate .claude-plugin/marketplace.json --strict` → `✔ Validation passed`（只有原有的 `ICON_MISSING` 警告）。Codex 的 `validate_plugin.py` 本机没有，没跑。`TuistScript.sh build` 挪到第 12 步（见决策日志）。同批改了根目录 `README.md` 的 CLI 章节（子命令数九个改十一个）、`Documentations/SwiftSectionKit.md` 与 `_zh.md` 的请求表、MachOKitExtensions 的 `MachODisassembly.md`（新）、`MachOCodeReferences.md`、`ARM64InstructionDecoding.md`，swift-capstone 的 `AGENTS.md`

C2. **检查点：`swift-section` 端到端** —— 依赖：步骤 7、8、9
   - 验收：release 构建的 CLI 在三种输入上各跑一次 `functions` 和 `disassemble`（独立文件 ControlCenter、归档 cache macOS 27.2、宿主 cache）→ 退出码都是 0；`disassemble` 单次查询的耗时中位不超过同一函数 `refs --callees` 的两倍；全量 `swift test --skip IntegrationTests` 没有新的红（已知红见项目记忆 `next-full-suite-known-reds`）
   - 证据（已通过，2026-12-06，Ultra，主会话跑）：`swift build -c release --product swift-section` → 退出码 0。三种输入上 `functions` 与 `disassemble` 退出码都是 0：ControlCenter（`-a arm64e`，无名函数 `0x1000049c0  128  -  (only called from 0x100006e50)`，反汇编 33 行）、归档 27.2 cache 的 AppKit（`--matching 'setFrameSize:'` 列出 `-[NSView setFrameSize:]` 等；`-[NSView setFrameSize:]` 491 行，`bl _objc_msgSend$boundsOrigin ; -[NSView boundsOrigin]`）、宿主 cache 的 Foundation（`-[NSOperation start]` 337 行）。耗时（各 5 次取中位，当时负载 5.8）：宿主 Foundation `-[NSOperation start]` 的 `disassemble` 0.177 秒、`refs --function … --callees` 0.139 秒，比值 1.27；归档 AppKit `-[NSView setFrameSize:]` 0.178 秒对 0.145 秒，比值 1.23。全量 `QUEUED_BUILD_NO_SLOT=1 queued-build swift test --scratch-path … --skip IntegrationTests` → 退出码 0，21 个测试包、2,659 条测试全部通过，没有一条红（记忆里本地 `next` 基线是 2,593 条）
10. **RuntimeViewer：引擎命令与 CLI** —— RuntimeViewer 的引擎、CLI 各行与测试
    - 依赖：步骤 4、5、6
    - 行为：`CrossReferenceWireFormatTests` 覆盖两个新命令；`CrossReferenceCommandTests.functionsAndDisassembleParse`；`ProtocolCodingTests` 覆盖新版本号
    - 验收：RuntimeViewer 的相关测试退出码 0；在 Ultra 上起 RuntimeViewer 后台进程，`runtime-viewer-cli disassemble --image Foundation --name '-[NSCache init]'` 的输出与 `swift-section` 对宿主 cache 的输出逐字相同
    - 证据（已完成，2026-12-07，Ultra）：RuntimeViewer 对着本库与 MachOKitExtensions 的功能分支在沙盒里编（见决策日志）。主会话复跑：`RuntimeViewerCommandLine` 全部测试 → 退出码 0，`134 tests in 19 suites passed`；`RuntimeViewerCore` 的 `CrossReferenceFunctionCatalogTests|CrossReferenceWireFormatTests|CrossReferenceSharedCacheRoutingTests|RuntimeCrossReferencesInstallationTests` → 退出码 0，`26 tests in 4 suites passed`；实现者跑的 `RuntimeViewerCrossReferencesTests` 全目标 → 退出码 0，`93 tests in 9 suites passed … with 1 known issue`。实机对比：沙盒编出的 `runtime-viewer-cli`（`RUNTIME_VIEWER_CLI_HOST_DIRECTORY` 指向独立目录，自己拉起本地 host、不经 App）的 `disassemble --image Foundation --name '-[NSOperation start]'`（337 行）、`--address 0x180bcf260`（无名函数，头一行带上下文）、`--address 0x180bff400`（落在函数中间）与 `functions --image Foundation --unnamed-only --limit 20`，和 release 版 `swift-section` 对宿主 cache 的输出 `cmp` 全部相同。要你看：起本分支构建的 App 后跑 `runtime-viewer-cli disassemble --image Foundation --name '-[NSOperation start]'`，确认 App 当 host 时也一样。Core 一侧先用桩跑红（`26 tests in 4 suites failed … with 17 issues`）；CLI 一侧的测试是实现之后写的，没有先演示变红
11. **RuntimeViewer：MCP 工具** —— `MCPBridgeServer.swift`、`MCPBridgeProtocol.swift`、MCP 测试、文档
    - 依赖：步骤 10
    - 行为：`MCPCrossReferenceToolTests.functionsToolListsAnImage`；`.disassembleToolReturnsAnnotatedText`；`MCPBridgeProtocolCodableTests` 覆盖两个响应
    - 验收：RuntimeViewer 的 MCP 测试退出码 0；经 MCP 调 `Disassemble` 拿到的 `text` 与步骤 10 的 CLI 输出相同
    - 证据（已完成，2026-12-07，Ultra，主会话复跑）：沙盒里 `RuntimeViewerMCP` 整包 `USING_LOCAL_DEPENDENCIES=1 queued-build swift test --scratch-path /Volumes/DerivedData/Agents.noindex/claude/SwiftPM/RuntimeViewer-FunctionCatalog/RuntimeViewerMCP` → 退出码 0，`99 tests in 15 suites passed`；其中 `Disassemble returns MachOSwiftSection's annotated text for a function picked by name or by an address inside it, word for word` 通过（Foundation 的 `-[NSOperation start]`，按 `imageName` 加名字、按 `imagePath` 加起点 +8 的地址各选一次，`text` 与进程内 `annotatedText()` 逐字相同；第 10 步已证明 CLI 输出就是这段文本）。实现前 `MCPCrossReferenceToolTests` 红（`7 tests in 1 suite failed … with 4 issues`）。要你看：起本分支构建的 App，经 MCP 调 `Disassemble`（`imageName` 为 Foundation，`name` 为 `-[NSOperation start]`）。响应类型 `MCPFunctionsResponse`（`functions`、`matchedCount`、`isComplete`、`note`、`error`）与 `MCPDisassembleResponse`（`function`、`text`、`error`）；没套 30 秒超时——这两条引擎命令没有进度回报，超时只能空手返回
12. **按顺序发版与钉版本** —— 改动地图里各仓库 `Package.swift` 的下限
    - 依赖：步骤 1–11
    - 行为：capstone fork（若改过）→ swift-capstone（若改过）→ MachOKitExtensions 的下一个 minor（3.5.0 已被用掉，落地时是 3.6.0）→ 本库功能分支合进 `next` 并抬下限 → RuntimeViewer 钉新的 MachOSwiftSection
    - 验收：每个下游在全新 scratch、不设 `USING_LOCAL_DEPENDENCIES` 时编译通过（只用远端发布的版本）；本库 `TuistScript.sh build` 经 `queued-build` 退出码 0（从第 9 步挪来）；RuntimeViewer 移动依赖版本时同批更新 `Tuist.swift` 的 `sourceDependencyTargetNames`（加 `MachODisassembly`）与三个工作区的 `Package.resolved`（新增 swift-capstone、capstone），`./TuistScript.sh check` 通过（自审第 3 轮提醒）
    - 证据（2026-12-07 落地时，Ultra，macOS 27.2，Xcode 27.2）：capstone fork 与 swift-capstone 的库代码都没改，不发版，swift-capstone 的对拍测试快进进 `next`（本机全量 `swift test` 退出码 0，62 + 6 条）。MachOKitExtensions：合进 `main` 的提交用 `git archive` 导出、按远端依赖跑全量 `swift test`，11 个测试包里只有已知的环境红 `ImagePointerSlotsTests.cacheSlotsMatchTheProcessForEveryDataPointerOfJavaScriptCore`（3.3.0 起在 Ultra 上就红），其余全过，随后发 3.6.0。本库：合进 `next` 并把下限抬到 `from: "3.6.0"` 的提交用 `git archive` 导出、不设 `USING_LOCAL_DEPENDENCIES`、全新 scratch，解析到的都是发布版（MachOKitExtensions 3.6.0、swift-capstone 7.0.0、MachOKit 0.55.103、MachOObjCSection 0.10.102、swift-demangling 0.7.4），`swift test --skip IntegrationTests` 退出码 0，21 个测试包 2,675 条全过；同一份导出上 `TuistScript.sh warm` 与 `build` 经 `queued-build` 退出码 0（生成时 `SwiftSectionCommandTests` 重复依赖 `SwiftDeclarationRendering` 的警告 11-20 建 Tuist 工作区时就有）。RuntimeViewer：合进 `next`；`RuntimeViewerCore` 的下限抬到 3.6.0，六份锁文件只改本库与 MachOKitExtensions 两条 pin（Ultra 上全新 scratch 解析 `RuntimeViewerCore`，锁文件一字不变）；`Tuist.swift` 加 `MachODisassembly`，并删掉本库 0117 已删的 `SwiftSectionTestingMacros`（`./TuistScript.sh check` 先报它过时，删后通过）。Ultra 上按锁文件：Tuist 工作区编 `RuntimeViewer macOS`（Debug、不签名）成功；`RuntimeViewerCore` 的四个交叉引用套件 28 条、`RuntimeViewerMCP` 100 条全过；`RuntimeViewerCommandLine` 136 条里只有 `SourceCommandTests` 的「Attaching by pid…」偶发红，进度的各阶段经各自的 `Task` 转发、先后不定（2026-09 起的写法），合并前的 `next` 上连跑 20 次红 2 次、合并后红 3 次，与本次无关
13. **测量：注解汇编对比 Hex-Rays 伪代码** —— `Scripts/AnnotatedDisassemblyMeasurement/`、愿景
    - 依赖：步骤 8、12
    - 行为：样本、标准答案、计数都可由脚本复跑（脚本写完先给用户看再跑）；愿景「我们选的方向」第 1 条有数字，「待确认」划掉这一项
    - 验收：脚本跑完给出两列数字（篇幅、事实的正确 / 错误 / 缺失）和 Hex-Rays 的结构性错误清单 → 写进愿景；是否进入第 7 阶段交用户定
    - 证据：没做（2026-12-07 落地时）。脚本要先给用户看再跑，收尾时没有写，转为后续项；愿景「待确认」里那一项仍然挂着

**收尾时必须判断两件事**（判断结果写进决策日志）：要不要配套专题文章（预计：MachOKitExtensions 的 `MachODisassembly.md` 是实现说明；agent skill 的 `references/disassembly.md` 是使用指南）；有没有引入新术语（预计三个，见「文档与示例」）。

## 后续项

- **第 13 步：注解汇编对比 Hex-Rays 伪代码的测量**（落地时没做；2026-12-13 已补做，见决策日志末行）：样本、标准答案与计数照「详细设计」的「测量（步骤 13）」与落地步骤第 13 步；脚本写完先给用户看再跑，结果写进愿景「我们选的方向」第 1 条并划掉「待确认」那一项，是否进入第 7 阶段由用户看结果再定。
- **Capstone 丢掉 PAuth_LR 指令的 label 操作数**（第 1 步对拍发现，2026-12-06）：`arm64e.x1` 切片上的 `autiasppc` / `autibsppc` / `retaasppc` / `retabsppc` 带一个指向配对 `pac…sppc` 指令的负偏移，Capstone 一律印成 `#0`，detail 里的 `imm` 也是 0（例：`0xf3a002bf`，otool 印 `autibsppc #-0x54`）。根因在 capstone fork 的 `arch/AArch64/AArch64Disassembler.c` 的 `DecodePCRelLabel16`：LLVM 原版取反后 `addOperand(createImm(ImmVal))`，移植时连同注释掉的符号化调用一起删了。Finder x1 有 35,177 条、ControlCenter x1 24,450 条、Calculator x1 2,932 条。修好后对拍报告里会冒出「Capstone 印绝对地址、otool 印偏移」的差异，要再加一条规整规则。
- **`symbolicate` 的 `(imported)` 后缀**（步骤 6A 发现）：cache 里按地址认出的数据符号也印成 `___stack_chk_guard (imported)`，不算错，措辞不太贴切。
- **泛型特化函数的显示名分不开**（第 7 步发现）：`.simplified` 把 Foundation 里几个 specialized 泛型函数都印成 `specialized SetAlgebra.init<A>(_:)`，看不出特化的是哪个类型。
- **`__text` 里的数据被当成函数**（第 8 步发现）：本机 cache 的 Foundation 里 `0x180bcf260`（`functions` 报 `address taken in ___NSMapTableCallback`）解出来全是 `udf`，是放在 `__text` 里的数据表；cache 镜像的 `LC_DATA_IN_CODE` 是空的，函数表把它当成了起点。识别要看控制流，留给第 4 阶段。
- **按 Swift 显示名查找要把镜像里的 Swift 名全 demangle 一遍**（第 8 步发现）：Foundation 在 debug 构建下约 5 秒，ObjC 名约 1 秒；要不要做预筛以后再定。
- **`--mangled-names` 下有一处接收者没认出**（第 8 步发现）：`-[NSOperation start]` 里一行注释是 `-[? setTotalUnitCount:]`，是已有的接收者推断行为。
- **基线上的同类问题**（自审第 1 轮横向排查发现，本分支没修）：本库 `ReferencesRequest` 的负数 `limit` 也会让 `prefix` 触发前置条件崩溃；RuntimeViewer 的 `CrossReferenceQuery.symbolicate` 建出的函数表从不计入释放预算、MCP 的 `callers` / `callees` / `typeReferences` 不校验 `limit`、CLI 的 `crossReferenceImagePath` 收到空 `--image` 会取第一个已加载镜像。
- **RuntimeViewer 按短名解析镜像的老规则**（自审第 3 轮发现，基线）：两个新工具沿用基线的 `crossReferenceImagePath` / `ImageResolver.match`，已加载镜像的子串匹配优先于映射镜像的精确匹配、多个匹配时静默取第一个——`Network` 可能解析成 `libnetwork.dylib`。
- **旧版 payload 不认识新命令**（自审第 3 轮发现，推测，基线上 `symbolicate` 同样）：作为来源的进程注入的是旧版 payload 时，两条新引擎命令可能断开连接或一直等不到回复，MCP 工具又没有超时。
- **swift-capstone 测试里的尾逗号**：swiftlint 对已有测试报 11 条 `trailing_comma`，与该仓库 `AGENTS.md`「优先写尾逗号」的要求相矛盾，没有动。
- **经方法表与见证表的间接调用只印偏移**（2026-12-07 用户试用时看到）：Swift 经类的 vtable 或协议 witness table 调用时，注释只有 `indirect: offset 0x148, discriminator 0x4fc9, address-blended`，没说调的是哪个方法（例：Foundation 的 `JSONDecoder.decode<A, B>(_:from:configuration:)` 里 `0x1812573bc`，`self` 的 isa 加 `0x148`）。偏移加上 isa 或 witness table 的来源，能查到对应的方法描述符；要先知道寄存器里装的是哪个类的元数据或哪张 witness table。其中值见证函数（复制、搬移、销毁等）最好办：它们的指针鉴别码是 ABI 定死的（`swift/ABI/MetadataValues.h` 的 `SpecialPointerAuthDiscriminators`：`Destroy = 0x04f8`、`InitializeWithCopy = 0xe3ba`、`InitializeWithTake = 0x48d8`……，读 value witness table 本身用 `0x2e3f`），只凭鉴别码就能认名字，例：SwiftUICore 的 `Text.init(_:)` 里 `0x1909bef2c` 是 `initializeWithTake`。2026-12-07 用户定为先记后续项。
- **RuntimeViewer 的交叉引用命名也把 async 分段印成同名**（2026-12-07 横向排查发现，基线）：`RuntimeViewerCrossReferences` 的 `CrossReferenceNaming.swiftDisplayOptions` 用 `.simplified.union(.displayModuleNames)`，调用者、被调用者列表里 async 函数拆出的各段都印成函数本身的名字；本分支的 `functions` / `disassemble` 走 `DisplayNameSpeller`，已加回 `.showAsyncResumePartial`。
- **Swift 类型注释只列具名类型**（2026-12-07 用户试用时问到，按设计）：`___swift_instantiateConcreteTypeFromMangledNameV2 ; type _DictionaryStorage, String` 列的是 mangled name 里提到的具名类型（`referencedSwiftTypeKeys`），`Any` 这类非具名类型不列，也不拼回完整的泛型类型 `_DictionaryStorage<String, Any>`。要拼完整类型，改为 demangle 整个 mangled name。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-06 | Created as Draft | 第 1 阶段（交叉引用与地址符号化）已全部落地，用户决定接着起草愿景第 2 阶段的提案 |
| 2026-12-06 | 名字用混合式 | 用户在三种写法里选定：跳转与调用的目标换成名字或函数内偏移，其余地址写行尾注释。全注释式篇幅最大，全替换式要自己重写内存操作数、脱离 Capstone 原文 |
| 2026-12-06 | RuntimeViewer 接入并入本提案 | 用户决定与第 1 阶段一样，一次接上 RuntimeViewer 的 CLI 与 MCP |
| 2026-12-06 | 不读 unwind info、不标 `.cold` 与 block | 小实验：unwind 在 Finder、ControlCenter 上没有多出任何函数起点；`.cold` 全经 `bl` 进入，去掉符号后与只有一个调用者的函数分不开；72% 的 block invoke 能靠「在哪里被取了地址」认出。改为报调用者与取地址者 |
| 2026-12-06 | swift-capstone 不加符号化接口 | C 层没有回调；混合式只需在 Swift 层换掉分支操作数末尾的立即数。与愿景第 2 条的原文不同，落地时写回愿景 |
| 2026-12-06 | 反汇编层放 MachOKitExtensions | 照愿景第 6 条；代价是 MachOKitExtensions 新依赖 swift-capstone |
| 2026-12-06 | 用户批准，开始实现 | 状态改 Accepted |
| 2026-12-06 | 每步交给 subagent 实现 | 用户选定。13 步加 2 个检查点、横跨四个仓库，在一个会话里做预计要压缩三次以上；主会话只调度、核对证据 |
| 2026-12-06 | 本库的功能分支叠在本地 `next` 上 | 本地 `next` 比远端多 37 个提交（fixture 遍历快照、代码体检修复、函数表附件循环修复三项在本地合进来、等用户看效果），提案提交也只落本地 `next`、没有推送；功能分支从它切 |
| 2026-12-06 | 构建按远端发布的依赖，MachOKitExtensions 经 `swift package edit` 指到功能 worktree | SwiftPM 按真实目录名认本地包，功能 worktree 的目录名不是 `MachOKitExtensions`，接不进 `USING_LOCAL_DEPENDENCIES` 的兄弟链接；改共享链接又会影响用户的集成 worktree。本库的构建因此写 `QUEUED_BUILD_NO_SLOT=1`、用专用 scratch 原地编，edit 状态留在那个 scratch 里 |
| 2026-12-06 | 对拍样本加 `/usr/lib/dyld`，用 `otool -tVj` 与 `nm` | 提案列的七个切片里一条字面量 load 都没有；这版 otool 的 `-tv` 与 `-tV` 输出逐字节相同，都把有符号的分支目标印成名字，所以用 `nm --defined-only` 把名字查回地址再比 |
| 2026-12-06 | Capstone 丢 PAuth_LR label 操作数的问题不在本提案修 | 它不在第 1 步规定比较的三类地址里，只影响 x1 切片上四种指令的文本；修要动 capstone fork 并连带 capstone → swift-capstone 的发版链。登记为后续项 |
| 2026-12-06 | 第 2 步的细节 | `DecodedInstruction` / `OperandAddress` 只遵循 `Sendable`（`AddressPlace` 含元组）；新增 `FunctionDisassemblyError`；`.long` 的操作数写八位小写十六进制；`isIllegal` 的字照提案印 `.long`，与 `otool` 不同；Capstone 7.0.0 没有「是否开 details」的开关，沿用默认。造 data-in-code 的汇编 fixture 必须写 `.subsections_via_symbols`，否则 ld-prime 写出的 `LC_DATA_IN_CODE` 是空的 |
| 2026-12-06 | `OperandAddress.Role` 加 `.store` | 第 3 步交回后主会话追加：读注解汇编要能看出函数写了哪个全局变量，`adrp` 加 `str` 原来两行都没地址。发布前加，不算破坏性；门面的 `Role` 同步 |
| 2026-12-06 | 第 3 步的细节 | `FunctionDisassembler.init` 多一个 `slotSectionNames`（默认空），由门面传入语言层的槽节名；`RegisterFile` 没改；分支状态规则从扫描器复制、靠第 4 步对拍守住一致；载入范围比扫描器宽（凡白名单里的载入、基址已知且无 index 都带地址）；`MachODisassembly` 依赖 `ARM64InstructionDecoding` |
| 2026-12-06 | 第 4 步的细节 | 新增公开错误类型 `CrossReferenceAnalyzer.DisassemblyError`（提案原来只写「抛错」）；`OperandAddress.function` 只对分支、调用、取地址三种角色给出；`isData` 不公开；`unreadableInstructions` 在 fixture 上造不出来，没有测试覆盖。验收命令按「远端依赖加 edit」的构建方式改写 |
| 2026-12-06 | 第 5 步的细节 | `FunctionDisassembly` 加两个公开字段 `referencedFunctions`、`referencedSwiftTypeKeys`（init 默认空），让纯函数的 `annotatedText` 印得出桩、槽、引用后面的函数名与 Swift 类型名；选择子桩印 `_objc_msgSend$<selector>`；头一行的名字来源不分符号表与导出表 |
| 2026-12-06 | Swift 显示名带模块名 | 第 5 步交回后主会话追加：用户认可的预览与提案示例都带模块（`Calculator.Engine.reset()`），跨框架时能区分同名类型；`.simplified` 本身不带模块名，加 `.displayModuleNames`、减 `.displayStdlibModule` |
| 2026-12-06 | 加一步修 cache 里 selector 字符串的符号化 | 第 5 步实现者发现：本机 cache 里 selref 载入被改写成取 selector 字符串的地址，符号化没认出它是字符串，注成「很远的符号加巨大偏移」（Foundation `-[NSOperation start]` 里 `add x1, x8, #0x7d0 ; __ZL14protoPrototype.2+0x62e2280`）；GOT 槽里是数据符号时印成 `slot -> 0x…`。注解汇编的主要用途就是读 cache，这两处直接误导读者，在第 6 步之后插入步骤 6A 修 |
| 2026-12-06 | 第 6 步的细节 | `UnnamedFunctionContext` 改存带名字的 `CodeFunction`（提案原写 `[CodeLocation]`），并提供共用的 `summary(swiftSymbols:)`；`annotatedText` 加可选参数 `context`；计算只留指向无名函数的引用，不建整镜像引用表；DVTFoundation 的测量写成门控测试 `ColdFunctionCallerMeasurementTests`（`CROSS_REFERENCE_COLD_CALLER_INPUT`） |
| 2026-12-06 | 步骤 6A 的根因与做法 | macOS 27 的 cache 把所有 ObjC 字符串（selector、类名、方法类型、property 属性）收进 libobjc 的 `__OBJC_RO` 段，这个段一个节都没有，核心层只好报另一个段里最近的符号。核心层的最近符号改为不跨节；门面层不给公开的 `AddressSymbolication.Meaning` 加 case（RuntimeViewer 对它穷举 `switch`），只在地址是字符串起点、且长得像 selector（可打印、无空格、最长 1024）时报 `.cString`，其余报 `.data`；「是不是 selector」收在内部的 `liesAmongSelectorStrings`。槽里的数据符号记成 `.importedSymbol(name:)`，与独立文件按名字 bind 的结果一致；`SlotSymbolicationTests` 一条期望随之从 `.unrecognized` 改成 `.importedSymbol` |
| 2026-12-06 | C1 的验收写成按环境变量开关的测试并提交 | 提案原写「临时脚本、不提交」；写成测试（`CROSS_REFERENCE_DISASSEMBLY_CHECKPOINT=1`）后以后改反汇编或符号化可以复跑，默认不跑，不拖慢全量测试 |
| 2026-12-06 | 第 7 步的细节 | 显示名的公开入口放在 `CodeFunction.Name.displayName(swiftSymbols:)`；名字来源列只有四种；多镜像时加镜像列；note 每次都写、截断时补一段；`swift-section` 与 `SwiftSectionCommandTests` 新依赖 `CrossReferenceAnalysis`（开了 `MemberImportVisibility`），`Tuist/CommandLine/Project.swift` 同步；更正提案里「请求本来就在 `LargeStackTaskExecution.run` 里」的说法 |
| 2026-12-06 | 第 8 步的细节 | 验收函数换成 `-[NSOperation start]`（Foundation 里没有 `-[NSCache init]`）；`--function` 先于 `--name` 输出；`--name` 按 `.unconditionalSingleValue` 解析；地址选函数时 `--in-image` 可以给多个，`refs` 的 `--function-image` 包成一个元素的数组，行为不变；JSON 片段抽进 `CrossReferenceFormatting` 供四个请求共用 |
| 2026-12-06 | `TuistScript.sh build` 挪到第 12 步 | Tuist 的本地模式按真实目录名认包，接不上 MachOKitExtensions 的功能 worktree；远端模式要等 MachOKitExtensions 发出带 `MachODisassembly` 的版本 |
| 2026-12-06 | 第 9 步的细节 | 照本库约定同批改了根目录 `README.md` 的 CLI 章节与 `SwiftSectionKit.md`（中文版原来连 `refs` / `symbolicate` 都缺，一起补上）；skill 的 description 删掉一个重复触发词，控制在 1024 字符以内；MachOKitExtensions 3.5.0 已经打过 tag，提案里的版本号改为「下一个 minor」 |
| 2026-12-06 | 修正错误提示里的 flag 名 | 第 9 步发现：`disassemble` 遇到几个文件同一地址都有函数时，提示用 `--function-image`，那是 `refs` 才有的 flag。横向排查又找到 `imageNotFound` 对所有交叉引用子命令都提 `--function-image`（`symbolicate` 在本分支之前就有这个问题）。`CommandLineErrorTranslation.translated` 加可选参数 `functionImageOption`，只有 `refs` 传它；先写的两条测试修前红、修后绿 |
| 2026-12-07 | RuntimeViewer 在沙盒里编 | 沙盒 `/Volumes/DerivedData/Agents.noindex/claude/Sandboxes/FunctionCatalog/` 放本库与 MachOKitExtensions 功能分支的 `git archive` 导出（真实目录、名字与包名相同）、从功能 worktree 同步来的 RuntimeViewer，以及 `swift-helper-service` / `swift-injection-peer` 的链接，带 `USING_LOCAL_DEPENDENCIES=1` 编；改动只写在功能 worktree 里 |
| 2026-12-07 | 第 10 步的细节 | 引擎命令 `RuntimeEngine.functions(inImageAt:options:)`、`disassembly(of:inImageAt:)`，由镜像的所有者回答；行模型 `RuntimeFunctionRow`（扁平、地址是十六进制字符串），`RuntimeFunctionDisassembly` 只有 `{function, text}`、不带逐条指令；名字一律用门面的拼写，C 符号保留前导下划线（与 RuntimeViewer 现有 callers / callees 去掉下划线的写法不同，指南与 skill 写明）；CLI 照 RuntimeViewer 自己的风格用 `--image`、`--address`、`--name`，一次一个函数，不加 `--mangled-names`；`--name` 只取一个值，用 ArgumentParser 单值选项的 `.unconditional`（本库的 `--name` 可重复，用数组选项的 `.unconditionalSingleValue`，两者各对各的）；线协议升到 4；上下文与反汇编放在会话的扫描队列上跑；插件版本 1.4.2 → 1.5.0 |
| 2026-12-07 | 自审第 1 轮 | 三个审查者并行（本库；MachOKitExtensions 与 swift-capstone；RuntimeViewer），一般级 3 条、建议级 13 条，全部修复并配回归测试：对拍补上经寄存器算出的地址（原来名不副实）、起点低于 `__text` 的函数能反汇编、独立文件不再跨文件查落点、无名函数不算自己的调用者、手工构造的模型不再溢出、非正的 `limit` 报用法错误、反汇编把引用到的镜像计入函数表预算、空 `--image` 报错、对拍报告不可比较与 Capstone 判非法的计数、缺样本时跳过，以及几处文档。基线上的同类问题记进后续项 |
| 2026-12-07 | 自审第 2 轮 | 复核：第 1 轮 16 条全部确认修好。新发现一般级 3 条、建议级 10 条，修了 11 条：默认 demangle 时导入的 Swift 符号也 demangle（`importedSwiftNamesAreDemangledToo`）、JSON 里调用者与取地址者同时带 `name` 与 `displayName`、`DisassembleRequest` 选不中函数报 `noFunctionSelected`、旧式与嵌入式 mangling（`_T0`、`$S`、`$e`）也 demangle（改用 demangler 的 `isSwiftSymbol`）、最近符号按 `n_sect` 判断所属的节、拒绝别的镜像集的函数表（`functionTableOfAnotherImageSet`）、MachOKitExtensions 对外 README 补上新模块、RuntimeViewer 失败的选取也计入函数表预算（`failedSelectionCountsItsImage`）、MCP `Functions` 不给 `limit` 时最多返回 200 条（只有 MCP 有默认上限）、RuntimeViewer skill 写清空结果时与 `swift-section` 的差别、提案落点一段。两条不修：`bl` 之后保留 x0（A104）、演进账本的节（A105，落地时写） |
| 2026-12-07 | 自审第 3 轮（最后一轮） | 复核：第 2 轮全部确认修好或拒绝成立。新发现一般级 6 条、建议级 10 条；按规则修完不再开第 4 轮，这批修复没有复审。修：同一请求里同一函数的 mangled 名与 demangle 名都给时第二个报找不到；6A 让不在任何节里的精确命中（`__mh_execute_header`、`___dso_handle`）丢了名字；`disassembly(of:)` 遇到别的分析器的函数 trap；提案与两处注释、一处模块文档没跟上；一条测试没核对桩的去向。不修：RuntimeViewer 按短名解析镜像的老规则与旧版 payload 不认识新命令（都是基线，记进后续项）；Tuist 清单留给第 12 步 |
| 2026-12-07 | 实现完成，待用户看过后收尾 | 第 1–11 步、6A 与 C1、C2 都已完成并有证据；第 12 步（发版、钉版本、Tuist 验证）与第 13 步（测量，脚本要先给用户看）待用户授权。第 3 轮的修复（同一函数两种拼写、越界下标抛错、`__mh_execute_header` 的精确命中、两处注释与模块文档）没有再复审；修完后全量 `swift test --skip IntegrationTests` 退出码 0（21 个测试包、2,673 条、0 失败）、C1 检查点 100%。文档判断：实现说明与使用指南都已同批写好并登记在头部「配套文档」；新术语三个已登记术语表；演进账本的一节留到落地取号时写（A105）。没有在本地合进常驻检出：上游 MachOKitExtensions 的常驻检出是它的主检出，按项目约定不改动，只合下游会让本地依赖模式编不过 |
| 2026-12-07 | 转到公司那台；修了 Swift 字符串常量的注释 | 工作转到公司那台的会话继续，四个仓库在那边各建了同名功能 worktree。用户用本分支编的 swift-section 看 Foundation 的 `JSONDecoder.decode<A>(_:from:)`，`sub x28, x8, #0x20` 被注成另一个字符串的尾巴（`"as not valid JSON."`）：Swift 把大字符串常量存成「地址减 32」，扫描器从来不给减法算出的地址起字符串名，反汇编的地址跟踪照搬寄存器规则时漏了这一条。MachOKitExtensions 补上（`4b548ca`、`0231054`、`9c93a57`）：减法算出的地址照常带出，落在字符串节里时按没有最近符号的数据读（只按数据读会注成节里的本地符号 `doubleStrengths+0x2cd5`），落点缓存按「地址 + 能否命名字符串」分开存。回归测试 `aSubtractedAddressNamesNoString`（汇编样本照 Swift 的方式取字符串，第一个字符串挂本地符号）对着修复前的落点代码失败、修复后通过；Ultra 上本库全量 `swift test --skip IntegrationTests` 退出码 0；MachOKitExtensions 全量只有 `cacheSlotsMatchTheProcessForEveryDataPointerOfJavaScriptCore` 失败，它测的 C++ 指针槽模块本分支没有改过，按环境问题记下、没动。本机重编后这个函数只有那两行的注释消失，`-[NSOperation start]` 的输出前后一字不差。同时把试用中看到的两处局限记进后续项 |
| 2026-12-07 | 注释式取代混合式；async 分段与访问器那行 | 用户看了几个 Swift 函数后改定：`bl`、`b` 及其余跳转照 `otool` 留着地址，目标的名字写进行尾注释，操作数一律不改写（本函数内与无名函数的目标不加注释）。同批修两处：显示名加回 `.showAsyncResumePartial`，async 函数拆出的各段不再全都印成函数本身的名字（Foundation 的 `NSURLSession.data(from:delegate:)` 有 6 段）；调用的正是某个类型的元数据访问器时，不再重复 `type <类型>`。值见证函数按 ABI 固定鉴别码认名字仍是后续项。RuntimeViewer 的 `CrossReferenceNaming`（11 月就有的基线代码）有同样的 async 分段问题，记进后续项 |
| 2026-12-07 | 落地，Implemented | 用户批准收尾时一并发版（第 12 步）。swift-capstone 的对拍测试快进进 `next`；MachOKitExtensions 合进 `main` 并发 3.6.0；本库合进 `next`，MachOKitExtensions 的下限抬到 3.6.0；RuntimeViewer 合进 `next`，`RuntimeViewerCore` 的下限、`AGENTS.md`、`Tuist.swift` 与六份锁文件跟上。第 13 步的测量没做（脚本要先给用户看），转为后续项。收尾没有新的偏离，此前的偏离都记在上面各行 |
| 2026-12-07 | 收尾的两项判断 | 配套文档：实现说明（本库 `Modules/CrossReferenceAnalysis.md` 的反汇编一节、MachOKitExtensions 的 `MachODisassembly.md`、swift-capstone 的 `OtoolAgreement.md`）与使用指南（agent skill 的 `references/disassembly.md`）都已随实现写好、登记在头部；新术语三个（「注解反汇编」「注释式注解」「无名函数上下文」）已登记术语表，收尾没有新增。演进账本记为第 164 节。愿景的第 2 条与第 2 阶段按「替代方案」里的决定写回：swift-capstone 不加符号化接口，名字写进行尾注释 |
| 2026-12-13 | 第 13 步的测量补做 | 脚本 `Scripts/AnnotatedDisassemblyMeasurement/` 先给用户看过再跑。样本 40 个：27.2 没有 SwiftUI 与 CoreFoundation 的 IDA 库，经用户同意改用 SwiftUICore 的 Swift 函数与 Foundation 的 C 函数。标准答案改成两方分析一致才算：我们的 `disassemble --json` 加上 IDA 反汇编器的引用，比原设计的「`refs --callees` 加人工核对」更独立；分歧 7 条人工裁决，记在 `adjudications.tsv`。结果：名字类事实注解汇编 945/945、Hex-Rays 870/945，40 个函数里 Hex-Rays 有 6 个结构性错误；篇幅注解汇编约为 MCP 默认伪代码的 1.46 倍。数字写进愿景「我们选的方向」第 1 条并划掉「待确认」那一项；用户看过结果后决定暂不进入第 7 阶段 |
