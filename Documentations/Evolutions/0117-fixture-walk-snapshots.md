# 0117 - fixture 测试改为遍历快照与测试时现编

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-05
- **最后更新**: 2026-12-06
- **所属愿景**: 无
- **关联提案**: [0100-fixture-suite-macro](0100-fixture-suite-macro.md)（本提案删除它引入的 `@FixtureSuite` 宏）、[0104-shared-macho-testing-support](0104-shared-macho-testing-support.md)（它把 SymbolTestsCore 专用的东西排除在 MachOKitExtensions 之外，本提案的现编器因此留在本仓库）、[0018-self-contained-abi-layer](0018-self-contained-abi-layer.md)（ABI 覆盖层的来历）
- **实现分支 / PR**: `feature/fixture-walk-snapshots`（本地合进 `next`，2026-12-06）
- **配套文档**: [FixtureTestingAndContinuousIntegration.md](../Internal/FixtureTestingAndContinuousIntegration.md)（实现说明：ABI 记录遍历、快照的录制与工具链覆盖、fixture 现编、快照变红时的排查）
- **网页版**: 同目录同名的 `.html`

## 摘要

把 `MachOSwiftSectionTests/Fixtures/` 那套「每个 ABI 模型类型一个手写生成器、一份生成的基线、一个测试套件」的结构，换成一个遍历器：它把 SymbolTestsCore 里 ABI 层能读到的每条记录写成文本，三种读取方式（读文件、读加载后的镜像、读进程内存）各写一份互相比对，再与入库的快照比对。记录里的位置不再写成十六进制数字，而写成编译器自己起的符号名加偏移（`$s…VMn + 0x1c`），没有符号的段写成「段内第几条」。「每个公开成员都要有测试」的覆盖检查改为扫描遍历器的源码。之后 fixture 不再由 Xcode 工程预先编好放在不进 git 的 DerivedData 里，而由测试支持在测试运行时用 `swiftc` 现编，按源码与编译器版本缓存、跨进程共用。整个改动删除约 3.2 万行测试基建，本机用 Xcode 27.2 编 fixture 时必红的 195 处消失，fixture 也可以随便加类型而不牵动全部基线。

> **第 5 步（2026-12-06）改了名字和基准工具链**：fixture 改名为 SwiftFixture——模块 `SymbolTestsCore` / `SymbolTestsHelper` 改为 `SwiftFixture` / `SwiftFixtureDependency`，目录 `Tests/Projects/SwiftFixture/`，现编器 `SwiftFixtureBuild`，环境变量 `SWIFT_FIXTURE_CACHE`；快照基准、CI 与 release 换成 Xcode 27.2（Swift 6.4），包的最低要求随之升到 Swift 6.4。本文前四步的调研、设计与决策沿用当时的旧名，没有改写。

## 动机

**基线把位置写死了，换个编译器就整片变红。** 2026-12-04 代码库体检的修复分支，在用 Xcode 27.2 编的 fixture 上跑全量，`MachOSwiftSectionTests` 记下 195 个 issue（161 处），全部是位置字段：`descriptorOffset` 54 处、`offset` 43 处、`resolvedDescriptorOffset` 6 处、`implementationOffset` 5 处，其余是 `bodyOffset`、`defaultImplementationOffset` 等。同一轮里基线中约 1,000 个非位置的值（flags、数量、kind）一个没错，dump 与 interface 快照也全部通过——它们本来就不含十六进制地址。也就是说，红的全是「描述符在二进制里的第几个字节」，不是「读出来的内容」。项目记忆因此规定 fixture 必须用 Xcode 26.6 编，而两台 Mac 的默认 Xcode 已经是 27.2；本机全量从此带着 195 处已知红，真回归混在里面看不出来。

**基线只能发现「变了」，证明不了「对」。** 每个 `*BaselineGenerator` 用库自己（MachOFile 读取器）读 fixture，把结果写成 Swift 字面量（`Sources/TestSupport/SwiftSectionFixtureSupport/Baseline/Generators/Type/Struct/StructDescriptorBaselineGenerator.swift`）。测试再用同一个库读一遍、和字面量比。库在生成那一刻就读错的值，会被原样写进基线、永远通过。真正独立的检查只有跨读取器一致（`acrossAllReaders`），而三种读取方式共用同一套描述符解析代码，只在读取上下文上不同。

**结构臃肿，改一点要动三处。** 现状（数字来自 2026-12-05 调研）：

| 组件 | 文件 | 行 |
|---|---|---|
| 套件 `Tests/MachOSwiftSectionTests/Fixtures/**`（不含基线） | 174 | 13,256 |
| 生成的基线 `__Baseline__/` | 171 | 4,782 |
| 生成器 `Baseline/Generators/` | 174 | 13,180 |
| `BaselineGenerator.swift`（分发与套件名表） | 1 | 912 |
| `BaselineFixturePicker.swift`（64 个挑样本函数） | 1 | 1,099 |
| `Coverage/`（扫描器与白名单） | 5 | 572 |
| `@FixtureSuite` 宏、声明与宏测试 | 4 | 401 |

给 `Models/` 加一个公开方法要走 AGENTS.md 里的六步流程：加方法、跑覆盖检查、加 `@Test`、往生成器的手写名单里加名字、重生成基线、再跑一遍。

**覆盖检查在逼人凑数。** 170 个 `@FixtureSuite` 套件里，真正拿 fixture 读出的值比基线的只有 88 个；19 个是只断言拼出来的值（如 `offset == 0xCAFE`）的空测试，23 个是用合成 raw value 测 flag 解码、和 fixture 无关的单元测试，它们存在主要是为了让 `MachOSwiftSectionCoverageInvariantTests` 通过（2026-05-05「信任危机」之后的收紧，见 [FixtureTestingAndContinuousIntegration.md](../Internal/FixtureTestingAndContinuousIntegration.md)「信任危机与 sentinel 收紧」）。

**fixture 是每台机器各编一份、不进 git 的产物。** AGENTS.md 用一整节（「a snapshot or baseline test just went red」）讲它的三种漂移：过期、缺失（新 worktree 的常态）、编译设置不同（`CODE_SIGNING_ALLOWED=NO` 让所有位置偏 16 字节）。调研时就撞上了一例：主检出里那份 fixture 是 2026-08-27 编的，而 `ForeignTypes`、`GenericFieldLayout`、`ObjCClassWrappers`、`PrivateDoppelgangers` 四个源文件在 10 月 28 日到 11 月 18 日之间改过。CI 为它维护着构建、缓存、路径补链接三个步骤（`.github/workflows/macOS.yml:45-105`）。

**一改 fixture 就要重生成全部基线，新测试于是绕开它。** 往 SymbolTestsCore 加一个类型会挪动后面所有描述符的位置，所有基线都要重生成、所有位置断言都要复核。结果是新测试几乎都改用测试时现编的小 fixture：`Sources/TestSupport/SwiftSectionTestingSupport/` 下已有 24 个 `*Fixture.swift`（5,676 行），2026-12-04 体检修复新增的 20 个测试也全部走这条路。

## 前期调研

**现状代码**

- 夹具套件基类 `MachOSwiftSectionFixtureTests`（`Sources/TestSupport/SwiftSectionTestingSupport/MachOSwiftSectionFixtureTests.swift:14-31`）用 MachOKitExtensions 的 `MachOFixture(fileURL:imageName:loadsIntoProcess: true)` 打开 fixture；`acrossAllReaders` / `acrossAllContexts` / `usingInProcessOnly` 在 MachOKitExtensions `Sources/TestSupport/MachOTestingSupport/MachOFixtureTests.swift:40-132`，前两者断言各读取器结果相等并返回文件读取器的值。
- 覆盖检查入口 `MachOSwiftSectionCoverageInvariantTests.everyPublicMemberHasATest`（`Tests/MachOSwiftSectionTests/Fixtures/MachOSwiftSectionCoverageInvariantTests.swift:47`）：期望集合来自 `PublicMemberScanner`（SwiftParser 扫 `Sources/ABI/MachOSwiftSection/Models` 的 `public`/`open` 成员，按 `MethodKey(typeName, memberName)` 合并重载，`PublicMemberScanner.swift:72-241`）；注册集合来自 `AllFixtureSuites` × 各基线里生成器手写的 `registeredTestMethodNames`；`SuiteBehaviorScanner` 按 `@Test` 函数体里是否出现 `acrossAllReaders`、`machOImage` 等子串判定行为；`CoverageAllowlistEntries` 有 1 条 legacy 与三档 `SentinelReason`（`runtimeOnly` 44 处、`needsFixtureExtension` 14 处、`pureDataUtility` 31 处）。四种失败：missing、extra、liarSentinel、unmarkedSentinel（`:60-127`）。已知盲区：注册名单不核对 `@Test` 是否真存在；显示名与函数名不同的测试对不上键；按类体回退会把同类里的合成值测试也算作真测。
- 生成器的十六进制都经 `BaselineEmitter.hex` / `optionalHex` / `hexArray`（`Baseline/BaselineEmitter.swift:15-30`，105 个生成器共调用 244 次），但它也用于 flags 与大小，没有一个专门输出「位置」的出口；每个生成器在各自的 `emitEntryExpr` 里逐字段决定格式。
- 套件分类（按标记词 grep，边界个别有误差）：(a) 跨读取器加基线 88 个；(b) `usingInProcessOnly` 读运行时 metadata 16 个（`DispatchClassMetadata`、`ExistentialMetatypeMetadata`、`ExistentialTypeFlags`、`ExistentialTypeMetadata`、`ExtendedExistentialTypeMetadata`、`ExtendedExistentialTypeShapeFlags`、`ExtendedExistentialTypeShape`、`ForeignClassMetadata`、`FunctionTypeFlags`、`FunctionTypeMetadata`、`MetadataRequest`、`MetatypeMetadata`、`ObjCClassWrapperMetadata`、`StoredClassMetadataBounds`、`TupleTypeMetadataElement`、`TupleTypeMetadata`）；(b′) 只经 `MachOImage` 或 metadata accessor 读 fixture 类型的 metadata 24 个（`ClassMetadata`、`StructMetadata`、`EnumMetadata`、`ValueWitnessTable`、`FullMetadata`、`MetadataAccessorFunction` 等）；(c1) 用合成 raw value 测 flag / kind 的纯数据测试 23 个（`ClassFlags`、`ValueWitnessFlags`、`ProtocolDescriptorFlags` 等）；(c2) 只断言拼出来的值的空测试 19 个（`BorrowTypeMetadata`、`TypeLayout`、`OpaqueTypeDescriptor` 等）；(d) 自己编译夹具的 `CoroFunctionPointerTests` 1 个。
- 必须保留的手写语义断言（不是「等于基线」也不是「跨读取器相等」）：结构关系——`CaptureDescriptorTests:63,88`、`FieldDescriptorTests:78,83`、`AccessibleFunctionRecordTests:56,66`、`PropertyDescriptorTests:102,110`、`FunctionTypeMetadataTests:114-115`、`AsyncFunctionPointerTests:60,67`、`CoroFunctionPointerTests:134-144` 与各处 `MemoryLayout<…>.size` 等式；地址与偏移的关系——`MethodDescriptorTests`、`ResilientWitnessTests`、`ProtocolRequirementTests`（8 条）、`MethodOverrideDescriptorTests`（6 条）、`ResilientClassMetadataPatternTests`；手写常量——`KeyPathComponentHeaderTests`（22 条）、`KeyPathStoredFieldOffsetTests`、`ValueWitnessFlagsTests`、`FieldRecordFlagsTests`、`GenericRequirementFlagsTests`、`ProtocolRequirementFlagsTests`、`ExtraClassDescriptorFlagsTests`、`ProtocolDescriptorRefTests`、`MetadataRequestTests`（14 条）、`TypeLayoutTests`（16 条）、`ClassMetadataBoundsProtocolTests`（9 条）；名字、kind、谓词——`StructMetadataProtocolTests:40`、`ValueMetadataProtocolTests:46`、`EnumMetadataProtocolTests:48`、`MetadataProtocolTests`（14 条）、`GenericContextTests`（16 条）、`KeyPathComputedPropertyBodyTests`、`ValueWitnessTableTests`、`MangledNameTests`、`MetadataSourceRecordTests`。
- 这套体系的依赖方只在本仓库：`BaselineFixturePicker` 只被 104 个套件和 80 个生成器用；`*Baseline` 类型只被宏和套件用；`SwiftSectionFixtureSupport`、`SwiftSectionTestingSupport`、`SwiftSectionTestingMacros` 都不是 product（`Package.swift:1573-1599` 的 products 只有库与 `swift-section`），下游仓库看不到。MachOKitExtensions 里没有任何基线相关代码，它的 `MachOFixtureTests` 还被它自己的测试使用，不受影响。dump 快照另有一套同名不同源的 `registeredTestMethodNames`（`Tests/SwiftDumpTests/Snapshots/SymbolTestsCoreDumpSnapshotTests.swift:18` 与 `SymbolTestsCoreCoverageInvariantTests.swift:34`），与本提案无关。
- CI 只按 `--filter` 名单跑（`.github/workflows/macOS.yml:126`），名单里有 5 个夹具套件（`MethodDescriptorTests`、`MethodOverrideDescriptorTests`、`MethodDefaultOverrideDescriptorTests`、`ProtocolRequirementTests`、`ResilientWitnessTests`），没有覆盖检查。`ContinuousIntegrationTestFilterTests` 会在名单里的名字找不到套件时失败。

**fixture 现在怎么编、怎么找**

- `Tests/Projects/SymbolTests/SymbolTests.xcodeproj` 有三个 framework target：`SymbolTestsHelper`（1 个文件，39 行）、`SymbolTestsCore`（64 个文件，依赖并链接 Helper，用 Embed Frameworks 把 Helper 拷进自己的 `Versions/A/Frameworks/`）、`SymbolTests`（105 行，依赖并嵌入 Core；只在 `ExclusiveImageAccessKeyTests` 里作为名字出现，没有测试加载它）。没有 ObjC、bridging header、modulemap 或资源。
- 本机构建日志（`DerivedData/SymbolTests/Logs/Build/ED54CF3F….xcactivitylog`）里的 swiftc 参数：`-module-name SymbolTestsCore -O -whole-module-optimization -enable-library-evolution -swift-version 5 -target arm64-apple-macos26.0 -g -emit-module -emit-module-interface-path … -disable-cmo -emit-objc-header -enable-bare-slash-regex -enable-experimental-feature DebugDescriptionMacro`，加 `SWIFT_APPROACHABLE_CONCURRENCY` 展开的六个 upcoming feature（`DisableOutwardActorInference`、`GlobalActorIsolatedTypesUsability`、`InferIsolatedConformances`、`InferSendableFromCaptures`、`MemberImportVisibility`、`NonisolatedNonsendingByDefault`）。链接：`-dynamiclib -fobjc-link-runtime -install_name @rpath/SymbolTestsCore.framework/Versions/A/SymbolTestsCore -framework SymbolTestsHelper -Xlinker -rpath @executable_path/../Frameworks -Xlinker -rpath @loader_path/Frameworks -Xlinker -reproducible`。两个 `@available`（`BasicTypes.swift:3` 的 macOS 15、`GenericValueParameters.swift:17` 的 macOS 26）依赖部署目标。
- 路径写死在 `Sources/TestSupport/SwiftSectionFixtureSupport/MachOFileName+SymbolTests.swift:10-25`（`DerivedData/SymbolTests/Build/Products/Release/<P>.framework/Versions/A/<P>`），另有四处手拼同一路径：`Tests/SwiftSectionKitTests/Support/FixtureFiles.swift:16`、`Tests/CrossReferenceAnalysisTests/StandaloneImageTests.swift:19`、`Tests/SwiftLayoutTests/DependencyClosureTests.swift:30`、`Tests/SwiftLayoutTests/DependencyClosureLayoutTests.swift:48`。install name 写死在 `DependencyClosureTests.swift:34`、`Tests/SwiftInterfaceTests/SwiftInterfaceBuilderDependenciesTests.swift:54`。Helper 由 dyld 经 Core 的 `@loader_path/Frameworks` 找到嵌入的副本，`DependencyClosureLayoutTests.swift:73` 依赖这一点。
- 214 个测试文件经基类加载 fixture，另有约 40 个文件经文件名直接读（`SwiftSectionKitTests` 7、`SwiftSymbolsTests` 5、`SwiftDumpTests` 4、IntegrationTests 5 等）。`SymbolIndexDemangledIndexTests.swift:136-143` 是一个在 exit test 子进程里读 fixture 的测试。
- `Scripts/build-test-fixtures.sh:21-28` 的 `-derivedDataPath` 与测试找的路径不一致（产物落到 `DerivedData/Build/…`），AGENTS.md 里的命令才是对的。

**上游能力**

- MachOKitExtensions 的 `FixtureCompiler`（3.4.0，`Sources/TestSupport/MachOFixtureSupport/FixtureCompiler.swift`）只出 `lib<name>.dylib`，模块名等于产物名，install name 固定为 `@rpath/lib<name>.dylib`，不能把 `-emit-module` 输出到调用方指定的目录，缓存是进程内字典、产物在进程退出时删掉，所以 exit test 子进程会重编。0104 提案（`:87`、`:387-393`）明确把 SymbolTestsCore 专用的东西排除在外，并把「模块名参数、编译前可知的产物目录、后处理步骤」列为以后的次版本工作。

**实测**

- **直接用 swiftc 编 fixture**（2026-12-05，Ultra，Swift 6.4.2 / Xcode 27.2，参数照上面的构建日志，产物在 `/Volumes/DerivedData/Agents.noindex/claude/Probes/SymbolTestsSwiftcBuild/`）：Helper 与 Core 都编过；Core 耗时 5.2 秒（user 4.9 秒）。
- **位置能不能挂到符号上**：在与基线对得上的那份 fixture（`StructsO10StructTestVMn` 在 `0x4503c`，与 `StructDescriptorBaseline.structTest.offset` 一致）上，基线里 122 个非零位置：70 个正好落在符号上（`…VMn`、`…lMp`、`…FTq`、`…MP`、`…Tn` 等）；28 个在同段内某个符号之后，且那个符号就是包含它的记录（泛型上下文在 `…VMn + 0x1c`、字段记录在 `…VMF + 0x10`、属性描述符的 body 在 `…MV + 0x4`、关联类型记录在 `…MA + 0x10`）；其余 13 个落在本身没有符号的段里——`__swift5_capture` 8 个、`__swift5_acfuncs` 2 个、`__swift5_mpenum`、`__swift5_protos`、`__swift5_types` 各 1 个。
- **fixture 的符号覆盖**：没有 strip，保留 6,607 个 local 符号；按种类有 383 个 `Mn`（类型描述符）、485 个 `MV`（属性描述符）、436 个 `MF`（字段描述符）、180 个 `Mc`（遵循描述符）、51 个 `Mp`、332 个 `Tq`、45 个 `TL`、40 个 `Tu`、68 个 `MA`、106 个 `MP`、68 个 `Mr`。
- **非位置值跨工具链稳定**：见动机第一段——Xcode 27.2 与 26.6 编的 fixture，基线里非位置值全同，dump 与 interface 快照全过。
- **未验证（推测）**：用 swiftc 现编、而非 Xcode 编出的 fixture，dump 与 interface 快照是否逐字节不变。链接参数与 STABS 的有无会影响成员顺序（AGENTS.md：去掉 STABS 会让 42 个快照重排），现编器保留 `-g` 与 `-Xlinker -reproducible`，但仍可能要重录一次快照，留到第 4 步实测。

## 提议方案

一个改动、四个落地步骤（第 1–3 步合起来是遍历器与快照，第 4 步是现编）：

1. **位置写成符号。** 新增 `FixturePositionSymbolizer`：对 fixture 里的一个位置，先找同段内不在它之后的最近符号，且该符号是包含这个位置的那条记录的符号时，写成 `<symbol> + 0x<delta>`（delta 为 0 时省略）；所在段的记录本身没有符号时，写成 `<section>[<index>] + 0x<delta>`，`index` 是遍历器在那个段里数到的第几条记录；位置为 0 或指针为空写成 `none`。快照里只出现这种写法，不出现裸十六进制位置。
2. **遍历器取代生成器、基线和挑样本的代码。** 新增 `ABIRecordWalker`：按记录族（类型与上下文描述符、协议、遵循、关联类型、builtin 类型、字段描述符、捕获描述符、多 payload 枚举、可访问函数、运行时 metadata）从 fixture 取出**全部**记录，每个 ABI 模型类型一个 `describe(_:)` 函数，把这个类型的每个公开成员读一遍，结果记成 `ABIRecord`（字段名加值；位置值单独标成 `.position`，抛错记成 `.failure`，不中断遍历）。快照测试 `ABIModelSnapshotTests` 对每个记录族：文件、镜像两种读取器各遍历一次，两份结果用符号写法渲染成文本后要求逐字相同，再把文件读取器的文本与入库快照比对（进程内指针形式的读取不在遍历器里，另由 `Semantics/InProcessContextReadingTests` 比对，见决策日志）。运行时 metadata 族只能由镜像读取器经 fixture 类型的 metadata accessor 拿到，单独成一份快照，只写 fixture 决定的值（kind、flags、大小、步长、对齐、字段偏移），不写指向系统库的指针。
3. **各 Swift 版本共用一套快照。** 基准快照在 CI 的工具链上录。某个工具链确实编出了不同的元数据时，只为不同的那几条记录写一份覆盖文件（`<族>.swift-<主>.<次>.txt`，只含差异记录），比对时先按记录身份用覆盖替换再比；录制模式在非基准工具链上只写差异记录。
4. **覆盖检查改为扫描遍历器。** 期望集合仍由 `PublicMemberScanner` 给出；「已覆盖」改为两个来源的并集：`WalkerCoverageScanner` 从遍历器源码里每个 `describe(_ value: T…)` 的函数体收集 `value.<成员>` 访问，以及保留下来的手写套件经 `HandWrittenCoverage` 声明的成员（扫描器核对每个声明的成员确实在那个文件里被访问）。白名单与 `SentinelReason` 保留，只用于确实没法测的成员。19 个空测试删除；23 个 flag 解码测试改成普通单元测试（手写常量，不再生成）；16 个运行时 metadata 套件保留，基线字面量就地改成手写常量；前期调研列出的手写语义断言按主题合并成少数几个文件。
5. **删除旧体系。** 删 170 个生成器、171 个基线文件、`BaselineGenerator`、`BaselineFixturePicker`、`BaselineEmitter`、`baseline-generator` 可执行 target、`regen-baselines` 插件、`SuiteBehaviorScanner`、`FixtureSuite` 协议、`@FixtureSuite` 宏及其 target 与测试，以及被遍历器取代的套件。CI 名单去掉 5 个旧套件，加上快照测试、覆盖检查和新的语义测试。
6. **fixture 在测试时现编。** 新增 `SymbolTestsFixtureBuild`：按「两个源码目录的全部文件内容 + 编译参数 + `xcrun swiftc --version` + SDK 版本」算 SHA-256 作缓存键，键对应的目录不存在时，用 `xcrun swiftc` 照现在 Xcode 的参数先编 Helper、再编 Core，拼成与今天相同的 framework 布局（Core 的 `Versions/A/Frameworks/` 嵌 Helper，install name 不变），先编到临时目录再原子改名；进程内一把锁、进程间一个 `flock`，exit test 子进程与并行进程都复用磁盘上的产物。`MachOFileName.SymbolTestsCore` / `.SymbolTestsHelper` 指向这个产物，第一次被取用时触发编译，编译失败时 `FixtureLoadError` 带出编译器输出。缓存默认放在 `Tests/Projects/SymbolTests/.build/`（不进 git），环境变量 `SYMBOL_TESTS_FIXTURE_CACHE` 可以改到别处，agent 用它把产物放进自己的 `/Volumes/DerivedData/Agents.noindex/<agent>/` 目录。删掉 Xcode 工程、`SymbolTests` 那个 framework 的源码、`Scripts/build-test-fixtures.sh` 与 CI 里构建、缓存、补链接 fixture 的步骤。

### 非目标

- 不把那 24 个测试时现编的小 fixture 并回 SymbolTestsCore：它们大多要特殊的编译方式（strip、改字节、另一种语言），本提案只是让 SymbolTestsCore 重新可以随便加类型。
- 不改 dump 与 interface 快照测试本身；第 4 步若因编译方式不同而重排了成员顺序，只重录、不改测试。
- 不改 MachOKitExtensions，也不扩展它的 `FixtureCompiler`。
- 不改 `Models/` 的任何公开 API。
- 不追求用 Swift 运行时当所有值的标准答案；运行时 metadata 族只是把它已经能拿到的值写进快照。
- 不支持 arm64 以外的架构（fixture 现在就只编 arm64）。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/TestSupport/SwiftSectionFixtureSupport/ABIRecordWalk/FixturePosition.swift` · `FixturePosition` | 新增 | `.symbol(name:delta:)` / `.sectionRecord(section:index:delta:)` / `.none` 与文本写法 | 位置的符号写法 | 1 |
| `…/ABIRecordWalk/FixturePositionSymbolizer.swift` · `FixturePositionSymbolizer` | 新增 | 读 fixture 的符号表与段表，按「同段、包含它的记录」规则把位置转成 `FixturePosition` | 位置不随编译器挪动 | 1 |
| `…/ABIRecordWalk/ABIRecord.swift` · `ABIRecord`、`ABIRecordField`、`ABIRecordValue`、`ABIRecordFamily` | 新增 | 记录模型、值的种类（位置、整数、flags、布尔、文本、失败）与记录族 | 遍历器的产物，跨读取器比较的单位 | 1 |
| `…/ABIRecordWalk/ABIRecordRenderer.swift` · `ABIRecordRenderer` | 新增 | 把 `[ABIRecord]` 用符号写法渲染成稳定排序的文本 | 快照的文本形式 | 1 |
| `…/ABIRecordWalk/ABIRecordWalker.swift` · `ABIRecordWalker` | 新增 | 按记录族取出全部记录并分派给 `describe(_:)`；记下每段的记录起点供符号化 | 取代生成器与挑样本 | 1 |
| `…/ABIRecordWalk/Describers/*.swift` | 新增 | 每个 `Models/` 子目录一个文件，每个模型类型一个 `describe(_:)` | 覆盖检查扫描的对象 | 1–2 |
| `…/ABIRecordWalk/ABIModelSnapshotStore.swift` · `ABIModelSnapshotStore` | 新增 | 读取基准快照并套用 `<族>.swift-<主>.<次>.txt` 覆盖，录制时在非基准工具链上只写差异记录；对不上时把读到的文本留在 `<族>.swift-<版本>.actual.txt`（实现时并进了快照存储，没有单独的 `ToolchainSnapshotOverrides`） | 各版本共用一套快照 | 1–2、4 |
| `Tests/MachOSwiftSectionTests/ABIModelSnapshots/ABIModelSnapshotTests.swift` | 新增 | 每个记录族一个参数化 `@Test`：跨读取器相等 + 比快照 | 新的主测试 | 1–2 |
| `Tests/MachOSwiftSectionTests/ABIModelSnapshots/__Snapshots__/ABIModelSnapshotTests/*.txt` | 新增 | 每个记录族一份文本快照 | 取代 `__Baseline__` | 1–2 |
| `Tests/MachOSwiftSectionTests/ABIModelSnapshots/FixturePositionSymbolizerTests.swift` | 新增 | 符号化规则的单元测试 | 符号写法本身要可信 | 1 |
| `Sources/TestSupport/SwiftSectionFixtureSupport/Coverage/WalkerCoverageScanner.swift` | 新增 | SwiftParser 扫描 `describe(_:)` 收集成员访问 | 覆盖检查的新来源 | 2 |
| `…/Coverage/HandWrittenCoverage.swift` · `HandWrittenCoverage` | 新增 | 手写套件声明 `testedTypeName` 与 `coveredMemberNames` 的协议 | 运行时 metadata 等手写套件仍计入覆盖 | 2 |
| `…/Coverage/SuiteBehaviorScanner.swift` · `FixtureSuite.swift` | 删除 | 被上面两项取代 | — | 3 |
| `…/Coverage/PublicMemberScanner.swift`、`MethodKey.swift`、`CoverageAllowlist.swift` | 保留 | 期望集合与白名单原样沿用 | — | — |
| `Tests/MachOSwiftSectionTests/Fixtures/MachOSwiftSectionCoverageInvariantTests.swift` → `Tests/MachOSwiftSectionTests/ABIModelSnapshots/ABIModelCoverageTests.swift` | 删除 / 新增 | 旧检查删除，新检查的已覆盖集合为 `WalkerCoverageScanner ∪ HandWrittenCoverage`；失败四种：missing、白名单条目已被覆盖（标着「要扩 fixture」的除外）、手写声明的成员已不存在、手写声明的成员文件里没读 | 新的覆盖来源 | 2、3 |
| `Tests/MachOSwiftSectionTests/Fixtures/CoverageAllowlistEntries.swift` | 修改 | 删去不再存在的 sentinel 条目，只留确实没法测的成员 | 19 个空测试删除后白名单随之收缩 | 3 |
| `Tests/SwiftSectionTestingSupportTests/Coverage/*` | 修改 | 删 `SuiteBehaviorScannerTests` 与样本，加 `WalkerCoverageScannerTests` | 扫描器换了 | 2–3 |
| `Tests/MachOSwiftSectionTests/Semantics/RecordLayoutRelationTests.swift` | 新增 | 迁入结构关系断言（捕获、字段、可访问函数、属性 body、函数类型参数、async 函数指针、`MemoryLayout` 等式） | 保留真有语义的检查 | 3 |
| `Tests/MachOSwiftSectionTests/Semantics/ImplementationAddressTests.swift` | 新增 | 迁入实现地址与偏移的关系（方法、resilient witness、协议要求默认实现、override） | 同上 | 3 |
| `Tests/MachOSwiftSectionTests/Semantics/FlagDecodingTests.swift` | 新增 | 合并 23 个 flag 解码套件与各处 flag / kind 手写常量 | 同上；不再生成 | 3 |
| `Tests/MachOSwiftSectionTests/Semantics/MetadataPredicateTests.swift` | 新增 | 迁入名字、kind、谓词断言（`MetadataProtocol`、`GenericContext`、`ValueWitnessTable` 等） | 同上 | 3 |
| 16 个运行时 metadata 套件（`TupleTypeMetadataTests` 等） | 修改 | 去掉 `@FixtureSuite`，遵循 `HandWrittenCoverage`，基线字面量改成手写常量 | 运行时专有，遍历器拿不到 | 3 |
| `Tests/MachOSwiftSectionTests/Fixtures/FunctionPointer/CoroFunctionPointerTests.swift` | 修改 | 改遵循 `HandWrittenCoverage` | 自编夹具，保留 | 3 |
| `Tests/MachOSwiftSectionTests/Fixtures/**` 其余套件（约 150 个） | 删除 | 被遍历器快照或语义测试取代 | — | 3 |
| `Tests/MachOSwiftSectionTests/Fixtures/__Baseline__/`（171 个文件） | 删除 | 被快照取代 | — | 3 |
| `Sources/TestSupport/SwiftSectionFixtureSupport/Baseline/`（生成器、`BaselineGenerator`、`BaselineFixturePicker`、`BaselineEmitter`） | 删除 | 被遍历器取代 | — | 3 |
| `Sources/Executables/baseline-generator/`、`Plugins/RegenerateBaselinesPlugin/` | 删除 | 快照由测试自己录 | — | 3 |
| `Sources/TestSupport/SwiftSectionTestingMacros/`、`…/SwiftSectionTestingSupport/FixtureSuiteMacro.swift`、`Tests/SwiftSectionTestingMacrosTests/` | 删除 | `@FixtureSuite` 只服务于基线套件 | — | 3 |
| `Package.swift` | 修改 | 删 `baseline-generator`、`RegenerateBaselinesPlugin`、`SwiftSectionTestingMacros`、`SwiftSectionTestingMacrosTests` 及引用；`MachOSwiftSectionTests` 加 `SnapshotTesting` 依赖与快照目录 `exclude` | 目标增删 | 3 |
| `.github/workflows/macOS.yml` | 修改 | 第 3 步：`--filter` 去掉 5 个旧套件，加 `ABIModelSnapshotTests`、`ABIModelCoverageTests`、`SymbolTestsFixtureBuildTests` 与五个语义套件；第 4 步：删 fixture 的构建、缓存、补链接与日志上传步骤 | CI 跟随 | 3、4 |
| `Sources/TestSupport/SwiftSectionFixtureSupport/SymbolTestsFixtureBuild.swift` · `SymbolTestsFixtureBuild` | 新增 | 算缓存键、加锁、两次 swiftc、拼 framework 布局、原子改名、报告失败 | fixture 现编 | 4 |
| `…/MachOFileName+SymbolTests.swift`、`…/MachOImageName+SymbolTests.swift` | 修改 | 指向 `SymbolTestsFixtureBuild` 的产物；删 `.SymbolTests` | 唯一的 fixture 位置来源 | 4 |
| `…/FixtureLoadError.swift` | 修改 | 提示改为带出编译器输出，不再教人跑 xcodebuild | 失败原因变了 | 4 |
| `Tests/SwiftSectionKitTests/Support/FixtureFiles.swift`、`Tests/CrossReferenceAnalysisTests/StandaloneImageTests.swift`、`Tests/SwiftLayoutTests/DependencyClosureTests.swift`、`Tests/SwiftLayoutTests/DependencyClosureLayoutTests.swift` | 修改 | 手拼路径改用 `MachOFileName` 的 URL | 路径只定义一处 | 4 |
| `Tests/SwiftSectionTestingSupportTests/ExclusiveImageAccessKeyTests.swift` | 修改 | 不再用 `.SymbolTests` | 那个 framework 删除 | 4 |
| `Tests/SwiftSectionTestingSupportTests/SymbolTestsFixtureBuildTests.swift` | 新增 | 缓存键、复用、并发、失败报告的测试 | 现编器本身要可信 | 4 |
| `Tests/Projects/SymbolTests/SymbolTests.xcodeproj`、`Tests/Projects/SymbolTests/SymbolTests/` | 删除 | 编译参数只在现编器里定义一份 | — | 4 |
| `Tests/Projects/SymbolTests/SymbolTestsCore/*.swift`、`SymbolTestsHelper/*.swift` | 保留 | 源码不动 | — | — |
| `Scripts/build-test-fixtures.sh` | 删除 | 不再需要手动编 | — | 4 |
| `.gitignore` | 修改 | 加 `Tests/Projects/SymbolTests/.build/`；`DerivedData` 与 `xcworkspace` 两行随工程删除 | 新缓存位置 | 4 |
| `Tests/SwiftDumpTests/Snapshots/__Snapshots__/`、`Tests/SwiftInterfaceTests/Snapshots/__Snapshots__/` | 可能修改 | 现编若改变成员顺序则重录一次 | 编译方式不同（推测，第 4 步实测） | 4 |
| `AGENTS.md`（`CLAUDE.md` 是它的链接） | 修改 | 构建命令块（删 fixture 的 xcodebuild 与 `regen-baselines`，加快照录制写法）；「a snapshot or baseline test just went red」改写（过期、缺失、设置漂移三条不复存在，换成「快照差异先看是不是工具链差异」）；「adding a public method under Models」整块改为「加 `describe` 里的一行并重录快照」；CoroutineAccessors 一条的理由改写；测试一节加 `SYMBOL_TESTS_FIXTURE_CACHE` | agent 默认会做错的地方变了 | 3、4 |
| `Documentations/Internal/FixtureTestingAndContinuousIntegration.md` | 修改 | 重写「ABI 覆盖层」「路径锚定」两节，「信任危机」一节加后记，CI 一节同步 | 实现说明 | 3、4 |
| `Documentations/Internal/ProjectMap.md:16`、`Documentations/Internal/Modules/README.md:51`、`Documentations/README.md` | 修改 | 去掉 `baseline-generator`、`regen-baselines` 入口，登记本提案 | 索引同步 | 3、4 |
| `Documentations/Glossary.md` | 修改 | 登记「ABI 记录遍历」「符号位置」两个术语 | 新术语 | 3 |
| `Documentations/Internal/ProjectEvolutionLog.md` | 修改 | 落地时加一节 | 账本 | 4 |
| `Sources/Declaration/SwiftDeclaration/Extensions/FieldRecord+DemangledType.swift` · `demangledTypeNode(in:)` | 修改 | 空的类型名（没有关联值的枚举 case）不再交给 demangler，直接给出空文本的 `.suffix` | swift-demangling 按上游规则拒绝空的类型 mangling 后，带这种 case 的枚举整个索引失败 | 5 |
| `Tests/SwiftInterfaceTests/PayloadlessEnumCaseTests.swift` | 新增 | 索引结果与 ABI 快照里 case 的 payload key | 上面修复的回归测试 | 5 |
| `Tests/SwiftLayoutTests/MalformedBinaryLayoutTests.swift` | 修改 | 溢出的 `InlineArray` 计数改为 demangle 后再换进去 | demangler 不再读超过 `Int32.max` 的数字 | 5 |
| `Tests/Projects/SymbolTests/` → `Tests/Projects/SwiftFixture/`（`SymbolTestsCore/` → `SwiftFixture/`，`SymbolTestsHelper/` → `SwiftFixtureDependency/`） | 改名 | 目录与模块名；`@_originallyDefinedIn` 的原模块名改为 `OriginalModule` | 旧名说明不了 fixture 如今的用途 | 5 |
| `SymbolTestsFixtureBuild` → `SwiftFixtureBuild`、`MachOFileName` / `MachOImageName` 的成员、四个以 fixture 命名的套件、CI 名单、`SYMBOL_TESTS_FIXTURE_CACHE` → `SWIFT_FIXTURE_CACHE` | 改名 | 构建器里的 core / helper 一并改为 fixture / dependency；测试里手写的 mangling 按新 fixture 的符号表重新对出（模块名的词变了，词替换跟着变），4 个私有 discriminator 按新模块名重算 | 同上 | 5 |
| `Package.swift`、`.github/workflows/macOS.yml`、`.github/workflows/release.yml`、`README.md`、`AGENTS.md` | 修改 | `swift-tools-version: 6.4`；CI 与 release 改用 `xcode-27` runner 与 Xcode 27.2；最低要求 Swift 6.4 / Xcode 27 | 两台开发机与 CI 用同一个工具链，基准可以在本机录 | 5 |
| `ABIModelSnapshotStore.baseCompilerVersion`、`ABIModelSnapshotTests.runtimeMetadata()` | 修改 | 基准改为 6.4，`.swift-6.4.txt` 三份覆盖并进基准后删除；运行时 metadata 按 macOS 大版本与小版本比对 | CI 的镜像是 macOS 27.0，本机 27.2，Swift 运行时随系统小版本变 | 5 |
| 全部快照 | 重录 | ABI 记录、dump、interface 快照在 Xcode 27.2 上重录 | 模块名变了 | 5 |

## 架构图

改了什么（前后对照）：

```text
BEFORE
  Tests/Projects/SymbolTests/SymbolTests.xcodeproj
      └─ xcodebuild (by hand / CI step) ─▶ DerivedData/…/SymbolTestsCore.framework   (gitignored, per machine)
                                                │
  baseline-generator (exe) ◀─ regen-baselines plugin
      └─ BaselineGenerator ─▶ 170 × <Type>BaselineGenerator ─▶ BaselineFixturePicker
                                    └─ BaselineEmitter.hex ─▶ __Baseline__/<Type>Baseline.swift (171, hex positions)
  Fixtures/ 170 × @FixtureSuite suites ─▶ acrossAllReaders ─▶ #expect(value == <Type>Baseline.entry.field)
  coverage: PublicMemberScanner  vs  registeredTestMethodNames (hand lists) + SuiteBehaviorScanner + allowlist

AFTER
  Tests/Projects/SymbolTests/{SymbolTestsHelper,SymbolTestsCore}/*.swift
+     └─ SymbolTestsFixtureBuild (xcrun swiftc, SHA-256 key, flock) ─▶ .build/<key>/SymbolTestsCore.framework
                                                │
+ ABIRecordWalker ─▶ describe(_:) per model type ─▶ [ABIRecord] per reader (file, image, in-process)
+     ├─ #expect(fileRecords == imageRecords [== inProcessRecords])
+     └─ ABIRecordRenderer + FixturePositionSymbolizer ─▶ text ─▶ __Snapshots__/<family>.txt (+ .swift-X.Y overrides)
+ Semantics/ 5 topic files (hand-written relations, flag constants, predicates, in-process reads)
  16 runtime-metadata suites (hand-written constants, HandWrittenCoverage)
  coverage: PublicMemberScanner  vs  + WalkerCoverageScanner ∪ HandWrittenCoverage + allowlist
- baseline-generator, regen-baselines, BaselineGenerator, 170 generators, BaselineFixturePicker,
- BaselineEmitter, __Baseline__, ~150 suites, SuiteBehaviorScanner, FixtureSuite, @FixtureSuite macro,
- SymbolTests.xcodeproj, Scripts/build-test-fixtures.sh, CI fixture build/cache/symlink steps
```

一次快照测试的数据流：

```text
ABIModelSnapshotTests.family(.protocols)
  ├─ MachOSwiftSectionFixtureTests.fixture
  │     └─ MachOFileName.SymbolTestsCore.url
  │           └─ SymbolTestsFixtureBuild.products()        // key exists? reuse : lock → swiftc ×2 → rename
  ├─ ABIRecordWalker(machO: machOFile).walk(.protocols)   ─┐
  ├─ ABIRecordWalker(machO: machOImage).walk(.protocols)  ─┼─ #expect(all equal)
  │                                                        │
  └─ ABIRecordRenderer.render(fileRecords,
         symbolizer: FixturePositionSymbolizer(machOFile, recordStarts: walker.recordStarts))
        └─ ABIModelSnapshotStore.check(text, family: .protocols, compilerVersion:)
              └─ assert text == expected   (record mode writes base, or only differing records)
```

## 详细设计

### 位置

```swift
/// Where a position in the SymbolTestsCore fixture lies, spelled so that it
/// does not move when another compiler lays the image out differently.
package enum FixturePosition: Hashable, Sendable, CustomStringConvertible {
    /// At or after the symbol of the record that holds it: `$s15SymbolTestsCore7StructsO10StructTestVMn + 0x1c`.
    case symbol(name: String, delta: Int)
    /// A record of a section whose records carry no symbol: `__swift5_capture[3] + 0x4`.
    case sectionRecord(section: String, index: Int, delta: Int)
    /// Offset zero, or a null relative pointer.
    case none
}

package struct FixturePositionSymbolizer: Sendable {
    /// `recordStarts` are the offsets at which the walker found each record, by section.
    package init(machOFile: MachOFile, recordStarts: [String: [Int]]) throws
    package func position(ofOffset offset: Int) -> FixturePosition
}
```

规则：取位置所在的段；在同段里找不在它之后的最近符号（`$s` 名字优先于 `l_`、`ltmp`、`___unnamed` 这类局部标号）；如果这个符号的偏移不小于「包含该位置的记录」的起点（记录起点来自 `recordStarts`；段不在 `recordStarts` 里时，符号所在即视为记录起点），写成 `.symbol`；否则写成 `.sectionRecord`，`index` 是该段 `recordStarts` 里不大于位置的最后一个起点的序号。读取器给出的位置都是相对镜像起点的偏移（dylib 的 `__TEXT` 在 0，文件与镜像两边一致），符号表一律取文件读取器的。

### 记录与遍历

```swift
package enum ABIRecordFamily: String, CaseIterable, Sendable {
    case contextDescriptors, protocols, protocolConformances, associatedTypes, builtinTypes,
         fieldDescriptors, captureDescriptors, multiPayloadEnums, accessibleFunctions,
         symbolNamedRecords, runtimeMetadata
}

package struct ABIRecord: Equatable, Sendable {
    /// The model type the record was read as (`StructDescriptor`).
    package var kind: String
    /// Where it lies — for a runtime-metadata record, where the type's
    /// descriptor lies; the renderer spells it as a `FixturePosition`.
    package var position: Int?
    /// Names a record further: the type a runtime-metadata record is of.
    package var label: String?
    package var fields: [ABIRecordField]
    package var children: [ABIRecord]
}

package struct ABIRecordField: Equatable, Sendable {
    package var name: String
    package var value: ABIRecordValue
}

package indirect enum ABIRecordValue: Equatable, Sendable {
    case position(Int)
    case signed(Int64), unsigned(UInt64)   // counts and sizes, in decimal
    case bits(UInt64)                      // flag words and raw values, in hex
    case boolean(Bool)
    case text(String)
    case list([ABIRecordValue])
    case record(ABIRecord)
    case absent
    case failure(String)                   // the read threw; the walk goes on
}

package struct ABIRecordWalker<MachO: MachOSwiftSectionRepresentableWithCache> {
    package init(machO: MachO)
    package func walk(_ family: ABIRecordFamily) -> [ABIRecord]
    /// Every record start the walk saw, by section — the symbolizer's input.
    package var recordStarts: [String: [Int]] { get }
}
```

每个模型类型一个 `describe`，形如：

```swift
extension ABIRecordWalker {
    func describe(_ descriptor: StructDescriptor) -> ABIRecord {
        makeRecord("StructDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }        // every scalar field; pointers left out
            record.value("numberOfFields") { descriptor.numberOfFields }
        }
    }
}
```

同一个成员的 `(in: machO)`、`(in: context)`、无参等重载按 `MethodKey` 规则算一个成员，`describe` 里调到任一个即算覆盖；需要上下文的成员一律走 `in: context`，三个读取器传各自的上下文。一个成员抛错时记 `.failure(String(describing: error))`，所以「某个读取方式开始抛错」会作为快照差异出现，而不是让整个族的测试中断；但快照里不许有这样的行（`ABIModelSnapshotTests` 断言），免得重录时把开始抛错的读法接受下来。顶层记录按标题（种类、符号写法的位置、标签）排序、标题相同再按全文排序，保证文本顺序与遍历顺序、编译器排布无关；子记录保持遍历顺序，它本身有含义。顶层标题必须唯一（同样由测试断言），工具链覆盖按它替换记录。

`runtimeMetadata` 族只在镜像读取器上遍历：对 fixture 里每个非泛型的类型调它的 metadata accessor，描述 metadata、value witness table 与类的 metadata；只写 fixture 决定的值，指向 fixture 之外的指针写成「outside the fixture image」。这一族读的是宿主进程里的 Swift 运行时：快照旁记下录制时的 macOS 大版本（`runtimeMetadata.host-macos.txt`），宿主大版本不同时（CI 跑的是旧一版）不比快照，只检查两次遍历相同、没有失败的读取、标题唯一。

### 快照与工具链覆盖

```swift
@Suite
final class ABIModelSnapshotTests: MachOSwiftSectionFixtureTests, @unchecked Sendable {
    @Test(arguments: ABIRecordFamily.readableFromEveryReader)
    func family(_ family: ABIRecordFamily) throws
    @Test func runtimeMetadata() throws
}

package struct ABIModelSnapshotStore {
    package static let baseCompilerVersion = "6.3"
    package static var fixtureCompilerVersion: String { get }   // what built the fixture
    package func check(_ actual: String, family: ABIRecordFamily,
                       compilerVersion: String = fixtureCompilerVersion,
                       environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Outcome
}
```

快照路径沿用 swift-snapshot-testing 的约定（`__Snapshots__/ABIModelSnapshotTests/<族>.txt`），比对自己实现（工具链覆盖要按记录替换），录制沿用它的变量（缺失即录，`SNAPSHOT_TESTING_RECORD=all` 全部重录）。`ABIModelSnapshotStore` 在比对前读取 `<族>.swift-<主>.<次>.txt`（版本取自编出 fixture 的编译器，即 `SymbolTestsFixtureBuild.Products.compilerVersion`），按顶层标题用覆盖文件里的记录替换基准里的同名记录，正文只有 `  <absent>` 的表示这个工具链上没有这条记录。在非基准工具链上录制时只写与基准不同的记录。对不上时把读到的文本留在 `<族>.swift-<版本>.actual.txt`（不进 git），CI 失败时上传。基准工具链 = CI 的 Xcode（目前 26.6）。

### 覆盖检查

```swift
package protocol HandWrittenCoverage {
    static var testedTypeName: String { get }
    static var coveredMemberNames: Set<String> { get }
}

package struct WalkerCoverageScanner {
    package init(walkerSourceRoot: URL)
    /// Every (type, member) a `describe(_ value: T…)` body reads off `value`.
    package func coveredKeys() throws -> Set<MethodKey>
}
```

`everyPublicMemberIsCovered`：`expected = PublicMemberScanner(Models) − allowlist`，`covered = WalkerCoverageScanner.coveredKeys() ∪ handWritten`；失败三种：missing（`expected − covered`）、extra（`covered − expected − allowlist`，即遍历器或手写声明里出现了已不存在的成员）、`handWrittenDeclarationMismatch`（手写套件声明的成员在那个文件里没有被访问）。`HandWrittenCoverage` 的成员由扫描器读源码里的字面量取得，不必运行测试。

### fixture 现编

```swift
package enum SymbolTestsFixtureBuild {
    package struct Products: Sendable {
        package let coreBinary: URL        // …/SymbolTestsCore.framework/Versions/A/SymbolTestsCore
        package let helperBinary: URL      // …/SymbolTestsHelper.framework/Versions/A/SymbolTestsHelper (top level copy)
        package let compilerVersion: String
    }
    /// Builds the fixture for the toolchain `xcrun swiftc` resolves to, once per
    /// source and compiler; every later call, in any process, reuses it.
    package static func products() throws -> Products
}
```

- 缓存键：SHA-256，输入依次是两个源码目录里按相对路径排序的文件路径与内容、编译参数表、构建配方（`recipeVersion`、两个模块名、install name 与 Core 的 rpath 等链接参数）、`xcrun swiftc --version` 的输出、`xcrun --show-sdk-version`。改了构建步骤而编译参数表看不出来时，调高 `recipeVersion`。
- 编译参数（与原 Xcode 构建一致）：`-O -whole-module-optimization -num-threads 8 -enable-library-evolution -disable-cmo -swift-version 5 -target arm64-apple-macos26.0 -g -enable-bare-slash-regex -enable-experimental-feature DebugDescriptionMacro` 与六个 upcoming feature；源文件按不区分大小写的顺序传入。`-num-threads` 与源文件顺序让产物与 Xcode 的逐符号一致（见决策日志）。Helper 加 `-emit-module -emit-module-path <modules>/SymbolTestsHelper.swiftmodule`；Core 加 `-I <modules>`、链接 Helper 的二进制；两者都 `-emit-library`、`-Xlinker -install_name -Xlinker @rpath/<P>.framework/Versions/A/<P>`、`-Xlinker -reproducible`，Core 再加 `-Xlinker -rpath -Xlinker @loader_path/Frameworks`。签名用链接器默认的 ad-hoc 签名。
- 布局：`<key>/SymbolTestsCore.framework/Versions/{A,Current→A}`、顶层 `SymbolTestsCore → Versions/Current/SymbolTestsCore`、`Versions/A/Frameworks/SymbolTestsHelper.framework/…`；另在 `<key>/SymbolTestsHelper.framework/` 放一份顶层副本，供直接读 Helper 文件的测试用。install name 与原来相同，写死 install name 的两处测试不用改。`<cache>/latest` 链到最近一次用到的构建，供手动跑 CLI。
- 并发：每个缓存目录一把进程内锁；进程间对 `<cache>/<key>.lock` 取 `flock`；拿到锁后先看 `<key>` 是否已被别的进程编好，再删掉同键被中断的构建留下的 `<key>.partial-*`，编到 `<key>.partial-<pid>-<uuid>`，成功后整目录改名（同名的不完整目录先删）。
- 编译器版本：报告 `<key>/compiler-version.txt` 记下的版本；平时就是当前编译器，手放进键目录的另一工具链的构建借此被当作那个工具链（录基准用，见实现说明）。
- 失败：编译器输出写进 `<cache>/<key>.failure.log`；进程内记住这次失败（`standardProducts`），`MachOFileName.SymbolTestsCore` 指向一个不存在的路径，`FixtureLoadError` 从记住的失败里带出编译器输出。
- 位置：`SYMBOL_TESTS_FIXTURE_CACHE` 未设置时用 `<package root>/Tests/Projects/SymbolTests/.build/`；不清理旧键（几 MB 一份），由人手动删。

## 替代方案考量

- **只把基线里的位置改成符号写法，保留生成器、基线与套件。** 能消掉 195 处红，但要改约 75 个生成器和 69 个套件，而且三件套的结构、手写注册名单和凑数测试都还在。用户选择把它并进遍历器一起做，不做之后会被删掉的改动。
- **每个 Swift 版本各一套快照。** 每加一个工具链就要多录、多审一整套；实测两个工具链的非位置值全同，没有必要。用户选择共用一套、差异按记录单独记。
- **只在 CI 的工具链上比快照。** 本机全量就失去了对快照的检查，而本机正是先发现问题的地方。
- **改用代码覆盖率保证「每个公开成员都被测到」。** 被执行不等于被断言，且要在 CI 里多一个带 `--enable-code-coverage` 的步骤；遍历器把读到的每个值写进快照，扫描遍历器源码就能同时保证「执行了」和「断言了」。用户选择扫描遍历器。
- **取消覆盖检查。** 2026-05-05 的教训是没有机械检查时覆盖会悄悄失真（当时 40% 的「已覆盖」方法其实是空测试）；保留它的成本在新结构下很低。
- **扩展 MachOKitExtensions 的 `FixtureCompiler`。** 要加 framework 输出、指定模块输出目录、链接另一个产物、跨进程缓存四项能力并先发版；0104 提案明确把 SymbolTestsCore 专用的需求排除在外。用户选择把现编器放在本仓库。
- **把 SymbolTestsCore 做成本包的 SwiftPM target。** `swift test` 会把它静态链进测试进程（再 dlopen 一份就有两份同名 Swift 类型）；debug 配置下是 `-Onone`；library evolution 要 `unsafeFlags`；包的平台下限是 macOS 10.15 而 fixture 要 26.0；Tuist 模式还会给它补 product。放弃。
- **保留 Xcode 工程用于浏览和手动编译。** 编译参数会有两份定义、各自漂移；看源码直接打开目录即可。用户选择删除。
- **把 SymbolTestsCore 拆成按主题的多个 fixture。** 牵一发动全身的根源是位置写死，不是 fixture 太大；位置改成符号写法后，加类型只影响新类型所在的记录。dump 与 interface 的整模块快照也需要一个大 fixture。
- **以 Swift 运行时为所有值的标准答案。** 只有进程内 metadata 能这样做，描述符层面的值运行时不暴露；留作以后在运行时 metadata 族里逐步加强。

## 影响

### 源码兼容性（source compatibility）

纯新增 / 内部改动。改的全是测试支持 target（`SwiftSectionFixtureSupport`、`SwiftSectionTestingSupport`、`SwiftSectionTestingMacros`）、测试 target 与 CI，它们都不是 product；`Models/` 与各库的公开 API 不变。

### ABI 兼容性（条件项）

不适用 —— 本库以 SPM 源码分发，使用方每次重新编译。

### 下游影响

- 本仓库：`MachOSwiftSectionTests` 大幅重组；`SwiftSectionTestingSupportTests` 换扫描器测试；`SwiftSectionTestingMacrosTests` 删除；读 fixture 的其余测试 target 只改路径来源（四处手拼路径）。dump 与 interface 快照可能重录一次（推测，第 4 步实测）。
- 维护流程：不再需要用 Xcode 编 fixture；给 `Models/` 加公开方法改为「在对应 `describe` 里加一行、重录快照」；fixture 源码一改，下次测试自动重编。agent 跑测试时设 `SYMBOL_TESTS_FIXTURE_CACHE` 把产物放进自己的目录。
- CI：去掉 fixture 的构建、缓存与补链接步骤（每次运行多花约十几秒现编，3 核 runner 上可能更久）；新快照测试与覆盖检查进入合并闸门。
- 风险：运行时 metadata 族依赖宿主 OS 的 Swift 运行时，换宿主 OS 大版本时可能出现差异，届时按工具链覆盖的同样办法记录或把对应值移出快照；现编产物与 Xcode 产物的细微差异（链接参数、签名方式）只会影响位置，而位置已不再被写死。
- 跨仓库：无。MachOKitExtensions、MachOObjCSection、RuntimeViewer、MachOKitUI 都不受影响。

### 文档与示例

AGENTS.md 四处（构建命令块、快照变红的排查、给 `Models/` 加公开方法的流程、CoroutineAccessors 的理由）与测试一节；`FixtureTestingAndContinuousIntegration.md` 的「ABI 覆盖层」「路径锚定」两节重写、「信任危机」一节加后记、CI 一节同步；`ProjectMap.md`、`Modules/README.md`、`Documentations/README.md` 的索引行；术语表加两个术语。随库发布的 swift-section skill 不涉及。

## API 演进与废弃策略

不适用：被删除的都是 package 内部的测试支持代码，没有外部使用方，直接删除，不留废弃期，也不需要 semver 版本跃迁。

## 落地步骤

1. **骨架：符号化、记录模型与第一个记录族**（2026-12-05 完成：`ABIModelSnapshotTests`、`FixturePositionSymbolizerTests`、`ABIRecordWalkSupportTests` 11 个测试通过；第一个记录族只描述了 `ContextDescriptorWrapper` 与 `StructDescriptor`，其余描述函数随第 2 步补齐）—— 改动地图里 `FixturePosition`、`FixturePositionSymbolizer`、`ABIRecord*`、`ABIRecordRenderer`、`ABIRecordWalker`、`contextDescriptors` 族的 `describe`、`ABIModelSnapshotTests`、`FixturePositionSymbolizerTests`。旧体系原样保留、并行运行。
   - 行为：`aRecordWithItsOwnSymbolReadsAsThatSymbol`
   - 行为：`aTrailingRecordReadsAsItsOwnersSymbolPlusDelta`
   - 行为：`aRecordOfASectionWithoutSymbolsReadsAsItsIndex`
   - 行为：`aZeroOffsetReadsAsNone`
   - 行为：`theFileAndImageReadersProduceTheSameContextDescriptorRecords`
   - 行为：`contextDescriptorsMatchTheirSnapshot`
   - 行为：`aThrowingMemberIsRecordedAsAFailureAndTheWalkGoesOn`
2. **遍历器覆盖全部记录族，覆盖检查换来源**（2026-12-05 完成：11 个记录族的快照与 `ABIModelCoverageTests` 通过，快照里没有 `<error:` 行）—— 其余 `describe`、`runtimeMetadata` 族、`ABIModelSnapshotStore` 的工具链覆盖、`WalkerCoverageScanner`、`HandWrittenCoverage`、`ABIModelCoverageTests`（取代 `MachOSwiftSectionCoverageInvariantTests`）、`WalkerCoverageScannerTests`。旧套件仍在，新覆盖检查与旧检查同时运行。
   - 行为：`everyFamilyMatchesItsSnapshot`
   - 行为：`theReadersAgreeOnEveryFamilyTheyCanRead`
   - 行为：`runtimeMetadataOfTheFixtureTypesMatchesItsSnapshot`
   - 行为：`aToolchainOverrideReplacesOnlyTheRecordsItNames`
   - 行为：`recordingOnAnotherToolchainWritesOnlyTheDifferingRecords`
   - 行为：`everyPublicMemberIsDescribedOrHandWritten`
   - 行为：`aDescriberReadingAMemberThatNoLongerExistsFailsAsExtra`
   - 行为：`aHandWrittenDeclarationNamingAnUnreadMemberFails`
3. **迁移手写语义测试，删除旧体系**（2026-12-05 完成：`MachOSwiftSectionTests` 与 `SwiftSectionTestingSupportTests` 共 316 个测试通过；`Semantics/` 实为五个文件，另有 `InProcessContextReadingTests`；`AGENTS.md` 与文档随第 4 步一起提交）—— `Semantics/` 四个文件、16 个运行时 metadata 套件与 `CoroFunctionPointerTests` 改遵循 `HandWrittenCoverage`、删除生成器 / 基线 / picker / emitter / 可执行 target / 插件 / 宏 / `SuiteBehaviorScanner` / 约 150 个套件、收缩白名单、`Package.swift`、CI 名单、AGENTS.md 与文档、术语表。
   - 行为：`consecutiveCaptureDescriptorsAreSpacedByTheirSize`（及其余迁入的结构关系，名字沿用原测试）
   - 行为：`aMethodsImplementationAddressIsItsImplementationOffset`（及其余地址关系）
   - 行为：flag 解码与 kind 常量的原有断言全部在 `FlagDecodingTests` 里通过
   - 行为：`continuousIntegrationFilterNamesOnlyExistingSuites`（现有测试，CI 名单改完仍通过）
   - 行为：全量测试在 Xcode 26.6 与 27.2 编的 fixture 上都没有位置类失败
4. **fixture 测试时现编**（2026-12-05 完成：现编产物与 Xcode 27.2 编的同一份源码逐符号一致；全量测试剩下的红与 `next` 用同一工具链编的 fixture 一一相同，见决策日志）—— `SymbolTestsFixtureBuild`、`SymbolTestsFixtureBuildTests`、`MachOFileName` / `MachOImageName` 扩展、`FixtureLoadError`、四处手拼路径、`ExclusiveImageAccessKeyTests`、删除 Xcode 工程与脚本、`.gitignore`、CI 去掉 fixture 步骤、按需重录 dump / interface 快照、AGENTS.md 漂移一节与测试一节、`FixtureTestingAndContinuousIntegration.md`、演进账本。
   - 行为：`theFixtureIsBuiltOnceForOneSourceAndCompiler`
   - 行为：`aChangedSourceFileBuildsUnderANewKey`
   - 行为：`twoProcessesBuildingAtOnceShareOneProduct`
   - 行为：`theHelperIsEmbeddedInTheCoreFramework`
   - 行为：`theInstallNamesMatchTheFrameworkLayout`
   - 行为：`aCompileErrorReachesTheFixtureLoadError`
   - 行为：`anExitTestChildReusesTheCachedFixture`
   - 行为：`theCacheDirectoryFollowsTheEnvironmentVariable`
   - 行为：全量测试在一个从未编过 fixture 的新 worktree 里直接通过
5. **修空类型名、改名 SwiftFixture、基准换 Xcode 27.2**（2026-12-06 完成）—— 改动地图里步骤为 5 的各行。
   - 行为：`aPayloadlessCaseIndexesAsAnEmptySuffix`（修复前因 `.unexpected(at: 0)` 失败）
   - 行为：`aPayloadlessCaseKeepsThePayloadKeyPersistedSnapshotsCarry`（修复前同样失败；期望值与已发布的 0.24.0 CLI 写出的 `snapshot` 一致）
   - 行为：`aTupleWhoseElementOffsetOverflowsReadsAsUnknown`、`theOverflowingTupleCarriesTheOverflowingCount`
   - 行为：修复后、改名前，Xcode 27.2 下的全量只剩 `aTupleWhoseElementOffsetOverflowsReadsAsUnknown` 一处红（原来约 56 处），修好后为零
   - 行为：dump 与 interface 快照除改名外与 6.3 时逐字相同；ABI 快照每个记录族的顶层记录数与种类不变

### 后续项（不在本分支修）

遍历全部记录时读到的两处疑似库的问题，记录在快照里的是库现在的读法；核实与修复另起分支，修好后重录受影响的快照：

- `ProtocolConformanceDescriptor.witnessTablePattern(in:)` 没有把空的相对指针读成 nil：191 条遵循里有 152 条在描述符自己的字段处（`…Mc + 0x8`）读出一张「见证表」；在镜像上沿这张表的第一个字继续解析会解引用空指针、整个测试进程 SIGSEGV（遍历器因此不读它的内容）。
- `FinalClassMetadataProtocol.fieldOffsets(for:in:)` 对父类 resilient 的类读出空数组（`ResilientClassFixtures.ResilientChild`、`ObjCResilientStubFixtures.ResilientObjCStubChild`），疑为 `fieldOffsetVectorOffset` 相对父类 metadata 边界、值为 0 时直接返回空。
- swift-demangling 的 `next` 按上游规则拒绝空的类型 mangling 与超过 `Int32.max` 的数字（2026-12-05 体检）。本仓库已按第 5 步适配，但已发布的 0.28.0 接受 swift-demangling `..< 0.8.0`：那批改动要按 0.8.0 发，否则 0.28.0 的用户一升级就丢掉所有带无关联值 case 的枚举。（2026-12-22：它实际随 0.7.5 发出，0.28.1 改为把依赖上限收到 0.7.5 以下。）
- RuntimeViewer 的 release 工作流还在 macOS 26 runner 与 Xcode 26.4 上；本仓库下次发版要求 Swift 6.4 以后，它要跟着换到 Xcode 27。
- ~~`main` 的 ruleset（12611062）按名字要求 `Execute tests on macOS (macos-26, 26.6, debug)` 与 `release` 两项检查；矩阵改成 `xcode-27` / `27.2` 后检查名变成 `(xcode-27, 27.2, …)`。~~ 收尾时（2026-12-06）已改成新名字。CI 在 `xcode-27` runner 上还没跑过，第一次是下一个进 `main` 的 PR。

**收尾时必须判断两件事**（判断结果写进决策日志，不允许沉默跳过）：

- **要不要配套专题文章** —— 预计要：`FixtureTestingAndContinuousIntegration.md` 作为实现说明重写相关两节（快照的录制与工具链覆盖、符号化规则、现编缓存与环境变量都是代码里看不出来的决策）。
- **有没有引入新术语** —— 预计要登记「ABI 记录遍历」（`ABIRecordWalker` 把 fixture 的全部 ABI 记录写成快照的测试方式）与「符号位置」（`FixturePosition` 的写法）。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-05 | Created as Draft | 起因：fixture 基线把描述符的位置写成固定数字，换编译器即整片变红（Xcode 27.2 下 195 处），生成器、基线、套件三件套约 3.2 万行，fixture 又是每台机器各编一份的不进 git 产物。用户要求三步都做：位置改用符号写法、三件套合成遍历器加快照、fixture 改成测试时现编 |
| 2026-12-05 | 位置写法并进遍历器 | 单独先改位置要动约 75 个生成器和 69 个套件，随后又要整批删除；用户选择合并，接受 195 处红要到遍历器落地才消失 |
| 2026-12-05 | 覆盖检查保留，改为扫描遍历器 | 否决了改用代码覆盖率与取消检查；19 个空测试删除，23 个 flag 解码测试改普通单元测试，运行时专有类型继续走白名单 |
| 2026-12-05 | 各 Swift 版本共用一套快照 | 否决了每版本一套与只在 CI 版本上比；依据是 Xcode 27.2 与 26.6 编的 fixture 非位置值全同 |
| 2026-12-05 | 现编器放在本仓库测试支持 | 否决了扩展 MachOKitExtensions 的 `FixtureCompiler`（要四项新能力并先发版，0104 也排除了 SymbolTestsCore 专用需求） |
| 2026-12-05 | 删除 SymbolTests 的 Xcode 工程 | 编译参数只在现编器里定义一份；`SymbolTests` framework 没有测试加载 |
| 2026-12-05 | 快照测试与覆盖检查加入 CI 名单 | 快照不再随编译器版本漂移，适合作合并闸门 |
| 2026-12-05 | Accepted | 用户批准，开始实现；功能分支 `feature/fixture-walk-snapshots` |
| 2026-12-05 | In Progress；第 1 步的实现细节 | `FixturePosition` 比方案多两种写法：`.section(name:delta:)`（段里既没有在它之前的符号、也没有遍历器记下的记录起点）与 `.outsideSections(offset:)`；记录族多一个 `symbolNamedRecords`，放只能经符号找到的记录（属性描述符，对应旧 `BaselineFixturePicker.propertyDescriptor(forSymbolNamed:)`）；值的种类把计数（`.signed` / `.unsigned`，十进制）和 flag 字（`.bits`，十六进制）分开，沿用旧基线「计数十进制、flags 十六进制」的约定，`layout` 经 `Mirror` 读出时 flag 类型（`RawRepresentable`）一律按 `.bits`，相对指针与绝对指针字段跳过 |
| 2026-12-05 | 遍历器只比文件与镜像两种读取方式 | 进程内（指针形式的 `InProcessContext`）一路不并入遍历器：现有套件里只有 4 个用过，且指针形式的位置是绝对地址，要另做归一；那 4 处检查在第 3 步迁入手写测试 |
| 2026-12-05 | 覆盖检查的 extra 只查手写声明 | 遍历器读一个已不存在的成员时编译就失败，不必再查；只有 `HandWrittenCoverage` 里的成员名是字符串，要查是否仍存在 |
| 2026-12-05 | 快照比对自己实现，不用 swift-snapshot-testing | 工具链覆盖要按记录替换，swift-snapshot-testing 只能整文件比对；录制仍认它的 `SNAPSHOT_TESTING_RECORD` 变量（`all` 全部重录，否则只录缺失的），`MachOSwiftSectionTests` 因此不新增依赖，只在 `Package.swift` 里排除快照目录 |
| 2026-12-05 | 第 1–3 步的 fixture 编译器版本取基准值 | fixture 二进制只记链接器版本、不记 Swift 编译器版本；第 4 步之前 fixture 仍由 Xcode 编、项目规定用基准工具链（Xcode 26.6），所以 `ABIModelSnapshotStore.fixtureCompilerVersion` 暂取基准值 6.3，第 4 步改为现编器报告的版本 |
| 2026-12-05 | 描述函数分四组并行写 | 按记录族分给四个 subagent，各在自己的 worktree 里只改自己的文件，共用的描述函数先放空壳；第 3 步的迁移同时由第五个 subagent 做，各分支按提交拣回（迁移压成一个提交，保证每个提交都能编译） |
| 2026-12-05 | 跨镜像引用统一由 `referenceValue` 处理 | 指针槽绑定到别的镜像时，读文件得到被绑定的符号名，读镜像会跟进那个镜像、得到本镜像之外的偏移；`referenceValue` 在镜像一侧用 `dladdr` 取回该处的符号名，两边都写成 `symbol _$s…`，顺带核对指针确实指向绑定所说的符号。三组各写过一份，合并为一份 |
| 2026-12-05 | 上下文描述符族补读未列出的上下文 | `__swift5_types` 只列类型；module、extension、匿名上下文与 opaque type 从已列出的描述符的父级与引用找到（3 个 module、4 个 extension、23 个匿名上下文、13 个 opaque type），追加在后 |
| 2026-12-05 | 快照里去掉的会变的值 | ObjC 类 metadata 的 `cache` / `vtable` 字（ObjC 运行时随消息发送改写）；fixture 导入的 C 类型（`CMTime`、`CMTimeFlags`、`NSDecimal`）的运行时 metadata（同一进程只留一份，归哪个镜像取决于谁先请求）；带 resilient 父类的类描述符里兼作相对指针的字段、resilient 父类的 GOT 槽（写成它绑定的符号名）、没有 partial pattern 时的 `partialPatternsOffset`。指向 fixture 之外的指针只写「outside the fixture image」 |
| 2026-12-05 | 几处只能间接覆盖的成员 | 静态工厂与 `init(rawValue:)` 以「往返后相等」的字段覆盖；`RelativeObjCProtocolPrefix` 在汇编局部标号下、没有符号可写位置，以「在原偏移重读得到同名」覆盖；`ProtocolDescriptorFlags.init(rawValue:)` 在 fixture 里没有实例，由 `FlagDecodingTests` 的嵌套套件经 `HandWrittenCoverage` 声明（扫描器因此改为也看嵌套套件）。kind 0x09 的 accessor function 引用指向没有符号的函数，位置写成 `…VMa + 0x44` 这类函数内偏移，会随代码生成变动；暂且接受，哪个工具链上变了就按记录记覆盖 |
| 2026-12-05 | 快照的规模 | 11 个记录族约 16 万行、7.4 MB（旧基线 171 个文件、4,782 行）：遍历的是全部记录，不再是每个类型挑一两个样本；代码则净删约 3 万行 |
| 2026-12-05 | 第 2、3 步完成 | 迁移留下 17 个 `HandWrittenCoverage` 手写套件（16 个运行时 metadata 加 `CoroFunctionPointerTests`）、`Semantics/` 五个文件共 182 个测试；删去只比基线字面量、只比跨读取器、钉死位置与只判非零的检查。遍历时发现的两处疑似库问题记入「后续项」 |
| 2026-12-05 | 现编参数加 `-num-threads`、源文件不区分大小写排序 | 第一次全量对照时 dump 快照大片变化，是同一地址的多个符号选中了另一个：Xcode 传 `-num-threads 28`，整模块优化按源文件拆成多个目标文件，函数合并与符号顺序都跟着拆分走；Xcode 还按不区分大小写的顺序传源文件。两处对齐后，与 Xcode 27.2 编的同一份源码符号表与顺序完全一致，只差 Xcode 生成的两个版本号 C 符号 |
| 2026-12-05 | 现编器报告缓存目录里记下的编译器版本 | `compiler-version.txt` 平时就是当前编译器（键里哈希了编译器），但手放进键目录的另一工具链的构建可以借此被当作那个工具链：本机已没有 Xcode 26.6，基准快照用 8 月 27 日 Xcode 26.6 编的旧 fixture（之后 fixture 源码只改过注释）这样重录，10 个记录族逐字未变 |
| 2026-12-05 | 运行时 metadata 记录的标题带类型描述符的位置；渲染排序加次序键 | 两个文件里各有一个同名私有类型 `PrivateDoppelganger`，只用类型名作标题会撞，覆盖文件按标题替换时分不清；标题相同的记录再按全文排序，保证顺序确定 |
| 2026-12-05 | 记录 Swift 6.4 的覆盖 | 用本机 Xcode 27.2 现编的 fixture，3 个记录族共 35 条记录与基准不同（`nonisolated(nonsending)` 函数类型的新写法、相同代码折叠后同址符号的选择），写进 `.swift-6.4.txt`；6.3 的旧 fixture 与 6.4 的现编 fixture 各验一遍都通过 |
| 2026-12-05 | 快照对不上时留下读到的文本，CI 失败时上传 | 两台 Mac 都已没有 CI 的工具链，本机录制只会写 6.4 的覆盖；不分工具链的变化要进基准，就从 CI 失败时上传的 `abi-model-snapshot-actual-*` 产物取。`<族>.swift-<版本>.actual.txt` 不进 git |
| 2026-12-05 | 其余第 4 步细节 | `MachOImageName` 不加 `SymbolTestsHelper`：`ExclusiveImageAccess(.SymbolTestsHelper)` 会因文件名与镜像名同名而歧义；`.build/latest` 链到最近一次用到的构建，供手动跑 CLI；公开 README 与 `OpaqueReturnTypeResolution.md` 里手动编 fixture 的说明一并改掉；CI 名单加 `SymbolTestsFixtureBuildTests` |
| 2026-12-05 | 第 4 步完成，验证结果 | 全量测试（跳过 IntegrationTests）剩下的失败，与 `next` 用 Xcode 27.2 编当前源码的 fixture 跑同一批套件的失败逐个相同（工具链所致，见后续项）；CI 用的 Xcode 26.6 本机没有，基准工具链上的全量要看 CI |
| 2026-12-05 | 自审三轮 | 每轮换一个新的审查 subagent。第 1 轮 9 条：补回进程内构造协议、遵循与 module 上下文的检查和 `.borrow` 的 kind 解码，覆盖检查加「白名单条目已被覆盖」（删 76 条），快照不许有失败的读取与重复标题，补 `WalkerCoverageScannerTests`，现编器查 `flock`、覆盖不完整的键目录，文档；不修的记为 A100–A102。第 2 轮 7 条：`runtimeMetadata` 只在录制时的 macOS 大版本上比快照（A101 改判已修），缓存键加构建配方，进程内锁按缓存目录，清掉被中断的构建留下的目录，文档。第 3 轮没有必须先改代码的问题：只在基准工具链上改写宿主版本文件，几处文档与注释；「记录末尾之后的位置写成下一条记录」记为 A103。第 3 轮的这几处修改没有再复审 |
| 2026-12-05 | 实现完成，待用户看过后收尾 | 文档判断：重写了 `FixtureTestingAndContinuousIntegration.md`（实现说明）的相关几节，`AGENTS.md` 四处、README、术语表两个新术语、三处索引、提案 0100 的决策日志一并更新；不另写使用指南（调用方只有本仓库的测试） |
| 2026-12-05 | 运行时 metadata 不记运行时后来生成的 layout string | 最后一次全量里 `runtimeMetadata()` 比单独跑多出一处差异：value witness 头里的 `layoutString` 单独跑时为空，全量里别的测试先让运行时为那个类型生成了一份。它取决于进程之前做过什么，只记 fixture 镜像里自带的那份，其余一律写「none in the fixture image」；基准用 8 月 27 日的 6.3 fixture 重录，6.4 覆盖随之更新 |
| 2026-12-06 | 更正：约 56 处红不是工具链所致 | 之前归因为 demangler 读不了 Swift 6.4 的 `…IeNg…` 写法，是错的：swift-demangling 早在 0.7.0 就认得那个 `N`，而 CI 用的 Xcode 26.6 编的旧 fixture 在本机同样报错。真正的原因是本机经 `USING_LOCAL_DEPENDENCIES` 用的 swift-demangling `next` 在 12-05 体检中改为与上游一致——空的类型 mangling 与超过 `Int32.max` 的数字都报错，而本库把没有关联值的枚举 case 的空类型名交给了 demangler，一个测试也手写了超过 `Int32.max` 的计数；CI 用的是已发布的 0.7.4，所以不红 |
| 2026-12-06 | 空类型名给出空文本的 `.suffix` | 与 demangler 以前的返回值一样，因为 ABI 快照从这个节点拼出 case 的 payload key（`tag:0| with unmangled suffix ""`），用户存下的基线里就是这个写法；其余读字段类型名的地方本来就先判空，lldb 追踪 `dump` 与带全部布局注释的 `interface` 确认没有别处再把空名交给 demangler |
| 2026-12-06 | 基准、CI 与 release 换成 Xcode 27.2，最低要求升到 Swift 6.4 | 用户决定：两台开发机都只有 Xcode 27.2，基准留在 26.6 就只能借 CI 的产物录。GitHub 的 `xcode-27` 镜像带 27.2；包的 `swift-tools-version` 与 README、AGENTS.md 的要求一起升，下游从此要用 Xcode 27 编 |
| 2026-12-06 | 运行时 metadata 按 macOS 大版本与小版本比对 | `xcode-27` 镜像是 macOS 27.0.1，本机 27.2.1；Swift 运行时随系统小版本更新，只比大版本的话 CI 可能因运行时差异误报。代价是 CI 在 27.0 上只做稳定性检查 |
| 2026-12-06 | fixture 改名 SwiftFixture | 用户要求，取推荐的 `SwiftFixture` / `SwiftFixtureDependency`；构建器里的 core / helper、两个缩写套件名（`STCoreTests`、`STCoreE2ETests`）一并改；`@_originallyDefinedIn` 的原模块名改为 `OriginalModule`。历史文档（任务报告、已落地的提案、路线图、演进账本的旧节、已裁决清单）不改；MachOKitExtensions 测试支持里的几处注释留着旧名 |
| 2026-12-06 | 第 5 步完成 | 改名前修复后的全量（Xcode 27.2）只剩一处红并已修；dump 与 interface 快照在 6.4 上除改名外与 6.3 时逐字相同，ABI 快照每族的顶层记录数与种类不变。文档：AGENTS.md、README、`FixtureTestingAndContinuousIntegration.md`、术语表加「SwiftFixture」一条、其余 30 篇现行实现说明的名字随之更新 |
| 2026-12-06 | Implemented，编号 0117 | 合进 `next`。偏离方案之处都记在上面各行：`Semantics/` 是五个文件，遍历器只比文件与镜像，`FixturePosition` 多两种写法，第 5 步改了名字和基准工具链。没做的见「后续项」：两处疑似库问题，swift-demangling 按 0.8.0 发版，RuntimeViewer 的 release 工作流。收尾时把 `main` ruleset 的两项必需检查改成了 `(xcode-27, 27.2, debug)` / `(xcode-27, 27.2, release)`。文档判断：配套文档是重写过的实现说明 `FixtureTestingAndContinuousIntegration.md`；不另写使用指南，因为调用方只有本仓库的测试；新术语「ABI 记录遍历」「符号位置」「SwiftFixture」已进术语表 |
