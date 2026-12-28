# 0127 - 从二进制恢复访问级别：`public`、`internal`、`fileprivate` 与收窄的 setter

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-28
- **最后更新**: 2026-12-29
- **所属愿景**: 无
- **关联提案**: [0008](0008-interface-header-and-export-status-annotations.md)（`// not exported` 标注，本提案不改它）；[0016](0016-exported-only-interface.md)、[0083](0083-exported-only-marking-mode.md)（按导出过滤与标记模式）；[0024](0024-exported-declaration-flag.md)（类型与协议的 `ExportStatus`，本提案的类型级判断建立在它之上）；[0025](0025-key-path-component-and-property-descriptor.md)（property descriptor 的结构与发出条件）
- **实现分支 / PR**: `feature/access-level-recovery`，从 `next` 切
- **配套文档**: [`AccessLevelRecovery`](../Internal/Modules/SwiftInspection/AccessLevelRecovery.md)（维护者读的规则与陷阱）
- **网页版**: 同目录同名的 `.html`

## 摘要

`swift-section interface` 与 `dump` 新增 `--emit-access-levels`，默认关闭。打开后，interface 在类型、协议、成员与全局声明前写出访问级别关键字；关键字说不清的（只知道「不公开」、只知道范围由外层限定、没有依据、setter 比属性更窄），在上面加一行注释。凡是源码里能写级别的声明，打开选项后都有交代。dump 用注释写出级别和依据。结果同时存进声明模型，RuntimeViewer 等宿主直接读。

`public` 是上限：`package` 与 `@usableFromInline internal` 在二进制里和它没有区别。

## 动机

- **interface 现在看不出一个声明能不能从外面用。** 私有的、内部的、公开的成员并排印出，写法完全一样。读系统框架时，最想先知道的就是哪些能调。
- **现有的两个选项只回答导出与否。** `--emit-export-status` 给不导出的成员加 `// not exported`，`--exported-only` 把它们滤掉；都不区分 `internal` 和 `private`，存储属性没有访问器符号时干脆不表态（`SwiftDeclarationPrinter+Headers.swift:711` 一带的注释写明了）。
- **文档把话说过了头。** `InterfaceHeader.swift:191` 印在每份文件头里的「internal vs fileprivate 不可恢复」、术语表的「`internal`/`fileprivate`/`private` 不可恢复」、`ExportedOnlyInterfaceFiltering.md:10` 都与本次实测不符：私有鉴别符与导出表合起来就能分开这几级。

## 前期调研

编译器源码在 `/Volumes/SwiftProjects/swift-project/swift`；实测用 Swift 6.4（Xcode 27.2），机器是 JHs-Mac-Studio-Ultra。

### 编译器怎么处理访问级别

- **级别先被归并再变成链接属性。** `lib/SIL/IR/SIL.cpp:36` 的 `getDeclLinkage`：`public` 与 `open` 得到同一种，`package` 另有一种但到 LLVM 层与 `public` 相同（`lib/IRGen/GenDecl.cpp:2365`），`internal` 是 hidden，`fileprivate` 与 `private` 都是 private。
- **`private` 在此之前已经当成 `fileprivate`。** `lib/AST/Decl.cpp:5350` 的 `getEffectiveAccess` 把 `Private` 直接改成 `FilePrivate`；`@usableFromInline` 改成 `Public`；`-enable-testing` 把 `internal` 抬成 `Public` 或 `Open`；成员的级别不超过外层类型的。
- **私有鉴别符只在最外层的私有声明上。** `lib/AST/Decl.cpp:3885` 的 `isOutermostPrivateOrFilePrivateScope`：私有类型里面的成员没有自己的鉴别符。
- **property descriptor 的条件**是 getter 的链接属性属于公开或 `package`（`lib/SIL/IR/SIL.cpp:479`）。协议要求、覆写、全局变量、`~Copyable` 类型的属性、`mutating get`、带 `inout` 或函数类型下标参数的下标都不发。
- **没开 library evolution 的 `open` 类，全部方法符号都导出**，`private` 的也一样（`lib/SIL/IR/SILDeclRef.cpp:1853` 的 `getSubclassScope`）。method descriptor（`Tq`）仍按声明自己的级别给链接属性（`lib/IRGen/Linking.cpp:661`），不受影响。
- **私有鉴别符分不出 `private` 与 `fileprivate`。** 写不写它只看上一条的函数，两种级别走同一个分支，内容是按文件名算出的哈希。
- **`@_spi` 不进二进制。** 代码生成里只有 `lib/IRGen/TBDGen.cpp` 写 SDK 的 API 清单时读它。

### 探针实测

一个覆盖各级别的库，六种容器、二十多个成员，用五种方式编译。E 是导出，P 是「曾是 private external」（即 hidden），L 是普通本地符号，`*` 表示名字带私有鉴别符。取 `-Onone` 的一部分：

| 成员 | 结构体 getter | 开放类 getter | 开放类 `Tq` | property descriptor |
|---|---|---|---|---|
| `public` / `package` / `@usableFromInline` | E | E | E | 有，E |
| `internal` | P | E | P | 无 |
| `fileprivate` / `private` | L`*` | E`*` | L`*` | 无 |
| `public private(set)` 的 setter | P | E | L | — |
| `public internal(set)` 的 setter | P | E | P | — |

- `public`、`package`、`@usableFromInline` 三种在任何编译方式下，留下的符号种类与可见性都一样。`open` 与 `public` 在开了 library evolution 时也一样。
- 加 `@_spi` 与不加的同样声明，符号集合相同，二进制里搜不到 SPI 组名。SPI 在源码里本来就写着 `public`，所以印成 `public` 不算错，只是恢复不出 `@_spi`。
- **优化后，不公开的存储属性在结构体里一个符号都不剩**，`internal` 与 `private` 就分不开。类的存储属性还有字段偏移符号 `Wvd`，`fileprivate` 的带鉴别符。
- **`private` 与 `fileprivate` 编出来逐字节相同**：同一份源码只换这个关键字，`-Onone` 与 `-O`、开与不开 library evolution 四种组合，动态库都没有差别（Swift 6.4.4）。
- **间接证据也不够用**：嵌套的私有类型若被外层类型以外的声明用到，就能反证是 `fileprivate`，但反过来证不出 `private`。macOS 27.3 的 AppKit 有 140 个嵌套的这种类型，只证得出 3 个；函数与属性要读机器码才知道谁在用，本库不做反汇编。
- `-enable-testing` 编出来的库，`internal` 的导出与 property descriptor 都和 `public` 相同，看不出来。
- 链接器用导出清单把 `public` 藏起来时（`-exported_symbols_list`，带不带 `-dead_strip` 都试过），`public` 的函数与 `internal` 的一样是 P，但 **property descriptor 仍在**，`internal` 的没有。

### 拿苹果框架对答案

用 `swift-symbolgraph-extract` 取 SDK 的公开接口作标准答案，对照同一 SDK 的 `.tbd`。七个框架：Combine、Charts、SwiftData、StoreKit、TipKit、WidgetKit、SwiftUICore。

- **公开属性几乎都有 property descriptor**：2,249 个有导出符号的公开属性与下标里，2,230 个有（99.2%）。缺的 19 个是 `mutating get`、`override` 和下标。另有约 70 个公开属性在二进制里没有符号，是 `@export(implementation)`、`@backDeployed` 之类只编进调用方的。
- **少数公开类型不导出描述符**：SwiftUICore 的 344 个公开类型里有 8 个，例如 `Color.ResolvedHDR`、`Edge.Corner`。原因没有查证，推测与上一条相同。镜像里若有它们的描述符，会被印成 `internal`。
- **反过来不成立**：导出的 8,896 个 property descriptor 里只有 2,230 个（25%）在公开接口里，SwiftUICore 是 992 / 6,734（15%）。其余是 SPI、`package` 或 `@usableFromInline`。
- **系统框架很少藏导出**：macOS 27.2 缓存里，有 property descriptor 却不导出的，Foundation 76 个（导出 2,920 个），SwiftUICore、SwiftUI、Combine 都是 0。Foundation 另有 101 个 dispatch thunk 不导出；Combine 有 1 个，属于一个 `internal` 协议，不是被藏的（见下一条）。被藏的都是 `package` 声明。
- **协议要求的 dispatch thunk 说明不了公开**：开了 library evolution 的模块给每个协议的每个要求都发，`internal` 协议也一样（`lib/IRGen/GenMeta.cpp:1009`）；类方法的才要求至少是 `package`（同文件 2295 行）。
- **本地符号有没有留下，按镜像不同**：同一份缓存里 Foundation、Combine、SwiftUICore、SwiftUI 留着，AppKit、WidgetKit、Charts 剥掉了。剥掉以后，不公开的成员没有名字，只剩字段记录与类型描述符。

### 现有代码可以直接用的

- `ExportStatus`（`Model/ExportStatus.swift`）已经为每个类型与协议算好「导出 / 不导出 / 不判断」，包括没有本地符号的镜像。
- `SwiftSymbolIndexStore` 能按名字问导出（`isExported(name:in:)`）、问有没有这个符号（`containsSymbol(named:in:)`）、按种类取全部符号（`symbols(of:in:)`）。property descriptor 的名字等于 getter 的名字把结尾的 `g` 换成 `pMV`，静态属性是 `gZ` 换成 `pZMV`，都不用新建索引。
- `SwiftVisibilityOption` 是标记模式的开关表，RuntimeViewer 靠它切换显示而不重新打印。

## 提议方案

### 六种结果，加上「不写」

| 结果 | 含义 | interface 的写法 |
|---|---|---|
| `public` | 模块外可见：`public`、`open`、`package`、`@usableFromInline` 之一 | `public` |
| `internal` | 模块内可见 | `internal` |
| `fileprivate` | 文件内可见：`fileprivate` 或 `private` | `fileprivate`。对 `private` 的声明它范围更大，照着写总能编过 |
| `nonpublic` | 不公开，分不出是哪级 | 不加关键字，上一行 `// access: not public (exact level unknown)` |
| `limitedByEnclosingDeclaration` | 在文件内可见的类型或函数内的局部类型里面，自己的级别没有留下记录，能看到它的范围不超过外层 | 不加关键字，上一行 `// access: limited by the enclosing declaration` |
| `undetermined` | 源码里能写级别，但镜像没有依据 | 不加关键字，上一行 `// access: unknown` |
| 没有结果（`nil`） | 这里本来就不写级别 | 什么都不加 |

本来就不写级别的有：协议要求、枚举 case、`deinit`、extension 头、关联类型与它在遵循里的 `typealias`、函数内的局部类型本身、C 导入的类型与它的成员。

所以打开选项后，**没有标注只有一个意思：这里本来就不写级别**。它不表示 `internal`。`nonpublic` 是结论，`undetermined` 是没有判断，两者不混。

### 判断一个成员

从上往下，先命中先用：

1. **不看符号的**：协议要求、枚举 case、`deinit`、关联类型 → 没有结果；私有类型或局部类型里的成员 → `limitedByEnclosingDeclaration`；协议 witness 与只剩以协议要求命名的桩的默认实现 → `undetermined`，因为那个名字说的是协议要求。默认实现是属性时，先问它自己的 property descriptor（名字写在协议的 extension 里），有就是 `public`。
2. 自己的名字带私有鉴别符 → `fileprivate`。镜像没有导出信息时，也只有这一条还能用。
3. 属性或下标有 property descriptor 符号 → `public`，**不管它导不导出**。
4. 占一个 vtable 槽位的类成员：method descriptor 导出，或 dispatch thunk 存在 → `public`；否则 → 第 6 条，**不看方法本体的符号**，因为没开 library evolution 的 `open` 类会把所有本体导出。属性里没有自己槽位的访问器（`init` 访问器、给 `~Copyable` 的值写的 `get`）跟着有槽位的读访问器判断。
5. 其余成员，自己的任一符号导出 → `public`。属性没有 getter 时把 `read` 访问器也算进来：值不能复制时编译器只发它。
6. 有符号而都不导出 → `internal`。镜像藏了导出时，只有开了 library evolution 的类里占 vtable 槽位的成员仍是 `internal`（它若公开，必有 dispatch thunk），其余 → `nonpublic`。没有 property descriptor 说明不了属性不公开：`mutating get`，容器或值是 `~Copyable`、`~Escapable`，公开了也没有。
7. 存储属性一个访问器符号都没有（剥掉符号的镜像里，类的访问器先从 method descriptor 的名字找回来）：看它的 property descriptor、`~Copyable` 类型属性的 `read` 访问器、类留下的字段偏移符号（`Wvd`），照第 2 至 6 条判断；连它们也没有 → `nonpublic`，因为公开的存储属性总有导出的读访问器。泛型参数可以是 `~Copyable` 或 `~Escapable` 的类型，成员的符号写在一个只带这种约束的 extension 里，要到那里去找。

`override`、`@objc` 成员与别的模块的声明只接受肯定的依据（第 2 至 5 条），落到第 6 条时是 `undetermined`。前两种经父类的 thunk 或 `objc_msgSend` 就能到达，自己的符号不导出说明不了问题；这与 `// not exported` 的豁免一致。后一种是编译器把 `@_alwaysEmitIntoClient` 的函数体复制进来的，复制品从不导出，原函数却是公开的；镜像没有声明那个模块的任何类型，就这样认；一个类型都没声明的镜像，看它导出的函数属于哪个模块。覆写与走 `objc_msgSend` 的成员没有自己的 method descriptor，所以在把方法本体全部导出的类里，本体导出也不算它们的依据。看类里 method descriptor 不导出的方法：本体导出，就是这样的类；本体不导出，就不是；一个这样的方法都没有，按「可能是」处理。类所在的模块开没开 library evolution，看镜像里有没有这个模块的 dispatch thunk。

### 判断类型与协议

建立在 `ExportStatus` 上：`exported` → `public`；名字带私有鉴别符，或描述符直接套在匿名上下文里（剥掉符号的镜像里名字不带鉴别符）→ `fileprivate`；`notExported` → `internal`，镜像藏了导出时 → `nonpublic`；私有类型或局部类型里面的类型 → `limitedByEnclosingDeclaration`；局部类型自己、C 导入类型 → 没有结果；其余几种不判断的状态 → `undetermined`，`@objc` 协议多是这种，它没有自己的符号。extension 头不写，因为它的级别不进二进制，里面的成员各写各的。

### 「镜像藏了导出」怎么认

两种情况：镜像里有一个 property descriptor 或类方法的 dispatch thunk 存在却不导出，这两种符号编译器只给模块外可见的声明发，不导出只能是链接器做的；或者镜像一个 Swift 符号都不导出，App 的主程序多是这样。

剥掉了本地符号的镜像看不出藏没藏，按没藏处理，这时不导出的类型仍印 `internal`。

### 收窄的 setter

属性判为 `public`，而 setter 有依据表明不公开时，上一行加 `// setter: not public`。前提是 getter 自己导出（或经 method descriptor 可见），免得把两个都被藏掉的当成收窄。然后看写入用的几个访问器（`set`、`modify` 等）：都不可见，而且它是存储的 `var`，或者镜像里有其中一个的符号，就算收窄。只读的计算属性不加。

### 两种输出

- **interface**：关键字写在 attribute 之后、其余修饰词之前（`@objc public final func`、`public static func`）。宏与 property wrapper 合成的存储印 `// access: not public`，它们在源码里没有自己的级别。
- **dump**：成员行是符号的名字而不是声明，所以一律用注释，并写出依据，例如 `// access: public (property descriptor)`、`// access: internal (symbol not exported)`。访问器各占一行，收窄的 setter 那一行自己写 `not public`。没有依据的与由外层限定的，写法与 interface 相同。

关键字与注释都包在新的 `printAccessLevel` 开关里，标记模式下宿主可以随时切换。`--emit-header` 的文件头随之改写：打开本选项时说明 `public` 的含义与 `-enable-testing` 的误判，关闭时不再说 `internal` 与 `fileprivate` 不可恢复。打开时还说明没有标注是什么意思、`fileprivate` 包含 `private`，以及三种注释各指什么。

### 没问就定的假设

- 选项名 `--emit-access-levels`，interface 与 dump 同名，不提供「只标不公开的」之类的变体。
- 外层已经限定范围的成员也写一行，不靠读者自己往上找外层。
- 注释不因为重复而省略：`internal` 类型里只知道「不公开」的成员照写。
- 判断在索引阶段无条件算好，不随选项开关，与 `ExportStatus` 一样。
- 藏了导出的镜像里，类型、自由函数、值类型的方法与静态属性宁可印 `nonpublic`，也不冒险印 `internal`。

### 非目标

- **不区分 `public`、`open`、`package`、`@usableFromInline`**：二进制里没有区别。
- **不恢复 `@_spi`**：同上，只有对照 SDK 才知道。
- **不区分 `private` 与 `fileprivate`**：编译器在生成代码前就合并了，实测见前期调研。顶层声明的两者等价，也统一写 `fileprivate`，免得两个词同时出现，让人以为真的分出来了。
- **不认本模块里只编进调用方的公开函数**（`@_alwaysEmitIntoClient`、`@export(implementation)`）：它的符号编译时是 hidden 的弱定义，链接后弱定义的标记没了，与 `internal` 无从分辨。读成 `internal`，写进文件头与 `--help`。
- **不改 `--emit-export-status` 与 `--exported-only`**：它们说的是导出表的事实，与访问级别是两件事。
- **不在 diff、snapshot、evolution 里报告级别变化**：要给快照加字段、升格式版本，单独做。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/Analysis/SwiftInspection/RecoveredAccessLevel.swift` · `RecoveredAccessLevel`、`AccessLevelEvidence` | 新增 | 四个 case 的公开枚举；依据的枚举是 `package` | 模型与宿主共用的结果。放在 `SwiftInspection` 是因为 dump 看不到声明模型 | 1 |
| `Sources/Analysis/SwiftInspection/AccessLevelRecovery.swift` · `AccessLevelRecovery` | 新增 | 按符号名判断的规则，`package` | 索引与 dump 用同一套规则 | 1 |
| `Sources/Analysis/SwiftInspection/StoredPropertySymbols.swift` · `StoredPropertySymbols` | 新增 | 一个类型的存储属性各留下哪些符号，按属性名查 | dump、特化与泛型参数可以是 `~Copyable` 的类型，字段没有折进来的访问器 | 2、4 |
| `Sources/Analysis/SwiftInspection/DescriptorExportVerdict.swift` · `DescriptorExportVerdict` | 新增 | 从 `ExportStatus` 搬来的三条判定腿，`package` | 同上：dump 也要问类型导不导出 | 1 |
| `Sources/Declaration/SwiftDeclaration/Model/ExportStatus.swift` | 修改 | 只留公开的六个值与换算，接口不变 | 判定搬走了 | 1 |
| `Sources/Symbols/SwiftSymbols/DemanglingNode+DeclaringType.swift` | 新增 | 认出编译器放类型本体成员的那种 extension；一个声明属于哪个模块 | 泛型参数可以是 `~Copyable` 的类型，成员在 extension 里 | 1 |
| `Sources/Symbols/SwiftSymbols/SymbolExportLookup.swift` · `SymbolPresence`、`SymbolExportLookup` | 新增 | 按名字问「没有 / 有但不导出 / 导出」 | 一次问很多名字，不逐个取缓存锁 | 1 |
| `Sources/Symbols/SwiftSymbols/SwiftSymbolIndexStore.swift` | 修改 | `hidesVisibleDeclarations`、`ownModules`、`modulesWithDispatchThunks`，每个镜像各算一次；按类型查字段偏移、`read` 访问器与 property descriptor 的索引 | 判断「镜像藏了导出」与「别的模块复制进来的」；存储属性没有访问器时的依据 | 1 |
| `Sources/TestSupport/SwiftSectionTestingSupport/AccessLevelFixture.swift` | 新增 | 现场编译的探针库，四种编译方式，外加两份剥掉符号的 | 真值写在成员的名字里 | 1 |
| `Tests/SwiftIndexingTests/AccessLevelRecoveryTests.swift` | 新增 | 规则与模型的测试 | — | 1、2 |
| `Model/Members/` 的 `FunctionDefinition`、`VariableDefinition`、`SubscriptDefinition`、`FieldDefinition` | 修改 | 加 `accessLevel`，后三个再加 `setterAccessLevel` | 打印器与宿主读取 | 2 |
| `Model/Definitions/` 的 `TypeDefinition`、`ProtocolDefinition`、`ObjCProtocolDefinition` | 修改 | 加 `accessLevel` | 同上 | 2 |
| `Indexing/Building/MemberAccessLevels.swift`、`Indexing/TypeDefinition/TypeDefinition+AccessLevels.swift` | 新增 | 给建好的成员填级别；类型的那一步在 `orderedMembers` 之前 | `orderedMembers` 复制成员的值 | 2 |
| `TypeDefinition+Indexing.swift`、`TypeDefinition+ClassDispatch.swift`、`ClassDispatchLookups.swift`、`ExtensionDefinition+Indexing.swift`、`ProtocolDefinition+Indexing.swift`、`TypeDefinition+Specialization.swift` | 修改 | 调用上一行；特化沿用泛型定义的级别 | extension 与默认实现的成员同样要标 | 2 |
| `Sources/Declaration/SwiftIndexing/SwiftDeclarationIndexer.swift` | 修改 | 全局变量与函数建好时填 `accessLevel` | 全局声明不归任何类型 | 2 |
| `Sources/Output/SwiftDeclarationRendering/AccessLevelRendering.swift` | 新增 | 关键字与三种新注释的工厂 | 注释必须经工厂构造，否则 `CommentConstructionScanTests` 红 | 3、4 |
| `SwiftVisibilityOption.swift`、`AnnotationRegionKind+SwiftComments.swift`、`DeclarationRenderConfiguration.swift`、`Keyword+Swift.swift` | 修改 | 标记模式的开关、区域种类、dump 的配置项、三个关键字 | — | 3、4 |
| `Sources/Output/SwiftPrinting/SwiftDeclarationPrintConfiguration.swift` | 修改 | 加 `printAccessLevel` | 打印开关 | 3 |
| `Sources/Output/SwiftPrinting/SwiftDeclarationPrinter+AccessLevels.swift` | 新增 | 打印器写关键字与注释的几个入口 | — | 3 |
| `SwiftDeclarationPrinter.swift`、`+Headers`、`+Members`、`+ObjCProtocols`、`+ObservableMacro`、`+ObjCImplementation`、`+ObjCImportedDefinitions`、`+VisibilityRegions`；`ObjCImplementingSwiftMembers.swift`、`SwiftInterfaceBuilder.swift` | 修改 | 在修饰词之前写关键字，在声明上一行写注释 | 每条印声明的路径都要经过 | 3 |
| `Sources/Output/SwiftPrinting/InterfaceHeader.swift` | 修改 | 文件头的说明随选项变化，去掉过头的说法 | 现在的说法与事实不符 | 3 |
| `Sources/Commands/SwiftSectionKit/Swift/InterfaceRequest.swift`、`Sources/Executables/swift-section/Commands/InterfaceCommand.swift` | 修改 | `emitsAccessLevels` 与 `--emit-access-levels` | 命令行入口 | 3 |
| `Tests/SwiftInterfaceTests/AccessLevelInterfaceTests.swift`、`Tests/SwiftSectionKitTests/AccessLevelRequestTests.swift` | 新增 | interface 输出的测试；dump 与 interface 说法一致的测试 | — | 3、4 |
| `Tests/SwiftSpecializationTests/AccessLevelSpecializationTests.swift` | 新增 | 特化沿用泛型类型的级别 | — | 2 |
| `Sources/Output/SwiftDump/Dumper/DumpedTypeAccessLevels.swift` | 新增 | 一个类型的头、字段与成员行各写什么 | 三个 dumper 共用 | 4 |
| `Sources/Output/SwiftDump/Dumper/` 的 `StructDumper`、`EnumDumper`、`ClassDumper`、`ProtocolDumper`、`SwiftDeclaredObjCProtocolDumper`、`ObjCImplementationClassDumper` | 修改 | 声明头、字段与成员行的注释；`@objc @implementation` 类没有访问器的存储属性不写 | dump 直接读描述符，不经声明模型 | 4 |
| `DumpRequest.swift`、`DumpCommand.swift` | 修改 | 同 interface | 命令行入口 | 4 |
| `Tests/SwiftDumpTests/AccessLevelDumpTests.swift` | 新增 | dump 输出的测试 | — | 4 |
| `RecoveredAccessLevel.swift`、`AccessLevelRecovery.swift` | 修改 | 加 `limitedByEnclosingDeclaration` 与 `undetermined`；现在返回 `nil` 的各处分别改成这两种或保留 `nil`；默认实现的属性先问自己的 property descriptor | 「没有标注」现在混着三种意思，读者分不出 | 6 |
| `TypeDefinition+AccessLevels.swift`、`MemberAccessLevels.swift`、`DumpedTypeAccessLevels.swift`、`ObjCImplementationClassDumper.swift`、`SwiftDeclaredObjCProtocolDumper.swift` | 修改 | 不判断的字段与成员改填上面两种结果 | 声明模型与 dump 说法一致 | 6 |
| `AccessLevelRendering.swift`、`SwiftDeclarationPrinter+AccessLevels.swift`、`+Headers`、`+ObjCProtocols` | 修改 | 两种新注释的工厂；`@objc` 协议与 `@objc @implementation` 类的存储属性也印注释行 | 这两处现在只印关键字或不印 | 6 |
| `InterfaceHeader.swift`、`InterfaceCommand.swift`、`DumpCommand.swift` | 修改 | 文件头与 `--help` 说明没有标注的含义 | 现在没有解释 | 6 |
| `AccessLevelRecoveryTests`、`AccessLevelInterfaceTests`、`AccessLevelDumpTests`、`AccessLevelRequestTests` 与 `AccessLevelFixture` | 修改 | 见步骤 6 的行为清单 | — | 6 |
| `AccessLevelRecovery.md`、`ReviewAdjudications.md`（A136）、`README.md`、插件 skill、`Glossary.md`、`ProjectEvolutionLog.md` | 修改 | 六种结果与没有标注的含义 | 与新规则一致 | 6 |
| `Documentations/Internal/Modules/SwiftInspection/AccessLevelRecovery.md` | 新增 | 规则、陷阱与测试锚点 | 维护者的参考 | 5 |
| `Modules/SwiftInspection.md`、`Modules/SwiftDeclaration/ExportStatus.md`、`InterfaceHeaderAndExportStatusAnnotations.md`、`ExportedOnlyInterfaceFiltering.md`、`DiffableInterfacePlan.md`、`Glossary.md`、`Roadmaps/2026-04-13-swiftinterface-dump-improvements.md`（L-16） | 修改 | 指向上一行，改正「不可恢复」 | 与事实一致 | 5 |
| `README.md`、`AgentPlugins/swift-section/skills/swift-section-cli/SKILL.md`、`CLAUDE.md`、`ProjectEvolutionLog.md` | 修改 | 新选项、`public` 的含义、模块说明、账本一节 | 命令行改动同批更新 skill | 5 |

## 架构图

```text
SwiftSymbols/
~ SwiftSymbolIndexStore              + does the linker hide visible declarations? own modules?
+ SymbolExportLookup                 absent | unexported | exported, by name
        |
        v
SwiftInspection/
+ AccessLevelRecovery                the rules, by symbol name
+ RecoveredAccessLevel               public | internal | fileprivate | nonpublic
                                       + limitedByEnclosingDeclaration | undetermined
+ DescriptorExportVerdict            moved here out of ExportStatus
        |                       \
        v                        \
SwiftDeclaration/                 \
~ Function/Variable/Subscript/     \
  FieldDefinition                   \        + accessLevel, setterAccessLevel
~ Type/Protocol/ObjCProtocol-        \
  Definition                          \      + accessLevel
+ MemberAccessLevels,                  \
  TypeDefinition+AccessLevels           \    fill them before orderedMembers
        |                                \
        v                                 v
SwiftPrinting/                           SwiftDump/
~ SwiftDeclarationPrinter                + DumpedTypeAccessLevels
    keyword, comment                     ~ *Dumper   comment with evidence
~ InterfaceHeader  what public means
        |                                 |
        v                                 v
SwiftSectionKit/   ~ InterfaceRequest   ~ DumpRequest      emitsAccessLevels
swift-section      ~ interface          ~ dump             --emit-access-levels
```

一个成员的判断流程：

```text
member
  |-- requirement, case, deinit ---------------------------------> nil, nothing written
  |-- inside a private or local type ----------------------------> limitedByEnclosingDeclaration
  |-- witness, or only a stub named after the requirement -------> undetermined (*)
  |-- private discriminator in its own name ---------------------> fileprivate
  |-- property descriptor symbol, exported or not ---------------> public
  |-- in the class's vtable?
  |       |-- descriptor exported, or a dispatch thunk ----------> public
  |       `-- neither ----------------------------.
  |-- any symbol of its own exported -------------|--------------> public
  |-- symbols, none exported <--------------------'
  |       |-- override, @objc, or copied from another module ----> undetermined
  |       |-- image hides exports, and public would leave none --> nonpublic
  |       `-- otherwise -----------------------------------------> internal
  `-- stored property without accessor symbols
          |-- descriptor, read accessor or field offset left ----> judge that symbol
          `-- nothing left --------------------------------------> nonpublic

(*) a default property asks for its own property descriptor first --> public
```

## 界面原型图

无：没有图形界面，只有命令行输出，样例见详细设计。

## 详细设计

### 公开接口

```swift
/// How far a declaration can be seen, as far as the binary tells.
public enum RecoveredAccessLevel: Sendable, Hashable {
    /// Outside its module. `open`, `package` and `@usableFromInline internal`
    /// leave the same traces as `public`, and `@_spi` leaves none.
    case `public`

    /// Inside its module.
    case `internal`

    /// Inside its file. The compiler treats `private` as `fileprivate`.
    case `fileprivate`

    /// Not outside its module; nothing tells `internal` from `fileprivate`.
    case nonpublic

    /// Not outside the declaration it is in, a private or a local one. The
    /// binary records no level of its own.
    case limitedByEnclosingDeclaration

    /// The source can spell a level here, and nothing in the binary tells which.
    case undetermined
}

extension VariableDefinition {   // stored properties of the types they extend here
    /// `nil` for a declaration that takes no level.
    public var accessLevel: RecoveredAccessLevel?

    /// The setter's level where it is narrower than the property's, or `nil`.
    public var setterAccessLevel: RecoveredAccessLevel?
}
```

`setterAccessLevel` 这一版只会是 `nil` 或 `.nonpublic`。用枚举而不是布尔值，是因为类的 setter 将来能分出 `internal` 与 `fileprivate`（见后续项），到时接口不用变。

### 规则的入口

```swift
package struct AccessLevelRecovery: Sendable {
    package init?(in machO: some MachOSwiftSectionRepresentableWithCache)

    package struct Answer: Sendable, Hashable {
        package let level: RecoveredAccessLevel
        package let evidence: AccessLevelEvidence?   // nil: undetermined, or limited by the enclosing declaration
    }

    /// The same rules for the members of one class, some of which its vtable decides.
    package func forMembers(ofClassNamed: NodeReference, methodDescriptors: [MethodDescriptor], memberSymbolNames: () -> [String], in: some MachOSwiftSectionRepresentableWithCache) -> AccessLevelRecovery

    package func accessLevel(of descriptor: some ContextDescriptorProtocol, named: NodeReference, verdict: DescriptorExportVerdict, in: some MachOSwiftSectionRepresentableWithCache) -> Answer?
    package func accessLevel(ofObjCProtocolNamed: NodeReference) -> Answer?
    package func accessLevel(ofMember: NodeReference, reachedThrough: [String], isReachedThroughAnotherDeclaration: Bool) -> Answer?   // true: override, @objc
    package func accessLevel(ofMemberSymbol: NodeReference, named: String, isReachedThroughAnotherDeclaration: Bool) -> Answer?   // one line of the dump
    package func accessLevel(ofStoredPropertyNamed: String, isVariable: Bool, in: StoredPropertySymbols, isReachedThroughAnotherDeclaration: ([String]) -> Bool) -> (answer: Answer?, hasNarrowerSetter: Bool)
    package func hasNarrowerSetter(ofProperty: NodeReference, reachedThrough: [String], isStoredVariable: Bool) -> Bool
}

package enum AccessLevelEvidence: Sendable, Hashable {
    case privateDiscriminator
    case propertyDescriptor
    case methodDescriptor
    case exportedSymbol
    case symbolNotExported
    case noAccessorSymbol
}
```

### 样例输出

`swift-section interface --emit-access-levels`，探针库的一部分：

```swift
public class PublicFinalClass {
    public final var publicStored: Swift.Int
    internal var internalStored: Swift.Int
    fileprivate var privateStored: Swift.Int
    // setter: not public
    public final var publicPrivateSetStored: Swift.Int
    internal final func internalMethod()
    public final func publicMethod()
}

public struct PublicStruct {
    public var publicStored: Swift.Int
    // access: not public (exact level unknown)
    var internalStored: Swift.Int
    public static func publicStaticMethod()
}

fileprivate struct PrivateStruct {
    // access: limited by the enclosing declaration
    var value: Swift.Int
}

@objc @implementation extension __C.ImplementedClass {
    // access: unknown
    var storage: Swift.Int
}
```

`swift-section dump --emit-access-levels`：

```text
// access: public (exported symbol)
struct AccessLevelFixture.PublicStruct {
    // access: public (property descriptor)
    var publicStored: Swift.Int
    // access: not public (no accessor symbol)
    var internalStored: Swift.Int
    // access: public (property descriptor)
    // setter: not public
    var publicPrivateSetStored: Swift.Int

    /* Function */
    // access: internal (symbol not exported)
    AccessLevelFixture.PublicStruct.internalMethod() -> ()
```

## 影响

### 源码兼容性（source compatibility）

纯新增。`SwiftDeclarationPrintConfiguration`、`InterfaceRequest`、`DumpRequest` 的新参数都有默认值；成员模型多出的属性不进现有的构造器。默认输出逐字节不变。

唯一要留意的是 `SwiftVisibilityOption` 多一个 case：对它写了穷举 `switch` 的宿主要补一支。

### 下游影响

- **RuntimeViewer**：不改也能编。要显示访问级别，读 `accessLevel`，或打开 `printAccessLevel`。
- **其余下游**（MachOKitUI、swift-decompiler、Machina）：不受影响。

## 落地步骤

1. **规则与探针夹具**（已完成） —— 改动地图里标 1 的行
   - 依赖：无
   - 行为（`AccessLevelRecoveryTests`）：
     - `everyDeclarationHasTheLevelItsSourceGivesIt`（`public`、`open`、`package`、`@usableFromInline`、`internal`、`fileprivate`、`private` 逐个比）
     - `aHiddenPropertyDescriptorStillMeansPublic`（导出清单把它藏起来）、`aFunctionOrTypeOfAnImageHidingExportsIsNotCalledInternal`、`anImageThatExportsItsPublicDeclarationsHidesNothing`
     - `membersOfAnOpenClassAreJudgedByTheirMethodDescriptors`（没开 library evolution；覆写与 `@objc dynamic` 成员）
     - `aPublicStoredPropertyAlwaysHasAnExportedGetter`（第 7 条规则的前提）、`aStoredPropertyWithoutAccessorsIsOnlyKnownNotToBePublic`
     - `aStrippedImageIsNotJudgedByWhatTheStripRemoved`、`aFunctionCopiedFromAnotherModuleIsNotCalledInternal`
   - 验收：探针库的六种构建上跑 `swift test --filter AccessLevelRecoveryTests --skip IntegrationTests` → 退出码 0，且每个成员的结果与它名字里写的级别一致
   - 证据：（Ultra）`swift test --filter AccessLevelRecoveryTests --skip IntegrationTests` 退出码 0。六种构建里每个成员都与名字写的级别一致，`noBuildContradictsTheSource` 对六种各查一遍。撤掉对应的修复，相应的断言变红。
2. **写进声明模型**（已完成） —— 改动地图里标 2 的行
   - 依赖：步骤 1
   - 行为：
     - `everyDeclarationHasTheLevelItsSourceGivesIt` 查的就是模型：成员、extension 与默认实现的成员、全局声明各带自己的级别；私有类型的成员、协议要求、没有依据的覆写没有结果
     - `aNarrowerSetterIsTold`、`aPropertyWithoutANarrowerSetterHasNoSetterLevel`
     - `aLoadedImageTellsTheSameLevels`（装载进来的镜像与文件说法相同）
     - `aSpecializationKeepsTheLevelsOfTheGenericType`（`AccessLevelSpecializationTests`）
   - 验收：同上筛选通过；对 macOS 27.2 缓存的 SwiftUICore 各跑三次 `interface`，改动前后取最小耗时 → 变慢不超过 3%
   - 证据：（Ultra）同一次运行通过。SwiftUICore 的 `interface` 两版交替各跑 6 次，最小墙钟 6.40 → 6.56 秒（+2.5%），用户态 8.07 → 8.26 秒（+2.4%）。
3. **interface 与命令行**（已完成） —— 改动地图里标 3 的行
   - 依赖：步骤 2
   - 行为（`AccessLevelInterfaceTests`）：
     - `aDeclarationIsWrittenAfterItsLevel`、`theLevelStandsBeforeEveryOtherModifier`
     - `aNonpublicDeclarationIsCommentedInsteadOfSpelled`、`aNarrowedSetterIsCommented`
     - `requirementsCasesAndExtensionHeadersTakeNoKeyword`
     - `theOptionOffPrintsWhatTheLevelsWereAddedTo`、`aMarkedPrintProjectsToBothSettings`
     - `theHeaderSaysWhatPublicMeans`
   - 验收：`swift-section interface --emit-access-levels` 跑探针库 → 输出与详细设计的样例一致；不带选项时，Combine 与 SwiftUICore 的输出与改动前逐字节相同
   - 证据：（Ultra）对探针库跑 `interface --emit-access-levels` 退出码 0，输出与详细设计的样例一致。不带选项时 Combine 6,764 行、SwiftUICore 111,356 行与改动前逐字节相同。
4. **dump**（已完成） —— 改动地图里标 4 的行
   - 依赖：步骤 1；注释工厂与区域种类依赖步骤 3
   - 行为：`everyMemberLineNamesItsEvidence`、`fieldsAndHeadersNameTheirEvidence`、`anOverrideWithoutEvidenceHasNoLine`、`theOptionOffDumpsWhatTheLinesWereAddedTo`（`AccessLevelDumpTests`）；`theDumpAndTheInterfaceTellTheSameLevels`（`AccessLevelRequestTests`）
   - 验收：`swift-section dump --emit-access-levels` 跑探针库 → 每条级别与步骤 3 的 interface 一致；不带选项时输出不变
   - 证据：（Ultra）对探针库跑 `dump --emit-access-levels` 退出码 0；`theDumpAndTheInterfaceTellTheSameLevels` 在六种构建上通过。不带选项时 Combine、SwiftData、SwiftUICore、WidgetKit 的 dump 与改动前逐字节相同。

C1. **检查点：拿苹果框架对答案**（已完成） —— 依赖：步骤 3、4
   - 验收：对 Combine、SwiftData、SwiftUICore（macOS 27.2 缓存）跑 `interface --emit-access-levels`，与 SDK 的 symbol graph 逐个比 → 公开接口里、在 `.tbd` 有导出符号的声明，没有一个印成 `internal`、`fileprivate` 或 `nonpublic`；没有导出符号的单独列出并说明原因；印成 `public` 而不在公开接口里的列出数量
   - 证据：（Ultra）SDK 里公开、`.tbd` 有导出符号的声明：Combine 919 个里 903 个 `public`，SwiftData 404 个全是，SwiftUICore 2,082 个里 1,772 个，WidgetKit 140 个全是；其余都是没有级别的协议 witness，没有一个判成不公开。没有导出符号的里，SwiftUICore 有 2 个读成 `internal`（只编进调用方的函数，见非目标）。印成 `public` 的名字共 981、491、14,313、1,410 个。
5. **文档**（已完成） —— 改动地图里标 5 的行
   - 依赖：检查点 C1
   - 行为：无（只改文档）
   - 验收：`grep` 仓库里「不可恢复」与 `internal vs fileprivate` 的说法 → 只剩历史记录；skill 里提到的选项都在 `--help` 里
   - 证据：`rg` 剩下的「不可恢复」都在讲 `@frozen` 与历史记录；skill 里提到的四个新选项都在 `--help` 里。

6. **没有标注只剩一个意思**（已完成） —— 改动地图里标 6 的行
   - 依赖：步骤 3、4
   - 行为：
     - `aMemberOfAPrivateTypeIsLimitedByIt`、`aTypeNestedInAPrivateTypeIsLimitedByIt`（两种输出，含剥掉符号、名字不带鉴别符的镜像）
     - `whatHasNoEvidenceIsUndetermined`（没有依据的覆写、协议 witness、`@objc` 协议、`@objc @implementation` 类里没有访问器的存储属性）
     - `aDefaultImplementationPropertyIsJudgedByItsOwnPropertyDescriptor`；没有描述符的默认实现仍是 `undetermined`
     - `whatTakesNoLevelStaysUnmarked`（协议要求、枚举 case、`deinit`、extension 头、`typealias`、局部类型、C 导入的类型）
     - `everyDeclarationThatTakesALevelIsMarked`：对探针库的六种构建扫一遍 interface，除上一条列的几种外，没有一个声明既无关键字也无注释
     - `theHeaderSaysWhatNoMarkMeans`；`theDumpAndTheInterfaceTellTheSameLevels` 照旧通过
     - 已有测试里期望「没有结果」的，按上面改成新的两种
   - 验收：对 macOS 27.3 缓存的 AppKit 跑 `interface --emit-access-levels` → 没有标注的只剩「本来就不写级别」的几种；SwiftUICore 的 `TextRenderer.displayPadding` 印成 `public`；不带选项的输出与改动前逐字节相同；重跑检查点 C1，结论不变
   - 证据：（macOS 27.3 缓存，Ultra）AppKit 里没有标注的只剩本来就不写级别的几种，`limited by the enclosing declaration` 770 处、`unknown` 120 处；`TextRenderer.displayPadding` 印成 `public`。Combine、SwiftData、SwiftUICore、WidgetKit 去掉这两种注释后与步骤 6 之前逐行比，只有 4 个默认实现的属性多了 `public`，所以检查点 C1 的结论不变，没有重跑它的脚本。不带选项的输出逐字节相同。

## 实测结果

都在 JHs-Mac-Studio-Ultra（M3 Ultra、macOS 27.2、Xcode 27.2）上测。

- **全量测试**：`swift test --skip IntegrationTests`，退出码 0，3,132 条（公司那台 Mac Studio，Xcode 27.2，全新的编译目录）。
- **渲染对比**：`run-rendering-ab-verification.py`，与切出分支时的 `next` 比，96 对逐字节一致：macOS 15.5 与 26.6 的归档缓存、iOS 15.5 到 26.5 的模拟器框架、进程内镜像。
- **耗时**：SwiftUICore 的 `interface` 慢 2.5%（最小墙钟，6.40 → 6.56 秒）。
- **四个系统框架里各级别的名字数**（interface）：

| 框架 | `public` | `internal` | `fileprivate` | 不公开 | 没有级别 |
|---|---|---|---|---|---|
| Combine | 981 | 196 | 129 | 68 | 535 |
| SwiftData | 491 | 109 | 43 | 383 | 116 |
| SwiftUICore | 14,313 | 2,945 | 2,423 | 2,946 | 15,852 |
| WidgetKit | 1,410 | 295 | 127 | 647 | 192 |

表是步骤 6 之前数的，「没有级别」那一列混着三种情况。步骤 6 之后，SwiftUICore 的 interface 里由外层限定的有 10,419 处，没有依据的 9,183 处，其余才是本来就不写级别。

## 后续项

- **对照 SDK 区分公开接口与 SPI**：系统框架可以拿 `.swiftinterface` 比，把 `public` 收窄成「公开接口里有」。数据在 swift-type-indexing，跨仓库，单独做。
- **在 diff 与 evolution 里报告级别变化**：`internal` 变 `public` 是有用的消息，要给快照加字段。
- **类的 setter 分出 `internal(set)` 与 `private(set)`**：看 setter 的 method descriptor 是不是「曾是 private external」。这个标记（`N_PEXT`）现在的符号表行没有保存，要改 MachOKitExtensions。
- **协议 witness 的级别**：遵循 extension 里的 `==`、`hash(into:)` 只写 `// access: unknown`。实现自己的符号多半还在，按它的名字去问就能判断；要先把 witness 的名字换成实现的名字。
- **`open`**：别的镜像里有它的子类或覆写，就能证明是 `open`。这是跨镜像的单向证据，`TypeRelationships` 里有数据。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-28 | Created as Draft | 起因是想知道访问控制能否恢复：私有声明带鉴别符，公开属性似乎都有 property descriptor。实测两条线索都成立，但后者只说明模块外可见 |
| 2026-12-28 | 显示用关键字，存疑处加注释 | 用户选定。否了全部用注释（多出大量行）与只标不公开的（分不清「公开」和「没有依据」） |
| 2026-12-28 | 结果从三种改成四种 | 优化后的结构体里，不公开的存储属性没有任何符号，只能判断到「不公开」 |
| 2026-12-28 | property descriptor 只看有没有，不看导不导出 | 链接器藏掉导出时它仍在；Foundation 有 76 个这样的属性 |
| 2026-12-28 | `private` 印成 `fileprivate` | 二进制里两者没有区别，`fileprivate` 范围更大，照写总能编过 |
| 2026-12-28 | Accepted | 用户批准，开始实现 |
| 2026-12-28 | 可选工序 | 用了带验收，没用独立方案对比；小实验在提案之前的调研里已经做完。实现在当前会话做，不用每步 subagent，不同时做几步 |
| 2026-12-28 | 规则与枚举放 `SwiftInspection` | 原定放 `SwiftDeclaration`，但 `SwiftDump` 不依赖它。公开的 `ExportStatus` 留在原处，只搬走判定：声明了 `MemberImportVisibility` 的宿主会因为类型换模块而编不过 |
| 2026-12-28 | `nonpublic` 的注释改成 `exact level unknown` | 原定写 `internal, fileprivate or private`。Foundation 被藏的声明都是 `package`，那样写会说错 |
| 2026-12-28 | dispatch thunk 存在就算公开，不要求导出 | 编译器只给至少 `package` 的类方法发，被藏掉也还是证据 |
| 2026-12-28 | 协议要求的 dispatch thunk 不算「藏了导出」 | `internal` 协议也有；算进去会把 Combine 这样的镜像判成藏了导出 |
| 2026-12-28 | 一个 Swift 符号都不导出的镜像也算藏了导出 | App 主程序如此，不导出不能证明是 `internal` |
| 2026-12-28 | 覆写在导出全部本体的类里不拿本体当证据 | 覆写没有自己的 method descriptor，没开 library evolution 的 `open` 类连 `private` 的本体也导出 |
| 2026-12-28 | 别的模块的函数不下否定结论 | 拿 Combine 对答案时发现，标准库的 `withTaskCancellationHandler` 被印成 `internal`：`@_alwaysEmitIntoClient` 的函数体会复制进调用方，复制品不导出 |
| 2026-12-28 | 剥掉符号的镜像另补三处 | 审查发现：类的公开属性在 dump 里成了「不公开」，私有类型里的字段与类型被下了判断。改为从 method descriptor 的名字找回访问器，并看匿名上下文 |
| 2026-12-28 | 特化的字段按泛型类型的名字去查 | 审查发现：没有符号带特化后的名字，公开属性全成了「不公开」 |
| 2026-12-28 | 藏了导出时属性一律改判 `nonpublic`，占 vtable 槽位的除外 | 审查发现：`mutating get`、`~Copyable`、`~Escapable` 的公开属性也没有 property descriptor，类里的也一样 |
| 2026-12-28 | C 导入类型的成员也不判断 | 镜像里的描述符只是副本，字段没有访问器不说明不公开 |
| 2026-12-28 | 泛型参数可以是 `~Copyable` 的类型，成员到 extension 里去找 | 审查发现：它们的公开存储属性在两种输出里都读成「不公开」。编译器把这种类型的成员写在只带这个约束的 extension 里 |
| 2026-12-28 | 类的 vtable 槽位由规则自己从实现地址认，两种输出共用 | 原来声明模型与 dump 各认各的，`async` 方法和给 `~Copyable` 的值写的 getter 两边都漏 |
| 2026-12-28 | 开没开 library evolution 按模块认，不按镜像 | 一个镜像可以静态链进另一个开了的模块 |
| 2026-12-28 | 没有访问器的存储属性再看 `Wvd` 与 `read` | 类优化后仍留着字段偏移符号，能分出 `internal` 与 `fileprivate` |
| 2026-12-28 | 配套文档与术语 | 写了 `AccessLevelRecovery` 参考文档；术语表登记「恢复的访问级别」；使用说明进 README 与插件 skill，不另写指南 |
| 2026-12-28 | 实现完成，待用户看过后收尾 | 全量测试、渲染对比、苹果框架核对与耗时都通过 |
| 2026-12-28 | 没有依据的写 `// access: unknown` | 用户试用后不明白没有标注代表什么。原来「本来就不写级别」「由外层限定」「没有依据」三种都不写，读者分不出，还容易当成 `internal` |
| 2026-12-28 | 选项打开就全部写出 | 用户选定。否了在 `internal` 类型里省掉「不公开」的注释（AppKit 的 1,716 行里占 1,456 行）；由外层限定的成员因此也写一行 |
| 2026-12-28 | 仍然统一写 `fileprivate` | 用户问能否用私有鉴别符分出 `private`。两种写法编出来逐字节相同，分不出。否了统一写 `private`（会把范围说窄）与只在顶层写 `private`（像是真的分出来了） |
| 2026-12-28 | 默认实现的属性看自己的 property descriptor | 一律不判断时，SwiftUICore 的 `TextRenderer.displayPadding` 等丢了本来有依据的 `public` |
| 2026-12-28 | 批准步骤 6 | 用户看过简报批准，含「由外层限定的成员也写一行」 |
| 2026-12-28 | 默认实现只剩别人的 witness 符号时，不看 witness 的遵循类型 | 链接器把默认实现的桩与遵循类型的 witness 合并。核对 SwiftUICore 时发现，私有类型的 witness 让公开协议的 `displayPadding` 印成「由外层限定」 |
| 2026-12-28 | `SwiftSymbols` 不再导入没有声明的 `MachOFoundation` | 只有旧编译目录里留着这个模块时才编得过，全新的目录与 CI 会失败 |
| 2026-12-29 | 状态改为 Implemented，编号取 0127 | 用户看过新输出，批准直接收尾并推送 `next`，不发版。维护说明与术语已随实现写好，使用说明在 README 与插件 skill 里，不另写指南；没有新术语 |
