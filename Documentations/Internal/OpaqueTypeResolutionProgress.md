# 不透明类型解析进度看板

- **最后更新**：2026-12-23
- **一句话现状**：编译器把 `some` 类型写进二进制的三种写法（指向描述符的指针、要执行的 accessor thunk、按名字引用别的镜像的描述符）离线都能读了。宿主（macOS 27.2）上对每个链接 SwiftUI 的二进制普查：第三方 app 与扩展的 kind-9 占位从 1051 处降到 2 处（一处是 app 内嵌框架的搜索路径，一处是一个 thunk 里两次调用剥了名的检查函数、三支嵌套的版本检查），cache 框架从 231 处降到 1 处，系统 app 是 2 处；cache 与系统那 3 处都是检查函数被剥了名的版本检查，系统 app 原来的 0 处是把满足支印成了不带条件的 `typealias`——第 9 批建模了第三方 app 里在运行时拼类型的 thunk（函数类型、元组、关联类型、ObjC 类、剥了符号的 helper 副本），已随 0.29.0 发出；按名引用只剩方法签名里成员符号的原样打印。进程内（RuntimeViewer）自第 10 批起也走同一个读取器，实测的六个框架占位清零，全系统没有普查过。macOS 27 的 `arm64e_x1` cache 现在 MachOKit 已能打开（magic `dyld_v1arm64ex1`），但还没在它上面复测过，下面样本表与待办表里「打不开」那两行是 2026-09 的状态。
- **这份文档是什么**：一张活的看板，每批落地时更新「批次」「样本」「待办」三张表；原理讲解看 [AccessorThunkResolutionExplained.md](AccessorThunkResolutionExplained.md)，每批为什么这样做看各自的提案。

## 三种写法，各自的状态

| 编译器的写法 | 什么时候出现 | 现在怎么读 | 状态 |
|---|---|---|---|
| 指向 opaque 描述符的指针（symbolic reference） | 绝大多数 witness 与字段 | 读描述符里的 underlying type，代入泛型实参，嵌套展开 | 0028 之前就有，稳定 |
| kind-9 accessor 引用：一段要执行的 thunk | `if #available` 两支返回不同类型（SE-0360）、`~Copyable` 字段 | 反汇编，符号求值（寄存器里装类型表达式），跟进本镜像内没名字的被调函数（没动过栈指针的 outlined helper 整份采纳），跨镜像调用经 bind 名 / rebase 地址 / 跳板认到底，`swift_getOpaqueTypeMetadata2` 选出的 opaque 类型也认；在运行时拼出的函数类型、元组、关联类型、ObjC 类与 bind 来的 metadata 符号逐类建模 | 第 1–6 批、第 8、9 批，见下表 |
| 按名字引用别的镜像的描述符（GOT bind） | 独立文件里的 witness 用到别的框架的 `some` 结果 | 重新 mangle 出描述符符号，按搜索路径定位镜像（直接依赖加它们 re-export 的库），在那个镜像里展开 | 第 7 批；跟随 re-export 是第 8 批 |

兜底原则贯穿三条路：认不出就留占位，绝不给一个真实但错误的类型——kind-9 留 `accessor function at N`，按名引用剩余的 2026-09-18 起拼成 textual interface 的 `@_opaqueReturnTypeOf("$s…", n) __<实参>`（合法 Swift；之前是 demangler 的 `<<opaque return type of …>>`，见 [OpaqueReturnTypeResolution.md](OpaqueReturnTypeResolution.md) §1.5）。

## 样本实测

口径：`swift-section dump` / `interface` 输出里 `accessor function at`（kind-9 未读）与 `opaque return type of`（按名引用剩余；2026-09-18 起这类行拼成 `@_opaqueReturnTypeOf(`，再数就数它）的行数。没有另注的行用第 7 批的 release 二进制测于 2026-09-13；ControlCenter、outlined 探针与 WidgetKit 三行用第 8 批功能分支的 release 二进制测于 2026-12-08（JHs-Mac-Studio-Ultra，macOS 27.2），对照的是同日 `next` 的 release 二进制；三行普查与 runtime-built 探针用第 9 批功能分支的 release 二进制测于 2026-12-09（同一台机器），对照的是第 9 批开工时的基线（`next` 加 MachOKitExtensions 3.7.1）。

| 样本 | kind-9 未读 | 按名引用剩余 | 备注 |
|---|---|---|---|
| macOS 14.7 / 15.0 / 15.5 cache，SwiftUI（+ SwiftUICore） | 0 | 0 | 这些构建里没有 SE-0360 thunk，分支注释 0 条 |
| macOS 26.0 / 26.3 / 26.6 cache，SwiftUI + SwiftUICore | 0 | 0 | SwiftUI 各 15 / 17 / 17 条分支注释 |
| macOS 26.6.2 宿主 cache，SwiftUI + SwiftUICore | 0 | 0 | oracle 测试在它上面跑 |
| iOS 26.3.1 设备 cache（arm64e），SwiftUI + SwiftUICore | 0 | 0 | 第 6 批之前 7 / 2 未读、0 条注释 |
| iOS 27 模拟器 cache（24A434、24A5380i），SwiftUI + SwiftUICore | 0 | 6 行方法签名 | 第 4 批起模拟器也进 cache |
| iOS 26.5 模拟器独立文件，SwiftUI dump / interface | 0 | 6 行方法签名 | 第 7 批之前 dump 215 行、interface 189 条 witness 印错 |
| iOS 26.5 模拟器独立文件，SwiftUICore | 0 | 0 | |
| iOS 18.5 模拟器独立文件，SwiftUI | 0 | 6 行方法签名 | |
| 现场编译的三个 fixture（跨镜像 bind、合并 accessor、跨镜像 opaque 引用） | 0 | 0 | 每台机器都能跑 |
| macOS 27.2 ControlCenter（app，arm64e slice），interface | 0 | 只数了 `onChange` 一类：0 | 第 8 批之前 5 行 / 7 处占位（一个 thunk 在同一行的 `Pack{…}` 里出现 3 次）、1 组分支注释，现在 6 组；`onChange` 的未展开引用 15 行 → 0 |
| 现场编译的 outlined 探针（只链接 SwiftUI 的 dylib，`-Osize` 与 `-O` 各一份） | 0 | 未数 | 第 8 批之前两份构建的两个 `Body`（`.task` 一个、`if #available` 选 opaque 类型一个）都是占位、没有分支注释，现在都读出并各带一组注释；每台 macOS 27 机器都能跑 |
| iOS 26.5 模拟器独立文件，WidgetKit dump / interface | 未数 | 第 8 批改动的那 14 行：0 | 第 8 批之前 dump、interface 各 7 行 `typealias Body` 带着 1–12 个未展开的 `@_opaqueReturnTypeOf`（描述符在 SwiftUICore，WidgetKit 只链接 SwiftUI），现在都换成具体类型；这是渲染 A/B 里唯一有差异的样本 |
| 普查：`/Applications` 里链接 SwiftUI 的第三方 app 与扩展（133 个），interface | 2 | 未数 | 第 9 批之前 1051 处（44 个二进制、793 个不同 thunk）；剩下的 2 处：TestFlight 1142412（一个 thunk 里两次调用剥了名的检查函数，先查 macOS 26、满足支里再查 macOS 13，三支嵌套，按首要原则不认），与 Telegram 内嵌的 `SharedCore.framework`，给 `--dependency-search-path` 能读出 |
| 普查：系统 app 与扩展（114 个），interface | 2 | 未数 | 第 9 批之前 0；中途一度 23（14 个 widget 扩展，回退支 `fmov x0, d0` 读不出、整个 thunk 留占位），补上 `fmov` 后回到 0。剩下的 2 处是 Photos 的两个 thunk：检查函数被剥了名、四个参数分散在 helper 与 thunk 两边，版本检查认不出，原来那 0 处是把满足支印成了不带条件的 `typealias`，现在留占位 |
| 普查：宿主 cache 里链接 SwiftUI 的 270 个框架，interface | 1 | 未数 | 第 9 批之前 231 处（44 个镜像、49 个不同 thunk；ImagePlaygroundInternal 一个 thunk 重复 117 次）：opaque 描述符或常量 metadata 在 SwiftUI 等别的镜像、`fmov` 搬运。剩下的 1 处是 AgenticFeedbackUI 的 `5607908324`，检查函数被剥了名，同上一行 |
| 现场编译的 runtime-built 探针（`-O`、macOS 15 目标的 dylib，带符号与 `strip -x` 两份） | 0 | 0 | 第 9 批之前带符号的一份 6 / 13 个字段读出，剥了符号的 0 个；现在两份全部读出，非泛型字段与 runtime 的答案一致；每台 macOS 27 机器都能跑 |
| **macOS 27.0 cache（`dyld_shared_cache_arm64e_x1`）** | **打不开** | — | magic `dyld_v1arm64ex1`，MachOKit 不认，见待办 |

剩下的 6 行方法签名是 `ButtonStyleContent` 几个方法的参数类型提到了另一个函数的 opaque 返回类型，属于成员符号的原样打印，不经类型展开，不算未解。

## 批次

| # | 提案 | 做了什么 | 关键数字 | 状态 |
|---|---|---|---|---|
| 1 | [0028](../Evolutions/0028-offline-opaque-accessor-thunk-resolution.md) | 反汇编 thunk，按形状认版本检查与 `csel` / `cbz` 两种选择 | SwiftUI 裸地址 17 → 5 | 已合并 `next` |
| 2 | 0028 收尾 | 读不出的引用不再吞掉整棵树；两支进模型与输出注释；进程内路径 | 进程内 5 / 17 | 已合并 `next` |
| 3 | [0029](../Evolutions/0029-thunk-type-construction-evaluation.md) | 符号求值器替代形状匹配；字段记录接入 | SwiftUI 17 → 0，dump 6 → 0 | 已合并 `next` |
| 4 | [0030](../Evolutions/0030-standalone-file-thunk-resolution.md) | 回退收紧；跨镜像 bind 经依赖镜像；system root 搜索路径与推断；CLI `--dependency-search-path`；带符号的专用 accessor；修导出表偏移与 `__swift5_types` bind 记录 | iOS 26.5 模拟器 SwiftUI 5 → 0，SwiftUICore 4 → 2 | 已合并 `next`（2026-09-14） |
| 5 | [0031](../Evolutions/0031-merged-accessor-inline-evaluation.md) | 求值器跟进本镜像内没名字的被调函数；`blr`；bind 槽当函数引用 | SwiftUICore 两边 2 → 0 | 已合并 `next`（2026-09-14） |
| 6 | [0032](../Evolutions/0032-cache-stub-islands-and-unmodelled-instructions.md) | 设备 cache 的跳板不管在哪都认；不认识的条件跳转放弃（`brk` 落点例外）、不认识的指令作废寄存器、PAC 保值 | iOS 设备 cache 7 / 2 → 0 | 已合并 `next`（2026-09-14） |
| 7 | [0033](../Evolutions/0033-by-name-opaque-reference-expansion.md) | 跨镜像 bind 的描述符重新 mangle、定位镜像、在那个镜像里展开；顺带消掉 interface 把 conformer 印成 witness 的错误 | iOS 26.5 SwiftUI dump 215 → 6，interface 189 条 witness 改对 | 已合并 `next`（2026-09-14） |
| 8 | [outlined-accessor-thunks](../Evolutions/0119-outlined-accessor-thunks.md) | 认出 outlined helper 里的版本检查；跟进没动过栈指针的被调函数时整份采纳它的效果；建模 `swift_getOpaqueTypeMetadata2` 选出的 opaque 类型分支与 SIMD 寄存器的 `q` / `d` 读写；依赖查找跟随 re-export（MachOKitExtensions 新增 `DependencyTraversal.directAndReexported`） | ControlCenter 占位 5 行 / 7 处 → 0、分支注释 1 → 6 组；iOS 26.5 WidgetKit 未展开的按名引用 14 行 → 0；其余 82 对 A/B 输出逐字节不变 | 已合并 `next`（MachOKitExtensions 3.7.0） |
| 9 | [runtime-built-thunk-types](../Evolutions/0120-runtime-built-thunk-types.md) | 第三方 app 里在运行时拼类型的 thunk：剥了符号的 mangled-name 副本按形状认；bind 来的数据符号（`$sytN + 8`）；函数类型的四类入口（含 `movk` 拼 flags、Extended 回部署、global actor 垫片）；关联类型（含从协议描述符认出剥了符号的描述符）；元组；ObjC 类；同一 helper 带不同参数重入、深度 4；拆开的版本检查、在调用处按寄存器值认出的版本检查与转跳 thunk；`fmov`；cache 里别的镜像的 opaque 描述符与常量 metadata；有版本检查而一支读不出时整个留占位，没认出版本检查而两遍读出不同类型时也整个留占位（noncopyable 字段给旧 runtime 的替身那支除外） | 第三方 1051 → 2、cache 231 → 1、系统 0 → 2（第三方剩 Telegram 的 app 内嵌框架与 TestFlight 的三支嵌套检查；后两项都是检查函数被剥了名的版本检查）；依赖 MachOKitExtensions 3.7.1（lazy bind）与 3.7.2（rebase opcode） | 已合并 `next`，随 0.29.0 发出 |
| 10 | [in-process-accessor-thunks-from-file](../Evolutions/0123-in-process-accessor-thunks-from-file.md) | 进程内的引用换算到镜像的磁盘文件里，用离线读法读：泛型 conformer、另一支、字段记录；runtime 答得出的仍以它为准 | 进程内 SwiftUI 占位 13 → 0，AppleMediaServicesUIKitInternal 2 → 0，ImagePlaygroundInternal 3 → 0，`_RealityKit_SwiftUI` 1 → 0 | 已合并 `next`；依赖 MachOKit 0.55.107 |

第 4–7 批于 2026-09-14 按顺序合进 `next`（合并提交 `90541b34` / `3936e64a` / `c385f942` / `66ef730a`），提案编号 0030–0033，分支已删。

## 待办与已知限制

按重要性排。「归属」写谁的改动。

| 优先级 | 事项 | 归属 | 备注 |
|---|---|---|---|
| 高 | macOS 27.0 cache 打不开：magic `dyld_v1arm64ex1`（新架构串 `arm64ex1`，无空格填充），header mapping 偏移 0x228 → 0x238 | MachOKit（兄弟仓库）`DyldCacheHeader._cpuType` / `_cpuSubType` 查表 | 加 magic 之后 subcache、镜像表、slide info 有没有新格式要试了才知道；文件名 `_x1` 后缀也让 `DependencySearchPath.isMainCacheFileName` 不认 |
| 高 | x86_64 不支持 | `SwiftThunkAnalysis` 解码器只有 ARM64 | Intel 二进制的 thunk 全部占位 |
| 已修 | 依赖镜像找不到时，interface 把未展开的按名引用节点印成 conformer 自己 | `SwiftPrinting` 的 `printOpaqueType` | 提案 0034 改为委托上游 printer（印 `<<opaque return type of …>>`）；2026-09-18 起两条路都拼成 `@_opaqueReturnTypeOf("$s…", n) __<实参>`，interface 因此可编译 |
| 中 | zippered 构建的 8 参数版本检查（`__isPlatformOrVariantPlatformVersionAtLeast`）认不出 | `AccessorThunkAnalyzer` 的四立即数形状识别 | 后果是把一支当唯一答案、丢掉分支注释，不是错类型；没有样本，纯预防 |
| 中 | app 内嵌的框架（`Contents/Frameworks` 经 `@rpath`）不在默认搜索路径里 | `MachOThunkEnvironment.defaultSearchPaths(for:)` | 第三方普查剩下的 2 处之一（Telegram 的 `SharedCore.framework`；另一处是 TestFlight 的三支嵌套版本检查）；可以让默认搜索路径加上 app 包自己的 `Frameworks` 目录 |
| 中 | 检查函数被剥了名、四个参数又分散在 helper 与 thunk 两边的版本检查认不出 | `AccessorThunkAnalyzer` | 在调用处按寄存器值认只对已认出名字的检查函数做，无名的不猜，整个 thunk 留占位。系统普查的 2 处（Photos `257468`、`258468`）与 cache 普查的 1 处（AgenticFeedbackUI `5607908324`）都是它；可以按函数体的形状认出被剥了名的检查函数 |
| 已修 | `dataSymbol(at:)` 对 cache 里别的镜像的地址只经 `CacheImageLocator`（只看 `__TEXT`），落在别的镜像 `__DATA` 里的 ObjC 类、`…N` metadata 找不到镜像 | `MachOThunkEnvironment` | 第 9 批：改经 `foreignCacheImage(holding:)` 按 segment 找，noncopyable 字段的门要靠它认出别的镜像里的 `$sytN` |
| 低 | 可微函数类型、带参数包的函数类型、扩展 flags 里的 inverted protocols、SE-0451 raw identifier 的元组标签与关联类型名 | 求值器 / `ThunkFunctionTypeDecoding` | 答 `nil` 留占位；普查里没有样本 |
| 低 | 一个 `Body` 里有多处带条件的引用时，分支注释多出一行与「… or later:」相同的「always:」 | 渲染层（把几处引用的分支组合成一组注释的那一步） | 与 thunk 的读取无关，读起来像矛盾（Codepoint、Rex、Ghostty） |
| 已修 | 被跟进的函数在栈上建实参缓冲区时读不出（写回式 `stp` / `ldp` 让栈模型作废） | 求值器 | 第 9 批：序言里往栈上的前序写回按位移挪栈指针、保留栈内容（Paste 的 Extended 回部署 helper）；后序写回与基址不在栈上的仍作废 |
| 低 | 开栈帧的 outlined helper 设的寄存器与栈槽不采纳 | 求值器 | 照旧按 AAPCS 处理；第 9 批普查的 517 个二进制里没有这种形状 |
| 已修 | opaque 类型分支的描述符地址落在 cache 里另一个镜像时不跟 | `MachOThunkEnvironment` | 第 9 批：按那个镜像的导出名读（cache 普查 49 个 thunk 都有导出名）；常量 metadata 同样按持有它的镜像命名 |
| 低 | 只剩 metadata record 可读时，class 类型的 metadata 实参不命名（`MetadataNaming` 读 record 只认 struct / enum / optional） | 求值器命名层 | 有符号（本镜像的 `…CN`）或导出名（cache 里别的镜像，第 9 批）时 class 也能命名 |
| 已修 | 进程内路径拒绝泛型 conformer、class conformer 没接，也没有分支注释与字段 | `SwiftDeclarationRendering`、`SwiftThunkAnalysis` | 第 10 批：去镜像的磁盘文件里用离线读法读。以前写着「离线路径已覆盖这些」，而 RuntimeViewer 默认只走进程内，那边一直是占位 |
| 中 | 离线读法漏写别的镜像里私有类型的标识 | 未定 | SwiftUI 的 13 条泛型 conformer 里有 9 条，离线印 `SwiftUI.StaticSourceWriter`，进程内带着 `in _C74F…`；原因没查 |
| 低 | 关联类型没化简到底 | `ThunkTypeNodeBuilder`、`OpaqueTypeRewriter` | GameControllerSettingsUI 有一条停在 `PickerOption<…>.PickerContent._IdentifiedView`，runtime 能再化简一步。参数只遵循一个协议时，编译器写成员不带协议名（`7ElementQz`），thunk 里拼出的成员（`associatedTypeNode`）也不带，`projectedAssociatedTypeWitness` 不查这种；离线展开之后也不再回头看里层刚变具体的成员 |
| 低 | 模拟器里的第三方 app 推断不到运行时的 cache，要靠 `--dependency-search-path` | CLI / 宿主 | 宿主（RuntimeViewer）知道设备对应的运行时，可以自己传 |
| 记录 | `_swift_runtimeSupportsNoncopyableTypes` 的 GOT 槽在 cache 文件里是 0，标志判定不了 | `AccessorThunkAnalyzer` | 第 9 批起两遍各读出一个类型时，认出「什么都不调、直接答 `$sytN + 8`」那支是给旧 runtime 的替身、取另一支（以前靠「条件为假先跑」碰巧拿到支持那一支）；改成读 cache 的 patch table 才能真正判定，不值得 |
| 记录 | `CacheImageResolver.image(containing:)` 按「最大不超过的加载地址」归属，会把镜像间区域归给前一个镜像 | `SwiftThunkAnalysis` | 无害，索引落空后走跳板识别 |
| 已否决 | 换成完整的模拟执行（Unicorn 或自写解释器） | — | 用户决定保留符号求值继续打补丁，见第 6 批提案的决策日志 |

## 怎么复测

- **单元与集成**：`swift test --filter '^SwiftThunkAnalysisTests\.'`（含宿主 cache 门控、模拟器门控、归档 iOS cache 门控的套件；第 8 批的 `OutlinedAccessorThunkFixtureTests` 现编 `-Osize` / `-O` 两份探针，`ControlCenterOutlinedThunkTests` 只在 ControlCenter 的 arm64e `LC_UUID` 对得上时跑）；`swift test --filter '^SwiftInterfaceTests\.OutlinedAccessorThunkInterfaceTests'`；`swift test --filter '^SwiftInterfaceTests\.CrossImageOpaqueReferenceTests'`；第 9 批的 `RuntimeBuiltThunkFixtureTests` 现编带符号与剥了符号两份探针，`ThirdPartyAppThunkSampleTests`、`CacheFrameworkThunkSampleTests` 按文件路径与 `LC_UUID` 门控、对不上就跳过；最重要的是 `ConstructedThunkOracleTests`，它要求宿主 cache 上每条 kind-9 witness 的离线读法逐字等于 runtime 执行 thunk 的答案，换 macOS 就自动重验。
- **输出计数**：release 构建后对一份二进制跑 `swift-section dump`，数 `accessor function at` 与 `@_opaqueReturnTypeOf(`（2026-09-18 前是 `opaque return type of`）的行数；cache 文件用 `--dyld-shared-cache <cache> -n SwiftUI`，宿主 cache 用 `--uses-system-dyld-shared-cache -p <镜像路径>`，模拟器独立文件直接给路径（iOS 18.5 是 fat，加 `-a arm64`）。归档 cache 在 `/Volumes/DyldSharedCaches/<平台>/<版本>/`。
- **普查**：`Scripts/AccessorThunkSurvey/survey.py --corpus third-party --corpus system --corpus cache --cli <release swift-section> --output-directory <目录>` 对宿主上每个链接 SwiftUI 的二进制跑 `interface` 并按二进制计数，加 `--compare <上一次的目录>` 逐行对比；出现「读出变占位」（`regressed`）或「换了类型」（`retyped`）时退出码 1。用法见脚本目录的 README，28 核的 Ultra 上全跑约半小时。
- **回归口径**：改动只应让目标样本的目标行变化，其余输出逐字节一致；每批的任务报告里都有这张 diff 表。

## 相关文档

- 原理讲解：[AccessorThunkResolutionExplained.md](AccessorThunkResolutionExplained.md)
- 演进账本里的各节：[ProjectEvolutionLog.md](ProjectEvolutionLog.md)
- 任务报告：[09-11 首批](TaskReports/2026-09-11-offline-accessor-thunk-resolution.md)、[09-11 收尾](TaskReports/2026-09-11-accessor-thunk-resolution-follow-up.md)、[09-12 求值器](TaskReports/2026-09-12-thunk-type-construction-evaluation.md)、[09-13 独立文件](TaskReports/2026-09-13-standalone-file-thunk-resolution.md)、[09-13 合并 accessor](TaskReports/2026-09-13-merged-accessor-inline-evaluation.md)、[09-13 stub island](TaskReports/2026-09-13-cache-stub-islands.md)、[09-13 按名引用](TaskReports/2026-09-13-by-name-opaque-reference-expansion.md)
- 第 8 批的每一步实测：提案 [outlined-accessor-thunks](../Evolutions/0119-outlined-accessor-thunks.md) 的落地步骤
- 第 9 批的每一步实测（普查数字、样本判读、retyped 逐条核对）：提案 [runtime-built-thunk-types](../Evolutions/0120-runtime-built-thunk-types.md) 的落地步骤与决策日志
