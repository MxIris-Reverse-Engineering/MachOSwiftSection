# SwiftSectionKit 模块（及 swift-section 可执行文件）

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftSectionKit/`](SwiftSectionKit/) 目录下。提案：[0058-swift-section-kit](../../Evolutions/0058-swift-section-kit.md)、[0059-dump-declaration-identity](../../Evolutions/0059-dump-declaration-identity.md)、[0060-evolution-interface-available-annotations](../../Evolutions/0060-evolution-interface-available-annotations.md)（只涉及 `ABIEvolutionRequest`）、`type-relationship-queries`（落地前是 [draft-type-relationship-queries](../../Evolutions/draft-type-relationship-queries.md)，只涉及 `Relationships/`）。调用方指南：[SwiftSectionKit.md](../../SwiftSectionKit.md)。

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
| 输入 | `Inputs/`：`Architecture`、`MachOSource`、`SnapshotSource` | 唯一的镜像加载器；snapshot 文档或二进制 |
| Swift 侧请求 | `Swift/`：`DumpRequest`、`InterfaceRequest`、`ABISnapshotRequest`、`ABIDiffRequest`、`ABIEvolutionRequest`、`TransformerRequests`；共用的 `ABISnapshotLoading`、`DependencySearchPathUsage`、`CommentTransformerApplication`、`PrivateDeclarationSourceFileRecovery` | `dump`、`interface`、`snapshot`、`diff`、`evolution`、`transformer` |
| ObjC 侧请求 | `ObjC/`：`ObjCInterfaceSession`（含 `ObjCDeclarationKind`）、`ObjCDumpRequest`、`ObjCInterfaceRequest`、`ObjCAPIRequests`（snapshot / diff / evolution 与 `ObjCAPISnapshotLoading`）、`SDKSwiftImportNotesSource` | `objc` 的五个子命令；`--mark-sdk-swift-names` 读 SDK 的 API notes |
| 类型关系请求 | `Relationships/`：`TypeHierarchyRequest`、`RelationshipReport`（含 `RelationshipReportDocument`）、`RelationshipGraphLoader`、`TypeRelationshipsRequestError` | `hierarchy`；载入与报告两部分写成后面的关系命令也能用的样子 |
| CLI 包装层 | `Sources/Executables/swift-section/`：`Commands/`、`ObjC/`（各命令的 `makeRequest()` + `run()`）、`Models/`（选项组、`CommandLineSupport`：flag → `MachOSource`、错误翻译、`ExpressibleByArgument`）、`Output/StandardStreamOutput` | flag 映射、错误翻译、流路由、退出码 |

## 重要类型

- [`SwiftSectionOutput`](SwiftSectionKit/SwiftSectionOutput.md)：输出端协议与命令行实现 `StandardStreamOutput`。三路分开、换行语义、写文件不经过输出端、诊断的流路由只在包装层、`fwrite`、`write(_:declaring:)`。
- [`MachOSource`](SwiftSectionKit/MachOSource.md)：唯一的镜像加载器，以及 `SnapshotSource` 这种输入；写不进它的 flag 组合留在包装层。
- [`DumpRequest`](SwiftSectionKit/DumpRequest.md)：以 `dump` 为例讲全部请求的共同约定、环境、`dump` / `interface` 的开关（含 witness 实现的注入口 `witnessImplementationProviderFactory`：本库不带实现，由宿主提供）、对 SwiftInterface 的接线，以及拆分前后的两类行为差异。

## 类型关系请求

`TypeHierarchyRequest.run` 分三步：载入给定镜像、按名字选类型、补上依赖里声明的层级，然后渲染。

- **`RelationshipGraphLoader` 一次只留一个镜像的索引**：索引完把两张表放进 `RelationshipGraph` 就放掉。Swift indexer 要活到 ObjC 表建完，因为 `swiftClassesWithoutClassObjects(in:)` 填的缓存跟着它回收。
- **依赖靠导出表找，不靠索引找**：ObjC 类查 `_OBJC_CLASS_$_<名>`，Swift 类型查 `_$s…Mn`，Swift 协议查 `_$s…Mp`（协议的 mangled 名去掉末尾的 `P`）。没有偏移的条目是转出口，跳过，声明在别的镜像里。ObjC 协议不找，引用它的镜像都带拷贝。
- **名字只在给定镜像里查一次，在补依赖之前**。补完再查，依赖里的同名类型会混进来，结果就随「恰好载入了谁」变。
- **类的层级从 `superclassChain(of:)` 拼，不直接用 `ancestors(of:)`**：后者停在没有镜像声明的父类，前者还能给出它上面几层。协议部分取 `ancestors(of:)` 里的协议节点。
- **镜像的键**：cache 镜像用 install name，单独的文件用磁盘路径，因为文件的 install name 可能是 `@rpath/…`，可执行文件则没有。
- **JSON 用 `RelationshipReportDocument.Node` 编码**，形状与 `RelationshipNode` 相同：报告里有走查不产出的层级（拼出来的父类链），而 `RelationshipNode` 的构造器不对外。测试把 JSON 解码回 `RelationshipNode`，两者走样会变红。

## 关键契约

- **库只报告，不退出**：退出码由包装层决定（[`DumpRequest`](SwiftSectionKit/DumpRequest.md#请求的共同约定)）。
- **请求是 `Equatable` 的值，依赖是 `run` 的参数**，非法组合用 enum 写不出来（[同上](SwiftSectionKit/DumpRequest.md#请求的共同约定)）。
- **请求不碰进程流**：库模块里出现 `print` / `fputs` / `FileHandle.standard*` 会让源码扫描变红（[`SwiftSectionOutput`](SwiftSectionKit/SwiftSectionOutput.md#写流统一走-fwrite)）。
- **诊断原文逐字节保持，写哪个流只由包装层定**（[同上](SwiftSectionKit/SwiftSectionOutput.md#诊断--级别--原文)）。
- **输出端必须线程安全**：`diff` / `evolution` 从多个任务同时调用它。
- **读单个镜像一律经 `MachOSource`**，胖二进制永远要求显式架构（[`MachOSource`](SwiftSectionKit/MachOSource.md)）。
- **stdout、stderr、退出码、`--help` 与拆分前逐字节一致**，只有两类有意的例外（[`DumpRequest`](SwiftSectionKit/DumpRequest.md#与拆分前的行为差异)）。

## 加一个 flag / 子命令

1. 在请求类型上加字段（带默认值，保持源码兼容），在 `run` 里实现。互斥的就并进已有的 enum。
2. 在命令里加 `@Option` / `@Flag`，在 `makeRequest()` 里映射；需要拒绝的组合写进 `validate()`。
3. 库的新错误用中性措辞；命令行要另一种说法或要 `ValidationError` 的退出码 64，就在 `CommandLineErrorTranslation` 里加一条。
4. 测试两头各一条：库侧对 fixture 断言行为，包装层断言 flag 到字段的映射。
5. 同批改插件 skill（`AgentPlugins/swift-section/skills/swift-section-cli/`）与 README 的 CLI 章节。

## 测试锚点

- `Tests/SwiftSectionKitTests/`：每个请求对 SwiftFixture 或现编 fixture 端到端跑，加纯逻辑（`MachOSourceTests`、`InterfaceAnnotationStyleTests`、从 CLI 搬来的 `ObjCDumpDiagnosticsTests`）。测试用的输出端 `RecordingOutput` / `DeclarationRecordingOutput` 在 `Support/`。`RelationshipRequestTests` 用现编的三个镜像（`TypeHierarchyFixture`），断言报告全文与索引了哪几个镜像。各套件钉住什么列在类型文档里：请求的见 [`DumpRequest`](SwiftSectionKit/DumpRequest.md#测试)。
- `Tests/SwiftSectionCommandTests/`：包装层。`CommandRequestMappingTests`（flag → 请求）、`CommandLineErrorTranslationTests`（库错误 → 历史文案与退出码）、`StandardStreamOutputTests` 与同文件的 `CommandLineStreamWriteScanTests`（见 [`SwiftSectionOutput`](SwiftSectionKit/SwiftSectionOutput.md#测试)），以及各 `…FlagTests` / `…ValidationTests` 与原有的解析测试。
- `PrintFailureEventTests.libraryModulesWriteToNoProcessStream`（SwiftInterfaceTests）：豁免名单只有 `swift-section` 和 `SwiftSectionTestingSupport`，`SwiftSectionKit` 自动被扫描。

## 相关文档

- [调用方指南 SwiftSectionKit.md](../../SwiftSectionKit.md)：宿主怎么用这些请求。
- [SwiftInterface.md](SwiftInterface.md)、[SwiftDump.md](SwiftDump.md)、[SwiftDiffing.md](SwiftDiffing.md)：请求下面的模块。
- [EventBasedDegradationReporting.md](../EventBasedDegradationReporting.md)：索引事件那一路怎么落地。
- 插件 skill `AgentPlugins/swift-section/skills/swift-section-cli/SKILL.md`：给用户 agent 的 CLI 说明，CLI 改动同批更新。
