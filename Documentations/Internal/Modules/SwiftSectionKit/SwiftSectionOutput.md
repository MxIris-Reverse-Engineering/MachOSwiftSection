# `SwiftSectionOutput`

> 类型参考文档（type reference），属于 [SwiftSectionKit 模块](../SwiftSectionKit.md)，随代码维护。读者：维护者。
> 文件：`Sources/Commands/SwiftSectionKit/Output/SwiftSectionOutput.swift`、`SwiftSectionProduct.swift`（含 `InterfaceAnnotationStyle` / `AnnotatedLineKind`）、`DumpedDeclaration.swift`、`SwiftSectionDiagnostic.swift`、`ProductDestination.swift`；命令行一侧的实现 `Sources/Executables/swift-section/Output/StandardStreamOutput.swift`。

## 它是什么

`SwiftSectionOutput` 是每个请求的 `run(output:…)` 收的输出端协议：请求把产物、诊断和索引事件都交给它，自己不碰任何进程流。`swift-section` 的实现 `StandardStreamOutput` 写 stdout / stderr，测试的 `RecordingOutput` 记进内存，RuntimeViewer 这样的宿主可以按声明拆文件。

## 三路分开

| 通道 | 方法 | 收什么 |
|---|---|---|
| 产物 | `write(_:)`、`write(_:declaring:)` | `SwiftSectionProduct`：`declarations(SemanticString)`、`text(String)`、`annotatedInterface(String, style:)`、`data(Data)` |
| 诊断 | `report(_:)` | `SwiftSectionDiagnostic`：级别（`progress` / `warning` / `note` / `error`）加原文 |
| 索引事件 | `indexEventHandlers(forInputLabeled:)` | 每个被索引的输入一组 `SwiftIndexEvents.Handler`；默认空数组，即落到 `Dispatcher` 的 os_log 地板 |

分开是为了宿主永远不用从一串进度行里挑产物。`label` 在请求索引多个输入时区分它们（`"old"`、`"new"`、版本标签），单输入请求是 `nil`；命令行据此给每个输入挂一个 `ConsoleEventHandler(label:)`。

## 换行语义是盘点出来的契约

拆分前每一处 stdout 写入都等于「内容 + 换行」：`print(x)` 如此；annotated interface 按行着色后逐行补换行，拼起来恰好也是「全文 + 换行」；`snapshot` 的 `fwrite` 加 `fputs("\n")` 同样如此。所以 `SwiftSectionProduct` 每一块打印时都跟一个换行，`StandardStreamOutput` 照此写，`RecordingOutput.printedProduct` 照此拼。

## 写文件不经过输出端

`ProductDestination.file(path:)` 时由请求自己在产物完整之后写文件，输出端只收诊断。原因是各命令写文件的老规矩不一样：`interface` / `diff` / `objc interface` / `transformer config` 写入的文本末尾不补换行，`evolution` 补，`dump` / `objc dump` 每块补。共用的 `ProductDestination.deliver(_:to:announcingFileWith:)` 把这条差别写在一处：交给输出端的是一块（打印时补换行），写进文件的是原文。

目的地携带路径字符串而不是 `URL`：「Report written to …」这类诊断要逐字复述调用方的拼写，而 `URL(fileURLWithPath:)` 会把 `dir/` 规整成 `dir`、把 `~/x` 展开（实测）。

## 诊断 = 级别 + 原文

原文就是命令行打出来的那句话，有些带 flag 名（"warning: --resolve-c-module-names …"），这是「输出逐字节保持」的代价。级别决定命令行把它写到哪个流，这张路由表**只存在于包装层**：`StandardStreamOutput.standardOutputSeverities` 里列出的级别写 stdout，其余写 stderr。目前只有两个命令列了：`interface` 的 `.progress` 和 `dump` 的 `.error` 写 stdout（历史怪癖；插件 skill 第 3 节专门警告过不要重定向 `interface` 的 stdout），`dump` 的错误行不论配色方案都是红色。以后修这两个怪癖只改两个命令的 `standardOutputSeverities`，库不用动。

## 并发

`diff` / `evolution` 并行索引多个输入，会从多个任务同时调用输出端，所以协议要求 `Sendable` 且实现必须线程安全。`StandardStreamOutput` 的每次写入是一次 `fwrite`（stdio 自带流锁），所以它可以是 `@unchecked Sendable`；测试的 `RecordingOutput` 用锁。

## 写流统一走 `fwrite`

`StandardStreamOutput` 的每一行是一次 `fwrite`，永远不用 `FileHandle.standardOutput/standardError.write(_:)`：那个重载经 Objective-C 桥，流被关闭时抛 Swift 接不住的异常，进程直接 abort。这是拆分前后两类有意行为差异之一（另一类见 [`DumpRequest`](DumpRequest.md#与拆分前的行为差异)）：`objc` 子命令以前经 `FileHandle` 写，stderr 被关闭时写一行提示就让进程 abort，实测旧二进制 `objc dump --sections unions <fixture> 2>&-` 退出码 134，新的是 0。Swift 侧的 `snapshot` 早就因为同一原因改成了 `fwrite`。也不用 `fputs`：它遇到内嵌的 NUL 就停，`print` 不会。

两道源码扫描把整类写法挡住：`CommandLineStreamWriteScanTests` 让包装层里只有 `StandardStreamOutput` 能写进程流；`PrintFailureEventTests.libraryModulesWriteToNoProcessStream` 的豁免名单只有 `swift-section` 和 `SwiftSectionTestingSupport`，`SwiftSectionKit` 自动被扫描，库里出现任何 `print` / `fputs` / `FileHandle.standard*` 都会变红。

## 每块声明是什么：`write(_:declaring:)`

提案 [0059](../../../Evolutions/0059-dump-declaration-identity.md)。`dump` 与 `objc dump` 交出顶层声明时走 `write(_:declaring:)`，附一个 `DumpedDeclaration`：Swift 侧是来自哪个 `DumpSection` 加名字，ObjC 侧是 `ObjCDeclarationKind` 加名字（category 写成 `ClassName(CategoryName)`）。它是协议要求，扩展里的默认实现转给 `write(_:)`，所以 `StandardStreamOutput` 和 `RecordingOutput` 都不实现它，输出与以前逐字节相同；宿主要按声明拆文件时才实现。`DumpedDeclaration` 由请求构造，以后可能加 case，宿主不要穷举 switch。

几条从签名看不出来的事：

- **名字只在 `.output` 目的地才算**，而且在声明本身 dump 成功之后：写文件时产物根本不经过输出端，算了也没人要。算名字失败只置 `name: nil`，不报诊断，否则命令行的 stdout 会多出错误行。
- **conformance 的名字用 `extension` 那一行的完整拼法**（`ProtocolConformance.dumpedTypeName(isFull: true, …)`，`package` 级），不用公开的 `dumpTypeName`。后者按 interface-type 选项打印，会去掉文件级 private 类型的判别符，而类型自己的名字带着它：fixture 里 `AlphaProtocolWitness` 的类型名是 `SwiftFixture.(AlphaProtocolWitness in _82F1…)`，用 `dumpTypeName` 拿到的却是 `SwiftFixture.AlphaProtocolWitness`，宿主就会把它和它的 conformance 分进两个文件。`filePrivateTypeAndConformanceShareName` 钉住这一点（换成 `dumpTypeName` 的单点变异实测变红）。associated type 用公开的 `dumpTypeName`，它和 `AssociatedTypeDumper` 的 `extension` 行本来就是同一个函数。
- header 和「No @objc @implementation classes recognized」那行注释不是声明，照旧走 `write(_:)`；`objc dump` 每个声明后面那个 `.text("")` 空行也是，`protocols` 段末尾那行「没有协议认领的 ObjC 协议记录」注释也是。
- Swift 声明的 `@objc` 协议（`SwiftObjCInterop.SwiftDeclaredObjCProtocol`）归 `.protocols`，名字是协议的 Swift 名；category 的 ObjC 协议遵循（`ObjCCategoryProtocolAdoption`）归 `.protocolConformances`，名字是被 extension 的类（提案 [0079](../../../Evolutions/0079-swift-declared-objc-protocols.md)）。两种排序都带上它们。
- 代价是每个 Swift 声明多解析一次名字，命令行用不上也要付；落地前用 release 版对大镜像实测了耗时，见提案的决策日志。

## annotated interface 的着色规则

`InterfaceAnnotationStyle.lineKinds(of:)` 是公开的，让每个宿主按同一条规则着色：diff（区分是否 unified：unified 的前两行与 `@@` 行是 header，按位置与前缀判，内容行以 `++` / `--` 开头也不会被认成文件头）与 evolution（第 0 列的 `//` 是 legend 或 warnings；尾注只看注解文字，`removed in` / `removed between` 是 removed，`modified …` 是 modified，`added …` 是 added，只标看不见版本的注释算 plain）。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `StandardStreamOutputTests`（SwiftSectionCommandTests） | 内存流读回字节；`Rainbow.enabled` 与 `outputTarget` 是进程全局量，套件 `.serialized` 并在测试内钉住、用完还原 |
| `CommandLineStreamWriteScanTests`（SwiftSectionCommandTests） | 包装层只有 `StandardStreamOutput` 写进程流 |
| `PrintFailureEventTests.libraryModulesWriteToNoProcessStream`（SwiftInterfaceTests） | 库模块不写任何进程流 |
| `InterfaceAnnotationStyleTests`（SwiftSectionKitTests） | 着色规则 |
| `DumpAndInterfaceRequestTests`、`ObjCRequestTests`（SwiftSectionKitTests） | `write(_:declaring:)` 交出的声明与名字 |

`RecordingOutput` 只实现 `write(_:)`，所以用它的用例同时在测 `write(_:declaring:)` 的默认实现；要看每块声明是什么，用 `DeclarationRecordingOutput`（两个方法都实现，按顺序记下每块产物和它带的声明，在 `Tests/SwiftSectionKitTests/Support/`）。

## 相关文档

- [SwiftSectionKit.md](../SwiftSectionKit.md)：所属模块的总结。
- [调用方指南 SwiftSectionKit.md](../../../SwiftSectionKit.md)：宿主怎么实现一个输出端。
- [EventBasedDegradationReporting.md](../../EventBasedDegradationReporting.md)：索引事件那一路。
