# 0123 - 进程内也读出泛型 View 的 `Body`：从镜像的磁盘文件读 accessor thunk

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-23
- **最后更新**: 2026-12-23
- **所属愿景**: 无
- **关联提案**: [0028](0028-offline-opaque-accessor-thunk-resolution.md)（离线读 thunk，也是进程内那条路的来历）、[0119](0119-outlined-accessor-thunks.md) 与 [0120](0120-runtime-built-thunk-types.md)（离线读取器现在的能力，本提案把它接给进程内）、[0066](0066-concurrent-definition-printing.md)（进程内打印是并行的，本提案的文件读取因此要串行）、[draft-static-layout-through-accessor-thunks](draft-static-layout-through-accessor-thunks.md)（同一条线上的另一份草案，互不依赖）
- **实现分支 / PR**: 本库 `feature/in-process-accessor-thunks-from-file`（从 `next` 切）；MachOKit fork `fix/release-descriptors-after-mapping`（从 `next` 切），先落地并发补丁版
- **配套文档**: 实现说明 [AccessorThunkResolutionExplained.md](../Internal/AccessorThunkResolutionExplained.md)「进程内的另一条路」一节重写；进度看板 [OpaqueTypeResolutionProgress.md](../Internal/OpaqueTypeResolutionProgress.md)
- **网页版**: 同目录同名的 `.html`

## 摘要

RuntimeViewer 在进程内读 SwiftUI 时，`Slider`、`Toggle`、`TextField` 等泛型 View 的 `Body` 印成 `accessor function at N`；同一个二进制用 `swift-section` 离线读却能印出真实类型。本提案让进程内读取在碰到这种引用时，去磁盘上找到同一个镜像的文件，用现成的离线读取器读出类型，并补上进程内一直没有的「macOS 26.0 or later:」分支注释。为了注入别的 app 时不占用那个 app 的文件描述符额度，先在 MachOKit 的 fork 里改成映射完文件就关掉描述符。`swift-section` 的输出不变。

## 动机

accessor thunk 是编译器生成的一小段函数，调用它才知道某处 `some View` 或某个字段到底是什么类型。进程内现在的做法是让 Swift 运行时去调用它，这条路有三个缺口：

- **泛型类型问不出来。** 泛型类型没有实参就没有 metadata，运行时答不了，占位符原样留下。2026-12-23 在 macOS 27.2.1 上实测，SwiftUI 的 18 条 thunk witness 里有 13 条因此读不出；第三方 app 里这种 thunk 更多（离线普查过 1051 处，见 0120）。
- **看不到另一支。** `if #available` 的两支里，运行时只走当前系统那一支，所以 RuntimeViewer 从来不印分支注释。
- **字段完全没接。** `~Copyable` 字段的类型也藏在 thunk 后面，`resolvingAccessorFunctionReferences(in:ownerLayout:)` 遇到进程内读取器直接原样返回。

离线读取器在 0119、0120 之后已经能读出系统与第三方二进制里的绝大多数 thunk，缺的只是把它接给进程内。内部文档还把这一点写反了：[AccessorThunkResolutionExplained.md](../Internal/AccessorThunkResolutionExplained.md) 说泛型 conformer 会「回落离线读法」，[OpaqueTypeResolutionProgress.md](../Internal/OpaqueTypeResolutionProgress.md) 以「离线路径已覆盖」为由把它列为低优先级；代码里没有这个回落，而 RuntimeViewer 默认只走进程内。

## 前期调研

- **现状代码怎么走的**
  - `Sources/Output/SwiftDeclarationRendering/Extensions/Node+OpaqueType.swift` 的两个入口（`OpaqueTypeRewriter.resolvingAccessorFunctionReferences(in:ownerLayout:)` 与 `Node.resolvingAccessorFunctionReferences(in:ownerLayout:)`）都先判 `machO.asMachOFile`，进程内读取器到不了 `AccessorThunkReader`。
  - `InProcessAccessorFunctionResolution.swift` 把整条 witness 交给 `swift_getTypeByMangledNameInContext`，泛型与 class conformer 答 `nil`。
  - **进程内有两种坐标**：opaque 类型的底层类型经 `.inProcess` demangle，引用里存的是 thunk 的绝对地址，而且可能落在别的镜像里（描述符在 SwiftUICore，witness 在 SwiftUI）；字段记录经镜像的读取上下文 demangle，存的是相对本镜像 header 的偏移。
- **依赖是否已具备能力**
  - `FullDyldCache.cachedHost`（MachOKitExtensions）每进程只打开一次系统缓存；`machOFile(by: .path(_:))` 按安装路径取镜像。
  - `ImageAddressSpace.offset(forAddress:)`（`MachOAddressResolution`）把未滑动的地址换成离线读取器用的偏移，缓存镜像与独立文件都覆盖。
  - `MachOFile.isEncrypted`（MachOKit）能认出 FairPlay 加密的文件，这种文件磁盘上的指令是密文。
  - `SharedCacheRegistry.registerLiveOwner(_:for:)` 能让一个对象成为某个镜像缓存的主人，主人没了缓存就回收。它的注释写明「no cache calls back into the registry」：回收在它自己的锁里进行，缓存条目析构时不能再调它。
- **并发约束**：0066 之后，同一个 `MachOImage` 的打印允许并行，`MachOFile` 读取器没有放开（`AGENTS.md`）。所以进程内借用文件读取器时必须串行。
- **描述符额度**：`launchctl limit maxfiles` 的软上限是 256，这是图形界面 app 的默认额度；`MemoryMappedFile`（swift-fileio 0.16.1）映射后一直持有描述符，直到对象析构。它只在写入时改文件大小才用到描述符，而 MachOKit 全部只读打开；`fileDescriptor` 是 `@_spi(Core)` 的可写属性，`-1` 表示没有。
- **验证过什么**
  - **小实验：沙盒进程能不能打开磁盘上的系统缓存** —— 做法：给一个小程序加 `com.apple.security.app-sandbox`，打开并映射缓存主文件、三个子缓存和另一个 app 的二进制；结论：都能；证据：同一进程读 `~/.zshrc` 得到 `Operation not permitted`，说明沙盒生效，缓存与 app 二进制全部 `ok`。没有测自带沙盒规则的系统守护进程。
  - **小实验：从文件读出来的对不对、贵不贵** —— 做法：在 `next` 上搭最小实现，在进程内加载 10 个框架，逐条比较；结论：可行，读不出的 19 条全部读出、两支都有；证据：`spike-probe <框架路径>`，macOS 27.2.1、release 构建，数字见下表；分支 `spike/in-process-accessor-thunks-file-counterpart`（本地，未推送）。
  - **与运行时对照**：同一批框架里运行时答得出的 53 条，文件读法有 52 条逐字相同。不同的 1 条（GameControllerSettingsUI）是同一个类型的两种写法：运行时把关联类型化简成了 `ModifiedContent<VStack<…>, …>`，文件一侧停在 `PickerOption<…>.PickerContent._IdentifiedView`。
  - **与离线读法对照**：19 条在私有类型写法归一之后全部相同；其中 12 条进程内多带着私有类型的标识（`(StaticSourceWriter in _C74F…)`），离线那边漏写了。
  - **被证伪的担心**：以为要给文件再建一份完整的符号索引（文档记过 SwiftUI 那份要多花约 10 秒）。实际只有「给常量 metadata 起名」一处会触发耗时的那一段，因为它为了解一个名字去查整份索引；改成只解那一个名字后，SwiftUI 其余 12 条从 1.93 秒降到 0.04 秒。

  | 框架 | 占位 → 读出 | 首次额外耗时 | 再读一遍 | 内存 |
  |---|---|---|---|---|
  | SwiftUI | 13 → 0 | 0.47 s | 0.04 s | +20.6 MB |
  | ImagePlaygroundInternal | 3 → 0 | 0.07 s | 0.02 s | +6.9 MB |
  | AppleMediaServicesUIKitInternal | 2 → 0 | 0.17 s | 0.01 s | +7.7 MB |
  | `_RealityKit_SwiftUI` | 1 → 0 | 0.17 s | 0.01 s | +10.2 MB |

  每个进程另有一次性的 82 个文件描述符。SwiftUI 自己的进程内符号索引要 2.1 秒，作为对照。
- **没有验证的（推测）**：不在系统缓存里的独立镜像、`~Copyable` 字段、模拟器进程，实验都没覆盖；前两项由步骤 3、5 用 SwiftFixture 验，模拟器进程靠 UUID 核对兜底，读不出就留占位。

## 提议方案

**从内存地址找到文件。** 碰到一个 thunk 引用时，先把它换成绝对地址，问 dyld 它属于哪个已加载镜像。镜像在系统缓存里，就按安装路径从 `FullDyldCache.cachedHost` 取文件；不在，就打开它加载自的那个路径，在通用二进制里挑 UUID 相同的那一片。找到的文件必须 UUID 与内存里的镜像一致、没有加密，否则当作没有文件。地址减去镜像的 slide，再经 `ImageAddressSpace` 换成文件里的偏移。

**用现成的离线读取器读。** 偏移和主人的泛型参数布局交给 `AccessorThunkResolution.effectiveResolver`，和离线走同一段代码。答案里可能还有指向文件偏移的 opaque 引用，先在文件一侧展开完；展开后仍带着文件坐标的答案整条作废，因为那些数字在进程内没有意义。展开时碰到的嵌套 thunk，它的分支照样记进同一个候选账本，分支注释才和离线一样全；要的那一支展不干净就留占位，不拿默认那一支顶替。记进账本的每一支也在它所在的文件里展开完再记，进程内与离线都是如此，对外报出的分支类型里不留文件偏移。展开早于代入引用处的实参，代入之后再改写一遍，把刚变具体的关联类型成员化简掉。

**系统答得出的以系统为准。** 非泛型 conformer 继续问运行时，类型用运行时的答案；文件一侧只补分支注释。运行时答不出的，类型和注释都用文件的。两边都读不出就留占位，绝不猜。

**串行读取，记住结果。** 每个提问的镜像一份结果表，按「thunk 地址加主人布局」记住答案。文件读取在全进程一把锁里进行，因为两个镜像的表会读到同一个文件；demangle 需要大栈，所以先换到大栈线程再拿锁，不在持锁时换线程。

**文件一侧的缓存跟着镜像一起回收。** 每个已加载镜像的文件在进程里只开一份，由读过它的各张表共有，并登记成这个文件的缓存的主人。表随提问镜像的索引一起被清掉，最后一张表没了就注销，文件一侧的符号表等缓存随之释放。注销不能在析构里直接做（会在注册表自己的锁里重入），要转到另一个队列。注册表只认领登记时已有的缓存组，读文件途中才首次用到的组在注销时补着清掉；结果表自己的组也晚于索引认领，所以跟着符号索引那一组走。

**先让 MachOKit 不占描述符。** 只读映射完成后立刻关掉描述符，`DyldCache`、`FullDyldCache`、`MachOFile`、`AotCache` 四处打开都改。这样打开系统缓存后常驻的描述符从 82 个变成 0 个，RuntimeViewer 离线读缓存也一起受益。

**给常量 metadata 起名只解一个符号。** 两处为了解一个名字触发整份索引的地方，改成直接 demangle 那个名字。离线输出不变。

### 非目标

- **不改 `swift-section` 的输出**：命令行只读文件，不走进程内这条路。
- **不从内存读指令**：加密的 app 与没有缓存文件的系统上仍留占位。那要另写一套读内存的环境，这次用不上。
- **不做 x86_64**：离线读取器只有 ARM64。
- **不给宿主加开关**：描述符问题解决后没有关掉它的理由；要替换读取器，现成的 `AccessorThunkResolution.taskResolver` 照样管用。
- **不改字段偏移的计算**：进程内的偏移来自运行时，不受影响；离线那份缺口是另一份草案。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| MachOKit `Sources/MachOKit/Util/MemoryMappedFile+Descriptor.swift` · `closeDescriptorAfterMapping()` | 新增 | 只读映射关掉描述符，置 `-1` | 映射不依赖它 | 1 |
| MachOKit `DyldCache.swift`、`FullDyldCache.swift`、`MachOFile.swift`、`AotCache.swift` | 修改 | 打开后调用上面的方法 | 四处打开文件的地方 | 1 |
| MachOKit `Tests/MachOKitTests/FileDescriptorReleaseTests.swift` | 新增 | 打开缓存与文件后描述符数不变，读取照常 | 钉住行为 | 1 |
| `Package.swift` · `MachOKit` | 修改 | 下限抬到上一步发的版本，注释写原因 | 没有它就会占额度 | 2 |
| `Sources/Analysis/SwiftThunkAnalysis/Resolution/ThunkTypeNodeBuilder.swift` · `MetadataNaming.typeNodeFromMetadataSymbol` | 修改 | 只 demangle 这一个符号 | 不触发整份索引 | 2 |
| `Sources/Analysis/SwiftThunkAnalysis/Resolution/MachOThunkEnvironment.swift` · `concreteTypeAccessorSymbolName` | 修改 | 同上 | 同上 | 2 |
| `Sources/Analysis/SwiftThunkAnalysis/Resolution/LoadedImageFile.swift` · `LoadedImageFile` | 新增 | 已加载镜像 → 磁盘文件与 slide；地址 → 文件偏移 | 进程内接离线的那座桥 | 3 |
| `Sources/Output/SwiftDeclarationRendering/LoadedImageThunkAnswers.swift` · `LoadedImageThunkAnswers` | 新增 | 每个提问镜像一份结果表；全进程的读取锁；`SharedLoadedImageFile` 与 `LoadedImageFileCacheOwnership` 管文件与它的缓存 | 串行、只算一次、能回收 | 4 |
| `Sources/Output/SwiftDeclarationRendering/SharedCacheEvictionGroup+SwiftDeclarationRendering.swift` | 修改 | 新增 `loadedImageThunkAnswers` 组 | 每镜像缓存的规矩 | 4 |
| `Sources/Output/SwiftDeclarationRendering/AccessorThunkReferenceReader.swift` · `AccessorThunkReferenceReader`、`AccessorThunkReferencePosition`、`AccessorThunkIdentity` | 新增 | 一处决定「文件读取器直接读，进程内经 `LoadedImageThunkAnswers` 读」 | 两个入口不各写一遍判断 | 5 |
| `Sources/Output/SwiftDeclarationRendering/Extensions/Node+OpaqueType.swift` · `AccessorFunctionReferenceRewriter`、`OpaqueTypeRewriteState` 与两个入口 | 修改 | rewriter 改拿 `AccessorThunkReferenceReader`；去掉只认 `MachOFile` 的判断；一路传下去的五个参数收成 `OpaqueTypeRewriteState` | 进程内到得了读取器 | 5 |
| `Sources/Output/SwiftDeclarationRendering/InProcessAccessorFunctionResolution.swift` | 修改 | 碰到过 thunk 就先问运行时，答得出用它的类型、保留文件给的两支；文件头注释改写 | 系统的答案优先 | 6 |
| `.github/workflows/macOS.yml` | 修改 | 单线程池那一步加上 `LoadedImageThunkAnswersTests` | 等锁的套件要在只有一个线程时也能结束 | 4 |
| `Tests/SwiftDeclarationRenderingTests/AccessorFunctionReferenceRewriterTests.swift` | 修改 | 跟着 rewriter 的新接口；加两种坐标与「答案仍带文件坐标」两条 | 步骤 5 | 5 |
| `Tests/SwiftDeclarationRenderingTests/NestedLoadedThunkTests.swift` | 新增 | 现编一个嵌套版本检查的库：分支齐全、代入后化简、展不干净留占位 | 宿主 SwiftUI 不保证碰到这些形状 | 5 |
| `Tests/SwiftThunkAnalysisTests/RuntimeBuiltThunkFixtureTests.swift` | 修改 | 读完全部 thunk 后没有建出完整符号索引 | 步骤 2 | 2 |
| `Sources/Output/SwiftDump/Protocols/TypedDumper.swift`、`Sources/Declaration/SwiftDeclaration/Indexing/TypeDefinition/TypeDefinition+Indexing.swift` | 修改 | 只改注释：进程内也读 | 原注释说只读文件 | 5 |
| `Sources/Declaration/SwiftDeclaration/Model/ResolvedAssociatedTypeWitness.swift` · `substitutedTypeText`、`conditionalCandidates` | 修改 | 只改注释：进程内也填两支；默认印的是满足版本检查的那一支 | 原注释写着只有离线才填 | 6 |
| `Tests/SwiftThunkAnalysisTests/LoadedImageFileTests.swift` | 新增 | 缓存镜像、独立镜像的偏移换算；UUID 不符、文件不在、加密时答 `nil` | 步骤 3 | 3 |
| `Tests/SwiftDeclarationRenderingTests/LoadedImageThunkAnswersTests.swift` | 新增 | 结果只算一次、并发一致、随索引回收 | 步骤 4 | 4 |
| `Tests/SwiftThunkAnalysisTests/FieldRecordThunkResolutionTests.swift` | 修改 | 加进程内读 SwiftFixture 字段的一条 | 字段与独立镜像 | 5 |
| `Tests/SwiftThunkAnalysisTests/ConstructedThunkOracleTests.swift` | 修改 | 挑样本改看「碰到过 thunk」，不看进程内还剩占位 | 占位没有了 | 6 |
| `Tests/SwiftDeclarationRenderingTests/InProcessAccessorFunctionResolutionTests.swift` | 修改 | 泛型 conformer 从「保持原样」改为「与离线一致」；两支都在；运行时优先 | 行为变了 | 6 |
| `Documentations/Internal/AccessorThunkResolutionExplained.md`、`AccessorFunctionReferenceRendering.md`、`OpaqueTypeResolutionProgress.md` | 修改 | 重写进程内一节，改掉「回落离线读法」「离线路径已覆盖」两处错误，更新看板 | 文档写反了 | 7 |
| `Documentations/Internal/Modules/SwiftDeclarationRendering.md`、`Modules/SwiftThunkAnalysis.md`、`ProjectEvolutionLog.md`、`ProjectMap.md`、`AGENTS.md` | 修改 | 登记新类型与缓存组、账本一节、并发与回收两条约定 | 同批次落地 | 7 |

## 架构图

改动前后，一个 thunk 引用在进程内怎么走：

```text
  Node.resolveOpaqueType(…) / Node.resolvingAccessorFunctionReferences(…)
    AccessorFunctionReferenceRewriter
-     guard machO.asMachOFile                       // in-process: placeholder stays
+     AccessorThunkReferenceReader                  // one place that picks the source
        MachOFile  ──────────────► effectiveResolver ─► AccessorThunkReader
+       MachOImage ─► LoadedImageThunkAnswers        // per asking image: memo, lock, files
+                       LoadedImageFile              // address ─► file + offset, UUID checked
+                       effectiveResolver ─► AccessorThunkReader
+                       expand opaque types file-side
    InProcessAccessorFunctionResolution
~     runtime answers  ─► its type, the file's branches
~     runtime cannot   ─► the file's type and branches
```

模块与归属：

```text
MachOKit (fork)
~ DyldCache / FullDyldCache / MachOFile / AotCache    close the descriptor once mapped

MachOSwiftSection
  SwiftThunkAnalysis
~   MetadataNaming, MachOThunkEnvironment              demangle one symbol, not the index
+   LoadedImageFile
  SwiftDeclarationRendering
+   LoadedImageThunkAnswers ── owns ──► caches keyed by the file
+   AccessorThunkReferenceReader
~   Node+OpaqueType, InProcessAccessorFunctionResolution
```

## 界面原型图

无：不涉及界面，RuntimeViewer 照旧显示打印出的 interface。

## 详细设计

```swift
// SwiftThunkAnalysis

/// The file a loaded image was mapped from, and how its addresses read there.
package struct LoadedImageFile {
    package let machO: MachOFile

    /// `nil` when the image has no file this process can read, the file's
    /// UUID is not the image's, or its code is encrypted on disk.
    package init?(of image: MachOImage)

    /// The loaded image `address` lies in.
    package static func loadedImage(containing address: UInt) -> MachOImage?

    /// The offset, in the file readers' accounting, of an address inside the
    /// loaded image.
    package func offset(forLoadedAddress address: UInt) -> Int?
}
```

```swift
// SwiftDeclarationRendering

/// How a kind-9 reference met in a tree says where its thunk is.
enum AccessorThunkReferencePosition {
    /// An offset in the image the tree was read from: a field record's.
    case imageOffset
    /// An address in this process, of a thunk in any loaded image: an opaque
    /// type's underlying type, demangled through `.inProcess`.
    case processAddress
}

/// Reads the thunk a kind-9 reference stands for, whichever reader the tree
/// came from.
struct AccessorThunkReferenceReader<MachO: MachOSwiftSectionRepresentableWithCache> {
    let machO: MachO
    let position: AccessorThunkReferencePosition

    /// The thunk, told apart from every other however it is met, and the
    /// types it yields.
    func reading(ofReferenceAt index: Int, ownerLayout: AccessorThunkOwnerLayout) -> AccessorThunkReading?

    /// One branch as a tree the rewrite can go on with: a loaded image's
    /// comes back expanded.
    func branch(at branchIndex: Int, of reading: AccessorThunkReading, ofReferenceAt index: Int, ownerLayout: AccessorThunkOwnerLayout, rewriteState: Node.OpaqueTypeRewriteState) -> AccessorThunkBranch?

    /// The branches as the candidate ledger keeps them, expanded where the
    /// thunk was read, so that none carries a file's offset.
    func candidates(of reading: AccessorThunkReading) -> [ConditionalUnderlyingType]
}

/// One branch of a thunk, as a rewrite puts it in the reference's place.
struct AccessorThunkBranch {
    let typeNode: Node
    /// Whether opaque types the thunk yielded were expanded already, before
    /// the rewrite binds the parameters of the thunk's owner.
    let holdsExpansion: Bool
}

/// What the thunks an in-process image refers to yield, read from the files
/// the thunks' images were loaded from.
final class LoadedImageThunkAnswers: @unchecked Sendable {
    static func answers(for machOImage: MachOImage) -> LoadedImageThunkAnswers

    func reading(ofThunkAtLoadedAddress loadedAddress: UInt, ownerLayout: AccessorThunkOwnerLayout) -> AccessorThunkReading

    func branch(at branchIndex: Int, ofThunkAtLoadedAddress loadedAddress: UInt, ownerLayout: AccessorThunkOwnerLayout, rewriteState: Node.OpaqueTypeRewriteState) -> AccessorThunkBranch?
}

/// One loaded image's file, the same one for every table that reads it, and
/// with it the caches read from the file.
final class SharedLoadedImageFile: @unchecked Sendable {
    let file: LoadedImageFile
    static func file(of machOImage: MachOImage) -> SharedLoadedImageFile?
}
```

- **坐标由调用处说明，不看数字大小猜。** 展开 opaque 类型的那条路在进程内一律是 `processAddress`，字段入口一律是 `imageOffset`。
- **`LoadedImageThunkAnswers` 的一次提问**：换到大栈线程 → 拿锁 → 查表 → 没有就按地址所属镜像取 `LoadedImageFile`（取不到也记住）→ `effectiveResolver` → 在文件一侧展开每一支 → 含 `accessorFunctionReference` 或 `opaqueTypeDescriptorSymbolicReference` 的一支作废，两支缺一就整条答空（与 `AccessorThunkReader.resolve` 的规则一致）→ 存表。
- **`taskResolver` 不进表**：任务换了读取器时直接问它、不查也不存，免得测试用的替身答案留给别人。
- **thunk 的身份是它的代码在磁盘上的位置**（`AccessorThunkIdentity`）：同一次改写里，同一个 thunk 可能先按进程地址、后按文件偏移碰到，必须认成一个，否则分支注释会重复，选另一支时只换一处。cache 里的用「哪份 cache 加偏移」，因为一个镜像的读取器会跟着引用读到别的镜像里；独立文件用「文件的 UUID 加偏移」；没有文件可读的才用进程地址。
- **主人登记**：`SharedLoadedImageFile` 持有一个 `LoadedImageFileCacheOwnership`，打开文件时以它的 `ObjectIdentifier` 登记；析构时交给一个私有串行队列去注销，它活到注销完成，标识不会被复用。再次打开同一个文件之前先等队列清空，免得把正要清掉的缓存当成别人的；表里还留着旧主人时，先替它排上注销。
- **运行时优先的判断**：由候选账本给出「这棵树碰到过 thunk」，不再看树里是否还留着引用，因为文件一侧读出之后引用已经不在了。

## 影响

### 源码兼容性（source compatibility）

纯新增。新类型都是 `package` 或内部的，公开 API 的签名不变；行为变化是进程内读取的占位变成真实类型，并多出分支注释。另外，模型里单独报出的分支类型（`ConditionalCandidate.candidateTypeText`）不再带 `opaque type symbolic reference 0x…`，离线读法同样；`dump`、`interface` 与 diff 都不用这个字段，输出不变。

### 下游影响

- 本库：`SwiftDump`、`SwiftPrinting`、`SwiftIndexing`、`SwiftDeclaration` 四个调用方不改代码，进程内结果变好。
- RuntimeViewer：跟到新版本即可，不改代码；存着进程内 interface 的导出与查找语料会变，需要重建。
- MachOKit 的其他使用方（MachOKitUI、swift-disassembler 等）：描述符不再常驻，接口不变。

### 文档与示例

Release note 一条：在进程内读取时，泛型 SwiftUI View 的 `Body` 与 `~Copyable` 字段现在印出真实类型，并列出各系统版本的分支。

## 落地步骤

1. ✅ **MachOKit：映射完就关描述符** —— 改动地图前三行；在 fork 的 `next` 上做，推 `main`，发补丁版
   - 依赖：无
   - 行为：
     - 打开系统缓存之后，进程的描述符数与打开之前相同
     - 打开一个独立文件、一个通用二进制之后，描述符数不变
     - 关掉之后读 header、符号、`fileBytes` 的结果与之前一致
     - 只读映射之外的文件不受影响
   - 验收：`swift test --skip AotCachePrintTests` → 新测试在改之前红（`+82`）、改之后绿，其余与基线相同
   - 证据：`FileDescriptorReleaseTests` 三条在修复前全红、修复后全绿；全套 244 个测试只剩 5 条红，与改动前的提交同样 5 条。以 0.55.107 发布，CI 两项通过。
2. ✅ **抬下限；起名只解一个符号** —— `Package.swift`、`MetadataNaming`、`MachOThunkEnvironment`
   - 依赖：步骤 1
   - 行为：
     - 从文件读 SwiftUI 的全部 thunk witness 之后，那个文件的完整符号索引没有被建出来
     - 离线 `dump` 与 `interface` 的输出逐字节不变
   - 验收：渲染 A/B 脚本，macOS 27.2 宿主缓存与 iOS 模拟器两组 → 0 处不同；`SwiftThunkAnalysisTests` 全绿
   - 证据：`readingEveryThunkDemanglesNoOtherSymbol` 撤掉两处修改时红、带着时绿。渲染 A/B 的结果见检查点 C1 之后的「实测结果」。
3. ✅ **从已加载镜像找到文件** —— `LoadedImageFile`
   - 依赖：步骤 2
   - 行为：
     - 缓存镜像里每个类型描述符，换算后在文件里读出同一个名字
     - 独立镜像（SwiftFixture）同上，`__DATA` 里的地址也对
     - 文件被换成另一个构建、被删掉、或标着加密时答 `nil`
   - 验收：`swift test --filter LoadedImageFileTests --skip IntegrationTests` → 退出码 0
   - 证据：`LoadedImageFileTests` 5 条通过，退出码 0。
4. ✅ **结果表** —— `LoadedImageThunkAnswers` 与缓存组
   - 依赖：步骤 3
   - 行为：
     - 同一个 thunk 问两次只读一次；已有的答案不用等别人正在进行的读取
     - 两张表不会同时读文件；共用的文件在最后一张表释放后才清掉缓存
     - 许多任务同时问，答案一致，在只有一个线程的线程池上也能结束
     - 镜像的索引释放之后，文件一侧的缓存也不在了
     - 任务换了读取器时不读也不写结果表
   - 验收：`swift test --filter LoadedImageThunkAnswersTests --skip IntegrationTests`，另以 `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1` 再跑一次 → 两次退出码 0
   - 证据：`LoadedImageThunkAnswersTests` 8 条通过，`LIBDISPATCH_COOPERATIVE_POOL_STRICT=1` 下再跑同样 8 条通过，两次退出码 0（自审改过锁与归属之后重跑的结果）。
5. ✅ **接上两个入口** —— `AccessorThunkReferenceReader`、`Node+OpaqueType.swift`
   - 依赖：步骤 4
   - 行为：
     - 进程内读 SwiftFixture 的 `~Copyable` 字段，得到源码里声明的类型
     - 进程内读泛型 conformer 的 `Body`，类型里没有占位
     - 答案还带着文件坐标时整条留占位
     - 答案里嵌套的 thunk，分支与离线一样全；同一个 thunk 从两种坐标碰到只算一个
     - 要的那一支展不干净时留占位，不用另一支顶替
     - 单独报出的每一支里没有文件偏移
     - 已加载镜像自己声明的 opaque 类型，按名字引用时也展开得了
   - 验收：`FieldRecordThunkResolutionTests`、`AccessorFunctionReferenceRewriterTests`、`NestedLoadedThunkTests` → 退出码 0
   - 证据：`FieldRecordThunkResolutionTests`、`AccessorFunctionReferenceRewriterTests`、`NestedLoadedThunkTests` 通过，退出码 0；嵌套那组 6 条里有 5 条在自审修复前变红过（按名字引用的那条是让进程崩溃），`theInnerThunksBranchesAreToldAsTheyAreOffline` 是补的覆盖。
6. ✅ **运行时优先，分支注释由文件补** —— `InProcessAccessorFunctionResolution`
   - 依赖：步骤 5
   - 行为：
     - 非泛型 conformer 的类型与运行时的答案逐字相同
     - 泛型 conformer 的类型与离线读法相同（私有类型写法归一后）；代入后才变具体的关联类型成员可以化简得比离线更彻底，与运行时一致
     - 两类 conformer 都带两支的条件与类型
     - 找不到文件时，结果与改动之前相同
   - 验收：`InProcessAccessorFunctionResolutionTests`、`ConstructedThunkOracleTests` → 退出码 0；SwiftUI 的占位数打印为 0
   - 证据：`InProcessAccessorFunctionResolutionTests` 4 条、`ConstructedThunkOracleTests` 通过，退出码 0；SwiftUI 的泛型 conformer 全部读出、与离线一致，两支逐条一致。

C1. **检查点：进程内整份 interface** —— 依赖：步骤 6
   - 验收：在进程内生成 SwiftUI、AppleMediaServicesUIKitInternal、ImagePlaygroundInternal、`_RealityKit_SwiftUI` 的 interface，与 `next` 逐行对比 → 含 `accessor function at` 的行全部消失（现在是 19 条 witness），其余差异只有新增的分支注释；进程常驻描述符数不变
   - 证据：渲染 A/B 的 `machoimage-current`：19 行占位全部换成真实类型，其余差异只有新增的分支注释（187 行）。渲染 SwiftUI 期间进程稳定在 7 个描述符，没有一个指向系统缓存。

7. ✅ **文档与收尾** —— 改动地图最后两行
   - 依赖：检查点 C1
   - 行为：两处写反的说明已改正；看板、模块文档、账本、`AGENTS.md` 与代码一致
   - 验收：全量测试（Xcode 27.2）与 `next` 对照 → 没有新增失败；渲染 A/B 三种读取方式 → 文件两组 0 处不同，进程内一组只有目标行变化
   - 证据：全量 `swift test --skip IntegrationTests` 退出码 0；渲染 A/B 文件两组 72 对逐字节相同，进程内一组 24 对里只有预期的 4 份 interface 不同。

## 实测结果

都在 JHs-Mac-Studio-Ultra（macOS 27.2，Xcode 27.2）上对最终代码跑，基线是 `next`。

- **全量测试**：`swift test --skip IntegrationTests`，2728 个测试，退出码 0。
- **渲染 A/B，从文件读**：归档的 macOS 15.5、26.6 系统缓存与五个 iOS 模拟器版本（15.5–26.5）的文件，72 对 `dump` 与 `interface` 逐字节相同。
- **渲染 A/B，进程内**：六个框架 24 对，20 对相同，不同的 4 份都是 interface：

  | 框架 | 占位的行 | 改后 | 新增分支注释 |
  |---|---|---|---|
  | SwiftUI | 13 | 0 | 54 行 |
  | ImagePlaygroundInternal | 3 | 0 | 111 行 |
  | AppleMediaServicesUIKitInternal | 2 | 0 | 17 行 |
  | _RealityKit_SwiftUI | 1 | 0 | 5 行 |

- **描述符**：在进程内渲染整份 SwiftUI 时每秒数一次，两边都稳定在 7 个，没有一个指向系统缓存。基线那边也已解析到 MachOKit 0.55.107；用更早的 MachOKit，打开系统缓存会常驻 82 个。
- **耗时与内存**（写提案前的小实验）：首次读 SwiftUI 的 thunk 约多 0.47 秒、20.6 MB，之后查表。

没做的验证：

- 在 RuntimeViewer 里看效果，要等它改钉到新版本。
- 注入到真实的沙盒 app 里读。小实验只证明沙盒进程打得开系统缓存与别的 app 的二进制。
- 模拟器进程内读取：启动模拟器要单独授权。
- 进程内的 `dump`：对比用的这份 `dump` 两边都不含关联类型，没有覆盖到。

## 后续项

- **RuntimeViewer 跟版本**：本库落地后给 RuntimeViewer 改钉，确认 `SwiftUI.Slider` 的 `Body` 显示正常。
- **离线漏写私有类型的标识**：SwiftUI 的 13 条里有 9 条，离线把 SwiftUICore 的私有类型印成 `SwiftUI.StaticSourceWriter`，进程内带着 `in _C74F…`。原因没查，另行处理。
- **关联类型没化简到底**：文件一侧停在 `PickerOption<…>.PickerContent._IdentifiedView`，运行时能再化简一步；离线 interface 同样如此。原因有两个：参数只遵循一个协议时成员不带协议名（thunk 里拼出的也不带），按遵循记录查不到；离线展开之后不再回头看里层刚变具体的成员。
- **别的文件的缓存没有主人**：读 thunk 途中按依赖文件的键建的表（例如 SwiftUICore 的导出名表）留到进程结束或宿主主动清理，每个文件至多一份，离线读法同样如此。要让注册表能列出「这段时间里新建的条目」，得改 MachOKitExtensions 并发版，和 0120 留下的「晚注册的组」一起做。
- **从内存读指令**：加密的 app、没有缓存文件的系统要靠它，等有真实需求再做。
- **只有不可拷贝类型的镜像读不出类型**：它们全在 `__swift5_types2` 段，`typeContextDescriptors` 找不到 `__swift5_types` 就抛错。写夹具时碰到，基线上就有，与本提案无关；已另行修好，随 0.30.0 发版。
- **app 内嵌框架的默认搜索路径**：0120 留下的后续项，与本提案无关，仍未做。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-23 | Created as Draft | RuntimeViewer 里泛型 View 的 `Body` 仍是占位，而离线能读；上一批离线能力（0119、0120）落地后，这是同一条线上收益最大的缺口。 |
| 2026-12-23 | 先于「静态布局读 accessor thunk」那份草案 | 在 24 个第三方 app 的约 3.9 万处字段偏移里，那份草案直接受阻的只有 22 处，连带的不超过 388 处。 |
| 2026-12-23 | 可选工序：用了带验收、做小实验，没用独立方案对比 | 用户选定。 |
| 2026-12-23 | 从磁盘文件读，不另写读内存的环境 | 复用现成读取器，实验里 19 条全部读出；读内存的环境要重写约一千行，只多覆盖加密 app 与没有缓存文件的系统。 |
| 2026-12-23 | 先改 MachOKit 关掉描述符，再到处默认开启 | 用户选定。否掉了「注入时关掉」（注入的 app 仍是占位）与「直接占用 82 个」（图形界面 app 的默认上限只有 256）。 |
| 2026-12-23 | 不为文件一侧复用进程内的符号索引 | 实验表明只要不触发整份索引，额外耗时不到 0.5 秒；复用要在两套坐标之间换算，不值得。 |
| 2026-12-23 | 运行时答得出的以运行时为准 | 它是真的会发生的事，化简也更彻底；文件只补分支注释。 |
| 2026-12-23 | 状态改为 In Review | 提案写完，等用户批准。 |
| 2026-12-23 | 状态改为 Accepted | 用户批准，开始实现；MachOKit 的补丁版照步骤 1 发出。 |
| 2026-12-23 | 可选工序补充：在当前会话里实现，不逐步交给 subagent | 用户选定。 |
| 2026-12-23 | 嵌套 thunk 的分支也收集 | 只在文件一侧展开、不记账的话，进程内会比离线少几组分支注释。 |
| 2026-12-23 | 读文件改用全进程一把锁，文件由各张表共有 | 自审指出：SwiftUI 与 SwiftUICore 的表会同时读 SwiftUICore 的文件；各自登记时，晚注册的缓存会因释放次序漏清。 |
| 2026-12-23 | thunk 的身份改为磁盘上的位置 | 自审指出：按坐标种类加数字认，同一个 thunk 会被当成两个，注释里印出哪个系统上都不存在的类型。 |
| 2026-12-23 | 泛型 conformer 印「满足版本检查」那一支，不按当前系统挑 | 与离线一致，两支的条件都在注释里；运行时答得出的 conformer 印的是当前系统实际拿到的那一支，系统较旧时两者会不同。 |
| 2026-12-23 | 已加载镜像里按名字找到的 opaque 类型改用地址读 | 自审指出偏移会被当成地址，测试证实进程会崩溃；以前进程内碰不到按名字的引用，读文件之后才会碰到。 |
| 2026-12-23 | 单独报出的分支类型一律先展开，离线也改 | 自审指出进程内会漏出文件偏移；离线本来就漏，是同一处代码的同一个问题，一并修。 |
| 2026-12-23 | 展不干净的分支留占位，不退回默认那一支 | 自审指出：退回会把当前系统的类型印在「旧系统」那一行。 |
| 2026-12-23 | 晚注册的缓存组由结果表自己清 | 注册表只认领登记时已有的组；改注册表要动 MachOKitExtensions 并发版（0120 的后续项），这里不等它。 |
| 2026-12-23 | 不写使用指南，不登记新术语 | 宿主不用改代码；实现说明与模块文档已同批更新，新类型都是内部的。 |
| 2026-12-23 | 实现完成，待用户看过后收尾 | 功能分支已推送，在本地合进 `next`，未推送。 |
| 2026-12-23 | 状态改为 Implemented，编号取 0123 | 用户看过改动前后的输出，合进 `next` 并推送。0121、0122 随反汇编移出本仓库时说明不再复用，所以跳过。不配使用指南，没有新术语。 |
