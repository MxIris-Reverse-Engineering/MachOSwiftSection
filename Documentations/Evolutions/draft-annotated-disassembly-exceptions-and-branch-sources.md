# Draft - 注解反汇编标出异常范围、跳入来源与字符串结尾

- **状态**: Deferred
- **作者**: JH
- **创建日期**: 2026-12-14
- **最后更新**: 2026-12-14
- **所属愿景**: [不依赖 IDA 的逆向](../Visions/ReverseEngineeringWithoutIDA.md)（第 4 阶段「控制流」的头一块）
- **关联提案**: [0118-function-catalog-and-annotated-disassembly](0118-function-catalog-and-annotated-disassembly.md)（注解反汇编本身；当时把 LSDA 留给了第 4 阶段）、[0121-compact-annotated-disassembly](0121-compact-annotated-disassembly.md)（紧凑写法，新注释在两种写法里都要有）
- **实现分支 / PR**: 本库与 MachOKitExtensions 各一条 `feature/annotated-disassembly-exceptions-and-branch-sources`
- **配套文档**: 待定 —— 落地时登记实现说明 / 使用指南的链接
- **网页版**: 同目录同名的 `.html`

## 摘要

`swift-section disassemble`（以及 RuntimeViewer 印的同一份文本）的注释多三样从 Hopper 学来的东西：受异常保护的一段代码在第一条指令上标出出异常时落到哪个 landing pad，landing pad 那一行标出它接住哪几段、是 catch 什么还是只做 cleanup；函数内每个跳转目标标出从哪几行跳来；长字符串截断时保留结尾。异常信息读自函数的 LSDA，解析放进 MachOKitExtensions 的新模块 `MachOUnwindTables`；`FunctionDisassembly` 多一个公开属性 `exceptionRanges`，`--json` 也带上它。

## 动机

完整动机见愿景《[不依赖 IDA 的逆向](../Visions/ReverseEngineeringWithoutIDA.md)》。这一步特有的：

- **catch 代码看不出是怎么进去的。** 2026-12-14 拿 macOS 27.2 AppKit 的 `+[NSColor disabledControlTextColor]` 比较本库、IDA 9.4 与 Hopper 6.4.3：只有我们把 7 个调用全叫对，也只有我们把 `retab` 之后 12 条异常处理代码解码出来；但只有 Hopper 说清了这 12 条从哪进去——它标出 4 段 try 范围与各自的 catch 块，却把那 12 条代码印成了 `db` 字节。在我们的文本里，`0x18a481220  bl _objc_begin_catch` 前后没有任何跳转指向它，读者要么自己去翻 `__gcc_except_tab`，要么当它是死代码。IDA 把这段切在函数之外，伪代码里 `@catch` 整段消失；0118 测量的 40 个函数里，有 2 个结构性错误就是这个。
- **读控制流要倒着找。** 上面那个函数的 `0x18a4811f0` 是两条路的汇合点（`0x18a4811e4` 的 `b` 与 catch 块里 `0x18a481228` 的 `b`），文本里看不出来，只能在整个函数里搜这个地址（紧凑写法下搜 `+0x78`）。Hopper 与 IDA 都在跳转目标处立标签，Hopper 还在行尾写 `CODE XREF=` 列出来源。
- **字符串注释截掉了最有用的结尾。** 注释在 80 个字符处截断（`Sources/Analysis/AnnotatedDisassembly/AnnotatedDisassemblyText.swift:69` 的 `maximumQuotedCharacterCount`），上面那个函数传给 `_NSAppKitLock` 的源文件路径止于 `…/Libr…`，看不到 `AppKit.subproj/NSColor.m`。`--json` 的结构化字段里是全文，只有文本截断。

## 前期调研

- **现状代码怎么走的**
  - 注释只在私有类 `AnnotatedDisassemblyRenderer` 里拼（`Sources/Analysis/AnnotatedDisassembly/AnnotatedDisassemblyText.swift:62`）。`line(for:)`（:110）依次写操作数目标的名字（`targetNaming(for:)`）、扫描在这条指令上记的引用、地址的符号化，去重后按样式排版：对齐样式补到第 32 列再写 `; `，紧凑样式写 ` ; `；两种样式的注释之间都用 `; ` 分隔。`quoted(_:)`（:536）按字符截断并转义。
  - 模型 `FunctionDisassembly`（`Sources/Analysis/AnnotatedDisassembly/FunctionDisassembly.swift:8`）只有指令、引用到的函数与 Swift 类型。每条指令的 `operandAddress` 在 `role == .branchTarget` 时就是 `b`、`b.<cond>`、`cbz` / `cbnz`、`tbz` / `tbnz` 的目标，跳入来源从这里就能反推，不必改模型。
  - 模型由 `CrossReferenceAnalyzer.disassembly(of:)`（`Sources/Analysis/AnnotatedDisassembly/CrossReferenceAnalyzer+Disassembly.swift:38`）组装：MachOKitExtensions 的 `FunctionDisassembler` 解码，再逐个符号化地址操作数。
  - JSON 由 SwiftSectionKit 的 `DisassembleRequest.document(of:analyzer:)`（`Sources/Commands/SwiftSectionKit/CrossReferences/DisassembleRequest.swift:174`）写：每个函数一项，每条指令带 `text`（文本的那一行）与结构化的 `operandAddress`、`references`。
  - 0121 的测量脚本（`Scripts/AnnotatedDisassemblyMeasurement/score.py`）、RuntimeViewer 与 JSON 的 `text` 都按「一条指令一行」读文本。
- **上游或依赖是否已具备能力**：没有。MachOKit fork 与 MachOKitExtensions 3.8.0 都不读 `__unwind_info`、`__eh_frame`、`__gcc_except_tab`（0118 前期调研记过，本次 grep 两个仓库的 `Sources` 复核）。MachOKitExtensions 的 `FixtureCompiler` 能在测试时用 clang、clang++、swiftc 编库（`Sources/TestSupport/MachOFixtureSupport/FixtureCompiler.swift:15`），C++ 的 try / catch fixture 可以直接造；ObjC 不在它的语言列表里。
- **前人怎么做的**
  - Hopper 6.4.3（加载时读 exceptions metadata，命令行开关 `-z`）在每段 try 的首尾写 `Begin of try block (catch block at X)` / `End of try block started at Y`，在 landing pad 写 `Begin of catch block for try block at Y`；跳转目标立 `loc_` 标签，行尾写 `CODE XREF=<函数>+<偏移>`；字符串印全文。它经自带的 `HopperMCPServer` 返回的汇编与界面里一字不差。
  - IDA 9.4 经 MCP 的 `disasm` 立 `loc_` 标签但不写来源，不标 try 范围，landing pad 不算在函数里。
  - 格式依据：Itanium C++ ABI 的 LSDA 格式（`.gcc_except_table`：LPStart、TType、call-site 表、action 表、类型表）；Apple 的 compact unwind 格式（`<mach-o/compact_unwind_encoding.h>`：`UNWIND_HAS_LSDA`、`UNWIND_ARM64_MODE_DWARF`、LSDA index array）；DWARF CFI 的 CIE / FDE augmentation（`zPLR`）。
- **验证过什么**（2026-12-14，本机只读命令）
  - **LSDA 实际都列在 compact unwind 的 LSDA index 里。** Finder（ObjC 为主的独立 app）：`xcrun llvm-objdump --arch=arm64e --unwind-info` 列出 17,774 条 LSDA descriptor。`xcrun llvm-dwarfdump --arch=arm64e --eh-frame` 列出 594 个 FDE，其中 416 个带 `LSDA Address`（CIE 是 `zPLR`），但这 416 个函数的 compact 编码都不是 DWARF 模式，LSDA index 里也列着同一个地址；真正走 DWARF 模式的 178 个函数（编码 `0x03……`）挂在 `zR` 的 CIE 上，没有 LSDA。这是第 2 步实测时核对出来的，初稿把 416 当成了 DWARF 模式函数。DWARF 模式函数的 LSDA 仍照 libunwind 的读法从 FDE 取；用 `-Wl,-no_compact_unwind` 链接的镜像没有 `__unwind_info`，unwinder 逐条找 FDE，这条路由这样编的 fixture 测。纯 Swift 的 ControlCenter 27.2 没有 `__gcc_except_tab`，personality 数为 0，这项功能主要对 ObjC 与 C++ 代码有用。
  - **cache 里的镜像留着这三节。** macOS 27.2 cache 的 AppKit：`__TEXT.__gcc_except_tab` 0xd387c 字节、`__TEXT.__unwind_info` 0x67d30、`__TEXT.__eh_frame` 0x89e0（`ipsw dyld macho <cache> AppKit --loads`）。
  - **手工解码与 Hopper 一致。** 用 `ipsw dyld dump` 取出 AppKit 的 `__unwind_info` 与 `__gcc_except_tab`，按 LSDA index 找到 `+[NSColor disabledControlTextColor]`（函数偏移 `0xbf178`）的 LSDA（镜像偏移 `0x158be0c`）：LPStart 省略、TType 编码 `0x9b`、call-site 编码 uleb128。七条 call site 里四条有 landing pad：`[0x18a4811d8, 0x18a4811e0)` → `0x18a481220` catch all（类型表项是空指针）、`[0x18a4811f0, 0x18a481200)` → `0x18a481234` cleanup、`[0x18a481218, 0x18a48121c)` → `0x18a48122c` cleanup、`[0x18a48123c, 0x18a481240)` → `0x18a481248` catch all；与 Hopper 的 try / catch 注释逐条相同。解码脚本在 `/tmp/spikes/lsda/`，一次性，不入库。
  - **`--json` 已有全文。** 同一函数 `disassemble --json` 的 `operandAddress.meaning.cString` 是 170 个字符的完整路径，只有 `text` 截在 80 个字符。

## 提议方案

### 异常范围

- **找 LSDA**（MachOKitExtensions 新模块 `MachOUnwindTables`）：按函数起点在 `__unwind_info` 里二分找到 compact unwind 条目，照 unwinder 的顺序读：编码是 DWARF 模式的，按编码低 24 位找到 `__eh_frame` 里的 FDE，从它的 CIE 读 augmentation（`z`、`P`、`L`、`R`）定下各指针的编码，再从 FDE 的 augmentation data 读 LSDA 指针——链接器也把这种函数列进 LSDA index，但 unwinder 读的是 FDE；其余编码带 `UNWIND_HAS_LSDA` 的，在 LSDA index array 里二分找到 LSDA，不带的不查。没有 `__unwind_info` 的镜像，逐条走 `__eh_frame` 找起点等于函数起点的 FDE，再照上面读。没有 LSDA 的函数没有异常范围。全部按需读，compact unwind 靠二分查找，不建按镜像的缓存。
- **解析 LSDA**：LPStart（省略时以函数起点为基准）、TType 编码与类型表基准、call-site 表（认 uleb128、udata4、sdata4 等编码）、action 表、类型表。action 链展开成一串动作：type filter 为正是 catch 某个类型（类型表项为 0 时是 catch all），为 0 是 cleanup，为负是 exception specification。MachOKitExtensions 只给地址与类型表项（直接地址，或经 GOT 槽的间接地址），不认识任何语言，守 `SourceScanTests` 的规则。表里拼出的每个位置与地址都带溢出检查：畸形的表是 `UnwindTableError`，绝不 trap。CIE 里不认识的 augmentation 字母照 libunwind 当作不带数据。
- **公开模型**（本库）：`FunctionDisassembly.exceptionRanges`，按 call-site 表里的顺序（编译器写的表都按起点排好），每项是一段指令、它的 landing pad 与 handler 列表；没有 landing pad 的 call site 不进模型（出异常时直接穿过函数）。门面把类型表项经 `symbolication(of:)` 符号化后放进 `ExceptionType`。读不出（越界、编码不认识）时不抛错：这个函数的 `exceptionRanges` 为空，记一条 `#log(.error)`，反汇编照常给出。
- **注释**：
  - 每段范围的第一条指令写 `try until <结束> -> landing pad <着陆点>`（结束地址不含在范围内）。
  - landing pad 那一行写 `landing pad for <起点>..<<结束>: <handler>`。几段共用一个 landing pad 时逐段列出、用 `, ` 隔开；handler 写 `cleanup`、`catch all`、`catch <类型>` 或 `exception specification`，多个也用 `, ` 隔开。
  - 类型名：`_OBJC_EHTYPE_$_NSException` 写成 `NSException`，`_OBJC_EHTYPE_id` 写成 `id`，C++ 的类型信息照这份文本对 C++ 符号的一贯写法印 mangled 名（`__ZTISt13runtime_error`）；没有名字的写地址。类型表项的地址与地址操作数同一种读法：先在函数所在的镜像里查，镜像在 cache 里又查不到时到整个 cache 里查——cache 把镜像绑定类型记录用的 GOT 放在所有镜像之外。
  - landing pad 落在本函数之外时（LPStart 不省略，或代码被拆进 `.cold` 段），写地址并附它所在函数的名字，与调用目标的写法相同。
- **JSON**：每个函数多一个 `exceptionRanges` 数组，空也写出来。

### 跳入来源

- 函数内每条跳转（`operandAddress.role == .branchTarget`，目标落在本函数 `[起点, 起点 + 大小)` 内）给目标那一行记一个来源；目标行写 `from <来源>, <来源>`，按地址排序。调用（`bl`）、落到函数之外的跳转、顺序执行（fall-through）都不算来源。
- 只改渲染，不改模型，不进 JSON：JSON 里每条指令已有目标，使用方自己能反推。

### 字符串结尾

- 不超过 120 个字符的字符串印全文；更长的印前 80 个字符、`…`、后 40 个字符。前 80 个字符与现在一样，现在被截断的 81 到 120 个字符的字符串改为印全文。对齐与紧凑样式相同，JSON 的结构化字段不变。

### 两种样式与注释顺序

- 对齐样式写完整地址，紧凑样式写函数内偏移（`+0x60..<+0x68`、`from +0x5c`），与紧凑样式对函数内跳转的规则一致；落在函数之外的地址两种样式都写完整地址。
- 一行的注释顺序：现有的注释（目标名字、引用、地址符号化）在前，然后 `landing pad for …`、`try until …`、`from …`，仍以 `; ` 分隔。每条指令仍然只占一行，不加标签行。

### 非目标

- 不加 `loc_` 式的标签行：测量脚本、RuntimeViewer 与 JSON 的 `text` 都按一条指令一行读。
- 不标没有 landing pad 的 call site：出异常时直接穿过函数，没什么可说的。
- 不读 personality 例程：catch 的类型名与 landing pad 里调用的 `_objc_begin_catch` / `___cxa_begin_catch` 已经说明是哪种语言。
- 不认跳转表（`br xN`）的来源：要先恢复跳转表，属于第 4 阶段后面的工作。
- 不用 LSDA 定函数边界，也不改交叉引用扫描：0118 实测 unwind 信息没有多出函数起点。
- 不列 exception specification 允许哪些类型：只标出它是 exception specification，Apple 平台的 arm64 代码里几乎见不到。
- 不在伪代码或界面里恢复 try / catch 结构。

## 改动地图

MachOKitExtensions（路径相对它的仓库根）：

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Package.swift` | 修改 | 新 target 与 product `MachOUnwindTables`（依赖 `MachOCodeReferences`），新测试 target `MachOUnwindTablesTests` | 新模块 | 1 |
| `Sources/Analysis/MachOUnwindTables/UnwindTableReader.swift` · `UnwindTableReader`、`LanguageSpecificDataAreaLocation` | 新增 | 入口：按 `CodeImage` 找三节，经 `CrossReferenceMemory` 读，串起下面几者；先给 LSDA 在哪、出自哪张表，再给解析结果 | 一处入口，不认语言 | 1–3 |
| `Sources/Analysis/MachOUnwindTables/UnwindTableError.swift` · `UnwindTableError` | 新增 | 带关联值的错误 enum，与 `FunctionDisassemblyError` 同一种写法 | 越界与不认识的编码要说清在哪 | 1 |
| `Sources/Analysis/MachOUnwindTables/ByteCursor.swift` · `ByteCursor` | 新增 | 在一节的字节上按位置读定长值、LEB128、C 字符串，越界答 `nil` | 三张表共用，读不出节外 | 1 |
| `Sources/Analysis/MachOUnwindTables/CompactUnwindTable.swift` · `CompactUnwindTable`、`CompactUnwindEncoding` | 新增 | 读 `__unwind_info`：按函数偏移二分找编码与 LSDA | LSDA 的主要来源 | 1 |
| `Sources/Analysis/MachOUnwindTables/FrameDescriptionEntryReader.swift` · `FrameDescriptionEntryReader` | 新增 | 按偏移读 `__eh_frame` 的 FDE 与它的 CIE，按 augmentation 取 LSDA 指针；没有 `__unwind_info` 时逐条找函数的 FDE | DWARF 描述的函数的 LSDA | 2 |
| `Sources/Analysis/MachOUnwindTables/LanguageSpecificDataArea.swift` · `LanguageSpecificDataArea`、`CallSite`、`CallSiteAction`、`TypeTableEntry` | 新增 | 解析 LSDA 的头、call-site 表、action 表、类型表 | 异常范围本身 | 3 |
| `Sources/Analysis/MachOUnwindTables/PointerEncoding.swift` · `PointerEncoding` | 新增 | `DW_EH_PE_*` 编码的读取（LEB128、定长、pcrel、indirect） | CIE、FDE、LSDA 共用 | 2 |
| `Tests/MachOUnwindTablesTests/…` | 新增 | clang++ fixture（另有一份 `-no_compact_unwind` 链接的）、手造的 LSDA 字节、本机 Finder 对照 LLVM 工具、27.2 归档 cache 的 AppKit | 见步骤 1–3 的行为 | 1–3 |
| `Tests/MachOCodeReferencesTests/SourceScanTests.swift` | 修改 | 把 `MachOUnwindTables` 列进不认语言的源码扫描 | 守住分层 | 1 |
| `Documentations/Internal/MachOUnwindTables.md` 与模块索引 | 新增 / 修改 | 实现说明 | 文档与代码同批 | 3 |

本库：

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Package.swift` · `AnnotatedDisassembly` | 修改 | 加 `MachOUnwindTables` 产品依赖；开发期经 `swift package edit` 用本地分支，落地时 MachOKitExtensions 下限抬到 3.9.0 并补注释 | 用新模块 | 4、10 |
| `Sources/Analysis/AnnotatedDisassembly/ExceptionRange.swift` · `ExceptionRange`、`ExceptionHandler`、`ExceptionType` | 新增 | 公开模型 | 让使用方拿到异常范围 | 4 |
| `Sources/Analysis/AnnotatedDisassembly/FunctionDisassembly.swift` · `FunctionDisassembly` | 修改 | 加 `exceptionRanges`，`init` 加带默认值的参数 | 同上，源码兼容 | 4 |
| `Sources/Analysis/AnnotatedDisassembly/CrossReferenceAnalyzer+Disassembly.swift` · `disassembly(of:)` | 修改 | 调 `UnwindTableReader`，丢掉没有 landing pad 的 call site，符号化类型表项（cache 镜像查不到时到整个 cache 查）；落在函数之外的 landing pad 也取所在函数的名字；读不出时为空并记日志 | 组装模型 | 4、5 |
| `Sources/Analysis/AnnotatedDisassembly/AnnotatedDisassemblyText.swift` · `AnnotatedDisassemblyRenderer` | 修改 | `try until` / `landing pad for` 注释（5）、`from` 注释（6）、`quoted(_:)` 保留结尾（7） | 三处可读性改进 | 5–7 |
| `Sources/Commands/SwiftSectionKit/CrossReferences/DisassembleRequest.swift` · `document(of:analyzer:)` | 修改 | 每个函数写 `exceptionRanges` | JSON 使用方 | 8 |
| `Sources/Executables/swift-section/Commands/DisassembleCommand.swift` | 修改 | `--help` 的说明加上三种新注释 | `--help` 就是 CLI 的文档 | 8 |
| `AgentPlugins/swift-section/skills/swift-section-cli/references/disassembly.md` | 修改 | 新注释的读法 | CLI 改动同批改 skill | 8 |
| `Tests/AnnotatedDisassemblyTests/ExceptionRangeTests.swift` | 新增 | ObjC 加 C++ 的 fixture、改坏 `__unwind_info` 的副本、27.2 归档 cache 的 AppKit | 步骤 4 的行为 | 4 |
| `Tests/AnnotatedDisassemblyTests/AnnotatedDisassemblyTextTests.swift` | 修改 | 手造模型测三种注释的两种样式 | 步骤 5–7 的行为 | 5–7 |
| `Tests/SwiftSectionKitTests/DisassembleRequestTests.swift` | 修改 | JSON 带 `exceptionRanges` | 步骤 8 的行为 | 8 |
| `Scripts/AnnotatedDisassemblyMeasurement/README.md` | 修改 | 复跑测量，记新篇幅 | 新注释会加长文本 | C1 |
| `Documentations/Internal/Modules/AnnotatedDisassembly.md`、`Documentations/Internal/Modules/AnnotatedDisassembly/FunctionDisassembly.md` | 修改 | 依赖、模型、注释规则 | 文档与代码同批 | 9 |
| `CLAUDE.md` | 修改 | AnnotatedDisassembly 一条补上异常范围读自 MachOKitExtensions 的 `MachOUnwindTables` | 模块清单与代码同步 | 9 |
| `Documentations/Visions/ReverseEngineeringWithoutIDA.md` | 修改 | 相关提案表加一行，第 4 阶段注明 landing pad 与跳入来源已做 | 愿景进度 | 9 |
| `Documentations/Internal/ProjectEvolutionLog.md`、`Documentations/Evolutions/README.md`、`Documentations/README.md` | 修改 | 账本一节、索引 | 落地规矩 | 9 |

## 架构图

改了什么：

```text
MachOKitExtensions
  MachOCodeReferences            (CodeImage, CrossReferenceMemory, function tables)
  ├── MachODisassembly           (Capstone: one function's instructions)
+ └── MachOUnwindTables          (no language: __unwind_info, __eh_frame, LSDA)
+       UnwindTableReader
+         CompactUnwindTable
+         FrameDescriptionEntryReader
+         LanguageSpecificDataArea
+         PointerEncoding

MachOSwiftSection
  AnnotatedDisassembly
    CrossReferenceAnalyzer.disassembly(of:)
      FunctionDisassembler.instructions(ofFunctionAt:in:)
+     UnwindTableReader.languageSpecificDataArea(ofFunctionAt:inImageAt:)
+     symbolication(of:) for each type-table entry
    FunctionDisassembly
      instructions
+     exceptionRanges: [ExceptionRange]
    AnnotatedDisassemblyRenderer.line(for:)
      target name, references, symbolication
+     "landing pad for ..."      <- exceptionRanges
+     "try until ..."            <- exceptionRanges
+     "from ..."                 <- instructions' branch targets
~     quoted(_:)                 head 80 + "…" + tail 40 past 120 characters
  SwiftSectionKit
~   DisassembleRequest.document  + "exceptionRanges" per function
```

找 LSDA 与解析它的数据流：

```text
function start
  └─ __unwind_info: first-level index -> second-level page -> encoding   (binary search)
       ├─ UNWIND_HAS_LSDA ──> LSDA index array (binary search) ──> LSDA address
       └─ UNWIND_ARM64_MODE_DWARF ──> FDE offset (low 24 bits)
            └─ __eh_frame: FDE -> its CIE augmentation "zPLR" -> LSDA pointer
LSDA
  ├─ header: LPStart encoding, TType encoding + base, call-site encoding + length
  ├─ call-site table: [start, length, landing pad, action] ...
  ├─ action table: (type filter, next) chains
  └─ type table: entries counted back from the TType base, direct or via a GOT slot
```

## 界面原型图

无：只改命令行与 RuntimeViewer 印出的文本，不涉及界面布局。

## 详细设计

### 本库的公开模型

```swift
public struct FunctionDisassembly: Sendable {
    // ... existing members unchanged ...

    /// The runs of the function's instructions whose exceptions land at a
    /// landing pad, in the order the call-site table of the function's
    /// language-specific data area (LSDA) lists them — by start, in every
    /// table a compiler writes. Empty for a function without
    /// one; a run whose exceptions pass through the function untouched is
    /// left out.
    public let exceptionRanges: [ExceptionRange]

    public init(
        function: CodeFunction,
        imagePath: String,
        instructions: [DisassembledInstruction],
        referencedFunctions: [CodeLocation: CodeFunction] = [:],
        referencedSwiftTypeKeys: [CodeReferenceTarget: [String]] = [:],
        exceptionRanges: [ExceptionRange] = []
    )
}

/// A run of a function's instructions whose exceptions land at one landing
/// pad.
public struct ExceptionRange: Sendable {
    /// The unslid addresses of the instructions the run covers.
    public let addresses: Range<UInt64>
    /// The unslid address an exception thrown within the run lands at.
    public let landingPad: UInt64
    /// What the landing pad does with the exception, in the order the
    /// personality routine tries them; never empty.
    public let handlers: [ExceptionHandler]

    public init(addresses: Range<UInt64>, landingPad: UInt64, handlers: [ExceptionHandler])
}

/// One thing a landing pad does with an exception.
public enum ExceptionHandler: Sendable {
    /// Runs cleanup code, then resumes unwinding.
    case cleanup
    /// Catches every exception: a null type-table entry.
    case catchAll
    /// Catches the exceptions of one type.
    case catching(ExceptionType)
    /// Lets through only the types an exception specification lists.
    case exceptionSpecification
}

/// The type a handler catches, as the type table names it.
public struct ExceptionType: Sendable {
    /// The unslid address the type-table entry gives: the type's runtime
    /// information (a C++ `std::type_info`, an Objective-C
    /// `_OBJC_EHTYPE_$_…` record), or, for an indirect entry, the pointer
    /// slot binding it.
    public let address: UInt64
    /// What lies at `address`, as the analyzer's symbolication tells it.
    public let symbolication: AddressSymbolication

    public init(address: UInt64, symbolication: AddressSymbolication)
}
```

`ExceptionHandler` 是封闭的 `enum`：四种动作由 LSDA 格式定死，不会增加。

### MachOKitExtensions 的 SPI

```swift
@_spi(Internals) public struct UnwindTableReader: Sendable {
    public init(images: CodeImageSet)

    /// The language-specific data area of the function starting at
    /// `address` in the image at `imageIndex`, parsed; `nil` when no table
    /// names an LSDA for a function starting there.
    public func languageSpecificDataArea(ofFunctionAt address: UInt64, inImageAt imageIndex: Int) throws(UnwindTableError) -> LanguageSpecificDataArea?
}

@_spi(Internals) public struct LanguageSpecificDataArea: Sendable, Hashable {
    /// The unslid address of the LSDA.
    public let address: UInt64
    /// Every call-site record, in table order, with or without a landing pad.
    public let callSites: [CallSite]
}

@_spi(Internals) public struct CallSite: Sendable, Hashable {
    public let addresses: Range<UInt64>
    /// `nil` when exceptions pass through.
    public let landingPad: UInt64?
    /// The action chain; empty when the record has no action (a cleanup).
    public let actions: [CallSiteAction]
}

@_spi(Internals) public enum CallSiteAction: Sendable, Hashable {
    case cleanup
    /// `nil`: a null type-table entry, which catches everything.
    case catchType(TypeTableEntry?)
    case exceptionSpecification(filter: Int)
}

@_spi(Internals) public enum TypeTableEntry: Sendable, Hashable {
    case direct(address: UInt64)
    case indirect(slotAddress: UInt64)
}

@_spi(Internals) public enum UnwindTableError: Error, Sendable, Hashable, CustomStringConvertible {
    case noImage(at: Int)
    case malformedUnwindInfo(reason: String)
    case malformedFrameDescriptionEntry(offset: Int, reason: String)
    case malformedLanguageSpecificDataArea(address: UInt64, reason: String)
    case unsupportedPointerEncoding(UInt8)
}
```

`UnwindTableReader` 另给 LSDA 在哪、出自哪张表，Finder 的对照测试按来源分开比；`LanguageSpecificDataArea` 有一个按字节解析的初始化器，手造表的测试用它：

```swift
@_spi(Internals) public struct LanguageSpecificDataAreaLocation: Sendable, Hashable {
    public enum Source: Sendable, Hashable {
        case compactUnwind
        case frameDescriptionEntry
    }
    public let address: UInt64
    public let source: Source
}

extension UnwindTableReader {
    public func languageSpecificDataAreaLocation(ofFunctionAt address: UInt64, inImageAt imageIndex: Int) throws(UnwindTableError) -> LanguageSpecificDataAreaLocation?
}

extension LanguageSpecificDataArea {
    public init(parsing bytes: UnsafeRawBufferPointer, at address: UInt64, functionStart: UInt64) throws(UnwindTableError)
}
```

两个查询都是 typed throws（`throws(UnwindTableError)`）。

- `__unwind_info` 里的函数偏移与 LSDA 偏移都相对镜像的 Mach header；cache 镜像同样如此（前期调研里 AppKit 的解码按这个约定换算成地址，与 Hopper 一致）。换算经 `CodeImage` 已有的 `unslidAddress(atHeaderOffset:)`。
- 门面的转换：`landingPad == nil` 的 call site 丢掉；`actions` 为空记成 `[.cleanup]`；`.catchType(nil)` 记成 `.catchAll`；`.catchType(entry)` 记成 `.catching`，地址取直接地址或槽地址，按地址操作数的规则符号化（本镜像查不到、镜像在 cache 里时到整个 cache 查）；`.exceptionSpecification` 只留种类。

### 注释的拼法

| 场合 | 对齐样式 | 紧凑样式 |
|---|---|---|
| 范围的第一条指令 | `try until 0x18a4811e0 -> landing pad 0x18a481220` | `try until +0x68 -> landing pad +0xa8` |
| landing pad | `landing pad for 0x18a4811d8..<0x18a4811e0: catch all` | `landing pad for +0x60..<+0x68: catch all` |
| 共用的 landing pad | `landing pad for 0x…..<0x…, 0x…..<0x…: catch NSException, cleanup` | 同左，写偏移 |
| 跳转目标 | `from 0x18a4811e4, 0x18a481228` | `from +0x6c, +0xb0` |
| 长字符串 | `"<前 80 个字符>…<后 40 个字符>"` | 同左 |

### 样例输出

`swift-section disassemble --dyld-shared-cache /Volumes/DyldSharedCaches/macOS/27.2/dyld_shared_cache_arm64e --in-image AppKit --function 0x18a481178` 的全文，2026-12-14 在 Ultra 上实测，与写提案时按手工解码与跳转目标填出的样例逐字相同：

```text
+[NSColor disabledControlTextColor]  AppKit  0x18a481178  212 bytes  (symbol)
0x18a481178  pacibsp
0x18a48117c  stp   x22, x21, [sp, #-0x30]!
0x18a481180  stp   x20, x19, [sp, #0x10]
0x18a481184  stp   x29, x30, [sp, #0x20]
0x18a481188  add   x29, sp, #0x20
0x18a48118c  adrp  x21, 0x1ed8d4000
0x18a481190  ldr   x0, [x21, #0x8b8]         ; _disabledControlTextColor.cached
0x18a481194  cbnz  x0, 0x18a481208
0x18a481198  mov   x19, x1
0x18a48119c  adrp  x8, 0x1ed8cd000
0x18a4811a0  add   x20, x8, #0xcf0           ; class NSDynamicSystemColor
0x18a4811a4  bl    0x190108d60               ; _NSDefaultMallocZone
0x18a4811a8  mov   x2, x0
0x18a4811ac  mov   x0, x20
0x18a4811b0  bl    0x190041900               ; _objc_msgSend$allocWithZone:; +[NSDynamicSystemColor allocWithZone:]
0x18a4811b4  mov   x2, x19
0x18a4811b8  bl    0x19005b700               ; _objc_msgSend$initWithSelector:; -[? initWithSelector:]
0x18a4811bc  mov   x19, x0
0x18a4811c0  adrp  x1, 0x18b81d000
0x18a4811c4  add   x1, x1, #0xc2d            ; "/AppleInternal/Library/BuildRoots/4~CaszugAnngC-_R4aQLyTRrixKadheQrd1oQorcY/Libr…/Sources/AppKit/AppKit.subproj/NSColor.m"
0x18a4811c8  mov   w0, #0x3c8
0x18a4811cc  bl    0x18a3c8318               ; __NSAppKitLock
0x18a4811d0  ldr   x8, [x21, #0x8b8]         ; _disabledControlTextColor.cached
0x18a4811d4  cbz   x8, 0x18a4811e8
0x18a4811d8  mov   x0, x19                   ; try until 0x18a4811e0 -> landing pad 0x18a481220
0x18a4811dc  bl    0x19010ced0               ; _objc_release
0x18a4811e0  mov   w20, #0
0x18a4811e4  b     0x18a4811f0
0x18a4811e8  mov   w20, #0                   ; from 0x18a4811d4
0x18a4811ec  str   x19, [x21, #0x8b8]        ; store _disabledControlTextColor.cached
0x18a4811f0  adrp  x1, 0x18b81d000           ; try until 0x18a481200 -> landing pad 0x18a481234; from 0x18a4811e4, 0x18a481228
0x18a4811f4  add   x1, x1, #0xc2d            ; "/AppleInternal/Library/BuildRoots/4~CaszugAnngC-_R4aQLyTRrixKadheQrd1oQorcY/Libr…/Sources/AppKit/AppKit.subproj/NSColor.m"
0x18a4811f8  mov   w0, #0x3c8
0x18a4811fc  bl    0x18a3ca9d0               ; __NSAppKitUnlock
0x18a481200  tbnz  w20, #0, 0x18a481218
0x18a481204  ldr   x0, [x21, #0x8b8]         ; _disabledControlTextColor.cached
0x18a481208  ldp   x29, x30, [sp, #0x20]     ; from 0x18a481194
0x18a48120c  ldp   x20, x19, [sp, #0x10]
0x18a481210  ldp   x22, x21, [sp], #0x30
0x18a481214  retab
0x18a481218  bl    0x19010cd90               ; _objc_exception_rethrow; try until 0x18a48121c -> landing pad 0x18a48122c; from 0x18a481200
0x18a48121c  brk   #1
0x18a481220  bl    0x19010cd00               ; _objc_begin_catch; landing pad for 0x18a4811d8..<0x18a4811e0: catch all
0x18a481224  mov   w20, #1
0x18a481228  b     0x18a4811f0
0x18a48122c  mov   x19, x0                   ; landing pad for 0x18a481218..<0x18a48121c: cleanup
0x18a481230  b     0x18a48123c
0x18a481234  mov   x19, x0                   ; landing pad for 0x18a4811f0..<0x18a481200: cleanup
0x18a481238  cbz   w20, 0x18a481240
0x18a48123c  bl    0x19010cd70               ; _objc_end_catch; try until 0x18a481240 -> landing pad 0x18a481248; from 0x18a481230
0x18a481240  mov   x0, x19                   ; from 0x18a481238
0x18a481244  bl    0x1900f84e0               ; __Unwind_Resume
0x18a481248  bl    0x19010cfd0               ; _objc_terminate; landing pad for 0x18a48123c..<0x18a481240: catch all
```

### JSON

每个函数一项，`exceptionRanges` 与 `instructions` 并列：

```json
"exceptionRanges": [
  {
    "start": "0x18a4811d8",
    "end": "0x18a4811e0",
    "landingPad": "0x18a481220",
    "handlers": [
      { "kind": "catchAll" }
    ]
  },
  {
    "start": "0x18a4811f0",
    "end": "0x18a481200",
    "landingPad": "0x18a481234",
    "handlers": [
      { "kind": "cleanup" }
    ]
  }
]
```

`catching` 写成 `{ "kind": "catch", "type": { "address": "0x…", "meaning": … } }`，`meaning` 与指令的 `operandAddress.meaning` 同一种写法；`exceptionSpecification` 写成 `{ "kind": "exceptionSpecification" }`。

## 影响

### 源码兼容性（source compatibility）

纯新增：`FunctionDisassembly` 多一个属性，`init` 的新参数带默认值，`ExceptionRange`、`ExceptionHandler`、`ExceptionType` 是新类型。注解文本多了几种注释，按 `; ` 分段读文本的使用方照常能读。

### 下游影响

- 本仓库：`AnnotatedDisassembly`、`SwiftSectionKit`（JSON）、`swift-section disassemble`（文本与 JSON）；agent 插件的 skill。
- MachOKitExtensions：新增模块，发 3.9.0（minor）；本库落地前要等它发版。
- RuntimeViewer：经 `CrossReferenceQuery.disassembly(of:inImageAt:style:)` 拿 `annotatedText`，改钉本库后命令行与 MCP 的 `disassemble` 自动带上新注释，不用改代码；它介绍 `disassemble` 输出的文档要跟着补一句。

### 文档与示例

- 发版时 `Changelogs/<version>.md` 写一句：注解反汇编标出异常范围、跳入来源，长字符串保留结尾；`--json` 多了 `exceptionRanges`。
- 发版时两个 `plugin.json` 的 `version` 跟着升。

## 落地步骤

开发期间本库经 `swift package edit MachOKitExtensions --path <MachOKitExtensions 的功能 worktree>` 用本地分支；步骤 10 发版后换回远端版本。

1. **MachOKitExtensions：`MachOUnwindTables` 骨架与 compact unwind 查找**（完成）—— MachOKitExtensions 表里的 `Package.swift`、`UnwindTableReader`、`UnwindTableError`、`ByteCursor`、`CompactUnwindTable`、`SourceScanTests`
   - 依赖：无
   - 行为：`aFunctionWithHandlersFindsItsDataAreaThroughCompactUnwind`、`aFunctionWithoutHandlersHasNoDataArea`、`anAddressThatStartsNoFunctionHasNoDataArea`、`anImageIndexPastTheSetIsAnError`、`anEncodingWithoutTheLSDABitNamesNoDataArea`（审查后补）、`theScansReadTheUnwindTables`
   - 验收：对照测试 `UnwindTableAgreementTests.everyDataAreaTheLanguageSpecificDataAreaIndexListsIsFound` 对本机 Finder 的每个函数起点查 LSDA 地址，与 `xcrun llvm-objdump --arch=arm64e --unwind-info` 的 LSDA descriptor 逐条比 → 17,774 条全部相同，多出 0 条
   - 证据：Ultra 上 MachOKitExtensions 功能分支 `swift test --filter "MachOUnwindTablesTests|SourceScanTests"` → 退出码 0，12 条全过；对照测试里缺 0、多 0。

2. **MachOKitExtensions：DWARF 模式函数的 FDE**（完成）—— `FrameDescriptionEntryReader`、`PointerEncoding`
   - 依赖：步骤 1
   - 行为：`aDwarfModeFunctionTakesItsDataAreaFromItsFrameDescriptionEntry`、`aCommonInformationEntryWithoutAnLSDAEncodingGivesNoDataArea`、`anImageWithoutUnwindInfoSearchesItsFrameDescriptionEntries`；审查后补 `anUnknownAugmentationLetterIsIgnoredAsTheUnwinderDoes`、`anEntryLengthPastTheAddressSpaceIsAnError`。fixture 里两个汇编函数各带一条 `.cfi_escape 0x2e, 0x00`，compact unwind 表达不了，链接器给它们 DWARF 模式的编码；arm64 上 clang 不会主动写 `__eh_frame`，`-femit-dwarf-unwind=always` 也不行。另一份同样的库用 `-Wl,-no_compact_unwind` 链接
   - 验收：对照测试 `everyDataAreaAFrameDescriptionEntryNamesIsFound` 对 Finder 的 594 个 FDE 逐个查：416 个带 `LSDA Address` 的都得到同一地址，其余（含 178 个 DWARF 模式函数）读 FDE 不出错、得不到 FDE 来源的 LSDA
   - 证据：Ultra 上 `swift test --filter "MachOUnwindTablesTests|SourceScanTests"` → 退出码 0，23 + 6 条全过；Finder 594 个 FDE 不符 0 个；fixture 的 DWARF 模式函数 LSDA 出自 FDE，两条 call site 与汇编里写的逐条相同。

3. **MachOKitExtensions：解析 LSDA**（完成）—— `LanguageSpecificDataArea` 一行，与实现说明
   - 依赖：步骤 1
   - 行为（clang++ fixture）：`aCatchClauseNamesItsTypeTableEntry`、`aCatchAllClauseHasANullTypeTableEntry`、`aCleanupHasNoAction`、`aCallSiteWithoutALandingPadIsKept`、`callSitesSharingALandingPadAreEachRecorded`、`anActionChainKeepsItsOrder`、`everyLandingPadLiesInItsFunction`；（手造字节）`indirectAndProgramCounterRelativeEncodingsAreRead`、`aChainOfRecordsFollowsTheirOffsets`、`recordsWithoutActionOrLandingPadAreKept`、`aTruncatedTableIsAnError`、`anUnknownPointerEncodingIsAnError`；审查后补 `aRangeWhoseEndWrapsIsAnError`、`anOffsetPastTheAddressSpaceIsAnError`、`aTypeFilterPastTheAddressSpaceIsAnError`、`aNextRecordPastTheAddressSpaceIsAnError`、`aNineByteSignedValueIsSignExtended`
   - 验收：`ArchivedAppKitDataAreaTests` 读 macOS 27.2 归档 cache 里 AppKit 的 `+[NSColor disabledControlTextColor]` → 七条 call site、四个 landing pad，与前期调研的手工解码逐条相同；再读 AppKit 全部带 LSDA 的函数 → 解析失败 0 个
   - 证据：同一次运行 `ArchivedAppKitDataAreaTests` 两条通过（七条记录逐条相等；AppKit 全部函数解析失败 0 个、带 LSDA 的过千）；`LanguageSpecificDataAreaTests` 12 条通过。实现说明 MachOKitExtensions `Documentations/Internal/MachOUnwindTables.md`。

4. **本库：公开模型与门面**（完成）—— 本库表里的 `Package.swift`、`ExceptionRange`、`FunctionDisassembly`、`disassembly(of:)`、`ExceptionRangeTests`
   - 依赖：步骤 3
   - 行为（ObjC 加 C++ 的 fixture）：`aCatchTypeIsSymbolicated`（`@catch (NSException *)` 认出 `_OBJC_EHTYPE_$_NSException`）、`anObjectiveCCatchOfIdNamesItsType`（`@catch (id)` 是 `_OBJC_EHTYPE_id`，不是空表项）、`aCPlusPlusCatchNamesItsTypeInformation`、`aRecordWithoutAnActionIsACleanup`、`aCallSiteWithoutALandingPadIsLeftOut`、`aFunctionWithoutADataAreaHasNoExceptionRanges`、`anUnreadableDataAreaLeavesNoRangesAndStillDisassembles`（`__unwind_info` 版本号改成 2 的副本）；（27.2 归档 cache）`theLockedGetterHasItsFourExceptionRanges`；审查后补 `aCatchOfAClassOfThisImageNamesItsRecord`、`aCatchOfANamedTypeIsNamedThroughItsSlot`（cache 共用 GOT 里的槽）、`aLandingPadInAnotherFunctionIsNamedByIt`、`aLandingPadAtTheFunctionsEndIsNamedByTheNextFunction`（手写汇编 `ColdPart.s`）
   - 验收：只有单元测试（模型到步骤 8 才出现在 CLI 的 JSON 里）
   - 证据：Ultra 上本库功能分支对 MachOKitExtensions 功能分支 `swift package edit` 的 scratch，`swift test --filter AnnotatedDisassemblyTests --skip IntegrationTests` → 退出码 0，48 条全过（新的 9 条在内）。

5. **本库：`try until` 与 `landing pad for` 注释**（完成） —— `AnnotatedDisassemblyRenderer`、`AnnotatedDisassemblyTextTests`
   - 依赖：步骤 4
   - 行为：`aRangeStartNamesItsEndAndLandingPad`、`theCompactStyleSpellsRangeOffsets`、`aLandingPadListsEveryRangeLandingThere`、`rangesLandingDifferentlyGetANoteEach`、`handlersSpellTheirKinds`（catch NSException、catch id、catch `__ZTISt13runtime_error`、exception specification、cleanup）、`anUnnamedCatchTypeIsSpelledByAddress`、`aLandingPadOutsideTheFunctionIsNamed`、`theNewNotesFollowTheExistingComments`
   - 验收：用本地构建的 `swift-section` 跑详细设计里的样例命令 → 4 行 `try until` 与 4 行 `landing pad for` 与样例逐字相同；加 `--compact` → 同样 8 处，写偏移
   - 证据：Ultra 上 debug 构建的 `swift-section` 跑样例命令 → 退出码 0，对齐与紧凑两种输出都与详细设计里的样例逐字相同（4 处 `try until`、4 处 `landing pad for`）；`AnnotatedDisassemblyTests` 62 条全过。第 5–7 步的渲染在同一个提交里。

6. **本库：`from` 注释**（完成） —— `AnnotatedDisassemblyRenderer`、`AnnotatedDisassemblyTextTests`
   - 依赖：无（只读已有模型）
   - 行为：`aBranchTargetListsItsSourcesInAddressOrder`、`aCallIsNoSource`、`aBranchLeavingTheFunctionIsNoSource`；紧凑样式的偏移由改过期望的 `compactBranchesInsideTheFunctionGoToTheirOffset` 测，真实编出的函数由 `aCompiledFunctionPrintsAsExpected` 测（`.long` 没有地址操作数，构不成来源，不单列测试）
   - 验收：同一样例命令 → 6 行 `from` 与样例逐字相同
   - 证据：同一次样例输出 6 处 `from`，与样例逐字相同。

7. **本库：长字符串保留结尾**（完成） —— `quoted(_:)`、`AnnotatedDisassemblyTextTests`
   - 依赖：无
   - 行为：`aStringOfAtMostOneHundredTwentyCharactersIsWhole`、`aLongerStringKeepsItsFirstEightyAndLastFortyCharacters`、`escapesAreAppliedAfterTheCut`
   - 验收：同一样例命令 → 两处路径注释以 `AppKit.subproj/NSColor.m"` 结尾
   - 证据：同一次样例输出两处路径注释都以 `AppKit.subproj/NSColor.m"` 结尾。

8. **本库：JSON、`--help` 与 skill**（完成） —— `DisassembleRequest`、`DisassembleCommand`、`disassembly.md`、`DisassembleRequestTests`
   - 依赖：步骤 4
   - 行为：`theDocumentCarriesEachFunctionsExceptionRanges`（含 catch 的 `type.address` 与 `meaning`）、`aFunctionWithoutRangesCarriesAnEmptyArray`
   - 验收：样例命令加 `--json` → `exceptionRanges` 有 4 项，起止、landing pad、handler 与样例相同；skill 里出现的每个 flag 都能在 `disassemble --help` 里找到（`grep -ohE -- '--[a-z][a-z0-9-]+'` 对照）
   - 证据：样例命令加 `--json` → `exceptionRanges` 4 项，起止、landing pad 与 handler（catchAll、cleanup、cleanup、catchAll）与样例相同；skill 的 `disassembly.md` 提到的 12 个 flag 都在 `disassemble` / `functions` / `refs` / `symbolicate` 的 `--help` 里；`DisassembleRequestTests` 16 条、`DisassemblyCommandTests` 16 条全过。

C1. **检查点：新注释不丢旧事实，篇幅变化有数**（完成）—— 依赖：步骤 5、6、7、8
   - 验收：在 Ultra 上用 release 构建复跑 `Scripts/AnnotatedDisassemblyMeasurement/run_all.sh` → 对齐与紧凑两列仍是 945/945，记下两列的新字符数与相对 Hex-Rays 的倍数；`AnnotatedDisassemblyTests`、`SwiftSectionKitTests`、`SwiftSectionCommandTests` 全绿
   - 证据：Ultra 上 release 构建跑 `collect_swift_section.py`、`ground_truth.py`、`score.py`（Hex-Rays 一侧沿用 12-13 的结果，数据库与样本相同）→ 退出码 0；对齐与紧凑两列都是 945/945、错 0、漏 0；字符数 340,212（1.60×）与 236,396（1.11×）。三组测试见第 4–8 步的证据。

9. **文档**（完成）—— 本库表里的文档各行
   - 依赖：C1
   - 行为：实现说明写清模型、注释规则与「一条指令一行」的约束；愿景相关提案表与第 4 阶段注明已做的部分；账本一节；索引登记
   - 验收：`Documentations/` 里新增与改动的相对链接都指向存在的文件（逐个 `test -e`）
   - 证据：改动的文档里新增与改过的相对链接逐个 `test -e` 都在；账本旧节另有 21 个指向已移去 MachOKitExtensions 的文档的失效链接，基线就有，没动。术语表新增「exception range（异常范围）」「position notes（位置注释）」。

10. **MachOKitExtensions 发版与本库改钉**（推迟：反汇编改为移到私有的 swift-decompiler，不在开源库发版，见决策日志）—— 本库 `Package.swift`
   - 依赖：步骤 9；发版前取得用户同意
   - 行为：MachOKitExtensions 按它的发版流程发 3.9.0；本库 `unedit`，下限抬到 3.9.0 并在注释里写明这一版带来什么
   - 验收：全新 scratch、不带 `USING_LOCAL_DEPENDENCIES` 构建，`workspace-state.json` 里 MachOKitExtensions 是 `remoteSourceControl` 3.9.0；`--filter 'AnnotatedDisassemblyTests|DisassembleRequestTests|DisassemblyCommandTests' --skip IntegrationTests` 全绿
   - 证据：

## 实测结果

- **样例**：`+[NSColor disabledControlTextColor]`（macOS 27.2 归档 cache）的对齐、紧凑两种文本与详细设计里的样例逐字相同，`--json` 的 `exceptionRanges` 四项与之对应。
- **对照 LLVM 工具**（本机 Finder 的 arm64e slice）：17,774 条 LSDA descriptor 逐条相同、不多不少；594 个 FDE 里 416 个带 LSDA 的地址相同，其余读 FDE 不出错。27.2 归档 cache 的 AppKit 全部带 LSDA 的函数解析成功。
- **测量**（0118 的 40 个样本，Ultra，release 构建）：

  | | 对齐样式 | 紧凑样式 |
  |---|---|---|
  | 事实 | 945/945（错 0、漏 0） | 945/945（错 0、漏 0） |
  | 字符数 | 340,212（原 311,400，+9.3%） | 236,396（原 220,663，+7.1%） |
  | 对 Hex-Rays 带行地址（212,963） | 1.60×（原 1.46×） | 1.11×（原 1.04×） |
  | 对 Hex-Rays 经 MCP 的完整响应（259,139） | 1.31× | 0.91× |

  篇幅增加来自位置注释（landing pad、try 范围、`from`）与印全的 81–120 个字符的字符串。
- **完整验证**（Ultra，Xcode 27.2，三轮自审修完之后）：本库 `swift test --skip IntegrationTests` 退出码 0；MachOKitExtensions 全量只有基线就有的 `ImagePointerSlotsTests`（JavaScriptCore 的槽位对照）一条红；`swift-section` release 构建通过；测量复跑数字与上表相同。

## 后续项

- 跳转表（`br xN`）的来源：要先恢复跳转表，属于第 4 阶段后面的工作。
- 消息接收者的类型（现在印 `-[? initWithSelector:]`，IDA 能写出 `-[NSDynamicSystemColor initWithSelector:]`）：要做寄存器里的类型传播，愿景第 3 条暂不做，等常量追踪落地后再评估。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-14 | Created as Draft | 同一函数对比本库、IDA、Hopper 后，用户选定学 Hopper 的三处：异常范围、跳入来源、长字符串保留结尾 |
| 2026-12-14 | 可选工序 | 用了带验收；没用独立方案对比与做小实验（关键事实已用只读命令查清） |
| 2026-12-14 | 解析放进 MachOKitExtensions 的新模块 | LSDA 与 unwind 表不认识语言，按愿景第 6 条归 MachOKitExtensions；单独成模块，只要异常表的使用方不必链接 Capstone |
| 2026-12-14 | DWARF 模式也读 | Finder 里约 2.3% 带 LSDA 的函数走 `__eh_frame`，只读 compact unwind 会漏 |
| 2026-12-14 | 一条指令一行，不加标签行 | 测量脚本、RuntimeViewer 与 JSON 的 `text` 都按行对应指令 |
| 2026-12-14 | 字符串 120 个字符以内印全文，更长的保留前 80 与后 40 | 前 80 与现在相同，路径与文件名常在结尾 |
| 2026-12-14 | 跳入来源不进模型与 JSON | JSON 里每条指令已有跳转目标，使用方能自己反推 |
| 2026-12-14 | 用户批准，开始实现 | 状态改 Accepted；实现在当前会话里做（不每步交给 subagent），照提案逐步跑验收、写证据 |
| 2026-12-14 | 状态改 In Progress | MachOKitExtensions 功能分支开工 |
| 2026-12-14 | 改正「DWARF 模式也读」的依据 | 第 2 步实测：Finder 那 416 个带 LSDA 的 FDE 都属于 compact unwind 也描述的函数，LSDA index 里有同一地址；178 个 DWARF 模式函数都没有 LSDA。DWARF 这条路仍照 libunwind 的读法保留，真实数据里用不到 |
| 2026-12-14 | 没有 `__unwind_info` 时逐条找 FDE | unwinder 对这种镜像就是这么找的；用 `-femit-dwarf-unwind=always -Wl,-no_compact_unwind` 编的 fixture 才能实测 FDE 里的 LSDA 指针 |
| 2026-12-14 | SPI 照 MachOKitExtensions 的写法 | 错误是带关联值的 enum（同 `FunctionDisassemblyError`）；多给 LSDA 在哪、出自哪张表，对照测试按来源分开比；`LanguageSpecificDataArea` 有按字节解析的初始化器给手造表的测试用；查询用 typed throws |
| 2026-12-14 | DWARF 模式的函数先读 FDE | 实测链接器把 DWARF 模式、带 LSDA 的函数也列进 LSDA index，但 libunwind 对这种函数只读 FDE，照它的顺序读 |
| 2026-12-14 | 第 4 步的样本改用 fixture 与 27.2 归档 cache | 本机 cache 随系统更新而变（Ultra 已是 26B131），归档的 27.2 不变；ObjC 加 C++ 的 fixture 覆盖三种类型名与 cleanup |
| 2026-12-14 | 类型表项按地址操作数的规则符号化 | 审查要求给「槽说不出名字就跟到它存的地址」补测试；测试表明 cache 里的槽其实按名字绑定，只是在所有镜像之外，按函数所在镜像查成了 unmapped。改为 cache 镜像查不到就到整个 cache 查，删掉那条在真实数据里走不到的分支（变异验证：关掉它，cache 与同镜像异常类两条测试照样通过） |
| 2026-12-14 | C++ 类型信息照这份文本对 C++ 符号的一贯写法印 mangled 名 | `DisplayNameSpeller` 只解 Swift 名，整份注解文本的 C++ 名都是 mangled 的；`catch __ZTISt13runtime_error` 与之一致 |
| 2026-12-14 | 整体自审三轮 | 第 1 轮 8 条（畸形表让进程 trap 的溢出 3 条、未知 augmentation 字母、缺测试的分支、措辞、死代码、缩写），第 2 轮 4 条（函数外 landing pad 取名缺测试、next 偏移的溢出其实构造得出、测试里的缩写、查索引前不看 `UNWIND_HAS_LSDA`），第 3 轮 3 条（landing pad 正好在函数末尾地址时没取名、索引状态、`AGENTS.md` 漏列模块），全部修复，修法各带修复前变红的测试或变异验证；没有判为误报或不修的 |
| 2026-12-14 | 先读编码再查 LSDA index | libunwind 的 `getInfoFromCompactEncodingSection` 只在编码带 `UNWIND_HAS_LSDA` 时查索引，读取器照这个顺序 |
| 2026-12-14 | 不在本地合进常驻检出 | MachOKitExtensions 的基线 `main` 在被钉住的主检出里；本库合进 `next` 会依赖未发版的 `MachOUnwindTables`，那个检出编不过。两条功能分支原样留着，第 10 步发版后再收尾 |
| 2026-12-14 | 推迟（Deferred），不在开源库发版 | 反汇编与代码交叉引用以后整体移到私有的 swift-decompiler，开源库不再保留（愿景《不依赖 IDA 的逆向》同日改向）。这次的实现做完、验证过，但不合进 `next`、不发 MachOKitExtensions 3.9.0，步骤 10 不做；两条功能分支原样留着，迁移时一起搬 |
