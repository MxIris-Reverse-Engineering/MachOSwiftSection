# 代码库体检账本

由 `audit-codebase` 维护。每轮体检先读它决定范围，跑完再更新。各轮报告与本文件同目录（`CodebaseAudit<YYYYMMDD>.md`），由下面的「运行记录」索引。

## 模块表

「最近深审」写「从未（改动集审过 …）」的模块，只审过那几轮改动集里的改动与所在函数，没有整模块深审过；轮转时按「从未」对待。「未结的严重问题」数的是最近一轮报告里确认与待确认、尚未修掉的严重 bug。

| 模块 | 路径 | 源码行数 | 最近深审 | 深审时的提交 | 未结的严重问题 |
|------|------|---------|---------|-------------|---------------|
| SwiftObjCInterop | `Sources/Analysis/SwiftObjCInterop/` | 7,667 | 2026-11-16（2026-11-29、2026-12-04、2026-12-25 又审了改动集） | `1ba927ad` | 0 |
| SwiftInspection | `Sources/Analysis/SwiftInspection/` | 6,437 | 2026-11-29（2026-12-25 又审了改动集） | `947d5321` | 0 |
| SwiftLayout | `Sources/Analysis/SwiftLayout/` | 4,975 | 2026-11-29（2026-12-04、2026-12-25 又审了改动集） | `947d5321` | 0 |
| SwiftSpecialization | `Sources/Declaration/SwiftSpecialization/` | 4,855 | 2026-11-29（2026-12-25 又审了改动集） | `947d5321` | 1（待确认，2026-11-29 第 14 条） |
| SwiftThunkAnalysis | `Sources/Analysis/SwiftThunkAnalysis/` | 7,580 | 2026-12-04（2026-12-25 又审了改动集，占全模块一半以上） | `4fe7a596` | 4（1 待确认；2026-12-25 第 15–18 条） |
| SwiftDeclaration | `Sources/Declaration/SwiftDeclaration/` | 7,183 | 2026-12-04（2026-12-25 又审了改动集） | `4fe7a596` | 3（2026-12-25 第 8、11、12 条） |
| SwiftIndexing | `Sources/Declaration/SwiftIndexing/` | 2,488 | 2026-12-04（2026-12-25 又审了改动集） | `4fe7a596` | 1（2026-12-25 第 13 条） |
| SwiftPrivateDiscriminators | `Sources/Declaration/SwiftPrivateDiscriminators/` | 829（不含生成文件） | 从未（改动集审过 2026-11-16、2026-11-29） | — | 0 |
| SwiftAttributeInference | `Sources/Declaration/SwiftAttributeInference/` | 192 | 从未 | — | — |
| SwiftPrinting | `Sources/Output/SwiftPrinting/` | 8,803 | 2026-12-25 | `2bfe0921` | 6（1 待确认：2026-11-29 第 12 条；2026-12-25 第 3、4、5、7、14 条） |
| SwiftDeclarationRendering | `Sources/Output/SwiftDeclarationRendering/` | 8,218 | 2026-12-25 | `2bfe0921` | 4（2026-12-25 第 1、2、6、10 条；第 2 条的根因在 MachOSwiftSection） |
| SwiftDump | `Sources/Output/SwiftDump/` | 3,587 | 2026-12-25 | `2bfe0921` | 1（2026-12-25 第 9 条） |
| SwiftInterface | `Sources/Output/SwiftInterface/` | 4,072 | 从未（改动集审过 2026-11-16、2026-11-29、2026-12-25） | — | 0 |
| SwiftDiffing | `Sources/Output/SwiftDiffing/` | 3,703 | 从未（改动集审过 2026-11-16、2026-12-25） | — | 0 |
| SwiftOutputTransformer | `Sources/Output/SwiftOutputTransformer/` | 1,527 | 从未 | — | — |
| SwiftTypeNameResolution | `Sources/Output/SwiftTypeNameResolution/` | 465 | 从未（改动集审过 2026-11-29，当时整个模块都是新增） | — | 0 |
| SwiftSectionKit | `Sources/Commands/SwiftSectionKit/` | 3,396 | 从未（改动集审过 2026-11-16、2026-11-29、2026-12-04、2026-12-25） | — | 0 |
| swift-section | `Sources/Executables/swift-section/` | 2,329 | 从未（改动集审过 2026-11-16、2026-11-29、2026-12-04、2026-12-25） | — | 0 |
| reader-benchmark | `Sources/Executables/reader-benchmark/` | 286 | 从未（改动集审过 2026-11-16） | — | 0 |
| MachOSwiftSection | `Sources/ABI/MachOSwiftSection/` | 9,059 | 2026-12-04（2026-12-25 又审了改动集） | `4fe7a596` | 0 |
| MachOSwiftSectionC | `Sources/ABI/MachOSwiftSectionC/` | 610 | 2026-12-04（随 MachOSwiftSection） | `4fe7a596` | 0 |
| SwiftSymbols | `Sources/Symbols/SwiftSymbols/` | 2,598 | 从未（改动集审过 2026-11-29、2026-12-25；前身 `MachOSymbols` 的改动集审过 2026-11-16） | — | 0 |
| SwiftSymbolsRegistration | `Sources/Symbols/SwiftSymbolsRegistration/` | 45 | 从未（改动集审过 2026-11-29） | — | 0 |
| SwiftSectionUtilities | `Sources/Support/SwiftSectionUtilities/` | 507 | 从未（前身 `Utilities` 的改动集审过 2026-11-16、2026-11-29） | — | 0 |
| SwiftSectionMacros | `Sources/Support/SwiftSectionMacros/` | 452 | 从未（前身 `MachOMacros` 的改动集审过 2026-11-16） | — | 0 |
| SwiftSectionFixtureSupport | `Sources/TestSupport/SwiftSectionFixtureSupport/` | 6,149 | 从未（改动集只做过结构与冗余审查 2026-11-29、2026-12-04、2026-12-25） | — | — |
| SwiftSectionTestingSupport | `Sources/TestSupport/SwiftSectionTestingSupport/` | 5,682 | 从未（改动集只做过结构与冗余审查 2026-11-16、2026-11-29、2026-12-04、2026-12-25） | — | — |
| SwiftSectionTestingSupportC | `Sources/TestSupport/SwiftSectionTestingSupportC/` | 18 | 从未（2026-11-29 判为死代码，建议删） | — | — |

**已搬出仓库，不再轮转**（2026-11-16 到 11-29 之间）：`MachOSymbols` 的 C / C++ 一半、`MachODependencies`、`MachOReading`、`MachOResolving`、`MachOPointers`、`MachOCaches`、`MachOBase`、`MachOFoundation`、`ARM64InstructionDecoding`，以及交叉引用的下两层，都去了 MachOKitExtensions（`ObjCCodeReferences` 去了 MachOObjCSection）；`TypeIndexing` 去了 swift-type-indexing。它们的体检归各自的仓库。`CrossReferenceAnalysis` 与后来从它拆出的 `SwiftCodeReferences`、`AnnotatedDisassembly` 在 2026-12-14 随反汇编与代码交叉引用移出本仓库，不再轮转。`MachOSymbols` 的 Swift 一半留下成了 `SwiftSymbols`；`MachOMacros`、`MachOFixtureSupport`、`MachOTestingSupport`、`MachOTestingSupportC` 改名为 `SwiftSection…`。

**不审**：

- `Sources/Declaration/SwiftPrivateDiscriminators/PrivateDiscriminatorSourceFiles+KnownFileNames.swift`（`Scripts/GenerateKnownSwiftSourceFileNames.sh` 生成）。
- `Tests/`（含 `Tests/Projects/` 下的 fixture 源码，它们为了制造特定的二进制形态而刻意写得古怪）：只作为核对发现时的证据读，不轮转深审。要纳入轮转，在这里改写并给它们加行。
- `Scripts/`（A/B 验证用的 Python 脚本，不是构建目标）、`AgentPlugins/`（agent 插件的文档，只在规则检查里核对 flag 是否同步）、`Documentations/`。
- 外部包（MachOKitExtensions、MachOObjCSection、swift-demangling、swift-type-indexing 等）：只作为核对证据读。

## 规则检查式

在仓库根目录运行；全部带 `-g '*.swift' Sources`（2026-12-25 以前还带 `Plugins`，那个目录已随旧的 baseline generator 删除），并排除 `PrivateDiscriminatorSourceFiles+KnownFileNames.swift`（`| grep -v KnownFileNames | wc -l`）。计数包含注释与字符串里的命中，只用来看趋势；每条命中算不算违规由各轮报告判断。2026-11-29 的多数下降来自模块搬出仓库，不是修掉的。

| 规则 | 来源 | 检查式（`rg -nP`） | 2026-11-16 | 2026-11-29 | 2026-12-04 | 2026-12-25 |
|------|------|--------|-----------|-----------|-----------|-----------|
| 不用 `print` 打日志 | 全局指令「编码风格」；项目 `CLAUDE.md`「writing a log statement」 | `'(?<![.\w])(?<!func )print\('` | 27 | 22 | 23 | 22 |
| 不直接用 `os.Logger` / `os_log` / `OSSignposter` | 同上 | `'\bos_log\(\|\bLogger\(\|OSSignposter\(\|\bos_signpost\('` | 1 | 1 | 1 | 1 |
| 不用 `FileHandle.standardError/Output.write` | 项目 `CLAUDE.md`「writing a log statement」 | `'FileHandle\.standard(Error\|Output)\.write'` | 3 | 3 | 3 | 1 |
| 节点工厂调用数（`demangleAsNode` / `Node.create`，信号） | 项目 `CLAUDE.md`「touching the demangler…」 | `'\bdemangleAsNode\(\|\bNode\.create\('` | 36 | 36 | 36 | 36 |
| 批量路径不裸调 `NodeReference(interning:)`（信号） | 同上 | `'NodeReference\(interning:'` | 7 | 7 | 7 | 7 |
| 不强转读取器类型 | 项目 `CLAUDE.md`「whether a reader is a MachOImage or a MachOFile」 | `'\b(as[?!]?\|is)\s+MachO(Image\|File)\b\|\bas[?!]?\s+MachOContext<'` | 0 | 0 | 0 | 0 |
| 不用单字母泛型参数（存量见裁决 A82） | 全局指令「编码风格」 | `'\b(func\|init\|struct\|class\|enum\|protocol\|actor\|typealias\|subscript)\b[^\n{]*<\s*[A-Z][0-9]?\s*(:\|,\|>)'` | 86 | 42 | 42 | 36 |
| 不用单字母局部变量 | 全局指令「编码风格」 | `'\b(let\|var)\s+[a-z]\s*[=:]\|\bfor\s+(case\s+let\s+)?[a-z]\s+in\b'` | 29 | 29 | 29 | 28 |
| 不用 `FullDyldCache.host` | 项目 `CLAUDE.md`「MachODependencies」一段 | `'FullDyldCache\.host(?!\w)'` | 0 | 0 | 0 | 0 |
| 运行时 metatype 不裸用 `_mangledTypeName` | 项目 `CLAUDE.md`「touching the demangler…」 | `'_mangledTypeName\('` | 1 | 1 | 1 | 1 |
| 不用 `first(of: .privateDeclName)` 读鉴别符（信号） | 同上 | `'first\(of: \.privateDeclName\)'` | 2 | 2 | 2 | 2 |
| `NodeReference` 作键要用 `StructuralNodeReferenceKey`（信号） | 同上 | `'\[\s*NodeReference\s*:\|Set<NodeReference>\|Dictionary<NodeReference'` | 1 | 1 | 1 | 1 |
| 包装过的入口里不起 `Task {}` | 项目 `CLAUDE.md`「async code」 | `'(?<![\w.])Task\s*(\(\|\{)\|Task\.detached'` | 1 | 1 | 1 | 1 |
| 按镜像缓存不用手写锁（信号） | 项目 `CLAUDE.md`「per-image or per-file cache」 | `'NSLock\(\)\|NSRecursiveLock\(\)\|OSAllocatedUnfairLock\|os_unfair_lock\|Mutex<\|pthread_mutex_t'` | 43 | 28 | 28 | 25 |
| 废弃转发器数量（提案 0057 的已在 0.25.0 删掉；之后剩下的是改名转发） | 项目 `CLAUDE.md`「descriptor wrapper…」 | `'@available\(\*,\s*deprecated'` | 356 | 12 | 12 | 11 |
| 不把模块限定名当文本写进输出（信号） | 项目 `CLAUDE.md`「declaration model…printer path」 | `'"Swift\.[A-Z]\w*"'` | 83 | 83 | 84 | 85 |
| 注释走 `StructuredComment` 工厂（只数四个模块） | 同上 | `'(?<![\w.])(Inline)?Comment\('`，路径换成 `Sources/Output/SwiftDeclarationRendering Sources/Output/SwiftPrinting Sources/Output/SwiftInterface Sources/Declaration/SwiftDeclaration` | 0 | 0 | 0 | 0 |
| 库不响应内存压力 | 项目 `CLAUDE.md`「per-image or per-file cache」 | `'makeMemoryPressureSource'` | 0 | 0 | 0 | 0 |
| 不注释掉日志调用点 | 全局指令「编码风格」 | `'^\s*//\s*#(log\|signpost)'` | 0 | 0 | 0 | 0 |
| 无 `#if false` / `#if 0` | 体检死代码信号 | `'^\s*#if\s+(false\|0)\b'` | 0 | 0 | 0 | 0 |
| Swift 类的 ObjC 侧名字不用 `hasPrefix("_Tt")` 判断（信号，`_TtP` 协议名不算违规） | 项目 `CLAUDE.md` SwiftObjCInterop 一段 | `'hasPrefix\("_Tt'` | — | 7 | 7 | 7 |
| 不写裸 `SymbolIndexStore`（信号，`MachOSymbols.SymbolIndexStore` 与说 C / C++ store 的注释不算） | 项目 `CLAUDE.md`「touching the demangler…」 | `'(?<![\w.])SymbolIndexStore\b'` | — | 1 | 1 | 1 |
| 同步等待不放 `DispatchQueue.global()`（信号） | 项目 `CLAUDE.md`「async code」 | `'DispatchQueue\.global\('` | — | 1 | 1 | 1 |
| 公开源码的注释不引用体检编号 | 项目 `CLAUDE.md`「adding a file, writing a comment or a public document」 | `'20\d\d-\d\d-\d\d codebase'` | — | — | — | 25 |

表里的 `\|` 是 Markdown 转义，复制到命令行时写成 `|`。只保留最近 6 轮的计数列。规则改了就新增一行；旧行保留到计数归零或规则作废，作废时在「规则」栏注明。

## 运行记录

| 日期 | 分支 | 提交 | 范围 | 严重 bug | 结构类 | 报告 |
|------|------|------|------|---------|--------|------|
| 2026-11-16 | `next` | `1ba927ad` | 首次体检：改动集（自 `42cbf5d4`，2026-10-17 起 443 个文件）；改动集已覆盖大半模块，未轮转 | 9（2 待确认）；同日全部修掉；验证修复时另发现 1 条（卡死），随后也修掉 | 13 | [CodebaseAudit20261116.md](CodebaseAudit20261116.md) |
| 2026-11-29 | `next` | `947d5321` | 改动集（自 `1ba927ad` 起 265 个提交，`Sources` 与 `Plugins` 新增约 8,000 行）+ 轮转 SwiftInspection、SwiftSpecialization、SwiftLayout | 14（4 待确认；6–10 五条只在畸形二进制上触发）；同日修掉 12 条，第 12、14 条造不出复现、未修 | 19 条新的（规则 3、异味 4、重复 4、死代码 8），上轮 11 条仍未处理 | [CodebaseAudit20261129.md](CodebaseAudit20261129.md) |
| 2026-12-04 | `next` | `4fe7a596` | 改动集（自 `947d5321` 起 26 个提交，新增 1,647 行：提案 0116 的 `--emit-witness-implementations` 与上轮修复）+ 轮转 MachOSwiftSection（含 MachOSwiftSectionC）、SwiftDeclaration、SwiftIndexing、SwiftThunkAnalysis | 14（2 待确认；7–12 六条只在畸形二进制上触发；第 1、7 条是新功能带来的）；同日修掉 12 条，第 5 条修复时改判为误报（A99），第 14 条登记不修（A97） | 9 条新的（异味 2、重复 2、死代码 5），另识别 17 处老代码的判断类规则违规只计数；上轮 27 条仍未处理 | [CodebaseAudit20261204.md](CodebaseAudit20261204.md) |
| 2026-12-25 | `next` | `2bfe0921` | 改动集（自 `4fe7a596` 起 434 个提交，生产模块新增约 6,700 行：thunk 分析认更多运行时调用、进程内从镜像文件读 thunk、符号索引紧凑存储、存储属性的 `@objc`；交叉引用与反汇编移出仓库）+ 轮转 SwiftPrinting、SwiftDeclarationRendering、SwiftDump | 18（1 待确认；第 15–18 条需要少见形状或畸形输入；第 11 条与第 8 条的一半是上轮修复带来的） | 新增违规 2 类，另有 22 条新的（异味 6、重复 8、死代码 8）；前几轮的基本仍未处理 | [CodebaseAudit20261225.md](CodebaseAudit20261225.md) |
