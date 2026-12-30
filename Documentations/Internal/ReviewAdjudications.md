# Review 已裁决清单

判定为「不修」或「误报」的 code-review 发现，连同结论、理由与复审条件，集中登记在这里。

**使用规则**：每轮 code review 开始前先对照此表；已裁决且理由仍成立的发现直接跳过，不再重走「复现 / 基线对比 / 值不值得修 / 既往修复」四问。若新证据（profiling 数据、上游变更、新的触发路径）推翻了当初的理由，更新对应条目并重新裁决。

各轮 review 的原始发现清单在 [`Roadmaps/*-review-findings.md`](../../Roadmaps/)；本表只收录其中作出「不修 / 误报」终审的条目。

---

## A1 — 上游 `mangleAsString(some DemanglingNode)` 经 materialize 桥接（`ABIKey.make` 路径）

- **裁决**：不修（2026-08-03）。
- **发现**：store-backed 节点（`NodeReference`）remangle 时，上游泛型重载的实现是 `mangleAsString(node.materializedNode)`（swift-demangling `RemangleInterface.swift:49`，0.5.0 与 `feature/node-store` tip `5cc30c9` 均如此；**0.5.1 复核仍然保持，且上游维护者确认按设计不改**——文档注释明言 Remangler 不是只读消费者、桥接成本瞬态且不影响 store 驻留内存目标）——每次调用把子树 materialize 成一棵瞬态 `Node` 类树后再走具体 `Node` 版 Remangler。`ABIKey.make(for: some DemanglingNode)` 是本仓库的主要受影响调用点。
- **复现 / 是否误报**：属实，非误报。已直接核对上游两个版本的源码。
- **与 main 基线对比**：非本仓库引入。main（0.4.x `Node` 线）传具体 `Node`，重载解析命中具体版本，零 materialize；仅 node-store migration 线的 store-backed 路径受影响。上游侧这是记录在案的设计取舍——Remangler 遍历中要构造临时辅助节点（unspecialized nominals、SIL box 布局包装），不是只读消费者，故运行在 class 表示上（上游 `RemangleInterface.swift` 文档注释原文）。
- **为什么不修**：
  1. 成本是每 key **恰好一次**的瞬态 O(subtree) 类树构造，用完即弃，不进常驻内存；remangle 输出本来就是新 `String`，store 的驻留内存目标不受影响。本仓库侧无重复 materialize 可省。
  2. 根治在上游：把约 6200 行的 Remangler 泛型化到 `DemanglingNode`（需引入 overlay 节点表示"新脊柱挂旧子树"的两簇合成点，并把替换表的身份 hash / 深比较异构化）。上游已把它列为既定方向——`materializedNode` 的文档注释原话是 *"remangling until the `Remangler` is genericized"*——且所需基础设施（跨表示 `structurallyEquals` / 一致的 `structuralHash`、`printCacheIdentity` 身份抽象、printer 泛型化先例）在 `feature/node-store` 分支均已就绪。
  3. 下游任何 workaround（如自写泛型 remangler、绕过 `ABIKey` 的 remangle 身份）都比等上游代价大。
- **既往修复**：无。上游有意设计，非回归。
- **代码锚点**：`Sources/Output/SwiftDiffing/ABIKey.swift` `make(for:)` 调用点注释（"Adjudicated — not worth fixing"）。
- **复审条件**：① 上游发布泛型化的 Remangler 后，删调用点注释即可直接受益，本条目关闭；② profiling 显示批量建 key 时 materialize 占总耗时比例可观（当前仅为推断成本，无测量数据）——届时正确动作是推动上游泛型化，而非下游绕路。
- **关联上游事项**（非本表裁决，仅备查）：`structuralHash` 分配一条见 A2。~~同轮核对的 `NodeReference` 缺 async `print(using:)` 一条属上游补齐范畴~~——**已闭环（2026-08-03）**：上游 `f913742` 把 print 便利方法整体迁到 `DemanglingNode` 协议扩展并补 async 变体，发布为 **0.5.1**，对 `NodeReference` 直接可用；本仓库依赖已升 `from: "0.5.1"`，`indexExtensions` 的 `await` 已恢复。

---

## A2 — 上游 `NodeReference.structuralHash` 每文本节点分配一个瞬态 `String`

- **裁决**：下游不修、不 workaround（2026-08-03）。~~上游按 enhancement 提 issue~~——**追记（2026-08-03）**：上游维护者已说明按设计不改（单一编码源 `nodeContents` 共享 `Node.Contents`，一致性由构造保证，是两轮事故换来的设计；`0.5.1` 保持现状），不再提 issue。仅当下条复审条件 ① 的 profiling 证据出现时重议。
- **发现**：`NodeReference.structuralHash` → `structuralDigest()` 对每个文本节点经 `nodeContents` 构造一个瞬态 `String`（`store.text(offset:length:)` → `String(decoding:)`，upstream `NodeReference.swift:169` / `NodeStore.swift:97`）。且 digest 的 memo（`digestByIndex`）是每次调用局部的——字典每次插入 / 查找 / 扩容重哈希都会重走子树。
- **复现 / 是否误报**：属实，非误报。0.5.0 与 `feature/node-store` tip（`5cc30c9`）均已核对源码。
- **与 main 基线对比**：非本仓库引入，是上游 store 表示的实现特性。本仓库 main（`Node` 线）不受影响——`Node.text` 本就驻留，hash 现有 `String` 零分配。
- **既往修复（这是不是刻意设计）**：修过两轮，现状是刻意设计的**一部分**——
  1. 出生（upstream `26db7a4`，Stage 5）：手写 discriminator 编码，且 `String` 分配从出生就在；手写编码与 `Node.hash(into:)` 不一致 → 跨表示字典查找永远落空的 bug。
  2. 编码统一修复：引入 `nodeContents` 共享 `Node.Contents` 编码源，一致性由构造保证（上游 `nodeContents` 注释记录了该事故）。
  3. 性能修复（upstream `69fdbd3`）：路径放大 615,165× → memoized digest，刻意保留共享编码，跨表示一致由测试钉住。
  结论：「单一编码源」是设计且理由仍成立；「每文本节点分配 String」只是该设计当前实现的副作用，二者可分离。
- **为什么下游不动作**：暴露面真实——`structuralHash` 支撑 `TypeName` / `ProtocolName` / `ExtensionName` 的 `Hashable` 与 `MachOSymbols.StructuralNodeReferenceKey`，都在索引字典路径上；但这些子树是名字链（几个到二十来个节点），每次操作只是少量小 `String` 的瞬态垃圾，且无 profiling 证据表明是热点。
- **上游修法（issue 内容）**：两侧已汇合到唯一漏斗 `seededDigestHasher(kind:contents:childCount:)`；把漏斗改成字节级——`Node` 侧以驻留 `String` 的 `utf8` view 进 hasher（零分配），`NodeReference` 侧以 store 字节表切片直接进 hasher（零分配），discriminator 单处定义，跨表示一致性由既有测试继续钉住。哈希值会变，但 `Hasher` 本就 per-process 播种，无持久化契约。
- **代码锚点**：无单一调用点，不加代码注释，以本条目为准。
- **复审条件**：① profiling 显示索引热路径上该 `String` 构造占比可观 → 升级为催上游或直接贡献 PR；② 上游修复发布并重新 pin 后，本条目关闭。

---

## A3 — 接口打印器每成员 materialize 一棵树（`SwiftDeclarationPrinter` 7 处）

- **裁决**：暂不修（2026-08-03，数据裁决）。
- **发现**：`SwiftDeclarationPrinter.swift:454/464/474/277` 与 `+Members.swift:42/65/108` 在打印每个成员 / 字段 / 扩展 where 子句时把 `NodeReference` materialize 成 `Node` 类树再交给 `TypeNodePrinter` / `FunctionNodePrinter` 等（2026-07-31 审查四.6，估算 SwiftUI 规模 ~10⁵ 次瞬态建树）。
- **复现 / 是否误报**：机制属实，但**量级测出来不值得**：fixture（SymbolTestsCore）全量 interface 导出，打印墙钟 2768.8 ms，materialize 合计 32.6 ms / 1313 次（单次 ~25 μs），占 **1.18%**。测量方式：7 处临时包计时器（临时代码与临时测试已删，数据落档于此与任务报告）。
- **与 main 基线对比**：main 的成员节点本就是类树（`NodeCache` 常驻），零 materialize 但常驻内存只涨不落——正是迁移要治的病。本条是迁移代价的一部分，且是瞬态代价。
- **为什么不修**：根治需把 `NodePrintable` 五协议栈（`NodePrintables/` + `NodePrinter/`，约 1700 行）泛型化到 `DemanglingNode`，其中 3 处**构造**节点的逻辑（`Variable/Function/SubscriptNodePrinter` 的 `.static` 包装、`SubscriptNodePrinter` 与 `FunctionTypeNodePrintable` 的 labelList 合成）纯引用无法表达，需局部重设计；print cache 的 `ObjectIdentifier` 键也要按表示异构化。~1% 的收益撑不起这个投入与回归风险。
- **既往修复**：无既往修复；`TypedDumper`（dump 路径）保留独立实现是记录在案的设计（AGENTS.md）。
- **代码锚点**：不加代码注释（7 处太散），以本条目为准。
- **复审条件**：① 大镜像（SwiftUI 级）剖析显示 materialize 占比显著高于 fixture 的 1.18%；② 上游 Remangler / 打印基础设施泛型化（A1 复审条件 ①）落地后，节点合成问题若有上游方案可顺路重开。

---

## A4 — `MachOImage` 符号名裸指针在镜像卸载后悬垂（PR #103 review M2）

- **裁决**：不修（2026-08-09，实验裁决——触发面在 Darwin 上结构性不可达）。
- **发现**：`SymbolTable.withNameBytes(atRow:)` 对 mapped 行直接读 `mappedStringTableBase`（镜像 LINKEDIT 字符串表的裸指针），而 `SharedCache` 以镜像基址为键——推理链是 `dlopen → prepare → dlclose → 同址再 dlopen 另一 dylib` 后旧 `Storage` 被继续命中，材料化读到重映射内存（乱名或 SIGSEGV）。review 自记「mechanism confirmed by reading; end-to-end trigger not reproduced」。
- **复现 / 是否误报**：机制读码属实，但**端到端触发被实验推翻**（2026-08-09，macOS 26 / Darwin 25.6.0 实测）：
  1. 含 Swift 内容的镜像（无论有没有 class，连仅含 `public func` + `struct` 的 dylib 都算）被 dyld 标记 never-unload——`dlclose` 后镜像仍在 `_dyld_image_count` 枚举中，永不 unmap。被本库索引的镜像必有 Swift 元数据（否则无从索引），全部落在这一类。
  2. 唯一实测能真正 unmap 的形状是纯 C dylib（无 ObjC/Swift 内容）——但 mapped 行只为通过 `nameBytesHaveSwiftManglingPrefix` 的名字铸造，纯 C 镜像一个都不会有；export-trie 名走私有缓冲（拷贝）。能悬垂的没有行，有行的不会悬垂。
- **与 main 基线对比**：main 每行驻留拷贝的 `String`，无此暴露面；裸指针层随 evolution 0001 引入。
- **为什么不修**：两半暴露面都被结构性关死（上）。残余是内存安全的陈旧性问题：纯 C 镜像卸载后同址加载别的库，旧 `Storage`（仅有私有缓冲行，读安全）可能对新镜像被错误命中——答案错但不崩，且要求调用方索引纯 C dylib 再卸载再同址加载，窄到不值得为它上 `_dyld_register_func_for_remove_image` 驱逐钩子（对被 pin 的镜像该回调永不触发，等于常驻死代码）。review 建议的另一半「公开查询面改 vend 拷贝」同样拒绝：查询路径每次 vend 数十万个值，拷贝直接推翻 32 字节值 + 共享表的性能设计，为一个不可达场景付常驻代价。
- **既往修复**：无；生命周期约束在 proposal 0001 落地时已记录为接受项（「镜像需保持加载」——现在知道这在 Darwin 上是 dyld 免费保证的）。
- **代码锚点**：`SymbolTable` 类型注释（生命周期约束段，指回本条目）。
- **复审条件**：① Apple 改变 never-unload 语义（dyld 开始真正卸载含 Swift/ObjC 内容的镜像）；② 本库新增对非 Darwin 平台的 `MachOImage` 支持；③ 出现「索引纯 C 镜像」的真实消费者——届时优先考虑 remove-image 驱逐钩子而非 vend 拷贝。

---

## A5 — `detachedFromSharedTable()` 不随符号表一并拷出 node store（PR #103 review M5 的建议修法）

- **裁决**：拒绝按建议修（2026-08-09）；实际落地为文档收紧 + 回归测试钉住共享契约。
- **发现**：`detachedFromSharedTable()` 只重建符号表层，`demangledNode` 原样传递、仍引用 per-image node store（全镜像符号的 nodes + edges + 文本 arena）——review 判「回收是部分的，而 doc comment 读起来像完全 detach」，建议把 node 层也拷出并扩展 `SymbolTableRetentionTests`。
- **复现 / 是否误报**：现象属实（node store 确实不随 detach 释放），但**修法被读码推翻**：存储该 symbol 的定义自身的 `node` 字段就是**同一个** `NodeReference`（`DefinitionBuilder.makeFunctionDefinition` 等：`node = demangledSymbol.demangledNode`，不 detach，是 AGENTS.md 记录在案的「intended per-image recycling model」——活着的 definition 本来就该把它的 store 留活，打印名字要用）。只要 model 活着，兄弟字段就 pin 着同一个 store；在 detach 里拷贝 node 树回收为零，只多付每存储符号一次的分配。
- **与 main 基线对比**：main 无 `NodeReference` 层（0001 之前），无此问题域。
- **为什么这样裁决**：detach 的真实目的是让存储值不 pin 那张（definition 不需要的）符号表；node store 的生命周期被设计绑定在 model 上，二者分层清晰。缺陷只在 doc comment 的表述——已补上「detach 的是符号表层、node 层有意共享」的明文（`DemangledSymbol.detachedFromSharedTable()` doc），并新增 `storedDeclarationSymbolsShareTheDefinitionsNodeStore` 钉住共享（谁要改成拷贝必须先推翻这条测试、拿出测量）。
- **既往修复**：`a7caf944` 设计单层 detach（当时只有符号表层）；`6b0dad20` 加 arena 层未回访 doc——回访结论是设计成立、文档失准。
- **代码锚点**：`DemangledSymbol.detachedFromSharedTable()` doc comment；`SymbolTableRetentionTests.storedDeclarationSymbolsShareTheDefinitionsNodeStore`。
- **复审条件**：出现「declaration model 已释放、仅存储的 `DemangledSymbol` 长期存活」的真实消费形态（届时 node 层拷贝才有回收对象），或 profiling 显示 per-image node store 是驻留头部且 model 生命周期无法缩短。

---

## A6 — `machOFile(by:)` 对 plain-dylib 名字全量扫描、无 rank-0 以外的早退（PR #103 review L3）

- **裁决**：优化不做（2026-08-09，机制分析 + 测量双重裁决）；强制配套的 plain-`.dylib` 端到端用例已落地。
- **发现**：rank 公式下只有原生 canonical framework 能到 `bestMatchRank`（0），plain dylib 名（`libswiftCore` → rank 2）永远触发全部 cache 文件的完整扫描；review 建议「track the best rank still achievable and stop when the current match ties it」。
- **复现 / 是否误报**：扫描行为属实；但**建议的早退机制不成立**：持有 rank 2（dylib 命中）时，尚未扫描的 subcache 里仍可能存在 rank 0 的 framework 本体——「当前 rank 已是可达最优」这个判断在扫描中途无法安全做出，提前停恰是 `17ad4358` 要修的 SwiftUI→axbundle 顺序依赖误解析的复发形状（同名镜像跨 subcache 分布正是当年的触发条件）。rank 0 是唯一可靠的早退点，现状已实现。
- **与 main 基线对比**：main 是 first-match-wins（快但错）；ranking 线是记录在案的 correctness-for-speed 取舍。
- **为什么优化不做**：代价测出来是噪声级——当前系统 dyld cache（macOS 26，含全部 subcache）上 `machOFile(by: .name("libswiftCore"))` 全量扫描 **43 ms**（review 估计的「thousands of MachOFile constructions」实际单次构造微秒级），每次 CLI 调用至多一次。备选的「路径先行、只构造赢家」方案需在 MachOExtensions 里复刻 MachOKit `_machOFiles` 的枚举细节（main-cache imageInfos 回退、fileOffset 过滤），漂移风险大于 43 ms 的收益。
- **既往修复**：`17ad4358`（引入 ranking）→ `6647359e`（跨 cache 文件生效）→ 本轮第三次审视。三轮都没落的 plain-`.dylib` 用例这次落了：`DyldCacheEndToEndLookupTests`（当前系统 cache 上 `libswiftCore` 解析到 `/usr/lib/swift/libswiftCore.dylib`、`SwiftUI` 解析到原生 framework 本体且非 iOSSupport）。
- **代码锚点**：`DyldCacheEndToEndLookupTests` 的套件注释。
- **复审条件**：① 出现高频调用 `machOFile(by:)` 的新消费形态（当前每 CLI 调用一次）；② MachOKit 上游暴露 `(imagePath, fileOffset)` 级枚举后，「只构造赢家」无需复刻内部细节——届时可顺手做。

---

## A7 — 索引器与 dump 路径的 conformance witness 匹配用不同 print options（PR #103 第二轮 review）

- **裁决**：本轮不修，记录待查（2026-08-13）。
- **发现**：`ExtensionDefinition.index(in:)` 的 witness 匹配（`ExtensionDefinition.swift:150`）用 `.interfaceTypeBuilderOnly` 打印符号侧类型名，而 dump 路径的同款循环（`ProtocolConformanceDumper.swift:185`）用 `.interfaceType`。两者只差一个 `.displayObjCModule` 标志，所以一个 ObjC 导入类型在前者打印成 `__C.NSObject`、在后者是 `NSObject`。两条路径的 fallback 子句都查 `PrimitiveTypeMappingCache.shared.storage(in:)?.primitiveType(for: typeName)`，而 `PrimitiveTypeMapping` 的键是**裸** descriptor 名（`PrimitiveTypeMapping.swift:26`，`descriptor.name(in: machO)`，从不带模块限定）。推论是：对某个只能经 primitive mapping 匹配上的 conformance，`swift-section dump` 绑定到具体 witness 符号，而 `swift-section interface` 落到 requirement 分支。
- **复现 / 是否误报**：**未能构造出触发场景，因此不作为已确认缺陷**。print options 的分歧与 mapping 键的裸名形态都已逐行核对属实，但触发还需要一个"带 ObjC 导入 typedef 原始类型、且携带 resilient witness"的真实框架；仓库内无 fixture 覆盖（`grep -rn 'extension __C\.' Tests/` 为空）。另需注意：`typeName` 参数是外部传入的 `extensionName.name`，不是用同一 option 现算的，所以 `symbolTypeName == typeName` 那一半是否受影响也取决于 `ExtensionName` 的构造选项——初版分析曾误断为"不可观测"，实际未定。
- **与 main 基线对比**：**main 上完全相同**（aa38ff5 的两处有一模一样的 option 分歧与裸名键）。非本 PR 引入；本 PR 只是重写了这几行所在的区域。
- **为什么本轮不修**：无法复现的旧问题，改任一侧的 print option 都会影响 witness 绑定这一敏感路径，而没有测试能证明改动方向正确。盲改的风险大于收益。
- **既往修复**：无。两处自各自模块拆分以来就是这样。
- **复审条件**：① 出现 `extension __C.<Type>` 的真实用户报告或 fixture；② 为 ObjC 导入类型的 resilient conformance 补 fixture 后重测两条路径的输出差异。届时正确修法是让两条路径共享同一个匹配 helper（含同一套 print options），而不是各自调 option。

---

## A8 — `updateConfiguration` 的 re-prepare 因 `isPrepared` 早退而是 no-op（PR #103 第二轮 review）

- **裁决**：不修（2026-08-13）。
- **发现**：`SwiftDeclarationIndexer.updateConfiguration(_:)` 在 `showCImportedTypes` 变化时调 `try await prepare()` 重建索引，但 `prepare()` 第一行是 `if isPrepared { return }`，而 `isPrepared` 在首次 prepare 结束时就置 true——所以配置变了索引并不会重建，这个分支实际是空操作。
- **复现 / 是否误报**：机制属实。但**当前无消费者能触发**：仓库内 `updateConfiguration` 零调用点；已知的下游消费者 RuntimeViewer 把 `showCImportedTypes` 硬编码为 false，那个分支永不进入。
- **与 main 基线对比**：main 字节相同。非本 PR 引入。
- **为什么不修**：正确修法（重置 `isPrepared` 与全部 storage 后重建）等于给一个无人调用的路径加一次全量重索引，且需要想清楚重建期间已 vend 出去的 definition 引用怎么办（它们持有 per-image store）。在没有真实消费者定义期望语义之前，改动只会引入未经验证的行为。
- **既往修复**：无。
- **复审条件**：任一消费者真正开始在运行时切换 `showCImportedTypes`——届时先定义"重建期间旧 definition 引用的语义"，再动实现。

---

## A9 — 两个公开批量查询的字典键从结构相等翻成身份相等（**推翻 2026-08-03 的「不修」**）

- **裁决**：**已修**（2026-08-14）。本条推翻 [`NodeStoreMigrationOpenIssues.md`](NodeStoreMigrationOpenIssues.md) 第 3 条 2026-08-03 的「不修」结论，该条目已标记为被本条取代。
- **发现**：`allOpaqueTypeDescriptorSymbols(in:)` 与 `memberSymbols(of:excluding:in:)` 原本返回 `OrderedDictionary<Node, …>`（`Node` 的 `==` 是结构相等），迁移后键成了 `NodeReference`（`==` 是 `store === store && index == index`）。调用方拿自己 demangle 的树下标查询会**恒定返回 nil，且没有编译错误**。
- **当初为什么裁「不修」**：`SymbolIndexStore` 在类型层面就是 SPI（`@_spi(ForSymbolViewer)` / `@_spi(Internals)`），包内唯一调用点只遍历不下标，RuntimeViewer 两条分支零调用——契约只对包内与已知 SPI 消费方成立，保证包内正确即可。这些事实至今仍然属实（2026-08-14 复核：仓库内与 RuntimeViewer 源码依旧零调用点）。
- **为什么推翻**：① **同一类错误已经真实咬过一次**——Stage 5a 的回归里，身份相等的键让 `override` 关键字与 vtable offset 注释成批消失，单条版 `opaqueTypeDescriptorSymbol(for:)` 正是为此改成结构化键的；这两个批量版是那次修复漏下的，属于同一类而非同一处。② **修复成本是每处一行**（键类型换成 `StructuralNodeReferenceKey`），而 08-03 条目自己就写好了修法。③ **本 PR 本就在 break 这块 API**，同批改动的迁移成本最低。④ 「目前没有外部调用方」是会变的，而这个失败模式无声无息、无编译错误。
- **落地**：两处键类型改为 `StructuralNodeReferenceKey`；该类型从 `package` 提升为 `@_spi(Internals) public`（连同 `init(_:)` / `init(querying:)`），否则 SPI 消费方能拿到字典却没法构造查询键——那等于把陷阱换了个形状。包内 `DefinitionBuilder.swift` 的 `import MachOSymbols` 相应补上 `@_spi(Internals)`。测试 `bulkOpaqueQueryIsProbableWithACallerDemangledTree` 用 `materialize()` 出的「无 store 的树」逐条探测，正是外部调用方的处境。
- **既往修复**：Stage 5a 的单条版修复（见上）。本条是同一 bug 类的第二处实例。

---

## A10 — `OrderedMember.minSymbolOffset` 「每次比较分配一个 String」（**误报**）

- **裁决**：误报，不修（2026-08-14，PR #103 第三轮 review）。
- **发现（原报告）**：`DemangledSymbol.symbol` 由存储属性变成了会构造完整 `Symbol`（含 `String(decoding:)` 物化 mangled name）的计算属性，而 `minSymbolOffset` 仍读 `.symbol.offset`，且它被 `sorted { }` 的比较器调用，所以成员排序变成每次比较一次 String 堆分配。
- **为什么是误报**：`f.symbol` 的静态类型就是 `DemangledSymbol`（`FunctionDefinition.symbol` / `Accessor.symbol` 都是存储属性），`.offset` 命中的是 `DemangledSymbol` 自己声明的**具体属性**（`canonicalOffset(atRow:)`，纯数组读），不是经 `@dynamicMemberLookup` 转到 `Symbol.offset`——SE-0195 规定 dynamic member subscript 只在常规成员查找失败时参与。main 上同一表达式经 dynamic member 转发到存储的 `Symbol`，同样是字段读，**无回归**。原报告据以区分对错的两处（`SwiftDeclarationPrinter.swift:456/463/471` 与 `OrderedMember.swift:25/27/29`）是**完全相同的表达式形状**，那个区分不成立。
- **排他性普查（交叉复核补充）**：全 `Sources/` 的 `.symbol.` 共 13 处——打印器 4 处 deallocator/destructor（真的两跳，已在本批修为 `.offset`）、打印器 3 处 + `OrderedMember` 3 处（快路径）、`DefinitionBuilder` 2 处读 `\.symbol.demangledNode`（`DemangledSymbol` 的存储属性，快）。且 `Symbol` 只有 `offset` / `name` / `isExternal` 三个存储成员，`DemangledSymbol` 对三者都有具体快路径，`demangledNode` 又被自身存储属性遮蔽——不存在 grep 看不见的隐式慢读。「慢的只有那 4 处」是穷尽结论，不是抽样。
- **复审条件**：`DemangledSymbol` 若移除任一具体快路径属性（`offset` / `name` / `isExternal`），本条结论作废，需重新普查。

---

## A11 — `SwiftDiffableInterfaceBuilder.prepare()` 无 per-definition catch

- **裁决**：本轮不修（2026-08-14，PR #103 第三轮 review）。
- **发现**：`prepare()` 用裸 `try await` 循环驱动每个 type / protocol / extension 的 `index(in:)`，一个坏 descriptor 会中止整个 `swift-section snapshot` / `diff` / `evolution` 构建，而 interface 路径对同样的抛错是 per-definition catch + 事件。
- **与 main 基线对比**：**文件与 merge-base 字面零 diff**，且 `index(in:)` 在 main 上本来就会抛、`prepare()` 本来就整体中止。非本 PR 回归。
- **本 PR 带来的变化（caveat，必须记住）**：三个 `index(in:)` 内新增了 materialize 抛错点（`TypeDefinition.swift:223` / `ProtocolDefinition.swift:149` / `ExtensionDefinition.swift:140`；main 读存储属性不可能抛），所以**失败面变宽了**——同样的结构，触发概率上升。
- **为什么本轮不修**：它不是本 PR 的回归，改法（per-definition catch + 诊断）与批次 2 的可观测性工作同源但属于独立范围；混进来会让本已很大的 PR 更难审。
- **复审条件**：① 出现真实的 snapshot/diff 构建被单个坏 descriptor 中止的报告；② 或下一次触碰 `SwiftDiffableInterfaceBuilder` 时顺带补上——修法很便宜（照 `SwiftInterfaceBuilder.printRoot` 的 per-definition catch 抄）。

---

## A12 — 每次操作重复 materialize 一次包装器（协议 / 扩展 / 类各 2 次）

- **裁决**：本轮不修，先测量（2026-08-14，PR #103 第三轮 review）。照 [A3](#a3--接口打印器每成员-materialize-一棵树swiftdeclarationprinter-7-处) 的先例——同类成本用实测数据裁决，不靠推理。
- **发现**：proposal 0002 的「每次操作至多一次 materialize」规则实际是 2 次。协议：`printProtocolDefinition` 一次 + `ProtocolDefinition.index:149` 一次；扩展：`index(in:)` 一次 + `printExtensionHeader` 一次（代码注释自己写着 both run this same materialization）；类：`TypeDefinition.index:223` 建 `Class` + `printTypeDefinition:132` 建 `TypeContextWrapper`（对类同样落到 `Class`）。main 读存储属性是 0 次。
- **与 main 基线对比**：本 PR 引入，是 proposal 0002 用 CPU 换内存的既定代价——只是超出了它自己写下的规则。
- **为什么先不修**：规则只写在 doc comment 里，`DeclarationModelInstanceSizeTests` 钉的是保留字节数而非 materialize 次数，所以没有任何测试会因此变红；而 A3 的先例表明这类成本的直觉常常错（那次实测占比 1.18%，远低于估算）。**测量范围必须包含 diff 路径**（builder 的 `prepare()` + DiffRendering 的 header 对 class/protocol 同样是 2×，extension 是 1×）**与 specialize 路径**（`TypeDefinition+Specialization.swift:206` 与 `ConformanceProvider` 各一次）。
- **修法（测出来值得再动）**：把那一次 materialize 提到 `index(in:)` 之前传进去——`printTypeDefinition` 已经是这个写法（它把 `materializedTypeContext` 线程给 `renderTypeDeclarationHeader`）。
- **复审条件**：SwiftUI 级镜像的剖析显示 materialize 占打印墙钟的比例显著高于 A3 实测的 1.18%。

---

## A13 — 导出状态标注在 stripped 二进制上因 `To` thunk 缺失而豁免失效（PR #111 review A4）

- **裁决**：误报（2026-08-23）。
- **发现**（review 原话大意）：interface 路径的 `@objc` 豁免依赖 `SwiftAttribute.objc`，而它由 `MemberAttributeInferrer` 从符号表里的 `To` thunk 推断——dyld cache 镜像或剥了 local 符号的二进制没有该符号，豁免失效，每个 `@objc dynamic` 成员都会被标 `// not exported`。
- **复现 / 是否误报**：**误报——触发条件自相矛盾**（同侪复核后一致确认，成因表述从「To 与实现符号同生共死」修正为更严密的模型构造论证）。成员定义是**符号驱动**的：`FunctionDefinition.symbol` 非可选，`DefinitionBuilder` 的全部构造点都从 `DemangledSymbol` 建。要触发假阳性须同时满足：成员在模型里（实现符号在）、该成员全形态 trie-miss（确实不导出）、且是 `@objc dynamic`。逐端封死：① 剥离场景——不导出的 `@objc dynamic` 成员的实现符号必然是 local symtab 符号，剥掉后成员根本不进模型，无行可标；② 未剥离场景——实现符号与 `To` thunk 同在，属性推断得出，豁免生效；③ 导出的 `@objc dynamic` 成员——派生查询直接命中 `true`，压根不发标注。
- **与 main 基线对比**：标注是 PR #111 新增，无基线可比。
- **既往修复**：无。
- **复审条件**：出现「实现符号保留而 `To` thunk 被选择性剥除」的真实输入（自定义 strip 脚本 / 非常规链接产物）。届时 dump 侧已有的 `containsSymbol(named: name + "To")` 口径可以直接搬到 interface 侧作第二道豁免。
- **2026-10-27 复核**：论证 ② 的前提「未剥离时实现符号与 `To` thunk 同在」不成立。整模块优化的 app 会把 internal `@objc` 成员的函数体内联进 thunk、删掉实现符号，只留 thunk（issue #137，Xcode 27.2 的 `Xcode Service` 里 22 个）。这种成员原先根本不进模型，没有行可标；现在由 thunk 造的替身建出（提案 `thunk-only-objc-members`），`applyThunkAttributes` 照常打 `@objc`，豁免照常生效。裁决不变，也不是上面的复审条件。

---

## A14 — `not exported` 注释不走 OutputTransformer token-template 机制（PR #111 review B2）

- **裁决**：不修（2026-08-23）。
- **发现**：`DeclarationRenderConfiguration` 里其他注释种类（member address / field offset / vtable offset / type layout / enum layout）都有 `…Transformer` 闭包槽并经 `applyTransformers(_:)` 物化为 token 模板；`not exported` 硬编码，没有 `Transformer.SwiftExportStatus` 模块、没有 `--…-template` CLI 选项，RuntimeViewer 设置界面与 `--transformer-config` 都控制不了它。
- **复现 / 是否误报**：属实，非误报——机制差异客观存在。
- **与 main 基线对比**：PR #111 新增，无基线。
- **为什么不修**：transformer 机制的价值在**有变量 token 的注释**（offset、address、size/stride、case 字节模式——模板决定这些值如何呈现）。`not exported` 是零参数的固定事实陈述，模板化只能改文案措辞，而措辞恰恰是这个标注的语义承重部分（「符号表事实、非访问级别猜测」的措辞边界是提案审议的产物，开放自定义反而请人破坏它）。RuntimeViewer 若需要开关，`printExportStatus` 这一个 Bool 就是全部所需表面。
- **既往修复**：无。
- **复审条件**：出现真实的自定义需求（如本地化、或工具链要求不同 marker 文本）；届时补一个单 token（`${status}`）模块即可，机制上无障碍。

---

## A15 — CF `Ref` 剥除规则不加「原名已在索引」守卫（PR #110 review 发现 8）

- **裁决**：不修守卫（2026-08-23）。
- **发现**：review 建议在剥除前查 `moduleNamesByTypeName[cName] == nil`，避免「`XxxRef` 本身是索引里真实存在的类型时被误剥」。
- **复现 / 是否误报**：机制上可构造，但无真实实例——SDK 全部 80 个 apinotes 的 6145 个条目中**零个**以 `Ref` 结尾（review 会话实证），swift-api-digester dump 的 CoreFoundation 同样没有。
- **这是不是刻意设计**：是。commit `97d9f39a` 记录了 CG/CV/CM 实测：同一类型两种 mangling 形态并存（签名 `__C.CGContextRef`、字段元数据 `__C.CGContext`），「剥后名存在于索引」正是有意选的判据。反向风险真实：interface 提取会收进 obsoleted 的 typealias stub（`CFStringRef` 在 Swift 里是编译器认识的重命名 stub），加守卫可能把 CF 剥除整体关掉。
- **复审条件**：出现「以 `Ref` 结尾、且剥后名恰好是另一个真实类型」的实例。
- **2026-10-03 补记**：提案 0023 之后字段元数据也按 import info 里的 ABI name 拼成 `__C.CGContextRef`，上面说的「剥后名」形态不再出现，CF class 只剩 `…Ref` 一种拼写，全靠剥除规则还原。不加守卫的理由（反向风险）不变，裁决维持。

---

## A16 — interface 输出的 import 列表不含被解析出的真模块（PR #110 review 发现 11）

- **裁决**：不修（2026-08-23）。
- **发现**：`--resolve-c-module-names` 后 body 里出现 `CoreFoundation.CFString`，import 列表却没有 `import CoreFoundation`。
- **与基线对比**：基线上同位置是 `__C.CFStringRef`，`__C` 同样不在 import 列表（`filterModules` 排除）——不自洽的形式早已存在，本 PR 只是把它换成了可读的真模块名。恢复出的 interface 本不以可编译为目标。
- **复审条件**：interface 输出立「可编译」目标时一并处理（import 列表需要整体重derive）。

---

## A17 — `TypeDatabase` 懒索引循环的 actor 重入窗口（PR #110 review 发现 12）

- **裁决**：暂不修（2026-08-23）。
- **发现**：`moduleName(forTypeName:)` 的 `while` 循环在 `removeFirst()` 之后 `await indexObjCMetadata(of:)`，actor 重入可让两个并发查询交错弹出依赖，索引结果仍正确但一个 image 可能被并发索引两次（浪费，不腐化状态）。
- **与基线对比**：本 PR 引入（基线无此代码）。库内不可达：打印是顺序 await（`SwiftDeclarationPrinter` 无并发驱动），无并发调用方。
- **复审条件**：TypeDatabase 出现并发消费方（如 GUI 宿主并行打印多镜像）时加 in-flight 去重。

---

## A18 — 补充 APINotes 条目可覆盖任意同名 SDK 条目（PR #110 review 发现 13）

- **裁决**：不修（2026-08-23）。
- **发现**：用户提供的补充文件对同名 C 名后写覆盖，不限于它自己声明的模块——理论上可劫持无关 SDK 类型的归属。
- **这是不是刻意设计**：是。提案 0010 明确把「覆盖 SDK 条目」列为修正官方数据错误的通道（「碰到直接替换」是用户原话）；补充文件是用户自己提供的，信任边界在用户手里。实测 SDK apinotes 与 AttributeGraph 样例无名字冲突。
- **复审条件**：出现真实的意外覆盖报告——届时可加「补充条目限制在其声明模块的 C 名前缀」的可选严格模式。

---

## A19 — `printModule` 对 `__C` identifier 的双查询（PR #110 review 发现 14）

- **裁决**：不修（2026-08-23，微优化）。
- **发现**：review 原文称「绝大多数引用都要查两次」；核实后 `or` 的第二参数是 `@autoclosure`（`Utilities/OrFunctions.swift`），仅在第一查询 miss 时才发生第二次。
- **为什么不修**：仅 miss 路径多一次字典探查，无测量证据表明可感知；加 `hasSuffix("Ref")` 前置判断属纯微优化。
- **复审条件**：profiling 显示该路径可感知。

---

## A20 — 统一 walker 的 key 去重丢弃同 key 重复声明（PR #118 review 发现 3，**误报**）

- **裁决**：误报 / 有意行为，不修（2026-08-27）。
- **发现**：`InterfaceUnionWalker.matchAcrossVersions` 用 `seen.insert(elementKey).inserted` 门控 emission，而它替换掉的 `SwiftDiffableInterfaceRenderer.diffMembers`（main `:428`）与 `matchByKey`（main `:556`）遍历新侧全部元素——identity key 碰撞时旧路径两个都渲染，新路径只渲染第一个。review 据此判定 `swift-section diff --interface` 会静默少渲染成员。
- **复现 / 是否误报**：行为差异属实，但**定性错误**。walker 的文档注释明写 "Keys are first-wins within each version (emission included…) mirroring `ABIDiffer.keyed`"，`0014-unify-interface-renderers.md` 的决策日志（2026-08-26）专条记载：实现中确认旧 diff 发射循环对同 key 重复项重复发射，与其**自身查表字典**和注释声明的 first-wins 相矛盾，判定为漏网，统一后连发射也 first-wins；恰好依赖旧行为的测试 `unrenderableHeaderIsReportedAsAnEvent` 同批改成 replace 注入。旧行为也并非「更正确」——第二个重复项是与 first-wins 的旧侧条目**错配比较**后发射的。
- **与 main 基线对比**：行为变化确由本 PR 引入，但项目已把旧行为定性为 bug，故不是回归。
- **既往修复**：无。这是首次把发射对齐 first-wins 的 deliberate 改动。
- **残余关切（不构成缺陷）**：`--interface` 模式直接从 live model 渲染、不经 `ABIDiff`，所以 `keyCollisions()` 诊断在该视图无处输出。**main 同样如此**，属可选增强而非本 PR 缺陷。
- **代码锚点**：`Sources/Output/SwiftInterface/InterfaceUnionWalker.swift` `matchAcrossVersions` 的 first-wins 注释。
- **复审条件**：把碰撞诊断带进 interface 视图（事件或注释形式）被单独提案时，本条目关闭。

---

## A21 — `symbolCount(of:in:)` 把「无 symbol store」折叠成 `0`（PR #118 review 发现 9，**误报**）

- **裁决**：误报，不修（2026-08-27）。
- **发现**：`SymbolIndexStore.symbolCount` 的 `guard let storage = storage(in: machO) else { return 0 }` 会把构建失败折叠成零计数，于是 `InterfaceHeaderBlock` 在 resilient 二进制上打印断言式的 `Library evolution: not detected (0 dispatch thunks)`，而属性文档承诺 `nil` 时省略该行。
- **复现 / 是否误报**：**声称的触发机制是死代码**。`buildStorageSweep` 唯一出口是 `return Storage(...)`——任何输入（含无符号表镜像）都产出一个可能为空的 `Storage`，`storage(in:)` 的 `nil` 分支实践不可达。把 guard 改成返回 `nil` 也改变不了任何输出。
- **与 main 基线对比**：不适用（不可达）。
- **为什么不修**：`0 → not detected` 是 test-pin 的设计行为（`zeroThunkCountRendersNotDetected`），属性文档自陈零计数合法，提案 0008 明确。
- **可选增强（低价值）**：若要更诚实地区分「判定」与「无证据」，可另做 `hasExportInformation` 之类的证据信号；与本条裁决无关。
- **复审条件**：`storage(in:)` 出现真实可达的 `nil` 路径（例如惰性构建改成可失败）。

---

## A22 — `final` 恢复的名字查找可被同名私有兄弟污染（PR #118 review 发现 4/5，**已修但无法构造触发场景**）

- **裁决**：代码**已修**（2026-08-27），但复现**构造不出**；本条登记的是「不要再为它找复现」的结论。
- **发现**：`ClassDumper.vtableAccessorFieldNames` / `storedAccessorFieldNames`（3 处）与 `TypeDefinition.index` 的两处 `final` 门控（`thunkAttributeMembers` / `methodDescriptorMemberSymbols`）走的是**只按名字**的合并桶，而同一 PR 在三行外的成员循环里已改成传 node 并留了 issue #115 的注释。
- **修了什么**：5 处全部改成 node 匹配（`contextNode` 拿不到时退回名字查找，沿用 `ClassDumper.members` 已确立的写法），并补齐两个缺失的镜像重载：`thunkAttributeMembers(of:for:node: Node,in:)` 与 `methodDescriptorMemberSymbols(of:for:node: NodeReference,in:)`。碰撞不存在时行为逐字节不变。
- **复现 / 是否误报**：**构造不出触发场景**，三条独立理由，均经实测：
  1. 同名只能靠 `private`/`fileprivate` 分文件取得——Swift 拒绝同名的 `internal`/`private` 配对（`error: invalid redeclaration of 'PrivateDoppelgangerClass'`，实测）。
  2. `private` class **不发 `Tq` 方法描述符符号**（`SymbolTestsCore` 全库 770 个 `Tq`，doppelganger 一个没有），所以 `methodDescriptorMemberSymbols` 门控从任一兄弟都读不到负面证据。
  3. `private` class 的**存储属性访问器符号在 Release 下不存在**（`final var` 也印不出 `final`，因为证据门 `accessors.isEmpty` 直接落空），而 `objcThunkMemberNames` 那条门控**只作用于存储字段**（functions/variables/subscripts 三个循环读的是 per-member 的 `attributes.contains(.objc)`，那个属性来自已经 node 匹配的 `applyThunkAttributes`）。
- **为什么仍然修**：改动是严格更安全的收紧，与本 PR 自己在相邻代码里声明的不变量一致，且无碰撞时零行为差异；留着一个「已知按名字查、只是恰好没人能触发」的查询是下一次回归的种子。
- **测试**：`FinalMemberRecoveryTests.sameNamedPrivateClassesGetIndependentFinalVerdicts` 是**防回归钉子而非复现**（夹具 `PrivateDoppelgangerClass` 对，一边非 final、一边 `final`），测试注释与本条目互引。
- **复审条件**：① 在真实框架二进制上观察到同名私有类型且其中一方贡献了 `Tq` 或存储属性访问器符号；② 上游工具链改变私有类型的符号发射策略（例如为 `private` class 也发 `Tq`）——届时本条的三条理由需重测。

---

## A23 — `MachOSwiftSection` 对 `FoundationToolbox` / `SwiftStdlibToolbox` / `MachOReading` 的 import 未在 manifest 声明（PR #121 review 发现 I，部分）

- **裁决**：本 PR 只补新丢的 `.target(.Utilities)`；其余三个模块的未声明 import **延后**到独立清理批次（2026-09-04）。
- **发现**：`Sources/ABI/MachOSwiftSection` 里 `import FoundationToolbox` ×5、`import SwiftStdlibToolbox` ×6、`import MachOReading` ×5，target 依赖列表里都没有；今天能编是因为 `MachOBase` 再导出 `MachOReading`，而 FrameworkToolbox 的两个模块经 `MachOKitExtensions` 等传递可见。
- **复现 / 是否误报**：属实。`git diff f3782248 -- Package.swift` 证明 `Utilities` 是本 PR 从依赖列表里删掉的（`MachOFoundation` → `MachOBase` 替换时一并丢失），其余三个在 `next` 上就没声明。
- **与 main 基线对比**：`Utilities` 一条为本 PR 引入（已补）；其余为既有状态，非回归。
- **为什么延后**：整仓同类问题不止这一个 target（PR #121 自己就补了 16 个 target 的 `MachOFoundation` 声明），应当一次性用「每个 import 都有直接声明」的脚本扫全仓并统一修，而不是每个 PR 顺手补几条。零行为影响，无用户可见后果。
- **复审条件**：① SwiftPM 或 Xcode 启用 explicit modules 后编译失败——届时立刻修；② 做全仓 import / 依赖一致性清理时一并处理。

---

## A24 — 约 14 处旧写法 `implementation.resolveDirectOffset(from: offset(of:))` 未迁移到 `implementationOffset`（PR #121 review 发现 J，全量部分）

- **裁决**：本 PR 只统一 `ProtocolConformanceDumper` 一个文件（同一函数内新旧两种写法并存，见发现原文）；`ClassDumper`（229/272/287/318/332/543 附近）、`TypeDefinition`（244–257 四个循环）、`ExtensionDefinition`（233/235/241）的迁移**延后**为独立批次（2026-09-04）。
- **发现**：全仓 19 处 `implementation.resolveDirectOffset` / `defaultImplementation.resolveDirectOffset`，5 处是新 accessor 本体，其余散落在上述文件，都是 `!isNull` 守卫 + 裸算术的旧形状。
- **复现 / 是否误报**：属实，但**语义等价**——新 accessor 的实现就是 `guard isValid` + 同一条 `resolveDirectOffset`，两种写法在每个输入上给出相同结果；纯风格问题，不改输出。
- **与 main 基线对比**：旧写法在 `next` 上就存在，本 PR 只是新增了权威取值口而没有收编。
- **为什么延后**：14 处分布在三个模块的热路径上，每处都要过一遍渲染 A/B 才敢合；与本 PR 的目标（分层）无关，捆进来只会拖大 review 面。已确认不产生功能分裂：两种写法等价，分裂只是「读代码时要认两种形状」。
- **复审条件**：单独开一个「收编 `implementationOffset`」的清理批次（轻量档提案即可），逐字节 A/B 后合入；届时本条关闭。
- **2026-12-26 补记**：`implementationOffset` 一族已标弃用（不带读取器，算不对排在零填充内存之后的目标），收编的目标改为 `implementationAddress(in:)`。

---

## A25 — 「六个 `import MachOFoundation` 冗余」（PR #122 review 发现 F11，**误报**）

- **裁决**：误报（2026-09-04）。
- **发现**：审查者依据「`Sources/ABI/MachOSwiftSection/Exported.swift` 是 `@_exported import MachOFoundation`」判定 `SwiftDump/Dumpable/*+Dumpable.swift` 六处新增的 `import MachOFoundation` 多余。
- **为什么是误报**：提案 0018 把 ABI 层的再导出收窄到 `MachOBase`（注释原文 "the ABI layer deliberately stops here"），`LargeStackTaskExecution` 住在 `MachOSymbols`，只有 `MachOFoundation` 再导出它；去掉那六行编译不过。审查者读的是 0018 之前的状态。
- **附带子主张**：① `MachOSymbols` target 未声明 `FoundationToolbox` product 而 `LargeStackTaskExecution.swift` import 它——属实但基线既有（`SymbolIndexStore.swift` / `Symbol.swift` 同样如此），归 A23 同类清理批次；② `AnySwiftEvolutionInterfaceBuilder.swift` 新加的 `import Utilities` 冗余（`MachOSwiftSection → MachOBase → Utilities`）——属实，已删。
- **复审条件**：无。

---

## A26 — 打印器四个逐定义入口每次调用都包一层 `LargeStackTaskExecution.run`（PR #122 review 发现 F13）

- **裁决**：不修（2026-09-04）。
- **发现**：`printTypeDefinition` / `printProtocolDefinition` / `printExtensionDefinition` / `printDefinition` 每次调用读一次 `isEnabled`（`@Mutex`，`os_unfair_lock`）并进一次 `withTaskExecutorPreference`；全仓 26 个 `run` 调用点，新增入口要同步维护。
- **为什么不修**：效率论据被本 PR 自己的数据推翻——无竞争 `os_unfair_lock` 约 20 ns，十万次合计约 2 ms，而实测整体快 16–23%；已在执行器上的嵌套 `withTaskExecutorPreference` 不切换（`nestedRunsStayOnTheSameThread` 钉住）。包在逐定义入口是有意的：RuntimeViewer 逐类型导出绕过 `printRoot`，只包 `printRoot` 会漏掉它。
- **复审条件**：profiling 显示 `run` 的开销在某条路径上可观；或出现第 27 个入口时考虑把「入口 = 包裹」写成 lint 检查。

---

## A27 — 新 `Collection.concurrentMap(maximumConcurrency:)` 与既有 `Array.concurrentMap(_:)` 同名而语义不同（PR #122 review 发现 F10）

- **裁决**：不修（2026-09-04）。
- **发现**：`Sources/Support/Utilities/ConcurrentMap.swift` 的 `concurrentMap(_:)` 是 `DispatchQueue.concurrentPerform` 的同步阻塞版；新函数是 async、窗口化、可抛错。参数标签不同、无重载歧义，纯可读性。
- **为什么不修**：两者的调用形态（`await` + `try` + `maximumConcurrency:` 标签）已把区别写在调用点上；改名或合并文件是纯搬动。既有同步版零调用方（2026-09-03 调研已记录），更合适的动作是下次清理批次删掉它。
- **复审条件**：同步版被删或被重新启用时一并统一命名。

---

## A28 — `LargeStackTaskExecution.run` 未转发 `isolation: isolated (any Actor)? = #isolation`（PR #122 review 发现 F12）

- **裁决**：不修（2026-09-04）。
- **发现**：标准的「透传隔离」写法会加一个 `#isolation` 参数再转给 `withTaskExecutorPreference`；`run` 没有。
- **为什么不修**：`body` 是非 `@Sendable` 闭包，在 actor 隔离上下文里字面量继承调用方隔离，实现说明里「主 actor 保持自己的 executor」仍然成立；差别只是多一次跳转。库 target 未开 SE-0461，从 `@MainActor` 调用本就离开主 actor（见实现说明「主 actor 调用方」）。
- **复审条件**：库 target 开启 `NonisolatedNonsendingByDefault` 时重议。

---

## A29 — `@Suite(.serialized)` 不足以保护进程级开关 `isEnabled`（PR #122 review 发现 F4）

- **裁决**：不修（2026-09-04）。
- **发现**：`disabledRunsTheBodyOnTheCallersExecutor` 翻转 `LargeStackTaskExecution.isEnabled`，`.serialized` 只序列化本套件；其他套件与之并行时在翻转窗口内静默失去执行器。
- **为什么不修**：只影响那几毫秒里其他套件跑在哪条线程上，不影响任何断言的正确性（全仓其他套件对执行器不敏感，AGENTS.md Test Environment 节写明）。审查者称「测试 trap 会跳过 defer」不成立——Swift Testing 的 `#expect` 失败不 trap，`defer` 正常恢复。横向排查：35 个 `.serialized` 套件里只有这一个翻转进程级开关。
- **复审条件**：出现第二个断言线程身份的套件。

---

## A30 — 执行器关闭 / 不可用时并行窗口 = 核数会占满协作线程池（PR #122 review 发现 F8）

- **裁决**：不修（2026-09-04）。
- **发现**：`StackSafeExecutor` 探测失败时用 `DispatchSemaphore.wait()` 阻塞调用线程；macOS 14 或宿主关掉开关时，N 个并行 `prepare` 同时阻塞 N 条协作线程，宿主其他 async 工作会饿住（不会死锁：8 MB 跳转池是另一个池）。
- **为什么不修**：这正是接入前每一次 `prepare` 的行为，并行只是把它乘以窗口；关掉执行器是宿主的显式选择（A/B 与计时配置），macOS 14 以下的用户面很小。宿主可用 `maximumConcurrentPreparations: 1` / `--jobs 1` 回到旧形态。
- **复审条件**：有 macOS 14 宿主反馈饿死；届时可让 `run` 在不支持时把窗口自动收窄到 1。

---

## A31 — lineage / JSON 路径默认并行窗口取核数，峰值内存从 1 个索引镜像变为核数个（PR #122 review 发现 F6）

- **裁决**：保持（2026-09-04，用户裁定）。
- **发现**：`ABISnapshotInputLoader.loadDocument` 索引完即丢 builder，旧循环峰值一个镜像；新默认 `min(N, 核数)` 个（约 32 MB / 版本）。
- **为什么保持**：提案第二轮澄清用户选「默认并行上限取核数」，`--jobs` 帮助文本写明代价；`--interface` 路径本来就全部常驻。
- **复审条件**：出现内存受限的宿主场景（例如 CI 上几十个版本）时给 lineage 路径单独的默认值。

---

## A32 — `run` 与 `isSupported` 各写一遍平台 + 可用性门（PR #122 review 发现 F9）

- **裁决**：不修（2026-09-04）。
- **发现**：`#if canImport(Darwin)` + `#available(macOS 15…)` 在两处重复。
- **为什么不修**：`#available` 必须在使用 `StackSafeExecutor.taskExecutor` 的词法位置出现，编译器不接受「`isSupported` 为真」作为可用性证明；把 `isSupported` 加进 `run` 的条件只是第三次重复。两处各有必要，已在 `run` 的注释说明。
- **复审条件**：Swift 提供可用性谓词的抽象手段。

---

## A33 — `TypeIndexing.TypeDatabase.index` 的 task group 用 `addTask`，取消后仍提交剩余模块（PR #122 review 发现 1 的横向同类）

- **裁决**：延后（2026-09-04）。
- **发现**：`Sources/Declaration/TypeIndexing/TypeDatabase.swift:76` 与 `concurrentMap` 修复前同形；基线既有，非本 PR 引入。
- **为什么延后**：正确修法是 `addTaskUnlessCancelled` + 注册前 `Task.checkCancellation()`（否则取消会把残缺索引静默登记进去），而 `index(dependencies:moduleFilter:)` 直接构造 `SDKIndexer` / `ModuleInterfaceIndexer`（需要 SourceKit 与 SDK），没有注入缝可以写单元级复现测试；按「修复必带能变红的测试」规则，先补注入缝再修。
- **复审条件**：`TypeDatabase` 获得 indexer 注入缝时一并修，或 GUI 宿主报告取消 `--resolve-c-module-names` 后 CPU 仍被占用。


---

## A34 — dump 的 vtable 段落输出 `class func static X.classMethod()`（PR #123 review 发现 11，**已有裁决**）

- **裁决**：不修（2026-09-07，沿用 2026-07 的既有决定）。
- **发现**：`dumpMethodKeyword`（`ClassDumper.swift:529`）对类型级成员输出 `class`，而 demangler 对 `.static` 节点无条件打印 `static ` 前缀，合起来是自相矛盾的 `class func static ...`；新基线 `vTableEntryVariantsSnapshot.1.txt:142` 收录了这一行。
- **复现 / 是否误报**：输出属实，但**不是本 PR 引入的缺陷**。本 PR 只是让该槽第一次正确解析到 `classMethod`（基线上它错解析成一个 subscript setter），既有形态首次出现在这个 fixture 上。
- **与 main 基线对比**：形态在 `next` 上就存在，只是此 fixture 未触发。
- **既往修复 / 当时为什么这样做**：[ClassMemberKeywordRecovery.md](ClassMemberKeywordRecovery.md) 第「dump 路径里 override table 的 `static` 前缀不动」节（修 issue #99 时写的）已明确裁决：dump 输出里的 `static` 来自 **demangler 对符号的忠实还原**，「dump 本就是符号列表而非可编译 Swift 源码，改掉它等于篡改 demangle 结果，明确不动」；该文原文即写着「原输出形如 `static func static Foo...`，现为 `class func static Foo...`」。理由今日仍成立。
- **复审条件**：dump 输出的定位从「符号列表」改为「可编译 Swift 源码」；或 demangler 提供抑制 `static` 前缀的 `DemangleOptions`（目前没有）。

---

## A35 — `entityNodeKinds` 未收录 `.boundGenericFunction`（PR #123 review 发现 12，**误报**）

- **裁决**：误报（2026-09-07）。
- **发现**：审查认为 `Node+DeclarationContext.swift:25` 的 `entityNodeKinds` 漏掉 `.boundGenericFunction`（`NodePrinter.swift:431` 与 `.function` 同样走 `printEntity(hasName: true)`），导致这类符号走不到 entity、被当作候选丢弃。
- **为什么是误报**：`.boundGenericFunction` 的子节点布局是 `[functionOrConstructorNode, typeList]`（`Demangler.swift:1288`：`createNode(kind: .boundGenericFunction, children: [n, args])`；`NodePrinter.swift:1954` 也是这么解包的），**第一个子节点不是声明上下文**，而是 `.function` / `.constructor` 节点本身。把它排除在 entity 集合之外、让遍历**穿过**它落到里面那个 `.function` 上，拿到的才是正确的上下文——收录它反而会把函数节点当成上下文。当前写法正确。
- **与 main 基线对比**：新增代码，无基线对照。
- **复审条件**：上游改变 `.boundGenericFunction` 的子节点布局。

---

## A36 — `VTableSlotAttributionTests` 的 fixture 前提硬失败（PR #123 review 发现 13，**误报 + 有意设计**）

- **裁决**：不修（2026-09-07）。
- **发现**：审查提出两点——(a) `swiftc -emit-library` 不带 `-target`，在 Intel 主机上产出的 fat 文件没有 arm64 slice，`#require(machOFile, "fixture unexpectedly missing an arm64 slice")` 会让 5 个测试全红；(b) `foldedImplementationAddress` 用 `#require` 断言折叠发生，linker 不再折叠时 3 个测试因环境原因变红。
- **复现 / 是否误报**：(a) **误报**——`swiftc` 默认产出宿主架构的 **thin** 文件，`loadFromFile` 走 `.machO` 分支，`.fat` 分支根本不会走到。(b) 属实，但**是测试自己写明的设计**：文件头文档注释写着 `foldedImplementationAddress` 是「a REQUIRED premise of every test here rather than a soft check」——前提没了测试即空转，红掉正是想要的信号。
- **与 main 基线对比**：新增测试，无基线。
- **复审条件**：(b) 若工具链侧真的停止支持 `-deduplicate`，改为 `.enabled(if:)` 跳过而非红；届时需同时在 `KnownIssues` 侧记下「本套测试已失去前提」，不能静默跳过。

---

## A37 — 两条新注释不走 OutputTransformer token-template 机制（PR #123 review 发现 4，部分）

- **裁决**：模板槽不修（2026-09-07，沿用本表 A14）；**布尔开关待修，不在本条覆盖范围内**。
- **发现**：`deletedMethodSlotComment()` / `ambiguousAttributionComment(foldedSymbolCount:)` 既无 `printXxx` 开关，也无 `…Transformer` 闭包槽，与 `DeclarationRenderConfiguration` 里其他每一种注释都不同。
- **为什么模板槽不修**：A14（2026-08-23，`not exported` 注释）已就同形问题裁决——transformer 机制的价值在**带变量 token 的注释**，零参数的固定事实陈述模板化只能改文案，而文案恰是承重部分。`deletedMethodSlotComment()` 是零 token，直接适用。
- **A14 未覆盖的两点**：`ambiguousAttributionComment(foldedSymbolCount:)` **带一个变量 token**，A14 的理由不适用；且 A14 明确写过「若需要开关，`printExportStatus` 这一个 Bool 就是全部所需表面」，而这两条注释连那个 Bool 都没有。**加开关是真缺陷**，记在 [PR #123 findings 第 4 条](../../Roadmaps/2026-09-06-pr123-review-findings.md)，随修复批次处理。
- **复审条件**：歧义注释的计数语义定稿后（见 findings 第 2 条），若宿主提出自定义措辞需求，再给它补单 token 模块。

---

## A38 — `Tq` 归属分支不做声明上下文校验（PR #123 review 发现 8）

- **裁决**：延后（2026-09-07）。
- **发现**：`TypeDefinition.swift:275` 与 `ClassDumper.swift:242` 的 `Tq` 分支跳过了回退路径强制的两道闸——声明上下文必须匹配本类（`demangledOverrideSymbol` / `ClassDumper.validNode` 都做）、`visitedNodes` 去重——却仍向 `visitedNodes` 追加。
- **复现 / 是否误报**：机制属实，**但构造不出触发场景**。`attributedMemberNode` 只接受能 demangle 成 `.methodDescriptor` 的符号，而 method descriptor 在一个镜像内地址唯一，同地址出现别的类的 `Tq` 符号在实践中不成立；dyld 共享缓存的偏移规范化理论上留了口子（AGENTS.md 记有「raw 与 adjusted offset 共用一行」），本轮未能构造出实例。
- **与 main 基线对比**：新增代码路径。
- **为什么延后**：正确修法是加一句与回退路径同样的上下文断言（便宜），但按「修复必带能变红的测试」规则，需要先构造出能触发的镜像；在构造出来之前加断言等于加一条永远不执行的分支。
- **复核补充（2026-09-07）**：「构造不出触发镜像」**不等于**「构造不出变红的测试」——`MethodDescriptorAttribution.memberNode(forMethodDescriptorSymbols:in:)` 收的是一个 `Symbols` 值，手造一个含别的类的 `Tq` 名字的 `Symbols` 即可在单元级复现并变红。因此「没有复现测试」不再是延后的理由，修复批次顺手加断言时把这条测试一并补上。
- **复审条件**：修复批次加上下文断言（连同上述单元测试），或构造出跨镜像 `Tq` 偏移碰撞的真实实例。

---

## A39 — `vtableAccessorFieldNames` 按折叠地址扫描且无本类过滤（PR #123 review 发现 15，**基线既有**）

- **裁决**：延后为独立批次（2026-09-07）。
- **发现**：`ClassDumper.swift:561-571` 仍按实现地址收集访问器名字，内层 `for symbol in symbols` 无本类过滤、无早退，把找到的每个 `.variable` 名字都塞进集合。折叠地址上是每个访问器 descriptor ~2878 次 `demangleSymbolReference`（有 memo 缓存兜底），且会收进嵌套类型的同名字段，从而抑制本类同名字段的 `final` 标记——正是本 PR 在别处修掉的那种跨类型串味。
- **与 main 基线对比**：`next` 上一模一样，本 PR 未触及该函数。
- **既往修复 / 当时为什么这样做**：来自提案 0006 的 `final` 关键字还原（commit `da9b8be2`，其后 `83a4308c` 补了「有 `Tq` 就绝不标 `final`」的否定证据）。当时的证据模型就是实现地址反查，本 PR 才把「实现地址在折叠下不可逆」确立为项目事实。
- **为什么延后**：错误方向保守（少标 `final` 而非错标），且修法与 findings 第 5 条（遍历去重）、第 6 条（快路径不白算）同属「把 `Tq` 优先的证据顺序推广到 `final` 恢复路径」，捆在一起做才不会来回改同一段。
- **复审条件**：`final` 恢复路径的证据模型统一批次；或出现「`final` 在真实框架上被系统性漏标」的报告。

---

## A40 — 嵌套展开只返回前半段字段、不标截断（`ffbcf5964` review 发现 3，**部分误报**）

- **裁决**：截断标记不修；「dump / interface 会多出新行」误报（2026-09-24）。`children` 注释过时属于文档缺陷，记在 [findings 发现 3（文档部分）](../../Roadmaps/2026-09-24-nested-field-extents-review-findings.md) 待修。
- **发现**：`NestedFieldOffsetTree.swift:153` 在第一个不是 `.computed` 的字段处 `break`，此前的字段已经追加进去，调用方拿到的是一段前缀，分辨不出它是否完整；审查认为这会让静态的 `--emit-expanded-field-offsets` 输出多出新行，而且没有测试。
- **复现 / 是否误报**：API 层面属实：main 上 `structChildren` 走 `resolver.computeStructLayout`，任何一个字段不可解就抛错，整组返回空；现在返回前缀。渲染层面是误报：`StaticFieldLayoutBackend.swift:86` 只把 `computedFieldOffsets` 里的顶层字段交给 `nestedFieldOffsetTree`（`:109`、`:159`），而顶层字段的偏移能算出，说明这个字段类型的整体布局已经解析成功，嵌套类型的每个字段都可解。实跑：fixture 的 `PartialHolder` 只有一个字段 `partial: Partial`（源码见 findings 的「复现环境」），`Partial` 中间字段的类型来自没有提供的依赖库，dump 里 `partial` 自己就是 `Field offset: unknown (type descriptor not found for ExtentDependency.DependencyOpaque)`，根本不展开。swift-decompiler（私有仓库，`SwiftMetadataProvider.storedFields`）同样只展开 `.computed` 的顶层字段。
- **与 main 基线对比**：本次的新行为。
- **为什么不修**：前缀里的偏移与大小都经证明；「截到第一个算不出的字段为止」与顶层 `AggregateFieldLayout.computedFieldOffsets` 是同一条规则；现有两个调用方都走不到；加截断标记要扩 public API，而没有消费者需要它。
- **复审条件**：出现直接对任意类型调用 `nestedFieldOffsetTree`、并把 `children` 当成完整字段表的消费者（例如按字段之间的空隙推断 padding）。

---

## A41 — 零大小字段的嵌套偏移从累加位置变成 0（`ffbcf5964` review 发现 4，**误报**）

- **裁决**：误报（2026-09-24）。
- **发现**：结构体展开从 `computeStructLayout`（`BasicLayout.compute` 对零大小字段报对齐后的累加位置）换成 `fieldLayout(ofStruct:)`（`accumulateFieldLayout` 报 0，`StaticLayoutCalculator.swift:403`），嵌套的零大小字段从「父偏移加累加位置」移到「父偏移」。审查认为 `NestedFieldOffset.offset` 因此出错，而且静态与 MachOImage 的展开输出会在泛型实例化上分叉。
- **为什么是误报**：编译器写进静态 metadata 的 field offset vector 对零大小字段本来就是 0。实测 fixture 的 `InnerWithMarker`（依次是 `leading: Int64`、`marker: EmptyMarker`、`trailing: Int32`，源码见 findings 的「复现环境」），它的 `$s10ExtentRoot15InnerWithMarkerVN` 偏移表是 `[0, 0, 8]`；dump 里 `MarkerHolder.inner` 展开出的 `marker` 在 8（父偏移 8 加 0）。新行为与编译器一致，也与顶层路径一致；main 上的嵌套路径反而与编译器不一致。它只和运行时实例化的泛型 metadata（`performBasicLayout` 报累加值）不同，这一点顶层路径早已接受。
- **与 main 基线对比**：嵌套路径是本次的新变化；顶层路径自 `cc12368e` 起就报 0。
- **既往修复 / 当时为什么这样做**：`cc12368e`（2026-07-13，value generic 与 parameter pack 阶段）让 `accumulateFieldLayout` 有意镜像 IRGen 的 `ElementLayout::completeEmpty`，注释写明与运行时实例化泛型的差异「对没有存储的字段没有影响」。这个理由今天仍然成立：零大小字段不对应任何内存访问，`byteWidth` 为 0 也不会与任何访问匹配。
- **复审条件**：出现依赖零大小字段偏移的消费者（例如按字段重建 key path，再与运行时的 `MemoryLayout.offset(of:)` 比对）。

---

## A42 — 公开入口默认把根的子字段当成无条件存储（`ffbcf5964` review 发现 5）

- **裁决**：不修（2026-09-24）。
- **发现**：`nestedFieldOffsetTree(forMangledTypeName:baseOffset:depthLimit:)` 以 `hasUnconditionalStorage: true` 起步（`NestedFieldOffsetTree.swift:64`）。调用方如果把枚举 payload 的类型当根传进来，子字段会带上 `byteWidth`，与 `byteWidth` 文档里「枚举 payload 分支及其后代没有无条件大小」相矛盾，而 API 没有办法表达「根本身就是条件存储」。
- **复现 / 是否误报**：API 层面成立，但现有调用方构造不出来：`StaticFieldLayoutBackend` 只对 struct / class 的已算出存储字段调用；swift-decompiler 只对 `.computed` 的顶层 struct / class 字段调用，另外还用父字段的范围再夹一次子字段的大小。
- **与 main 基线对比**：新 API（`byteWidth` 是本次新增的）。
- **为什么不修**：调用这个入口，本身就是在断言「这个字段在 `baseOffset` 处无条件存储」；为一个不存在的调用方加参数，等于扩 public API。
- **复审条件**：出现对枚举 payload 调用这个入口的消费者；届时加参数，或在文档注释里写明前置条件。

---

## A43 — `byteWidth == nil` 同时表示「未证明」与「条件存储」（`ffbcf5964` review 发现 6）

- **裁决**：不修（2026-09-24）。
- **发现**：`byteWidth` 为 `nil`，既可能是大小没被证明，也可能是枚举 payload 里的条件存储；子树的 `hasUnconditionalStorage` 又由 `byteWidth != nil` 推出（`NestedFieldOffsetTree.swift:247`），两个概念经一个 Optional 耦合在一起。
- **复现 / 是否误报**：当前没有行为差异。`accumulateFieldLayout` 给每个 `.computed` 条目都带上 `layout`，C 结构体校验的三条返回路径要么原样保留这些条目、要么整体降级为 `.unknown`，所以 `byteWidth != nil` 恰好等价于「无条件存储并且大小已算出」。swift-decompiler 对两种 `nil` 的处理也相同（都不参与按大小匹配）。
- **与 main 基线对比**：新 API。
- **为什么不修**：纯粹是可读性问题；把 `hasUnconditionalStorage` 显式传给 `makeNode`，可以在下次改这段代码时顺手做。
- **复审条件**：某条路径让 `.computed` 条目的 `layout` 为 `nil`；或者消费者需要区分「大小未知」与「条件存储」（例如想拿到 payload 的大小）。

---

## A44 — 换用 `fieldLayout(ofStruct:)` 之后嵌套展开多做工作（`ffbcf5964` review 发现 9，**误报**）

- **裁决**：误报（2026-09-24）。
- **发现**：`accumulateFieldLayout` 在第一个未解析字段之后，仍然逐个解析后续字段自身的布局；C 结构体多一次 descriptor demangle；每个嵌套结构体的字段记录读两次；而嵌套展开在第一个未知字段处就停。
- **为什么是误报**：① 「未解析之后继续解析」只在嵌套类型含有不可解字段时才发生，现有调用方走不到（见 A40）；② demangle 只对 C 结构体发生，每次一个 `demangleContext`；③ 字段记录读两次在 main 上就是这样（旧路径在 `computeStructLayout` 里读一遍，`structChildren` 再读一遍）。实测：swift-decompiler 同一配置下 20 个函数的完整对照，索引耗时 103.973 秒（改动前）与 103.991 秒（改动后）。
- **与 main 基线对比**：第 ③ 点是基线既有。
- **复审条件**：profiling 显示嵌套展开在大框架上的耗时占比可观。

---

## A45 — `NestedFieldExtentTests` 每个测试重编一次同一个 fixture（`ffbcf5964` review 发现 10）

- **裁决**：不修（2026-09-24）。
- **发现**：`tree(forFieldNamed:inStructNamed:)` 每次调用都跑一次 `xcrun swiftc`（一共 6 次），`.serialized` 让它们串行执行；`swiftc` 的 stderr 没有收进失败信息。
- **复现 / 是否误报**：属实，但代价很小：2026-09-24 在 `next`（`0748b372`）实跑，每个编译 fixture 的测试约 0.24 秒，整组 1.960 秒。stderr 没有重定向，会继承测试进程的 stderr，所以编译错误照样出现在 `swift test` 的输出里，只是不在 `#require` 的消息中。
- **为什么不修**：成本可以忽略；改成共享的懒编译 fixture，要引入跨测试的共享状态。
- **复审条件**：fixture 编译慢到影响整套测试的耗时；或者 CI 上出现只看得到 `#require` 消息、定位不了的编译失败。

---

## A46 — 默认值测试「同义反复」，缺前缀与零大小的回归测试（`ffbcf5964` review 发现 11）

- **裁决**：不修（2026-09-24）。
- **发现**：`manuallyCreatedNodesDefaultToUnknownExtent` 只钉了一个默认参数值；前缀截断与零大小偏移这两个行为变化没有测试。
- **复现 / 是否误报**：前半是误报：这个测试钉的是旧的四参数初始化调用仍能编译（审查对象的演进日志明确承诺了源码兼容），删掉默认参数它就编译不过。后半属实。
- **为什么不修**：这两个行为分别裁决为不修（A40）与误报（A41），现有调用方要么走不到、要么不受影响；前缀截断的测试可以随 findings 发现 3 的注释修改一起补。
- **复审条件**：A40 或 A41 被改判。

---

## A47 — 差异接口里私有声明自身的名字没有语义类型（`renderLeafName`，修 conformance 子句时横向排查发现，**基线既有**）

- **裁决**：不修（2026-09-25）。
- **发现**：diff / evolution 渲染器打印 `private` / `fileprivate` 类型或协议的声明头时，`SwiftDeclarationPrinter+Headers.swift` 的 `renderLeafName` 把叶子名 `(Name in _ABC)` 交给 demangler 的 `printSemantic(using: [.showPrivateDiscriminators])`。叶子是一个孤立的 `privateDeclName` 节点，外面没有实体节点，引擎给不出实体种类，整段是 `.standard`；非私有声明走 `TypeDeclaration(kind:, name)`，是 `.type(kind, .declaration)`。与 conformance 子句那处同类（私有名字丢语义类型，见 [TaskReports/2026-09-25-conformance-protocol-name-semantics.md](TaskReports/2026-09-25-conformance-protocol-name-semantics.md)），但 swift-demangling 那次修复（把实体种类带给被包裹的标识符）管不到这里——这里本来就没有实体。
- **复现 / 是否误报**：属实。路径：`SwiftDeclarationPrinter+DiffRendering` 给私有类型 / 协议传 `leafNameNode` → `renderLeafName` → `printSemantic` → 引擎对孤立 `privateDeclName` 调 `printName`，不带实体种类。
- **与 main 基线对比**：基线既有，`a9f325e0`（2026-06-20，diff 里显示私有判别符）引入时就是这样。
- **为什么不修**：没有消费方看得见。`swift-section diff` 的三种格式（inline / unified / markdown）只取 `.string`，没有颜色通道；RuntimeViewer 不使用 diffable / evolution 渲染器。修起来很便宜（包成 `TypeDeclaration(kind: kind, leafNameNode.printSemantic(using: [.showPrivateDiscriminators]).string)`，文本不变），但在有消费方之前，测试只能钉一个没人读的属性。
- **既往修复**：无。
- **复审条件**：任何消费方开始按语义类型渲染 diff / evolution 接口——`diff` 增加 `--color-scheme`，或 RuntimeViewer 接入差异视图。

---

## A48 — 进程内第一次改写私有类型的运行时名字时，为整个镜像建符号库且不回收（`_symbolic` 符号索引，0.20.0 发版审查发现）

- **裁决**：暂不修（2026-09-26），先测量。
- **发现**：`RuntimeTypeNameDemangling` 把运行时的 `AnonymousContext("$<地址>")` 改写成 `privateDeclName` 时，经 `InProcessContext.symbolicReferencePrivateDiscriminator(forAnonymousContextAt:)` 查 `AnonymousContextPrivateDiscriminatorIndex`。它底下的 `SymbolicManglingIndex` 取 `SymbolIndexStore.symbolicManglingSymbols(in:)`，要先把该镜像的整个符号库建出来，也就是把全部 Swift 符号 demangle 一遍。这些缓存只在认领该镜像的 `SwiftDeclarationIndexer` 释放、或者内存压力时才回收；运行时名字的改写本身也不缓存结果。
- **复现 / 是否误报**：机制属实，读码确认：`symbolicManglingSymbols(in:)` → `storage(in:)` → `buildStorageSweep`。代价没有测量。审查时还推测 iOS 设备 cache 的本地符号在不映射进进程的 `.symbols` 文件里，进程内建出来可能是一张空表，这一点没有核实。
- **与 main 基线对比**：新引入（`fe681d3c` / `8d2eb256`，2026-09-24）；main 不做这个改写。
- **为什么暂不修**：每个镜像只在进程内第一次遇到它的私有类型时付一次。RuntimeViewer 浏览的镜像本来就会建符号库，额外的代价主要落在「只出现在泛型实参里」的镜像上。没有测量数据就去改缓存策略（按镜像限额、LRU）是盲调。提案 0050 的决策日志接受了首次查询的代价，但没有讨论驻留多久。
- **既往修复**：无。
- **复审条件**：① 在 RuntimeViewer 里测到它明显拖慢首次显示或抬高常驻内存；② 核实 iOS 设备 cache 在进程内确实建出空表，那就应当在建库之前先判断镜像有没有本地符号。
- **追记（2026-12-22）**：条件 ② 的前半已从文件核实：iOS 15 至 27.2 的设备 cache 里，镜像的本地符号名全是 `<redacted>`，真名只在不映射进进程的 `.symbols` 文件里（MachOKitExtensions 提案 `device-cache-local-symbols`）。从文件读时已能取到真名；进程内建出的表有多空、代价多大仍没有在真机上测，裁决不变。

---

## A49 — 系统镜像里的私有类型名字带上鉴别符之后，ABI snapshot 的格式版本没有升（0.20.0 发版审查发现）

- **裁决**：不修（2026-09-26）：`ABISnapshotDocument.currentFormatVersion` 保持 5，在 0.20.0 的 changelog 里说明旧 baseline 要重建。
- **发现**：0.20.0 有几处命名变化会改变 snapshot 里的类型键：系统镜像里的 private 类型名字带上私有鉴别符（提案 0050 与它前面一批）、C 导入类型按 `TypeImportInfo` 定名（提案 0023）、另一个模块的 extension 里声明的类型打印成被扩展的类型。`ABISnapshotDocument` 的注释要求键的格式一变就升版本，让旧 baseline 明确报错，而不是悄悄误报。拿 0.19.0 存下的 snapshot 和新二进制做 `diff`，受影响的类型会报成「删除 + 新增」。
- **复现 / 是否误报**：属实，类型键的来源读码确认；没有实际拿旧 snapshot 跑一次 `diff`。
- **与 main 基线对比**：新引入（0.20.0 的命名变化）。
- **为什么不修**：变的是被命名的内容，不是键的格式。`currentFormatVersion` 历次升级（2 到 5）都是键的格式或 schema 变了；0023 与 extension context 那两处命名变化也都没有升。现在升版本会让所有旧 baseline 一律读不进来，包括完全不含受影响类型的。对用户来说，在 changelog 里知道「旧 baseline 要重建」就够了。
- **既往修复**：无。
- **复审条件**：再出现一次成批的命名变化，或者有用户反馈旧 baseline 误报。到时改为升版本，或者让 `diff` 在 snapshot 记录的 `generatorVersion` 与当前版本不一致时给出警告。

---

## A50 — 负的偏移交给 `address(forOffset:)`（MachOKitExtensions）同样会 trap（修负偏移读取时横向排查发现，**基线既有**）

- **裁决**：本批不修（2026-09-26），建议随 MachOKitExtensions 的下一个版本修。
- **发现**：`address(forOffset:)` 对独立文件算的是 `UInt64(vmaddr) + UInt64(offset)`，offset 为负时直接 trap。本库里约二十处调用：dump 的成员地址注释把成员符号的 `symbol.offset` 交给它（`ClassDumper`、`EnumDumper`、`StructDumper`、`ObjCImplementationClassDumper`），`sub_…` 名字与 witness 地址则来自相对指针算出的实现 offset（`ClassDumper`、`ProtocolConformanceDumper`、`ResilientWitness`）。这和本批修掉的两处读取（`SymbolicManglingIndex`、`ObjCImplementationClassIndex`，`5d44a0e0`）是同一类问题：二进制给出的值没有检查正负就转成无符号数。
- **复现 / 是否误报**：机制属实，读码确认。需要一个值 `≥ 2^63` 的 Swift 成员符号，或者一个指向镜像起点之前的相对指针；没有构造样本。
- **与 main 基线对比**：基线既有，0.19.0 的 dump 已经这样调用。
- **为什么本批不修**：根在另一个包。正确的修法是让 `address(forOffset:)` 对任何 offset 都给出结果（按位回绕相加），或者返回可失败的值，都要发 MachOKitExtensions 的新版本再抬下限；在本库二十处调用点逐个加判断只是绕开它。输入必须是畸形二进制才会触发。
- **既往修复**：同一类问题修过：PR #103 review M3（`00d81c69`，符号名的几何超出预算时跳过而不是 trap）；本批的 `5d44a0e0`。
- **复审条件**：MachOKitExtensions 下一次发版时一起修，并在本库加一条链接畸形二进制的回归测试（`MalformedSymbolValueTests` 的 fixture 可以复用）。**追记（2026-09-27）**：MachOKitExtensions 0.1.2 只修了 A51，用户决定这次不带 A50，顺延到 0.1.2 之后的下一个版本。**追记（2026-12-04）**：已在 MachOKitExtensions 修掉（它 2026-12-04 代码库体检第 9 条）：`address(forOffset:)` 改为按位相加，任何偏移都有答案，负偏移落在镜像起点之前；回归测试是那边的 `NegativeOffsetTests`。本库这边的调用点不用改，随依赖的下一个版本生效。

---

## A51 — 不在 dyld shared cache 里的进程内镜像被当成 cache 镜像（MachOKitExtensions 的 `MachOImage.cache` 只查下界，0.20.0 发版验证时发现，**基线既有，2026-09-27 已修**）

- **裁决**：**已修**（2026-09-27）。MachOKitExtensions 0.1.2 改为按 mach header 的 `MH_DYLIB_IN_CACHE` 标志判断，本库下限抬到 0.1.2。2026-09-26 的原裁决是「本批不修，与 A50 一起随 MachOKitExtensions 的下一个版本修」；用户次日指示先把它修掉，A50 仍按原裁决处理。
- **发现**：`MachOImage.cache` 只要镜像地址 `ptr ≥ sharedRegionStart` 就返回当前 cache，不检查镜像是否真的落在 cache 的映射范围里，也不看 `MH_DYLIB_IN_CACHE` 标志。一个不在 cache 里、却被加载到共享区起点之上的镜像会被当成 cache 镜像。
- **影响（2026-09-27 复查，更正原条目）**：原条目说「它不只给出错的值，还能让进程内读取的宿主崩溃」，这是错的。库代码里（含 MachOObjCSection 0.8.106）进程内镜像的这个判定只经 `address(forOffset:)` 用来算**显示用**的地址：Swift 成员的地址注释、dump 的 `sub_…` 名字与 witness 地址、ObjCMetadataSource 的 IMP 地址。误判时这些地址算成「镜像的实际地址 − cache 的 slide + offset」，是没有意义的数（那次测试里本应显示 `0x4FC18`，会显示成 `0x7050F0FC18`）。类型、字段、布局按镜像头部的指针直接读，不经过这个判定，不受影响，也不会因此崩溃。读错值和 SIGBUS 都发生在测试辅助代码 `BaselineFixturePicker.protocolRecord_first(in: MachOImage)`（`MachOFixtureSupport`，不是发布的 product）里：它按这个判定把读取 offset 算成 `section.address − sharedRegionStart`。
- **复现 / 是否误报**：属实。0.20.0 发版分支第一次全量测试里 `ProtocolRecordTests` 三条失败：`offset()` 报 `fromFile → 326680`、`fromImage → -6442124264`，两者正好相差 `0x180000000`（宿主 cache 的 `sharedRegionStart`），另外两条随之报 `.requiredNonOptional`；单独跑三次都通过。第二次全量测试里同一条测试让进程 SIGBUS（`KERN_PROTECTION_FAILURE`）：崩溃报告里 fixture 加载在 `0x70627cc000`，宿主 cache 在 `0x19190c000–0x34b41c000`，出错地址 `0x6EE281BC18` 正好等于 `0x70627cc000 − 0x180000000 + 0x4FC18`，落在一片 384 GB 的禁止访问区里。平时不在 cache 里的镜像加载在主程序附近的低地址：本机 93 份带镜像列表的崩溃报告里，只有这个全量测试进程出现过加载在 `0x180000000` 以上的非 cache 镜像。
- **与 main 基线对比**：基线既有。MachOKitExtensions 0.1.1 起就是这样，0.19.0 依赖的也是它。
- **既往修复**：无。这段判断在 2026-08-10 拆出 MachOKitExtensions 时原样搬过去。同一个崩溃在 2026-09-09 的全量测试里出现过一次，当时被判为并行测试的环境抖动，没有追到根因（[TaskReports/2026-09-09-type-import-info-identity.md](TaskReports/2026-09-09-type-import-info-identity.md)）。
- **修复与回归测试**：MachOKit 自己判断进程内镜像是否在 cache 里时看的就是这个标志（`MachORepresentable` 里的平台判断），MachOObjCSection 的 `objcImageIndex`、本库的 `ObjCAncestorResolver` 也一样；横向排查的结果是，全栈只按地址判断的写法只有这一处。回归测试 `MachOImageCacheMembershipTests`（`Tests/MachOCachesTests/`）把测试 bundle 自己的 header 和 load commands 复制到 shared region 之后的地址：修复前（0.1.1）两条重定位用例失败（被判成 cache 镜像，地址报成 `0x6FEE6F8000` 而不是 `0x4000`），修复后通过；这个套件已加入 CI 过滤器。

---

## A52 — `argumentCandidatePathSpecializesNonGenericCandidate` 时好时坏：`.candidate(Int)` 与 `.metatype(Int.self)` 特化出两份 metadata（0.21.0 发版 CI 发现，**基线既有，2026-09-29 已修**）

- **裁决**：**已修**（2026-09-29）。根因是测试按 `currentName == "Int"` 挑候选，会挑到库里一个函数局部类型；测试改为按全名挑，库不动。当天早些时候的原裁决是「暂缓修，断言先用 `withKnownIssue(isIntermittent: true)` 包住」（用户在「再重跑一次 / 先标成已知问题 / 现在就查」里选了第二个），发版之后接着查到了根因，包装已去掉。
- **发现**：`GenericSpecializationTests.swift` 里这条断言要求两条路径拿到同一个 `TestSingleProtocolStruct<Int>` metadata 指针，时常拿到两份。0.21.0 发版当天 debug 下 1 过 3 挂：本地两次、PR #127 两次失败，PR #128 的验证 run 通过。它连续两次卡住了发版 PR 的 CI。
- **根因**：
  - 这组测试的索引器会索引测试程序本身（`MachOImage.current()`），库代码是静态链接进去的，所以库里的类型也会成为特化候选。
  - 2026-09-20 的 `4c8643c0` 在 `ObjCMemberApplication.inferFromSelectorNames(...) -> Int` 的函数体里声明了 `enum MemberKey: Hashable`。它打印出来是 `MemberKey #1 in static SwiftDeclaration.ObjCMemberApplication.inferFromSelectorNames(...) -> Swift.Int`。
  - `currentName` 取的是打印名按 `.` 切开后的最后一段，所以这个局部类型的 `currentName` 是 `Int`。
  - `A: Hashable` 的候选里于是有两个 `currentName == "Int"`：`Swift.Int` 和 `MemberKey`。候选列表的顺序来自 `ConformanceProvider` 里的 `Set`，每个进程都不一样。排到 `MemberKey` 时测试特化出的是 `TestSingleProtocolStruct<MemberKey>`，和 `.metatype(Int.self)` 那份自然不同。
- **更正原条目**：原条目说「fixture 里没有第二个叫 `Int` 的类型，所以不是测试挑错了候选」，推测是「两条路径给 `Hashable` 用了不同的 witness table」。两句都错了：挑错的正是候选，只是那个类型不在 fixture 里，而在测试程序自己链接的库代码里；witness table 不同只是因为类型本身就不同。
- **复现 / 是否误报**：属实。临时探测测试准备好索引器后，在同一进程里循环 40 次比较两条路径：每次候选里都有这两个 `Int`，其中 1 次挑中了 `MemberKey`（它的 metadata 是 `0x1161600f8`，`Swift.Int` 是 `0x1f77118d8`）。此前的记录是 2026-09-23 单独跑 4 次挂 2 次；加上 `withKnownIssue` 后单独跑 6 次，4 次记为已知问题。
- **与 main 基线对比**：基线既有。触发它的局部类型 `4c8643c0` 在 main 上；`currentName` 的写法从 2025 年就是这样。main 的 CI 此前几次通过是碰巧。
- **修复**：
  - 按用户的界定，`currentName` 是给 dump/interface 的类型、协议声明用的，不是给测试查找定义用的，所以库不改，改测试。
  - `GenericSpecializationTests.swift` 里挑 `Int` / `Array` / `Dictionary` 候选的 14 处改为按全名（`Swift.Int` 等）比较。
  - 按短名查定义、比较名字集合的其余 13 处（6 个文件共 27 处），改用新加的测试专用方法 `DefinitionName.declaredNameForTesting`（`Sources/TestSupport/MachOTestingSupport/`）。它从节点读声明本身的名字，依次处理 `.identifier`、`.localDeclName`、`.privateDeclName`，不认识的形状退回完整打印名，让短名比较失败而不是误配。
  - `AGENTS.md` 写测试一节加了一条规则。
- **回归测试**：
  - `DeclaredNameForTestingTests` 用 `$s4Main3fooSiyF9MemberKeyL_OD`（打印为 `MemberKey #1 in Main.foo() -> Swift.Int`，与出事的候选同形）断言新方法取到 `MemberKey`，同时断言 `currentName` 在同一个节点上是 `Int`，把这个差别钉住。
  - 原测试去掉 `withKnownIssue`，恢复成普通断言；按全名挑候选之后，结果不再取决于候选顺序。
- **既往修复**：`325a0b10`（2026-05-02）把候选从「第一个非泛型候选」固定为按 `currentName` 匹配 `Int`，当时库里还没有叫 `Int` 的局部类型，这种写法是安全的；直到 `4c8643c0` 加了那个局部 enum，它才开始误配。测试由 `dea51656` 引入。
- **遗留**：
  - dump/interface 打印的声明里如果出现函数局部类型，`currentName` 会把它显示成外层函数签名的尾巴。库代码里目前没有调用它，影响待查。
  - 上游 swift-demangling 的 `Node.identifier` 同样不认 `.localDeclName`。
  - `MemberKey` 这个候选的镜像路径是空字符串，原因没查。

---

## A53 — 等另一个线程跑完某个定义的索引时，不把自己的优先级借给它（PR #131 review 发现 9）

- **裁决**：不修（2026-10-08）。
- **发现**：`DefinitionIndexing`（`Sources/Declaration/SwiftDeclaration/Components/Definitions/DefinitionIndexing.swift`）让第二个要索引同一个定义的调用者在 `SharedCacheBuildPromise.wait()` 上阻塞，底层是 `NSCondition`，不会把等待者的 QoS 借给正在跑索引的线程。RuntimeViewer 在 `.utility` 上建 Find 语料，用户恰好点开语料正在索引的那个类型时，前台的打印要等后台线程跑完。
- **复现 / 是否误报**：机制属实，读码确认。没有实测延迟；单个定义的索引通常是毫秒级。
- **与 main 基线对比**：PR 新引入。改前每个调用者各自索引同一个定义，那是数据竞争，也正是 PR 要修的问题。`SharedCache` 的并发构建用的是同一个 promise，一直是同样的取舍。
- **为什么不修**：代价没观察到，修法却不小：要在 promise 里记下构建线程，等待前用 `pthread_override_qos_class_start_np` 借出优先级、等完调 `_end_np`，还要处理构建线程在等待开始前已经退出（`pthread_t` 失效）的情况。
- **既往修复**：无。
- **复审条件**：RuntimeViewer 出现能感觉到的「点开一个类型要等」。到时在 `SharedCacheBuildPromise` 里做，`SharedCache` 一起受益。

---

## A54 — 嵌套字段偏移的进程级缓存会记住「这个字段类型解析不出」（PR #131 review 发现 12，**有意设计**）

- **裁决**：本库不修（2026-10-08），转 RuntimeViewer。
- **发现**：`NestedFieldOffsetLevelMemo`（`Sources/Output/SwiftDeclarationRendering/NestedFieldOffsetLevel.swift`）按 metatype 记下展开树的每一层，「当时哪些字段类型解析不出」也一起记住。宿主之后加载了定义那个类型的镜像，缓存仍说解析不出，展开树在那里停下。
- **复现 / 是否误报**：属实，是设计本身的取舍，提案 [0067-nested-field-offset-memoization](../Evolutions/0067-nested-field-offset-memoization.md) 已写明，并判断为近乎理论。review 没有在 AppKit、SwiftUI、WebKit、Xcode IDE 框架里找到实例。
- **与 main 基线对比**：PR 新引入（记忆化本身是这个 PR 的一部分）。
- **为什么不修**：库不知道宿主进程什么时候加载了新镜像（库不注册 dyld 回调），所以清除入口 `RuntimeFieldLayoutMemo.removeAll()` 交给宿主，在加载镜像之后调用。
- **转 RuntimeViewer**：它的 find-navigator 分支只在自己 `dlopen` 之后（`DyldUtilities.loadImage(at:)`）调用 `removeAll()`，被检查的进程自己加载的镜像不会触发。`DyldUtilities.observeDyldRegisterEvents()` 写了 dyld 加载镜像的回调，但从没被调用；那边要注册这个回调，在回调里调用 `removeAll()`。
- **既往修复**：无。
- **复审条件**：真实框架里出现「宿主后加载的镜像让一棵展开树变短」的实例，或者 RuntimeViewer 注册回调之后仍有残留。

---

## A55 — 嵌套泛型类型的约束 extension 里的类型，在线特化的 `typeName` 与类型头不是同一个名字（PR #131 review 发现 10 的一部分，**有意设计**）

- **裁决**：不修（2026-10-08）。发现 10 的另一部分（算类型名失败时静默退回扁平名）已修，见 [Roadmaps/2026-10-08-pr131-review-findings.md](../../Roadmaps/2026-10-08-pr131-review-findings.md) 第 10 条。
- **发现**：`extension Outer.SecondMiddle where … { struct DeepConstrainedInner<C> }` 这类类型在线特化之后，`typeName` 按层绑定实参，类型头印的却是运行时 metadata 的名字。运行时只给被扩展类型最内层的列表换实参，把全部实参塞进 `SecondMiddle` 的列表、`Outer<A>` 保持未绑定。
- **复现 / 是否误报**：属实；提案 [0069-offline-generic-specialization](../Evolutions/0069-offline-generic-specialization.md) 的决策日志（2026-10-01「嵌套泛型的约束 extension 里的类型，实例化名字按层绑定，不照搬运行时」）写明这是有意的差异，[OfflineGenericSpecialization.md](OfflineGenericSpecialization.md)「实例化类型名」一节也有说明。
- **与 main 基线对比**：PR 新引入（在线特化的 `typeName` 是这个 PR 改成按层绑定的）。
- **为什么不修**：运行时拼出的名字不对应任何实例化。`typeName` 是 RuntimeViewer 侧边栏的显示名和标识，按层绑定的才是对的；类型头取 metadata 的名字是两条路径共有的做法，离线路径的类型头因此与在线逐字节相同。
- **既往修复**：无。
- **复审条件**：RuntimeViewer 需要两者一致，比如拿类型头的文字去匹配 `typeName`。

---

## A56 — 嵌套 `.boundGeneric` 实参链的请求构建次数随深度平方增长（PR #131 review 顺带项）

- **裁决**：不修（2026-10-08）。
- **发现**：离线特化每遇到一层 `.boundGeneric` 实参，`staticBoundGenericOutcome`（`GenericSpecializer+StaticSpecialization.swift`）为这一层建一次内层请求（`makeInnerContext` + `makeRequest`），再让内层 specializer 的 `internalValidate` 校验，而 `internalValidate` 又把更深各层的请求重建一遍。深度为 d 的实参链因此要建约 d(d+3)/2 次请求（review 的计数）。`staticBoundGenericOutcome` 注释里的「随深度线性增长」说的是实参解析，不含校验。
- **复现 / 是否误报**：属实，读码确认。
- **与 main 基线对比**：离线路径是 PR 新增的；在线路径的 `internalValidate` 递归建请求是既有写法。
- **为什么不修**：实际的嵌套很浅（RuntimeViewer 的 UI 里用户一层一层手选，`[[Int]]` 这种已经少见），`maxBindingDepth` 也给了上限。要省掉重复，得让校验与解析共用同一份内层请求，改动两条路径的结构。
- **既往修复**：无。
- **复审条件**：出现需要深层嵌套实参的调用方，或者 profiling 显示特化耗时主要花在重建请求上。

---

## A57 — 测试支持里共享的 fixture 索引器在并行套件下会被重复构建（`GenericSpecializationFixtureIndexers`，PR #131 review 顺带项）

- **裁决**：不修（2026-10-08）。
- **发现**：`GenericSpecializationFixtureIndexers`（`Sources/TestSupport/MachOTestingSupport/`）是一个 actor，`runtime()` / `offline()` 先查缓存，没有就新建索引器、`await indexer.prepare()`，之后才存进属性。actor 在 `await` 处可重入，几个套件同时第一次调用时各建一份。
- **复现 / 是否误报**：属实，读码确认（actor reentrancy）。
- **与 main 基线对比**：PR 新增的测试支持代码。
- **为什么不修**：只多花测试时间和内存，每一份都是完整的索引，结果正确，不影响任何断言。
- **既往修复**：无。
- **复审条件**：测试变慢或内存占用成为问题时，改成存一个 `Task`，让后到的调用者等它。

---

## A58 — 离线 `specialize(with:in:)` 只按描述符偏移核对特化结果属于哪个类型（PR #131 review 顺带项）

- **裁决**：不修（2026-10-08）。
- **发现**：`TypeDefinition` 的离线 `specialize(with:in:)` 经 `makeStaticallySpecializedDefinition`（`Sources/Declaration/SwiftSpecialization/TypeDefinition+Specialization.swift`）只比较定义自己的描述符偏移和 `StaticSpecializationResult.typeDescriptor` 的偏移，注释假定两者来自同一个文件。把另一个文件里偏移恰好相同的类型的特化结果传进来，也会被接受，特化出的定义带着别的类型的名字和 binding。
- **复现 / 是否误报**：属实，读码确认；只有把一个文件的特化结果交给另一个文件的定义，也就是误用 API，才会碰到。
- **与 main 基线对比**：PR 新增。在线路径按 metadata 的描述符核对，metadata 来自本进程，没有跨文件的问题。
- **为什么不修**：正确的用法（同一个 specializer、同一个文件）不会触发。要彻底防住误用，得让结果带上镜像身份（文件 URL 加 UUID，或 `SharedCacheKey`），改的是公开的结果类型。
- **既往修复**：无。
- **复审条件**：RuntimeViewer 的离线模式里出现多个文件的特化结果混用的路径，或者以后给 `StaticSpecializationResult` 加镜像身份时一起做。

---

## A59 — PR #131 review 中被核验驳回的四条候选（**误报**）

- **裁决**：误报（2026-10-08，review 时各有一个核验 agent 读码与编译器源码后驳回）。登记在这里，下次 review 对照跳过。
- **一、打印器改了「extension 里的协议」的默认实现扩展的打印位置，会让 RuntimeViewer 或库内的使用方丢掉这些扩展**：不成立。`SwiftDeclarationPrinter.swift` 只在 `parent` 与 `extensionContext` 都为空时把默认实现扩展接在协议后面，这是提案 [0068-nested-definition-regions](../Evolutions/0068-nested-definition-regions.md) 有意改的契约；库里唯一调用 `printProtocolDefinition` 的 `SwiftInterfaceBuilder` 在顶层区块按同一条件补上（diff / evolution 只打印协议头，扩展整桶另印，从不依赖打印器接在后面；dump 不走这个打印器）。RuntimeViewer 那边被点名的分支在跳过之后紧接着又把同一桶扩展无条件追加了一次，所以不丢；与本 PR 配套的是它的 `feature/find-navigator`，用的条件与这里相同。（本轮另修的第 4 条是另一回事：协议在第五块才被索引，第四块读到的列表是空的。）
- **二、离线特化把 `.metadata` 实参当指针用，文件里读出的 `Metadata` 会成野指针**：不成立。离线 `specialize` 的文档（`GenericSpecializer+StaticSpecialization.swift` 开头）与 [OfflineGenericSpecialization.md](OfflineGenericSpecialization.md) 都写明 `.metatype` / `.metadata` / `.specialized` 是宿主进程自己的类型；`.specialized` 的 `metadata()` 先从内存读 kind，只可能是已经解引用过的进程内地址。在线路径对 `.metadata` 一直有同样的前提，误用时同样会崩，不是本 PR 引入的新风险。
- **三、特化后的泛型 enum 跳过解析不出的 payload，会算出错误的 Enum Layout**：不成立。`RuntimeFieldLayoutBackend` 在打印布局前用 value witness table 的 size 交叉校验（`impliedTotalSize` 与 `typeLayout.size` 不等就不出注释），这条校验是 `12232bee` 专门为这类缺口加的，对特化的泛型 enum 同样生效；跳过 payload 只会让注释消失，不会印出错的布局。非泛型 enum 在基线上就这样跳过。
- **四、`GenericParameterDepthLayout` 跳过匿名上下文，让泛型方法的 opaque 描述符层号算错、thunk 名字跟着错**：不成立。层结构确实把方法的参数与 opaque 参数并成一层，但 kind-9 thunk 的实参缓冲只按命名声明的签名绑定（编译器 `AbstractMetadataAccessor::emit` 取 `O->getGenericSignature()`），不含 opaque 参数；两种层结构只在第三个字及以后不同，那里放的是 witness table，从不被命名。基线用 `AccessorThunkOwnerLayout(genericContext:)` 算出的是同一个结构，PR 只是把计算挪了位置。
- **四的复审（2026-10-31）**：结论不变，前提的描述过时了。opaque 描述符的层布局已改由 `GenericParameterDepthLayout.make(forOpaqueType:genericContext:in:)` 计算（[ProjectEvolutionLog](ProjectEvolutionLog.md) 第 118 节）：匿名上下文增加参数也开一层，方法的参数与 opaque 参数各占一层，不再「并成一层」。就这一条说的泛型方法而言，thunk 实参的命名不受影响：实参缓冲仍只含命名声明的参数，它们在两种结构下的坐标相同。但「跳过匿名上下文无害」只在泛型方法上成立：Debug 构建里属性的 opaque 类型挂在一个带着类型泛型签名、父级却是类型父级的匿名上下文下，跳过它就找不到类型，provider 给约束定的层号与 opaque 改写给实参的分层都会算错，RuntimeViewer 的 Debug 构建因此 trap，这次一并修掉。
- **既往修复**：无。
- **复审条件**：上面任何一条的前提被改动——打印器或 RuntimeViewer 改了追加扩展的条件；离线特化开始接受文件里读出的 `Metadata`；enum 布局的 size 交叉校验被拿掉；thunk 的实参缓冲开始带 opaque 参数。

---

## A60 — 局部类型的上下文让三处整树搜索可能读错成员：`final` 恢复的 `Tq` 兜底、上游 `identifier`、变量的代表节点（局部类型名字提案横向排查发现）

- **裁决**：三处都不修（2026-10-11）。
- **背景**：局部类型的名字里带着声明它的函数、闭包或访问器（提案 [0062-local-type-context-names](../Evolutions/0062-local-type-context-names.md)）。成员符号的节点以上下文为第一个子节点，前序遍历的整树搜索因此会先进入上下文，拿到外层声明的节点。同一批里能变红的五处已经修掉（conformance 成员的分类与去重、主体里合成成员的去重、`@dynamicMemberLookup` 推断、匿名参数的标签、`static` 存储属性的存储符号被读成 getter），下面三处判为不修。
- **一、`final` 恢复的第四道门**：`TypeDefinition.recoverFinalMembers`（`TypeDefinition+FinalRecovery.swift`，`Tq` 符号那段）把每个 method descriptor 符号读成成员名时，先对整棵树做 `first(of: .function)`，找不到才找 `.variable`、`.subscript`。局部 class 的属性访问器 descriptor（`method descriptor for sides.getter … in Shape #1 in Holder.shape(_:)`）会被读成外层函数名 `shape`，而不是 `sides`。
  - **复现 / 是否误报**：机制属实。`-Onone` 编出的局部 class 带着 `Tq` 局部符号，`nm` 可见。但输出层面复现不出来：这道门只在成员与 descriptor 连不上时起作用，而局部 class 的成员靠同一批 `Tq` 符号按节点连接（`ClassDispatchLookups.methodDescriptorLookup`），不受 ICF 影响，总是先连上；`-O` 构建会把局部 class 的属性去虚化，连 `Tq` 符号都不生成。
  - **与 main 基线对比**：代码是基线既有的。基线里局部 class 的名字是错的，descriptor 按节点匹配不到，这处走不到；本分支让名字对上之后才可达，但仍被节点连接挡在前面。
  - **为什么不修**：造不出修复前会失败的测试。修法是现成的：按查询的成员种类分别取 `.function` / `.variable` / `.subscript`，对普通 class 结果不变。
  - **既往修复**：无。第四道门来自提案 0006 的 ICF 回归（issue #106，`FinalKeywordICFRegressionTests`），当时只考虑了普通 class。
- **二、上游 swift-demangling 的 `DemanglingNode.identifier`**：第二个子节点不是标识符时（运算符函数、下标），它在整棵树里找，任意位置的运算符优先。局部类型声明在一个运算符函数里时，类型自己的运算符成员会读成外层运算符的名字。
  - **复现 / 是否误报**：读码确认，没有构造样本。外层声明只要不是运算符函数就不会触发：外层是普通函数时，标识符的优先级低于运算符，仍然返回成员自己的运算符。
  - **与 main 基线对比**：基线既有；同样是局部类型名字对上之后才可达。
  - **为什么不修**：根在上游包，触发条件极少见，本仓库所有调用点都按名字比较，读错只影响这一种写法。
- **三、`DefinitionBuilder.variablesProduct` 挑变量的代表节点**：从一个属性的访问器符号里挑「是 getter、或不是访问器」的第一个，判断仍用整树的 `contains(.getter)`。局部类型声明在 getter 里时，每个访问器都含上下文的 getter，于是挑的是第一个符号，不论它是什么。
  - **复现 / 是否误报**：机制属实，输出层面复现不出来。符号表里 getter 总排在 setter、modify 和存储符号前面，挑出来的就是 getter；代表节点只用来打印声明，getter、setter、存储符号打出来的声明也一样。
  - **与 main 基线对比**：代码是基线既有的，同样是局部类型名字对上之后才可达。
  - **为什么不修**：造不出会变红的测试。同一处的访问器种类（`accessorKind`）已经修掉，那个读错会把 `static` 存储属性印成计算属性。
- **复审条件**：节点连接不再先于第四道门（`methodDescriptorLookup` 的建键方式改了）；出现了局部 class 被误标 `final`、运算符函数里的局部类型成员名字读错的实例；或者局部类型的属性以 setter 之类的节点出现在声明、ABI 键里。

---

## A61 — 持锁时 demangle 的五处：打印器的一次性建表、静态布局 provider、关联类型成员投影、property wrapper 目录、ObjC 祖先解析（「持锁时 demangle」横向排查）

- **裁决**：五处的锁都不改（2026-10-11）。排查中发现的入口漏包已修，见第三处。第四处 2026-10-13 因并行打印下的实测排队改判为修，见第四处。
- **背景**：审查提案 [0063-private-declarations](../Evolutions/0063-private-declarations.md) 时，它的 index 持锁读名字，违反 AGENTS.md 当时的「Do not hold a lock across a demangle」。这条规则来自 [NodeStoreMigrationOpenIssues 第 9 条](NodeStoreMigrationOpenIssues.md)：在 512 KB 栈的线程上，每次 demangle、打印都要切到大栈线程、用信号量等结果；持锁时这样一等，所有等这把锁的线程都排在后面。危害要两个条件同时成立：调用方在小栈上，并且有别的线程在等同一把锁。横向排查找到下面五处同样的写法，外加 `IndexerConformanceProvider.classHierarchy()` 一处。后者 RuntimeViewer 从 actor 里同步调用，已修：缓存没命中时先切一次大栈，再在大栈上取锁建表（`ClassHierarchyBuildStackTests`）。规则因此改写成「持锁时 demangle 不许切线程」：要么已经在大栈上（`LargeStackTaskExecution.run` 包过的入口里，或者取锁前先 `StackSafeExecutor.withLargeStack`），要么锁外 demangle、锁内 insert-if-absent。下面五处靠的是入口的执行器：库内和 RuntimeViewer 的调用都经包过执行器的 async 入口进来，macOS 15 起在 16 MB 栈上执行，持锁期间不切线程。
- **一、`SwiftDeclarationPrinter` 的两次建表**（`SwiftDeclarationPrinter.swift:93` 的 `@_rawLayout` 存储表、`:118` 的静态布局 provider）：都是 printer 实例上的 `@Mutex`，第一次用到时在锁内建表，命中也拿同一把锁。`:93` 对每个 `__swift5_builtin` 描述符做一次 `demangleType`；`:118` 对 `MachOFile` 建依赖闭包，要把根镜像的全部描述符 demangle 一遍（`MachOImage` 直接返回 nil）。唯一入口 `printTypeDefinition` 已包执行器。
- **二、`MachOFileStaticFieldLayoutProvider`**（`StaticFieldLayoutProvider.swift:129` 的锁，11 个查询方法每次都拿）：底层计算器的 memo 不是线程安全的（`:124-126` 的注释），所以每次查询都在锁内算；懒加载依赖镜像时，会在锁内把整个依赖镜像 demangle 一遍。只服务 `MachOFile`。异步入口（打印、dump）已包执行器。同步的 public 入口有 provider 自己的方法、`MachOFile.precomputedStaticAggregateFieldLayout` 和 `MachOFile.renderFieldOffsets`，库内和 RuntimeViewer 都没有从小栈调用。
- **三、`DependentMemberProjection`**（`:44` 每个镜像一份 entry 的锁，`:61` 按文件登记的锁）：每次关联类型成员投影都拿 entry 锁，锁内做 `demangleType`，懒加载依赖镜像时要把整个镜像 demangle 一遍；文件那把锁在没命中时建依赖闭包。异步入口有 opaque 类型改写（经 `printTypeDefinition`）、`AssociatedType.dump` 和 `SwiftDeclarationIndexer.prepare()`，都已包执行器。
  - **排查中发现的入口漏包（已修）**：`TypeDefinition.specialize(...)` 的四个 async 重载（运行时两个、离线两个）没有包执行器。RuntimeViewer 在 actor 里调用其中一个（`RuntimeSwiftSection.swift:935`）。当某个 fixed 参数的 same-type 右侧代换后带 `dependentMemberType` 时，这条路会经 `GenericInstantiation` 在 512 KB 栈上拿这把锁，并逐次切线程。本批把四个重载都包上了 `LargeStackTaskExecution.run`（`SpecializationEntryPointExecutorTests`），和其它 async 入口一致。
  - 同步的 `GenericSpecializer<MachOFile>.specialize(_:with:)` / `staticPreflight` 也会走到这里，只服务 `MachOFile`。
- **四、`PropertyWrapperTypeCatalog`**（`:140`，每个镜像一个 catalog）：每次查询都拿锁。没命中时在锁内 demangle 导出符号名（`:173`），第一次没命中还要建依赖闭包。入口是 `TypeDefinition.index(in:)`，调用方都在已包的入口里，包括打印、索引，以及 diff 和 evolution 渲染。同步 public 入口 `evidence(forWrapperCandidate:)` 没有人从小栈调用。
  - **改判为修（2026-10-13，提案 [0065-faster-lazy-definition-indexing](../Evolutions/0065-faster-lazy-definition-indexing.md)）**：本条只考虑了「切线程时排队」，没有考虑长临界区本身。RuntimeViewer 的 Find 语料在一个镜像上 4 路并行打印，调用方都在大栈上、一次也不切线程，但锁里做的是根镜像加整个依赖闭包的导出表搜索，别的线程连已有结论的前缀都要排队：Release 采样里这把锁的等待占语料时间约 8%。锁现在只包结论缓存的读与写，搜索与 demangle 在锁外，并发的首次查询各算各的、先写入者胜；依赖闭包用另一把锁只建一次。`PropertyWrapperTypeCatalogLockTests` 在旧写法下 10 秒超时失败、新写法通过。其余四处的裁决不变，第五处 `ObjCAncestorResolver` 同样是「持锁建闭包」，进程内场景下它的类别扫描跳过 cache 内的全部镜像，开销主要是第一次建闭包，已随 `InProcessDependencyLocator` 改为查表而变小，先不改锁。
- **五、`ObjCAncestorResolver`**（`:92`、`:133`，每个镜像一个 resolver）：原先列为疑似，核实属实，但有条件。依赖镜像的 `ObjCClassMethodIndex` 存储（进程级、按镜像共享）第一次建的时候，会在锁内给每个 Swift 类 demangle 一次限定名（`ObjCClassMethodIndex.swift:444` → `NodeTypeNaming`）。入口经 `index(in:)`、`prepare()` 和 `Class.dump`，都已包执行器。同步 public 入口是 `ObjCMembers.table(forSwiftClassQualifiedName:in:)`。
- **复现 / 是否误报**：五处的机制都属实。输出层面复现不出：结果不会错，只会在「小栈调用 + 有人等锁」时多等。第三处的漏包修掉之后，库内和 RuntimeViewer 的调用路径都不满足第一个条件。
- **与 main 基线对比**：五处的锁在 main（0.22.0）上都有。第二处按 binding 查询的四个方法和 `projectingConcreteMembers` 来自离线特化（`b72638f8`、`5308fa1a`），main 上没有。第三处的漏包入口里，运行时的两个重载 main 上就有；从它们走到这把锁的那一步（`GenericInstantiation`，`6c35e8c4`，2026-10-08）main 上没有。
- **为什么不修**：
  1. 第一个条件不成立：调用都经包了执行器的入口进来，macOS 15 起持锁期间不切线程。macOS 15 以下没有执行器，这些路径上每次 demangle 不管有没有锁都要切线程，锁不是额外的代价。
  2. 第二、三处的同步入口只服务 `MachOFile`。同一个 `MachOFile` 本来就不支持并发读（MachOKit 的读取共享一个 `FileHandle`），所以没有并发等锁的线程。
  3. 第二、三处的锁保护的是不线程安全的计算器 memo。要把 demangle 挪出锁，得把计算器改成线程安全的，代价大，而收益只在上面两个条件同时成立时才有。
- **既往修复**：无。规则来自第 9 条（`lateDemangledNode`，2026-08-03 修）。第一处 `:118` 的锁（`7ebed7d3`，2026-06-24）是专门为防止并发重复建表加的；第二处的锁随读取器特化引入（`1af4ea24`，2026-06-22）。其余几处（`268159bd`、`72b5c5f6`、`01fe2f82`、`758314ff`）都写在规则进 AGENTS.md（2026-09-14）之后，从写法看，当时把规则理解成了「所有查询都要拿的锁」。
- **复审条件**：有宿主在协作线程或 libdispatch 线程上并发调用上面列出的同步入口；又出现没包执行器、能走到这几把锁的 async 入口（像这次的 `TypeDefinition.specialize`）；`MachOFile` 改成支持并发读；或者有宿主在 macOS 15 以下的实测里卡在这些锁上。

---

## A62 — `CrossReferenceAnalysis` 的按镜像缓存用手写锁加字典，不用 `SharedCache`（交叉引用审查 B7，**有意设计**）

- **裁决**：不修（2026-10-17）。
- **发现**：AGENTS.md 要求按镜像的缓存一律用 `SharedCache`，不写「手写锁加 `[键: 值]` 字典」。`CrossReferenceAnalyzer` 的函数表、类索引、类型索引、链接关系与改名再导出表，`ObjectiveCClassIndex` 的类名、`SwiftTypeIndex` 的 key、`ImageFunctionTable` 的补充名字，都是 `NSLock` 加字典。
- **复现 / 是否误报**：写法属实。不是缺陷：结果对、无竞态（都在锁外建、锁内先到先得）。
- **与 main 基线对比**：模块是 `feature/cross-reference-analysis` 新写的，main 上没有。
- **为什么不修**：这些缓存都属于一个 `CrossReferenceAnalyzer` 实例，随实例释放；宿主想放掉内存就丢掉分析器（RuntimeViewer 的会话在镜像变化或起名过的镜像超过 64 个时换新的）。`SharedCache` 管的是进程级、按镜像键、要靠注册表统一淘汰的缓存，套在实例级的缓存上反而让它们比分析器活得久。
- **既往修复**：无。模块文档「缓存、内存与生命周期」从第一批起就这样写。
- **代码锚点**：`CrossReferenceAnalyzer.swift` 的存储属性注释；模块文档 CrossReferenceAnalysis.md。
- **复审条件**：分析器改成进程级单例，或这些缓存改由别的长寿对象持有。

---

## A63 — 分析器存活期间缓存外镜像被卸载（交叉引用审查 B5）

- **裁决**：不修，文档写明（2026-10-17）。
- **发现**：分析器在创建时记下缓存外镜像的 `MachOImage` 与映射区间。之后若有镜像被 `dlclose` 真正卸载，再读它会读到已释放的内存，`isMapped` 仍说可读。
- **复现 / 是否误报**：机制属实，没有构造复现：要恰好在一次查询进行中卸载一个缓存外镜像。
- **与 main 基线对比**：模块新写，main 上没有。
- **为什么不修**：每次读之前查一遍 dyld 的镜像表，代价落在扫描的热路径上；而触发要求一次查询（一到几秒）里恰好有镜像被卸载，macOS 上 `dlclose` 真正卸载的情形本来就少（带 ObjC 或 Swift 元数据的镜像不会被卸载）。RuntimeViewer 的会话在缓存外的镜像列表变化时换新的分析器。
- **既往修复**：无。
- **代码锚点**：`CrossReferenceAnalyzer` 的类型文档注释。
- **复审条件**：出现了查询中途卸载导致的崩溃报告；或宿主开始频繁加载、卸载插件（例如逐个分析一批 bundle）。

---

## A64 — 缓存构建器优化过的直接跳转型桩不跟；槽位指向镜像之外时不退回导入名（交叉引用审查 A7，**暂缓**）

- **裁决**：暂缓（2026-10-17）：真实存在，但本机造不出修复前会失败的测试。
- **发现**：`ImageFunctionTable` 只收 MachOKit 读成 `.viaSlot` 的桩。缓存构建器优化过的桩（单条 `b target`，或 `adrp x16; add x16; br x16`）MachOKit 读成 `.direct(target)`，槽位为空，调用于是退回桩的导入名（`.importedSymbol`），拿不到目标函数。另外槽位里的指针落在所有镜像之外时，解析返回 `.unrecognized`，挡住了退回导入名。
- **复现 / 是否误报**：macOS 27.2 的缓存镜像已经没有桩（AppKit、libswiftCore、libsystem_c、Foundation、libobjc 的 `__auth_stubs` / `__stubs` 都是 0 字节），缓存外镜像的桩都经槽位；所以本机复现不了。`.direct` 桩存在于 macOS / iOS 26 及更早的缓存里，引擎在被查看的进程里扫，用户在这些系统上用时会遇到：调用按导入名报——按名字查调用者仍能找到，按位置的不行，改名再导出的别名（交叉引用审查 B1）也对不上。
- **与 main 基线对比**：模块新写，main 上没有。
- **为什么暂缓**：修法简单（`.direct` 的目标按运行时地址解析；槽位解析为 `.unrecognized` 时退回名字），但仓库规则要求修复带修复前失败的测试，本机没有 26.x 的进程可扫。
- **既往修复**：无。第一批（`0c0ebce3`）在 macOS 27.2 上写成，那时缓存已无桩。
- **复审条件**：有 macOS 26 或 iOS 26 的环境可跑测试（另一台机器、或用户批准的 Simulator）——那时先写测试再修，同时让 RuntimeViewer 的调用者键带上改名再导出的别名（只有按名字报的调用需要它）。
- **复核（2026-10-27，macOS 26.6）**：在 26.6 的机器上看过，仍复现不了。AppKit、Foundation、SwiftUI、libswiftCore 的 `__auth_stubs` 全是经槽位的四条指令（`adrp x17` / `add x17` / `ldr x16, [x17]` / `braa`，各 4,815、2,832、6,588、224 个），没有 `.direct` 形态，所以上面「macOS 26 及更早的缓存里有」的说法至少对 26.6 不成立。继续暂缓，复审条件改为能拿到 iOS 26 真机或更早 macOS 的缓存。同一轮另有一种桩 MachOKit 也读不出槽位：ld64 改写过的 `nop` / `ldr x16, <槽>` / `br x16`，已由 `ARM64Trampoline` 补读（第二轮审查第 1 条的横向排查，见 [2026-10-27 审查记录](../../Roadmaps/2026-10-27-cross-reference-analysis-second-review-findings.md)）。

---

## A65 — `bc.cond` 不解码；共用 selector 桩读字符串前不检查（交叉引用审查 A8）

- **裁决**：不修 / 疑似误报（2026-10-17）。同一条里的第三处——`svc` 不作废 `x0`、`x1`——属实，已随 A1 修（`RegisterFileTests`）。
- **发现**：一、`bc.cond`（FEAT_HBC，位 4 置位）不被当成条件跳转。二、`ReferenceScanner` 认出全缓存共用的 selector 桩后，只确认 selector 地址的第一个字节可读就当字符串用，没有 `selectorString(atRuntimeAddress:)` 那样的可打印与终止符检查。
- **复现 / 是否误报**：一、Apple 的核心没有实现 FEAT_HBC，编译器不生成 `bc.cond`。二、只有严格匹配 `adrp x1; add x1; b <objc_msgSend 副本>` 的跳板才被认作 selector 桩，`x1` 只指向缓存的 selector 字符串区；造不出会读坏的输入。
- **与 main 基线对比**：模块新写，main 上没有。
- **为什么不修**：两处都没有可触发的输入；规则要求修复带会变红的测试。
- **既往修复**：无。
- **复审条件**：Apple 的核心加入 FEAT_HBC；共用 selector 桩换了形态，或别的跳板形态也能落进同一分支。

---

## A66 — 向前目标的排序插入、夹在代码里的数据线性查找（交叉引用审查 A6，性能）

- **裁决**：不修（2026-10-17，数据裁决）。
- **发现**：`ReferenceScanner.carry(to:)` 把向前分支的目标连同约 640 字节的寄存器快照插进按地址排序的数组，近处的分支插在一长串远处目标前面时整体搬动；`ImageFunctionTable.isInDataInCode` 对每条指令线性查找。
- **复现 / 是否误报**：属实，量过（release，临时测量测试，记录在 [2026-10-17 审查记录](../../Roadmaps/2026-10-17-cross-reference-analysis-review-findings.md) A6）：向前目标最多的几个巨型函数每条指令慢 5–9 倍（JavaScriptCore 的 `FTL::LowerDFGToB3::compileNode` 61 ms，WebCore 的 `FormatConverter::convert` 25 ms），占各自镜像扫描时间的 8%–13%；数据区间在抽样的 257 个缓存镜像里一条都没有。
- **与 main 基线对比**：模块新写，main 上没有。
- **为什么不修**：慢只在少数巨型函数上，每个几十毫秒；跨库查询是 27 个线程并发扫几千个镜像，这几个函数不在关键路径上。
- **既往修复**：无。排序数组加游标是 `00c5a040` 有意的选择（扫描只往前走，每条指令只比一个元素），当时没考虑快照的大小。
- **复审条件**：采用循环的精确做法（含循环的函数要扫两遍，见审查记录 A5）；或有用户在具体镜像上感到慢。修法现成：排序数组只存 16 字节的「目标、快照序号」，快照另放一个只追加的数组。

---

## A67 — 交叉引用测试钉着 macOS 27.2 的代码形态，却没有按系统版本门控（交叉引用审查 D6、D7）

- **裁决**：不修，只改注释（2026-10-17）。
- **发现**：`CrossReferenceAnalysisTests` 的一些断言钉着 macOS 27.2 编出来的具体代码（`-[NSWindow makeKeyAndOrderFront:]` 发出的三条消息、SiriAppIntents 与 Matter 剥掉了哪些符号、Mac Catalyst 的 SwiftUI 路径），套件只按「arm64 且有共享缓存」启用，在别的系统版本上会失败而不是跳过；`FallbackNamingTests` 的注释还说「换系统版本也成立」。`knowsEveryImageOfTheSharedCache` 只查数量大于 1,000。
- **复现 / 是否误报**：属实。
- **与 main 基线对比**：模块新写，main 上没有。
- **为什么不修**：CI（macOS 26 的 runner）不跑这些套件；本地开发机都在 macOS 27.2 上。按系统版本门控会让它们在别的版本上悄悄不跑，不如失败时显眼——升级系统后要更新的是这些期望值。注释已改为如实说明（`FallbackNamingTests` 与 RuntimeViewer 的 `CrossReferenceQueryTests`）。
- **既往修复**：无。
- **复审条件**：CI 开始跑这些套件，或开发机分布到多个系统版本。

---

## A68 — 循环头与跳转表落点保留 `x19`–`x28` 的旧值（交叉引用审查 A5）

- **裁决**：不修，作为已知局限（2026-10-17，用户看过测量数据后决定）。
- **发现**：分支跟踪在循环头（向后分支的目标）与没人指向的落点（跳转表的各个 case）只作废调用方保存的 `x0`–`x18`，被调方保存的 `x19`–`x28` 留着文本上前一块末尾的值。循环体改了其中一个再跳回，循环头之后的指令仍按进循环前的值认：`-[NSMenuItem _titlePathForUserKeyEquivalents]` 的循环把 `x22` 从 `self` 换成父菜单项，循环头之后的 `_titleForUserKeyEquivalents` 发送仍被说成「发给 self、精确」。
- **复现 / 是否误报**：属实。量过（release、单线程，临时测量测试，数据与抽查见 [2026-10-17 审查记录](../../Roadmaps/2026-10-17-cross-reference-analysis-review-findings.md) A5）：与「含循环的函数反复扫到回边状态不变」的精确做法相比，现行做法在六个大镜像（332 万条引用）里有 0.04% 的引用不同、在 257 个抽样镜像（711 万条）里有 0.02%，几乎都是循环里那次发送的「精确 / 按 selector」标记，另有极少数 Swift 间接调用认错表内槽位。
- **与 main 基线对比**：模块新写，main 上没有。
- **为什么不修**：精确做法的扫描时间多 42% / 61%（外加跳转表落点的变体多 34% / 54%），全缓存的跨库查询从约 2–3 秒变成约 3–5 秒，换来的是 0.02%–0.04% 的引用；RuntimeViewer 按接收者类不同只把结果降为「按 selector」、不排除，所以这些错误不会让发送类的调用者从结果里消失。循环头一律全部作废更快，却会丢掉约 3.9 万条正确的事实（`self` 发送少 15%），更差。只作废「循环里写过的寄存器」的近似试了几版，都还会丢掉正确的事实（`@synchronized` 的异常落点、循环前的 `adrp` 被算进循环），弃用。模块参考的「已知局限」一段写明了这一点。
- **既往修复**：无。`00c5a040`（分支跟踪）给循环头的理由是「回边的状态此时还不知道」，这个理由对 `x19`–`x28` 同样成立，当时只作废 `x0`–`x18` 是疏漏，不是有意的取舍。
- **复审条件**：有用户报告循环里的发送或 Swift 间接调用认错、并且影响了判断；或扫描变快到多 40%–60% 也无所谓（例如改成存盘索引）。修法：照审查记录 A5「测量方法」第 2 条的精确做法实现（第一遍乐观，循环头取上一遍回边带回的状态的交集，扫到不再变化，8 遍封顶）；测量代码没有留在仓库里。同时重议 A66：含循环的函数要扫两遍以上，向前目标的插入成本跟着翻倍。

---

## A69 — 两个新套件进了 CI 的过滤名单，却只在 Xcode 27 上跑过（PR #135 review 发现 2，**误报**）

- **裁决**：误报（2026-10-21，用 CI 的工具链实跑排除）。原始发现与本轮其余各条见 [2026-10-21 审查记录](../../Roadmaps/2026-10-21-pr135-review-findings.md)。
- **发现**：PR #135（协议约束可选写在各自的关联类型上）把 `ProtocolRequirementPlacementInterfaceTests`、`ProtocolRequirementRightHandSideDumpTests` 加进 `.github/workflows/macOS.yml` 的过滤名单，PR 自己的验证却只用了 Xcode 27.0（Swift 6.4）：当天 github.com 连不上，依赖是拷来的一份只有 Swift 6.4 认的解析。审查担心这两个套件在 CI 的 Xcode 26.6 上编不过或失败。
- **复现 / 是否误报**：误报。在 `git archive` 出来的 PR 头副本里，用 `/Applications/Xcode.app`（Xcode 26.6，Swift 6.3.3，与 CI 相同）从远端重新解析依赖，跑这两个套件和 PR 改过的 `DumpAndInterfaceRequestTests`、`CommandRequestMappingTests`：4 个套件 45 个测试全部通过，`swift test` 的原始退出码是 0。补上发现 1 的 fixture 协议之后，在同一副本里又跑了一遍，同样全部通过。只跑了 debug 配置，CI 还会跑 release。现场编译的 fixture 固定了语言模式（`-swift-version 5`），所以新旧工具链按同一种语言模式编译它。
- **与 main 基线对比**：新加的套件，基线没有。
- **为什么不修**：没有问题可修。合进 `next` 的 PR 不跑 CI，这两个套件要到下次发版合进 `main` 时才第一次在 CI 上跑。
- **既往修复**：出过同类问题：`a2725835`（2026-09-27）修的是换到 Xcode 27 后一个现场编译 fixture 的测试全红，修法就是固定语言模式。本 PR 的 fixture 从一开始就固定了。
- **复审条件**：CI 换工具链版本；fixture 开始依赖随工具链变化的产物（比如 `-emit-module-interface` 的输出）；或 CI 的 release 配置在这两个套件上变红。

---

## A70 — 协议约束的右侧把 `SwiftDumpConformance` 当普通文字印出（PR #135 review 发现 3，**误报**）

- **裁决**：误报（2026-10-21）。
- **发现**：`GenericContext+Dump.swift` 的 `dumpProtocolContent(in:builder:)` 遇到 `.conformance` 内容时印 `Standard("SwiftDumpConformance")`（PR 头第 364 行），旁边 `dumpContent` 的同一处印的是 `Error("SwiftDumpConformance")`（第 251 行）。审查认为 PR 新加的 `associatedtype` 继承子句会走到这里，把占位文字当成类型名印出来。
- **复现 / 是否误报**：构造不出来。`.conformance` 内容只来自 SameConformance 这一种约束（`GenericRequirementDescriptor.content` 把 `.sameConformance` 映射成 `.conformance`），而编译器生成二进制的 IRGen 从不发出它（编译器的 `lib/` 里没有生成它的代码），运行时遇到它也只是标着 `FIXME` 跳过（`ProtocolConformance.cpp:1906`、`:2062`）。就算真出现，`ProtocolRequirementPartition` 也把它归入「其他种类」，留在协议的 `where` 子句里，进不了 `associatedtype` 的继承子句。
- **与 main 基线对比**：基线既有。`next` 上 `dumpProtocolContent` 的第 363 行就是这样，协议的 `where` 子句一直经过它。
- **为什么不修**：走不到的分支。为它手工造一个带 SameConformance 约束的二进制、写一个修前会失败的测试，代价远大于收益。
- **既往修复**：`f223b210`（2026-01-22）把 `dumpContent` 那一处改成了 `Error`，漏了 `dumpProtocolContent` 这一处，只改了一半。不是回归。
- **复审条件**：编译器开始发出 SameConformance 约束，或划分规则不再把它留在协议的 `where` 子句。那时把这一处改成 `Error`，并补测试。

---

## A71 — 默认写法下每个协议多读一次关联类型名（PR #135 review 发现 4）

- **裁决**：不修（2026-10-21）。
- **发现**：`SwiftDeclarationPrinter.swift:377` 为每个协议建 `ProtocolRequirementPartition` 时都读一次 `descriptor.associatedTypes(in:)`，默认的 `.protocolWhereClause` 用不到这份名单；`renderProtocolAssociatedTypes` 打印 `associatedtype` 行时又读一遍。
- **复现 / 是否误报**：属实。
- **与 main 基线对比**：本 PR 新引入。
- **为什么不修**：`ProtocolDescriptor.associatedTypes(in:)` 只是读一次相对指针指向的字符串、按空格切开，比起打印整个协议可以忽略；也写不出修前会失败的测试。
- **既往修复**：无。同类先例 A26（每次调用多一点固定开销，判不修）。
- **复审条件**：profiling 显示协议打印的热点在这里，或 `associatedTypes(in:)` 变成昂贵的操作。

---

## A72 — `.associatedTypes` 写法下每条约束的主语 demangle 两次（PR #135 review 发现 5，**部分误报**）

- **裁决**：不修（2026-10-21）。
- **发现**：开关打开时，`ProtocolRequirementPartition.location(of:among:in:)` 为了判断位置 demangle 一次约束的主语（`ProtocolRequirementPartition.swift:74`），打印时再 demangle 一次。审查说这是两倍的工作量。
- **复现 / 是否误报**：调用确实重复，「两倍工作量」不成立：`SymbolicDemangler.demangleType(for:in:)` 按镜像记忆化（`SymbolicDemanglerCache`），第二次命中缓存，只是从已驻留的 `NodeReference` 重建一棵很小的树。
- **与 main 基线对比**：本 PR 新引入，只在打开开关时发生，默认写法不经过这里。
- **为什么不修**：成本小，而且只在可选路径上。同类的瞬态重建在 A3 实测只占打印时间约 1%。
- **既往修复**：无。同类先例 A3。
- **复审条件**：记忆化被关掉或不再跨调用保留；或 profiling 显示这里是热点。

---

## A73 — 现场编译 fixture 的辅助代码有 42 份副本（PR #135 review 发现 6）

- **裁决**：本 PR 不修，留待单独的重构（2026-10-21）。
- **发现**：`ProtocolRequirementPlacementFixture.swift:153` 起的 `CompiledLibraries`、`WorkingDirectoryCleanup` 和起 `xcrun swiftc` 进程的代码，是测试支持里又一份几乎一样的副本。
- **复现 / 是否误报**：属实，而且比审查说的多：审查说有 6 份，`next` 上实际已有 41 份，本 PR 加了第 42 份。
- **与 main 基线对比**：基线既有，本 PR 多加一份。
- **为什么本 PR 不修**：合并成一个共享函数要改 41 个测试文件，与本 PR 的改动无关。副本的代价有据可查：`d2cacc50`（2026-08-09，先读完 stderr 再等进程退出，防止死锁）和 `a2725835`（2026-09-27，固定语言模式）当年都只修了一份。现在 41 份里还有 25 份没固定语言模式，只是因为它们都不生成随语言模式变化的产物（比如 `.swiftinterface`），暂时没出事。本 PR 的副本两处修法都带上了。
- **既往修复**：没有人合并过这些副本。相关条目 A45（每个测试重编一次 fixture，判不修）。
- **复审条件**：下次又要给这些副本同改一处时（新工具链要求新参数、要把诊断收进失败信息之类），先合并成一个共享的编译函数再改；或专门立项做这个重构。

---

## A74 — 继承子句的拼写循环有三份（PR #135 review 发现 7，**有意设计**）

- **裁决**：不修（2026-10-21）。
- **发现**：`SwiftDeclarationPrinter+Headers.swift:238` 新加的 `associatedtype` 继承子句循环，与协议头的继承子句循环、dump 的 `ProtocolDumper.declaration` 里那份形状相同。
- **复现 / 是否误报**：部分属实。新循环与协议头的循环形状相同，但两者调用不同的打印函数（关联类型这边用 `dumpProtocolContent`，只印约束右侧；协议头用 `dumpContent`），后面还要接 `~Copyable` 的合并。PR 同时把 `where` 子句抽成了 `renderRequirementWhereClause`，打印器内部的重复其实变少了。
- **与 main 基线对比**：dump 与 interface 各有一份协议头，基线既有。
- **为什么不修**：dump 与 interface 分开是有意的；把三行的循环体抽成公共函数，要传的参数比循环本身还多。
- **既往修复**：无。`aa233bc0`（2026-06-17，抽出 SwiftDeclarationRendering、让 SwiftDump 成为不被其他模块依赖的叶子模块）的提交说明写着「the two paths intentionally diverge」。
- **复审条件**：继承子句的拼写规则要改、三处都得同步时，先合并再改。

---

## A75 — diff / evolution 的协议头由调用方手工传入「约束全留在协议上」（PR #135 review 发现 8，**有意设计**）

- **裁决**：不修（2026-10-21）。
- **发现**：`SwiftDeclarationPrinter+DiffRendering.swift:76` 的 `printProtocolHeader` 手工构造 `ProtocolRequirementPartition`（`associatedTypeNames: []`、`.protocolWhereClause`），不读打印配置。审查担心以后有人改成按配置走，约束会悄悄丢掉。
- **复现 / 是否误报**：不会悄悄发生：`ProtocolRequirementPlacementInterfaceTests.diffHeaderKeepsEveryRequirement` 在 `.associatedTypes` 配置下打印 diff 的协议头，再与默认写法的协议头比较，改成按配置走就会变红。
- **与 main 基线对比**：新代码。
- **为什么不修**：diff / evolution 的 `associatedtype` 行按名字逐行比较、不带约束，约束挪过去就丢了。显式传值正是为了防这件事，提案 [0073-protocol-requirement-placement](../Evolutions/0073-protocol-requirement-placement.md) 的决策日志记了这个选择。
- **既往修复**：无。
- **复审条件**：diff 开始比较每个关联类型的约束（那时 `associatedtype` 行要带上约束，协议头才能按配置走）。

---

## A76 — 目标算得出来的寄存器调用仍记成没有目标的 `.indirect`（交叉引用第二轮审查 3）

- **裁决**：不修（2026-10-27，数据裁决）。
- **发现**：`ReferenceScanner.indirectReference(through:at:in:kind:)` 只记载入的偏移与指针认证常量，不看寄存器里有没有已知的地址或槽位。`adrp` / `add` 算出函数地址、或从 GOT 槽载入后再 `blr` 的调用，目标算得出来，仍报成 `.indirect`。
- **复现 / 是否误报**：属实。macOS 26.6 的 AppKit 有 15,034 处 `blr`，目标算得出来的约 100 处，其中 97 处是从全局变量载入的函数指针，多是软链接的函数指针，变量里放的是运行时才写入的值。抽查的一个第三方 App 有 314 处，312 处调的是 `___chkstk_darwin`，即编译器为大栈帧插入的栈探测。
- **与 main 基线对比**：模块在 0.24.0 新写，0.23.0 没有。
- **为什么不修**：算得出目标的不到 1%。其中多数是变量里的运行时状态，按扫描「只记确定的事」的规矩不该当成目标；剩下的栈探测函数没有查询价值。
- **既往修复**：无。
- **复审条件**：某类常见代码让这种调用的占比明显变大，比如某个编译器版本改为经寄存器调用跨库函数。

---

## A77 — `swiftTypeIdentity(ofDescriptorAt:)` 每次都把镜像里的类线性走一遍（交叉引用第二轮审查 10）

- **裁决**：暂不修（2026-10-27）。
- **发现**：`ObjectiveCClassIndex.swiftClassObject(describedBy:)` 为找描述符对应的 Swift 类，逐个检查镜像里的全部类；`swiftTypeIdentity(ofDescriptorAt:)` 对结构体、枚举的描述符也照样走一遍。RuntimeViewer 在 `CrossReferenceQuery.swift` 里为每条 Swift 类型结果调一次。
- **复现 / 是否误报**：写法属实。估算每次几十微秒；没有实测，在用的 10 核 Mac Studio 不适合做性能测量。
- **与 main 基线对比**：0.24.0 新写。
- **为什么不修**：一次查询的结果通常几十到几百条，合计在毫秒级。修法便宜：先看描述符的种类是不是类，或者为类索引建一张「描述符 → 类」的表。等有实际需要再做。
- **既往修复**：无。
- **复审条件**：RuntimeViewer 的大结果列表出现可感知的卡顿，或在更强的机器上测得单次超过 100 微秒。

---

## A78 — 没有 `…Mn` 符号的类型算 key 时，demangle 的结果留在按镜像的缓存里（交叉引用第二轮审查 5，**有意设计**）

- **裁决**：不修（2026-10-27）。
- **发现**：`SwiftTypeIndex.key(ofDescriptorAt:)` 与 `ImageFallbackNames` 给类型起名时，没有符号就调 `SymbolicDemangler.demangleContext`，结果记在按镜像的 `SharedCache` 里；分析器的 `releaseImageData(exceptForImagesAt:)` 不碰这份缓存。
- **复现 / 是否误报**：属实。
- **与 main 基线对比**：0.24.0 新写。
- **为什么不修**：有意设计。上一轮审查的 B2（`6d3b80ed`）把类型查询里不受控的 demangle 改成用完即弃，同时写明保留这份按镜像的记忆。它和库里其它按镜像的缓存一样归 `SharedCacheRegistry` 管，宿主调 `evictImagesWithoutLiveOwners()` 就能回收，这是库统一的释放方式，理由仍成立。模块文档原先说它「随镜像淘汰」，容易读成 `releaseImageData` 会放掉它，这次改写成由宿主经注册表回收。
- **既往修复**：B2（`6d3b80ed`）处理过同一片代码，这一处是当时有意留下的。
- **复审条件**：分析器要求一次放干净它碰过的所有按镜像状态；或实测这份缓存在 RuntimeViewer 里占用可观。

---

## A79 — `isMapped` 一类函数线性查找映射区间（交叉引用第二轮审查 7）

- **裁决**：不修（2026-10-27，数据裁决）。
- **发现**：`isExecutable(runtimeAddress:length:)`、`isMapped(runtimeAddress:length:)`、`mappedLength(fromRuntimeAddress:)` 对区间数组线性查找；数组是缓存的每个映射加上缓存外镜像的每个段，几百项。审查认为每次发送都要查，全缓存「上千万次」。
- **复现 / 是否误报**：写法属实，量级不成立。这几个函数只在解析调用目标（每个目标由扫描器记住，只解析一次）、读槽位、读 selector 字符串和 mangled 名字时用到。macOS 26.6 的 AppKit 里 148,494 处发送经 selector 桩，不查；要查的只有传统发送 174 处与 super 发送 7,859 处，约占发送的 5%。
- **与 main 基线对比**：0.24.0 新写。
- **为什么不修**：次数不大，每次也只是几百次比较，扫描时间不花在这里。同类的性能发现 A66 也是看过数据后判的不修。
- **既往修复**：无。
- **复审条件**：profiling 显示这几个函数占扫描时间可观。修法现成：区间排序后二分查找。

---

## A80 — 懒绑定的槽位可能指向 `__stub_helper`（交叉引用第二轮审查 4，**误报**）

- **裁决**：误报（2026-10-27）。
- **发现**：审查认为不用 chained fixups 的懒绑定二进制，槽位在第一次调用前指向镜像自己的 `__stub_helper`，扫描直接读槽会把调用解析到那里。
- **复现 / 是否误报**：造不出。dyld 在加载时就绑定每个槽位，懒指针也一样。`LazyBindingTests` 现编一个部署目标 macOS 11、`-no_fixup_chains` 的 dylib，以 `RTLD_LAZY` 加载，断言函数第一次被调用之前槽里已经是 `puts`；macOS 27.2 上通过，2026-10-27 在 macOS 26.6 上也通过。
- **与 main 基线对比**：—。
- **为什么判误报**：这个测试就是为该场景设的哨兵，模块文档「缓存外镜像的 GOT 槽」一节写着依据。
- **既往修复**：无。当初有意这样设计，并留了哨兵。
- **复审条件**：`LazyBindingTests` 变红。那时让解析失败的桩退回导入名，修法与 A64 的后半相同。

---

## A81 — MachOKit 的 `StubDecoder` 读不出 ld64 改写过的桩的槽位（交叉引用第二轮审查第 1 条的横向排查，上游缺口）

- **裁决**：不报上游，也不在 fork 里修（2026-10-27，用户决定暂不处理）。
- **发现**：ld64 按 linker optimization hint 把桩改写成 `nop` / `ldr x16, <槽>` / `br x16` 之后，MachOKit（0.54.101）的 `StubDecoder` 不认这种形态，`Stub.branch` 给 `.unknown`，读不出槽位。`StubDecoder` 是上游作者写的，上游的 MachOKit 同样如此。
- **复现 / 是否误报**：属实。Asset Catalog Viewer（macOS 12 SDK）的 212 个桩全是这种形态；`LinkerOptimizationHintTests` 里改写过的桩，本库补读之前只认出 `.importedSymbol("_puts")`。
- **与 main 基线对比**：缺口在依赖里，一直都有；本库从 0.24.0 的交叉引用分析起用 MachOKit 解桩。
- **为什么不修**：用户决定暂不向上游报，也不在 fork 里改。本库已经不靠它：`ImageFunctionTable` 在 MachOKit 给不出 `.viaSlot` 时，用 `ARM64Trampoline` 读桩自己的字节取槽位；SwiftThunkAnalysis 认桩本来就从文件读出字节交给 `ARM64Trampoline`，不经 `StubDecoder`。
- **既往修复**：无。
- **代码锚点**：`Sources/Analysis/CrossReferenceAnalysis/Scanning/ImageFunctionTable.swift` 的 `trampoline(in:)` 回退。
- **复审条件**：本库有新代码直接拿 MachOKit 的 `Stub.branch` 取槽位、不经 `ARM64Trampoline`；或上游自己修了 `StubDecoder`，那时这个回退成了多余，可以删。

---

## A82 — 单字母的泛型参数（交叉引用第二轮审查第 12 条的同类）

- **裁决**：暂不清理（2026-10-27，用户决定暂不安排）。
- **发现**：第 12 条把 `pc`、`lhs` / `rhs` 这些缩写的名字改成了完整的名字；同类的单字母泛型参数（`<T>`、`<M: …>` 一类）没有一起改。审查时数过，`Sources` 约 167 处、`Tests` 约 126 处，其中一部分在字符串里。
- **复现 / 是否误报**：属实。
- **与 main 基线对比**：main 上同样有，分布在各模块，不是这次的改动引入的；这次的修复批次一处也没有新加。
- **为什么不修**：用户决定暂不安排清理。改名不改行为，但公开泛型类型的参数名可能被下游的 extension 按名字用到，真要清理时那部分要连同下游一起改。`AbbreviatedIdentifierScanTests` 只扫 `pc`、`lhs`、`rhs`，不管泛型参数。
- **既往修复**：没有专门清理过。提案 [0044-opaque-parameters-for-single-use-generics](../Evolutions/0044-opaque-parameters-for-single-use-generics.md)（`7d429938`）把只用一次的泛型参数改写成 `some P`，为的是去掉多余的泛型参数列表，剩下的没有改名；`4e8f4a7f`（2026-10-08）只改了特化器新代码里的缩写。
- **复审条件**：用户安排清理时。这条只覆盖已有的这些；改动里新加的单字母泛型参数照常算发现。

---

## A83 — `@Observable` 的折叠特例叠在共享的字段渲染上（2026-11-16 代码库体检，结构类，**有意设计**）

- **裁决**：不修（2026-11-16，用户确认）。
- **发现**：`SwiftDeclarationPrinter+Headers.swift` 的 `renderedModelFieldDeclarations` 为 `@Observable` 分了 `ModelMembersSelection` 三种模式（`.typeBody`、`.observableMacroExpansion`、`.observableMacroComputedProperties`），`.typeBody` 下还有几个分支各自组合可见性，成员循环里另外穿着 `folding` 与 `marksObservationIgnored`。下一个要折叠的宏还得在同一个函数里加模式和分支。
- **复现 / 是否误报**：结构属实，没有错误输出。
- **与 main 基线对比**：`f0fd4447`（2026-11-11）引入，main 上没有。
- **为什么不修**：提案 [0093-observable-macro-folding](../Evolutions/0093-observable-macro-folding.md) 有意把折叠接进字段块与成员块，为的是展开形态与折叠形态用同一套打印代码，两种形态的注释逐字节一致。拆成「各个宏的折叠规则先产出字段列表、字段渲染只消费列表」要动这套共用，眼下只有一个宏，收益不抵风险。
- **既往修复**：无。
- **代码锚点**：`Sources/Output/SwiftPrinting/SwiftDeclarationPrinter+Headers.swift` 的 `renderedModelFieldDeclarations`；体检报告 [CodebaseAudit20261116](Reviews/CodebaseAudits/CodebaseAudit20261116.md)。
- **复审条件**：出现第二个要折叠的宏时。

---

## A84 — 交叉引用索引里同一条指令上几条引用的先后每个进程不同（2026-11-16 代码库体检，**不修**）

- **裁决**：不修（2026-11-16，用户确认）。
- **发现**：`CodeReferenceIndex` 查询结果先按指令排，同一条指令上的引用再按分组号排，而分组的顺序取自 `keyedTargets` 字典的遍历（`Models/CodeReferenceIndex.swift:117`、`:291`），Swift 的 `Hasher` 每个进程随机播种。一次查 `{.selector("alloc"), .selector("init")}` 两个键时，`objc_alloc_init` 那条指令上的两条发送谁先谁后每个进程都可能不同；扫描路径 `references(to:inImageAt:)` 固定 `alloc` 在前。类型文档说两条路径的答案一致。
- **复现 / 是否误报**：属实，只差顺序，内容一致。
- **与 main 基线对比**：`3ca49d4d`（2026-10-18）的索引在 main 上也有；同一条指令上出现两条引用要等 `e64b1085`（2026-10-27，入口点发送）之后，那部分 main 上没有。
- **为什么不修**：宿主只拿结果显示调用者，不逐数组比较两条路径；现有测试也不比这种组合。要修只是在分组时按键排序，代价很小，但眼下没有消费者受影响。
- **既往修复**：无。
- **代码锚点**：`Sources/Analysis/CrossReferenceAnalysis/Models/CodeReferenceIndex.swift`；体检报告 [CodebaseAudit20261116](Reviews/CodebaseAudits/CodebaseAudit20261116.md)。
- **复审条件**：有宿主或测试开始逐数组比较索引与扫描两条路径的结果，或类型文档要继续承诺「答案完全一致」时。

---

## A85 — `reader-benchmark` 用 `print` 输出测量结果（2026-11-16 代码库体检，规则类，**有意如此**）

- **裁决**：不修（2026-11-16，用户确认）。
- **发现**：全局指令「编码风格」要求打日志不用 `print`；`Sources/Executables/reader-benchmark/ReaderBenchmark.swift:221-232` 用 `print` 输出测量结果。
- **复现 / 是否误报**：写法属实，但输出的是基准的结果，不是日志。
- **与 main 基线对比**：`b28d8887`（2026-11-06）引入，main 上没有。
- **为什么不修**：基准可执行文件的标准输出就是它的产品；`swift-section` 经 `StandardStreamOutput` 的规定只管那个 CLI，`reader-benchmark` 不随库发布。
- **既往修复**：无。
- **代码锚点**：`Sources/Executables/reader-benchmark/ReaderBenchmark.swift`；体检报告 [CodebaseAudit20261116](Reviews/CodebaseAudits/CodebaseAudit20261116.md)。
- **复审条件**：它被并进 `swift-section`，或开始输出诊断与进度信息。

---

## A86 — C 导入类型的名字表在锁内 demangle（提案 `consistent-c-imported-type-spelling` 的审查，归入 A61 第一处）

- **裁决**：锁不改（2026-11-26）。本分支只把被 import info 排除的条目挪到 demangle 之前判定。
- **发现**：`SwiftDeclarationPrinter.cImportedTypeSwiftNames()`（`Sources/Output/SwiftPrinting/SwiftDeclarationPrinter.swift:129`）第一次用到时在 `@Mutex` 里建 `CImportedTypeSwiftNameTable`，每个收进表的描述符要 `SymbolicDemangler.demangleContext` 一次。本提案让没有 ABI 名的描述符也进表，持锁 demangle 的次数随之变多。
- **复现 / 是否误报**：写法属实。结果不会错，只有「调用方在 512 KB 栈上、且另有线程在等这把锁」时多等；复现不出输出层面的问题。
- **与 main 基线对比**：建表与锁来自提案 0106（`1e490500`，2026-11-24），main 上没有；本分支增加的是进表的条目数。
- **为什么不修**：与 A61 第一处（打印器的另外两次一次性建表）同一种写法、同一个理由：建表只发生在打印入口里，入口已包 `LargeStackTaskExecution.run`，持锁期间不切线程。被相关实体、不可信改名排除的描述符现在先判定、不 demangle，持锁的工作只多出真正进表的那些。
- **既往修复**：无。
- **代码锚点**：`Sources/Output/SwiftPrinting/CImportedTypeSwiftNameTable.swift` 的 `init(typeContextDescriptors:in:)`。
- **复审条件**：与 A61 相同；另外，有宿主在没包执行器的同步入口上第一次打印 C 导入类型。

---

## A87 — 同名 C 类型写裸名，会不会和同名的 Swift 类型混淆（提案 `consistent-c-imported-type-spelling` 的自审，**误报**）

- **裁决**：不修（2026-11-26）。
- **发现**：本镜像有描述符、Swift 名就是 C 名的 C 导入类型（`CMTime`、`CGRect`、`std` 这类 C++ 命名空间）现在写裸名；镜像里若另有同名的 Swift 类型，审查担心两者在声明、扩展头与布局注释里无法区分。
- **复现 / 是否误报**：误报。Swift 类型的引用与扩展头一律带模块（`M.CMTime`、`M::CMTime`），C 类型现在是裸的 `CMTime`，两者照样分得开；声明行本来就不带模块，C 导入类型的声明在 0106 之前就是裸名。改了名的 C 类型（`AnyWeakAttribute`）从 0106 起就是这种写法。
- **与 main 基线对比**：同名类型写裸名是本分支引入的；改名类型的同样写法来自 0106，main 上没有。
- **为什么不修**：见上，没有实际的歧义。
- **既往修复**：无。
- **代码锚点**：`CImportedTypeSwiftNameTable.knownSwiftName(ofDescriptorNamed:importInfo:isDirectlyInImportedModule:)`。
- **复审条件**：引用或扩展头里出现不带模块的 Swift 类型。

---

## A88 — interface 的布局注释行不带私有判别符、局部类型只写名字（提案 `consistent-c-imported-type-spelling` 的审查与自审，**有意设计**）

- **裁决**：不修（2026-11-26）。
- **发现**：展开字段偏移树的行改用 interface 打印器的拼写后，`M.(Foo in _ABC…)` 变成 `M.Foo`，局部类型只写自己的名字；同一个类型里两个字段分别是两个文件里同名的私有 `Foo` 时，注释行分不出哪棵子树属于哪个。
- **复现 / 是否误报**：属实。
- **与 main 基线对比**：本分支引入；main 上注释行按 `.default` 打印，带判别符。
- **为什么不修**：这正是要的一致：这些行描述的字段声明（`let element: M.Foo`）本身也不带判别符，注释与声明写法相同才是这次改动的目的。要区分同名私有类型，看声明上方 `--emit-private-source-files` 印的源文件注释；dump 的注释行照旧带判别符。`SpecializedRuntimeTypeNameTests` 的期望随之改写，它要证明的「保留模块」不变。
- **既往修复**：无。
- **代码锚点**：`DeclarationRenderConfiguration.fieldLayoutTypeName(printedName:typeNode:)`。
- **复审条件**：interface 的字段声明开始带判别符，或有宿主依赖注释行区分同名私有类型。

---

## A89 — 布局注释行的拼写失败时静默退回 `.default`（提案 `consistent-c-imported-type-spelling` 的自审，**不修**）

- **裁决**：不修（2026-11-26）。
- **发现**：`fieldLayoutTypeName(printedName:typeNode:)` 用 `try?` 调解析器，抛错或得到空串时退回 `.default` 拼写，不发事件、不打日志；那一行会是 `__C.AGAttribute`，旁边的行是 `AnyAttribute`。
- **复现 / 是否误报**：机制属实，没有构造出会抛错的节点：interface 打印器的 `typeDemangleResolver` 只在打印器已释放时什么都不印。
- **与 main 基线对比**：本分支引入。
- **为什么不修**：退回的仍是正确的类型名，只是拼写不同；同一个类型在字段声明处由打印器自己印，出错会走它自己的报告路径。逐行打日志会在大框架上刷出几万行。
- **既往修复**：无。
- **代码锚点**：`Sources/Output/SwiftDeclarationRendering/DeclarationRenderConfiguration.swift` 的 `fieldLayoutTypeName(printedName:typeNode:)`。
- **复审条件**：发现某类节点会让 interface 打印器抛错。

---

## A90 — 布局注释里来自依赖镜像的 C 类型按根镜像的名字表拼（提案 `consistent-c-imported-type-spelling` 的自审，**已知限制**）

- **裁决**：不修，文档写明（2026-11-26）。
- **发现**：展开树里某一行的类型来自依赖镜像时，打印器只认根镜像自己的描述符；依赖镜像带着那个 C 类型的描述符、根镜像没有时，这一行写 `__C.Bar`，而依赖镜像自己的 interface 写 `Bar`。
- **复现 / 是否误报**：属实，按机制推断，没有专门造 fixture。
- **与 main 基线对比**：main 上这一行永远是 `__C.Bar`，本分支没有让它变坏。
- **为什么不修**：要从别的镜像的描述符取名字，正是另开提案的跨镜像查找（`AGSubgraphRef` 在 SwiftUICore 里记作 `Subgraph` 那条）要解决的事；插件 skill 第 8 节写明了这个限制。
- **既往修复**：无。
- **代码锚点**：`SwiftDeclarationPrinter.cImportedTypeSwiftNames()`。
- **复审条件**：跨镜像查找的提案落地。

---

## A91 — 布局注释每行一次异步打印，进程内缓存每行多存一个节点（提案 `consistent-c-imported-type-spelling` 的自审，**实测后不修**）

- **裁决**：不修（2026-11-26）。
- **发现**：interface 的每一行展开字段偏移注释都经打印器的 `typeDemangleResolver` 印一次，没有跨行的结果缓存；进程内全进程缓存 `NestedFieldOffsetLevel` 的每一行多存一棵节点树，只有 `RuntimeFieldLayoutMemo.removeAll()` 能释放。
- **复现 / 是否误报**：成本属实，实测都很小（JHs-Mac-Studio-Ultra，Xcode 26.6，release CLI 交替各跑 3 次）：`swift-section interface --uses-system-dyld-shared-cache --cache-image-name SwiftUICore --module-selectors --emit-expanded-field-offsets` 从 7.10 秒到 7.39 秒（+4%，42,559 行注释，约每行 7 微秒）；进程内把 SwiftUICore 每个非泛型类型的字段都展开一遍（34,755 行），渲染后的内存增量从 6.72 MB 到 8.85 MB（+2.1 MB）。
- **与 main 基线对比**：本分支引入。
- **为什么不修**：按 `.default` 文字做跨行缓存能省掉一部分打印，但收益只有那 4%；节点在建层时本来就算出来了，存下来避免渲染时重新 demangle（提案 0067 去掉的正是这部分成本）。
- **既往修复**：无。
- **代码锚点**：`DeclarationRenderConfiguration.fieldLayoutTypeName(printedName:typeNode:)`、`NestedFieldOffsetLevel.StructField.typeNode`。
- **复审条件**：有宿主实测到这部分耗时或内存成为瓶颈（RuntimeViewer 建搜索语料时会把镜像的全部类型都展开一遍）。

---

## A92 — `@objc @implementation` 类的第 3 层成员配对在打印期现算，不记在定义上（2026-11-29 代码库体检，结构类，**有意设计**）

- **裁决**：不修（2026-11-29，用户确认）。
- **发现**：Swift 成员与 ObjC 成员只按名字配对的第 3 层（连同 `ObjCSwiftTypeCompatibility` 的类型比对与 `NS_REFINED_FOR_SWIFT` 判断）在 `ObjCImplementingSwiftMembers` 里打印时现算，五个打印入口各建一次（`SwiftDeclarationPrinter+ObjCImportedDefinitions.swift:64/81/116/141/260`），结果不回写定义；前两层由索引产出并记为 `evidence`。dump 与宿主因此拿不到这层配对。
- **复现 / 是否误报**：结构属实，没有错误输出。
- **与 main 基线对比**：`d7fc39b8`（2026-11-17）引入，已随 0.26.0 发布。
- **为什么不修**：提案 [0096-swift-first-imported-declarations](../Evolutions/0096-swift-first-imported-declarations.md) 有意在打印时做：这层配对只服务于 ObjC 侧的 imported 声明，dump 与 Swift 侧的 interface 不受影响。它和「源码级事实在索引里算、新识别能力默认同时接 dump」的做法相左，下次动这块时值得重议，眼下没有消费者需要它。
- **既往修复**：无。
- **代码锚点**：`Sources/Output/SwiftPrinting/ObjCImplementingSwiftMembers.swift`；体检报告 [CodebaseAudit20261129](Reviews/CodebaseAudits/CodebaseAudit20261129.md)。
- **复审条件**：dump 需要显示这层配对，或宿主要从声明模型读它。

---

## A93 — 交叉引用扫描在原始内存上手写 context descriptor 的 kind 掩码与名字指针（2026-11-29 代码库体检，结构类，**有意如此**）

- **裁决**：不修（2026-11-29，用户确认）。
- **发现**：`Sources/Analysis/SwiftCodeReferences/SwiftTypeIndex.swift`（当时在 `CrossReferenceAnalysis/Scanning/` 下，行 240-251） 读 `flags & 0x1F` 判断 kind 是否在 16…31，再在 +8 处手算相对指针取名字，是 ABI 层之外的又一份布局知识；`ContextDescriptorFlags` 或名字指针的位置变了，这里不会跟着变。
- **复现 / 是否误报**：写法属实，没有错误输出。
- **与 main 基线对比**：`f1e9fcce`（2026-11-19）引入，已随 0.26.0 发布。
- **为什么不修**：这是扫描热路径，读取必须经 `CrossReferenceMemory`（文件模式与进程内共用一套读取），ABI 模型的读取 API 走的是 `ReadingContext`，接不上；这两项布局自 Swift 5 起没变过。
- **既往修复**：无。
- **代码锚点**：`SwiftTypeIndex.swift` 的描述符识别；体检报告 [CodebaseAudit20261129](Reviews/CodebaseAudits/CodebaseAudit20261129.md)。
- **复审条件**：`ContextDescriptorFlags` 的布局变化，或 ABI 层提供能经 `CrossReferenceMemory` 读的轻量入口。

---

## A94 — ObjC 协议记录与 `@objc @implementation` 类索引为 `MachOFile`、`MachOImage` 各写一份（2026-11-29 代码库体检，重复，**受上游 API 所迫**）

- **裁决**：不修（2026-11-29，用户确认）。
- **发现**：`Sources/Analysis/SwiftObjCInterop/ObjCProtocolRecord.swift:162-192` 与 `:202-232`、`ObjCImplementationClassIndex.swift:510-545` 与 `:675-710` 各约 30 行同形代码，一份给 `MachOFile`，一份给 `MachOImage`。
- **复现 / 是否误报**：重复属实。
- **与 main 基线对比**：main 上也有。
- **为什么不修**：MachOObjCSection 的 `methods(in:)` 等读取 API 按具体读取器类型重载，返回值一边是可选值一边不是，方法实现一边是 offset、一边要 `resolveOffset(at:)`；本仓库单方面合并只能靠类型判断，正是 `CLAUDE.md` 禁止的强转。
- **既往修复**：无。
- **代码锚点**：上述两个文件；体检报告 [CodebaseAudit20261129](Reviews/CodebaseAudits/CodebaseAudit20261129.md)。
- **复审条件**：MachOObjCSection 提供对两种读取器统一的泛型读取 API。

---

## A95 — `OSLogEventHandler` 直接用 `Logger(subsystem:category:)`（2026-11-29 代码库体检，规则类，**有意如此**）

- **裁决**：不修（2026-11-29，用户确认）。
- **发现**：全局指令与 `CLAUDE.md` 要求日志一律经 `@Loggable` + `#log`；`Sources/Declaration/SwiftIndexing/SwiftIndexEventsHandlers.swift:11` 直接构造 `Logger`。
- **复现 / 是否误报**：写法属实，但规则管的是库自己打的日志，这里是给宿主用的事件 sink。
- **与 main 基线对比**：main 上也有。
- **为什么不修**：`OSLogEventHandler` 的 subsystem 与 category 是宿主运行时传进来的参数，`@Loggable` 只接受字面量，表达不了；`PrintFailureEventTests` 的 `configurableSinks` 有意放行它。
- **既往修复**：无。
- **代码锚点**：`SwiftIndexEventsHandlers.swift` 的 `OSLogEventHandler`；体检报告 [CodebaseAudit20261129](Reviews/CodebaseAudits/CodebaseAudit20261129.md)。
- **复审条件**：FrameworkToolbox 的宏支持运行时 subsystem 与 category。

---

## A96 — `SpareBitAnalyzer.printAnalysis` 用 `print` 写 stdout（2026-11-29 代码库体检，规则类，**有意如此**）

- **裁决**：不修（2026-11-29，用户确认）。
- **发现**：`Sources/Analysis/SwiftInspection/SpareBitAnalyzer.swift:153-175` 是一个公开函数，用 `print` 往 stdout 打一张 spare bit 表。
- **复现 / 是否误报**：写法属实，但它是调试接口，产物就是打出来的表，不是日志。
- **与 main 基线对比**：`ae2d3a8d`（2026-02-02）引入，main 上也有。
- **为什么不修**：库内没有调用方，只有 `Tests/IntegrationTests/SwiftInspection/MultiPayloadEnumTests.swift` 用它做手工检查；它已在 `PrintFailureEventTests.swift` 只减不增的名单上，新的 `print` 进不来。
- **既往修复**：无。
- **代码锚点**：`SpareBitAnalyzer.printAnalysis`；体检报告 [CodebaseAudit20261129](Reviews/CodebaseAudits/CodebaseAudit20261129.md)。
- **复审条件**：库代码开始调用它，或它开始输出诊断信息。

---

## A97 — 事件派发持着进程级锁同步调用宿主 handler（2026-12-04 代码库体检第 14 条，**不修，改为写明约束**）

- **裁决**：不改派发机制（2026-12-04，用户确认），在 `SwiftIndexEvents.Handler` 的文档注释与 [EventBasedDegradationReporting](EventBasedDegradationReporting.md) 里写明 handler 不得阻塞、不得回调库。
- **发现**：`Sources/Declaration/SwiftDeclaration/Events/SwiftIndexEvents.swift` 的 `Dispatcher.dispatch` 持着进程级 `NSRecursiveLock`（`deliveryLock`）同步调用每个 handler；有的派发点自己还持着锁（`SwiftDeclarationIndexer` 依赖闭包的构建闭包、`ConformanceProvider` 建类层级时）。宿主的 handler 若同步等主线程，而主线程正在调同步打印入口并派发事件，两边互等；handler 一阻塞，所有并行索引都卡在这把锁上。
- **复现 / 是否误报**：机制属实，复核判 PLAUSIBLE。现有 handler（CLI 的 `ConsoleEventHandler`、`OSLogEventHandler`，RuntimeViewer 的 `ProgressEventHandler`）都只记录、不阻塞，造不出卡死。
- **与 main 基线对比**：`94a3d1c1`（2026-09-04，有意把事件派发串行化），main 上也有。
- **为什么不修**：串行派发是为了让同一个 handler 实例在多个版本并行准备时保持单线程、控制台的行不被交错；换成异步投递会丢掉「派发返回时 handler 已看到事件」与单个派发器内的顺序，而真正的风险只在宿主写出阻塞的 handler 时出现，约束写清楚即可。
- **既往修复**：无。同一族问题还有 2026-11-29 体检第 14 条（`ConformanceProvider` 锁内派发），仍待确认。
- **代码锚点**：`SwiftIndexEvents.Dispatcher.dispatch`、`SwiftIndexEvents.Handler`；体检报告 [CodebaseAudit20261204](Reviews/CodebaseAudits/CodebaseAudit20261204.md)。
- **复审条件**：出现会同步等待或回调库的宿主 handler，或某个宿主报告卡在 `deliveryLock` 上。

---

## A98 — `Node+TypeKind` 在整棵树里搜 `.enum` / `.structure` / `.class`（2026-12-04 代码库体检，**不修**）

- **裁决**：不修（2026-12-04，用户确认）。
- **发现**：`Sources/Declaration/SwiftDeclaration/Extensions/Node+TypeKind.swift:15-19` 的 `typeKind` 是整树搜索，命中的是第一个外层上下文的种类：`enum Namespace { struct X }` 里 X 读成 `.enum`，`Foo<Optional<Int>>` 因 `boundGenericEnum` 读成 `.enum`。违反 `CLAUDE.md`「On a member's tree it rarely is [the intent]」。
- **复现 / 是否误报**：复核确认 kind 会算错。
- **与 main 基线对比**：main 上也有。
- **为什么不修**：`TypeName` / `ExtensionName` 的相等性不含 kind，dump 与 interface 打印时 kind 只进 `TypeDeclaration(kind:)` 的语义着色，纯文本不变；读 kind 做判断的 ObjC 成员恢复用的是另一个准确的 `typeInfo.kind.typeKind`；`ABIDiffer` 拿它拼 extension 桶键，两边算法一致，不产生假差异。剩下的后果只在宿主的分组与着色上。
- **既往修复**：无。
- **代码锚点**：`Node.typeKind`，用在 `ProtocolConformance+Names.swift:20`、`SwiftDeclarationIndexer.swift:612/645/688`、`AssociatedType+Names.swift:9`；体检报告 [CodebaseAudit20261204](Reviews/CodebaseAudits/CodebaseAudit20261204.md)。
- **复审条件**：有消费者开始按这个 kind 做判断，或宿主报告分组、着色错误。

---

## A99 — 代码折叠把两个改名成员的 `To` thunk 叠到一处，`@objc(selector)` 归错（2026-12-04 代码库体检第 5 条，**误报**）

- **裁决**：误报（2026-12-04，用户确认），不修。
- **发现**：`Sources/Analysis/SwiftThunkAnalysis/ObjCMembers/ObjCMembers.swift:121-125` 在 IMP 上没有任何符号与 selector 一致时，把这个地址上的全部符号都归给这个方法、后写覆盖先写。若两个改名的 `@objc` getter 的 `To` thunk 被折叠到同一地址，两个成员会记成同一个 selector。
- **复现 / 是否误报**：机制读码成立，但前提不成立。用 Xcode 27.2 的 `swiftc` 以 `-O` 与 `-Osize` 编译两个同体的改名 getter、两个空的 `@objc` 方法，四个 `To` thunk 各占一个地址；被合并到同一地址的是两个 Swift getter 本体。`To` thunk 的地址被 ObjC 方法表取用，编译器与链接器的去重都不合并取过地址的函数，所以 IMP 上不会出现两个 `To` 符号。代码注释「identical code folding can put several members' thunks at one address」也找不到实测出处。
- **与 main 基线对比**：`c031f6f2`（2026-09-21）引入，main 上也有。
- **为什么不修**：默认工具链下走不到；为一个造不出来的情形写防御，测试只能手工改写二进制字节。
- **既往修复**：无。
- **代码锚点**：`ObjCMembers.table(for:ownerQualifiedName:in:)` 的第一层；体检报告 [CodebaseAudit20261204](Reviews/CodebaseAudits/CodebaseAudit20261204.md) 第 5 条。
- **复审条件**：见到一个真实二进制里两个 `To` 符号落在同一地址（例如换了链接器、开了更激进的折叠选项）。

---

## A100 — 覆盖扫描把只以真假值进快照的读取也算作覆盖（2026-12-05 fixture-walk-snapshots 自审第 1 轮，**不修**）

- **裁决**：不修（2026-12-05）。
- **发现**：`WalkerCoverageScanner` 把 `describe…(_:)` 函数体里在参数上的任何读取都算作覆盖，包括只写出 `true` / `false` 的往返比较与 guard 条件；`ExtensionContext.extendedContextMangledName`、`AnonymousContext.mangledName`、`MetadataProtocol.createInProcess` / `asMetatype` 就只以布尔值进快照（`ContextKindDescribers.swift`、`RuntimeMetadataDescribers.swift`）。
- **复现 / 是否误报**：属实。
- **与基线对比**：新引入（旧的 `SuiteBehaviorScanner` 按测试函数体里出现的调用痕迹判定，同样不看值是否被断言）。
- **为什么不修**：这些成员要么返回同一份数据的另一种形式（前两项的值由描述符那条记录完整打印），要么是只在进程内有意义的工厂；往返比较能抓到它们读错或抛错，把整个值再写一遍只会让快照更大。要求「值必须进快照」需要类型推断，扫描器读源码做不到。
- **既往修复**：无。
- **代码锚点**：`Sources/TestSupport/SwiftSectionFixtureSupport/Coverage/WalkerCoverageScanner.swift`；提案 [0117-fixture-walk-snapshots](../Evolutions/0117-fixture-walk-snapshots.md)。
- **复审条件**：发现某个只以布尔值覆盖的成员读错了值却没被抓到。

---

## A101 — `runtimeMetadata` 快照随宿主 OS 变化，覆盖文件只按编译器版本区分（2026-12-05 fixture-walk-snapshots 自审第 1 轮，**第 2 轮改判：已修**）

- **裁决**：第 1 轮判不修；第 2 轮审查指出 CI 跑在 `macos-26` 上、快照却录在 macOS 27.2，「两台 Mac 都是 27.2」的理由不成立，改判已修（2026-12-05）：快照旁记下录制时的 macOS 大版本（`runtimeMetadata.host-macos.txt`），宿主大版本不同时只检查两次遍历相同、没有失败的读取、标题唯一，不比快照。
- **发现**：`runtimeMetadata` 族经 metadata accessor 读宿主进程里的 Swift 运行时，换宿主 OS 大版本时值可能不同，而 `ABIModelSnapshotStore` 的覆盖文件只按 fixture 的编译器版本命名。
- **复现 / 是否误报**：属实——CI 跑在 `macos-26` 上，快照录在 macOS 27.2；第 1 轮误以为录制与比对都在 27.2 上。
- **与基线对比**：新引入（旧体系的运行时 metadata 套件同样依赖宿主运行时，只是样本更少）。
- **怎么修的**：这一族只写 fixture 决定的值（kind、flags、大小、步长、对齐、字段偏移），宿主相关的指针与 ObjC 运行时改写的字已经剔除；但运行时算出的值仍可能随 OS 变，而本机录不了 CI 的 OS，所以在别的 macOS 大版本上不比快照，只做不依赖宿主的检查（`ABIModelSnapshotTests.runtimeMetadata()`）。
- **既往修复**：无。
- **代码锚点**：`Families/ABIRecordWalker+RuntimeMetadata.swift`、`ABIModelSnapshotStore.swift`；AGENTS.md「a snapshot test just went red」第 1 条。
- **复审条件**：想在 CI 上也比对 `runtimeMetadata` 快照时（需要在 CI 的 macOS 上录一份），或宿主大版本闸门挡掉了真实的回归。

---

## A102 — CI 名单里的 `MultiPayloadEnumTests` 只匹配到 IntegrationTests 里的同名套件（2026-12-05 fixture-walk-snapshots 自审第 1 轮，**不在本分支修**）

- **裁决**：基线上早已存在，不在本分支修（2026-12-05）。
- **发现**：`.github/workflows/macOS.yml` 的 `--filter` 列着 `MultiPayloadEnumTests`，而带断言的测试目标里没有这个名字的套件，它只匹配到 `Tests/IntegrationTests/` 的手检套件；`ContinuousIntegrationTestFilterTests` 只查「名字存在」，不查「存在于会断言的目标里」。
- **复现 / 是否误报**：属实（审查者核对，未在 CI 上实跑）。
- **与基线对比**：`next` 上本来就有，与本分支无关。
- **为什么不在本分支修**：与 fixture 测试的重构无关；要么从名单里删掉，要么改名指向真正的套件，另起改动处理。
- **既往修复**：无。
- **代码锚点**：`.github/workflows/macOS.yml` 的 `--filter`；`Tests/SwiftSectionTestingSupportTests/ContinuousIntegrationTestFilterTests.swift`。
- **复审条件**：下一次调整 CI 名单时。

---

## A103 — 指向一条记录末尾之后的位置写成下一条记录（2026-12-05 fixture-walk-snapshots 自审第 3 轮，**不修**）

- **裁决**：不修（2026-12-05）。
- **发现**：`FixturePositionSymbolizer` 只看位置落在哪条记录里；一个空的尾随列表的起点（例如没有 metadata source 的捕获描述符的 `metadataSourceRecordsOffset`）正好在本记录末尾，于是写成紧跟着的下一条记录（`__swift5_capture[N+1]`，段里最后一条时写成下一个段，如 `__swift5_acfuncs`）。
- **复现 / 是否误报**：属实（`captureDescriptors.txt`）。
- **与基线对比**：新引入（旧基线写的是裸偏移，更不稳定）。
- **为什么不修**：符号化只拿到一个偏移，分不出「下一条的开头」与「这一条的末尾之后」；要分清得让描述函数把这类位置写成「本记录 + 尺寸」，逐个改描述函数而收益只是在相邻记录增删时少变几行。术语表已写明这一限制。
- **既往修复**：无。
- **代码锚点**：`Sources/TestSupport/SwiftSectionFixtureSupport/ABIRecordWalk/FixturePositionSymbolizer.swift`；`Documentations/Glossary.md`「fixture position」。
- **复审条件**：这类位置让工具链覆盖文件明显变大，或成为快照噪声的主要来源。

---

## A104 — `bl` 之后反汇编作废全部调用者保存的寄存器，扫描器按会话掩码可保留 x0（2026-12-07 function-catalog-and-annotated-disassembly 自审第 2 轮，**不修**）

- **裁决**：不修（2026-12-07），记为提案后续项。
- **发现**：MachOKitExtensions 的 `OperandAddressTracking` 在 `bl` 之后调 `clobberCallerSavedRegisters` 作废 x0–x18；扫描器 `ReferenceScanner` 按识别会话 `noteCallMade` 返回的掩码保留一部分，本库 `SwiftCodeReferenceRecognizer` 对「返回类参数」的调用（`objc_opt_self` 一类）返回 1，保留 x0。`DisassemblyScanAgreementTests` 的探针会话固定返回 0，测不到这条差异。
- **复现 / 是否误报**：规则差异属实（读代码）；没有找到真实镜像里「调用之后从 x0 再取地址」的实例，审查者标为推测。
- **与基线对比**：本分支新引入（`MachODisassembly` 是新模块）。
- **为什么不修**：受影响的只有「类返回之后又从 x0 经 `add` / 载入算出地址」的指令，它的地址操作数会缺失；这类调用之后 x0 多半作为消息接收者用，名字来自扫描器的引用（`references(madeBy:)`），不靠反汇编的地址操作数。补上要让核心层向语言层要调用后的保留掩码，等于在 `MachODisassembly` 里再接一套识别会话，代价与收益不相称。
- **既往修复**：无。
- **代码锚点**：MachOKitExtensions `Sources/Analysis/MachODisassembly/OperandAddressTracking.swift`（`bl` 一支）；本库 `Tests/AnnotatedDisassemblyTests/DisassemblyScanAgreementTests.swift`（探针会话；拆分前在 `CrossReferenceAnalysisTests`）。
- **复审条件**：注解汇编里出现成片「调用之后经 x0 的取址没有注释」的反例，或语言层另有需要把保留掩码交给反汇编。

---

## A105 — 本分支没有追加演进账本的一节（2026-12-07 function-catalog-and-annotated-disassembly 自审第 2 轮，**误报**）

- **裁决**：误报（2026-12-07）。
- **发现**：审查者引用 `AGENTS.md`「ProjectEvolutionLog.md — the chronological ledger; append or update a section every non-trivial batch」，指出功能分支没有改 `Documentations/Internal/ProjectEvolutionLog.md`。
- **复现 / 是否误报**：分支确实没改账本，但这不违反规则：`Documentations/Evolutions/README.md` 规定「演进账本 ProjectEvolutionLog 的节号同规则落地时取」，账本的一节在功能合进共享分支、取提案编号的那次一起写，由收尾流程（`finish-feature`）负责。审查者自己也注明「如果计划在收尾时补，可以不算违反」。
- **与基线对比**：不适用。
- **为什么不修**：现在写就得预留节号，正是编号规则要避免的。
- **既往修复**：无。
- **代码锚点**：`Documentations/Evolutions/README.md` 的编号规则段。
- **复审条件**：功能合进 `next` 时账本仍没有对应的一节。


---

## A106 — `.boundSymbol` 在条件判断里一律当作非零（2026-12-08 outlined-accessor-thunks 自审第 1 轮，**第 2 轮改判：已修**）

- **裁决**：第 1 轮判不修；第 2 轮复核指出原理由写窄了，改判已修（2026-12-08）。修法：环境新增 `opaqueTypeDescriptorName(boundInSlotAt:)`，`loaded(fromSlotAt:)` 只在 bind 名 demangle 出来是 opaque 类型描述符时给 `.boundSymbol`，其余 bind 照旧读成未知、交给策略；回归测试 `aBindTheEnvironmentCannotClassifyIsLeftToThePolicy`（修复前红 9 处）。下面保留第 1 轮的原始记录。
- **发现**：`ThunkTypeEvaluator.loaded(fromSlotAt:)` 对按名 bind、又不是可分类函数的 GOT 槽返回 `.boundSymbol`，`isZero` / `isEqual` 对它答「非零」。weak import 的数据符号运行时可能是 0，原本由策略两边都走的 `cbz` / `cmp` 会被当成已经决定，另一支不再被探索。
- **复现 / 是否误报**：规则属实（读代码）；没有找到对 bind 槽本身判空的 kind-9 thunk，审查者标为推测。
- **与基线对比**：本分支新引入（`.boundSymbol` 是新值）；改动前这种槽读成未知。
- **第 1 轮为什么不修（已被推翻）**：`.boundSymbol` 只作为 `swift_getOpaqueTypeMetadata2` 的描述符实参被用到；按名 bind 的 opaque 描述符只在版本检查守住的那一支里读，编译器不在它前面判空——版本检查已经保证符号存在。已有的 `.functionReference`（按名 bind 的函数）也按非零处理，这是同一个约定。
- **既往修复**：无。
- **代码锚点**：`Sources/Analysis/SwiftThunkAnalysis/Analysis/ThunkTypeEvaluator.swift` 的 `loaded(fromSlotAt:)`、`isZero(_:)`。
- **推翻的理由**：第 2 轮复核核对代码发现，`loaded(fromSlotAt:)` 对一切环境分类不了的 bind 都返回 `.boundSymbol`——定位不到镜像的函数 bind、不在名单里的新能力标志、普通 weak 数据符号都算——这些槽上的 `cbz` 原来交给策略，第 1 轮的版本一律当已决定，等于猜了值。
- **复审条件**：无（已修）。

---

## A107 — 经 outlined helper 认版本检查时不校验平台与版本号的取值（2026-12-08 outlined-accessor-thunks 自审第 1 轮，**不修**）

- **裁决**：不修（2026-12-08）。
- **发现**：`AccessorThunkAnalyzer` 解码 thunk 里每个没有名字的 `bl` 目标，helper 以「四个依次写 `w0`–`w3` 的立即数加一条 `b X`」结尾就认作版本检查，不检查 platform、major 是否合理。识别面比只看 thunk 自身的指令大，误判会印出错误的版本条件注释。
- **复现 / 是否误报**：没有找到误判样本，审查者标为推测。
- **与基线对比**：本分支新引入。
- **为什么不修**：与原有的内联规则暴露面相同——原规则同样只看四个立即数的写入顺序，理由写在 `availabilityCallSite(in:environment:)` 的文档注释里。此外认出的调用之后，第一个由策略决定的条件还必须是对它结果的 `cbz` / `cbnz` / `csel`，否则整段按 `selectionNotRecognized` 放弃。加平台取值范围就要在不依赖 MachOKit 的分析层里另抄一份平台表，收益没有证据支撑。
- **既往修复**：无。
- **代码锚点**：`Sources/Analysis/SwiftThunkAnalysis/Analysis/AccessorThunkAnalyzer.swift` 的 `availabilityCallSite(in:environment:)` 一带。
- **复审条件**：出现一个被误认成版本检查的 helper 样本。

---

## A108 — 分析器与求值器对「动过栈指针」的判法不一致（2026-12-08 outlined-accessor-thunks 自审第 2 轮，**不修**）

- **裁决**：不修（2026-12-08）。
- **发现**：`AccessorThunkAnalyzer` 判断 helper 是否动过栈指针时，只把基址是 `sp` 的 write-back 算进去；`ThunkTypeEvaluator` 遇到任何 write-back 都清空栈模型，从而置位「动过栈指针」。helper 里有一条对非 `sp` 基址的 write-back（`ldp x0, x1, [x8], #16`）时，分析器认作 outlined 版本检查，求值器却按 AAPCS 丢掉 helper 取出的实参。
- **复现 / 是否误报**：规则差异属实（读代码）；没有这种形状的样本，审查者标为推测。
- **与基线对比**：本分支新引入。
- **为什么不修**：两边不一致时结果只会退回占位或少读一支，不会印出错误的类型；求值器那一侧的保守是既有设计（write-back 一律清空栈模型）。为一个没见过的形状改其中任一侧都不划算。
- **既往修复**：无。
- **代码锚点**：`Sources/Analysis/SwiftThunkAnalysis/Analysis/AccessorThunkAnalyzer.swift` 的 helper 识别；`ThunkTypeEvaluator.swift` 的 `forgetStack()`。
- **复审条件**：出现一个 helper 里有非 `sp` 基址 write-back、因此读不出的样本。

---

## A109 — 检查函数紧挨 helper 时，helper 的 `b` 被当成函数内跳转（2026-12-08 outlined-accessor-thunks 自审第 2 轮，**不修**）

- **裁决**：不修（2026-12-08）。
- **发现**：剥了符号的 `__isPlatformVersionAtLeast` 若落在 outlined helper 之后 1024 字节以内，`CapstoneThunkDecoder.decodeFunction` 会把 helper 的 `b X` 当成函数内跳转、接着往下解码，于是 helper 的最后一条指令不是那条 `b`，版本检查认不出；求值器还会经跳转直接跑进检查函数的代码，绕开 `callTargetsLeftOpaque`。
- **复现 / 是否误报**：推测。ControlCenter 里 helper 在 `0x10000d750`、检查函数在 `0x1006ac34c`，相距很远；保留本地符号的现编探针里 `isKnownFunction` 会截断，也碰不到。
- **与基线对比**：本分支新引入（经 helper 认版本检查是新规则）。
- **为什么不修**：最坏结果是退回按无版本检查读出（只给满足的一支、没有分支注释），或在被调方没有正常离开时按 AAPCS 退回未知，不会给出错误的类型。要修就得让解码器在不知道函数边界的情况下猜尾调用，代价与收益不相称。
- **既往修复**：无。
- **代码锚点**：`Sources/Analysis/SwiftThunkAnalysis/Instructions/CapstoneThunkDecoder.swift` 的 `decodeFunction`；`AccessorThunkAnalyzer.swift` 的 helper 识别。
- **复审条件**：出现一个 helper 与检查函数相邻、版本检查因此认不出的样本。

---

## A110 — 环境与节点构造器判断描述符符号时取子节点的写法不一致（2026-12-08 outlined-accessor-thunks 自审第 3 轮，**不修**）

- **裁决**：不修（2026-12-08）。
- **发现**：`MachOThunkEnvironment.isOpaqueTypeDescriptorSymbol(named:)` 取 `.global` 节点的最后一个直接子节点判断是不是 `opaqueTypeDescriptor`，`ThunkTypeNodeBuilder` 从同一个 bind 名取 `opaqueReturnTypeOf` 时用的是第一个子节点。`.global` 下不止一个子节点的 bind 名，会被环境认作描述符、却被构造器拒绝。
- **复现 / 是否误报**：推测；没见过 `.global` 下有多个子节点的 `…QOMQ` 符号。
- **与基线对比**：本分支新引入。
- **为什么不修**：两边不一致时构造器答 `nil`，读取器报 `selectionNotRecognized`，输出退回占位，不会给出错误类型。审查已在第 3 轮结束，为一个没见过的形状改代码会留下没复审的修改。
- **既往修复**：无。
- **代码锚点**：`Sources/Analysis/SwiftThunkAnalysis/Resolution/MachOThunkEnvironment.swift` 的 `isOpaqueTypeDescriptorSymbol(named:)`；`ThunkTypeNodeBuilder.swift` 的 `.boundSymbol` 分支。
- **复审条件**：出现 `.global` 下有多个子节点的描述符 bind 名；或下次改这两处时顺手统一成同一个判断。

---

## A111 — `follow` 换方向时把 `x0` 恰为地址的另一支当作「读出了类型」（2026-12-08 outlined-accessor-thunks 自审第 3 轮，**不修**）

- **裁决**：不修（2026-12-08）。
- **发现**：`ThunkTypeEvaluator.follow` 在策略那一次没读出类型、但判定过条件时改跑相反方向，条件里的「读出了类型」用的是 `typeExpression(of:)`，它把 `.address` 也当作常量 metadata。本分支起被跟进的 frameless helper 的整份状态都随这次选择采纳，于是一个两支都正常离开、另一支的 `x0` 恰好留着 `adrp` 算出的地址（比如 cache 变量的指针）的 helper，会让调用方采纳那一支设的寄存器与栈槽。
- **复现 / 是否误报**：推测；没有这种 helper 的样本，也没有能区分两支实参的实测。
- **与基线对比**：换方向规则本身是提案 merged-accessor-inline-evaluation 定的（取 `x0` 的依据），本分支扩大了它决定的范围（整份状态）。
- **为什么不修**：outlined helper 只是搬运寄存器与栈槽、尾调用检查函数，样本里没有判定条件后两支都返回的 helper；真正判定条件的被跟进函数是合并 accessor 的缓存探测：命中缓存的快速路径可能不开栈帧，但那一支读不出类型，换方向后取的是建类型、开栈帧的那一支，按 AAPCS 只取 `x0`，不会被整份采纳。没有样本时改换方向规则有回归已有读法的风险。
- **既往修复**：无。
- **代码锚点**：`Sources/Analysis/SwiftThunkAnalysis/Analysis/ThunkTypeEvaluator.swift` 的 `follow(functionAt:calledFrom:policy:)`。
- **复审条件**：出现一个判定条件、两支都正常离开且不动栈指针的被跟进函数样本。

---

## A112 — NotesUI 的 `@objc static func shared()` 在功能分支上丢了 `@objc`（2026-12-09 runtime-built-thunk-types 第 12 步普查，**不是回归、不修**）

- **裁决**：不修（2026-12-09）。
- **发现**：macOS 27.2.1 宿主 cache 里 NotesUI 的 interface，`@objc @implementation` 类 `ICPaperSearchIndexer` 的 `@objc static func shared() -> __C.ICPaperSearchIndexer` 在 `next` 上带 `@objc`，在功能分支 `feature/runtime-built-thunk-types` 上不带；dump 里 `+[ICPaperSearchIndexer shared]` 从「the IMP's code references the implementation」变成「no Swift member tied to this IMP」。第一个丢掉它的提交是 C1 的修复 `0d4f55a9`（`b` 跳回函数内部时结束解码出的函数），父提交 `621245dc` 还带。
- **复现 / 是否误报**：属实，各编 release CLI 实测，两次结果一致。原因是基线的证据是假的：IMP（`0x1cd8ff05c`，92 字节）把 `static shared()` 整个内联进来，慢路径调完 `swift_once` 后以 `b 0x1cd8ff06c` 跳回前面结束。旧规则下这条 `b` 不结束函数，`ObjCMethodThunkReferences` 一直读进下一个函数 `needsToUpdateIndex(with:)`（`0x1cd8ff0b8`），那里给异步续体算地址的 `adrp x16, 0x1cd8ff000` 的页基址，恰好是页对齐的 `static shared()`（`$sSo20ICPaperSearchIndexerC7NotesUIE6sharedAByFZ`）的入口，所属类与 selector 两道守卫都过，于是被当成「IMP 的代码引用了实现」联结上。带调试输出实测：`621245dc` 解出 65 条指令、止于 `0x1cd8ff15c`，唯一带名字的引用就是 `0x1cd8ff000`；`0d4f55a9` 解出 23 条、止于 `0x1cd8ff0b4`，引用的 `0x1ee756000`、`0x1ee756bb0`、`0x1cd8fe000`、`0x1cd8feed8` 都没有名字。
- **与基线对比**：输出差异是本分支引入的，但基线的 `@objc` 来自读过函数结尾、撞上邻居函数里 `adrp` 页基址的巧合，答案碰巧对、证据不成立。
- **为什么不修**：C1 的边界规则对 ObjC 路径同样正确——IMP 到 `0x1cd8ff0b4` 就结束了，读进邻居函数得到的引用不属于它。退回旧规则只能靠同样的巧合找回这一行，违反「认不出就留空」。IMP 与 `static shared()` 自己的代码唯一共有的是那个没有符号的一次性初始化函数 `0x1cd8feed8`（两边都取了它的地址），现有三档联结证据（`To` thunk 符号、代码引用实现、只给覆写用的按名推断）都认不出。要找回它，需要新的证据种类：IMP 与本类唯一一个名字合 selector 的成员各自解码，引用同一个镜像内没有名字的地址，就判为 IMP 内联了实现——这属于 ObjC 成员推断的新提案。累计对比三个普查语料（cache、system、third-party）对 runtime-built 基线，只差 `@objc` / `override` / `final` 一类关键字的行只有这一行。
- **既往修复**：无。`ObjCMethodThunkReferences` 把 `adrp` 的页基址也记作引用，是这次巧合的另一半；在 IMP 自己的代码里有两道守卫兜着，没有改。
- **代码锚点**：`Sources/Analysis/SwiftThunkAnalysis/Instructions/CapstoneThunkDecoder.swift` 的 `decodeFunction`；`Sources/Analysis/SwiftThunkAnalysis/ObjCMembers/ObjCMethodThunkReferences.swift` 的 `referencedAddresses`。守护测试 `ObjCMethodThunkReferencesTests.referencesEndAtTheBranchBackIntoTheThunk`（真实机器码，断言引用含 `0x1cd8feed8`、不含 `0x1cd8ff000` 与 `0x1cd8ff160`）；门控样本 `CacheFrameworkObjCMemberSampleTests.notesUIPaperSearchIndexerSharedIsObjC` 用 `withKnownIssue` 记着这个缺口。
- **复审条件**：新增「两边引用同一个无名地址」这类联结证据的提案落地时，门控样本应转绿，去掉 `withKnownIssue`。

---

## A113 — 求值器给出的带最高位地址经 `offset(forAddress:)` 在 cache 分支 trap（2026-12-09 runtime-built-thunk-types 自审第 1 轮 R1-B6，**误报**）

- **裁决**：误报（2026-12-09）。
- **发现**：`MetadataNaming.typeNode(forMetadataAt:addressSpace:in:owningImage:)` 对本镜像以外、又找不到持有镜像的地址直接调 `addressSpace.offset(forAddress:)`；审查者据 MachOKitExtensions 的旧写法 `Int(address - sharedRegionStart)` 判断，cache 镜像上一个带最高位的地址（求值器从镜像数据里读出的字）会让它 trap。同类调用还有 `ThunkTypeNodeBuilder.typeNode(forMangledNamePointerAt:)`。
- **复现 / 是否误报**：误报。本包要求 MachOKitExtensions 3.7.2 起（`Package.swift`），3.7.1、3.7.2 的 `ImageAddressSpace.offset(forAddress:)` 在 cache 分支都是 `Int(exactly: address - sharedRegionStart)`，2026-12-04 的上游提交 `3f6b66e` 改的（3.5.0 之前）。实测：把本轮加的守卫去掉，对宿主 cache 的 SwiftUI 以 `0xFFFF_FFF0_0000_1000`（减去 shared region 起点后仍超过 `Int.max`）命名 metadata、按 mangled name 指针读，两条 exit test 都正常退出、答 `nil`。审查依据的是本机兄弟检出 `../MachOKitExtensions` 的旧代码（停在 3.4.0 附近）与提案「后续项」里那条已过时的记录。
- **与基线对比**：不适用；当前依赖下不存在这个 trap。
- **处理**：不加守卫（加过一个 `offset(forUntrustedAddress:)`，确认多余后删掉）；两条 exit test 留作回归守护：`MalformedThunkInputTests.metadataAtAnAddressCarryingTheTopBitNamesNoType`、`mangledNameReferenceAtAnAddressCarryingTheTopBitNamesNoType`。横向核对过本库其余 `offset(forAddress:)` 调用：要么先过 `containsAddress` / `isInTextSegment`，要么地址出自导出表或指令的静态目标。
- **既往修复**：上游 `3f6b66e`。
- **代码锚点**：`Sources/Analysis/SwiftThunkAnalysis/Resolution/ThunkTypeNodeBuilder.swift` 的 `MetadataNaming.typeNode(forMetadataAt:addressSpace:in:owningImage:)` 与 `typeNode(forMangledNamePointerAt:)`。
- **复审条件**：MachOKitExtensions 的 `offset(forAddress:)` 改回会 trap 的换算（两条 exit test 会先红）。

---

## A114 — 全局 actor 垫片的预筛放行太多函数，整段解码又会嵌套识别（2026-12-09 runtime-built-thunk-types 自审第 1 轮 R1-A5，**不修**）

- **裁决**：不修（2026-12-09）。
- **发现**：`RuntimeHelperShapes.mayBeGlobalActorFunctionTypeShim` 在前 12 条指令里见到条件分支就放行，常见的 `cbz x0` 也算；放行的函数要整段解码再识别，而整段解码时 `isKnownFunction` 会问每条向前 `b` 的目标是什么，目标又可能过预筛、再整段解码，一层层嵌套下去。
- **复现 / 是否误报**：属实，但代价有界且很小。在 `RuntimeHelperRecognition.callee(ofFunctionAt:in:)` 临时加计数（`[DEBUG-a5]`，测完删掉），用 release CLI 在 Ultra 上对三个 app 跑 `interface -a arm64`：Paste 识别 90 次、最大嵌套深度 2、顶层识别合计 30 ms，整次渲染 7 秒；Context 78 次、深度 2、26 ms，6 秒；RuntimeViewer 110 次、深度 1、34 ms，10 秒。嵌套靠「正在识别的函数再被问到时答 `nil`」挡住环，每一层又只往后跳到上一层 1 KB 解码窗口之内，实测不超过两层。
- **与基线对比**：预筛与识别都是本分支（第 3、7 步）加的；基线没有这条路径。
- **为什么不修**：占渲染时间不到 1%，深度实测最多 2；收紧预筛（比如要求条件分支之前先从固定槽读 token）有漏认真垫片的风险，换来的只有几十毫秒。
- **既往修复**：无。
- **代码锚点**：`Sources/Analysis/SwiftThunkAnalysis/Analysis/RuntimeHelperShapes.swift` 的 `mayBeGlobalActorFunctionTypeShim(_:)` 与 `RuntimeHelperRecognition`；`Sources/Analysis/SwiftThunkAnalysis/Resolution/MachOThunkEnvironment.swift` 的 `recognizedRuntimeHelperCopy(at:)`、`decodeFunction(at:)`。
- **复审条件**：某个二进制的渲染里识别耗时或嵌套深度明显增长（普查 `--compare` 里某个二进制的秒数成倍上涨时先查这里），再给嵌套识别加上界：识别进行中时，嵌套的被调函数分类不再触发形状识别。

---

## A115 — ObjC 类名表的键与查表用的偏移口径不一（2026-12-09 runtime-built-thunk-types 自审第 2 轮 R2-B4，**误报**）

- **裁决**：误报（2026-12-09）。
- **发现**：`ObjCRuntimeNames.classRuntimeNamesByClassObjectOffset(in:)` 以 MachOObjCSection 的 `classObject.offset` 作键，`MachOThunkEnvironment.objCClassRuntimeName(at:)` 用 `ImageAddressSpace.offset(forAddress:)` 换出的偏移查表。审查者担心两边口径不同——前者可能是相对 `__TEXT` 的虚拟偏移、后者是文件偏移——段前有零填充（`vmsize > filesize`）时错位，撞上另一个类对象就给错名。
- **查证**：
  - 查表一侧：独立文件上 `offset(forAddress:)` 是文件偏移（`segment.fileOffset + (address - vmaddr)`，只在段的文件内容范围内答）；cache 镜像上是 `address - sharedRegionStart`。
  - 建表一侧：MachOObjCSection 的 `_readClasses` 把类列表的每个槽经 `resolveRebase` 解出 `ResolvedValue`，`classObject.offset` 是它的 `offset`，按 `fileHandleAndOffset(forResolvedValue:)` 的约定就是文件偏移（cache 镜像上是相对 shared region 起点的偏移），类对象的字节也从这个偏移读。cache 镜像两边一致。独立文件上，链式 fixup 的 rebase 目标是相对首选加载地址的运行时偏移（MachOKit `rebaseTargetRuntimeOffset`），MachOObjCSection 却把它当地址交给 `fileOffset(of:)`：`__TEXT` 在 0 的 dylib 上运行时偏移就是地址，结果是真正的文件偏移，两边一致；`__TEXT` 在 0x100000000 的可执行文件上它落进 `__PAGEZERO`，原样返回，得到的是虚拟偏移——段的文件布局与内存布局同步时（链接器的常规产物）它等于文件偏移，不同步时两边才不一致。
  - 不一致时也给不出错名：表里每一项的名字都是从**它的键那个文件偏移上的字节**读出来的（类对象、`class_ro_t` 的槽都按 `classObject.offset` 读）。查表拿真实的文件偏移去找，命中的那一项读的正是这个地址上的字节，也就是被问的那个类；对不上就是查不到，答 `nil`、留占位，符合「认不出就留占位」。只有一种情况会叫出不该叫的名字：查的地址上根本不是类对象、它的文件偏移又恰好等于某个错位的键——这要求 thunk 把一个不是类的地址交给 `swift_getObjCClassMetadata`，编译器不会这样生成。
- **与基线对比**：表是本分支第 10 步加的；口径问题本身在 MachOObjCSection。
- **处理**：本库不改。顺带记下上游问题：MachOObjCSection 对链式 fixup、`__TEXT` 不在 0、文件布局与内存布局不同步的可执行文件，会从错误的文件偏移读类对象（应先把运行时偏移加上首选加载地址再换文件偏移），`objc dump` 也受影响；本库的读法在那种文件上只会少认出类，不会认错。
- **2026-12-26 补记**：这个上游问题已修（MachOObjCSection `fix/late-segment-method-lists-implementation`，下一个版本带上），`classObject.offset` 在这种文件上也是真正的文件偏移，两边口径一致；误报的结论不变。
- **既往修复**：无。
- **代码锚点**：`Sources/Analysis/SwiftObjCInterop/ObjCRuntimeNames.swift` 的 `classRuntimeNamesByClassObjectOffset(in:)`；`Sources/Analysis/SwiftThunkAnalysis/Resolution/MachOThunkEnvironment.swift` 的 `objCClassRuntimeName(at:)`；MachOObjCSection `MachOFile+ObjectiveC.swift` 的 `_readClasses`、`Extension/MachOFile+.swift` 的 `resolveRebase(_:)`。
- **复审条件**：表的名字改成不从键所在的字节读（例如改由别的来源配对名字），或 MachOObjCSection 修了上游问题之后 `classObject.offset` 的口径变成虚拟偏移——那时两边要统一成地址作键。

---

## A116 — 分析层四条只会多留占位的建议（2026-12-09 runtime-built-thunk-types 自审第 3 轮 R3-A1 至 R3-A4，**不修**）

- **裁决**：不修（2026-12-09）。
- **发现**（每条一句）：
  - R3-A1：求值器把 `movk wN` 按 64 位合并，不像硬件那样清掉高 32 位；按整个寄存器读值的两处（不是只取低 32 位的那些）在寄存器原先有高位时会读到残留的高位，可能因此拒认、留占位。
  - R3-A2：形状静态认出了版本检查、而判定发生在被跟进的函数里时，`AccessorThunkAnalyzer` 找不到判定指令，整个 thunk 答空；求值器已经把这次判定记进 `availabilityArms`（记在进入被跟进函数的那条指令上），可以从那里读回两支。
  - R3-A3（推测）：被跟进的函数里同一条指令被判定两次时，`decidedAvailabilityArmFirst` 只比判定指令的下标，可能把第二次判定当作版本检查那一支。
  - R3-A4（推测）：`ObjCMethodThunkReferences.referencedAddresses` 见到函数第一条是 `b X` 就只收 `X`；若这条 `b` 其实跳到同一函数体内（不是转跳），后面的引用就没收。
- **复现 / 是否误报**：R3-A1、R3-A2 按代码读属实，但 2026-12 的三个普查语料（第三方 133、系统 114、cache 270 个镜像）里没有触发它们的样本——剩下的 5 处占位都是别的原因（app 内嵌框架、剥了名的检查函数）。R3-A3、R3-A4 没构造出编译器会生成的触发形状，标疑似误报。
- **与基线对比**：四处代码都是本分支加的（`movk` 建模、在调用处与被跟进函数里认版本检查、ObjC 引用读取对开头 `b` 的处理）；基线上没有这些路径。
- **为什么不修**：四条的后果都是少认、多留占位，不会给出错的类型，符合「认不出就留占位」的首要原则；改它们要么没有真实样本可验证（R3-A1、R3-A3、R3-A4），要么是给一种普查里没出现过的形状加新读法（R3-A2），风险大于收益。
- **既往修复**：无。
- **代码锚点**：`Sources/Analysis/SwiftThunkAnalysis/Analysis/ThunkTypeEvaluator.swift` 的 `mergingSixteenBits(_:shiftedBy:into:)`、`follow(functionAt:calledFrom:policy:)` 里的 `decidedAvailabilityArmFirst`；`Sources/Analysis/SwiftThunkAnalysis/Analysis/AccessorThunkAnalyzer.swift` 里取两支的 `arm(of:)`；`Sources/Analysis/SwiftThunkAnalysis/ObjCMembers/ObjCMethodThunkReferences.swift` 的 `referencedAddresses(machineCode:startAddress:)`。
- **复审条件**：普查 `--compare` 或渲染对照里出现能归到其中一条的占位或少收的 `@objc` 证据时，拿那个样本先写变红的测试再修；R3-A2 若在新语料里出现判定在被跟进函数里的静态检查，优先从 `availabilityArms` 读回。

## A117 — RuntimeViewer 的 MCP 测试目标不声明 `AnnotatedDisassembly`（2026-12-14 split-cross-reference-analysis 自审第 1 轮 R1-2，**不修**）

- **裁决**：不修（2026-12-14）。
- **发现**：提案改动地图写了要给 RuntimeViewer `RuntimeViewerMCP` 的测试目标加依赖，实际没加；`MCPCrossReferenceToolTests.swift` 的 `import AnnotatedDisassembly` 靠 `RuntimeViewerCrossReferences` 的传递依赖拿到，只认直接依赖的构建方式下可能找不到模块。
- **复现 / 是否误报**：偏离提案属实；编不过是推测，没有构造出来——沙盒里 `RuntimeViewerMCP` 整包测试通过（102 条）。
- **与基线对比**：基线上同一个文件的 `import CrossReferenceAnalysis` 就是这样拿到的，`RuntimeViewerMCP/Package.swift` 根本不依赖 MachOSwiftSection 这个包。
- **为什么不修**：要声明这条依赖，得先让 `RuntimeViewerMCP` 直接依赖 MachOSwiftSection 包，连带它的本地 / 远端两套写法，改动大于这次拆分；照现有写法与 `CrossReferenceAnalysis` 一致。提案改动地图已改成不加。
- **既往修复**：无。
- **代码锚点**：RuntimeViewer `RuntimeViewerMCP/Package.swift` 的 `RuntimeViewerMCPBridgeTests`；`RuntimeViewerMCP/Tests/RuntimeViewerMCPBridgeTests/MCPCrossReferenceToolTests.swift` 的 import。
- **复审条件**：RuntimeViewer 的 Tuist 构建或别的只认直接依赖的构建方式报这个测试目标找不到 `AnnotatedDisassembly` 或 `CrossReferenceAnalysis` 时，给 `RuntimeViewerMCP` 加上 MachOSwiftSection 包依赖、两个 product 一起声明。

## A118 — RuntimeViewer 的功能分支提交时没跑 `./TuistScript.sh check`（2026-12-14 split-cross-reference-analysis 自审第 1 轮 R1-5、第 2 轮 R2-9，**推迟到钉版本**）

- **裁决**：推迟（2026-12-14）：`check` 作为第 7 步（本库落地、RuntimeViewer 锁文件改钉新版本之后）的验收，通过之前 RuntimeViewer 的这条分支不正式落地（不推送进它共享的 `next`；为了让用户就地看效果在本地合进常驻检出不算）。
- **发现**：RuntimeViewer `AGENTS.md` 规定改了原生工程的 target 或依赖的提交要同批改 Tuist 描述，且提交前 `./TuistScript.sh check` 通过；功能分支的提交改了 `RuntimeViewerCore/Package.swift` 与 `Tuist.swift`，没跑 `check`。
- **复现 / 是否误报**：偏离属实。`check` 只对着锁文件钉住的本库版本读清单，本库 `next` 还没有 `SwiftCodeReferences`、`AnnotatedDisassembly`、`CrossReferenceTestingSupport` 时，它必然报 `Tuist.swift` 列的这三个名字不存在——这条规则在「下游先改、上游后发」的跨仓库拆分里没法在提交时满足。
- **与基线对比**：本分支引入；基线上没有这个情况。
- **为什么推迟**：先在 RuntimeViewer 一侧提交、等本库落地再钉版本，是跨仓库改动的正常顺序（紧凑写法 0121 也是这样落地的）；规则要守的是「合进共享分支的 Tuist 描述与清单一致」，把 `check` 放进合并前的钉版本一步就守住了。
- **既往修复**：无。
- **代码锚点**：RuntimeViewer `Tuist.swift` 的 `sourceDependencyTargetNames`；本库提案 split-cross-reference-analysis 的第 7 步。
- **复审条件**：第 7 步跑 `check` 报错时，先修到通过再合并。


## A119 — `DumpRequest` 手写的 `==` 没有防漏字段的守卫（2026-12-14 反汇编与交叉引用移出本仓库，自审第 1 轮 R1-B7 后半，**不修**）

- **裁决**：不修（2026-12-14）。
- **发现**：`DumpRequest` 加了闭包字段 `witnessImplementationProviderFactory` 之后不能自动合成 `Equatable`，`==` 改为手写（`Sources/Commands/SwiftSectionKit/Swift/DumpRequest.swift` 末尾）；以后给它加存储属性而忘了加进 `==`，没有测试或扫描会发现。
- **复现 / 是否误报**：推测。当前 18 个存储属性都在 `==` 里，已逐一核对；只有将来加字段时才可能漏。
- **与基线对比**：本分支引入（基线上是自动合成的）。
- **为什么不修**：`==` 只给 `CommandRequestMappingTests` 比较命令行映射出的请求用，漏一个字段的后果是测试里两个不同的请求被判相等、某条映射测试失去区分力，不影响产品行为；用 `Mirror` 数存储属性的绊线测试要随字段数改，维护成本不比它防的错小。
- **既往修复**：无。
- **复审条件**：`DumpRequest` 的 `Equatable` 被测试以外的代码用上（例如宿主拿它判断请求是否变化、要不要重跑），就改成按字段分组的结构，让编译器再合成 `==`。

---

## A120 — 读进程内 thunk 时，按依赖文件的键建的缓存没有主人（2026-12-23 in-process-accessor-thunks-from-file 自审第 1 轮 R1-2，**不修**）

- **裁决**：属实，不在这条分支上修；提案后续项里记着。
- **发现**：`LoadedImageThunkAnswers` 只为 thunk 所在的文件登记主人。读 thunk 途中，`MachOThunkEnvironment.exportedSymbolNames(atAddress:in:)`、外部描述符的展开会按别的文件的键建导出名表和符号表，提问镜像释放后没人清。
- **复现**：读代码可证。进程内读 SwiftUI 的 13 条泛型 conformer，会留下 SwiftUICore 等文件的条目。
- **与基线对比**：离线读法在基线上就有同样的缺口（indexer 只认领自己准备的镜像）；进程内以前不读文件，所以在进程内是新出现的。
- **为什么不修**：条目按文件的键存，再读还是用这一份，所以总量以「被引用到的依赖文件数」为限，不随打开的镜像增长；宿主在内存压力下调 `evictImagesWithoutLiveOwners()` 就会清掉。要精确归属，得让 `SharedCacheRegistry` 能列出一段时间里新建的条目，这要改 MachOKitExtensions 并发版。
- **同一根源的另一种（第 2 轮 R2-6，推测）**：某个缓存组在读文件途中才首次注册，随后宿主又用 `MachOFile` 的 indexer 打开同一个文件；进程内的表先释放时看到还有主人、跳过清理，indexer 后释放时又只清自己认领的组，这一条就留下了。没有实际命中的例子，同样要等注册表改设计。
- **复审条件**：有宿主实测到这部分内存成为问题；或 `SharedCacheRegistry` 为「晚注册的组」改设计时，一并处理。

---

## A121 — `AccessorThunkIdentity` 不含是哪个文件，两个独立文件的 thunk 偏移相同会串（2026-12-23 in-process-accessor-thunks-from-file 自审第 1 轮 R1-7，**先判不修，同日已修**）

- **裁决**：第 1 轮判「属实、概率极低、不修」；第 2 轮 R2-1 指出同一个身份还会反过来出错（一个 thunk 有两个身份），两处一并修掉。
- **发现**：候选账本与分支选择以「坐标种类加数字」认 thunk。① 两个独立文件的 thunk 偏移恰好相同时会被当成一个；② 同一个 thunk 先按进程地址、后按文件偏移碰到时会被当成两个，注释多出一组，选另一支时只换一处，印出哪个系统上都不存在的类型。
- **处理**：身份改为「代码在磁盘上的位置」：cache 里的是哪份 cache 加偏移（一个镜像的读取器会跟着引用读到别的镜像里的 thunk，所以不能用镜像），独立文件是文件的 UUID 加偏移；没有文件可读的才用进程地址。回归测试 `NestedLoadedThunkTests.aThunkMetByBothReadersIsOneThunk`。

---

## A122 — 文件与答案按加载地址记住，镜像卸载后地址被复用会答错（2026-12-23 in-process-accessor-thunks-from-file 自审第 1 轮 R1-8，**误报**）

- **裁决**：触发条件不成立。
- **发现**：`dlclose` 掉 thunk 所在的镜像，另一个镜像加载到同一地址，旧答案会用到新镜像上。
- **为什么是误报**：dyld 从不卸载带 Swift 的镜像，`MH_BUNDLE` 也不例外（dyld 源码 `common/MachOAnalyzer.cpp` 的 `MachOAnalyzer::neverUnload()`：「Policy: images with ObjC or Swift are never unloaded except MH_BUNDLE *without* Swift can be unloaded」），而有 thunk 的镜像一定是 Swift 镜像。
- **复审条件**：dyld 改了这条策略；或有宿主用私有的 `RTLD_UNLOADABLE` 标志加载 Swift 镜像。

---

## A123 — `SharedLoadedImageFile` 用锁加弱引用字典找文件，不用 `SharedCache`（2026-12-23 in-process-accessor-thunks-from-file 自审第 2 轮 R2-3，**有意设计**）

- **裁决**：不改用 `SharedCache`；字典里的空表项已改为随文件一起删掉。
- **发现**：`AGENTS.md` 要求「Every per-image cache is a `SharedCache` … never a hand-written lock plus `[key: value]` dictionary」，而 `SharedLoadedImageFile.filesByImageHeader` 是一把锁加 `[镜像 header: 弱引用]`。
- **与基线对比**：本分支引入。
- **为什么不改**：那条规则防的是「没人清的强引用」。`SharedCache` 的条目由键对应镜像的主人清掉，而这里的键是 thunk 所在的镜像，往往没有主人：SwiftUI 的 witness 用到 SwiftUICore 的 thunk，而 SwiftUICore 可能从没被打开过，条目就会留到进程结束，正是这个类型要避免的。这张表只用来让几张答案表找到同一个对象，自己不让它活着；最后一张答案表没了，对象析构，表项随之删掉（`LoadedImageThunkAnswersTests.aFileTwoTablesReadLosesItsCachesWithTheLastOfThem`）。
- **复审条件**：`SharedCache` 支持弱引用条目，或支持「由使用者共同持有」的条目。

---

## A124 — `SharedLoadedImageFile` 析构与重新打开之间的两处时序（2026-12-23 in-process-accessor-thunks-from-file 自审第 3 轮 R3-3、R3-4，**推测、无法复现，已从结构上排除**）

- **裁决**：两处都只由读代码推出，没有能变红的测试；因为改法就是换一个判断依据，一并改了。
- **发现**：① `deinit` 在表锁内把弱引用取成强引用，若那恰好是新对象的最后一份引用，会在锁内析构并重入同一把锁，进程被系统终止；② 旧文件的引用已归零、`deinit` 还没把注销排进队列时，另一线程重新打开同一文件，等不到旧主人注销，晚注册的缓存组会漏清。
- **处理**：表项改为带着文件的主人（`LoadedImageFileCacheOwnership`），`deinit` 按主人认自己的表项，不碰文件的引用；重新打开时替旧主人先排上注销，再等它完成，注销只生效一次。
- **测试**：`LoadedImageThunkAnswersTests.aFileGivenUpWhileItIsOpenedAnewLeavesNothingBehind` 让释放与重新打开并发 200 次，它在改之前也通过，只作防护，不算复现。
- **复审条件**：有人在这两处实际遇到崩溃或缓存残留。

---

## A125 — 函数类型参数的 `@autoclosure` 经 accessor thunk 读出时丢掉（2026-12-25 代码库体检，**有意设计**）

- **裁决**：不修（2026-12-26，用户确认）。
- **发现**：`ThunkFunctionTypeDecoding` 已经把这一位读进 `Parameter.isAutoclosure`，`ThunkTypeNodeBuilder.swift:247-255` 建节点时不用它，字段类型 `(@autoclosure () -> Int) -> Void` 经 thunk 读出时印成 `(() -> Int) -> Void`。
- **复现 / 是否误报**：属实。同一类型直接从 mangled name 读时会印 `@autoclosure`，两条路径不一致。
- **与 main 基线对比**：`6fee530e`（2026-12-09，提案 0120）引入，`main` 与 0.29.0 都有。
- **为什么不修**：提案 0120 有意照运行时的写法：运行时把函数类型的 metadata 变回名字时也不留这一位（`Demangle.cpp` 的 `MetadataKind::Function` 分支）。进程内路径采用运行时的答案，离线单独保留它，两条路径的结果就会不同。要触发它，字段类型得既由 thunk 构造、又含 `@autoclosure` 参数，极少见。
- **既往修复**：无。
- **复审条件**：遇到真实样本，或进程内路径不再采用运行时的答案。

---

## A126 — 父类约束写在协议上的 `unowned` existential，`isBitwiseTakable` 说成 false（2026-12-26 体检修复的审查第 2 轮 R2-9，**不修**）

- **裁决**：不修。
- **发现**：`class NativeBase {}`、`protocol Bounded: NativeBase {}`、`unowned var x: any Bounded`，进程内的 `Type Layout` 说这个字段不可按位搬移，实际可以。编译器把协议自己的父类约束也算进去，判为 Swift 原生计数；运行时的 existential metadata 只记写在类型里的父类（`any NativeBase & Bounded`），`RuntimeFieldLayoutBackend.isReferenceCountedBySwiftAlone` 读的是它。
- **复现 / 是否误报**：由读码与编译器源码（`MetadataRequest.cpp` 的 `explicitSuperclass`）得出，没有实编。
- **与基线对比**：基线上所有 `unowned` 字段都印引用本身的布局，这一位对 Objective-C 对象是错的；本分支改对了其余写法，只剩这一种。
- **为什么不修**：大小、步长、extra inhabitant 数都对，默认注释不印这一位，只有内置的 verbose 模板和用了 `${isBitwiseTakable}` 的自定义模板才看得到；要改对得沿每个协议的继承链读父类约束，还要跨镜像。
- **既往修复**：无。
- **复审条件**：有宿主靠这一位作判断。

---

## A127 — 条件可复制的空泛型 struct 被当成「没有记录的存储」拒绝（2026-12-26 optional-none-encoding 自审第 2 轮，**有意设计**）

- **裁决**：不修。
- **发现**：`struct Tag<T: ~Copyable>: ~Copyable {}` 加 `extension Tag: Copyable where T: Copyable {}` 确实是空的，问它的 `nil` 或 extra inhabitant 却得到 `unrecordedStorage`。
- **复现 / 是否误报**：属实。这种类型的描述符同样置 `hasInvertibleProtocols`，又没有字段记录，和 Swift 6.4 之前编译器编出的泛型 `@_rawLayout` struct 分不出来。
- **与基线对比**：本分支引入，只影响新接口与 `--emit-enum-layout`。
- **为什么不修**：把 `@_rawLayout` 类型当成空的会给出错误的字节，使用方会照着改写代码；答「不知道」只是少一条信息。
- **复审条件**：二进制里出现能区分两者的事实。

---

## A128 — 字段记成 `OpaquePointer` 时，枚举注释里的「leftover extra inhabitants」可能偏小（2026-12-26 optional-none-encoding 自审第 3 轮，**接受**）

- **裁决**：不修。
- **发现**：编译器把 C++ foreign reference 的字段也记成 `OpaquePointer`（`GenReflection.cpp` 的 `FieldTypeMetadataBuilder.addField`）。`enum { case node(该类型), none }` 两种读法给出的字节相同，照常打印，但剩余 extra inhabitant 的个数按 `OpaquePointer` 算成 0，实际是 `0x7FFFFFFE`。
- **同一情形的另一处**：`StaticOptionalLayout` 的 `layout` 与 `wrappedLayout` 里，`extraInhabitantCount` 同样是下限；公开注释写明了，并提醒要问外层 `Optional` 就直接问，不要拿这个数去推。
- **与基线对比**：基线就有。
- **为什么不修**：这个数只在注释里给人看，字节与大小都是对的；凡是用这个数推字节的地方都已经要求两种读法一致。为它放弃整条布局注释，会让真正存 `OpaquePointer` 的枚举也没有注释。
- **复审条件**：有使用方拿这个数去推字节。

---

## A129 — 同一镜像里两个 ObjC 类重名时，关系图的名字索引漏登前一个的父类与协议（2026-12-27 type-relationship-queries 自审第 1 轮 R1-5，**不修**）

- **裁决**：不修。
- **发现**：`ObjCRelationshipTable` 里先后记下两个都叫 `X` 的类，前一个的父类 `A` 与协议 `P` 在 `directSubclasses(ofClassNamed:)`、`adopters(ofProtocolNamed:)` 里仍有答案，但 `RecordedNameIndex` 收名字时只看后一个类，没有 `A` 与 `P`。从关系图查 `A` 的子类时会跳过这个镜像。
- **复现 / 是否误报**：属实，由读码得出，没有实编。
- **与基线对比**：本分支引入，名字索引是新加的。
- **为什么不修**：正常链接的镜像里没有同名的两个 ObjC 类（MachOObjCSection 已裁决清单 2026-10-27 一条），只剩损坏或手工构造的二进制。
- **复审条件**：遇到真实镜像里有同名类。

---

## A130 — 层层翻倍的协议图让关系树的节点数指数增长（2026-12-27 type-relationship-queries 自审第 1 轮 R1-6，**不修**）

- **裁决**：不修。
- **发现**：协议分许多层，每层两个，都细化下一层的两个。图里没有环，按路径判环不起作用，`ancestors(of:)` 与 `descendants(of:)` 的节点数随层数翻倍，64 层的深度上限挡不住。
- **复现 / 是否误报**：属实，按算法推出。
- **与基线对比**：基线就有，下沉前 RuntimeViewer 里的走查写法相同。
- **为什么不修**：真实的协议细化图又浅又窄，只有损坏或故意构造的二进制才是这种形状；走查响应取消，宿主停得下来。加节点总数上限要多一种「结果被截断」的状态，每个使用方都得处理。
- **复审条件**：真实镜像里有查询因节点太多而明显变慢，或要处理不可信的二进制。

---

## A131 — 跨引擎查关系时只带类型的一面，对方不知道另一面的名字（2026-12-27 type-relationship-queries 自审第 2 轮 R2-2，**不修，记进提案后续项**）

- **裁决**：这次不修。
- **发现**：RuntimeViewer 附加到别的进程时，系统镜像由另一个引擎回答，被附加进程只收到类型的一面。它的图里没有声明这个类型的镜像，`counterpart(of:)` 答不出另一面，只能按这一面的名字查。三种情形会漏：从 Swift 一面查系统的 `@objc` 协议，漏掉被附加进程里采纳它的类；被附加进程给系统的 Swift 类加 ObjC 协议，祖先树里没有；从 ObjC 一面查系统的 Swift 类，漏掉被附加进程里没有 class object 的子类。
- **复现 / 是否误报**：属实，由读码得出，没有实际附加进程跑过。
- **与基线对比**：不是回归。这几种情形在基线上一条都查不到；本分支让拥有该镜像的引擎答得出自己那部分，被附加进程的部分仍缺。
- **为什么不修**：要么给引擎之间的请求加一个「另一面的名字」，要么从 mangled 名推出 `_TtC…` 这种旧式编码，swift-demangling 没有这个方向的编码器。两条路都比这三种情形的影响面大，也不属于「下沉」。
- **复审条件**：有人在附加进程时用到；或者库里有了从 mangled 名推 runtime 名的办法，那时在 `RelationshipGraph` 里给没有镜像声明的类型补上另一面的名字，两边一起受益。

---

## A132 — 依赖找到了却索引失败时，`hierarchy` 的两条警告互相矛盾（2026-12-27 type-relationship-queries 自审第 2 轮 R2-4，**不修**）

- **裁决**：不修。
- **发现**：先报「某镜像声明了 X，但索引不了」，接着又报「没有依赖声明 X，用 `--dependency-search-path` 指出来」。照后一条做没有用。
- **复现 / 是否误报**：读码属实，构造不出来。要让整个索引抛错才会走到，而读不出的节、类型、协议和遵守记录都各自接住了，不会使索引失败。
- **与基线对比**：命令是本分支新加的。
- **为什么不修**：第一条警告已经给出真正的原因，第二条只是多余。
- **复审条件**：遇到真的会让索引抛错的二进制。

---

## A133 — 归属方认得出的改名 Swift 类，在跨引擎的遵守者里被丢掉（2026-12-27 type-relationship-queries 自审第 3 轮 R3-3，**不修**）

- **裁决**：不修。
- **发现**：RuntimeViewer 附加到别的进程，目标镜像用分类给系统里一个 `@objc(OtherName) class Name` 加协议，再查这个协议的遵守者。目标进程只知道 runtime 名 `OtherName`；归属方按它找到类，树根换成了 Swift 一面 `Module.Name`，`RuntimeObject.isNamed(_:)` 拿显示名、mangled 名、末段名去比，都对不上，列表就少这一条。
- **复现 / 是否误报**：由读码得出，没有实际附加进程跑过，系统里有没有这样的类也没查。
- **与基线对比**：不是回归。目标进程的镜像给系统类加的遵守，基线上一条都不列。
- **为什么不修**：与 A131 同类：引擎之间只传类型的一个名字。单独给这一处补比对，要让归属方的应答多带一个名字，影响面只有改过名又被别的进程加了协议的系统类。
- **复审条件**：与 A131 一起处理；或有人遇到。

---

## A134 — 检查输出路径时会不会清空符号链接指向的文件（2026-12-27 type-relationship-queries 自审第 3 轮 R3-6，**误报**）

- **裁决**：误报。
- **发现**：`-o` 指向不可写目录里的一个符号链接，链接指向可写目录里已有的文件。`ProductDestination.checkCanBeWritten()` 判为写不进去后真的写一次来取错误，如果原子写会先解开链接，旧文件就被清空了。
- **复现 / 是否误报**：实测不成立。在 0555 的目录里放这样一个链接，跑 `swift-section hierarchy Nowhere … -o <链接>`，报没有写权限、退出码 1，目标文件一个字节没变：原子写在链接所在的目录里建临时文件，那一步就失败了。
- **复审条件**：Foundation 的原子写改成先解开链接。

---

## A135 — 只编进调用方的公开函数读成 `internal`（2026-12-28 access-level-recovery 自审第 1 轮 R1-4，**不修**）

- **裁决**：不修，作为已知局限写进文档。
- **发现**：本模块里标了 `@_alwaysEmitIntoClient` 或 `@export(implementation)` 的公开函数，`--emit-access-levels` 印成 `internal`。
- **复现 / 是否误报**：属实。macOS 27.2 的 SwiftUICore 里有两个：`Layout.callAsFunction(_:)`、`VectorArithmetic.scaled(by:)`，SDK 里都是公开的。
- **与基线对比**：新选项带来的，默认关闭；不带选项时没有这行输出。
- **为什么不修**：分辨不了。编译器给这类函数的符号是 hidden 的弱定义，链接之后弱定义标记也没了，`nm -m` 里和 `internal` 函数一样是 `non-external (was a private external)`。从别的模块复制进来的能靠模块名认出，不下结论；本模块自己的没有任何依据。
- **已写明的地方**：`interface` 的文件头、两个子命令的 `--help`、README、插件的 skill、[AccessLevelRecovery.md](Modules/SwiftInspection/AccessLevelRecovery.md)。
- **复审条件**：链接器开始保留弱定义标记；或做了「拿 SDK 的 `.swiftinterface` 对照」这个后续项，它能把系统框架里的这几个认出来。

---

## A136 — `@objc @implementation` 类里没有访问器的存储属性不判级别，写成 `// access: unknown`（2026-12-28 access-level-recovery 自审第 2 轮 R2-5，**不修**）

- **裁决**：不修，规则文档写明这个例外。
- **发现**：优化后没了访问器的存储属性，在普通类里判成「不公开」，在 `@objc @implementation` 类里两种输出都不下这个结论。当时什么都不写，2026-12-28 晚起写 `// access: unknown`；字段偏移符号带私有鉴别符的仍判 `fileprivate`。
- **复现 / 是否误报**：属实，读代码确认。
- **与基线对比**：新选项的行为，不是回归。
- **为什么不修**：这种类的公开属性由 Objective-C 头文件声明，经 `objc_msgSend` 到达，优化后只剩 ObjC thunk、没有 Swift 访问器是正常的，「没有访问器」说明不了它不公开。照普通类的规则写，会把头文件里公开的属性写错。
- **复审条件**：索引能告诉哪些属性是头文件声明的，剩下的就可以下结论。

---

## A137 — 带约束的 extension 里声明的类型，它的 extension 不在自己的条目里（2026-12-29 member-addresses-and-type-interface 自审第 2 轮 R2-5，**不修**）

- **裁决**：这次不修，记为该提案的后续项。
- **发现**：`extension Free where Value: Sendable { struct Inner<Element> {} }` 再加 `extension Free.Inner where Element == Int { … }` 时，`SwiftInterfaceEntryCatalog` 给后者单列一个 `typeExtension` 条目，而不是并进 `Inner` 的条目：归组按键的写法查表，符号写出 `Sendable`，描述符不记。
- **复现 / 是否误报**：属实，现编两段源码即可看到。
- **与基线对比**：RuntimeViewer 的 `allObjects()` 一直如此，搬进库时原样保留；整份 interface 不漏也不重，契约测试照样通过。
- **为什么不修**：改成按「同一声明」比较会让宿主侧边栏的条目变少、类型条目变长，要另行核对全部系统镜像；按名字查一个类型（`entries(for:)`）已经两条都找得到。
- **复审条件**：做这个后续项时；或有宿主因为多出的条目报问题。

---

## A138 — 声明在别的镜像的泛型类型的 extension 里的类型，从 Swift 3.0–4.0 的文件里整个读不出来（2026-12-31 legacy-swift-metadata 自审第 1 轮 R1B-4，**不修**）

- **裁决**：不修，写进已知不足。
- **发现**：3.0–4.0 编译的文件里有 `extension Array { struct Cursor {} }` 时，`Cursor` 不在输出里，只在跳过的记录里留一条，与后一版比较显示成新增（`Swift3TypeGraph`）。
- **复现 / 是否误报**：属实，`Swift3TypeTests.extensionOfForeignGenericType` 固定了这个行为。
- **与基线对比**：基线完全读不了这种文件，不是回归。
- **为什么不修**：写出 5.x 的扩展上下文要知道被扩展类型有几个泛型参数，旧文件里只有声明它的镜像知道。10.12.6 与 10.13.6 的系统镜像里没有这种类型。
- **已写明的地方**：[LegacySwiftMetadata.md](Modules/LegacySwiftMetadata.md)「已知的不足」。
- **复审条件**：有真实文件受影响时。被扩展类型在本镜像有遵循的，`Swift3KnownConformances` 已经知道它的签名；标准库那几个可以照约束表的办法列出参数个数。

---

## A139 — 绑定信息里有不认识的特殊库序号时，进程在 MachOKit 里终止（2026-12-31 legacy-swift-metadata 自审第 2 轮 R2A-2，**不在本库修**）

- **裁决**：不在本库修，等 MachOKit 发版后抬高依赖下限。
- **发现**：旧式绑定信息（`LC_DYLD_INFO`）的操作码位置出现 0x31–0x3C 时，MachOKit 0.57.100 的 `BindOperation.readNext` 直接 `fatalError`；转写旧文件会读绑定信息（`LegacyImage+References.swift`），所以也会走到。
- **复现 / 是否误报**：代码路径属实，只有坏文件才有这种字节，没有实跑。
- **与基线对比**：基线上也有：读 5.x 的旧式绑定信息走同一个读取器。
- **为什么不修**：上游已改成读到这里就结束，在它的 `next` 上，还没发版；在本库先查一遍等于重写那个读取器。
- **已写明的地方**：[LegacySwiftMetadata.md](Modules/LegacySwiftMetadata.md)「已知的不足」。
- **复审条件**：MachOKit 发版时，抬高 `Package.swift` 的下限并删掉那条已知不足。

---

## A140 — 自己指定对齐的结构体没有字段表，仍让整个 4.2 文件登记 `fieldTypes`（2026-12-31 legacy-swift-metadata 自审第 2 轮 R2B-1，**不改**）

- **裁决**：不改，保持登记。
- **发现**：10.14.3 的 `libswiftsimd` 里 `float2` 等 12 个结构体标着「不支持反射」，编译器本来就不写字段表，却算作「没有记录」；C 枚举与 `@objc` 枚举同样的情况不算。
- **复现 / 是否误报**：现象属实，建议的改法会带来假变化：Swift 4.0 的类型描述符里有属性名，10.13.6 的 `float2` 有 `_vector`，10.14.3 只记着「有一个属性」。不登记，这 12 个属性在 10.13.6 → 10.14.3 会报成删除；登记时正确地标为看不见。
- **与基线对比**：基线读不了这些文件。
- **为什么不改**：登记只影响没有字段表的类型，不会藏掉别的变化，代价只是报告里多一句说明，而那句说明是对的：文件确实没有记录这些属性。
- **固定它的测试**：`Swift4_2TypeTests.typesWithoutFieldDescriptor`。
- **复审条件**：比较改成按类型登记「没有记录」、不再按整个文件登记时。
