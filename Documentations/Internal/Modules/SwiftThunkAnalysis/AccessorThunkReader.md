# `AccessorThunkReader`

> 类型参考文档（type reference），属于 [SwiftThunkAnalysis 模块](../SwiftThunkAnalysis.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftThunkAnalysis/Resolution/AccessorThunkReader.swift`；本文连带讲同目录的 `MachOThunkEnvironment.swift`、`ThunkTypeNodeBuilder.swift`、`AccessorThunkOwnerLayout.swift`、`MetadataAccessorIndex.swift`、`DependencyImageResolver.swift`、`ProtocolRequirementDescriptorIndex.swift`。

## 它是什么

`AccessorThunkReader` 是 thunk 一侧的唯一入口：给它一个 kind-9 符号引用携带的偏移，它不执行那段 thunk，读出 thunk 会返回的类型，连同可用性检查与读不出的原因，装进 `ResolvedAccessorThunk`。

调用方是 `SwiftDeclarationRendering` 的 `DisassemblingAccessorThunkResolver`（`AccessorThunkResolution.swift`）：渲染层的 kind-9 rewriter 经 task-local 的 `AccessorThunkResolution.taskResolver` 拿到 resolver，默认就是它。本模块对渲染层一无所知，依赖方向是渲染层依赖这里。

## 一次读取的调用链

```text
AccessorThunkReader.read(thunkAtOffset:in:ownerLayout:searchPaths:)
├─ MachOThunkEnvironment(machO:searchPaths:)        // one environment per thunk
├─ machO.readElements(offset:numberOfElements: 1024) // a generous window; the decoder caps the count
├─ CapstoneThunkDecoder.decodeFunction(…)            // up to constructionMaximumInstructionCount (160)
│     isKnownFunction: environment.callee(at:)        // a forward `b` to a known callee is a tail call
├─ AccessorThunkAnalyzer.analyze(instructions:environment:)
│     → AccessorThunkProgram: availability check, candidates, limitations
└─ for each candidate: name it
   ├─ .metadata(address)          → MetadataNaming.typeNode(forMetadataAt:…)  (another cache image: owningImage)
   ├─ .metadataAccessor(address)  → MetadataAccessorIndex → descriptor → SymbolicDemangler.demangleContext
   │                                (a generic descriptor is NOT named: its arguments were not read)
   └─ .constructed(expression)    → ThunkTypeNodeBuilder.typeNode(for:)
```

起不了名的候选记一条 `selectionNotRecognized`；任何搜索路径都定位不到的 bind 名，记成 `calleeInUnlocatedImage(bindName:)`，这是告诉维护者「缺了哪个镜像」的唯一线索。

**有版本检查的 thunk，两支都起出名字才答，否则整个答空**（`underlyingTypes` 为空，字段留 `accessor function at N`，限制列表照旧记原因）。分析器读不出的那一支本来就不给候选，起名又可能丢掉一支，剩下的那一个候选交给渲染层，会被印成不带条件的 `typealias`——读者分不清那是当前平台的类型还是旧系统的回退类型，是一个真实、全限定、可能错误的类型。判断「有版本检查」看 `availabilityCheck`，也看候选带不带条件（检查的立即数读不出时 `availabilityCheck` 为 `nil`，两支仍分得开）。这一步是内部的 `resolve(_:namingCandidateWith:)`，与 `read` 分开，好让合成的 `AccessorThunkProgram` 加一张起名表驱动它（`AvailabilityArmCompletenessTests`）；求值器的结果与单次查找回退都经过它，绕不开。

`ownerLayout`（`AccessorThunkOwnerLayout`）描述 thunk 所属声明（opaque type 描述符，或 thunk 替它的 field record 站位的那个类型）的泛型参数，thunk 从实参 buffer 里读出的第 k 个字由它映射回 `(depth, index)`。buffer 的布局是 IRGen 的 `enumerateGenericSignatureRequirements` 发出的顺序：每个 pack shape class 一个长度字，然后每个 key 类型参数，然后每个 key witness table。所以先要跳过 `packShapeClassCount` 个字；以前从第一个字数起，带 pack 的 owner 的每个参数都被读成它的邻居（2026-12-04 代码库体检第 6 条）。优先用 `init(genericContext:depthLayout:)`：只从泛型上下文推分层，会把跨几层的 extension 祖先（`extension Outer.SecondMiddle where …`）算成一层。

`searchPaths` 给 `nil` 时，按文件在磁盘上的位置推断（旧模拟器运行时的 `RuntimeRoot`、运行时的 `dyld_sim_shared_cache`），再加上本机的 dyld shared cache，这也是 macOS 第三方 app 的依赖所在。

## 当前能读到什么

按输入形态列，这是判断「某个 witness 读不出来算不算 bug」的基准：

| 输入 | 状态 |
|---|---|
| dyld shared cache 里的镜像（macOS 14.7 – 26.6、iOS 设备 cache、iOS 27 模拟器 cache） | 完整解析。跨镜像调用是 rebase 地址或镜像间跳板（读槽的 stub / 算地址的 stub island），都跟得下去；跳板的形状由 MachOKitExtensions 的 `ARM64InstructionDecoding` 里的 `ARM64Trampoline` 认（此前用 Capstone 加寄存器跟踪认，行为相同） |
| 独立文件（第三方 app、iOS 26 及更早的模拟器运行时、即时编译的 fixture） | 完整解析，前提是给得出依赖搜索路径。跨镜像调用全是 GOT bind（只有名字），靠依赖镜像的 export trie + accessor 索引解名。依赖镜像是根的直接依赖加上它们 re-export 的库（`DependencyImageResolver` 用 MachOKitExtensions 3.7.0 起的 `DependencyTraversal.directAndReexported`）：只链接 SwiftUI 的 macOS 二进制要到 SwiftUICore 里找 `ModifiedContent` 的 accessor 与 `onChange` 一类的 opaque 描述符 |
| 按体积优化编出的 thunk（machine outliner 拆出 [outlined helper](../../Glossary.md#outlined-helper)，首例 macOS 27.2 的 ControlCenter） | 完整解析。版本检查的四个立即数在 helper 里也认（helper 不动栈指针、以 `b` 尾调用检查函数，跳过 arm64e 的返回地址校验）；跟进没动过栈指针、且经 `ret` 或尾调用正常离开的被调函数时，它离开时的寄存器、SIMD 字与栈槽整份归调用方；开过栈帧的、或半途结束（`brk`、建模不了的条件分支、跳出解码范围、步数耗尽）的，照旧按 AAPCS 只取 `x0`。开栈帧的 helper 不采纳，样本里还没有 |
| `swift_getOpaqueTypeMetadata2` 选出的 opaque 类型分支 | 完整解析。描述符是本镜像地址，或按名 bind 到别的镜像的 `…QOMQ`；实参槽位去掉描述符泛型上下文的最后一层（opaque 结果类型自己）和挂在它上面的见证表；节点按命名声明分层，与 `SymbolicDemangler` 读同一引用得到的节点相同。描述符在 cache 里另一个镜像时按那个镜像在该地址的导出名读（没有导出名就留占位）；分不清层时留占位 |
| 第三方 app 里在运行时拼类型的 thunk（函数类型、元组、关联类型、ObjC 类，bind 来的 `$sSiN` / `$sytN + 8`） | 完整解析，flags、标签串、描述符任何一块认不出就留占位。剥了符号的 `__swift_instantiateConcreteTypeFromMangledName*` 副本与 global actor 垫片按形状认；同一 helper 带不同参数重入照常跟进；版本检查的立即数拆在 thunk 与 helper 两边、或整个 thunk 只是一条 `b` 时也认；四个参数分散到形状认不出、但调的是环境已认出名字的检查函数时，在调用处按寄存器值认，检查函数无名时留占位。剥了符号的关联类型描述符从本镜像的协议描述符认出。2026-12 宿主普查：第三方 1051 → 2，剩下的是 app 内嵌框架（默认搜索路径推不出，要 `--dependency-search-path`），与一个 thunk 里两次调用剥了名的检查函数、三支嵌套的版本检查（按首要原则不认）；cache 231 → 1、系统 app 2，都是检查函数被剥了名的版本检查 |
| 编译器合并的 `…MaTm` accessor | 跟进函数体求值（真正的 accessor 从 `x3` 传入，函数体只查缓存再 `blr x3`） |
| 按名字引用的、属于**别的镜像**的 opaque 类型 | 重新 mangle 出描述符符号名、定位镜像、在那个镜像里展开 |
| macOS 27 的纯 arm64e cache（`dyld_shared_cache_arm64e`） | 完整解析（2026-09 实测 SwiftUI 没有占位符） |
| macOS 27 的 `arm64e_x1` cache | **未验证**。MachOKit 0.53.100 起能打开它；x1 用了 FEAT_PAuth_LR / FEAT_CPA 指令（每个 availability thunk 都以 `pacibsppc` 开头），Capstone 5 解不出，现在的 Capstone v6 认得，但没人在 x1 cache 上验证过。x1 cache 出厂就剥了符号，成员与 private discriminator 本来就少 |

## 环境：调用目标怎么起名

`MachOThunkEnvironment` 是求值器眼里的一个 Mach-O：每个调用目标是什么、一个指针大小的字里装着什么。thunk 的调用按下面的顺序认：

1. **本镜像的 metadata accessor**：`MetadataAccessorIndex` 扫 `__swift5_types`，把 accessor 地址映射回它所属的描述符。剥过符号的镜像里 accessor 没有符号，回到名字的路只有指向它的描述符。
2. **本地符号**：没剥符号的镜像能叫出索引不认识的两种函数，编译器给每个镜像复制一份的运行时 helper（`__swift_instantiateConcreteTypeFromMangledNameV2`），以及为一个具体实例化懒生成的特化 accessor（`$s15Synchronization5MutexVyShySSGGMa` 即 `Mutex<Set<String>>`，符号拼出整个类型、不收实参）。这些符号从原始符号表里挑，因为 Swift 符号索引故意不收 C 符号；真机 dyld shared cache 的镜像把本地符号名都抹成 `<redacted>`，运行时 helper 再从 `MachOFile.unmappedLocalSymbols`（cache 旁的 `.symbols` 文件）里挑。剥了符号之后，helper 副本与 global actor 兼容垫片改按形状认（`RuntimeHelperShapes`，见 [`AccessorThunkAnalyzer`](AccessorThunkAnalyzer.md#按形状认的运行时-helperruntimehelpershapes)）。
3. **桩**：cache 里跨镜像调用都经四条指令的桩（`adrp x17` / `add x17` / `ldr x16, [x17]` / `braa x16, x17`；独立文件是 `adrp` / `ldr` / `br`），它读的是一个 GOT 槽。cache 大到 `bl` 跨不过 subcache 时，经 **stub island**（`adrp x16` / `add x16` / `br x16`，cache builder 放在镜像之间的跳板，直接算出目标、不读槽；iOS 设备 cache 上见到，可以串联）；iOS 27 的设备 cache 比 `adrp` 够得着的 4 GB 还大，更远的目标改经**远跳**（`adr x16` / `mov x17` / `add` 或 `sub`，距离以 2 MB 计 / `br x16`，MachOKitExtensions 3.11.1 起认得）。两种都按形状认出后再分类它的目标，跳数有上限。槽要么是 **bind**（一个符号名，独立文件的情形），要么是 cache 里 dyld 已经解好的 **rebase**（指向别的镜像里的地址）。bind 名是运行时入口（`runtimeEntryPointsByName`：除了取 metadata 与 opaque 类型的几个，还有拼函数类型、元组、关联类型、ObjC 类的入口）就直接分类，否则到根镜像链接的镜像的 export trie 里找（`DependencyImageResolver` 按搜索路径定位），第三方 app 的 `Mutex<…>` 字段就是这样调到 `libswiftSynchronization` 的 `_$s15Synchronization5MutexVMa`；rebase 目标经 cache 的镜像表定位，落到的镜像用它自己的 accessor 索引或 export trie 回答。
4. 其余都是 `ThunkCallee.unknown`。可用性检查就是其一：`__isPlatformVersionAtLeast` 出自 compiler-rt，静态链接、不带名字，形状识别靠它前面的四个立即数认它。合并 accessor（`…MaTm`）也是，求值器经 `instructions(ofFunctionAt:)` 要来它的指令自己跑。

槽里也可能是数据而不是函数。`dataSymbol(boundInSlotAt:)` 与 `dataSymbol(at:)` 按 demangle 结构把一个数据符号分成五种（`MachOThunkEnvironment.dataSymbol(named:)`：type metadata、runtime 自己的 full metadata、关联类型描述符、协议要求基址描述符、ObjC 类）；`dataSymbol(at:)` 在本镜像查符号，查不到时问 `ProtocolRequirementDescriptorIndex`（扫一遍 `__swift5_protos`：这个偏移是不是某个协议的要求基址、或某个关联类型要求），认出就拼成编译器本来会给的 `…TL` / `…Tl` 符号名、remangle 读回核对后再交出；在 cache 里别的镜像，查那个镜像在该地址导出的名字。`uint32Values(at:count:)`、`cString(at:)` 读本镜像内的常量字与 C 串（参数 flags 数组、元组标签串、垫片向 `dlsym` 要的名字），`objCClassRuntimeName(at:)` 读本镜像 `__objc_classlist` 里某个 class object 的运行时名，`importedFunctionName(calledAt:)` 读一个 stub 的槽 bind 到的名字。

**cache 里别的镜像的地址归谁。** opaque 描述符在 `__TEXT` 里，`CacheImageLocator` 找得到所在镜像（`foreignCacheImage(containing:)`）；常量 metadata 在数据段，locator 只看 `__TEXT`，会把它算到 `__TEXT` 那段最后一个镜像上，所以 `foreignCacheImage(holding:)` 先问 locator 并核对 segment，不中再到本镜像的直接依赖及其 re-export 里按 segment 找（`DependencyImageResolver.image(holding:searchPaths:)`，只认与根出自同一份 cache 的镜像：别的 cache 把镜像排在同样的地址上）。`dataSymbol(at:)` 对别的镜像的地址也经它找，所以别的镜像数据段里的 `$sytN`、ObjC 类认得出。别的镜像里的东西按它导出的名字命名，不建那个镜像的 Swift 符号索引（SwiftUI 的要好几秒）。

经寄存器的调用在寄存器值已知后走同样的路：bind 到名字的槽经 `callee(boundInSlotAt:)` 回答，rebase 到别的 cache 镜像的槽经 `callee(at:)` 回答。accessor 的实参槽位来自它的描述符的泛型上下文，顺序同上面的 buffer 布局。

## 带实参的 accessor：类型名的两条拼法

`ThunkTypeNodeBuilder` 把求值结果拼回 demangle 树：常量 metadata 地址按它导出的 `…VN` 符号或描述符起名，描述符带泛型参数时不起名（编译器预特化的 `Box<Int>` 的 record 地址点上没有符号，经描述符只读得出没有实参的 `Box`）；ObjC 类按运行时名经 SwiftObjCInterop 的 `ObjCRuntimeNames.classNode(forRuntimeName:in:)` 起名，`@objc(Name)` 改过名的 Swift 类经 `SwiftClassObjectIndex` 回到它的 Swift 名；实参按 `ownerLayout` 起成 `dependentGenericParamType`，交给已有的替换逻辑换成具体类型；mangled name 直接 demangle；特化 accessor 的符号 demangle 后取它所属的类型；accessor 加实参则由 `boundTypeNode` 拼成绑定后的类型，按 accessor 收的实参分两条路：

- **类型的整个泛型上下文里每个参数都带 key argument**：thunk 传进来的实参正好一个参数一个。按 `GenericParameterDepthLayout` 分层，再交给 `SymbolicDemangler.instantiatedTypeNode` 照运行时的规则拼名字，extension 上下文和被扩展的类型都能处理。`extension Outer where A: Hashable { struct Inner<B>: ~Copyable }` 的 accessor 收 `A` 和 `B` 两个实参，走这条路，得到 `Outer<A>.Inner<B>`。
- **否则**（有参数被 same-type 约束固定，运行时自己推出来而不是接收）：沿类型上下文逐层绑定各层自己的 key 参数。extension 的参数不算这条遍历的一层，所以 `extension Outer where A == Int { struct Inner<B> }` 只收 `B` 的实参也对得上，拼出 `Outer< where A == Swift.Int>.Inner<A>`。

只有第二条的时候，第一种形状对不上个数（遍历只数到 `Inner` 的 1 个参数），整个放弃，字段印成 `accessor function at …`（PR #131 的 review 第 13 条发现，回归测试 `AccessorThunkTypeInGenericExtensionTests`）。第一版修法把第二条整个换掉，复现测试和全量都是绿的，却让 same-type 约束 extension 里的类型也退化成 `accessor function at …`：那是第二条本来能处理、第一条会放弃的输入，同一个测试文件里的守护测试钉着这个形状。**替换一段旧逻辑时，要专门拿旧逻辑能处理的输入去比，不能只看测试。**「extension 固定了一部分参数、另一部分仍要接收」的混合形状两条路都对不上，照旧放弃。

## 偏移口径：一个混用就静默出错的地方

对 dyld shared cache 里的镜像，`MachOSwiftSection` 全线使用的偏移是 `unslidVirtualAddress - sharedRegionStart`，**不是文件偏移**。同一个镜像上还并存着另外三套记账，彼此差值固定但都不等价：

- `segment.fileOffset` / `headerStartOffsetInCache`（subcache 文件偏移）
- `MachOFile.fileOffset(of:)`（文件记账，**不是** `readElements(offset:)` 所取偏移的逆运算）
- `FullDyldCache.address(of:)`（第三套）

混用不会抛错。`adrp` 拿指令自身地址算页基址，所以一个不到一页的误差照样能算出一个可计算、看起来合理、指向邻居镜像的候选地址（实测现象：SwiftUI 的候选看起来住在 `TextRecognition` 的 `__AUTH_CONST` 里）。读绝对指针字段一律走 `resolveRebase(fileOffset:)`（`ThunkTypeNodeBuilder` 读描述符字段就是这样）。`read` 收到的 `thunkOffset` 就是这套偏移，经 `ImageAddressSpace.address(forOffset:)` 换成地址。

同类陷阱还有一个：`ExportedSymbol.offset` 是**相对 mach header** 的偏移，MachOKit 对 cache 镜像原样交出，所以它在那里不是文件偏移。唯一正确的换算是 MachOKitExtensions 的 MachOAddressResolution 里的 `ImageAddressSpace.address(forExportedSymbolOffset:)`（`__TEXT` 地址加偏移），dylib、可执行文件、cache 镜像通用；`DependencyImageResolver` 解 bind 名就走它。

### 「在不在本镜像内」用段范围判定

`ImageAddressSpace.containsAddress(_:)` 是段范围测试，**不能**用 `offset(forAddress:)` 是否返回 nil 来代替：对 cache 镜像那个换算只是一次减法，cache 里任何地址它都答得出来。`MachOThunkEnvironment` 判断调用目标是不是本镜像的，`ObjCMethodThunkReferences` 筛引用地址，都先过这一关。

## 环境每个 thunk 一个，镜像级的事实按镜像缓存

`read` 每读一个 thunk 就新建一个 `MachOThunkEnvironment`，环境里记下的调用目标、解码过的函数只活到这次读完。所以凡是只取决于镜像、又要扫一遍大表的东西，都不能挂在环境上，要放进 `thunkResolution` 分组（`SharedCacheEvictionGroup+SwiftThunkAnalysis.swift`）的按镜像缓存：

- `MetadataAccessorIndex`（扫 `__swift5_types`）；
- `DependencyImageResolver`（独立文件的依赖镜像句柄）；
- `CacheImageLocator`：cache 里全部镜像的地址表，加上已打开的目标镜像与它们导出的运行时入口。类型在 MachOKitExtensions 的 MachOAddressResolution，按镜像的缓存在这里；
- 给调用目标起名用的镜像自带运行时符号（`__swift_instantiateConcreteTypeFromMangledNameV2` 一类，从原始符号表与真机 cache 另存的本地符号里挑出来）；
- cache 镜像的「地址 → 导出名」表（只留 `…MQ`、`…N`、`…Tl`、`…TL`、`_OBJC_CLASS_$_` 几种拼写），给别的镜像引过来的 opaque 描述符、常量 metadata 与数据符号命名；
- `ProtocolRequirementDescriptorIndex`（扫 `__swift5_protos`），只在某个地址上没有符号时才建；
- 本镜像 class object 的运行时名表（SwiftObjCInterop 的 `ObjCRuntimeNames.classRuntimeNamesByClassObjectOffset(in:)`），只在 thunk 把本镜像的地址交给 `swift_getObjCClassMetadata` 时才建。

后两样原先挂在环境上，于是每读一个 thunk 就把整张符号表重扫一遍、把 cache 里约四千个镜像的路径重读一遍、把调用到的镜像重开一遍：离线读 SwiftUI 的 interface，约六分之一的时间花在这上面。`CacheImageLocator` 被多个环境共用，所以它记下的已打开镜像与导出入口表加了锁，查找在锁外做、先存者胜。

## 测试

反汇编 resolver 是每个 task 的默认值（`AccessorThunkResolution.effectiveResolver` 在没有 task-local 值时用 `DisassemblingAccessorThunkResolver()`），所以 fixture 的 kind-9 field record 在 dump / interface 快照基线里就是解析后的声明类型。需要占位符渲染（类型内部印 `accessor function at N`）的测试要自己 scope 一个什么都不答的 resolver（`UnreadableAccessorThunkResolver`，在 `Tests/SwiftThunkAnalysisTests/`）：

```swift
AccessorThunkResolution.$taskResolver.withValue(UnreadableAccessorThunkResolver()) {
    // ...
}
```

没有进程级 resolver，所以并行套件之间不会互相串。

| 套件（`Tests/SwiftThunkAnalysisTests/`） | 钉住什么 |
|---|---|
| `AccessorThunkReaderTests`、`FieldRecordThunkResolutionTests` | cache 镜像与 fixture 上读出的类型 |
| `StandaloneFileThunkResolutionTests`、`SimulatorStandaloneSwiftUIThunkTests` 与 `SimulatorCacheSwiftUIThunkTests`（`SimulatorRuntimeThunkResolutionTests.swift`）、`ArchivedIOSCacheThunkTests` | 独立文件经 bind 解名、旧模拟器运行时、归档的 iOS 设备 cache |
| `AccessorThunkTypeInGenericExtensionTests` | 带实参 accessor 的两条拼法，以及第二条的守护测试 |
| `AccessorThunkOwnerLayoutDepthTests`、`ParameterPackThunkLayoutTests` | 实参 buffer 的分层与 pack 长度字 |
| `ConcreteTypeAccessorSymbolTests` | 特化 accessor 的符号认法 |
| `BoundDataSymbolTests`、`StrippedProtocolDescriptorTests` | 数据符号的分类与常量读取；从协议描述符认出剥了符号的描述符 |
| `ForeignCacheMetadataNamingTests`、`OpaqueTypeNodeBuilderTests` | cache 里别的镜像的常量 metadata、ObjC 类与 opaque 描述符按导出名命名，没有导出名时不命名；别的 cache 的镜像不算持有者（`anImageOfAnotherCacheDoesNotHoldTheRootsAddress`） |
| `PrespecializedMetadataNamingTests` | 泛型类型预特化出来的 metadata record 不命名 |
| `ProbeImageExclusivityScanTests` | 读 `RuntimeBuiltProbe` 镜像的套件都声明 `ExclusiveImageAccess`（源码扫描） |
| `RuntimeBuiltThunkFixtureTests`、`ThirdPartyAppThunkSampleTests`、`CacheFrameworkThunkSampleTests` | 在运行时拼类型的 thunk：现编探针与按 `LC_UUID` 门控的真实样本 |
| `AvailabilityArmCompletenessTests` | 有版本检查的 thunk 两支都读出才答，否则整个答空；无版本检查的不受影响 |
| `ThunkEnvironmentImageTablesTests` | 新环境第一次查调用目标必须比直接读一遍对应大表快 5 倍以上；两边交替各量 10 轮、各取最快一轮再比（只量一次时，CI 的 3 核机器上被一次偶然变慢的测量打红过） |
| `MalformedThunkInputTests` | 坏输入不崩 |
| `OpaqueTypeRenderingIntegrationTests` | 经渲染层的端到端 |

## 相关文档

- [SwiftThunkAnalysis.md](../SwiftThunkAnalysis.md)：所属模块的总结。
- [AccessorThunkAnalyzer.md](AccessorThunkAnalyzer.md)、[CapstoneThunkDecoder.md](CapstoneThunkDecoder.md)：调用链的中间两步。
- [AccessorThunkResolutionExplained.md](../../AccessorThunkResolutionExplained.md)、[AccessorFunctionReferenceRendering.md](../../AccessorFunctionReferenceRendering.md)、[OpaqueReturnTypeResolution.md](../../OpaqueReturnTypeResolution.md)。
- [GenericParameterDepthLayout](../SwiftInspection/GenericParameterDepthLayout.md)、[SymbolicDemangler](../SwiftInspection/SymbolicDemangler.md)：拼名字借用的两件。
- 提案 [0030](../../../Evolutions/0030-standalone-file-thunk-resolution.md)（非 cache 文件）、[0120](../../../Evolutions/0120-runtime-built-thunk-types.md)（数据符号、在运行时拼类型的入口、cache 里别的镜像）、[0032](../../../Evolutions/0032-cache-stub-islands-and-unmodelled-instructions.md)（stub island）、[0033](../../../Evolutions/0033-by-name-opaque-reference-expansion.md)（按名字的跨镜像 opaque 展开）。
