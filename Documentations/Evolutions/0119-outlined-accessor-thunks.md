# 0119 - 读出被 machine outliner 拆开的 accessor thunk：outlined helper、opaque 类型分支与 re-export 依赖

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-08
- **最后更新**: 2026-12-08
- **所属愿景**: 无
- **关联提案**: [0028](0028-offline-opaque-accessor-thunk-resolution.md)（版本检查的形状识别）、[0029](0029-thunk-type-construction-evaluation.md)（符号求值器）、[0030](0030-standalone-file-thunk-resolution.md)（独立文件经 bind 名找依赖镜像）、[0031](0031-merged-accessor-inline-evaluation.md)（跟进没名字的被调函数）、[0033](0033-by-name-opaque-reference-expansion.md)（按名 opaque 引用的展开）
- **实现分支 / PR**: 本库 `feature/outlined-accessor-thunks`，合进 `next`；MachOKitExtensions `feature/reexported-dependency-traversal`，合进 `main` 并发 3.7.0
- **配套文档**: [AccessorThunkResolutionExplained.md](../Internal/AccessorThunkResolutionExplained.md)「按体积优化编出的 thunk」与「只链接 SwiftUI 的根：跟随 re-export」两节、[OpaqueTypeResolutionProgress.md](../Internal/OpaqueTypeResolutionProgress.md) 第 8 批，以及 MachOKitExtensions 的 `Documentations/Internal/DependencyResolution.md`「三种遍历各给谁用」
- **网页版**: 同目录同名的 `.html`

## 摘要

macOS 27.2 的 ControlCenter 主二进制（第一个 app 样本）跑 `swift-section interface` 有 5 行 `accessor function at N`，来自 4 个 kind-9 accessor thunk。这些 thunk 是按体积优化编出来的：编译器的 machine outliner（把重复指令序列抽成没有栈帧的小函数的优化）把版本检查的四个参数、给 accessor 传的参数、甚至 opaque 描述符的地址都挪进了 outlined helper，读取器认不出版本检查，跟进 helper 之后又按调用约定丢掉了它设的寄存器和栈。其中一个 thunk 的两支是 SwiftUI 的 opaque 类型（经 `swift_getOpaqueTypeMetadata2` 取得），求值器从没建模过这个入口；泛型参数还用 128 位的 `q` 寄存器搬运。另外，所有只链接 SwiftUI 的 macOS 二进制都卡在同一处依赖查找上：`ModifiedContent` 的 accessor、`onChange` 的 opaque 描述符由 SwiftUICore 导出，SwiftUI 只是 re-export 它，而读取器只在根二进制直接链接的库里找符号。本提案补齐这四件事：MachOKitExtensions 的 `MachODependencies` 新增一种跟随 re-export 的遍历，本库的 thunk 分析认 outlined helper、建模 opaque 类型分支和 SIMD 寄存器的 load/store。目标是 ControlCenter 5 → 0，Apple 框架样本的输出逐字节不变。

## 动机

用户在 ControlCenter 27.2 的 interface 里看到 `BentoBoxExpandedView.Body` 的内层是 `accessor function at 42092`。复现命令（Ultra，当前 `next` 的 release 构建）：

```bash
swift-section interface -a arm64e /System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter \
  | grep -c 'accessor function at'        # 5
```

5 行来自 4 个 thunk（偏移 = 地址 − 0x100000000）：

| thunk | 出现的位置 | 版本检查 | 两支 |
|---|---|---|---|
| 42092（`0x10000a46c`） | `BentoBoxExpandedView.Body` 等 2 行 | macOS 26.0，经 helper `0x10000d750` | SwiftUI 的 opaque 类型：`staticAllowsWindowActivationEvents()` / `allowsWindowActivationEvents(_:)` |
| 42264（`0x10000a518`） | 1 行 `typealias Body = accessor function at 42264` | macOS 26.4，经 helper `0x10000d870` | `ModifiedContent<A, _TaskModifier2>` / `ModifiedContent<A, _TaskModifier>` |
| 6044136（`0x1005c39e8`） | 1 行 | macOS 26.4，经 helper | `ModifiedContent<A, _TaskValueModifier2<B>>` / `…_TaskValueModifier<B>>`，参数经 helper `0x1005c40d4` 设进 `x1`/`x2` |
| 30116（`0x1000075a4`） | 1 行里的 `Pack{…}` 三处 | macOS 26.0，经 helper | `_TagTraitWritingModifier` / `_TraitWritingModifier<TagValueTraitKey<…>>`，中间多处 outlined helper |

同一份输出里 `@_opaqueReturnTypeOf("$s7SwiftUI4ViewPAAE8onChange…", 0) __<…>` 这类按名引用没有展开，原因是下文的第四个阻塞点。整份 interface 只有 1 条 SE-0360 分支注释，读出来的那条与这四个 thunk 无关。

这不是 ControlCenter 独有的：任何按 `-Osize` 编、用 `if #available` 选 SwiftUI modifier 的 app 都会产生这种 thunk（见前期调研里的小实验），而只链接 SwiftUI 的 macOS app，连不经 outliner 的 thunk 和按名 opaque 引用也读不出。进度文档 [OpaqueTypeResolutionProgress.md](../Internal/OpaqueTypeResolutionProgress.md) 写的「kind-9 剩 0 处」只覆盖了 Apple 框架样本。

## 前期调研

- **版本检查只经两个 outlined helper 调用。** ControlCenter arm64e slice 里，已剥符号的 `__isPlatformVersionAtLeast`（`0x1006ac34c`，按四个参数的用法认定）只被两处调用：`0x10000d76c` 和 `0x10000d88c`，都是 `b` 尾调用。所在的 helper 分别是 `mov w0, #1; mov w1, #0x1a; mov w2, #0; mov w3, #0` + arm64e 的 LR 校验三条（`eor x16, x30, x30, lsl #1; tbz x16, #62; brk`）+ `b`（macOS 26.0），以及同形状的 macOS 26.4。thunk 里只剩 `bl 0x10000d750` / `bl 0x10000d870`。出处：`otool -arch arm64e -tvV` 的反汇编。
- **现有的版本检查识别只看 thunk 自己的指令。** `AccessorThunkAnalyzer.indexOfAvailabilityCheckCall(in:)`（`Sources/Analysis/SwiftThunkAnalysis/Analysis/AccessorThunkAnalyzer.swift`）要求 `bl` 前面紧挨着四条写 `w0`–`w3` 的立即数；按名识别只在 `___isPlatformVersionAtLeast` 留有本地符号时生效（`MachOThunkEnvironment.runtimeEntryPointsByName`），ControlCenter 已剥符号。认不出时走 `unconditionalProgram`，分支注释随之丢失。
- **跟进被调函数后按 AAPCS 丢寄存器。** `ThunkTypeEvaluator.call(_:staticTarget:at:policy:)` 跟进成功后执行 `forgetCallerSavedRegisters()`，只把被调方离开时的 `x0` 写回；被调方往调用方栈上写的槽也不带回来（`followedEvaluator` 复制的是一份栈模型）。这条规则是 [0031](0031-merged-accessor-inline-evaluation.md) 为有栈帧的合并 accessor 定的，对 outlined helper 不成立：helper 存在的意义就是替调用方设寄存器和栈槽，例如 `0x1005c40d4` 是 `mov w0, #0xff; mov x1, x20; mov x2, x21; ret`，`0x10000d694` 是 `ldr q0, [sp]; str d0, [sp, #0x10]; str x19, [sp, #0x18]; adrp x16; ldr x16, [x16, #0x9b0]; pacda x16, x17; ret`（描述符放进 `x16` 返回）。
- **`swift_getOpaqueTypeMetadata2` 没有建模。** thunk 42092 的两支各调一个 helper 拿到描述符和参数缓冲区，然后 `mov x2, x16; add x1, sp, #0x10; mov x0, #0; mov x3, #0; bl _swift_getOpaqueTypeMetadata2`。`ThunkCallee` 与 `ThunkTypeExpression`（`ThunkTypeExpression.swift`）都没有 opaque 类型这一项；系统日志里能看到 `_swift_getOpaqueTypeMetadata2 is exported by /usr/lib/swift/libswiftCore.dylib but is not one of its metadata accessors`。描述符来自 GOT bind（`_$s7SwiftUI4ViewPAAE34staticAllowsWindowActivationEventsQryFQOMQ`、`…allowsWindowActivationEventsyQrSbSgFQOMQ`），`ThunkTypeEvaluator.loaded(fromSlotAt:)` 对不是函数的 bind 返回 `nil`。
- **SIMD 寄存器没有建模。** 同一个 thunk 用 `ldr q0, [x0]` / `str q0, [sp]` 把两个泛型参数字整体搬到栈上，helper 再 `ldr q0, [sp]; str d0, [sp, #0x10]`。`CapstoneThunkDecoder.thunkRegister(from:)` 只映射通用寄存器，这三条都成了 `unmodelled`，而且写入 `q0` 时什么也不忘。
- **依赖查找不跟 re-export。** `DependencyImageResolver.images(for:)`（`Sources/Analysis/SwiftThunkAnalysis/Resolution/DependencyImageResolver.swift`）用 `DependencyClosure(root:searchPaths:traversal: .direct)`，注释说「bind 只会指向根自己链接的库，更深的遍历只会加进 bind 指不到的镜像」。这对 re-export 不成立：dyld 解析指向 SwiftUI 的 bind 时，也会去 SwiftUI re-export 的库里找。宿主 27.2 上 `dyld_info -dependents` 显示 SwiftUI re-export 了 `SwiftUICore`、`CoreTransferable`、`DeveloperToolsSupport`；`dyld_info -exports` 显示 `_$s7SwiftUI15ModifiedContentVMa` 与 `…onChange2of7initial_…QOMQ` 由 SwiftUICore 导出，`…staticAllowsWindowActivationEvents…QOMQ` 与 `_$s7SwiftUI14_TaskModifier2VMa` 由 SwiftUI 导出。ControlCenter 只链接 SwiftUI（`otool -L`）。同一个 resolver 也是按名 opaque 展开（`Node+OpaqueType.swift` 的 `foreignOpaqueType(referencedBy:)`）查描述符的地方，所以 `onChange` 那类引用一并没展开。`MachODependencies` 现在只有 `.direct` / `.transitive` 两种遍历（MachOKitExtensions `Sources/Images/MachODependencies/DependencyClosure.swift`）；MachOKit 的 `DependedDylib.type` 能区分 `.reexport`。
- **下游没有人 switch 这些公开枚举。** 在 RuntimeViewer、MachOKitUI、swift-decompiler、REAgent 里搜 `ThunkOperation`、`ThunkTypeExpression`、`ThunkCallee`、`ThunkCandidate`、`ThunkRegister`、`DependencyTraversal`，没有命中；本库里 `DependencyTraversal` 也只作参数传。
- **验证过什么**
  - **小实验：按体积优化现编的 dylib 能不能复现被拆开的 thunk** —— 做法：在 Ultra 上用 Xcode 27.2（Swift 6.4.2）把一个链接 SwiftUI 的小文件分别按 `-Osize` 与 `-O`（`-target arm64-apple-macos15.0`）编成 dylib，文件里有两个 view：一个的 `body` 经 `if #available(macOS 26.0, *)` 在 `glassEffect()` 与 `background(.ultraThinMaterial)` 之间选（两支都是 SwiftUI 的 opaque 类型），一个用 `.task {}`（SwiftUI 内联代码按 macOS 26.4 在 `_TaskModifier2` 与 `_TaskModifier` 间选）；结论：`-Osize` 产生 14 个 `_OUTLINED_FUNCTION_*`，版本检查全部进了 helper，其中一个 helper 在四个立即数之前还先 `ldp x19, x21, [x0]` 取了参数；`-O` 下版本检查留在 thunk 里；两种构建的两个 `Body` 用当前读取器都读不出（`accessor function at N`），连 `-O` 的 `.task` 那个也不行，因为两支尾调用的 `ModifiedContent` accessor 在 SwiftUICore 里、探针只链接 SwiftUI，这就是 re-export 阻塞点的来源；证据：`nm libOutlinedProbe-Osize.dylib | grep -c OUTLINED_FUNCTION` → `14`，`otool -tvV` 里 `_OUTLINED_FUNCTION_3` 与 `_OUTLINED_FUNCTION_6` 以 `b ___isPlatformVersionAtLeast` 结尾，系统日志 `no search path located an image exporting _$s7SwiftUI15ModifiedContentVMa`；实验放在 Ultra 的 `/tmp/spikes/OutlinedThunk/`，与项目代码无关，没建分支。
  - 结论用于测试方案：现编 fixture 能在每台 macOS 27 机器上复现 outlined helper、opaque 类型分支和 re-export 三件事；SIMD 搬运只在 ControlCenter 里见到，用合成指令序列和解码器字节测试覆盖，再加一个按 ControlCenter UUID 门控的真二进制测试。
  - 推测：ControlCenter 按 `-Osize` 编译。依据只有 outlined helper 的形状与小实验一致，没有构建记录可查。

## 提议方案

四块改动，前三块在本库的 `SwiftThunkAnalysis`，第四块跨两个仓库。

1. **认出经 outlined helper 做的版本检查。** 分析器遇到一条 `bl H`，前面没有四个立即数时，向环境要 `H` 的指令；`H` 不动栈指针、以 `b X` 离开自己，且 `b X` 之前（跳过 arm64e 的 LR 校验三条）紧挨着四条写 `w0`–`w3` 的立即数，这条 `bl H` 就是版本检查。参数从 `H` 里读，`PlatformAvailabilityCheck.checkFunctionAddress` 记 `X`，`X` 进 `callTargetsLeftOpaque`。`H` 本身照常被求值器跟进，它在立即数之前做的事（取参数）因此保留下来。
2. **跟进无栈帧函数时采纳它的全部效果。** 被跟进的函数一次也没改过栈指针，就按「内联」处理：它离开时的寄存器表、SIMD 字和栈槽整份成为调用方的状态；它以尾调用离开时，再按那个尾调用目标的调用约定忘掉 `x0`–`x17` 和调用方保存的 SIMD 字，`x0` 取尾调用的结果。开过栈帧的函数照旧按 AAPCS 处理。顺带修一个同类漏洞：尾调用到一个既认不出也跟不进的函数时，现在直接以未知结果离开而不忘任何寄存器，改为先忘掉调用方保存的寄存器。
3. **建模 opaque 类型分支与 SIMD 搬运。**
   - `swift_getOpaqueTypeMetadata2(request, arguments, descriptor, index)`（以及旧版 `swift_getOpaqueTypeMetadata`，参数相同）认作新的 `ThunkCallee.opaqueTypeMetadata`，结果是新的 `ThunkTypeExpression.opaqueType(descriptor:ordinal:typeArguments:)`。
   - 描述符有两种来源：本镜像内的地址（`adrp`/`add`，`.address`），或 GOT 槽按名 bind 到别的镜像（新的求值器值 `.boundSymbol`，名字来自 `slotSymbolName(at:)`）。
   - 参数缓冲区里哪几个字是类型，由描述符的泛型上下文决定，但要去掉 opaque 结果类型自己的那一层：环境协议新增 `argumentSlots(ofOpaqueTypeDescriptor:)`，`MachOThunkEnvironment` 在本镜像或经 `DependencyImageResolver` 定位到的镜像里读描述符，取 `GenericParameterDepthLayout.make(forOpaqueType:genericContext:in:)` 的层次，丢掉最后一层的参数和它们的 conformance 要求（实现时实测发现，见决策日志）。
   - 节点构造器把它变成与 `SymbolicDemangler` 读按名引用时同形状的 `opaqueType` 节点（`opaqueReturnTypeOf` + 序号 + 按深度分层的参数），之后的参数替换与 [0033](0033-by-name-opaque-reference-expansion.md) 的按名展开原样接手，不改渲染层。
   - 解码器认 `q`/`d` 寄存器的 `ldr`/`ldur`/`str`/`stur`/`ldp`/`stp`（不含 write-back 形式），SIMD 寄存器的任何宽度折叠成一个 `ThunkRegister`；求值器按 64 位字记它们的值，`unmodelled` 指令写到的 SIMD 寄存器一并忘掉。
4. **依赖查找跟随 re-export。** MachOKitExtensions 的 `DependencyTraversal` 新增 `.directAndReexported`：根的直接依赖，加上它们 re-export（`LC_REEXPORT_DYLIB`）的库，递归到底——正是 dyld 解析根的 bind 时会搜的那批镜像。本库的 `DependencyImageResolver` 改用它；它同时服务于 thunk 读取器的 bind 查找和按名 opaque 展开。MachOKitExtensions 先发 3.7.0，本库再把下限抬到 3.7.0。

### 非目标

- **开栈帧的 outlined helper**（outliner 在 helper 里自己保存 LR 的那种形式）：这次的样本里没有出现，照旧按 AAPCS 处理，不采纳它的效果。
- **描述符地址落在 cache 里另一个镜像的 opaque 类型分支**：样本里没有；这种 thunk 仍留占位，不猜。
- **进程内（`MachOImage`）那条路**：泛型 conformer 的 kind-9 缺口是另一件事，不在这里。
- **按 bind 的 ordinal 精确解析**：查找仍按名字在一批镜像里依次找；只是把 re-export 加进这批镜像。
- **`swift_getOpaqueTypeConformance2` 一类的 conformance thunk**：命名类型不需要读它们。
- **`SwiftInterfaceBuilderDependencies` 里另一处 `.direct` 遍历**：用途不同（interface 的依赖清单），不动。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| MachOKitExtensions `Sources/Images/MachODependencies/DependencyClosure.swift` · `DependencyTraversal`、`DependencyClosure` | 修改 | 新增 `case directAndReexported`；遍历时第一层取根的全部依赖，之后每层只取 `type == .reexport` 的依赖 | 让按名查找覆盖 dyld 实际会搜的镜像 | 1 |
| MachOKitExtensions `Tests/MachODependenciesTests/ReexportedDependencyTraversalTests.swift` | 新增 | 用现编的、只链接 SwiftUI 的 dylib 做根，断言新遍历含 SwiftUICore 且排在直接依赖之后，`.direct` 不含 | 钉住遍历范围与顺序 | 1 |
| MachOKitExtensions `Documentations/Internal/DependencyResolution.md` | 修改 | 加一节讲三种遍历各给谁用、re-export 为什么要单独一种 | 文档与代码同批 | 1 |
| `Sources/Analysis/SwiftThunkAnalysis/Resolution/DependencyImageResolver.swift` · `DependencyImageResolver` | 修改 | `traversal: .direct` → `.directAndReexported`，改掉「只看直接依赖」的注释 | 第四个阻塞点 | 2 |
| `Package.swift` | 修改 | 开发期用 `swift package edit` 指向 MachOKitExtensions 功能 worktree；落地时下限抬到 `from: "3.7.0"` 并补注释 | 新遍历在 3.7.0 才有 | 2、10 |
| `Sources/Analysis/SwiftThunkAnalysis/Instructions/ThunkInstruction.swift` · `ThunkRegister`、`ThunkOperation` | 修改 | `ThunkRegister.simd(_:)` / `isSIMD`；新增 `loadSIMDRegistersFromMemory`、`storeSIMDRegistersToMemory` | SIMD 搬运 | 3 |
| `Sources/Analysis/SwiftThunkAnalysis/Instructions/CapstoneThunkDecoder.swift` | 修改 | 映射 `b`/`h`/`s`/`d`/`q`/`v` 寄存器；解码 `q`/`d` 的单寄存器与成对 load/store；`writtenRegisters` 带上 SIMD 寄存器 | 同上 | 3 |
| `Sources/Analysis/SwiftThunkAnalysis/Analysis/ThunkRegisterTracker.swift` | 修改 | 两个新操作：load 忘掉目标，store 不动 | 穷尽 switch | 3 |
| `Sources/Analysis/SwiftThunkAnalysis/ObjCMembers/ObjCMethodThunkReferences.swift` | 修改（如需） | 穷尽 switch 补新 case | 编译 | 3 |
| `Sources/Analysis/SwiftThunkAnalysis/Analysis/ThunkTypeEvaluator.swift` · `ThunkTypeEvaluator` | 修改 | SIMD 字的 load/store/遗忘；调用后按 AAPCS 保留 `v8`–`v15` 低 64 位；无栈帧被调方的效果整份采纳；尾调用到认不出的目标时先忘调用方保存寄存器 | 阻塞点二、三 | 4 |
| `Sources/Analysis/SwiftThunkAnalysis/Analysis/AccessorThunkAnalyzer.swift` · `AccessorThunkAnalyzer` | 修改 | `indexOfAvailabilityCheckCall` 改为同时认 outlined helper，返回调用位置、检查参数和要留着不跟的目标 | 阻塞点一 | 5 |
| `Sources/Analysis/SwiftThunkAnalysis/Analysis/AccessorThunkProgram.swift` · `PlatformAvailabilityCheck` | 修改 | 只改文档：`checkFunctionAddress` 可以是经 helper 尾调用到的检查函数 | 语义说明 | 5 |
| `Sources/Analysis/SwiftThunkAnalysis/Analysis/ThunkTypeExpression.swift` · `ThunkTypeExpression`、`ThunkCallee`、`ThunkEvaluationEnvironment` | 修改 | `.opaqueType(descriptor:ordinal:typeArguments:)` 与嵌套的 `OpaqueTypeDescriptorReference`；`ThunkCallee.opaqueTypeMetadata`；协议要求 `argumentSlots(ofOpaqueTypeDescriptor:)`，默认实现返回 `nil` | opaque 类型分支 | 6 |
| `ThunkTypeEvaluator.swift` · `ThunkTypeEvaluator.Value` | 修改 | 新增 `.boundSymbol(String)`；`apply(callee:)` 处理 `.opaqueTypeMetadata` | 同上 | 6 |
| `Sources/Analysis/SwiftThunkAnalysis/Resolution/MachOThunkEnvironment.swift` · `MachOThunkEnvironment` | 修改 | `runtimeEntryPointsByName` 加两个入口名；实现 `argumentSlots(ofOpaqueTypeDescriptor:)`；新增 package 方法给节点构造器取描述符的深度布局 | 同上 | 6 |
| `Sources/Analysis/SwiftThunkAnalysis/Resolution/ThunkTypeNodeBuilder.swift` · `ThunkTypeNodeBuilder` | 修改 | `.opaqueType` → `opaqueType` 节点：bind 名经 demangle 取 `opaqueReturnTypeOf`，本镜像地址生成与 `SymbolicDemangler` 相同的描述符引用节点；参数按描述符的深度布局分层 | 同上 | 7 |
| `Tests/SwiftThunkAnalysisTests/CapstoneThunkDecoderTests.swift` | 修改 | 用 ControlCenter 里的真实编码测 SIMD load/store 与 `movi` 的写入 | 步骤 3 的行为 | 3 |
| `Tests/SwiftThunkAnalysisTests/ThunkTypeEvaluatorTests.swift` | 修改 | 合成序列：无栈帧 helper 设的寄存器与栈槽保留、开栈帧的照旧丢、SIMD 经栈往返、opaque 元数据调用 | 步骤 4、6 的行为 | 4、6 |
| `Tests/SwiftThunkAnalysisTests/AccessorThunkAnalyzerTests.swift` | 修改 | 合成序列加表格化环境：经 helper 的版本检查、helper 先取参数再检查、helper 不是这种形状时不认 | 步骤 5 的行为 | 5 |
| `Tests/SwiftThunkAnalysisTests/OutlinedAccessorThunkFixtureTests.swift` | 新增 | 现编 `-Osize` 与 `-O` 两份探针 dylib（链接 SwiftUI），断言两个 `Body` 的候选与版本 | 端到端 | 8 |
| `Tests/SwiftThunkAnalysisTests/ControlCenterOutlinedThunkTests.swift` | 新增 | 按 arm64e UUID 门控：四个 thunk 全部读出，候选与条件逐条核对 | 真二进制回归 | 8 |
| `Tests/SwiftInterfaceTests/`（具体文件实现时定） | 新增 | 对现编探针跑 interface，断言 `Body` 文本与分支注释 | 输出层 | 8 |
| `Documentations/Internal/AccessorThunkResolutionExplained.md`、`OpaqueTypeResolutionProgress.md`、`Internal/Modules/SwiftThunkAnalysis.md`、`ProjectEvolutionLog.md`、`Glossary.md`、`Evolutions/README.md`、`Documentations/README.md` | 修改 | 新样本、新形状、新批次、术语 outlined helper | 文档同批 | 9 |

## 架构图

改了什么：

```text
MachOKitExtensions
  MachODependencies
    DependencyTraversal
      case direct
+     case directAndReexported        root's dependencies + LC_REEXPORT_DYLIB, recursively
      case transitive
~   DependencyClosure                 follows only re-exports below the first level

MachOSwiftSection
  SwiftThunkAnalysis
    Instructions/
~     ThunkRegister                   + simd(_:), isSIMD
~     ThunkOperation                  + loadSIMDRegistersFromMemory, storeSIMDRegistersToMemory
~     CapstoneThunkDecoder            q/d loads and stores; SIMD writes reported
    Analysis/
~     ThunkRegisterTracker            the two new operations
~     ThunkTypeExpression             + opaqueType(descriptor:ordinal:typeArguments:)
                                      + OpaqueTypeDescriptorReference { address, boundSymbol }
~     ThunkCallee                     + opaqueTypeMetadata
~     ThunkEvaluationEnvironment      + argumentSlots(ofOpaqueTypeDescriptor:)   default nil
~     ThunkTypeEvaluator              + Value.boundSymbol, SIMD words,
                                        frameless callee adopted, tail-call clobber
~     AccessorThunkAnalyzer           availability check behind an outlined helper
    Resolution/
~     MachOThunkEnvironment           swift_getOpaqueTypeMetadata2, descriptor slots
~     DependencyImageResolver         .direct -> .directAndReexported
~     ThunkTypeNodeBuilder            .opaqueType -> opaqueType node
  SwiftDeclarationRendering           unchanged: by-name expansion takes the node as is
```

thunk 42092 的数据流，改动前后：

```text
thunk 0x10000a46c   (args buffer x0 = [Self, Self: View])
  ldr q0, [x0] ; str q0, [sp]
-   unmodelled: the two words are lost
+   q0 = [argument 0, argument 1] -> stack[-0x40], stack[-0x38]
  bl helper 0x10000d750 ──> mov w0..w3 #(1, 26, 0, 0) ; eor/tbz/brk ; b __isPlatformVersionAtLeast
-   no four immediates in the thunk: no availability check, no branch comment
+   availability check macOS 26.0; __isPlatformVersionAtLeast left opaque
  cbz w0
  ├─ satisfied:     bl helper 0x10000d694 ──> stack[sp+0x10..0x18] = args ; x16 = bind(…staticAllowsWindowActivationEvents…QOMQ)
  └─ not satisfied: bl helper 0x10000d6b4 ──> same, … allowsWindowActivationEvents…QOMQ
-   after return: x1–x17 and the helper's stack writes dropped
+   frameless helper: x16 and stack slots kept
  bl swift_getOpaqueTypeMetadata2(0, sp+0x10, x16, 0)
-   unknown callee -> nil -> "accessor function at 42092"
+   opaqueType(descriptor: boundSymbol(name), ordinal: 0, typeArguments: [argument 0])
        │ argument slots of the descriptor
        └─ DependencyImageResolver.location(ofExportedSymbol: name)
-            direct dependencies only: SwiftUI              (misses SwiftUICore's symbols)
+            direct + re-exported: SwiftUI, SwiftUICore, …  (dyld's bind search set)
  ThunkTypeNodeBuilder -> opaqueType(opaqueReturnTypeOf(View.staticAllowsWindowActivationEvents()), 0, [[A]])
  Node+OpaqueType      -> substitute A, then by-name expansion (unchanged code)
```

## 详细设计

### MachOKitExtensions：`DependencyTraversal.directAndReexported`

```swift
public enum DependencyTraversal: Sendable, Hashable {
    /// Only the root's own `LC_LOAD_DYLIB`-family entries.
    case direct
    /// The root's own dependencies, and every library one of them re-exports
    /// (`LC_REEXPORT_DYLIB`), recursively — the images dyld searches when it
    /// resolves one of the root's binds. A framework that moved its
    /// implementation into a re-exported library (SwiftUI and SwiftUICore)
    /// exports nothing under its own name for those symbols.
    case directAndReexported
    /// The root's dependencies, their dependencies, and so on — breadth-first.
    case transitive
}
```

调用点：

```swift
let closure = DependencyClosure(root: root, searchPaths: searchPaths, traversal: .directAndReexported)
```

遍历沿用现有的广度优先循环：第一层（根）取全部依赖，之后的层只取 `dependencies.filter { $0.type == .reexport }`。`images` 的顺序契约写成：根的直接依赖按 load command 顺序在前，re-export 进来的库按广度优先排在后面。去重规则不变（裸镜像名、镜像身份）。名字照 `direct` / `transitive` 的形容词形式取；先例是 dyld 的说法 "re-exported dylib"。

### 本库：SIMD 寄存器

```swift
extension ThunkRegister {
    /// `v<number>` — a SIMD&FP register, every width (`b`, `h`, `s`, `d`, `q`, `v`) folded onto one, numbered past the general-purpose file and the stack pointer.
    public static func simd(_ number: Int) -> ThunkRegister   // ThunkRegister(number: 64 + number)
    public var isSIMD: Bool { get }
}

public enum ThunkOperation {
    // …existing cases…
    /// `ldr q0, [x0]`, `ldr d0, [sp, #8]`, `ldp q0, q1, [sp]` — SIMD&FP registers loaded from consecutive memory, each one (`d`) or two (`q`) words wide. Write-back forms stay unmodelled.
    case loadSIMDRegistersFromMemory(destinations: [ThunkRegister], base: ThunkRegister, displacement: Int64, wordsPerRegister: Int)
    /// `str q0, [sp]`, `str d0, [sp, #0x10]`, `stp q0, q1, [sp]` — the reverse.
    case storeSIMDRegistersToMemory(sources: [ThunkRegister], base: ThunkRegister, displacement: Int64, wordsPerRegister: Int)
}
```

求值器内部加 `valuesBySIMDWord: [SIMDWord: Value]`（`SIMDWord` 是寄存器号加字序号 0/1 的私有结构）。load 第 `i` 个寄存器第 `k` 个字取自 `displacement + (i * wordsPerRegister + k) * 8`；`d` 宽的 load 忘掉第 1 个字。store 反过来。`.unmodelled` 写到 SIMD 寄存器时两个字都忘。`forgetCallerSavedRegisters()` 忘掉全部 SIMD 字，只留 `v8`–`v15` 的第 0 个字（AAPCS64 规定由被调方保存的只有它们的低 64 位）。`s`/`h`/`b` 宽的 load/store 不建模，写入照样经 `writtenRegisters` 忘掉。

### 本库：无栈帧被调方的效果

`ThunkTypeEvaluator` 记一个私有标志 `movedStackPointer`：任何一步给 `sp` 赋值、忘掉 `sp`、或执行 write-back 时置位。`follow(functionAt:calledFrom:policy:)` 返回的 `FollowedCall` 带上被调求值器的最终状态和这个标志。`call(_:staticTarget:at:policy:)` 改成：

```swift
if followed.leftFunction && followed.ranInCallersFrame {
    // An outlined helper that returned: its writes are the caller's, exactly as if inlined.
    valuesByRegister = followed.valuesByRegister
    valuesBySIMDWord = followed.valuesBySIMDWord
    valuesByStackOffset = followed.valuesByStackOffset
    lastComparison = nil
} else {
    forgetCallerSavedRegisters()
    assign(followed.valueOnLeaving, to: ThunkRegister(number: 0))
}
```

**只采纳正常离开的那一次**（第 1 轮自审补上，见决策日志）：被调方要经 `ret` 或尾调用离开（含尾调用到被留着不跟或认不出的目标——版本检查 helper 正是这样离开的），它的状态才是返回时的状态。走进 `brk`、碰到建模不了的条件分支（两者在私有的 `Step` 里记为 `.abandoned`）、跳出解码范围、步数耗尽，都不算离开，那时的寄存器与栈是半途状态，采纳它会产出真实但错误的类型。`follow` 先按调用方的策略跑；这一次没读出类型且判定过条件，或者没有正常离开而相反方向正常离开了，就取相反方向那次；两个方向都没正常离开时按开栈帧函数的规则处理（忘 `x0`–`x17` 与调用方保存的 SIMD 字、`x0` 未知、不带回栈写入）。

被调方以尾调用离开时，它自己的求值器在 `tailCall` 里已经按那个目标处理过：认得的目标经 `apply(callee:)` 忘掉 `x0`–`x17`；认不出也跟不进的目标，这次改为先 `forgetCallerSavedRegisters()` 再以未知结果离开。这样版本检查 helper（`mov w0..w3; b <check>`）被采纳后，`w0` 是未知值而不是它设的平台号，`cbz w0` 仍由策略决定。

### 本库：经 helper 的版本检查

```swift
private struct AvailabilityCallSite {
    let instructionIndex: Int                 // the `bl` in the thunk
    let check: PlatformAvailabilityCheck      // arguments read where the immediates are
    let callTargetLeftOpaque: UInt64          // the check function itself
}

private static func availabilityCallSite(in instructions: [ThunkInstruction], environment: any ThunkEvaluationEnvironment) -> AvailabilityCallSite?
```

先按今天的规则找（四个立即数紧挨着 `bl X`，留着不跟的是 `X`）；找不到时，对每条 `bl H` 取 `environment.instructions(ofFunctionAt: H)`，满足下面全部条件就认：

- `H` 的指令里没有写 `sp` 的；
- `H` 以 `.branch(target: X)` 离开，`X` 不在 `H` 内；
- 那条 `b` 之前，跳过 arm64e LR 校验（只写 `x16`/`x17` 的 `unmodelled`、落空到 `brk` 的 `conditionalBranchNotModelled`、`brk`），紧挨着四条依次写 `w0`–`w3` 的 `moveImmediate`。

`PlatformAvailabilityCheck` 的公开形状不变。分析器之后的逻辑（看第一条被策略决定的条件、`cbz` / `cbnz` / `csel` 的方向）原样适用，因为 `cbz w0` 仍在 `bl H` 之后。

### 本库：opaque 类型分支

```swift
public indirect enum ThunkTypeExpression {
    // …existing cases…
    /// The opaque type `swift_getOpaqueTypeMetadata2` returns: the `ordinal`-th `some` result of the declaration the descriptor belongs to, for these type arguments (witness tables already dropped, in the descriptor's key-argument order).
    case opaqueType(descriptor: OpaqueTypeDescriptorReference, ordinal: Int, typeArguments: [ThunkTypeExpression])

    /// Where an opaque type descriptor is: an address in the image, or a GOT slot that binds to another image's `…QOMQ` symbol by name.
    public enum OpaqueTypeDescriptorReference: Sendable, Hashable {
        case address(UInt64)
        case boundSymbol(name: String)
    }
}

public enum ThunkCallee {
    // …existing cases…
    /// `swift_getOpaqueTypeMetadata2(request, arguments, descriptor, index)` (and `swift_getOpaqueTypeMetadata`, same arguments) — yields the opaque type the descriptor and index name, for the arguments in the buffer `x1` points at.
    case opaqueTypeMetadata
}

public protocol ThunkEvaluationEnvironment {
    // …existing requirements…
    /// The key-argument slots of an opaque type descriptor's generic context, or `nil` when the descriptor cannot be read.
    func argumentSlots(ofOpaqueTypeDescriptor descriptor: ThunkTypeExpression.OpaqueTypeDescriptorReference) -> [ThunkArgumentSlot]?
    /// The name a GOT slot binds to when that name is an opaque type descriptor's (`…QOMQ`), or `nil` (added in review round 2).
    func opaqueTypeDescriptorName(boundInSlotAt slotAddress: UInt64) -> String?
}

extension ThunkEvaluationEnvironment {
    public func argumentSlots(ofOpaqueTypeDescriptor descriptor: ThunkTypeExpression.OpaqueTypeDescriptorReference) -> [ThunkArgumentSlot]? { nil }
    public func opaqueTypeDescriptorName(boundInSlotAt slotAddress: UInt64) -> String? { nil }
}
```

`ThunkTypeEvaluator.Value` 加 `case boundSymbol(String)`：`loaded(fromSlotAt:)` 在能力标志、rebase 指针、可分类的 bind 函数都不是时，若 `opaqueTypeDescriptorName(boundInSlotAt:)` 给得出名字（bind 名 demangle 出来是 opaque 类型描述符）就返回它，其余 bind 照旧读成未知、交给策略（自审第 2 轮收窄，原写法是「`slotSymbolName(at:)` 给得出名字就返回」，见决策日志与已裁决清单 A106）。`isZero` 对它答 `false`，`typeExpression(of:)` 答 `nil`。

`apply(callee: .opaqueTypeMetadata)`：描述符取自 `x2`（`.address` 或 `.boundSymbol`，其余为未知），序号取自 `x3` 的立即数，参数缓冲区取自 `x1`（`.stackAddress` 读栈槽；`.argumentBuffer` 即 thunk 自己的缓冲区，第 `i` 个字是 `.argument(index: i)`）；按 `argumentSlots(ofOpaqueTypeDescriptor:)` 把类型槽的字转成表达式，任何一个转不出整个结果就是 `nil`，和 `boundType(accessorAddress:argumentSlots:)` 同一条规则。

`MachOThunkEnvironment.argumentSlots(ofOpaqueTypeDescriptor:)`：`.address` 在本镜像内时用本镜像的偏移；`.boundSymbol` 经 `dependencyImages.location(ofExportedSymbol:searchPaths:)` 定位镜像与偏移，定位不到时把名字记进 `unlocatedBindNames`（读取器据此报 `calleeInUnlocatedImage`）；定位到的位置必须真是 opaque 类型描述符。**参数槽不能直接用 `accessorArgumentSlots(ofDescriptorAt:in:)`**：opaque 描述符的泛型上下文是 opaque 的 interface signature，最后一层是 opaque 结果类型本身，它们和挂在它们上面的 conformance 要求都算 key argument；而调用方填缓冲区时只用声明自己的签名（IRGen 的 `withOpaqueTypeGenericArgs`）。所以私有的 `opaqueTypeArgumentSlots` 取 `GenericParameterDepthLayout.make(forOpaqueType:genericContext:in:)` 最后一层的参数个数 `n`，丢掉最后 `n` 个参数，再从 key 要求里丢掉 `numUnderlyingTypeArguments − n` 个见证表（按规范顺序它们排在最后）；层次读不出时答 `nil`。package 方法 `opaqueTypeDescriptorOrigin(of:)` 给节点构造器同一个描述符的镜像与偏移（按引用缓存），节点构造器自己用同一个 `make` 取层次，把扁平的类型参数分到各层。

`ThunkTypeNodeBuilder.typeNode(for: .opaqueType)`：

- `.boundSymbol(name)`：`demangleAsNodeTransient` 出 `global → opaqueTypeDescriptor → X`，取 `X`（`opaqueReturnTypeOf`），构造 `opaqueType(X, index(ordinal), typeList(typeList(第 0 层参数), typeList(第 1 层参数), …))`，套 `.type`。层次形状照 `SymbolicDemangler` 读按名引用时产生的节点（实现时用一条真实 mangled name 的 demangle 结果做对照测试）。
- `.address` 在本镜像：生成 `SymbolicDemangler` 对同一描述符的直接 symbolic reference 产生的那个节点，实现时同样用对照测试钉住。
- 其他情况答 `nil`，读取器报 `selectionNotRecognized`，输出仍是占位。

渲染层不改：`Node+OpaqueType.swift` 的 `AccessorFunctionReferenceRewriter` 把 kind-9 换成这个节点，`OpaqueTypeGenericParameterRewriter` 替换参数，`expandingNestedOpaqueTypes` 经 `foreignOpaqueType(referencedBy:)` 按名展开（第四块改动之后能在 SwiftUICore 找到描述符）。

## 替代方案考量

- **分析前把 outlined helper 的指令直接拼进 thunk 的指令流**（真正的「内联展开」）：能同时解决版本检查识别和寄存器丢失，但 helper 里的 `ret` 要改写成跳回、地址要重新编排，还要处理 helper 尾调用出去的情形；而求值器已经会跟进被调函数，只差「采纳效果」这一步。否。
- **把所有被跟进函数的效果都采纳，不分有没有栈帧**：开栈帧的函数在 prologue 用 write-back 保存寄存器，求值器会忘掉整个栈，epilogue 恢复出的 `x19` 等都成了未知，采纳反而会丢掉 AAPCS 保证不变的值，[0031](0031-merged-accessor-inline-evaluation.md) 的合并 accessor 就是这种函数。否。
- **按符号名认 `__isPlatformVersionAtLeast`**：发布的 app 剥了符号，名字不在；helper 也没有名字。否。
- **re-export 的查找写在本库的 `DependencyImageResolver` 里**：不用等 MachOKitExtensions 发版，但依赖解析是 `MachODependencies` 的职责（它是全库共享的那一份实现），本库只该选遍历方式。用户选了放进 MachOKitExtensions。
- **改用 `.transitive` 遍历**：能找到 SwiftUICore，但 SwiftUI 的传递闭包有数百个镜像，每个 standalone 根第一次查找都要打开它们；而 dyld 解析 bind 只会搜 re-export 链。否。
- **re-export 另开提案**：ControlCenter 的四个 thunk 里至少三个尾调用的 `ModifiedContent` accessor 在 SwiftUICore，不修它本提案的验收达不到。否。

## 影响

### 源码兼容性（source compatibility）

纯新增，但有两处是给公开枚举加 case：

- MachOKitExtensions：`DependencyTraversal` 加 `directAndReexported`。对它做穷尽 `switch` 的调用点会编不过；在本库、RuntimeViewer、MachOKitUI、swift-decompiler、REAgent 里查过，没有这样的调用点。
- 本库 `SwiftThunkAnalysis`：`ThunkOperation`、`ThunkTypeExpression`、`ThunkCallee` 各加 case，`ThunkTypeEvaluator.Value` 加 `boundSymbol`。同样只有本库内部 switch 它们，随本次一起改。
- `ThunkEvaluationEnvironment` 加的协议要求带默认实现，已有的遵循者不用改。

### ABI 兼容性（条件项）

不适用 —— 本库以 SPM 源码分发，使用方每次重新编译。

### 下游影响

- 本仓库：`SwiftThunkAnalysis` 与它的测试；`SwiftDeclarationRendering` 代码不变，但经它出来的 dump / interface 文本会变。
- **输出变化**：只链接 SwiftUI 的 macOS 独立二进制（第三方 app、系统 app）里，原先的 `accessor function at N` 会变成具体类型并带分支注释，原先没展开的 `@_opaqueReturnTypeOf("$s7SwiftUI…", n)` 会按 [0033](0033-by-name-opaque-reference-expansion.md) 展开成 SwiftUI 的内部类型。Apple 框架样本（cache 里的 SwiftUI、模拟器独立文件）预期逐字节不变，由检查点 C1 的渲染 A/B 确认。
- RuntimeViewer：离线模式读 `MachOFile`，同样受益；进程内模式不受影响。它依赖 MachOKitExtensions 与本库，发版后随本库升级。
- MachOKitExtensions 的其他使用方（MachOObjCSection）：只多一个可选的遍历方式，不受影响。

### 文档与示例

- 本库：`AccessorThunkResolutionExplained.md` 加「outlined helper」「opaque 类型分支」「re-export」三段并更新已知降级；`OpaqueTypeResolutionProgress.md` 加 ControlCenter 与探针两行样本、一个批次；`Modules/SwiftThunkAnalysis.md` 更新能力清单；`ProjectEvolutionLog.md` 记一节；`Glossary.md` 登记 outlined helper。
- MachOKitExtensions：`DependencyResolution.md` 讲三种遍历。
- `swift-section` 的 CLI 与插件 skill 不变（没有新 flag）。

## API 演进与废弃策略

- 没有被替代的旧 API。
- MachOKitExtensions 升 minor（3.7.0）；本库在下一次发版时随之升 minor。

## 落地步骤

1. **MachOKitExtensions：`DependencyTraversal.directAndReexported`** —— 改动地图第 1–3 行 —— **已完成**
   - 依赖：无
   - 行为：`reexportedTraversalIncludesSwiftUICoreForARootLinkingOnlySwiftUI`；`directTraversalStillExcludesReexportedLibraries`；`reexportedLibrariesFollowTheDirectDependenciesInOrder`；`aLibraryReexportedTwiceIsCollectedOnce`
   - 验收：在 MachOKitExtensions 功能 worktree（Ultra）`QUEUED_BUILD_NO_SLOT=1 queued-build swift test --filter ReexportedDependencyTraversalTests` → 退出码 0，且同一组测试在改动前的 `main` 上编不过或失败
   - 证据：（Ultra，MachOKitExtensions `feature/reexported-dependency-traversal`）只提交测试时 `swift test --filter ReexportedDependencyTraversalTests` 退出码 1：`type 'DependencyTraversal' has no member 'directAndReexported'`；加上实现后同一命令退出码 0：`Test run with 4 tests in 1 suite passed`，日志里没有 skipped（两条 SwiftUI 测试读到了宿主 cache）；`--filter MachODependenciesTests` 退出码 0（9 个套件 34 条）。
2. **本库改用新遍历** —— 第 4、5 行 —— **已完成**
   - 依赖：步骤 1
   - 行为：`boundAccessorInAReexportedLibraryIsLocated`；`byNameOpaqueReferenceInAReexportedLibraryExpands`
   - 验收：用 `swift package edit MachOKitExtensions --path <功能 worktree>` 的 scratch 编 release CLI，在 Ultra 上对小实验的 `-O` 探针跑 `interface` → `TaskArmsView.Body` 印成 `SwiftUI.ModifiedContent<SwiftUI.Text, SwiftUI._TaskModifier2>`，上方有 `macOS 26.4 or later` / `before macOS 26.4` 两行注释；对 ControlCenter 跑 `interface -a arm64e` → `grep -c '@_opaqueReturnTypeOf("$s7SwiftUI4ViewPAAE8onChange'` 比改动前少
   - 证据：（Ultra）只提交测试时 `swift test --filter ReexportedDependencyResolutionTests --skip IntegrationTests` 退出码 1（`location(ofExportedSymbol: "$s7SwiftUI15ModifiedContentVMa")` 为 nil；`onChange` 印成未展开的 `@_opaqueReturnTypeOf(…)`）；实现后 `--filter "SwiftThunkAnalysisTests|CrossImageOpaqueReferenceTests"` 退出码 0（90 条）。release CLI 对 `-O` 探针：`TaskArmsView.Body` 从 `accessor function at 6464` 变成 `SwiftUI.ModifiedContent<SwiftUI.Text, SwiftUI._TaskModifier2>`，上方两行 `macOS 26.4 or later` / `before macOS 26.4` 注释。ControlCenter `interface -a arm64e`：`@_opaqueReturnTypeOf("$s7SwiftUI4ViewPAAE8onChange` 15 → 0；`accessor function at` 5 → 3（剩 42092 两行、6044136 一行），分支注释仍是 1 条——42264 与 30116 此时按无版本检查读出、只有满足条件的那支，分支注释要等第 5 步。主会话在 Ultra 上重跑核对一致。
3. **解码器认 SIMD 寄存器** —— 第 6–9、17 行 —— **已完成**
   - 依赖：无
   - 行为：`loadOfAQRegisterReadsTwoWords`；`storeOfADRegisterWritesOneWord`；`pairOfQRegistersDecodesFourWords`；`writeBackSIMDLoadStaysUnmodelled`；`moviReportsTheSIMDRegisterItWrites`
   - 验收：`swift test --filter CapstoneThunkDecoderTests --skip IntegrationTests` → 通过（只有单元测试）
   - 证据：（Ultra）只提交测试时 `--filter CapstoneThunkDecoderTests` 退出码 1：`type 'ThunkOperation' has no member 'loadSIMDRegistersFromMemory'`、`type 'ThunkRegister' has no member 'simd'`；实现后 `--filter "CapstoneThunkDecoderTests|ThunkTypeEvaluatorTests|AccessorThunkAnalyzerTests|ThunkRegisterTrackerTests" --skip IntegrationTests` 退出码 0（59 条），`--filter SwiftThunkAnalysisTests` 退出码 0（98 条）。主会话重跑验收命令，退出码 0、59 条。只有单元测试。
4. **求值器：SIMD 字与无栈帧被调方** —— 第 10、18 行 —— **已完成**
   - 依赖：步骤 3
   - 行为：`qRegisterRoundTripsTwoArgumentWordsThroughTheStack`；`callForgetsSIMDWordsExceptTheLowHalvesOfV8ThroughV15`；`framelessHelperKeepsTheRegistersItSets`；`framelessHelperKeepsItsStoresIntoTheCallersFrame`；`helperThatOpensAFrameStillClobbersCallerSavedRegisters`；`framelessHelperTailCallingAnOpaqueTargetLeavesX0Unknown`；`tailCallToAnUnknownTargetForgetsCallerSavedRegisters`；第 1 轮自审补：`framelessHelperThatNeverLeftIsNotTakenInWhole`；`framelessHelperRunIntoATrapIsTakenTheOtherWay`；`framelessHelperThatLeavesNeitherWayFallsBackToAAPCS`
   - 验收：`swift test --filter ThunkTypeEvaluatorTests --skip IntegrationTests` → 通过，且 [0031](0031-merged-accessor-inline-evaluation.md) 的 `MergedAccessorFixtureTests` 仍通过（只有单元测试）
   - 证据：（Ultra）只提交测试时 `--filter ThunkTypeEvaluatorTests --skip IntegrationTests` 退出码 1，5 条红（两条守卫测试按预期本来就绿）；实现后同一命令退出码 0（29 条）；`--filter MergedAccessorFixtureTests` 退出码 0；`--filter SwiftThunkAnalysisTests --skip IntegrationTests` 退出码 0（105 条，`ConstructedThunkOracleTests` 通过，已有 thunk 的读法没变）。主会话重跑整个目标核对一致。只有单元测试。
5. **分析器：经 helper 的版本检查** —— 第 11、12、19 行 —— **已完成**
   - 依赖：步骤 4
   - 行为：`availabilityCheckBehindAnOutlinedHelperIsRecognized`；`helperThatLoadsArgumentsBeforeTheImmediatesIsRecognized`；`helperArgumentsBecomeTheCheckVersion`；`satisfiedBranchComesFirstThroughAHelper`；`helperWithoutTheFourImmediatesIsNotAnAvailabilityCheck`；`helperThatMovesTheStackPointerIsNotAnAvailabilityCheck`
   - 验收：单元测试通过；Ultra 上对 `-Osize` 探针跑 `interface` → `TaskArmsView.Body` 读出，带 `macOS 26.4` 两行注释；对 ControlCenter → 42264 与 6044136 不再是占位，各带一组分支注释
   - 证据：（Ultra）只提交测试时 `--filter AccessorThunkAnalyzerTests --skip IntegrationTests` 退出码 1，前 4 条红（两条守卫测试按预期本来就绿）；实现后退出码 0（23 条），`--filter SwiftThunkAnalysisTests` 退出码 0（111 条，含 `ConstructedThunkOracleTests`）。release CLI 对 `-Osize` 探针：`TaskArmsView.Body` 上方多出 `macOS 26.4 or later: …_TaskModifier2>` / `before macOS 26.4: …_TaskModifier>`。ControlCenter `interface -a arm64e`：`accessor function at` 2 → 2（剩 42092 两行，第 7 步的事），分支注释 1 → 4（新增两组 macOS 26.4：`_TaskModifier2` / `_TaskModifier`、`CachedAsyncImage<A>` 的 `_TaskValueModifier2<URLRequest?>` / `_TaskValueModifier<…>`；一组 macOS 26.0）。主会话重跑测试与两条 CLI 核对一致，并确认 `CachedAsyncImage` 注释里的 `A` 是它自己的泛型参数。
6. **opaque 类型分支：求值与环境** —— 第 13–15、18 行 —— **已完成**
   - 依赖：步骤 4
   - 行为：`opaqueTypeMetadataCallYieldsAnOpaqueTypeExpression`；`descriptorBoundByNameIsKeptAsABoundSymbol`；`argumentsComeFromTheStackBufferX1PointsAt`；`argumentsComeFromTheThunksOwnBuffer`；`witnessTableSlotsAreDroppedFromTheArguments`；`unreadableDescriptorLeavesTheResultUnknown`；`unlocatedDescriptorIsReportedAsAnUnlocatedBind`
   - 验收：`swift test --filter ThunkTypeEvaluatorTests --skip IntegrationTests` → 通过（只有单元测试）
   - 证据：（Ultra）只提交测试时 `--filter "ThunkTypeEvaluatorTests|OpaqueTypeDescriptorEnvironmentTests"` 退出码 1（编不过：`MachOThunkEnvironment` 没有 `argumentSlots` / `opaqueTypeDescriptorOrigin`）；实现后退出码 0（38 条），验收命令 `--filter ThunkTypeEvaluatorTests` 退出码 0（35 条），整个 `--filter SwiftThunkAnalysisTests` 退出码 0（120 条，含 `ConstructedThunkOracleTests`）。另加两条：`boundDescriptorIsReadFromTheImageExportingIt`（经默认搜索路径在 SwiftUICore 找到 `onChange` 描述符）、`localDescriptorIsReadAtItsAddress`。主会话重跑整个目标核对一致。只有单元测试。
7. **opaque 类型分支：节点** —— 第 16 行 —— **已完成**
   - 依赖：步骤 6
   - 行为：`boundOpaqueDescriptorBuildsTheSameNodeTheDemanglerReadsByName`；`localOpaqueDescriptorBuildsTheSameNodeAsItsSymbolicReference`；`typeArgumentsAreSplitByTheDescriptorsDepths`；`foreignCacheAddressIsNotNamed`
   - 验收：单元测试通过；Ultra 上对 `-Osize` 探针 → `OpaqueArmsView.Body` 不再是占位，`macOS 26.0 or later` 那支含 `glassEffect`，`before macOS 26.0` 那支含 `background`
   - 证据：（Ultra）只提交测试时 `--filter OpaqueTypeNodeBuilderTests` 退出码 1（4 条都只在「构造器给出 nil」处红）、`--filter AbstractMangledNameInstantiationTests` 退出码 1（helper 认成 `.unknown`，只读出一支）；实现后两者退出码 0，整个 `--filter SwiftThunkAnalysisTests --skip IntegrationTests` 退出码 0（126 条）。release CLI：`-Osize` 与 `-O` 探针 `accessor function at` 1 → 0、分支注释 1 → 2，`OpaqueArmsView.Body` 两支为 `macOS 26.0 or later: SwiftUI.ModifiedContent<SwiftUI.Text, SwiftUI.StaticIf<SwiftUI.GlassEnabledPredicate, SwiftUI.GlassEffectModifier, SwiftUI.EmptyModifier>>`（`glassEffect` 经按名展开到 SwiftUICore 的实现）与 `before macOS 26.0: SwiftUI.ModifiedContent<SwiftUI.Text, SwiftUI._BackgroundStyleModifier<SwiftUI.Material>>`；ControlCenter `accessor function at` 2 → 0、分支注释 4 → 6，`BentoBoxExpandedView.Body` 两支只差 `AllowsWindowActivationEventsModifier.Static` 与 `.Dynamic`。主会话重跑测试与三条 CLI 核对一致。
8. **端到端测试** —— 第 20–22 行 —— **已完成**
   - 依赖：步骤 2、5、7
   - 行为：`outlinedTaskModifierThunkReadsBothBranches`；`outlinedOpaqueBranchThunkReadsBothBranches`；`inlineCheckBuildReadsTheSameAsTheOutlinedBuild`；`controlCenterOutlinedThunksAllRead`（UUID 不符时跳过）；`probeInterfacePrintsTheBodyWithItsBranchComment`
   - 验收：Ultra 上 `QUEUED_BUILD_NO_SLOT=1 queued-build swift test --filter 'OutlinedAccessorThunkFixtureTests|ControlCenterOutlinedThunkTests' --skip IntegrationTests` → 通过，`ControlCenterOutlinedThunkTests` 没有被跳过
   - 证据：（Ultra）`--filter 'OutlinedAccessorThunkFixtureTests|ControlCenterOutlinedThunkTests|OutlinedAccessorThunkInterfaceTests' --skip IntegrationTests` 退出码 0：`controlCenterOutlinedThunksAllRead(expected:) with 4 test cases passed`，日志里没有 skipped；`--filter SwiftThunkAnalysisTests` 退出码 0（130 条），`--filter SwiftInterfaceTests` 退出码 0（513 条）。这一步只加测试、没有产品代码，「改动前失败」用改动前（`next` bd1bf034）的 release CLI 对同样输入实测：两份现编探针的两个 `Body` 都是 `accessor function at N`、没有分支注释；ControlCenter 有 5 行占位、共 7 处（30116 在同一行的 `Pack{…}` 里出现 3 次）、分支注释 1 组。主会话重跑三个套件核对一致。

C1. **检查点：ControlCenter 读全，框架样本不变** —— 依赖：步骤 2–8 —— **已完成**
   - 验收：
     - Ultra 上 release CLI 跑 `interface -a arm64e ControlCenter` → `grep -c 'accessor function at'` 为 0（若 30116 因 pack 布局另有阻塞，单独记成已知降级并在简报里说明），分支注释行数从 1 增加到至少 5；
     - `OpaqueTypeResolutionProgress.md` 表里的 macOS 26.6 cache SwiftUI 与 iOS 26.5 模拟器 SwiftUI 两行重数，`accessor function at` 与分支注释数和表中一致；
     - `ConstructedThunkOracleTests` 通过；
     - `python3 Scripts/run-rendering-ab-verification.py <next> <候选>` → cache 与 `MachOImage` 两条腿逐字节相同；独立文件那条腿若有差异，每一处都是占位或未展开的引用变成了具体类型；
     - 全量 `swift test --skip IntegrationTests` 与 `next` 对照，没有新增的红。
   - 证据：（Ultra，候选 = 功能分支经 `swift package edit` 指向 MachOKitExtensions 功能分支，基线 = `next` 的 bd1bf034；两侧依赖除 MachOKitExtensions 外 36 个逐个相同）ControlCenter `interface -a arm64e`：基线 5 行 / 7 处占位、1 组分支注释，候选 0 / 0、6 组。`run-rendering-ab-verification.py --skip-build`：82 对逐字节相同，2 对不同——`sim-iOS-26.5` 的 WidgetKit dump 与 interface，各 7 处都是同一个 `typealias Body` 的单行变化，基线行里有 1–12 个未展开的 `@_opaqueReturnTypeOf("$s7SwiftUI…")`（`_containerShape`、`keyframeAnimator` 等，描述符在 SwiftUICore，iOS WidgetKit 只链接 SwiftUI），候选行里是 0 个、换成具体类型；cache-15.5、cache-26.6 与 `MachOImage` 腿全部相同。进度表样本从 A/B 产物数：cache-26.6 SwiftUI dump 与 interface 各 0 处占位、17 组分支注释，sim-iOS-26.5 SwiftUI 各 0 处、5 组，两侧相同，与进度表一致；`ConstructedThunkOracleTests` 在各步的整目标运行里都通过。候选全量 `swift test --skip IntegrationTests` 退出码 0：21 个测试运行共 2718 条，0 失败。
   - 复跑（自审三轮的代码修改之后，候选 `5c8258a7`；其后只有文档提交）：结果与上面一致——A/B 82 对逐字节相同，`sim-iOS-26.5` 的 WidgetKit dump 与 interface 各 7 处单行变化，每处都把未展开的引用全部换成具体类型；cache-26.6 SwiftUI 0 处占位、17 组注释，sim-iOS-26.5 SwiftUI 0 处、5 组，两侧相同；ControlCenter 基线 5 行 / 7 处、1 组 → 候选 0 / 0、6 组；候选全量退出码 0，21 个测试运行共 2726 条，0 失败。
9. **文档** —— 第 23 行 —— **已完成**
    - 依赖：C1
    - 行为：文档描述与代码一致；`Glossary.md` 有 outlined helper 条目
    - 验收：`AccessorThunkResolutionExplained.md` 的「已知降级」与本提案非目标一致；`OpaqueTypeResolutionProgress.md` 的「一句话现状」改写；`Documentations/README.md` 索引已登记本提案
    - 证据：导读 `AccessorThunkResolutionExplained.md` 新增「按体积优化编出的 thunk」一节（样本四 ControlCenter 的逐行翻译、helper 里的版本检查、frameless callee、SIMD、opaque 类型分支的两处实测结论、AbstractV2）与「只链接 SwiftUI 的根：跟随 re-export」，「已知降级」与非目标一致；`OpaqueTypeResolutionProgress.md` 改写一句话现状，加第 8 批与 ControlCenter、outlined 探针、WidgetKit 三行样本；`Modules/SwiftThunkAnalysis.md` 能力表与解码契约补齐；`ProjectEvolutionLog.md` 加 `## 2026-12-08 读出被 machine outliner 拆开的 accessor thunk`（节号落地时取）；`Glossary.md` 登记 outlined helper；`Documentations/README.md` 两条索引描述更新。文档里出现的类型名、函数名、测试套件名都在代码里 grep 核对过。MachOKitExtensions 的 `DependencyResolution.md` 在第 1 步已更新。
10. **发版与抬下限** —— 第 5 行 —— **已完成**
    - 依赖：步骤 9
    - 行为：本库按远端 pin 能编过并通过全量
    - 验收：MachOKitExtensions 按它的发版流程合进 `main` 并打 3.7.0 tag；本库 `Package.swift` 下限改为 `from: "3.7.0"`，在全新 scratch、不带 `USING_LOCAL_DEPENDENCIES`、不用 edit 的情况下 `swift build` 与步骤 8 的测试通过，`workspace-state.json` 里 MachOKitExtensions 是 `remoteSourceControl` 3.7.0
    - 证据：（MachOKitExtensions）发版前把功能分支 `git archive` 到沙盒、按远端依赖跑全量：只有已知的环境红 `ImagePointerSlotsTests.cacheSlotsMatchTheProcessForEveryDataPointerOfJavaScriptCore`（Ultra 上 3.3.0 起就红）；合进 `main`（合并提交，树与测过的功能分支相同）并打注释 tag `3.7.0`。（本库）`Package.swift` 下限改为 `from: "3.7.0"`，`git archive` 到沙盒、全新 scratch、不带本地兄弟依赖跑 `swift test --skip IntegrationTests` 退出码 0：21 个测试运行共 2726 条，0 失败；`workspace-state.json` 里 MachOKitExtensions 是 `remoteSourceControl` 3.7.0。

**收尾时必须判断两件事**（判断结果写进决策日志）：要不要配套专题文章（预期只更新已有的两篇导读与进度文档）；有没有新术语（预期登记 outlined helper）。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-08 | Created as Draft | ControlCenter 27.2 的 interface 有 5 行 `accessor function at`；诊断出 outlined helper、opaque 类型分支、SIMD 搬运三个 thunk 层面的阻塞点，用户要求全部修复，轻量档 |
| 2026-12-08 | 可选工序 | 用了带验收、做小实验，没用独立方案对比 |
| 2026-12-08 | 小实验 | `-Osize` 现编探针复现了 outlined helper，并暴露第四个阻塞点：依赖查找不跟 re-export，连 `-O` 构建也读不出 |
| 2026-12-08 | re-export 并入本提案，放进 MachOKitExtensions | 不修它验收达不到；依赖解析归 `MachODependencies`，本库只选遍历方式。代价是多一轮 MachOKitExtensions 发版（3.7.0） |
| 2026-12-08 | 用户批准，开始实现 | 状态改 Accepted；实现的可选工序：每步交给 subagent，照提案跑验收、写证据 |
| 2026-12-08 | 状态改 In Progress | 开工时漏改，第 9 步之前补上；实现分支 `feature/outlined-accessor-thunks`（本库）与 `feature/reexported-dependency-traversal`（MachOKitExtensions） |
| 2026-12-08 | 第 1 步：遍历先按依赖种类过滤、再查「已访问」 | 否则一个只是普通链接某库的镜像先遇到它，会把它标成已访问，挡掉后面 re-export 它的那条路；顺序与递归用现编的 7 个 C 库（`-Wl,-reexport_library` 写出真的 `LC_REEXPORT_DYLIB`）钉住，SwiftUI 那两条用宿主 cache，没有 cache 时跳过 |
| 2026-12-08 | 第 2 步：测试放进新套件 `ReexportedDependencyResolutionTests` | 共用一个只链接 SwiftUI 的现编 dylib（`.task` 与 `.onChange` 两个 view）；`onChange` 展开只断言由探针决定的部分（`ModifiedContent<`、`SwiftUI.Text`、`<Swift.Int>`、没有未展开引用），SwiftUICore 的实现细节随系统版本变，不写死 |
| 2026-12-08 | 第 3 步：取操作数的 `register(at:of:)` 仍只认通用寄存器 | SIMD 寄存器只经 `writtenRegisters` 与新的 SIMD load/store 识别，向量 `mov`、`umov` 等不会被误读成通用寄存器的 `moveRegister`；原 `thunkRegister(from:)` 改名 `generalPurposeRegister(from:)`。Capstone 没有 `v` 寄存器枚举，向量操作数报成 `q`；成对 load/store 要求两个寄存器同宽才建模；literal load 与带索引寻址保持 `unmodelled` |
| 2026-12-08 | 第 4 步：尾调用跟进到开过栈帧的函数时也按 AAPCS 处理 | 提案写「照旧」，原来这里不忘任何寄存器；改成与 `call` 一样先忘 `x0`–`x17` 再写回 `x0`，否则外层被整份采纳的无栈帧 helper 会把过时的 `x1`–`x17` 带回调用方。「动过栈指针」在 `assign` / `forget` 里统一置位，任何 write-back 都算（现有代码 write-back 一律清空栈模型）；SIMD 寄存器只经它自己的 load 设值，`moveRegister` 写到它时只遗忘 |
| 2026-12-08 | 第 5 步：只把环境认不出名字的 `bl` 目标当 helper 候选去解码；「以 `b X` 离开」取 helper 最后一条指令、`X` 在 helper 首尾之外 | 已知 accessor 不必解码；验收的偏差：6044136 在第 4 步之后就已按无版本检查读出（只有满足的一支），所以这一步占位数不变（2 → 2），变化在分支注释（1 → 4） |
| 2026-12-08 | 第 6 步偏离：opaque 描述符的参数槽去掉最后一层 | 提案原写「直接交给 `accessorArgumentSlots(ofDescriptorAt:in:)`」，实测会数错：非泛型 struct 的 `body` 读出 `[type, witnessTable]`（应为空），`onChange` 读出 3 类型 + 3 见证表（应为 2 + 2）；描述符的泛型上下文含 opaque 结果类型自己那一层，运行时的参数缓冲区不含。两个样本的缓冲区字数（ControlCenter 2 个、`glassEffect` 4 个）与新读法一致。路线不变，只换数槽位的办法；给节点构造器的 package 方法定为 `opaqueTypeDescriptorOrigin(of:)` |
| 2026-12-08 | 第 7 步偏离：节点的参数分层从命名声明的节点推，描述符层次只给每个有参数的层的参数个数 | 提案原写「用描述符的层次分层」。编译器（`ASTMangler::appendBoundGenericArgs`）给声明链上每个泛型上下文都写一个列表，没参数的写空列表，描述符层次只列出声明了参数的层，表达不了空层：协议扩展里的非泛型函数 `probeModifier()` 按描述符得 `[[Text]]`，编译器写的是 `[[Text], []]`；`ProbeBox<Content>.body` 是 `[[Text], []]`；非泛型 struct 的 `body` 是 `[[], []]`。release 构建里非泛型上下文中的 opaque 描述符父 context 直接是模块，描述符链也补不出。空层错位会让按位置读参数的下游把参数放到别的层。判断不了的情形（`Outer<A>.Inner` 对 `Outer.Inner<A>`、局部声明、包参数、非 key 参数）答 `nil` |
| 2026-12-08 | 第 7 步顺带补入口名 `___swift_instantiateConcreteTypeFromMangledNameAbstractV2` | 探针 `background` 那一支经它实例化类型；入口名表原有 V2、无后缀、Abstract 三个，唯独漏了它。IRGen 用同一个生成函数产出 V2 与 AbstractV2（`lib/IRGen/MetadataRequest.cpp`），参数都是 `(cache, mangledNameRef)`。不改方案方向 |
| 2026-12-08 | 第 7 步：测试探针拆成两个源文件 | 同一文件里对本模块 opaque 类型的引用会被直接换成底层类型，分开编译才保留 symbolic reference，对照节点才拿得到 |
| 2026-12-08 | 第 8 步：端到端测试的断言口径 | `.task` 的 thunk 读出的类型参数是 thunk 自己的参数 `A`（SwiftUI 的 `task(priority:_:)` 连同描述符与 thunk 一起编进客户端），`Text` 只在整个 `Body` 那一层断言；42092 与 30116 只断言名字片段，SwiftUI 内部类型随系统版本变的部分不写死；`-Osize` 与 `-O` 两份构建真的不同，靠前提断言 thunk 是否直接 `bl` 到检查函数；ControlCenter 按 arm64e slice 的 `LC_UUID` 门控 |
| 2026-12-08 | 自审第 1 轮：被调方只在正常离开时整份采纳（R1-1，已修） | 原规则只看有没有动栈指针，半途结束（`brk`、建模不了的条件分支、跳出解码范围、步数耗尽）的状态也被采纳，能产出真实但错误的类型；改为只采纳经 `ret` 或尾调用离开的那一次，`follow` 优先取正常离开的方向，两个方向都没离开就按 AAPCS。三条回归测试修复前红、修复后过 |
| 2026-12-08 | 自审第 1 轮：R1-2、R1-3 不修 | 登记为已裁决清单 A106（`.boundSymbol` 当作非零）、A107（经 helper 认版本检查不校验取值）；第 2 轮复核认可 |
| 2026-12-08 | 自审第 2 轮：补测试，两条不修 | 补 MachOKitExtensions「先按依赖种类过滤、再查已访问」与经 helper 认版本检查的两条守卫的测试（R2-2、R2-5）；分析器与求值器对非 `sp` 基址 write-back 的判法不一致、检查函数紧挨 helper 时 `b` 被当成函数内跳转两条（R2-3、R2-4）只会退回占位或丢分支注释、没有样本，登记为 A108、A109；修完重跑 C1 |
| 2026-12-08 | 自审第 2 轮：`.boundSymbol` 收窄到 opaque 类型描述符（A106 改判已修） | 复核查出 A106 的理由写窄了：环境分类不了的任何 bind 都被读成 `.boundSymbol` 并当作非零。环境新增带默认实现的 `opaqueTypeDescriptorName(boundInSlotAt:)`（`MachOThunkEnvironment` 用 bind 名经非缓存 demangle 判断是不是 `opaqueTypeDescriptor`），其余 bind 照旧读成未知。回归测试 `aBindTheEnvironmentCannotClassifyIsLeftToThePolicy` |
| 2026-12-08 | 自审第 3 轮：只有建议级发现 | 术语表与模块文档补上「正常离开」这个采纳前提、提案详细设计跟上 `.boundSymbol` 的收窄（R3-1、R3-2，只改文档）；环境与节点构造器判断描述符符号的取子节点写法不一致、换方向规则可能取到 `x0` 恰为地址的另一支（R3-3、R3-4）只会退回占位或缺样本，登记为 A110、A111。按多轮审查的规则第 3 轮后结束 |
| 2026-12-08 | 实现完成，待用户看过后收尾 | 第 1–9 步与 C1 完成，自审三轮结束（已解决 9 条：修 4 条代码问题、2 条只改文档，3 条拒绝被复核认可；不修登记 A107–A111）。第 10 步（MachOKitExtensions 发 3.7.0、本库抬下限）属于发版动作，等用户批准。功能分支暂不合进本地集成检出：集成检出带本地兄弟依赖，兄弟链接指向被钉住的 MachOKitExtensions 主检出，它没有 `directAndReexported`，合进去本地就编不过；远端 3.6.0 也没有 |
| 2026-12-08 | 收尾判断：配套文档与术语 | 不另写使用指南或实现说明：调用方契约没变（CLI 无新 flag），维护要点已写进 `AccessorThunkResolutionExplained.md` 与 `OpaqueTypeResolutionProgress.md`；新术语 outlined helper 已登记进 `Glossary.md`。`CLAUDE.md` 不用改：这批事实属于细节，按项目规则放在 `Documentations/` |
| 2026-12-08 | 第 10 步：用户批准发版 | MachOKitExtensions 发版前按远端依赖跑全量，只有已知的环境红 `ImagePointerSlotsTests`（JavaScriptCore 的指针槽，Ultra 上 3.3.0 起就红）；合进 `main` 并打 3.7.0。本库下限抬到 `from: "3.7.0"`，按远端依赖重编重测 |
| 2026-12-08 | Implemented，取号 0119 | 合进 `next`；演进账本对应一节取号 167（本地 `next` 上 166 已被另一批未推送的工作占用） |
