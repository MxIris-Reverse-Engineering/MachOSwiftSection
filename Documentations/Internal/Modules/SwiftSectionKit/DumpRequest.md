# `DumpRequest`

> 类型参考文档（type reference），属于 [SwiftSectionKit 模块](../SwiftSectionKit.md)，随代码维护。读者：维护者。
> 文件：`Sources/Commands/SwiftSectionKit/Swift/DumpRequest.swift`（含 `DumpSection` / `FieldOffsetComments`），以及与它共用约定的其余请求：`InterfaceRequest.swift`、`ABISnapshotRequest.swift`、`ABIDiffRequest.swift`、`ABIEvolutionRequest.swift`、`TransformerRequests.swift`、`ObjC/` 下的 ObjC 请求；共用的 `ABISnapshotLoading`、`DependencySearchPathUsage`、`CommentTransformerApplication`、`PrivateDeclarationSourceFileRecovery`、`CrossReferenceWitnessImplementations`、`Environment/SwiftSectionEnvironment.swift`。

## 它是什么

`DumpRequest` 是 `swift-section dump` 的库版本：一个 `Equatable` 的值，字段就是 dump 的全部选项，`run(output:environment:)` 执行。这一篇以它为例讲**所有请求类型的共同约定**，再讲 `dump` 与 `interface` 两个请求各自的开关，以及 `interface` / `diff` / `evolution` 怎么接到 SwiftInterface。交叉引用的四个请求另见 [`ReferencesRequest`](ReferencesRequest.md)。

## 用法

```swift
let request = DumpRequest(
    source: .systemDyldSharedCache(image: .name("SwiftUICore")),
    sections: .only([.types, .protocols]),
    fieldOffsetComments: .expanded,
    destination: .output
)
try await request.run(output: recordingOutput, environment: environment)
```

`run` 先装好 accessor thunk 的解析器（`withAccessorThunkResolver(searchPaths:)`），经 `MachOSource` 加载镜像，然后建一个 `DumpSession` 逐个顶层声明地 dump：一个声明失败只在它的位置报一条 `.error` 诊断，dump 继续；从 `run` 抛出来的只有加载失败与交付失败。写文件时 `DumpSession` 先攒全文，最后一次写。

## 请求的共同约定

- **按用途建模，非法组合在类型上写不出来**：互斥的选项用 enum 表达。`ABIDiffRequest.Report` 只能是 change list / summary / JSON / annotated interface 之一，`FieldOffsetComments` 把「expanded 隐含 flat」做成了 `.none / .flat / .expanded`。只对某一种报告有意义的选项做成那个 case 的关联值：diff 的 `annotatedInterface(format:includesBreakingChangeVerdict:)`，evolution 的 `annotatedInterface(availabilityAttributes:)`（`@available` 属性只有 annotated interface 才有；`.none` / `.inferredPlatform` / `.platform(_:)` 对应命令行的「不给 `--emit-available`」「只给 `--emit-available`」「再加 `--platform`」）。命令行的 flag 组合校验（`--json and --interface are mutually exclusive`）留在包装层的 `validate()`，原文不动。
- **请求是 `Equatable` 的值**，`run` 的依赖（输出端、环境）是参数而不是字段。包装层的测试靠这一点：解析 flag → `makeRequest()` → 与期望的请求比较（`CommandRequestMappingTests`）。
- **库只报告，不退出**：`ABIDiffOutcome.hasBreakingChange` 等结论由包装层对照 `--fail-on-breaking` 决定是否 `throw ExitCode.failure`。`diff --interface` 只在 `includesBreakingChangeVerdict` 时才额外算一遍 change-list diff，和原来「只有 CI 闸门需要它」的取舍一致。
- **字段带默认值**：新字段加默认值，现有调用方源码不变；关着时产物逐字节不变。
- **命令行拼写留在包装层**：模板名还是字面模板（`TransformerTemplateResolver`）、`--transformer-config` 的 JSON 文件、逗号分隔的 `--labels` / `--sections`、`--c-type-replacement` 的 `a=b`、demangle 的二十多个覆盖开关，都由包装层解释成库的值类型（`Transformer.SwiftConfiguration`、`[ObjCPrimitiveTypePattern: String]`、`DemangleOptions`……）再交给请求。代价见下文「与拆分前的行为差异」第 2 条。

## 环境：`SwiftSectionEnvironment`

只装「请求会盖进产物、但不该由它自己去读进程状态」的两样东西：生成器名与版本（interface header、snapshot provenance），以及当前时间（provenance 的 `createdAt`）。宿主盖自己的名字，测试传固定值，两次运行的字节完全相同。CLI 传 `swift-section` 和 `BundledVersion.value`（`SwiftSectionEnvironment.commandLine`）；版本号文件仍在 `Sources/Executables/swift-section/Version.swift`，`version-check.yml` / `release.yml` 写死的路径不用改。

不盖任何东西的请求，`run` 不收环境：`transformer` 的三个请求、`objc dump` / `objc interface`，以及交叉引用的四个请求只有 `run(output:)`。

## `dump` 与 `interface` 的几个开关

**私有声明的源文件**（`emitsPrivateDeclarationSourceFiles`，提案 [0074](../../../Evolutions/0074-private-declaration-source-files.md)）：两个请求共用 `PrivateDeclarationSourceFileRecovery`，先对整个镜像批量反推一次，再把 index 交给 dumper（`DeclarationRenderConfiguration.privateDeclarationSourceFileProvider`）或打印器（`setPrivateDeclarationSourceFileProvider(_:)`）。`interface` 用 builder 自己的 indexer，在 `prepare()` 之后装上。`dump` 本来不建 indexer，打开时另建一个只为让 index 读名字，并且**让它活到 dump 结束**（`withExtendedLifetime`）：indexer 最后一次释放会回收它 `prepare()` 建的缓存，其中就有 dump 读每一行成员的符号索引，提前放掉的话 dump 后半段要重建一遍（机制见 [`SwiftDeclarationIndexer`](../SwiftIndexing/SwiftDeclarationIndexer.md#用法与生命周期)）。关着时两条路径都不建 index、不多 `prepare()`。

**长类型拆行**（`multilineTypeFormatting`，提案 [0102](../../../Evolutions/0102-multiline-type-formatting.md)）：两个请求都只在出口调用一次 `MultilineTypeFormatting.format(_:)`：`InterfaceRequest.run` 在 `printRoot()` 之后、写文件或交给输出端之前，`DumpSession.dump` 在拿到一个顶层声明之后。打印器与 `DumperConfiguration` 都不知道这件事；dump 的头部注释块（`InterfaceHeaderBlock`）不经过它。`MultilineTypeFormatting` 来自 `SwiftDeclarationRendering`，本模块不重新导出它，`swift-section` 与 `SwiftSectionKitTests` 各自直接依赖那个模块。默认 `nil`，产物逐字节不变。

**witness 的实现**（`emitsWitnessImplementations`，提案 [0116](../../../Evolutions/0116-witness-implementation-references.md)）：只有 `dump` 有。打开时 `run` 先按 `MachOSource` 建一个交叉引用分析器（cache 输入用整个 cache，文件输入用这一个文件，记录字符串引用），再由 `CrossReferenceWitnessImplementations.index(ofEveryWitnessIn:imageIndex:analyzer:)` 把镜像里每个函数类 witness 一次算好：槽位经 `SlotResolver` 解、入口跟一次开头的尾调用、没名字的实现读出引用、引用目标集中一次命名。结果装进 `DeclarationRenderConfiguration.witnessImplementationProvider`，打印时每次询问只是查表。求入口与 dumper 共用 `SwiftDeclarationRendering` 的 `ConformanceWitnessSites`，两边读的是同一组地方。输入没有 arm64 代码时报 warning、照常 dump；关着时不建分析器、不读任何槽位，输出逐字节不变。成本（release，iOS 27.2 模拟器 cache，只 dump 遵循一节）：UIKitCore 0.63 → 1.21 秒，SwiftUI 3.81 → 5.85 秒、峰值 RSS 283 → 442 MB。相同代码折叠在一个 witness 地址上放的符号只打个数，逐个列出时 SwiftUI 要 394 秒、输出 2 GB。

**ObjC 祖先链**：`dump` 没有 indexer，`override` / 显式 selector 注释要用的 `ObjCAncestorResolver` 由 `run` 自己注册，与 interface 的 indexer 用同一组依赖搜索路径。

## `interface` / `diff` / `evolution` 怎么接 SwiftInterface

| 请求 | 走 SwiftInterface 的哪条路 |
|---|---|
| `InterfaceRequest` | [`SwiftInterfaceBuilder`](../SwiftInterface/SwiftInterfaceBuilder.md)。`parsesOpaqueReturnTypes`（`--parse-opaque-return-type`）才挂 `SwiftInterfaceBuilderOpaqueTypeProvider`；`cModuleNameResolution`（`--resolve-c-module-names`）或 `resolvesMovedTypeModules`（`--resolve-moved-type-modules`）才挂 `SwiftInterfaceBuilderTypeNameProvider`，两者同开时共用一个。都默认关；类型名 provider 只在 macOS 13 及以上可用，别处报 warning 后照常生成 |
| `ABIDiffRequest` 的 annotated interface | [`SwiftDiffableInterfaceBuilder`](../SwiftInterface/SwiftDiffableInterfaceBuilder.md) ×2 + `SwiftDiffableInterfaceRenderer` |
| `ABIEvolutionRequest` 的 annotated interface | [`AnySwiftEvolutionInterfaceBuilder`](../SwiftInterface/AnySwiftEvolutionInterfaceBuilder.md)，并行窗口取 `maximumConcurrentPreparations` |
| `ABISnapshotRequest`，以及 `diff` / `evolution` 的数据报告 | `SwiftDiffableInterfaceBuilder.abiModule()` / `snapshot()`（经 `ABISnapshotLoading`）→ SwiftDiffing |

evolution 的 `--interface` 与 `--json` / `--summary-only` 互斥（包装层校验）。`--emit-available` 即 `Report.annotatedInterface(availabilityAttributes:)`：平台名从每个输入的 `LC_BUILD_VERSION` 推断，模拟器变体按对应的设备平台算，`--platform` 可以覆盖；推断不出（没有 `LC_BUILD_VERSION`，或 DriverKit 这类 `@available` 没有拼写的平台）或输入之间互相冲突时抛 `AvailabilityPlatformInferenceError`，命令行译成 usage 错误，不会悄悄地不发属性。`objc evolution` 有对应的 `ObjCAvailabilityPlatformInferenceError`。

## 与拆分前的行为差异

拆分（提案 [0058](../../../Evolutions/0058-swift-section-kit.md)）前后，stdout、stderr、退出码、每个子命令的 `--help` 都逐字节一致，只有两类例外，均有意为之：

1. **写流统一走 `fwrite`**，stderr 关着时不再 abort。见 [`SwiftSectionOutput`](SwiftSectionOutput.md#写流统一走-fwrite)。
2. **参数层面的错误先于打开二进制报出**。命令行拼写在调用库之前解释，所以只写错一处时文案与退出码不变、只是不用等加载；同时写错二进制路径和这类参数时先报后者。同一原因带来三个边角：`objc --verbose` 下 C type 替换串的错误前不再有进度行；`interface` 的「--supplementary-apinotes has no effect」警告在加载前就发出（加载失败时也会出现）；`snapshot` 给 snapshot JSON 输入同时乱写 `--dyld-shared-cache` 现在会报错（以前因为没走到加载而被忽略）。另有一处随之消失的怪癖：`snapshot` 对普通文件给 `-n` / `-p`（帮助里写着会被忽略）时，provenance 的 `binaryPath` 不再带上那个没用到的镜像名。

## 契约与陷阱

- 命令的新逻辑写进请求，不写进包装层；包装层只放「命令行怎么拼写」的东西。
- 请求不读进程状态：时间、生成器名经环境进来，流经输出端出去。
- 给 dump 建的临时 indexer 要活到 dump 结束。
- 产物的后处理（拆行这类）只在出口做一次，不进打印器或 dumper 的配置。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `DumpAndInterfaceRequestTests`（SwiftSectionKitTests） | `dump` / `interface` 对 SwiftFixture 端到端；`filePrivateTypeAndConformanceShareName` |
| `ABIRequestTests`（SwiftSectionKitTests） | `snapshot` / `diff` / `evolution` 端到端；见下 |
| `ObjCRequestTests`、`ObjCDumpDiagnosticsTests`（SwiftSectionKitTests） | ObjC 请求端到端；从 CLI 搬来的诊断测试 |
| `TransformerRequestTests`（SwiftSectionKitTests） | `transformer` 的三个请求 |
| `PrivateDeclarationSourceFileRequestTests`（SwiftSectionKitTests） | 私有声明的源文件；见下 |
| `MultilineTypeFormattingRequestTests`（SwiftSectionKitTests） | 打开时的产物等于把关闭时的产物格式化一遍 |
| `WitnessImplementationRequestTests`（SwiftSectionKitTests） | witness 的实现；见下 |
| `ClassesWithoutClassObjectsRequestTests`（SwiftSectionKitTests） | ObjC 请求把没有 class object 的 Swift 类交给 ObjC indexer |
| `CommandRequestMappingTests`、`CommandLineErrorTranslationTests` 及各 `…FlagTests` / `…ValidationTests`（SwiftSectionCommandTests） | flag → 请求的映射；库错误 → 历史文案与退出码；flag 组合校验 |

几条测试上的约束：

- `ABIRequestTests` 整个套件共用一份 fixture 的 snapshot 文档（静态 `Task`），只索引一次。它测 `@available` 平台推断失败时，平台不同的输入是现场改写了 `LC_BUILD_VERSION` 的 fixture 副本（`FixtureFiles.makeCopy(of:buildPlatform:in:)`）；副本的 UUID 与原件相同，每个按镜像的缓存都会把它当成原件，所以只能交给在索引之前就结束的用例。
- `PrivateDeclarationSourceFileRequestTests` 的 dump 与 interface 各共用一份打开开关的 fixture 输出（静态 `Task`，四个用例只跑一次）；公开类型的私有成员用 `LocalTypeFixture`，那两条用例按惯例声明 `ExclusiveImageAccess(LocalTypeFixture.exclusiveAccessName)`，测试目标因此依赖 `SwiftSectionTestingSupport`。
- `WitnessImplementationRequestTests` 用 `StrippedWitnessFixture` 现编的四份库：`-O` 留符号；`-O -Xlinker -x`（模块名等长，代码地址与前者相同，前者当地面真值）；x86_64；`-O -wmo`（没人调用的 witness 真被删成 `swift_deletedMethodError`）。dumper 一侧怎么问、怎么排版在 `SwiftDumpTests` 的 `WitnessImplementationDumpTests`，用 `SwiftSectionTestingSupport` 的 `WitnessImplementationProviderDouble` 替身，不经分析器。
- `ClassesWithoutClassObjectsRequestTests` 对测试时现编的 `ClassesWithoutClassObjectsFixture` 跑 `objc dump`，钉住两处 ObjC 请求经 `ObjCSuppliedClass.swiftClassesWithoutClassObjects(in:)` 把没有 class object 的 Swift 类交给 ObjC indexer：泛型类与 `__objc_stublist` 登记的类连同 MachOObjCSection 写的注释一起列出，没有 ObjC 祖先的 Singleton 类不列（提案 [0078](../../../Evolutions/0078-objc-classes-without-class-objects.md)）。

## 相关文档

- [SwiftSectionKit.md](../SwiftSectionKit.md)：所属模块的总结，含「加一个 flag / 子命令」的步骤。
- [调用方指南 SwiftSectionKit.md](../../../SwiftSectionKit.md)。
- 提案 [0058](../../../Evolutions/0058-swift-section-kit.md)（拆出 SwiftSectionKit）、[0060](../../../Evolutions/0060-evolution-interface-available-annotations.md)（evolution 的 `@available` 属性）。
