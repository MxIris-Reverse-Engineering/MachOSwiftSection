# `CrossReferenceAnalyzer`

> 类型参考文档（type reference），属于 [CrossReferenceAnalysis 模块](../CrossReferenceAnalysis.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/CrossReferenceAnalysis/CrossReferenceAnalyzer.swift`、`+Prefiltering.swift`、`+Linkage.swift`、`+SwiftTypes.swift`、`Models/CodeFunction.swift`、`Models/CodeReferenceTable.swift`、`Models/CodeReferenceIndex.swift`、`FileAnalysisError.swift`；Swift 层 `Sources/Analysis/SwiftCodeReferences/` 的 `SwiftMetadataNames.swift`、`SwiftTypeIndex.swift`。

## 它是什么

`CrossReferenceAnalyzer` 是交叉引用分析的门面，也是唯一的入口：它持有一组镜像（核心层的 `CodeImageSet`），为每次扫描建一个 ObjC 会话和一个 Swift 会话交给核心的 `ReferenceScanner`，把它们记下的东西造成公开的 `CodeReference`。各层怎么分、识别器怎么接进扫描，见模块总结 [CrossReferenceAnalysis.md](../CrossReferenceAnalysis.md#各层与识别器)。

**分析器是一个快照**：进程内的分析器覆盖整个 dyld shared cache（不管加载没有，整个 cache 映射进每个进程）加上建它时已加载的缓存外镜像，之后才加载的镜像需要新的分析器。只读 arm64 / arm64e。类型标为 `@unchecked Sendable`，查询可以从多个线程同时发起。

```swift
guard let analyzer = CrossReferenceAnalyzer() else { return }   // nil when the process does not run arm64 code
let appKitIndex = analyzer.imageIndex(forPath: "/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit")!

// Callers of a selector across every image.
let candidates = analyzer.imageIndices(referencingSelector: "makeKeyAndOrderFront:", among: 0..<analyzer.imageCount)
var callSites: [CodeReference] = []
for imageIndex in candidates {
    callSites += analyzer.references(to: [.selector("makeKeyAndOrderFront:")], inImageAt: imageIndex)
}
// Name only the results that are kept: each reference carries the first
// instruction of its function.
let callers = analyzer.functions(containing: callSites.map(\.function))
```

## 三种构造与文件模式

| 构造器 | 读什么 | 失败 |
|---|---|---|
| `init?()` | 当前进程：整个 shared cache 加已加载的缓存外镜像 | 进程不跑 arm64 代码时为 `nil` |
| `init(dyldCache:recordingStringReferences:)` | 磁盘上一个 cache 文件里的全部镜像（归档的、别的设备的） | 不是 arm64 cache 时抛 `FileAnalysisError`（`.unsupportedArchitecture`） |
| `init(machOFiles:recordingStringReferences:)` | 一组独立文件（一个 app 的主程序与它自带的框架） | 有一个不是 arm64 切片就抛同一个错误 |

后两个是「文件模式」（提案 [0097-offline-cross-references-and-symbolication](../../../Evolutions/0097-offline-cross-references-and-symbolication.md) 第 4 步），公开 API 与进程内一样。`images` 只在进程内有内容（文件模式的镜像不是 `MachOImage`），两种模式都能用的是 `imageCount` 与 `imagePaths`。`recordingStringReferences` 只有文件模式的两个构造器有，进程内的分析器整表扫描不记字符串，只在查询带字符串键时找（见 [`CodeReference`](CodeReference.md#引用种类)）。

文件模式要注意的几件事：

- **镜像与 `__LINKEDIT`**：每个镜像是一个 `CodeImage`，`reader` 是 `MachOImage` 或 `MachOFile`；两种读取器的差别——slide（进程内是镜像的 slide，cache 文件里是 0）、MachOSwiftSection / MachOObjCSection 给出的 offset 落在哪个地址——只在构造它的地方定一次。符号表、间接符号、函数起点、data in code、导出树一律由 `ImageLinkEdit` 按「`__LINKEDIT` 的地址 + 表的偏移 − 段的文件偏移」经读取层读，进程内与文件里是同一个算法；镜像自带的桩按 `S_SYMBOL_STUBS` 的 `reserved1/2` 逐个读字节、按形状认。
- **读取器专属的 API**：MachOObjCSection 的类、方法表与 MachOKit 的 objc 桩是各读取器一套，ObjC 层经 `asMachOImage` / `asMachOFile` 分两条路读；文件里方法的 `imp` 是读取器 offset，进程内是运行时地址，类在文件里从不 realize。Swift 层经 `MachOSwiftSectionRepresentableWithCache` 泛型读描述符；文件里的 mangled name 经文件的读取上下文解（进程内照旧经 `InProcessContext`）。
- **地址**：cache 文件里地址就是未滑动地址。一组独立文件按 dyld 的做法错开：与已放下的重叠就滑到其后的下一个 MB 边界（多数框架链接在 0，所以除第一个外都会滑），对外的 `CodeLocation` 仍是各文件自己的地址。
- **读取层**：分析器读镜像内存的唯一入口是核心层的 `CrossReferenceMemory`：按分析器地址空间里的地址取一段只读字节、问一个指针槽里装着什么（`slotContent(at:)`，去掉签名与标记位）、给出地址掩码；整段读槽与把一组地址换成指针各有批量接口（selector 预筛按块读，不再每个槽一次 existential 调用）。进程内实现 `InProcessCrossReferenceMemory` 直接读本进程内存，槽里是 dyld 已绑定的值；三个模块里只有它那一个文件允许把地址变成指针（本库的 `MemoryAccessScanTests` 扫 `SwiftCodeReferences`、`CrossReferenceAnalysis` 与 `AnnotatedDisassembly`）。
- **`FileCrossReferenceMemory`**：字节取自 MachOKit 打开文件时的映射（`fileBytes`）。cache 的槽按 mapping 预取的 slide info 解，v5（macOS 14 / iOS 17 起的 arm64e cache）在读取层里直接解，没有 slide info 的（模拟器 cache）与其余版本交给 MachOKit。独立文件的槽经 `SlotResolver`：bind 落到所覆盖文件导出的同名符号上（self-bind 即落到自己），没有就是导入名；链式 fixup 的 rebase 是「`__TEXT` 地址 + 偏移」；没有链式 fixup、靠 opcode rebase 的旧文件，槽里本来就是地址。按名字查，不分 bind 指名的是哪个库。
- **读取层是值，不持有存储**：经 `any CrossReferenceMemory` 的每次读都复制一次读取层，类或持有引用的值每次复制都要计一次数——第一版这样写，整 cache 建表比进程内慢 6 倍以上。现在它以 `unowned(unsafe)` 引用存储，存储由镜像集持有，读取层只在镜像集活着时有效。
- **只给一个 app 时的缺口**：经 GOT 槽读别的镜像的类、ivar 或数据，槽里是 bind，记成对导入符号的数据引用（`.importedSymbol(name:)`，见 [`CodeReference`](CodeReference.md#引用种类)），而不像进程内那样记成类引用；调用照常记成导入符号，`_objc_msgSend` / `_objc_msgSendSuper2` 按名字认成发送。一个 app 连同系统 cache 一起分析还不支持。

**另一个使用方：`dump --emit-witness-implementations`**（提案 [0116-witness-implementation-references](../../../Evolutions/0116-witness-implementation-references.md)）。SwiftSectionKit 的 `CrossReferenceWitnessImplementations` 对每个 witness 入口问 `function(containing:)` 与 `references(madeBy:)`，入口第一条引用是落在函数起点的尾调用时跟过去一次，再用一次 `functions(containing:)` 给所有被引用的函数起名。实测发现的缺口：`-O` 代码里直接取非泛型类元数据地址（`swift_allocObject` 之前的 `adrp`/`add`）不记成 Swift 类型引用，经访问函数或 mangled name 取的照常记。

## 地址与镜像路径

`CodeLocation` 是（镜像在分析器里的位置，镜像自己的未滑动地址）。缓存外两个镜像的未滑动地址可能重合，所以位置必须带镜像。跨镜像的查找一律换成运行时地址（未滑动地址加该镜像的 slide）再查 `__TEXT` 区间表，算完再换回 `CodeLocation`；宿主手里的运行时地址经 `location(ofRuntimeAddress:)` 换。

**镜像的路径是 dyld 加载它的路径。** 缓存里的镜像就是安装名；缓存外的取 `dladdr` 按镜像头读到的加载路径——App 的主程序与插件 bundle 没有安装名（`MachOImage.path` 为空），App 自带的框架的安装名是 `@rpath/…`，哪个都对不上宿主手里的路径（[2026-10-17 交叉引用审查](../../../../Roadmaps/2026-10-17-cross-reference-analysis-review-findings.md) B3，此前缓存外的镜像查不到）。另有一张「安装名 → 镜像」的表给加载命令解析链接关系用：同一安装名的两份拷贝（两个插件各带一份同一框架）都算；`imageIndex(forPath:)` 先按路径、再按安装名找。用 `-bundle_loader` 链接宿主的插件经 `EXECUTABLE_ORDINAL` 绑定主程序，没有加载命令指向它，所以每个 bundle 都算作主程序的依赖方。

函数起点由 `ImageLinkEdit` 自己解 `LC_FUNCTION_STARTS`：ULEB128 增量从 `__TEXT` 的 vmaddr 起算，得到的就是未滑动地址。（以前经 MachOKit 在内存镜像上读，它给的 `FunctionStart.offset` 已经是绝对地址，与文档注释「相对 mach header 的偏移」不符，当成偏移再加一次基址会整张表被滤空。）

## 查询一览

| 想知道 | 调用 | 留不留函数表 |
|---|---|---|
| 镜像的全部函数、某处在哪个函数里、某处的符号 | `functions(inImageAt:)`、`function(containing:)`、`symbolName(at:)` | 留 |
| 给一批结果起名 | `functions(containing:)` | 不留（临时表） |
| 一个函数引用了什么 | `references(madeBy:)` | 留 |
| 一个镜像的全部引用 | `referenceTable(ofImageAt:)` | 不留 |
| 一个镜像里对某些键的引用（查调用者） | `references(to:inImageAt:)` | 不留 |
| 为反复查询常驻 | `referenceIndex(ofImageAt:)`、`referenceIndex(ofImageAt:reportingProgress:)` | 留 |
| 哪些镜像可能引用它 | `imageIndices(importing:among:)`、`imageIndices(importingAnyOf:among:)`、`imageIndices(referencingSelector:among:)`、`imageIndices(referencingObjectiveCClassAt:among:)`、`imageIndices(referencingSwiftType:among:)`、`imageIndices(linkingImageAt:among:)`、`imageIndices(callingFunctionAt:symbolNames:among:)` | — |
| ObjC 类与 Swift 类型的身份 | `objectiveCClassLocations(named:inImageAt:)`、`swiftTypeDescriptorLocations(withKey:inImageAt:)`、`swiftTypeIdentity(ofDescriptorAt:)`、`swiftTypeKeys(in:)` | — |
| 对一个 Swift 类型的引用 | `references(toSwiftType:inImageAt:)`、`references(toSwiftType:in:)`（读常驻索引） | 不留 |
| 一个地址是什么 | `symbolication(of:)`、`symbolication(of:inImageAt:)`，见 [`AddressSymbolication`](AddressSymbolication.md) | 留落点镜像的 |
| 一个函数的注解反汇编、无名函数的上下文 | `disassembly(of:)`（在 AnnotatedDisassembly 模块，要另 `import AnnotatedDisassembly`）、`unnamedFunctionContexts(inImageAt:)`，见 [`FunctionDisassembly`](../AnnotatedDisassembly/FunctionDisassembly.md) | 前者留，后者不留 |
| 一个符号在哪、改名再导出的别名 | `locations(ofSymbolNamed:among:)`、`reexportedNames(ofSymbolsNamed:inImageAt:)` | — |

## 名字从哪来

`CodeFunction.name` 依次取：

1. **符号表**（`<redacted>` 当没有）。代码合并留下的别名进 `foldedSymbolNames`。
2. **导出表**：一个缓存镜像的符号表不一定带导出的符号——SiriAppIntents 的只有两条，导出表却给它的 76,318 个函数起了名；iOS 真机的缓存抹掉本地符号，导出表还在。
3. **ObjC 方法表**：类、元类、本镜像的分类；列表的列表里属于别的镜像的条目跳过，它们一定也在那个镜像自己的 `__objc_catlist` 里；元数据不记分类名，读出来是 `-[NSTextView draggingUpdated:]`。
4. **Swift 元数据**：类型的元数据访问器 `…Ma` 与 singleton 完成函数 `…Mr`，名字取描述符的 `…Mn` 符号，没有就经 `SymbolicDemangler` 从描述符重建；虚表实现取方法描述符的 `…Tq` 符号，没有就不起；async 实现先跟一步 `{rel32 函数, u32 大小}` 记录。Swift 元数据给的名字是不带 C 前缀下划线的完整 mangled 名字（`.swiftMetadata(mangledName:)`），可以直接 demangle。

后三个来源（核心层的 `ExportedFunctionNames`、ObjC 层的 `ObjCMethodNames`、Swift 层 `SwiftCodeReferences` 的 `SwiftMetadataNames`）是函数表的附件，只在起名时（`codeFunction(at:in:)`，即 `functions(inImageAt:)`、`function(containing:)`、`functions(containing:)`、`symbolName(at:)`）按镜像读一次、记在函数表上；各自按需读，前面的来源已经起了名，后面的就不读。扫描不读它们：扫描只需要知道一个函数是不是 ObjC 方法（决定 `x0` 是不是接收者），这一点仍只看符号名。分析器自己找 `objc_msgSend`、`objc_msgSendSuper2` 与运行时辅助函数的位置时，也读运行时库的导出表，不只读符号表。

宿主要第一次查询也不等，用 `prepareNames(inImageAt:)` 预先读好（2026-10-18，为 RuntimeViewer 的预先准备新增）：三个来源全读、类索引里的类名全读、类型索引的 `…Mn` 符号读好，函数表留住。每个函数的 Swift 名字仍在第一次给它起名时重建并记住。Debug 构建实测：

| 镜像 | 用时 | 留下的（连同函数表，`approximateByteCount(ofImageDataAt:)` 估算） | 引用索引 |
|---|---|---|---|
| AppKit | 0.33 s | 13.9 MiB | 21.1 MiB |
| SwiftUICore | 0.28 s | 12.5 MiB | 10.0 MiB |
| Foundation | 0.16 s | 7.1 MiB | 9.7 MiB |
| libswiftCore | 0.08 s | 3.1 MiB | 1.7 MiB |

估算按集合的容量与元素步长、字符串的堆存储算，不计分配器的取整；同一次运行里 malloc 的实测增量比它多一成左右。

代价（release，28 核）：给一个镜像的全部函数起名，AppKit 0.24 s（方法表补了 3,961 个、Swift 元数据补了 1,147 个），SiriAppIntents 1.5 s，Matter 0.04 s（方法表补了 30,863 个）。每个镜像起 32 个函数的名字、走遍整个缓存要 6.9 s，4 线程 6.1 s——并发几乎不变快：时间耗在 Swift 运行时的泛型元数据缓存（查找与锁等待）和加载命令的动态转换上，来自 `MachOObjCSection` 与元数据读取代码的泛型实现。**宿主给大批结果起名时应只给要保留的那些起。**

## 预筛

跨镜像查询（谁调用了它、谁发送了它、谁引用了这个类型）先预筛出可能引用主体的镜像，再逐个过滤扫描。预筛只许多留、不许漏。

**缓存几乎不留 Swift 的未定义符号。** macOS 27.2 的缓存里，4,113 个镜像只有 245 个在符号表里留着 Swift 的未定义符号（libswift 系列、Foundation、CoreData、AXCoreUtilities 等），其余的绑定 Swift 符号后什么也不留：SharedWithYou 留了 314 个未定义符号，全是 C 函数与 ObjC 类，可它照样经全缓存共用的 GOT 桩调用 `URL` 的元数据访问器；AppKit 的 5,085 个里也没有一个 `$s…`。所以「导入了某个符号的镜像」（`imageIndices(importing:among:)`）只对 C 与 ObjC 符号成立。第一批的函数预筛只拿 C 函数（`CFRelease`、`dispatch_async`）测过，对 Swift 函数一直是错的：查 `URL.path` 的调用者时只留下按名字导入它的 44 个镜像，其余调用它的镜像全被丢掉（`swiftFunctionPrefilterKeepsEveryCaller` 在旧做法下变红）。

**Swift 符号按链接关系预筛**（`imageIndices(linkingImageAt:among:)`，`+Linkage`）：一个镜像只能绑定到它链接的镜像，以及这些镜像（层层）再导出的镜像的符号，这些加载命令在缓存里完整保留——SwiftUI 再导出 SwiftUICore，链接 SwiftUI 的镜像就算能绑定 SwiftUICore。比按导入粗得多（链接 Foundation 的镜像数以千计），但不漏。宿主查函数的调用者用 `imageIndices(callingFunctionAt:symbolNames:among:)`：C 与 ObjC 名字按导入，Swift 名字按链接。Swift 类的类预筛、Swift 类型的类型预筛同理。链接关系第一次用到时读一遍所有镜像的加载命令，之后留着。

**改名再导出。** 一个镜像可以把别的镜像的符号换个名字导出：libsystem_c 把 libsystem_platform 的 `__platform_strlen` 导出成 `_strlen`，CoreGraphics 把 SkyLight 的 1,112 个 `_SL…` 函数导出成 `_CG…`，UIFoundation 把 CoreText 的 `CTEmojiImageAsset` 类导出成 `NSEmojiImageAsset`。调用方导入的是新名字——AppKit 按 CoreGraphics 的名字导入了 273 个 SkyLight 函数——所以按导入预筛时这些名字也要比。macOS 27.2 的缓存里 12 个镜像共 1,438 条这样的再导出。核心层的 `RenamedReexportIndex` 在第一次需要时并发走一遍所有镜像的导出表，只记改名的再导出（名字只在命中时拼出），按「被再导出的镜像与名字」归档，之后留着；`reexportedNames(ofSymbolsNamed:inImageAt:)` 顺着改名再改名、以及经伞形框架整体再导出的情形找全别名（acfsSupport 从 CoreServices 再导出 Metadata 的 `_kMDConfigErase`）。函数预筛与类预筛都把别名一并比对。2026-10-17 之前没有这一步，查 `__platform_strlen`、`_SLSMainConnectionID` 的跨库调用者会漏掉 AppKit（`RenamedReexportTests`）。

**预先读好。** 改名再导出表与链接关系是跨全部已索引镜像查询的第一次必读的，宿主可以用 `preparePrefilters()` 在后台预先读好。它只用调用线程：Debug 构建单线程读完 macOS 27.2 缓存 144 MiB 的导出表要 3.9 秒，28 核并行也要 3.4 秒——并行几乎不快，后台工作不该为此占满所有核（`serialAndConcurrentReadsAgree` 核对两种读法结果相同）。表只建一次：建的时候来了要用它的查询，会等它建完，而不是再读一遍（`prefiltersAreBuiltOnce`）。链接关系 Debug 下约 60 毫秒。

**类预筛**（`imageIndices(referencingObjectiveCClassAt:among:)`）：定义这个类的镜像，加上导入了类或元类地址上任一符号的镜像——定义镜像的符号表与导出表里落在这两个地址上的全部名字都算。抽样实测，别的镜像引用某个类时 96% 导入 `_OBJC_CLASS_$_<名字>`，其余走别名：Block 字面量的 `isa` 是 `__NSConcreteStackBlock`，XPC 类型是 `__xpc_type_dictionary` 之类。只认 `_OBJC_CLASS_$_` 会漏掉它们。宿主手里的（镜像，类名）经 `objectiveCClassLocations(named:inImageAt:)` 换成类对象的位置。

**selector 预筛**（`imageIndices(referencingSelector:among:)`）按 `__objc_selrefs` 筛，对 libobjc 专用发送入口代表的几个 selector 另外留下导入或定义对应入口的镜像，见 [`CodeReference`](CodeReference.md#libobjc-的发送入口)。

## Swift 类型查询

引用表按描述符位置归档 Swift 类型（为什么不按类型的 key，见 [`CodeReference`](CodeReference.md#swift-类型引用)），所以查询要先把类型换成身份。宿主的用法：类型对象 → 描述符位置（或经 `swiftTypeDescriptorLocations(withKey:inImageAt:)`，先找 `…Mn` 符号）→ `swiftTypeIdentity(ofDescriptorAt:)` → 预筛 → 每个候选镜像 `references(toSwiftType:inImageAt:)`。`SwiftTypeIdentity` 带 key、描述符位置，Swift 类另带它的 ObjC 类名与类对象位置。`swiftTypeKeys(in:)` 解开一个 `SwiftTypeName`，供显示用。

**查询的比对器**（`SwiftTypeQuery`）：访问器与元数据的引用比描述符位置；名字逐字节走，符号引用（`\x01` 直接、`\x02` 经指针）指向的描述符就是这个类型，就算提到了它。只有名字可能直接拼出来的类型——标准库、`_Concurrency`、从 C / ObjC 导入的，key 以 `s` 或 `S` 开头——才解开名字确认；文本子串比对不可靠，mangling 会把同一名字里重复出现的单词换成替身。前提是其他类型在名字里一定以符号引用出现：在 Foundation、SwiftData、libswift_Concurrency、SwiftUI 里逐个解开全部名字核对过，没有例外（AppIntentsServices 有 56 处 key 对不上，原始字节全是符号引用，是那个镜像没有 `…Mn` 符号造成的拼法差别）。导入的类型每个用到它的镜像各有一份描述符，比的是 key，比 key 之前先比描述符给的名字。Swift 类同时比它的 ObjC 类对象的位置。macOS 与 Mac Catalyst 变体里的同一个类型按位置分开。协议没有类型描述符，不在支持范围内。

**名字只从类型描述符读**（`SwiftTypeIndex.name(ofDescriptorAt:in:)` 先看标志位低五位的种类是不是 16–31）：符号引用指向的也可能是不透明类型（`some View`）的描述符，它在 +8 放的是泛型头，一个参数、一个约束读成偏移就是 64 KiB，在小镜像里读出镜像之外。0.24.0 没有这道检查，查导入类型时可能让宿主崩溃（[第二轮审查](../../../../Roadmaps/2026-10-27-cross-reference-analysis-second-review-findings.md) 第 11 条，`importedTypeQueriesReadNoNameWhereNoTypeDescriptorIs` 在子进程里复现到 SIGBUS）。

**按 key 找类型**：`…Mn` 符号在符号表里逐条比、在导出表里按名字查（不读整个导出表）。找不到符号时——缓存里的内部类型都是这样——只给描述符名字（`+8` 处的 `Name`）与 key 末段相同的类型算 key 再比：key 解开一次取出末段的名字（private 与局部类型取声明名），读不出名字的才退回给每个类型都算。从 C / ObjC 导入、在 Swift 里改了名的类型（`URLSession.ResponseDisposition`、`RunLoop.Mode`、`CFURL`），描述符的名字是 Swift 名，key 拼的却是 C 名（`So31NSURLSessionResponseDispositionV`、`So13NSRunLoopModea`、`So8CFURLRefa`）；C 名记在名字后面的导入信息里——描述符标志位 `HasImportInfo`（第一个字的第 18 位）为真时，名字后面跟着若干以 NUL 结尾、首字母是标签的串，空串结束，`N` 开头的那段是 C 名——两个都比。头一版只比 Swift 名，Foundation 与 AppKit 有 115 个导入类型因此找不到，核对全部类型的测试当场抓到。2026-10-18 之前每个类型都算一遍，一次 demangle 一个，AppKit 的第一次查找在 Debug 构建下要 0.7 秒、SwiftUICore 0.4 秒；现在约 1 毫秒。`typeLookupsCompareSameNamedTypesOnly` 对 Foundation 与 AppKit 的全部类型核对两种查法结果相同，且读不出名字的 key 不到 1%。

**类型预筛**（`imageIndices(referencingSwiftType:among:)`）：定义镜像本身；定义镜像导出了这个类型的符号时（描述符 `…Mn`、元数据访问器 `…Ma`、元数据 `…N` 任何一个），再加上能绑定到它的镜像（按链接关系），类再并上类预筛；名字可能拼出来的类型——标准库的、导入的，每个镜像都可能自己命名——凡是 Swift 镜像都算。**一个符号都没导出的类型（内部类型）只可能被定义镜像引用**：别的镜像要引用它，只能经这几个符号绑定，或者在名字里拼出它，而内部类型在别的模块里拼不出来。2026-10-17 之前没有这条，AppKit 的内部结构体 `NSSmartNamingSuggestion` 一次类型引用查询要扫所有链接 AppKit 的镜像——几乎整个缓存，Debug 构建下要好几分钟（CPU 占满）；现在只扫 AppKit 一个（`typesNoImageExportsAreLookedForInTheirOwnImage`，并对链接 AppKit 的镜像每 64 个抽 1 个确认确实没有引用）。导出了没有，在导出表里按名字查这三个符号（`exportsSymbol(named:fromImageAt:)`）；2026-10-18 之前把整个导出表读成集合留着，SwiftUICore 第一次要 0.1 秒（Debug）、留下 6 MiB（`exportLookupsAgreeWithTheWholeTrie` 对 Foundation 与 AppKit 的全部类型核对两种查法结果相同）。Swift 函数不需要同样处理：缓存里没导出的函数在进程内看不到本地符号，没有 `.symbol` 名字，本来就不会按链接关系去扩大候选。

## 结果怎么留：整表与常驻索引

**`CodeReferenceTable` 是值**，分析器不留，宿主想留多久就留多久，按 `approximateByteCount` 计预算（不含字符串的堆存储；同一次扫描里重复的名字共用一份）。`references` 在每个函数内按指令顺序、函数按地址顺序；`references(to:)` 按 `Key` 取一组，`keys` 列出表里出现过的键。哪个目标归哪个键见 [`CodeReference`](CodeReference.md#引用种类)。大镜像的整表很大（GeoServices 约 121 MiB，全缓存合计约 9 GB），28 个线程同时建整表时峰值约 1.5 GB，分配器之后还留着 1.2 GB 脏页不还。**查调用者用 `references(to:inImageAt:)`**：扫描时只留命中的引用，同样扫完全缓存后常驻约 170 MB（4 线程约 106 MB）。

**要为少数几个镜像常驻、反复查，用 `CodeReferenceIndex`**（`referenceIndex(ofImageAt:)`，2026-10-18 为 RuntimeViewer 的预先准备新增）：

- **存法**：按目标分组存放：选择子、导入名、类名每个只存一份，引用所在的函数与指令存成 32 位偏移（一条 16 字节），从镜像最低的函数起点算起。路线存在每条记录 `flags` 的第 5–7 位。
- **偏移的起点**：通常就是 `__text` 的起点，但主可执行文件的符号表把 `__mh_execute_header`（Mach header 本身）记在 `__text` 下，扫描把 header 连同 load commands 当成 `__text` 之前的一个函数来读。2026-11-20 之前偏移从 `__text` 起点算，那里扫出的引用存不下：Debug 构建触发断言，Release 构建存进截断的偏移、还原出的函数地址差 4 GiB（RuntimeViewer 在 iOS 27 上给 `Preferences` 建索引时撞上）。
- **留什么**：只留查调用者与查类型引用会读的引用，间接调用与落在镜像外的跳转不留。`index.references(to:)` 与 `references(toSwiftType:in:)` 回答的和过滤扫描完全相同，顺序也相同（按指令地址，同一条指令的调用排在它顺带的类型引用前面）。
- **大小**（macOS 27.2，`approximateByteCount`，含名字的堆存储）：AppKit 21 MiB（整表 67 MiB，87.5 万条引用里留 85.6 万条），Foundation 9 MiB（34），SwiftUICore 9 MiB（35），libswiftCore 1 MiB（7）。Debug 构建建 AppKit 的索引约 6 秒。
- **会留住函数表**：给结果起名要用；名字本身还要第一次起名时读，宿主要连这一步也提前，再调 `prepareNames(inImageAt:)`。所以只为要常驻的镜像建索引，不要为跨镜像查询碰到的每个镜像建。
- **不持有分析器**：分析器被换掉后，索引照样能读（镜像位置不变即可），宿主用 `keepFunctionTable(ofImageAt:)` 让新分析器重新留住函数表。
- **进度**：`referenceIndex(ofImageAt:reportingProgress:)` 每扫 2,048 个函数报一次进度，最后报一次全部，回答「停」就不建，返回 `nil`。

## 缓存、内存与生命周期

库里没有全局的按镜像缓存（因此不用 `SharedCache`，理由见 [ReviewAdjudications](../../ReviewAdjudications.md) A62）。`CrossReferenceAnalyzer` 记住宿主让它起过名的镜像的函数表（`functions(inImageAt:)`、`function(containing:)`、`references(madeBy:)`、`disassembly(of:)`，以及符号化落进函数体的那个镜像）；整镜像扫描（`referenceTable(ofImageAt:)`、`references(to:inImageAt:)`、`unnamedFunctionContexts(inImageAt:)`）临时建表、用完即丢；给一批结果起名用 `functions(containing:)`，同样临时建表——查 `init` 的调用者会碰到 2,759 个镜像，逐个记住又是上 GB——早先扫描也记表，扫完一遍 macOS 27.2 缓存后常驻 1.5 GB（`wholeImageScansKeepNoFunctionTable` 钉住）。

分析器还在自己的生命期里留着：扫描碰到的每个镜像的类索引（类与元类按地址，类名读过的记住）与类型索引（描述符与访问器，key 算过的记住），链接关系，以及改名再导出表。它们以缓存里的类与类型的总数为上限（macOS 27.2 有 203,621 个类名），没有单独测过占用；上面那个约 170 MB 的数字是加类与类型引用之前测的。

**放掉内存**：`releaseImageData(exceptForImagesAt:)` 放掉指定镜像以外按镜像留着的一切——函数表连同读过的名字、类索引、类型索引；链接关系与改名再导出表不按镜像，留着。或者换一个分析器。`approximateByteCount(ofImageDataAt:)` 估算一个镜像现在留着多少（核心层 `Scanning/ApproximateSize`）。RuntimeViewer 的会话在缓存外的镜像变化时换分析器；起过名的镜像（预先准备的除外）超过 64 个时，只放掉预先准备之外的。2026-10-18 之前后一种情况也是换分析器，预先读好的名字跟着丢了，下一次查询又得重读。

**附件只能 `unowned` 地持有函数表。** 表强持有附件（导出表名字、ObjC 节范围与方法名、`SwiftMetadataNames`），`approximateByteCount` 把它们算进表里。`SwiftMetadataNames` 原来强持有表，两者互相拉住，宿主释放的函数表一张都没被回收（MachOKitExtensions 2026-12-04 代码库体检第 1 条，`PreparedImageDataTests.releasedFunctionTableIsFreedOnceItsSwiftNamesWereRead`）。

**名字的解开一律是瞬时的**：类型查询碰到的访问器符号与 mangled 名字不进全局的 `NodeCache`，也不进进程级的 demangle 记忆（2026-10-17 审查 B2，`TypeNameRetentionTests`）。例外是没有 `…Mn` 符号的类型算 key、起名时用的 `SymbolicDemangler.demangleContext`：它的结果记在按镜像的 `SharedCache` 里，`releaseImageData(exceptForImagesAt:)` 不管它，由宿主调 `SharedCacheRegistry.shared.evictImagesWithoutLiveOwners()` 回收，与库里其它按镜像的缓存相同（[ReviewAdjudications](../../ReviewAdjudications.md) A78）。

分析器存活期间若有缓存外的镜像被卸载，再读它会读到已释放的内存；极少见，没有防（[ReviewAdjudications](../../ReviewAdjudications.md) A63）。

## 吞吐（macOS 27.2，28 核的 Mac Studio）

| 操作 | 现在（28 核） | 第一批：28 核 / 8 线程 / 4 线程 |
|---|---|---|
| 建分析器（4,114 个镜像：缓存的 4,113 个，加基准程序自己） | 0.06 秒 | 0.02 秒 |
| 每个镜像都建整表 | 3.0 秒（1.26 亿条引用） | 1.6–1.8 / 3.5 / 5.9 秒（1.16 亿条） |
| `init` 的调用者：预筛出 2,759 个镜像再过滤扫描 | 0.05 + 1.8 秒 | 0.05 + 1.5 秒 / — / 6.1 秒 |
| `makeKeyAndOrderFront:` 的调用者：105 个镜像 | 0.06 + 0.33 秒 | 0.06 + 0.26 秒 |

比第一批多出来的是寄存器状态沿着分支走（约 +10–20%）、类引用与 Swift 类型引用（整表约 +45%，只查 selector 或函数时约 +10%）。「现在」一列是在别的会话同时编译、负载较高的机器上交替跑多轮取的最好值。

**读取层与拆层的代价**（2026-11-19，同一台 Ultra，release，`ScanThroughputBenchmarkTests` 三方交替各三轮取最好；提案 [0097](../../../Evolutions/0097-offline-cross-references-and-symbolication.md) 第 1、2 步）：

| 操作 | 拆分前的 `next` | 第 1 步：读取层 | 第 2 步：三层与识别器 |
|---|---|---|---|
| 建分析器 | 0.054 秒 | 0.055 秒 | 0.055 秒 |
| 每个镜像都建整表（1.274 亿条引用） | 2.42 秒 | 2.54 秒 | 2.52 秒 |
| `init` 的调用者：预筛 2,880 个镜像 + 过滤扫描 | 0.038 + 1.663 秒 | 0.038 + 1.667 秒 | 0.039 + 1.698 秒 |
| `makeKeyAndOrderFront:` 的调用者：105 个镜像 | 0.050 + 0.309 秒 | 0.062 + 0.311 秒 | 0.059 + 0.325 秒 |

第 2 步相对第 1 步在 −0.5% 到 +3% 之间；整表多出的约 5% 来自第 1 步——每次读槽、读字符串都经读取层的 existential 调用。拆层第一次量时超过 5%，采样后改掉的几处见提案的决策日志：读槽先做区间排除再查认领表、调用计划不持有数组、只调用角色需要的会话方法、热路径上的类属性去掉运行时独占检查、函数表记下各节免得 ObjC 层再遍历 load command、selector 预筛按块批量读槽。

**文件模式**（2026-11-19，同一台 Ultra，release，`ScanThroughputBenchmarkTests` 加 `CROSS_REFERENCE_BENCHMARK_DYLD_CACHE`，三轮取最好；第 4 步）：

| 操作 | 进程内（第 4 步） | 归档的 macOS 27.2 cache 文件（外置卷） |
|---|---|---|
| 建分析器 | 0.055 秒 | 0.135 秒 |
| 进程里第一次查 `makeKeyAndOrderFront:` / `init` 的调用者 | — | 0.50 / 1.89 秒 |
| 每个镜像都建整表 | 2.48 秒（1.274 亿条；第 5、6 步之后 2.57–2.66 秒、1.292 亿条，多出的是 ivar 引用） | 2.58 秒（1.263 亿条，4,114 个镜像） |
| `init` 的调用者 | 0.033 + 1.713 秒 | 0.042 + 1.74 秒 |
| `makeKeyAndOrderFront:` 的调用者 | 0.057 + 0.326 秒 | 0.110 + 0.335 秒 |

读运行中的 cache 文件与外置卷上的归档一样快。文件模式第一版慢得多（整表 37 秒），差在每读一个槽都经 `FullDyldCache` 重新找 mapping、新建子 cache 对象、重读 slide info，以及读取层是类、每次经 existential 复制都计数——修法见上文「三种构造与文件模式」与提案决策日志。第 4 步对进程内的影响在 ±3% 以内（与第 1 步交替量）。

单线程解码 AppKit 约 187 MiB/s，比 Capstone 快 25–50 倍（RuntimeViewer 提案落地第一步的探针）。库比探针慢一些（4 线程扫完整个缓存，探针 4.1 秒，库 5.9–6.3 秒），多出来的是起名、建 `CodeReference` 与 selector 字符串；过滤扫描也是先建好每条引用再丢弃，按键提前跳过是能做的优化。

**搬家之后**（2026-11-19，同一台 Ultra，Xcode 26.6，release；提案 [0098 move-cross-reference-layers](../../../Evolutions/0098-move-cross-reference-layers.md)）：核心层与 ObjC 层跨包、接口改成 SPI 之后没有变慢，各项比 `next` 快 1% 到 11%（整 cache 建表进程内 2.67 → 2.53 秒、归档 27.2 cache 文件 2.75 → 2.51 秒），引用逐条一致。逐项数字记在 MachOKitExtensions 的 `Documentations/Internal/MachOCodeReferences.md`「吞吐」一节。

**召回补漏的代价**（提案 [0113-cross-reference-recall-gaps](../../../Evolutions/0113-cross-reference-recall-gaps.md)，2026-11-26，Ultra，macOS 27.2，Xcode 27.2，release，`ScanThroughputBenchmarkTests`；基线是三个仓库的 `next`，与候选交替各两轮、取最好，计时期间机器上没有别的构建）：

| 操作 | 基线 | 候选 |
|---|---|---|
| 建分析器 | 0.054 秒 | 0.055 秒 |
| 每个镜像都建整表 | 2.419 秒（129,592,499 条） | 2.464 秒（133,847,503 条） |
| `init` 的调用者（2,880 个镜像） | 0.034 + 1.516 秒（336,063 条） | 0.034 + 1.545 秒（336,075 条） |
| `makeKeyAndOrderFront:` 的调用者（105 个镜像） | 0.059 + 0.292 秒（439 条） | 0.058 + 0.299 秒（442 条） |

整表慢 1.9%、多 425 万条引用（取函数地址为主）；两条调用者查询慢 1.9% 与 2.4%，多出的几条是进程里 cache 外镜像的 selector 引用。都在提案定的 5% 以内。

**键集合不共享存储**（提案 0097 第 7 步）：`ReferenceCollector` 把调用方的键集合拷一份自己的，检查时不经闭包捕获。并发扫描共用一个键集合时，每条引用一次 retain/release 曾让整 cache 的调用者查询慢 15 到 70 倍；`ScanThroughputBenchmarkTests` 的 `callersOf` 一行按共用一个集合量，回归会直接反映在数字上。

## 测试

| 套件（`Tests/CrossReferenceAnalysisTests/`） | 钉住什么 |
|---|---|
| `CrossReferenceAnalyzerTests`（只在 arm64 进程里跑） | 按键过滤与整表一致；整镜像扫描不留函数表，给一批结果起名也不留；预筛只丢掉引用不到主体的镜像：`selectorPrefilterKeepsEverySender` / `importPrefilterKeepsEveryCaller` / `swiftFunctionPrefilterKeepsEveryCaller` 在丢掉的镜像里每 16 个抽 1 个扫描，一处引用也不许有（Debug 构建扫完整个缓存要几分钟，所以抽样）。扫描本身的断言见 [`CodeReference`](CodeReference.md#测试) |
| `FallbackNamingTests` | 导出表给的名字落在导出的地址上（SiriAppIntents）；AppKit 里方法表给的名字与 `-[C sel]` 符号一致（去掉分类名后 99.9% 以上）；SwiftUICore 里从元数据重建的名字与真实的 `…Ma`、`…Mr`、方法符号一致（99% 以上）；Matter 的方法在没有符号时由方法表起名；SiriAppIntents 几乎每个类型的访问器都有名字，重建的名字 demangle 出来是元数据访问器 |
| `PreparedImageDataTests`（每个测试用自己的分析器） | `prepareNames(inImageAt:)` 之后三个来源、类名、类型符号都已读好，给 Foundation 全部函数起的名字与不预读时相同；估算随留着的东西增减，放掉后为零；`releaseImageData(exceptForImagesAt:)` 只留指定镜像（连同读过的名字），其余放掉、之后照样能起名；释放的函数表在读过 Swift 名字之后也被回收；一个线程预读预筛表、另一个线程同时要用，表只建一次；单线程读与并行读导出表结果相同 |
| `CodeReferenceIndexTests` | Foundation 整表的每一个键，索引给出的引用与整表逐条相同、顺序相同，条数等于整表里有键的加上 Swift 类型名；AppKit 里一次查几个键（selector、libswiftCore 的函数、`NSWindow`）与过滤扫描逐条相同；Foundation 里 `URL`、`JSONEncoder`（类，经类对象）与标准库的 `Sa`（名字里拼出来，要解开）从索引查与按类型扫描逐条相同；索引不到整表的一半大；建索引留住函数表；进度从 0 报到函数总数，回答「停」就不建 |
| `FunctionStartOutsideTextTests` | 符号表把函数起点放在 `__text` 起点之下的镜像照常扫描（0097 第 1 步曾因此下溢陷入）；这样的函数里扫出的引用，索引照样存得下：编一个可执行文件，在 `__text` 前的填充区写一条 `bl`，从 `__mh_execute_header` 这个函数里调用，索引与整表逐键相同 |
| `SwiftTypeReferenceTests`（查询部分） | 类型预筛（Foundation 的 `URL` 与 `JSONEncoder`、SwiftUICore 的 `Text`）丢掉的镜像里抽样一处引用也没有——按导入符号预筛时三者都漏；`typeLookupsCompareSameNamedTypesOnly`、`exportLookupsAgreeWithTheWholeTrie`、`typesNoImageExportsAreLookedForInTheirOwnImage`、`importedTypeQueriesReadNoNameWhereNoTypeDescriptorIs`（子进程里拿一页末尾的假描述符核对）；Foundation 与 SwiftData 里，查询保留的名字恰是解开后提到该类型的名字（40 个最常被符号引用的类型；另四个标准库类型，查询退回的正是同一套解开，所以它们只守着符号引用不指错描述符） |
| `RenamedReexportTests` | AppKit 按 `_strlen`、`_CGSMainConnectionID` 调用 `__platform_strlen`、`_SLSMainConnectionID`，CharacterPicker 按 `NSEmojiImageAsset` 引用 CoreText 的类，三者的预筛都留住了它们；别名经伞形框架的那一种（`_xkMDConfigErase`） |
| `TypeNameRetentionTests` | 类型查询解开的访问器符号、mangled 名字与描述符符号都不留在全局 `NodeCache` 与进程级 demangle 记忆里（用每次随机的名字，与并行跑的测试互不干扰） |
| `StandaloneImageTests` | SwiftFixture fixture 经自己的桩调用 libswiftCore，没有一条停在只有名字的导入上；它的路径是加载路径而不是 `@rpath/…`，安装名也能查回它；测试包（`MH_BUNDLE`，没有安装名）的路径等于 `dladdr` 给的；测试包算作主程序的依赖方 |
| `FileModeTests`（0097 第 4 步） | 运行中的 cache 从文件读与进程内读，AppKit、SwiftUICore、Foundation 的整张引用表逐行一致，函数名、ObjC 方法表与 Swift 元数据给的名字、selector 预筛也一致；cache 的每个指针槽（v5 与没有 slide info 的模拟器 cache）解出的与 MachOKit 一致；归档 27.0、27.2 里 `UINSPasteboardWritingItemProvider` 的两个经 GOT 的调用者；iOS 26.3.1 设备 cache 里经 stub island 的发送；现编的独立文件——`-interposable` 的 dylib（self-bind 落到自己的函数、`puts` 是导入名）、Objective-C 可执行文件（`__TEXT` 在 0x100000000 时 rebase 与 objc 桩都解对）、C++ 的 `retab` 之后的异常清理代码。归档卷不在时相应用例跳过 |
| `StandaloneBindSlotTests` | MachOKitExtensions 的 `SlotResolver` 在独立文件上的那条要用本库 SwiftFixture 的测试；其余在它自己的包里 |
| `StandaloneFileReferenceDumpTests` | 按环境变量启用，把一个独立文件（universal 取 arm64e 切片）的全部引用按函数导出成文本，供与反汇编器对照。0097 第 4 步拿它与 IDA 抽样核对过 ControlCenter 26.7 |
| `ReferenceTableDigestTests`、`ScanThroughputBenchmarkTests` | 按环境变量启用的 A/B 套件，库里没有可存的基线：前者是 AppKit、SwiftUICore、Foundation 的整表摘要，在基线检出上生成、在候选上比对，也能整表导出逐行比较；后者是上面「吞吐」那几张表，release 下跑。用法写在各自的文档注释里 |

SwiftSectionKit 的 `ReferencesRequestSwiftTypeTests` 测 `refs --type`：三种符号写法与 mangling 结果相同、cache 里没导出的类型要给镜像、独立文件里去掉符号的类型逐个文件找。

## 相关文档

- [CrossReferenceAnalysis.md](../CrossReferenceAnalysis.md)：所属模块的总结，各层与识别器。
- [`CodeReference`](CodeReference.md)：扫描认出什么、怎么认。
- [`AddressSymbolication`](AddressSymbolication.md)、[`FunctionDisassembly`](../AnnotatedDisassembly/FunctionDisassembly.md)：符号化与注解反汇编。
- 提案 [0072-cross-reference-analysis](../../../Evolutions/0072-cross-reference-analysis.md)、[0097-offline-cross-references-and-symbolication](../../../Evolutions/0097-offline-cross-references-and-symbolication.md)；RuntimeViewer 的 [0056-cross-references](https://github.com/MxIris-Reverse-Engineering/RuntimeViewer/blob/next/Documentations/Evolutions/0056-cross-references.md)。
- MachOKitExtensions 的 [MachOCodeReferences.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/MachOCodeReferences.md)（镜像集、函数表、读取层）。
