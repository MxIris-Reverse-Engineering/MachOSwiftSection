# 0116 - dump 沿 witness 找到实现，列出它引用的函数与类型

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-04
- **最后更新**: 2026-12-04
- **所属愿景**: [不依赖 IDA 的逆向](../Visions/ReverseEngineeringWithoutIDA.md)
- **关联提案**: [0097-offline-cross-references-and-symbolication](0097-offline-cross-references-and-symbolication.md)（本提案用到的离线交叉引用与 `refs --callees`）、[0113-cross-reference-recall-gaps](0113-cross-reference-recall-gaps.md)（交叉引用的召回率）
- **实现分支 / PR**: `feature/witness-implementation-references`
- **配套文档**: [Modules/SwiftSectionKit.md](../Internal/Modules/SwiftSectionKit.md)（provider 的位置、契约与成本）、[Modules/CrossReferenceAnalysis.md](../Internal/Modules/CrossReferenceAnalysis.md)（新使用方与发现的缺口）
- **网页版**: 同目录同名的 `.html`

## 摘要

`swift-section dump` 新增开关 `--emit-witness-implementations`：对每个协议遵循里的每个函数类 witness（方法、`init`、getter、setter、读写 coroutine），读出 witness table 槽位或 resilient witness 记录指向的代码，如果那段代码的第一条指令就是尾调用到另一个函数（编译器生成的 witness thunk 常常只有一条 `B`），就跟过去一次，打出「入口地址 → 实现地址（名字）」；实现没有任何名字时，再列出实现引用的有名函数、没名字的函数地址、Swift 类型与 ObjC 类、selector 和字符串。读代码与命名全部交给已有的 `CrossReferenceAnalysis`，由 SwiftSectionKit 实现一个注入到渲染配置里的 provider，`SwiftDump` 不新增对分析器的依赖。目的：Apple 的系统框架把 Swift 的本地符号剥光之后，internal 协议的要求名与 witness 名都没了，这时实现调用了谁是剩下最有用的线索，而今天拿到它要手工经过 IDA。

## 动机

Apple 构建系统框架时剥掉全部 Swift 本地符号，internal 协议在 dump 里只剩每条要求的种类：

```text
extension UIKit.UIOverlayArrangement: (extension in UIKit):__C.UIArrangementViewController.Arrangement_Internal {
    // Address (Protocol Witness Table[0]): 0x2225381C0
    // Kind: BaseProtocol, isAsync: false, isInstance: false

    // Address (Protocol Witness Table[1]): 0x2225381C8
    // Kind: Method, isAsync: false, isInstance: false

    // Address (Protocol Witness Table[2]): 0x2225381D0
    // Kind: Method, isAsync: false, isInstance: true
}
```

这是 iOS 27.2 模拟器（24B8117）UIKitCore 的 `--emit-pwt-addresses` 输出；不加这个开关时整段只有 `{}`。两个方法要求叫什么、做什么，dump 一个字都给不出：

- 要求名只能来自要求描述符上的 `$s…Tq` 符号，它的链接属性跟着协议的访问级别走，internal 协议的是 hidden，链接后成为本地符号，被剥掉（见「前期调研」）。
- witness thunk（`$s…TW`）一律是 private 链接，同样被剥掉；实现本身是 internal，也没有名字。
- internal 协议不算 resilient，遵循记录里没有「要求 → 实现」列表，只有按要求顺序排的槽位。

2026-12-04 为这个协议手工追了一遍：先用 dump 拿到四个槽位地址，再在 IDA 里读槽、反汇编 thunk、反编译实现。四个 thunk 都只有一条 `B`；实现虽然没有名字，调用的却多是有名字的函数——静态方法读 `SwiftUI.EnvironmentValues.overlayArrangementZIndex`（Split 那份读 `splitArrangementAxis`），经 `ObservationRegistrar.withMutation` 改协调器上的两个可观察属性；实例方法构造 `SwiftUI.ArrangementView(primary:secondary:)`、套上 `OverlayArrangementViewStyle().axes(…)`、包进 `AnyView` 返回。名字回不来，但这些被调函数已经说清了要求的用途。

这条路今天只能经 IDA 走：`swift-section refs --callees --function <地址>` 已经能离线列出一个函数调了谁，但它要的地址藏在 witness table 槽位里，槽位里是绝对指针（standalone 文件里是 chained fixup，cache 里是 rebase），没有哪条命令替用户读出来、再跟过 thunk。愿景《不依赖 IDA 的逆向》要的正是「任意一个地址是什么——哪个桩最终跳到哪、哪个槽里装着谁」，witness 槽位是其中最常碰到的一类。

## 前期调研

**编译器为什么不留名字**（Swift 源码 `/Volumes/SwiftProjects/swift-project/swift`）：

- witness thunk 默认 private：`lib/SILGen/SILGenType.cpp:661`（「Normally witness thunks can be private」）；只有 witness table 要序列化或 conformance 是导入的才改成 shared（同文件 :665–671），后者链接后同样是本地符号。SIL `private` 进 LLVM 是 internal 链接（`lib/IRGen/GenDecl.cpp:2398`）。
- 方法描述符（`Tq`）的链接属性取协议的：`lib/IRGen/Linking.cpp:666`（「Protocol requirements don't have their own access control」）。
- internal 类型不算 resilient：`lib/AST/Decl.cpp:5985`（`isFormallyResilient` 对非 public / package 类型直接返回 false）。
- conformance 走 resilient witness 列表的条件：协议 resilient，且不是「同模块、遵循类型非泛型」：`lib/IRGen/GenProto.cpp:990–1022`。
- 整模块优化下，非公开协议里从没被调用的要求会被死函数消除：`lib/SILOptimizer/IPO/DeadFunctionElimination.cpp:605–606`；IRGen 把这种槽位填成 `swift_deletedMethodError`（`lib/IRGen/GenProto.cpp:1710–1722`），resilient 列表里填空指针（同文件 :2117）。

**Apple 的产物里剩什么**（2026-12-04 实测）：

- macOS 27.2 cache 里的 Catalyst UIKitCore：28.7 万条本地符号，没有一条 `_$s` 开头。
- iOS 15.5 / 18.6 / 26.5 模拟器 runtime 里的 UIKitCore 单文件：Swift 符号只有导出的（0 / 6891 / 9547 个），本地 Swift 名一条都没有；26.5 那份另有 28.4 万条本地符号，全都不是 Swift 的。27.x 的模拟器 runtime 不再带 UIKitCore 单文件，只在 runtime 自带的 sim cache 里。
- 所以「找一份留着符号的旧版本」对 Apple 的框架走不通，只能从代码本身找线索。

**手工追踪的结果**（iOS 27.2 模拟器 cache，UUID `c54ad6fa9ff23edb9c8a53a82682d342`）：

| 遵循类型 | 要求 | 槽位 | thunk | 实现 |
|---|---|---|---|---|
| `UIOverlayArrangement` | 静态方法 | `0x2225381C8` | `0x1C50C3594`：`B 0x1C50C7878` | `0x1C50C7878`，75 条指令 |
| `UIOverlayArrangement` | 实例方法 | `0x2225381D0` | `0x1C50C3598`：`B 0x1C50C30E8` | `0x1C50C30E8`，146 条指令 |
| `UISplitArrangement` | 静态方法 | `0x2225381E8` | `0x1C50C4988`：`B 0x1C50C79D0` | `0x1C50C79D0`，77 条指令 |
| `UISplitArrangement` | 实例方法 | `0x2225381F0` | `0x1C50C498C`：`B 0x1C50C40B0` | `0x1C50C40B0`，146 条指令 |

实现调用的有名字的函数（节选，来自导出符号与 metadata accessor）：`SwiftUI.EnvironmentValues.overlayArrangementZIndex.getter`、`SwiftUI.EnvironmentValues.splitArrangementAxis.getter`、`Observation.ObservationRegistrar.withMutation<A, B, C>(of:keyPath:_:)`、`swift_getKeyPath`、`SwiftUI.ArrangementView.init(primary:secondary:)`、`SwiftUI.OverlayArrangementViewStyle.axes(_:)`、`SwiftUI.View.arrangementViewStyle(_:)`、`SwiftUI.AnyView.init<A>(_:)`；没名字的有协调器两个属性的 getter（`0x1C53EBAD4`、`0x1C53EB97C`）和视图构造辅助函数（`0x1C50C3360`）。thunk 只有一条 `B`，说明它不做任何转换，实现的签名就是要求的签名。

**实现后的成本**（2026-12-04，`JHs-Mac-Studio-Ultra`，release 版 CLI，iOS 27.2 模拟器 cache，`dump --sections protocolConformances`；机器上没有别的构建）：

| 镜像 | 开关 | 耗时 | 峰值 RSS | 输出 | witness 行 | 其中无名字 |
|---|---|---|---|---|---|---|
| UIKitCore | 关 | 0.63 秒 | 111 MB | 331 KB | — | — |
| UIKitCore | 开 | 1.21 秒 | 264 MB | 1,421 KB | 6,437 | 5,240 |
| SwiftUI | 关 | 3.81 秒 | 283 MB | 4,073 KB | — | — |
| SwiftUI | 开 | 5.85 秒 | 442 MB | 12,241 KB | 25,600 | 1,486 |

UIKitCore 的 witness 八成多没有名字，SwiftUI 的多数有：SwiftUI 留着本地符号，UIKitCore 没有（见上一节）。第一版把相同代码折叠进来的符号逐个列出，SwiftUI 那一行是 394 秒、5.5 GB、输出 2 GB，见决策日志。

**现状代码**：

- `Sources/Output/SwiftDump/Dumper/ProtocolConformanceDumper.swift:78–106`：conformance 没有 resilient witness 时，只在 `printConformancePWTAddress` 打开时逐条打要求的槽位地址、种类和要求名（要求名来自 `Tq` 符号），从不读槽里的内容；关着时只打 `{}`。
- 同文件 :113–158：resilient witness 的实现没有符号时，退到要求名、协议扩展的默认实现，最后打 `sub_<地址>`；实现调了谁不打。
- 读绝对指针在离线路径上有已知坑：`Sources/Analysis/SwiftThunkAnalysis/Resolution/ThunkTypeNodeBuilder.swift:255–270` 记着 `Pointer.resolve(in:)` 对 cache 镜像会按错的偏移体系读。

**已有的能力**：

- `CrossReferenceAnalysis`：`function(containing:)`（`Sources/Analysis/CrossReferenceAnalysis/CrossReferenceAnalyzer.swift:148`）、`references(madeBy:)`（:211，单函数扫描，按指令顺序）、`functions(containing:)`（:159，批量命名，按需建表、用完即丢）。函数名依次取自符号表、export trie、ObjC 方法表、Swift metadata（:183–206）；`CodeFunction` 带 `foldedSymbolNames`（相同代码折叠留下的其他符号）与 `isRuntimeHelper`；`CodeReference` 带 `kind`（call / tailCall / reference）、`target`（函数、导入符号、消息发送、Swift 类型、ObjC 类、selector、字符串……）、`isRuntimeHelperCall`。分析器是 `@unchecked Sendable` 的类，构造只有两种：整个 dyld cache（`init(dyldCache:)`）或一组 standalone 文件（`init(machOFiles:)`），都只认 arm64。
- `swift-section refs --callees --function <地址>` 已经做「一个函数调了谁」：`Sources/Commands/SwiftSectionKit/CrossReferences/ReferencesRequest.swift:95–96`；分析器由 `CrossReferenceInput.makeAnalyzer()` 构造（`CrossReferenceInput.swift:82–94`）。
- 槽位内容：MachOKitExtensions 的 `SlotResolver.content(ofSlotAt:)`（`Sources/Analysis/MachOAddressResolution/SlotResolver.swift:38`，`@_spi(Internals)`）先认 bind、再认 rebase，standalone 文件与 cache 镜像都能读；不解码按 opcode rebase 的旧 standalone 文件（同文件 :58–68）。
- 偏移换未滑动地址：`MachORepresentableWithCache.address(forOffset:)`（MachOKitExtensions `MachORepresentableWithCache.swift:159`，public）。
- async 与被调方分配的 coroutine 要求，槽里放的是 `AsyncFunctionPointer` / `CoroFunctionPointer` 记录（`Sources/ABI/MachOSwiftSection/Models/FunctionPointer/`），不是代码。

**依赖与注入的先例**：`SwiftDump` 不依赖 `CrossReferenceAnalysis`（`Package.swift:711–726`），`SwiftSectionKit` 两者都依赖（:950 起）；加 `SwiftDump → CrossReferenceAnalysis` 不成环，但会把 arm64 分析器拉进 dump 层。渲染配置已有两处按协议注入的 provider：`privateDeclarationSourceFileProvider`（`Sources/Output/SwiftDeclarationRendering/DeclarationRenderConfiguration.swift:121`，协议在 `PrivateDeclarationSourceFiles.swift:34`，由 `DumpRequest.swift:200–208` 在打印前建好）与 `staticFieldLayoutProvider`（:86）。

**测试 fixture 的先例**：`Sources/TestSupport/SwiftSectionTestingSupport/ObjCImplementationFixture.swift:61、484–500` 在测试时用 `-O` 编译再 `strip -x`，造出系统框架那样的剥符号产物；MachOKitExtensions 的 `FixtureCompiler` 还不支持链接后再 strip。

## 提议方案

1. **渲染层定义 provider 协议**：`SwiftDeclarationRendering` 新增 `WitnessImplementationProviding`，两个问题：槽位里装着什么（一个地址，或绑定到别的镜像的符号名）；从某个入口地址出发，实现在哪、叫什么、引用了什么。值类型 `WitnessImplementation` 承载答案。`DeclarationRenderConfiguration` 加一个可选的 `witnessImplementationProvider`，为 `nil` 时输出与今天逐字节相同。
2. **dumper 只管读 ABI 和排版**：`ProtocolConformanceDumper` 在有 provider 时，对函数类要求逐条求出入口地址——非 resilient 的从槽位（经 provider 读槽），resilient 的从记录里的相对指针；async / 被调方分配的 coroutine 要求再经 `AsyncFunctionPointer` / `CoroFunctionPointer` 解一层——然后问 provider 要实现，按下面的格式打注释。有 provider 时，非 resilient 的 conformance 无论 `--emit-pwt-addresses` 开没开都逐条列出要求；槽位地址那一行仍只跟 `--emit-pwt-addresses` 走。
3. **SwiftSectionKit 用交叉引用分析实现 provider**：`CrossReferenceWitnessImplementations` 持有一个 `CrossReferenceAnalyzer`（cache 输入用整个 cache，文件输入用这一个文件）和 `SlotResolver`；在打印之前把整个镜像所有 conformance 的函数类 witness 一次算好（照私有声明源文件的先例：打印线程上每次询问只是查表），实现的引用目标集中一次批量命名。
4. **跟 thunk 的规则**：入口所在函数从入口开始，且第一条引用是位于入口地址的尾调用、目标是一个函数时，实现 = 那个目标，只跟一层；否则实现就是入口本身（thunk 把实现内联了）。入口不是某个函数的起点时只报入口地址，不猜。
5. **列引用的规则**：只在实现没有任何名字时列（有名字时名字已经说明一切，列出来只是噪音）。按指令顺序去重；去掉 retain / release 一类运行时辅助调用（`isRuntimeHelperCall` 与 `CodeFunction.isRuntimeHelper`）；有名函数按 Swift 名 demangle 后打印，没名字的函数打 `sub_<地址>`，Swift 类型与 ObjC 类、selector、字符串各打一行。
6. **CLI**：`swift-section dump --emit-witness-implementations`，对应 `DumpRequest.emitsWitnessImplementations`。输入不是 arm64 时报一条 warning 诊断，照常 dump、不打这些行。

渲染出来是这样（UIKitCore 的例子，`--emit-pwt-addresses --emit-witness-implementations`）：

```text
extension UIKit.UIOverlayArrangement: (extension in UIKit):__C.UIArrangementViewController.Arrangement_Internal {
    // Address (Protocol Witness Table[0]): 0x2225381C0
    // Kind: BaseProtocol, isAsync: false, isInstance: false

    // Address (Protocol Witness Table[1]): 0x2225381C8
    // Kind: Method, isAsync: false, isInstance: false
    // Witness: 0x1C50C3594 tail-calls 0x1C50C7878 (no symbol)
    // 0x1C50C7878 references:
    //   sub_1C53EBAD4
    //   swift_getKeyPath
    //   type metadata accessor for (extension in UIKit):__C.UIArrangementViewController.ArrangementViewCoordinator
    //   Observation.ObservationRegistrar.withMutation<A, B, C>(of: A, keyPath: Swift.KeyPath<A, B>, _: () throws -> C) throws -> C
    //   SwiftUI.EnvironmentValues.overlayArrangementZIndex.getter : Swift.Int
    //   sub_1C53EB97C

    // Address (Protocol Witness Table[2]): 0x2225381D0
    // Kind: Method, isAsync: false, isInstance: true
    // Witness: 0x1C50C3598 tail-calls 0x1C50C30E8 (no symbol)
    // 0x1C50C30E8 references:
    //   ...
}
```

上面是示意：地址与被调函数来自这次手工追踪，demangle 出来的具体拼写以实现为准。

其余几种情况的写法：实现有名字时 `// Witness: 0x… tail-calls 0x… <demangled name>`；相同代码折叠在同一地址上还放了别的符号时，行末加 `(identical code folding put N other symbols at this address)`，只给个数、不逐个列出（那个名字因此可能是别的函数的）；thunk 自己就是实现时 `// Witness: 0x… (no symbol)`；槽位绑定或指向 `swift_deletedMethodError` 时 `// Witness: swift_deletedMethodError (the optimizer removed this requirement's witness because nothing calls it; calling it traps)`；入口不在任何函数起点时 `// Witness: 0x… (not the start of a function)`。

### 非目标

- **不还原要求名和签名。** 名字已经不在二进制里；签名要靠寄存器分析，是反编译器的事。手工追踪里得到的签名不进 dump。
- **interface 不打。** interface 本来就不列 conformance 里的 witness（`extension X: P {}`），把实现挂到协议声明的要求上是另一份设计。
- **协议自身的 dump 不动。** `protocol … { /* [Stripped Symbol] */ }` 维持原样。
- **进程内的 `MachOImage` 不提供默认 provider。** 协议是公开的，RuntimeViewer 这样的宿主可以用进程内的分析器自己实现；本提案只接 CLI 的文件路径。
- **不覆盖非 arm64**，也不解码按 opcode rebase 的旧 standalone 文件里的槽位（`SlotResolver` 不支持，这类槽位只打入口拿不到）。
- **不跟多层 thunk。** 只跟入口处的一次尾调用；实现内部再尾调用别的函数，那是它的引用之一。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/Output/SwiftDeclarationRendering/WitnessImplementations.swift` · `WitnessImplementationProviding`、`WitnessImplementation`、`WitnessTableSlotContent` | 新增 | provider 协议与两个答案类型 | dump 层不依赖分析器，宿主可以替换实现 | 1 |
| `Sources/Output/SwiftDeclarationRendering/DeclarationRenderConfiguration.swift` · `DeclarationRenderConfiguration` | 修改 | 加 `witnessImplementationProvider: (any WitnessImplementationProviding)? = nil` | 注入点，照 `privateDeclarationSourceFileProvider` | 1 |
| `Sources/Output/SwiftDump/Dumper/ProtocolConformanceDumper.swift` · `ProtocolConformanceDumper` | 修改 | 求入口地址（槽位 / resilient 记录 / async 与 coroutine 记录），问 provider，渲染 witness 行与引用列表；有 provider 时非 resilient conformance 总是逐条列要求 | 输出发生在这里 | 1 |
| `Sources/Output/SwiftDump/Dumper/WitnessImplementationLines.swift` · `WitnessImplementationLines` | 新增 | 把一个答案排成注释行（入口、实现、折叠名、引用列表、`swift_deletedMethodError` 的说明） | 排版单独成文件，测试直接喂答案 | 1 |
| `Sources/TestSupport/SwiftSectionTestingSupport/WitnessImplementationProviderDouble.swift` · `WitnessImplementationProviderDouble` | 新增 | 按地址返回预置答案的替身，未预置的地址答 `nil` | 渲染测试不依赖编译和分析器 | 1 |
| `Tests/SwiftDumpTests/WitnessImplementationDumpTests.swift` | 新增 | 用替身跑 `SymbolTestsCore` 的 conformance，断言各种情况的输出 | 第 1 步的行为 | 1 |
| `Sources/Commands/SwiftSectionKit/Swift/CrossReferenceWitnessImplementations.swift` · `CrossReferenceWitnessImplementations` | 新增 | 用 `CrossReferenceAnalyzer` + `SlotResolver` 实现 provider；打印前一次算好整个镜像，引用目标批量命名 | 真正读代码的那一半 | 2 |
| `Sources/Commands/SwiftSectionKit/Swift/DumpRequest.swift` · `DumpRequest` | 修改 | 加 `emitsWitnessImplementations: Bool = false`；按 `MachOSource` 建分析器（文件 / 指定 cache / 本机 cache），非 arm64 报 warning 后继续 | 请求是功能的归宿，CLI 只是包装 | 2 |
| `Package.swift` · `SwiftSectionKit` | 修改 | 依赖加上 `MachOAddressResolution` 产品 | `SlotResolver` 在那里 | 2 |
| `Sources/TestSupport/SwiftSectionTestingSupport/StrippedWitnessFixture.swift` · `StrippedWitnessFixture` | 新增 | 测试时经 `FixtureCompiler` 编一个带两个 internal 协议的小库，四份：`-O` 留符号、`-O` 加 `-Xlinker -x`（模块名等长，代码地址相同）、x86_64、`-O -wmo` | 系统框架那样的输入，又有地面真值；`-wmo` 才会删掉没人调用的 witness | 2 |
| `Tests/SwiftSectionKitTests/WitnessImplementationRequestTests.swift` | 新增 | 剥符号的 fixture 上跑 `DumpRequest`，与未剥副本的符号地址对照 | 第 2 步的行为 | 2 |
| `Sources/Executables/swift-section/Commands/DumpCommand.swift` · `DumpCommand` | 修改 | 加 `--emit-witness-implementations`，在 `makeRequest()` 里映射 | CLI 入口 | 3 |
| `Tests/SwiftSectionCommandTests/CommandRequestMappingTests.swift` | 修改 | 「dump flags reach their fields」里加上新开关 | 每个新开关两侧各一个测试（AGENTS.md） | 3 |
| `AgentPlugins/swift-section/skills/swift-section-cli/SKILL.md` | 修改 | §4 的 dump 专有开关里加上它，说明只认 arm64、只在实现没名字时列引用 | CLI 改动同批更新插件 skill | 3 |
| `README.md`（swift-section CLI Tool 一节） | 修改 | 加一个示例 | 对外文档 | 3 |
| `Documentations/Internal/Modules/SwiftSectionKit.md`、`Documentations/Internal/Modules/CrossReferenceAnalysis.md` | 修改 | 记 provider 的位置与成本数字；分析器多了一个使用方 | 模块参考 | 4 |
| `Documentations/Evolutions/0116-witness-implementation-references.md` | 修改 | 第 4 步实测的耗时与内存写进「前期调研」 | 成本留档 | 4 |

## 架构图

改了什么：

```text
SwiftDeclarationRendering
  + WitnessImplementationProviding          (protocol, Sendable)
  + WitnessImplementation                   (entry, implementation, name, folded names, references)
  + WitnessTableSlotContent                 (.address(UInt64) | .boundSymbol(name:))
  ~ DeclarationRenderConfiguration
      + witnessImplementationProvider: (any WitnessImplementationProviding)? = nil

SwiftDump                                   (no new package dependency)
  ~ ProtocolConformanceDumper               (finds each witness entry, asks the provider)
  + WitnessImplementationLines              (comment layout)

SwiftSectionKit
  + CrossReferenceWitnessImplementations    : WitnessImplementationProviding
      uses CrossReferenceAnalyzer           (CrossReferenceAnalysis, already a dependency)
      uses SlotResolver                     (MachOAddressResolution, @_spi(Internals))
  ~ DumpRequest                             (+ emitsWitnessImplementations)

swift-section
  ~ DumpCommand                             (+ --emit-witness-implementations)
```

一次 dump 的数据流：

```text
DumpCommand --emit-witness-implementations
  -> DumpRequest.run
       -> analyzer = CrossReferenceAnalyzer(dyldCache:) | (machOFiles: [file])
            (not arm64 -> warning diagnostic, provider stays nil)
       -> provider = CrossReferenceWitnessImplementations.index(ofEveryWitnessIn: machOFile, analyzer:)
            for each conformance, for each function-kind requirement:
              entry   = slot: SlotResolver.content(ofSlotAt:)   (.rebase -> address | .bind -> name)
                        resilient: relative pointer target
                        async / coroutine: AsyncFunctionPointer / CoroFunctionPointer .function
              function = analyzer.function(containing: entry)    (must start at entry)
              first    = analyzer.references(madeBy: function).first
              implementation = first is a tail call at entry to a function ? its target : entry
              references = analyzer.references(madeBy: implementation)   (only when unnamed)
            name every referenced location in one analyzer.functions(containing:) batch
       -> configuration.witnessImplementationProvider = provider
  -> ProtocolConformanceDumper.body
       slotAddress = machO.address(forOffset: slotOffset)
       provider.content(ofWitnessTableSlotAt:) -> entry -> provider.implementation(ofWitnessAt:)
       -> WitnessImplementationLines -> "// Witness: …" + "// 0x… references:" rows
```

## 详细设计

### 公开类型（`SwiftDeclarationRendering`）

```swift
/// The code a protocol witness runs, as the dump shows it (evolution proposal
/// `witness-implementation-references`).
public struct WitnessImplementation: Hashable, Sendable {
    /// Something the implementation's code references.
    public enum Reference: Hashable, Sendable {
        /// A function it calls or tail-calls, named by its symbol, its export,
        /// an Objective-C method list or the Swift metadata: a mangled Swift
        /// name, a C name, or `-[Class selector]`.
        case namedFunction(String)
        /// A function it calls or tail-calls that nothing names, by its
        /// unslid address.
        case unnamedFunction(address: UInt64)
        /// A Swift type it references, by the type's mangling (`7SwiftUI4ViewP`,
        /// without the `$s` prefix).
        case swiftType(mangledName: String)
        /// An Objective-C class it references, by the class's runtime name.
        case objectiveCClass(name: String)
        /// An Objective-C instance variable whose offset it loads: the
        /// declaring class, by its runtime name, and the variable's name.
        case objectiveCInstanceVariable(className: String, name: String)
        /// A selector it sends.
        case selector(String)
        /// A C string or a constant string it loads.
        case string(String)
    }

    /// What the witness table slot or the resilient witness record leads to.
    public var entryAddress: UInt64
    /// The function the witness runs: the target of a tail call at
    /// `entryAddress` when that is the entry's first instruction, otherwise
    /// `entryAddress` itself.
    public var address: UInt64
    /// The implementation's name, when the image names it.
    public var name: String?
    /// Other symbols identical code folding left at `address`.
    public var foldedSymbolNames: [String]
    /// What the implementation references, in the order its code first
    /// references each, without runtime helper calls. Empty when `name` is
    /// set: a named implementation is not read.
    public var references: [Reference]

    public init(entryAddress: UInt64, address: UInt64, name: String?, foldedSymbolNames: [String] = [], references: [Reference] = [])

    /// Whether the implementation tail-calls through from a thunk rather
    /// than being the entry itself.
    public var isReachedThroughTailCall: Bool { get }
}

/// What a witness table slot holds.
public enum WitnessTableSlotContent: Hashable, Sendable {
    /// An unslid address in the image: the witness's entry, or for an async
    /// or callee-allocated coroutine requirement the function pointer record
    /// that leads to it.
    case address(UInt64)
    /// The name of a symbol of another image the slot binds to, as the file
    /// spells it: `_swift_deletedMethodError` for a requirement whose witness
    /// the optimizer removed.
    case boundSymbol(name: String)
}

/// What tells the dump where each protocol witness leads (evolution proposal
/// `witness-implementation-references`). The library's own is SwiftSectionKit's
/// `CrossReferenceWitnessImplementations`, which reads arm64 code offline.
///
/// It is asked from the printing thread, once for every function-kind witness
/// printed, so an answer should cost a lookup: work out the whole image before
/// printing.
public protocol WitnessImplementationProviding: Sendable {
    /// What the witness table slot at the unslid `slotAddress` holds; `nil`
    /// when the slot cannot be decoded.
    func content(ofWitnessTableSlotAt slotAddress: UInt64) -> WitnessTableSlotContent?

    /// The code a witness entering at the unslid `entryAddress` runs; `nil`
    /// when no function of the image starts there.
    func implementation(ofWitnessAt entryAddress: UInt64) -> WitnessImplementation?
}
```

`DeclarationRenderConfiguration` 加：

```swift
/// Where the dump learns the code each protocol witness runs (evolution
/// proposal `witness-implementation-references`). With one, every
/// function-kind witness of a conformance is printed with its entry, the
/// function it runs and — when nothing names that function — what the
/// function references; `nil` prints none of it and reads no slot.
public var witnessImplementationProvider: (any WitnessImplementationProviding)? = nil
```

`@MemberwiseInit(.public)` 会给它生成一个带默认值的参数，现有调用点不受影响。

### dumper 怎么求入口

- **函数类要求**：`ProtocolRequirementKind` 的 `.method`、`.init`、`.getter`、`.setter`、`.readCoroutine`、`.modifyCoroutine`。`.baseProtocol`、`.associatedTypeAccessFunction`、`.associatedConformanceAccessFunction` 的槽位不是代码，不问。
- **非 resilient**：槽位偏移照旧是 `witnessTablePattern.offset + 8 × (requirementIndex + 1)`，换成未滑动地址用 `machO.address(forOffset:)`，再问 `content(ofWitnessTableSlotAt:)`。不在 dumper 里读绝对指针，避开 cache 镜像上偏移体系的坑。
- **resilient**：入口是 `ResilientWitness` 的相对指针目标（今天的 `implementationOffset`），同样换成地址。
- **async 要求**（`isAsync`）与被调方分配的 coroutine：上一步拿到的是记录的地址，按 `AsyncFunctionPointer` / `CoroFunctionPointer` 读出它的 `function` 相对指针，才是入口。被调方分配的 coroutine 照 `swift::ProtocolRequirementFlags::isCalleeAllocatedCoroutine` 认：coroutine 种类且带 async 位（`swift/include/swift/ABI/MetadataValues.h`）。两种记录的第一个字段都是指向函数的相对指针，按同一个读法读。
- **要求在别的镜像**（resilient witness 的要求描述符是 bind 来的符号）：flags 读不到，只能看描述符符号 demangle 出来是不是 method descriptor（`…Tq`），是就记成 `.unknown`：先把地址当代码问，问不到再当函数指针记录解一层再问。当代码的地方被当成记录解时，那四个字节可能指向镜像之前，偏移为负——这种直接当作「不是函数」，不能转成地址（转了会 trap，第 1 步的测试就是这样撞出来的）。
- 求入口的这几样（`WitnessRecordKind`、`WitnessSite`、`ConformanceWitnessSites`）放在 `SwiftDeclarationRendering` 的 package 级 helper 里（`WitnessImplementations.swift`），dumper 与 provider 共用，两边对同一个 conformance 读的是同一组地方。
- **`.boundSymbol(name:)`**：不问实现，直接打绑定的名字；名字是 `_swift_deletedMethodError`（或 cache 里解析成名为 `swift_deletedMethodError` 的函数）时打那句说明。

### provider 怎么算（`CrossReferenceWitnessImplementations`）

```swift
struct CrossReferenceWitnessImplementations: WitnessImplementationProviding {
    /// Works out every function-kind witness of `machOFile` before the dump
    /// prints: the entry each slot or record leads to, the function it runs,
    /// and what an unnamed one references, every referenced location named in
    /// one batch.
    static func index(
        ofEveryWitnessIn machOFile: MachOFile,
        imageIndex: Int,
        analyzer: CrossReferenceAnalyzer
    ) -> CrossReferenceWitnessImplementations

    func content(ofWitnessTableSlotAt slotAddress: UInt64) -> WitnessTableSlotContent?
    func implementation(ofWitnessAt entryAddress: UInt64) -> WitnessImplementation?
}
```

- 预先遍历 `machOFile.swift.protocolConformances`，用 `ConformanceWitnessSites.sites(of:in:)` 求出每个函数类 witness 的读取位置和每个候选入口，与 dumper 是同一套代码。
- 跟 thunk：`analyzer.function(containing: CodeLocation(imageIndex:address: entry))` 的起点必须等于入口；`references(madeBy:)` 的第一条若 `instructionAddress == entry`、`kind == .tailCall`、目标是函数，实现就是那个目标。
- 实现的名字用 `CodeFunction.name?.spelling` 与 `foldedSymbolNames`；没名字才扫它的引用。
- 引用目标的命名：所有实现的引用目标位置收集起来，一次 `functions(containing:)`（每个被碰到的镜像建一次函数表、用完即丢）；导入符号直接用名字；Swift 类型用 `swiftTypeIdentity(ofDescriptorAt:)` 与 `swiftTypeKeys(in:)` 拿到的键；字符串要求分析器以 `recordingStringReferences: true` 构造。
- 分析器的构造按 `MachOSource`：`.file` 用已经载入的那个 `MachOFile` 做 `init(machOFiles:)`；`.dyldSharedCache` 用 `FullDyldCache(url:)`；`.systemDyldSharedCache` 用 `FullDyldCache.cachedHost`。镜像下标按 install path 找。抛 `FileAnalysisError.unsupportedArchitecture` 时 provider 留空，`session.output` 报一条 warning。

### 排版（`WitnessImplementationLines`）

- 每个函数类 witness 在种类那一行之后加一行 `// Witness: …`，缩进与同一块的其他注释一致（嵌套定义的打印只许经缩进依赖层级）。
- 引用列表：`// 0x<实现> references:`，之后每项一行、两个空格缩进；有名函数经 `demangleResolver` 的选项 demangle（不认识的名字原样打印），类型行以 `type ` 开头，selector 行以 `selector ` 开头，字符串行用双引号。
- 地址一律大写十六进制、`0x` 前缀，与现有的 `Address` 注释一致；comment 走 `SwiftDump` 里现有的 `Comment` 原子（`CommentConstructionScanTests` 只管渲染层与打印层）。

## 替代方案考量

- **让 `SwiftDump` 直接依赖 `CrossReferenceAnalysis`。** 不成环，但会把 arm64 专用、按文件或整个 cache 构造的分析器拉进 dump 层；进程内宿主（RuntimeViewer）也就没法换成自己的实现。provider 注入是库里已有的做法，SwiftSectionKit 本来就同时依赖两边。
- **用 `SwiftThunkAnalysis` 的 Capstone 单函数解码。** `ObjCMethodThunkReferences.referencedSwiftSymbolNames` 不需要建函数表，但只从本地符号表起名——剥过符号的镜像里正好什么都起不出来；也不跟进 stub 去别的镜像，不认类型引用。
- **只在 `--emit-pwt-addresses` 里多打一行实现地址，不建分析器。** 便宜，但地址本身说明不了要求做什么；这次手工追踪里真正有用的是被调函数。用户选了地址与被调函数一起做。
- **让用户自己跑 `refs --callees --function`。** 功能已经在，但入口地址藏在槽位里，用户得先读绝对指针、再判断 thunk，正是这次手工走 IDA 的那一段。
- **给有名字的实现也列引用。** 名字已经说明用途，大框架里每个 conformance 都列一遍会让 dump 长出一个量级，而用户关心的是没名字的那些。
- **把 retain / release 也列出来。** 每个实现都有，挤掉真正有信息量的调用；`refs` 默认也藏它们。

## 影响

### 源码兼容性（source compatibility）

纯新增：新协议、两个新值类型、`DeclarationRenderConfiguration` 的一个可选属性（memberwise init 多一个带默认值的参数）、`DumpRequest.init` 多一个带默认值的参数。不破坏现有调用点。

### ABI 兼容性（条件项）

不适用 —— 本库以 SPM 源码分发，使用方每次重新编译。

### 下游影响

- 本仓库：`SwiftDump`、`SwiftDeclarationRendering`、`SwiftSectionKit`、`swift-section`。不开新开关时输出逐字节不变，渲染 A/B 验证不受影响。
- RuntimeViewer：不需要改；以后想在进程内显示同样的信息，自己实现 `WitnessImplementationProviding`（可以用进程内的 `CrossReferenceAnalyzer`）。
- MachOKitExtensions、MachOObjCSection：不改，只用已发布的 `SlotResolver` 与交叉引用分析。

### 文档与示例

- `AgentPlugins/swift-section/skills/swift-section-cli/SKILL.md`：§4 列 dump 专有开关的地方加上它，写明只认 arm64、只在实现没名字时列引用、会构造交叉引用分析器（有成本）。
- `README.md` 的 swift-section CLI Tool 一节加一个示例。
- `Documentations/Internal/Modules/SwiftSectionKit.md`：provider 的位置、成本数字。
- `Documentations/Internal/Modules/CrossReferenceAnalysis.md`：多了一个使用方。
- 愿景《不依赖 IDA 的逆向》的相关提案里登记本提案。

## API 演进与废弃策略

- 不替代任何旧 API，没有废弃。
- `WitnessImplementation.Reference` 是公开 enum，以后加新的引用种类是源码破坏（穷举 switch 会报错）。宿主通常只排版、不穷举，且本库源码分发、改动随版本说明；如果实现时发现宿主需要穷举，改成 struct 加静态成员的形状，在发版前定。
- 不需要 major 版本号跃迁。

## 落地步骤

1. ✅ **渲染层 API 与 dumper 排版，用替身验证** —— 改动地图第 1–6 行（`WitnessImplementationDumpTests`，11 条）
   - 行为：`withoutProviderNoWitnessLineIsPrinted`
   - 行为：`providerListsRequirementsWithoutSlotAddresses`
   - 行为：`onlyFunctionRequirementsAreAsked`
   - 行为：`tailCallThunkPrintsEntryAndImplementation`
   - 行为：`asyncRequirementFollowsTheAsyncFunctionPointer`
   - 行为：`unknownRecordKindFallsBackToTheFunctionPointerRecord`
   - 行为：`resilientWitnessWithoutSymbolPrintsWitnessLines`
   - 行为：`unnamedImplementationListsReferencesInFirstUseOrder`
   - 行为：`namedImplementationPrintsNameAndFoldedNamesWithoutReferences`
   - 行为：`deletedMethodSlotExplainsTheRemovedWitness`
   - 行为：`unreadableWitnessesSayWhy`
2. ✅ **SwiftSectionKit 的 provider 与请求字段，用剥符号的 fixture 验证** —— 第 7–11 行（`WitnessImplementationRequestTests`，7 条）
   - 行为：`strippedLibraryWitnessReachesTheImplementationAddressOfTheUnstrippedSymbol`
   - 行为：`strippedImplementationListsItsNamedCallee`
   - 行为：`strippedImplementationListsTheTypeItReferences`
   - 行为：`runtimeHelperCallsAreLeftOut`
   - 行为：`namedImplementationsListNoReferences`
   - 行为：`nonArm64InputReportsAWarningAndDumpsWithoutWitnessLines`
   - 行为：`neverCalledRequirementOfAnInternalProtocolIsReportedAsRemoved`（`-O -wmo` 的那份里确实产出了 `swift_deletedMethodError`）
3. ✅ **CLI 开关与对外文档** —— 第 12–15 行
   - 行为：`CommandRequestMappingTests` 的「dump flags reach their fields」
   - 行为：插件 skill 里出现的每个开关都还存在（`grep -ohE -- '--[a-z][a-z0-9-]+'` 对照 `dump --help`）
4. ✅ **在真实框架上量成本并收尾文档** —— 第 16–17 行
   - 行为：iOS 27.2 模拟器 cache 的 UIKitCore 上，`Arrangement_Internal` 的四个 witness 打出本提案「前期调研」表里的入口与实现地址，引用列表含 `overlayArrangementZIndex` 与 `splitArrangementAxis` 的 getter（实测一致）
   - 行为：UIKitCore 与 SwiftUI 各量一次开与不开的耗时、峰值内存，数字写进本提案（「前期调研」的「实现后的成本」）与 `Modules/SwiftSectionKit.md`

**后续项**（不在本提案范围内，实现中发现的）：

- 交叉引用分析不报「直接取非泛型类元数据地址」：`-O` 编的 `describe()` 里 `swift_allocObject` 之前那次取 `WitnessFixtureTarget` 元数据的 `adrp`/`add`，`refs --callees` 列出的 12 条引用里没有它（2026-12-04 实测）。经访问函数或 mangled name 取元数据的类型照常报出。补上要改交叉引用的扫描，属于交叉引用召回的工作。
- 不是 library evolution 的模块里，internal 协议根本不生成 `Tq` 符号，所以哪怕没剥符号，这类协议的要求名也打不出来；fixture 里的协议就是这样，测试按 witness 的位置认。

**收尾时必须判断两件事**（判断结果写进决策日志，不允许沉默跳过）：

- **要不要配套专题文章** —— 「跟 thunk 只跟一层、只给没名字的实现列引用」这类取舍若在模块文档里写不下，再写实现说明。
- **有没有引入新术语** —— 「witness 入口」（entry）若在文档里反复出现，登记进 `Documentations/Glossary.md`。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-04 | Created as Draft | 在 iOS 27.2 模拟器 UIKitCore 的 internal 协议 `Arrangement_Internal` 上，要求名、witness thunk 与实现的名字都被剥掉，旧版模拟器的单文件同样不留 Swift 本地符号；经 IDA 手工追到实现后，看到被调函数足以说明要求的用途。用户选定让 dump 同时打出实现地址与被调函数。 |
| 2026-12-04 | 自定的初始取舍 | 新开 `--emit-witness-implementations`，不并进 `--emit-pwt-addresses`（要构造交叉引用分析器，有成本）；引用只给没名字的实现列；不进 interface；去掉运行时辅助调用；打印前一次算好整个镜像；非 arm64 输入报 warning 后照常 dump。用户可推翻。 |
| 2026-12-04 | Accepted | 用户批准，开始实现。 |
| 2026-12-04 | In Progress | 在 `feature/witness-implementation-references` 上实现；开工提交时漏改状态，第 2 步后补上。 |
| 2026-12-04 | 引用种类拆细 | 详细设计里的 `type(String)` 拆成 `swiftType(mangledName:)` 与 `objectiveCClass(name:)`，另加 `objectiveCInstanceVariable(className:name:)`：交叉引用分析分别报这几种，拆开后排版能各写前缀（`type` / `class` / `ivar`），宿主也不必再猜一个字符串是哪种。另加 `WitnessImplementation.isReachedThroughTailCall`。 |
| 2026-12-04 | 求入口的代码放在渲染层 | `WitnessRecordKind`、`WitnessSite`、`ConformanceWitnessSites` 放进 `SwiftDeclarationRendering` 的 package 级 helper，dumper 与 SwiftSectionKit 的 provider 共用。 |
| 2026-12-04 | 别的镜像的要求按 `.unknown` 处理 | resilient witness 的要求描述符是 bind 来的符号时读不到 flags：按描述符符号是否 method descriptor 决定问不问，问时先当代码、再当函数指针记录。第 1 步的测试撞出一个 trap：把代码当记录解出的负偏移被转成地址；改为负偏移直接视为「不是函数」。 |
| 2026-12-04 | 被调方分配的 coroutine 的认法 | 照 Swift 运行时的 `isCalleeAllocatedCoroutine`：coroutine 种类且带 async 位。 |
| 2026-12-04 | `SwiftSectionKit` 依赖 `MachOAddressResolution` | 读 witness table 槽位用 `SlotResolver`，它在 MachOKitExtensions 的这个产品里；Tuist 工程按 `Package.swift` 映射，不用另改。 |
| 2026-12-04 | fixture 的做法 | 用 `FixtureCompiler` 加 `-Xlinker -x` 在链接时去掉本地符号，代替另跑 `strip -x`；两份 arm64 构建的模块名等长，代码地址一致，留符号的那份当地面真值。加 `-O -wmo` 变体：单文件 `-O` 不是整模块优化，没人调用的 witness 不会被删。类型引用的测试改用泛型类，因为非泛型类的元数据按地址取、交叉引用不报（见「后续项」）。 |
| 2026-12-04 | CLI 测试并进现有用例 | 新开关加进 `CommandRequestMappingTests` 的「dump flags reach their fields」，不单开一条。 |
| 2026-12-04 | 折叠进来的符号只给个数 | 第 4 步量 iOS 27.2 模拟器 SwiftUI 时，只 dump 遵循一节从 3.8 秒涨到 394 秒、峰值内存 5.5 GB、输出 2 GB：相同代码折叠在一个 witness 地址上放了上千个符号，每个都 demangle 后打成一行 `also named`。改为在 witness 行末注明折叠进来的符号个数（`foldedSymbolsAreCountedNotListed` 守住）；这个个数同时提醒读者那个名字可能是借来的。`WitnessImplementation.foldedSymbolNames` 仍完整保留给宿主。 |
| 2026-12-04 | 实现完成，待用户看过后收尾 | 四个落地步骤做完。完整验证在 Ultra（Xcode 27.2，ad-hoc 签名的 27.2 fixture）上跑全量（跳过 IntegrationTests），与同一份 fixture 下 `next` 基线的失败清单逐行相同，本次新增的三个套件全绿。配套文档：`Modules/SwiftSectionKit.md` 与 `Modules/CrossReferenceAnalysis.md` 的条目已写清 provider 的位置、契约与成本，不另写实现说明。新术语：没有——「witness 入口」只在本提案和模块文档里用，按字面就能懂，不登记术语表。 |
| 2026-12-04 | Implemented，取号 0116 | 用户看过后正式收尾：合入 `next` 并推送，编号取远端 `main` 与 `next` 的最大号 0115 加一；演进账本记为第 162 节。收尾前的验证沿用实现时的结果（全量与基线失败清单相同；之后只改了 witness 排版一处，相关两个套件重跑全绿、全部测试目标编过）。 |
