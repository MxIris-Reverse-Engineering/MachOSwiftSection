# Evolution Proposals

- **项目类型**: 库（源码分发）—— SPM library product，下游仓库（RuntimeViewer、MachOKitUI、SymbolViewer 等）从源码重编译，无 ABI 约束，但每次公开 API 变更必须评估源码兼容性。`swift-section` 可执行产物是配套 CLI，不是对外契约。（完整声明见 [`Documentations/README.md`](../README.md) 头部。）

所有非平凡变更以提案形式落盘，一次改动 = 一份提案文件，从调研到落地全生命周期原地更新。状态机：`Draft` → `In Review` → `Accepted` → `In Progress` → `Implemented`，另有 `Rejected` / `Deferred` / `Withdrawn`；被否的提案保留不删。

**编号在落地时分配**（2026-08-24 起，成因：多线并行下创建期取号必撞——0008→0009、0009→0010 各让位一次，opaque 归属提案 0005→0006→0011 两次改号）：创建期文件名用 `draft-<slug>.md` 不占号、状态表编号列写 `draft`；合入长寿命共享分支（main / next）的落地 commit 里 fetch 全部远程共享分支、取 `Evolutions/` 编号全局最大值 +1，改名与互链同批完成。残余撞号以先推上共享分支者为准。0116、0118、0121、0122 随反汇编移出本仓库，号不再复用（原文在 swift-disassembler 的历史副本里）。in-flight 提案用 slug 引用；**代码与 fixture 注释引用提案只用 slug，不写编号**。演进账本 ProjectEvolutionLog 的节号同规则落地时取。存量 0001–0011 不动。

0116、0118、0121、0122 四份提案与 Deferred 的注解反汇编异常范围草案已随反汇编与代码交叉引用移出本仓库，这四个编号不再复用；早于它们、已随版本发布的 0097、0098、0113 留在这里作历史。

| # | 标题 | 状态 |
|---|------|------|
| [cross-repository draft](https://github.com/MxIris-Reverse-Engineering/swift-decompiler/blob/fix/microcode-operand-pairs/docs/evolutions/draft-nested-coordinate-field-extents.md) | 嵌套坐标字段的精确访问大小：由 swift-decompiler 维护唯一提案；本库补充经校验的字段大小 | In Progress |
| [0001](0001-symbol-name-offsetization.md) | SymbolIndexStore 符号名 offset 化：驻留字符串换字符串表引用 | Implemented |
| [0002](0002-declaration-model-descriptor-slimming.md) | 声明模型 descriptor 化：TypeDefinition / ExtensionDefinition / ProtocolDefinition 不再驻留急切解析的胖 wrapper | Implemented |
| [0003](0003-symbol-row-bucket-flattening.md) | SymbolIndexStore `[UInt32]` 行号桶扁平化：单元素桶内联化 | Implemented |
| [0004](0004-arm64e-signed-vwt-pointer-hardening.md) | arm64e 签名 VWT 指针加固：进程内裸读 strip + 真 PAC 环境的回归验证形态 | Implemented |
| [0005](0005-event-based-degradation-reporting.md) | 降级上报统一走事件：库侧不再自选落点，Dispatcher 兜底零 handler | Implemented |
| [0006](0006-final-keyword-and-lazy-accessor-type-recovery.md) | `final` 成员关键字还原与 lazy var 访问器类型修正（issue #106 §1/§4） | Implemented |
| [0007](0007-extension-container-dedup-and-default-impl-attribution.md) | Extension 容器索引期去重与协议默认实现归属标注（issue #106 §5） | Implemented |
| [0008](0008-interface-header-and-export-status-annotations.md) | Interface 文件头部与导出状态标注（issue #106 §2/§3/§8） | Implemented |
| [0009](0009-type-indexing-revival.md) | TypeIndexing 重启：`__C` 类型模块归属解析的索引管线修复与重构（两线合并时由 0008 重排至 0009，见提案「编号说明」） | Implemented |
| [0010](0010-community-type-mapping-bundles.md) | 补充类型映射：私有框架 `__C` 类型的用户自备 APINotes 加载（AttributeGraph 等；合并时由 0009 重排） | Implemented |
| [0011](0011-opaque-primary-associated-type-attribution.md) | opaque 返回类型的 primary associated type 归属：anchor 协议裁决 + 协议事实解析链（main 直落线并入 next 时由 0006 重排） | Implemented |
| [0012](0012-in-process-metadata-type-builder.md) | RuntimeMetadataTypeBuilder：TypeBuilder 的首个生产 conformer，node → 进程内活 metadata | Implemented |
| [0013](0013-swift-evolution-interface-builder.md) | SwiftEvolutionInterfaceBuilder：ABI 演进的并集注解接口渲染（`evolution --interface`） | Implemented |
| [0014](0014-unify-interface-renderers.md) | 统一 diff / evolution 接口渲染器的结构遍历核心（顺带修 diff accessor 双重缩进） | Implemented |
| [0015](0015-type-name-resolver-role-split.md) | TypeNameResolvable 角色化拆分：printer 查询解析器按能力分协议 | Implemented |
| [0017](0017-macho-dependencies-module.md) | 依赖闭包下沉为 MachODependencies 模块：两套依赖加载合一 | Implemented |
| [0016](0016-exported-only-interface.md) | Interface 只打印导出声明（`--exported-only`）：提案 0008 标注的过滤形态，打印期按描述符 / 派生符号 / 扩展目标裁决 | Implemented |
| [0018](0018-self-contained-abi-layer.md) | ABI 层自包含：MachOSwiftSection 不再依赖符号索引——描述符只暴露实现地址，符号查询上移 SwiftInspection，值类型下沉 MachOResolving | Implemented |
| [0019](0019-large-stack-executor-and-cross-version-parallelism.md) | 大栈任务执行器接入与跨版本并行准备：打印路径零线程跳转（执行器本体在 swift-demangling 0014），diff / evolution 多版本并行 | Implemented |
| [0020](0020-vtable-slot-attribution-via-method-descriptor-symbols.md) | vtable 槽归属改用 method descriptor 符号：ICF 折叠下的错名修正与墓碑槽还原 | Implemented |
| [0021](0021-metadata-reader-deterministic-node-extraction.md) | MetadataReader 符号引用解析去搜索化：ObjC protocol 引用与 extension 目标按 ABI 固定形状取节点，删掉靠深度优先搜索碰运气的 `typeSymbol` / `extensionSymbol` | Implemented |
| [0022](0022-rename-metadata-reader-to-symbolic-demangler.md) | `MetadataReader` 改名为 `SymbolicDemangler`：它只做 symbolic reference 回镜像解析的 demangle，与 metadata 记录无关；留一个 deprecated typealias 过渡 | Implemented |
| [0023](0023-type-import-info-identity.md) | 读取 TypeImportInfo，按运行时 `_swift_buildDemanglingForContext` 的规则给 C 导入类型定名字和种类：ABI 名覆盖、typedef 改 typeAlias、C tag 枚举改 structure、关联实体包 relatedEntityDeclName | Implemented |
| [0024](0024-exported-declaration-flag.md) | Type / Protocol Definition 的导出标志：四态 `ExportStatus` 下沉到声明模型，索引期无条件填充 | Implemented |
| [0025](0025-key-path-component-and-property-descriptor.md) | Key path component header 与 property descriptor 的 ABI 模型：`…vpMV` 符号指向的那段常量按 key path component 编码解析，四种形态（trivial / 内联偏移 / 元数据内偏移 / computed）齐全 | Implemented |
| [0026](0026-missing-abi-structures.md) | 补齐五组缺失的 ABI 结构：async / coro function pointer 记录、capture descriptor（`__swift5_capture`）、generic metadata pattern 家族、accessible function record（`__swift5_acfuncs`）、function type metadata 尾随对象 | Implemented |
| [0027](0027-locatable-layout-wrapping-macro.md) | `@LocatableLayoutWrapping`：`LocatableLayoutWrapper` 三项存储级要求（`layout` / `offset` / `init(layout:offset:)`）收进宏，97 处手写样板一次性替换 | Implemented |
| [0028](0028-offline-opaque-accessor-thunk-resolution.md) | 离线解析不透明类型的 accessor thunk：SwiftUI 那 17 条渲染成裸地址的 `Body`，其 underlying type 是 availability-conditional 的 kind-9 thunk（版本检查 + 两分支各指一个类型）。用 Capstone 反汇编把两支都解出来，新增可选 target `SwiftThunkAnalysis`（SPM trait，默认关闭）；实测 17 → 5 | Implemented |
| [0029](0029-thunk-type-construction-evaluation.md) | accessor thunk 的类型构造求值：离线解掉最后的 kind-9 引用——thunk 是只用 metadata accessor / `swift_getWitnessTable` / mangled name 实例化写成的类型构造程序，按指令顺序做符号求值即可得到每一支的类型；SwiftUI 离线 6 → 0，field record 的 kind-9 走同一条路（0028 的延续） | Implemented |
| [0030](0030-standalone-file-thunk-resolution.md) | 独立文件上的 accessor thunk 解析：第三方 app、iOS 26 及更早的模拟器运行时这类不在 dyld cache 里的 Mach-O，跨镜像调用全走 GOT bind，求值器一失败，单查找回退就把中间值当答案（`OnModifierKeysChangedModifier.Body` 印成 `_TaskModifier2`）。收紧回退；bind 名经依赖镜像的 accessor 索引解析（新增 `DependencySearchPath.systemRoot` 与 RuntimeRoot 推断）；带符号的 bound-generic accessor 直接取符号里的类型。合并 accessor `…MaTm` 留给下一个提案 | Implemented |
| [0031](0031-merged-accessor-inline-evaluation.md) | 合并 accessor 的内联求值：SwiftUICore 剩下两个 `Mutex` 字段的 thunk 调的是编译器合并的 `…MaTm` 函数体（真正的 accessor 从 `x3` 传入，函数体只查缓存、`blr x3`），类型信息全在调用方寄存器里。求值器现在跟进本镜像内没名字的被调函数（带当前寄存器状态的子求值器）、解码 `blr`、把 GOT bind 槽读出来的函数指针当函数引用；可用性检查绝不跟进，递归不跟进，深度上限 3。iOS 26.5 模拟器与 macOS cache 的 SwiftUICore 未读 2 → 0 | Implemented |
| [0032](0032-cache-stub-islands-and-unmodelled-instructions.md) | cache 里的 stub island，和不认识的指令不再被跳过：iOS 设备 cache 的跨镜像调用是 `bl` 到镜像之间的跳板（读槽的 stub 或算地址的 island），环境对任何地址都认跳板并对目标再认一次；不认识的条件跳转放弃那一支（直行落点是 `brk` 的例外，按跳走）、不认识的指令作废它写的寄存器、PAC 指令保值。iOS 26.3.1 SwiftUI 7 → 0、SwiftUICore 2 → 0 | Implemented |
| [0033](0033-by-name-opaque-reference-expansion.md) | 按名字引用的 opaque 类型也展开：独立文件的 witness 用到别的镜像的 `some` 结果时只有一个 bind 名，demangler 解成 `opaqueReturnTypeOf`，dump 印 `<<opaque return type of …>>`，interface 更是把 conformer 印成 witness。rewriter 把描述符符号名重新 mangle 出来、按搜索路径定位镜像、在那个镜像里展开。iOS 26.5 模拟器 SwiftUI dump 207 行 witness → 0 | Implemented |
| [0034](0034-interface-printer-node-kind-parity.md) | interface 打印器与上游 NodePrinter 的 node kind parity：`dispatchPrintName` 五问全否就什么都不写，缺 `case` 的 node kind 静默渲染成空串（SwiftUI 上 `Predicate<>` 201 处、`-> ` 8 处、`init<>()` 122 处）；补齐类型位置上缺失的 kind，空泛型参数列表不再加尖括号 | Implemented |
| [0035](0035-node-printer-declaration-layer-and-context-roles.md) | NodePrinter 补声明层协议、Context 按层拆角色：三个成员 printer 的重复逻辑与 9 个字段样板收进默认实现，每个 `*NodePrintable` 只声明自己读写的 Context 属性 | Implemented |
| [0036](0036-objc-subcommands.md) | 把 objc-section 并入 swift-section：`swift-section objc` 子命令组（只搬命令行，ObjC 的库仍在 MachOObjCSection；与 objc-section 0.8.106 逐字节对比一致） | Implemented |
| [0037](0037-agents-md-slimming.md) | AGENTS.md 瘦身：指令文件回归指令，架构细节回归文档 | Implemented |
| [0038](0038-field-layout-renderable-decoupling.md) | FieldLayoutRenderable 不再继承 MachOSwiftSectionRepresentableWithCache：渲染能力与 reader 能力解耦，上层约束改用组合 typealias `MachOFieldLayoutRenderable` | Implemented |
| [0039](0039-builtin-borrow-support.md) | `Builtin.Borrow` 支持：Swift 6.4 新元数据种类的读取、进程内构建与静态布局 | Implemented |
| [0040](0040-raw-layout-artificial-field-handling.md) | `@_rawLayout` 人造字段、空名字 enum case 与静态布局的依赖搜索路径 | Implemented |
| [0041](0041-interface-hides-compiler-synthesized-members.md) | interface 不打印编译器合成的成员：actor 默认存储与 property wrapper 的 `_x` / `$x` | Implemented |
| [0042](0042-swift-declaration-file-layout.md) | SwiftDeclaration 模块的文件归位与 TypeDefinition 拆分 | Implemented |
| [0043](0043-annotated-symbol-payload.md) | `AnnotatedSymbol<Payload>`：构建期符号包装泛型化，两个 offset 不再同名 | Implemented |
| [0044](0044-opaque-parameters-for-single-use-generics.md) | 只用一次的泛型参数改写为 opaque parameter（`some`）：522 处签名去掉只出现一次的 `<MachO: …>` / `<Context: …>` | Implemented |
| [0045](0045-opaque-reference-spelling-and-member-projection.md) | 展不开的 opaque 引用改用 `@_opaqueReturnTypeOf` 拼法，`(some P).Element` 化简为 type witness，`numUnderlyingTypeArguments` 改名 | Implemented |
| [0046](0046-objc-implementation-class-recognition.md) | 识别 `@objc @implementation` 类：ObjC class 数据与 Swift 符号的联合归属——interface 标注 + 存储属性还原，dump 新增 `objcImplementationClasses` 段 | Implemented |
| [0047](0047-objc-ancestor-override-recovery.md) | 从 ObjC 祖先链还原 `override`：ObjC 派生 Swift 类与 `@objc @implementation` 类的覆写成员 | Implemented |
| [0048](0048-objc-member-selector-recovery.md) | 从 ObjC 方法表还原每个 `@objc` 成员：strip 后的 `@objc`、显式 selector 与 category 成员 | Implemented |
| [0049](0049-objc-ancestor-dependency-closure.md) | ObjC 祖先链走依赖闭包：独立文件上的父类与 category 目标类按名字在依赖镜像里解析 | Implemented |
| [0050](0050-symbolic-mangling-symbol-index.md) | `_symbolic` 符号索引：被符号引用的对象 → 编译器写下的完整名字 | Implemented |
| [0051](0051-agent-plugin.md) | `swift-section` 的 agent 插件：教 agent 用 CLI 的 skill 随仓库发布，Claude Code 与 Codex 直接安装 | Implemented |
| [0052](0052-objc-custom-class-name.md) | 改过 ObjC 运行时名的 Swift 类：打印 `@objc(Name)`，并按描述符指针配对它的类对象 | Implemented |
| [0053](0053-shared-cache-composition-and-eviction-registry.md) | 按镜像缓存整治：`SharedCache` 去继承、键去装箱、驱逐收口到注册表 | Implemented |
| [0054](0054-interface-descriptor-only-vtable-members.md) | interface 按 vtable 槽位顺序打印类成员，补上只剩 method descriptor 符号的成员 | Implemented |
| [0055](0055-group-sources-by-layer.md) | `Sources/` 按层分组 | Implemented |
| draft | [静态布局引擎读取 accessor thunk 背后的字段类型](draft-static-layout-through-accessor-thunks.md) | Draft |
| [0128](0128-member-addresses-and-type-interface.md) | 成员地址与单类型接口下沉：一个类型印什么、有哪些成员只留一份规则（跨仓库，MachOObjCSection 与 RuntimeViewer 参与） | Implemented |
| [0056](0056-visibility-regions.md) | 标记模式：一次打印全量 interface，并标出每段内容受哪个开关控制 | Implemented |
| [0057](0057-reading-context-migration.md) | 读取接口统一到 ReadingContext：传 machO 与直接用指针的旧接口废弃 | Implemented |
| [0058](0058-swift-section-kit.md) | 把 swift-section 的功能抽成 SwiftSectionKit 库，CLI 只剩一层包装 | Implemented |
| [0059](0059-dump-declaration-identity.md) | SwiftSectionKit：dump 把每个声明的种类与名字一并交给输出端 | Implemented |
| [0060](0060-evolution-interface-available-annotations.md) | evolution 联合接口的 @available 生命周期标注（真属性 + 位图注释保留） | Implemented |
| [0061](0061-dyld-shared-cache-path-versions.md) | 测试用的 dyld shared cache 路径按版本取 | Implemented |
| [0062](0062-local-type-context-names.md) | 局部类型的名字：找回函数与闭包上下文 | Implemented |
| [0063](0063-private-declarations.md) | 私有声明：从名字取 discriminator，按镜像反推源文件 | Implemented |
| [0064](0064-module-selectors.md) | 适配 SE-0491：interface 与 dump 可用模块选择器（`Module::Name`）写限定名 | Implemented |
| [0065](0065-faster-lazy-definition-indexing.md) | 并行打印下的惰性索引提速：同一地址的符号按归属查表、属性包装器目录锁外查找 | Implemented |
| [0066](0066-concurrent-definition-printing.md) | 定义对象的并发打印安全：索引前置，打印期不再写定义 | Implemented |
| [0067](0067-nested-field-offset-memoization.md) | 进程内嵌套字段偏移展开的记忆化与匿名上下文判别符缓存 | Implemented |
| [0068](0068-nested-definition-regions.md) | 在父定义的打印结果里标出嵌套子定义的边界 | Implemented |
| [0069](0069-offline-generic-specialization.md) | 离线泛型特化：不经 runtime 特化泛型类型并完整打印 | Implemented |
| [0070](0070-borrow-accessors-and-suppressed-associated-types.md) | Swift 6.4 的 `borrow` / `mutate` 访问器与关联类型上的 `~Copyable` | Implemented |
| [0071](0071-swift-capstone-7.md) | 迁到 swift-capstone 7.0：解码器改用 `Disassembler<AArch64>` | Implemented |
| [0072](0072-cross-reference-analysis.md) | 交叉引用分析：从机器码读出每个函数引用了什么 | Implemented |
| [0073](0073-protocol-requirement-placement.md) | 协议约束可选写在各自的关联类型上 | Implemented |
| [0074](0074-private-declaration-source-files.md) | dump 与 interface 标出私有声明来自哪个源文件 | Implemented |
| [0075](0075-wrapped-reader-recognition.md) | 包装类型读取器的识别：库看穿宿主的包装，按底下的读取器回答 | Implemented |
| [0076](0076-objc-runtime-send-entry-points.md) | 交叉引用把 libobjc 的专用发送入口记成消息发送 | Implemented |
| [0077](0077-thunk-only-objc-members.md) | 只剩 `@objc` thunk 或 initializing entry point 的成员照样建出来 | Implemented |
| [0078](0078-objc-classes-without-class-objects.md) | 没有 class object 的 Swift 类：从 Swift 元数据读出它们的 ObjC 类数据 | Implemented |
| [0079](0079-swift-declared-objc-protocols.md) | Swift 源码定义的 `@objc` 协议，以及类对 ObjC 协议的遵循 | Implemented |
| [0080](0080-objc-evolution-interface.md) | `objc evolution --interface`：带演进标注的合并 ObjC 头文件 | Implemented |
| [0081](0081-evolution-unobservable-presence.md) | evolution 与 diff 区分「不存在」和「看不见」 | Implemented |
| [0082](0082-image-group-evolution.md) | 一个版本由一组 image 组成的演进 | Implemented |
| [0083](0083-exported-only-marking-mode.md) | 导出过滤进入标记模式，C 导入类型不再判成未导出 | Implemented |
| [0084](0084-comment-structure.md) | 注释结构标记：打印器给每条注释标出种类和各段角色 | Implemented |
| [0085](0085-abi-flag-words-bit-field.md) | ABI 层的 flag word 改用 `@BitField`，修掉三个读错位的访问器 | Implemented |
| [0086](0086-shared-dependency-openings.md) | 依赖定位器共享同一路径的打开，不再按根重开 cache 与显式文件 | Implemented |
| [0087](0087-resolvable-locatable-layout-wrapper-macro.md) | `@ResolvableLocatableLayoutWrapper`：样板宏改名并补上遵循 | Implemented |
| [0088](0088-machofile-performance.md) | 离线读取追平进程内：去掉 MachOFile 独有的开销，再压两边共用的部分 | Implemented |
| [0089](0089-swift-objc-interop-module.md) | 把 SwiftInspection 的 ObjC 部分拆成 SwiftObjCInterop 模块 | Implemented |
| [0090](0090-objc-imported-declarations.md) | ObjC 类、category 与协议按 ClangImporter 的规则建成 Swift 声明 | Implemented |
| [0091](0091-export-verdict-without-local-symbols.md) | 没有本地符号的镜像里，扩展中的类型与私有 `@objc` 协议也给出导出结论 | Implemented |
| [0092](0092-existential-any.md) | interface 与 dump 给 existential 写上 `any`，并修好 constrained existential 字段的类型 | Implemented |
| [0093](0093-observable-macro-folding.md) | 识别 `@Observable` 宏：interface 默认折叠它的展开 | Implemented |
| [0094](0094-init-accessor-recovery.md) | 还原 SE-0400 的 init accessor | Implemented |
| [0095](0095-observable-nested-expansion.md) | `@Observable` 的展开分两层：先出 `@ObservationTracked`，再展开它 | Implemented |
| [0096](0096-swift-first-imported-declarations.md) | Swift 实现的类，导入声明以 Swift 一侧为准 | Implemented |
| [0097](0097-offline-cross-references-and-symbolication.md) | 交叉引用与地址符号化扩展到磁盘文件和归档 dyld cache（所属愿景：不依赖 IDA 的逆向） | Implemented |
| [0098](0098-move-cross-reference-layers.md) | 交叉引用的核心层与 ObjC 层迁出本库，进 MachOKitExtensions 与 MachOObjCSection（所属愿景：不依赖 IDA 的逆向） | Implemented |
| [cross-repository MachOKitExtensions 0002](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Evolutions/0002-move-reading-and-resolving-modules.md) | 把 MachOReading 与 MachOResolving 迁入 MachOKitExtensions 2.0.0：由那边维护唯一提案；本库删掉这两个 target，同时删掉 0057 废弃的读取写法 | Implemented |
| [cross-repository MachOKitExtensions 0003](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Evolutions/0003-move-macho-infrastructure-modules.md) | 其余 MachO 基础模块迁入 MachOKitExtensions 2.0.0，`MachOSymbols` 拆出 C/C++ 符号索引：由那边维护唯一提案；本库的 Swift 符号索引改名 `SwiftSymbols` / `SwiftSymbolIndexStore` | Implemented |
| [cross-repository MachOKitExtensions 0004](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Evolutions/0004-split-symbol-language.md) | 符号语言的判断归各自的包：由那边维护唯一提案；本库在 `SwiftSymbols` 定义 `SymbolLanguage.swift` 与 Swift 名字的判断，新 C target `SwiftSymbolsRegistration` 在镜像加载时注册；MachOKitExtensions 下限抬到 3.0.0 | Implemented |
| [0099](0099-tuist-workspace.md) | Tuist 开发 workspace：第三方依赖走二进制缓存，上游库可切换为本地检出 | Implemented |
| [0100](0100-fixture-suite-macro.md) | `@FixtureSuite` 宏：夹具测试套件开头的固定写法由宏生成 | Implemented |
| [0101](0101-swift6-mode-and-upcoming-features.md) | MachO 系列库统一 Swift 6 语言模式并开启三项 upcoming feature：MachOKit 切 Swift 6，六个包开启 `ExistentialAny`、`MemberImportVisibility`、`InferIsolatedConformances`（跨仓库唯一提案） | Implemented |
| [0102](0102-multiline-type-formatting.md) | 长类型拆行：放不下的类型按括号结构拆成多行 | Implemented |
| [0103](0103-cross-reference-test-scan-load.md) | 跨引用测试的整份 cache 扫描限并发，Tuist 工作区里扫描模块在 Debug 下开优化 | Implemented |
| [0104](0104-shared-macho-testing-support.md) | 测试支持的通用部分迁入 MachOKitExtensions：两个包共用 MachOFixtureSupport 与 MachOTestingSupport | Implemented |
| [0105](0105-swift-type-indexing-package.md) | 类型索引独立成 swift-type-indexing 包，并接入 MachOObjCSection 与 RuntimeViewer（跨仓库唯一提案） | Implemented |
| [0106](0106-c-imported-type-name-spelling.md) | C 导入类型的名字统一成 Swift 名，并能切换回 C 名（跨仓库唯一提案，RuntimeViewer 参与） | Implemented |
| [0107](0107-moved-swift-type-modules.md) | 被 SDK 搬过家的 Swift 类型，按现在声明它的模块打印（跨仓库唯一提案，swift-type-indexing 参与） | Implemented |
| [0108](0108-private-cf-type-modules.md) | 私有 CF 类型按导出 `GetTypeID` 的镜像解析所属模块 | Implemented |
| [0109](0109-consistent-c-imported-type-spelling.md) | C 导入类型的拼写补齐：同名类型去掉 `__C`，布局注释跟着打印器的拼写 | Implemented |
| [0110](0110-unify-evolution-integration-suites.md) | IntegrationTests 的演进套件合并：Swift 与 ObjC 共用一套版本轴 | Implemented |
| [0111](0111-unify-diff-and-interface-integration-suites.md) | IntegrationTests 的 diff 与接口套件合并：三类手检输出共用一套骨架 | Implemented |
| [0112](0112-objc-ivar-type-recovery.md) | `@objc @implementation` 只剩 ivar 的存储属性按 ObjC 类型还原 Swift 类型 | Implemented |
| [0113](0113-cross-reference-recall-gaps.md) | 交叉引用补漏：按 Swift 类型查询、GOT 槽地址、selector 引用与 ivar 读法（所属愿景：不依赖 IDA 的逆向） | Implemented |
| [0114](0114-swift-declaration-model-indexing-layout.md) | SwiftDeclaration 的目录分成公开模型与索引代码两块（2026-11-06 落地，2026-12-01 补记编号） | Implemented |
| [0115](0115-swift-declaration-type-naming.md) | SwiftDeclaration 的类型名按角色统一后缀（2026-11-06 落地，2026-12-01 补记编号） | Implemented |
| [0117](0117-fixture-walk-snapshots.md) | fixture 测试改为遍历快照与测试时现编，fixture 改名 SwiftFixture，基准换 Xcode 27.2 | Implemented |
| [0119](0119-outlined-accessor-thunks.md) | 读出被 machine outliner 拆开的 accessor thunk：outlined helper、opaque 类型分支与 re-export 依赖 | Implemented |
| [0120](0120-runtime-built-thunk-types.md) | 读出第三方 app 里在运行时拼类型的 accessor thunk | Implemented |
| [0123](0123-in-process-accessor-thunks-from-file.md) | 进程内也读出泛型 View 的 `Body`：从镜像的磁盘文件读 accessor thunk | Implemented |
| [0124](0124-members-of-types-in-constrained-extensions.md) | 找回约束 extension 里的类型丢掉的成员 | Implemented |
| [0125](0125-optional-none-encoding.md) | 离线算出 `nil` 的具体字节：`Optional` 的布局与 extra inhabitant 的取值 | Implemented |
| [0126](0126-type-relationship-queries.md) | 类型关系查询下沉：继承链、子类、遵守者只留一份实现（跨仓库，MachOObjCSection 与 RuntimeViewer 参与） | Implemented |
| [0127](0127-access-level-recovery.md) | 从二进制恢复访问级别：`public`、`internal`、`fileprivate` 与收窄的 setter | Implemented |
| [0129](0129-legacy-swift-metadata.md) | 读取 Swift 3.0–4.2 的元数据：打开旧文件时转写成 5.x 布局 | Implemented |
| draft | [LegacySwiftMetadata 的读取端改成 Swift 5 层的写法](draft-legacy-reader-record-wrappers.md) | In Progress |
| [cross-repository RuntimeViewer 0127](https://github.com/MxIris-Reverse-Engineering/RuntimeViewer/blob/next/Documentations/Evolutions/0127-index-memory-slimming.md) | 索引瘦身：ObjC 成员打印时才解析，Swift 符号索引紧凑存放：由 RuntimeViewer 维护唯一提案；本库的部分是 Swift 符号索引改用平铺的偏移表（`SymbolRowOffsetTable`）与每行 4 字节的根节点下标（`RootNodeIndexTable`）、`symbolRowsByKind` 冻结时收紧容量，`TypeDefinition` / `ExtensionDefinition` 的成员装进按需分配的盒子；跟上 MachOObjCSection 的按需解析，删掉没有调用方的 `ObjCInterfaceIndexerClassHierarchyProvider` 与 `registerObjCClassHierarchyProvider(_:)`，`objc dump` 共用一个解析会话 | In Progress |
| [cross-repository MachOKitExtensions draft](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Evolutions/draft-device-cache-local-symbols.md) | 读出真机 dyld shared cache 的本地符号名：由 MachOKitExtensions 维护唯一提案；本库的 `SwiftSymbolIndexStore` 经 `SymbolSweep` 自动得到真名，`MachOThunkEnvironment` 认自己镜像里的运行时辅助函数时也读它 | In Progress |
