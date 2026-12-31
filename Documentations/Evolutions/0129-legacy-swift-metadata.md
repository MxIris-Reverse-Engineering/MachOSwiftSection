# 0129 - 读取 Swift 3.0–4.2 的元数据：打开旧文件时转写成 5.x 布局

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-30
- **最后更新**: 2026-12-31
- **所属愿景**: 无
- **关联提案**: [0081](0081-evolution-unobservable-presence.md)（evolution 区分「不存在」和「看不见」）、[0061](0061-dyld-shared-cache-path-versions.md)（归档系统的版本路径）
- **实现分支 / PR**: `feature/legacy-swift-metadata`
- **配套文档**: [LegacySwiftMetadata.md](../Internal/Modules/LegacySwiftMetadata.md)（实现说明，含已知不足与怎样加一代布局）；比较规则在 [ABIEvolutionDesign.md](../Internal/ABIEvolutionDesign.md) 第八批
- **网页版**: 同目录同名的 `.html`

## 摘要

macOS 10.12 到 10.14.3 的系统框架用 Swift 3.0–4.2 编译，元数据布局与 5.0 起的不同，现在读出来是 0 个类型，还不报错。本案让库和 `swift-section` 能读这些文件：打开时先把旧元数据转写成 5.x 布局的等价文件，再交给现有代码读。做完以后，`dump`、`interface`、`snapshot`、`diff`、`evolution` 都能从 10.12 看起；旧编译器没写下来的信息会标明，不会冒充成「没有」或「被删了」。先做 4.2，再做 3.0–4.0。

## 动机

看系统框架的演进时，10.14.4 之前是一片空白，而且不提示：

- 用现在的 CLI 读 10.14.3 的 CoreKnowledge，退出码 0，类型 0 个；同一框架 10.14.4 是 54 个类型。放进 `evolution`，这 54 个类型会全部显示成「10.14.4 新增」。
- 10.14–10.14.3 有 57 个带 Swift 的镜像、约 6,000 个类型（Tea、StocksUI、NewsFeed、ConversationKit 等），10.12–10.13 有 22–29 个，主要是 `libswiftCore` 和各系统库的 Swift 接口层。标准库从 3.0 到 5.0 的变化正好落在这一段。

版本与布局的对应关系（各版本 `libswiftCore` 自带的编译器版本号）：

| macOS | Swift | 编译器构建 | 布局 |
|---|---|---|---|
| 10.12–10.12.6 | 3.0 | `swiftlang-800.8.18.31` | 旧布局 |
| 10.13–10.13.6 | 4.0 | `swiftlang-900.8.49.1` | 旧布局；系统库从这版起带反射用的 section |
| 10.14–10.14.3 | 4.2 | `swiftlang-1000.8.30` | 过渡布局 |
| 10.14.4 起 | 5.0 起 | `swiftlang-1001.8.63.13` 起 | 现在已能读 |

## 前期调研

### 归档里有什么

- Ultra 的 `/Volumes/DyldSharedCaches/macOS/10.10` 到 `10.15.7`，每个版本是 `DyldCacheRoot/` 目录下的单个文件：macOS 11 之前框架本来就在磁盘上，提取脚本取的是「11 起才移进 cache」的那批。架构是 x86_64，部分另带 i386。
- 10.10–10.11.6 的框架里没有任何 Swift，所以不用管 Swift 1.x、2.x。
- 10.12.x 七个版本的 Swift 内容相同，10.13.x 也几乎不变。

### 三代布局差在哪

对照编译器源码的发布 tag 与真实文件得出。

| | 3.0–4.0 | 4.2 | 5.0 起 |
|---|---|---|---|
| 类型列表 | `__swift2_types`，8 字节一条，只列没有遵循任何协议的类型 | `__swift4_types`，4 字节一条；C 类型按目标文件重复登记 | `__swift5_types` |
| 类型描述符 | 一种形状，没有父上下文，名字是完整的旧 mangling | 有父上下文；比 5.0 少一个字段表指针 | 现行 |
| 字段 | 名字在描述符里；类型在 `__swift3_fieldmd`；10.12 的系统库编译时关掉了反射，没有这个 section，普通 app 有 | `__swift4_fieldmd`，按描述符地址或名字对应 | 描述符直接指向 |
| 父类 | 不在描述符里，在类对象里；4.0 的 `__swift3_fieldmd` 也有，3.0.1–3.1 写成 `__swift3_assocty` 里一条名叫 `super` 的记录 | 指向描述符或 ObjC 类的指针；字段表里有完整写法 | mangled name |
| 方法表 | 没有 | 有，`{实现, 标志}` | 有，`{标志, 实现}` |
| 重写表 | 没有 | 没有 | 有 |
| 泛型约束 | 只有个数 | 有，参数用编号表示，不是 mangled name | 有 |
| 协议描述符 | ObjC 协议的形状，没有列表 | ObjC 协议的形状，`__swift4_protos` | 上下文描述符 |
| 遵循记录 | 16 字节内联，类型可能指向类型元数据 | 指向描述符；多数只给取表函数 | 指向描述符 |
| 私有类型的外层 | 名字是完整的旧 mangling，写全了 | 只记到模块，与函数里的局部类型分不清 | 有 |
| 类型标志位 | 无 | 含义与 5.0 不同：bit 2 在 4.2 是「支持反射」，在 5.0 是「有导入信息」 | 现行 |
| 元数据怎么指向描述符 | 64 位相对引用 | 绝对指针 | 绝对指针 |
| 符号写法 | 3.x 是 `_T`，4.0 是 `_T0` | `$S` | `$s` |

其他查证过的事实：

- **3.0 到 4.0 是同一套布局**：3.0、3.1、4.0 三个 tag 的 `Metadata.h` 里，类型、协议、遵循三种记录的字段完全相同。4.1 有小改动（协议多了要求列表，类型描述符的种类字段换了形式），只出现在 iOS 11.3–11.4。
- **4.2 的字段表能全部对上**：大多数按描述符地址找；C 导入的类型（`So6CGSizeV`）和 `Array`、`String` 这类有标准缩写的要按名字找。
- **10.13 的字段表按名字对应**：`libswiftCore` 367 个类型描述符里 364 个能对上。
- **10.12 的字段名在描述符里**：实测 `libswiftFoundation` 能读出（`NSFastEnumerationIterator` 的 `enumerable`、`state`、`n`……）。字段类型只能靠执行代码得到，但类的字段偏移符号和 getter 符号里写着类型。
- **嵌套泛型只记自己新增的参数**：`Dictionary.Keys` 的参数个数是 0，另有标志位说外层是泛型；5.x 要写累计个数。
- **4.0 的访问器写法 demangler 不认**：4.0 写 `fg`、`cfg`，4.1 起写 `vg`、`ig`。10.13.6 的 `libswiftCore` 有 25,626 个 `_T0` 符号，其中 4,172 个因此解不了；换掉写法后剩约 850 个，多数是打印用不到的见证表辅助符号。
- **3.0–4.0 的协议要从三处找**：遵循记录、继承列表、`Mp` 符号。10.12.6 的 22 个镜像共 88 个，10.13.6 共 135 个，不靠符号能找到 81 与 118 个。遵循记录全部直接给出见证表。
- **不靠符号也能找全类型**：从遵循记录和类型列表出发，10.12.6 的 `libswiftCore` 能找到 252 个里的 250 个，10.13.6 是 367 个里的 365 个。
- **4.2 的私有类型不知道嵌在哪里**：`Seal<A>.State` 的记录是 `State ← 匿名上下文 ← 模块`（`swift-4.2-RELEASE:lib/IRGen/GenMeta.cpp` 的 `AnonymousContextDescriptorBuilder::getParent()`）。10.14.3 的 53 个镜像共 538 个私有或局部类型。编译器给每个 mangled name 起的 `_symbolic` 符号写着它引用的类型的完整名字，522 个由此得到外层；剩下 16 个都在符号被剥光的 BusinessChat。没有符号时还有两条线索：类的 ObjC 运行时名，和字段类型里的多层泛型参数。
- **协议描述符里的长度字段不可信**：4.2 的记录实际 88 字节，字段里写的是 72。
- **demangler 不用改**：swift-demangling 已支持 `_T`、`_T0`、`$S`。但 3.x 的符号解出来的树不同：参数标签写在参数元组里（`TupleElementName`），4.0 起单独成 `LabelList`，直接拿来当比较的键会对不上。
- **缓存按安装路径加 UUID 认文件**（`MachORepresentableWithCache.swift:114` 的 `.uuidFile(path:uuid:)`）：转写结果如果沿用原 UUID，会和原文件共用符号索引等缓存。没有 `LC_UUID` 的文件只按路径认，转写时要补一条。
- **MachOKit 能从内存打开文件**：0.57.100 起有 `MachOFile(data:imagePath:)`，`url` 是可选的。
- **ObjC 镜像信息带着编译器代次**：`__objc_imageinfo` 的 Swift 版本字节，3.0 是 4，4.0 是 5，4.1 与 4.2 是 6，5.0 起是 7。

### 小实验

- **小实验：旧元数据整体转写成 5.x 布局后，现有代码能不能不改就读** —— 做法：写了一个约 680 行的 Python 原型，把 4.2 的元数据转写成 5.x 布局、追加在文件末尾，再用 0.30.0 的 CLI 读；结论：**能**。证据：10.14.3 的 CoreKnowledge 从 0 个类型变成 54 个类型、11 个协议、0 失败，与 10.14.4 数量相同，62 个存储字段逐条一致；Tea 758 个类型、266 个协议，`libswiftCore` 326 个类型、104 个协议，`libswiftFoundation` 110 个类型，都是 0 失败。每个文件转写不到 0.1 秒，只增加 6–68 KB。原型没有进仓库。
- 实验暴露的问题，都已写进方案：
  - 没有重写表，现有的 `final` 推断把 `override func` 误标成 `final func`。
  - 遵循的内容是空的。4.2 有 886 条记录（CoreKnowledge 52、Tea 550、`libswiftCore` 284）只给取表函数，而从函数开头的指令能找到见证表：查了 10.14.3 的 50 个镜像，6,932 个取表函数只有三种写法，全部找得到，见证表的第一个字都正好是对应的遵循描述符。
  - 协议要求没有名字：5.x 靠要求自己的 `Tq` 符号命名，4.2 只有派发函数的 `Tj` 符号，两者只差后缀。
  - 剩下两处类型头差异：`Value` 协议在 4.2 里没有记录 `where Self.Datatype: SQLBinding`；`mainInstance()` 的 `override`。

## 提议方案

**转写，不是逐处兼容。** 打开文件时先看它是哪一代布局。5.x 直接用。旧的就生成一份等价文件：代码和数据原样保留，把类型、协议、上下文等记录按 5.x 布局重写一份追加在文件末尾，再把 section 名和列表指过去。之后所有功能读的都是这份新文件，不知道它原来是旧的。这样 5.x 的读取路径一行不改，也不多花时间；3.0 那种缺父上下文、缺字段表的格式，可以在转写时补齐，不必让每个使用方各自处理。

规则：

- **只补有依据的内容。** 旧文件里能推出来的就补（父上下文从 mangled name 推，见证表从取表函数推，10.12 的字段类型从符号推）；推不出来的留空，并登记「这个文件没有记录哪几类信息」。
- **函数地址不变。** 代码没有移动，`Address` 注释照旧是原文件的地址；只有描述符自己的地址落在追加的区域里。
- **转写结果只在内存里**，不写磁盘，沿用原文件的安装路径，带一个由转写后的内容派生的新 UUID：同一个文件给了不同的依赖镜像，能补出的内容就不同，两份不能共用缓存。
- **依赖照原位置找。** 依赖查找按文件所在目录推断系统根目录，转写结果记着原文件路径，推断用原路径。
- **读不了就报错。** Swift 2.x 及更早、4.1、dyld shared cache 里的旧镜像、x86_64 以外的旧文件，明确报「不支持这种布局」，不再返回空结果。
- **命令行自动转写，不加开关**，在诊断输出里说一句「这个文件是 Swift 4.2 的布局，已转写后读取」。

对没有记录的信息：

- **`final` 与 `override`**：没有重写表的文件里，有父类的类不推断 `final`，也不写 `override`。3.0–4.0 连方法表都没有，所有的类都不推断 `final`。
- **字段类型未知**：印成 `var name: /* type not recorded */`。
- **私有类型的外层**：能推出的写在外层里；推不出的按位置起名，写成 `Tea.(CodingKeys in $1a2b3c)`，注释说明这个文件没有记录它声明在哪里。同名的几十个 `CodingKeys` 因此都在，不会互相覆盖。
- **演进与 diff**：快照记下这一版没有记录哪几类信息。某类信息在任一侧没有记录时，由它引起的差异不算新增、删除或修改，沿用 0081 的「看不见」处理。

### 非目标

- iOS 的旧 cache（10.0–12.1）：布局相同，但镜像在 cache 里，要先解出来；这次只看 macOS。
- Swift 4.1：只在 iOS 11.3–11.4 出现。
- Swift 1.x、2.x：系统框架里没有。
- `evolution` 一次命令混用单文件与 cache：与旧布局无关，手检套件 `Evolution.ArchivedSystems` 已能混用，命令行先各存快照。
- 在被剥掉符号的旧框架里补遵循的成员名：要跨镜像按槽位对应，先标成看不见。
- 静态布局引擎跨镜像读旧依赖：依赖镜像不转写，跨镜像的部分照现在的做法标「未知」。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Package.swift` · `LegacySwiftMetadata` | 修改 | 新增 target、library product 与测试 target | 转写自成一个模块 | 1 |
| `Sources/ABI/LegacySwiftMetadata/SwiftMetadataLayoutVersion.swift` | 新增 | 布局代次与识别 | 决定要不要转写、怎么转写 | 1 |
| `Sources/ABI/LegacySwiftMetadata/MachOFile+UpgradingSwiftMetadata.swift` | 新增 | 公开入口、来源信息、错误类型 | 使用方唯一要知道的接口 | 1 |
| `Sources/ABI/LegacySwiftMetadata/Image/LegacyImage.swift` | 新增 | 按地址读写、追加区域、绑定表、section 改名、新 UUID、从内存打开 | 各代转写共用的底座 | 1 |
| `Sources/ABI/LegacySwiftMetadata/Emission/ContextEmitter.swift` 等 | 新增 | 写出 5.x 布局的上下文、类型、协议、泛型签名 | 两代转写共用同一套输出 | 2、3 |
| `Sources/ABI/LegacySwiftMetadata/Swift4_2/*.swift` | 新增 | 读 4.2 的记录：类型、协议、遵循、泛型参数编号、取表函数 | 4.2 的输入端 | 2、3 |
| `Sources/ABI/LegacySwiftMetadata/Symbols/SymbolTableRewriter.swift` | 新增 | 重写符号表与导出表：描述符新地址、补要求符号 | 按地址找符号要落在新记录上 | 4 |
| `Sources/Commands/SwiftSectionKit/Inputs/MachOSource+LegacySwiftMetadata.swift` · `loadForSwift(dependencySearchPaths:reportingTo:)` | 新增 | Swift 类请求经它加载，旧布局先转写 | 命令行自动支持 | 5 |
| `Sources/Commands/SwiftSectionKit/Inputs/MachOFile+BuildPlatform.swift` | 新增 | 两个 evolution 请求推断平台时也认 `LC_VERSION_MIN_*` | macOS 10.14 之前的文件没有 `LC_BUILD_VERSION` | 自审 |
| `Sources/Commands/SwiftSectionKit/Swift/*.swift`、`Members/MembersRequest.swift`、`Relationships/*.swift` | 修改 | 改用上面的入口；依赖推断用原路径 | 同上 | 5 |
| `Sources/TestSupport/SwiftSectionFixtureSupport/SystemImages.swift` · `ExtractedSystemRoot` | 修改 | 打开旧文件时转写 | 手检套件 `Evolution.ArchivedSystems` 能看到 10.14.3 及更早的 Swift | 5 |
| `Sources/Analysis/SwiftInspection/FinalMemberEvidence.swift`；`TypeDefinition+ClassDispatch.swift`、`ClassDumper.swift` 改用它 | 新增 / 修改 | 没有重写表且有父类、或没有方法表时，`canRecoverFinalMembers` 为假 | 避免把重写误标成 `final` | 6 |
| `Sources/Output/SwiftDiffing/ABISnapshot.swift`、`ABISnapshotDocument.swift` | 修改 | 快照记下没有记录的信息类别，格式版本加一 | 比较时要知道 | 7 |
| `Sources/Output/SwiftDiffing/UnobservablePresence.swift`、`ABIDiffer.swift`、`ABIEvolutionBuilder.swift` | 修改 | 按类别判断看不见 | 不把旧格式的缺口报成变化 | 7 |
| `Sources/Output/SwiftDiffing/ABIUnrecordedFacts.swift`、`ContainerVisibility.swift`、`ContainerKeyAlignment.swift` | 新增 | 快照自己的一组「没有记录」；哪些容器看不见；只差 `where` 子句的容器对成同一个 | 比较模块不依赖读取层 | 7 |
| `Sources/Output/SwiftInterface/SwiftDiffableInterfaceBuilder.swift`、`ABIUnrecordedFacts+UnrecordedSwiftFacts.swift` | 修改 / 新增 | 冻结快照时填入；两组信息类别唯一的换算处 | 同上 | 7 |
| `Sources/Analysis/SwiftInspection/LazyStorageName.swift`；声明模型、`dump`、`ObjCImplementationClassFacts` 改用它 | 新增 / 修改 | 认出 5.1 之前的 `x.storage` 是 `lazy var x` 的存储 | 否则印成不合法的 `var x.storage` | 自审 |
| `Sources/Output/SwiftDeclarationRendering/Extensions/ResolvedTypeReference+.swift` | 修改 | 遵循经由槽指到别的镜像的 ObjC 类时，从 `_OBJC_CLASS_$_…` 取类名 | 10.14.3 有 109 条这样的遵循，读不出类名就整条丢掉 | C1 |
| `Sources/ABI/LegacySwiftMetadata/Swift3/*.swift` | 新增 | 读 3.0–4.0 的记录：找类型、解名字、字段、协议、遵循 | 3.0–4.0 的输入端 | 8、9、10 |
| `Sources/ABI/LegacySwiftMetadata/Symbols/OldManglingNormalizer.swift` | 新增 | 把 3.0–4.0 的符号改成新写法并重新 mangle | 与后续版本的键对得上 | 11 |
| `Sources/Output/SwiftDeclarationRendering/StructuredComment.swift`、`Sources/Output/SwiftPrinting/SwiftDeclarationPrinter+Members.swift`、`Sources/Output/SwiftDump` 的字段打印 | 修改 | 字段类型为空时印「类型没有记录」的注释 | 现在会印出缺了类型的声明 | 9 |
| `Tests/LegacySwiftMetadataTests/` | 新增 | 用汇编源码现编的旧布局样本与测试 | 旧编译器不在构建机上 | 1–4、8–11 |
| `Documentations/Internal/Modules/LegacySwiftMetadata.md`、`Modules/README.md`、`ProjectEvolutionLog.md`、`Glossary.md`、`AGENTS.md`、`ABIEvolutionDesign.md` | 新增 / 修改 | 模块说明、账本、术语、模块清单、演进规则 | 文档与代码同批 | 12 |
| `AgentPlugins/swift-section/skills/swift-section-cli/SKILL.md` | 修改 | 写明支持的最早版本与旧布局缺哪些信息 | CLI 的行为变了 | 12 |

## 架构图

改了什么：

```text
  SwiftSectionKit
~   MachOSource.loadForSwift(dependencySearchPaths:reportingTo:)
      |
      +-- layout v5_0 ----------------------------> MachOFile (unchanged path)
      |
+     +-- layout v3_0 / v4_2 --> LegacySwiftMetadata --> MachOFile (rewritten copy)
                                                             |
  MachOSwiftSection (ABI model)            unchanged  <------+
  SwiftInspection, SwiftIndexing, SwiftSymbols, ...  unchanged
~   SwiftDeclaration   no `final` without an override table
~   SwiftPrinting, SwiftDump   a field type never recorded says so
~   SwiftDiffing       facts a version never recorded are not changes

+ LegacySwiftMetadata                      depends on MachOSwiftSection, Demangling
+   SwiftMetadataLayoutVersion             which layout is this file in
+   LegacyImage                            read, patch, append, new UUID, open
+   Swift3/     (3.0-4.0 records)  --+
+   Swift4_2/   (4.2 records)      --+-->  Emission/  (5.x records)
+   Symbols/    symbol table, export trie, 3.x name normalization
```

转写一个文件的流程：

```text
old file                                   rewritten file
+-----------------------+                  +-----------------------+
| __TEXT  code, strings |  -- as is -----> | __TEXT                |
|   __swift4_types      |  -- renamed ---> |   __swift5_types   ---+--+
|   __swift4_fieldmd    |  -- renamed ---> |   __swift5_fieldmd    |  |
| __DATA                |  -- as is -----> | __DATA                |  |
| __LINKEDIT            |  -- grown -----> | __LINKEDIT            |  |
+-----------------------+                  |   symbols, exports    |  |
                                           |   + 5.x records    <--+--+
                                           +-----------------------+
        opened from memory, never on disk --> hand the MachOFile to the caller
```

## 界面原型图

无：只有命令行与库，没有界面。

## 详细设计

公开接口：

```swift
/// The layout a compiler wrote an image's Swift metadata in, named after the
/// first release that used it.
public enum SwiftMetadataLayoutVersion: Int, Sendable, Comparable, CaseIterable {
    /// Swift 1.x and 2.x: conformance records only.
    case v1_0
    /// Swift 3.0 through 4.0.
    case v3_0
    /// Swift 4.1.
    case v4_1
    /// Swift 4.2.
    case v4_2
    /// Swift 5.0 and later, the layout `MachOSwiftSection` reads.
    case v5_0
}

/// Facts an old layout has no place for. A reader that finds one missing
/// must not take it for absent from the source.
public struct UnrecordedSwiftFacts: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: UInt32
    public init(rawValue: UInt32)

    /// Which methods override one of a superclass.
    public static let methodOverrides: Self
    /// The members a conformance is implemented by.
    public static let conformanceWitnesses: Self
    /// The `where` clauses of generic types; only their number is known.
    public static let genericRequirements: Self
    /// The types of some stored properties.
    public static let fieldTypes: Self
    /// The requirements of protocols.
    public static let protocolRequirements: Self
    /// The constraints of protocols besides the protocols they refine: a
    /// superclass, and what is required of associated types.
    public static let protocolConstraints: Self
    /// The types private types are nested in.
    public static let enclosingTypes: Self
    /// Which methods of a class can be overridden: its method table is missing.
    public static let virtualMethods: Self
    /// The superclasses of some classes.
    public static let superclasses: Self
    /// Which conformances Swift 5 counts as retroactive.
    public static let retroactiveConformances: Self
    /// The names of some requirements of protocols.
    public static let requirementNames: Self
    /// Which closures a function takes may escape.
    public static let escapingClosures: Self
    /// The types some conformances have for associated types.
    public static let associatedTypeWitnesses: Self
}

/// Where a file with upgraded Swift metadata came from.
public struct UpgradedSwiftMetadataSource: Sendable, Hashable {
    /// The file that was opened, not the rewritten copy.
    public let url: URL
    public let layoutVersion: SwiftMetadataLayoutVersion
    public let unrecordedFacts: UnrecordedSwiftFacts
    /// The records left out of the rewritten file because they cannot be read.
    public let skippedRecords: [SkippedSwiftMetadataRecord]
}

/// One record of the old metadata that is not in the rewritten file.
public struct SkippedSwiftMetadataRecord: Sendable, Hashable, CustomStringConvertible {
    /// The section whose list leads to the record.
    public let section: String
    /// The record's unslid address.
    public let address: UInt64
    /// What is wrong with it.
    public let reason: String
}

public enum SwiftMetadataUpgradeError: Error, LocalizedError, Sendable, Equatable {
    case unsupportedLayout(SwiftMetadataLayoutVersion)
    case undeterminedLayout
    case unsupportedArchitecture(CPUType)
    case insideDyldSharedCache(imagePath: String)
    case malformedRecord(section: String, address: UInt64)
}

extension MachOFile {
    /// The layout of this file's Swift metadata, or `nil` when it has none.
    public var swiftMetadataLayoutVersion: SwiftMetadataLayoutVersion? { get throws }

    /// This file with its Swift metadata in the Swift 5 layout: the file
    /// itself when it already is, a rewritten copy otherwise.
    public func upgradingSwiftMetadata() throws -> MachOFile

    /// The file this one was rewritten from, or `nil` for a file as opened.
    public var upgradedSwiftMetadataSource: UpgradedSwiftMetadataSource? { get }
}
```

调用点：

```swift
let machOFile = try MachOSource.file(path: path, architecture: .x86_64).load().upgradingSwiftMetadata()
```

**识别**：有 `__swift5_*` 是 `v5_0`，有 `__swift4_*` 是 `v4_2`。只有 `__swift2_*`、`__swift3_*` 时看 `__objc_imageinfo` 的版本字节：4、5 是 `v3_0`，6 是 `v4_1`，3 及以下是 `v1_0`；没有这条信息时报 `undeterminedLayout`，不猜；`nil` 只表示没有 Swift 元数据。

**来源信息**挂在 MachOKit 的 `fileHandleIdentity` 上，同一次打开得到的所有实例都查得到。

**追加区域**放在 `__LINKEDIT` 末尾，只改它的 `filesize` 与 `vmsize`，不需要新的 load command。起点要避开 `__DATA` 零填充区的地址：dylib 的 `__TEXT` 在 0 时，文件偏移会正好等于那些变量的地址，MachOKitExtensions 会按变量换算，追加记录里的相对引用就全部算错。旧文件里没有对应 section 的列表（3.0 的协议列表）借用转写后不再使用的 section 头。

**4.2 的转写**（原型已验证）：

- 类型标志位逐位换算：方法表 15→15，弹性父类 14→13，负向成员 11→12，弹性父类的引用种类 12–13→9–11；C typedef 与导入器合成类型改写成 5.x 的导入信息字符串。
- 字段表先按 `\1` 引用的描述符地址找，找不到再按名字找。
- 父类优先用字段表里的完整写法（泛型父类只有这里带参数），没有字段表时由引用合成。
- 泛型参数编号按各层累计参数个数换算成 `x`、`q_`、`qd__`；带关联类型路径的，名字取自对应协议的关联类型列表，协议在别的镜像时到同一系统根目录下读，读不到就丢掉这条约束并上报。
- 协议要求的种类编号 5、6、7 顺延为 6、7、8；继承的协议写成签名里的约束；只在没有继承 ObjC 协议时补 `AnyObject`。
- 只给取表函数的遵循，按函数开头的三种写法找见证表：`lea rdi, [rip + disp32]` 指向记录，记录里 `+8` 的相对引用是见证表；带参数的函数在它前面多 `mov rax, rsi`、`mov rcx, rdi` 两条；`lea rax, [rip + disp32]` 加返回的，指向的就是见证表。见证表的第一个字必须是这条遵循的描述符，否则按认不出处理：留空并登记 `conformanceWitnesses`。
- 类型列表去重。

**3.0–4.0 的转写**：

- 找类型：类型列表、遵循记录（直接指向描述符，或经类型元数据）、`Mn` 符号、ObjC 类列表，四处取并集。
- 父上下文：把描述符里的名字 demangle 成节点，按节点的层级生成模块、父类型、extension 与匿名上下文；父类型在本镜像有描述符时指向它。私有类型的匿名上下文带上原来的 discriminator。
- 字段：有 `__swift3_fieldmd` 时按名字对应，3.0–3.1 的记录头是 12 字节、比 4.0 少父类那一格；没有时用描述符里的字段名生成字段表，类型依次从字段偏移符号、getter 符号取，都没有就留空。
- 泛型：参数个数照写，`where` 子句没有，登记 `genericRequirements`。
- 协议：名字、继承关系、是否限于类；要求没有列表，登记 `protocolRequirements`。

**3.0–4.0 的符号**：重新 mangle 成 `$s`，写进新的符号表与导出表。3.x 的先 demangle，把 `UncurriedFunctionType` 加元组标签改成 `FunctionType` 加 `LabelList`；4.0 的先把访问器写法 `fg`、`cfg` 换成 `vg`、`ig`，demangler 才认。

**快照**：`ABISnapshot` 加 `unrecordedFacts: ABIUnrecordedFacts`，按名字存；`ABISnapshotDocument.currentFormatVersion` 升到 16，旧快照照现有的 `unsupportedFormatVersion` 报错。另有三个只在为真时才写的标记：`MemberRecord.hasUnrecordedType`、`MemberRecord.isNamedOnlyByMethodDescriptor`、`ContainerSnapshot.hasUnrecordedFields`；协议另存每个有名字的要求占见证表的哪一格（`ContainerSnapshot.namedRequirements`），没有名字的要求按格子与它对上。

**比较**：一侧看不见的声明归进 0081 的「看不见」，不算新增或删除。

- 遵循的成员、协议的要求、没有字段表的类型的字段，按上面的类别判断；类型没有记录的字段只比名字，case 只比次序。
- 5.0 起有些类成员只靠方法描述符的符号（`…Tq`）留下名字，5.0 之前的文件没有这种符号，所以缺了也算看不见。
- 按位置起名的私有类型，与另一侧同模块、同名、同种类的类型互相看不见。
- 只差 `where` 子句的 extension 与类型，两侧各只有一个时当成同一个；分不清时算看不见。

## 影响

### 源码兼容性（source compatibility）

纯新增：一个新的 library product，`MachOSource.load()` 行为不变。快照格式版本升高，旧版本存的快照要重新生成。

### 下游影响

- 本仓库：`SwiftSectionKit`、`SwiftDeclaration`、`SwiftDiffing`、`SwiftInterface`、`SwiftPrinting`、`SwiftDump`、`SwiftSectionFixtureSupport`。
- RuntimeViewer：它自己打开文件，想支持旧文件时在打开处加一次 `upgradingSwiftMetadata()`；不加则行为不变。它若存了快照，格式版本升高后要重新生成。

### 文档与示例

发版说明写一句：能读 macOS 10.12 起、用 Swift 3.0–4.2 编译的框架；快照格式版本升高。

## 落地步骤

旧编译器不在构建机上，自动测试用汇编源码现编旧布局的样本（`FixtureCompiler`，目标 `x86_64-apple-macosx10.14`）；真实框架的验收在有归档的 Ultra 上做，经 `queued-build`。

1. **识别布局，搭好转写的底座** —— `Package.swift`、`SwiftMetadataLayoutVersion.swift`、`MachOFile+UpgradingSwiftMetadata.swift`、`LegacyImage.swift`
   - 依赖：无
   - 行为：5.x 的文件原样返回；没有 Swift 的文件代次为 `nil`；Swift 2.x、4.1、cache 里的旧镜像、非 x86_64 的旧文件各报对应的错误；转写结果的 UUID 与原文件不同；转写结果没有 `url`，路径与原文件相同
   - 验收：对 10.12.6、10.13.6、10.14.3、10.14.4、10.15.7 的 `libswiftCore` 打印代次 → 依次为 `v3_0`、`v3_0`、`v4_2`、`v5_0`、`v5_0`
   - 证据：已完成。`swift test --filter LegacySwiftMetadataTests`：Ultra 上 `ArchivedStandardLibraryLayoutTests` 的 5 个版本全部通过；其余 25 条在新 Mac 上退出码 0
2. **4.2 的上下文与类型** —— `Emission/`、`Swift4_2/` 的类型部分
   - 依赖：步骤 1
   - 行为：结构体、枚举、类的名字、父上下文、字段、父类、方法表读得出；C 导入类型只出现一次；泛型参数与 `where` 子句正确，嵌套泛型的层级不错位；C typedef 印成类型别名
   - 验收：读转写后的 10.14.3 CoreKnowledge → 54 个类型、0 失败，存储字段与 10.14.4 逐条一致
   - 证据：已完成。Ultra 上归档测试 12 条退出码 0：10.14.3 的 CoreKnowledge 54 个类型与全部存储字段和 10.14.4 逐条一致；53 个镜像 5,072 个类型 0 个读不出、名字两两不同；私有类型的外层与 10.14.4 一致，只有 BusinessChat 有查不到的。现编样本的测试在新 Mac 上退出码 0
3. **4.2 的协议与遵循** —— `Swift4_2/` 的协议与遵循部分
   - 依赖：步骤 2
   - 行为：协议的继承、限于类、关联类型、要求种类正确；继承 ObjC 协议时不多写 `AnyObject`；只给取表函数的遵循指得到见证表
   - 验收：读转写后的 Tea 与 `libswiftCore` → 协议 266 与 104 个、0 失败，两者合计 834 个取表函数全部认出，认不出的逐条列出
   - 证据：已完成。Ultra 上 `swift test --filter LegacySwiftMetadataTests.Archived`：Tea 266 个、`libswiftCore` 104 个协议 0 失败；10.14.3 的 53 个镜像里全部遵循的见证表都找得到（`ArchivedSwift4_2ConformanceTests` 通过）；现编样本的测试在新 Mac 上退出码 0
4. **4.2 的符号表与导出表** —— `SymbolTableRewriter.swift`
   - 依赖：步骤 3
   - 行为：描述符符号落在新记录上；协议要求有名字；导出状态与原文件一致；成员的函数地址与原文件相同
   - 验收：`interface --emit-export-status` 读转写后的 `libswiftCore` → `Collection` 的要求有名字；抽 20 个成员地址与 `dyld_info -exports` 核对一致
   - 证据：已完成。Ultra 上 `ArchivedSwift4_2SymbolTests` 3 条通过：`libswiftCore` 621 条要求都有名字，53 个镜像的符号与导出逐条不变，抽 20 个函数地址与原文件相同。`interface --emit-export-status` 要等命令行接上，并入 C1
5. **接进命令行与手检套件** —— `MachOSource+LegacySwiftMetadata.swift`、各 Swift 请求、`SystemImages.swift`
   - 依赖：步骤 4
   - 行为：`dump`、`interface`、`snapshot`、`diff`、`evolution`、`members`、`hierarchy`、`relationships` 直接接受旧文件；诊断里说明已转写；不支持的布局以非零退出码报错；依赖按原文件位置推断；ObjC 类请求不转写
   - 验收：`swift-section interface <10.14.3 的 CoreKnowledge>` → 退出码 0、54 个类型、标准错误里有转写说明；对 iOS 11.4 的 cache → 非零退出码与明确的错误
   - 证据：已完成。Ultra 上 `swift-section interface` 读 10.14.3 的 CoreKnowledge：退出码 0、54 个类型，标准错误里说明读的是转写后的副本；iOS 11.4 的 cache 退出码 1，报错写明 5.0 以前的布局在 cache 里不支持。读上关联镜像后，10.14.3 没有任何镜像丢记录（`InstalledLegacyDependencyTests`）。各请求的测试在新 Mac 上退出码 0

C1. **检查点：4.2 能用** —— 依赖：步骤 2–5
   - 验收：对 10.14.3 的全部 57 个镜像跑 `interface` → 全部退出码 0，类型、协议、扩展、遵循都是 0 失败；对 10.15.7 的 SwiftUI 与 26.6 的 AppKit 前后各跑一遍 → 输出逐字节相同、用时差在噪声内
   - 证据：已通过。Ultra 上 57 个镜像全部退出码 0，合计 4,536 个类型、1,227 个协议、10,044 条遵循，都是 0 失败；10.15.7 的 SwiftUI 与 26.6 的 AppKit 与基线逐字节相同，用时 3.9 秒对 3.6 秒、6.1 秒对 6.0 秒，执行的指令多 0.7% 与 0.2%

6. **不误标 `final`** —— `TypeDefinition+ClassDispatch.swift`
   - 依赖：步骤 5
   - 行为：没有重写表且有父类的类不标 `final` 也不写 `override`；没有父类的类照旧推断；5.x 的结果不变
   - 验收：10.14.3 的 `libswiftFoundation` 里，`_JSONReferencingEncoder` 与 `_PlistReferencingEncoder` 的 `canEncodeNewValue`（10.14.4 标 `override`）→ 不带 `final`；CoreKnowledge、`libswiftCore`、`libswiftFoundation` 里有父类的类没有推断出来的 `final` 成员
   - 证据：已完成。Ultra 上 `ArchivedSwift4_2FinalMemberTests` 通过：两个 `canEncodeNewValue` 在 10.14.4 是 `override`，在 10.14.3 不带 `final` 也不带 `override`；三个镜像里有父类的类没有推断出来的 `final` 成员。新 Mac 上相关 643 条测试退出码 0
7. **演进与 diff 认得没有记录的信息** —— `SwiftDiffing`、`SwiftDiffableInterfaceBuilder.swift`
   - 依赖：步骤 6
   - 行为：任一侧没有记录遵循成员时，遵循成员的增减不算变化；泛型约束、字段类型、协议要求同理；两侧都有记录时结果与现在相同；旧格式版本的快照被拒绝
   - 验收：`diff` 10.14.3 与 10.14.4 的 CoreKnowledge → 没有「遵循成员新增」，剩下的差异逐条能在两边的符号里找到
   - 证据：未通过，由下面的 7b 补上。没有「遵循成员新增」，但 CoreKnowledge 还剩 8 条协议要求的假移除

7b. **补上比较里漏掉的两类** —— `UnrecordedSwiftFacts`、`SwiftDiffing`、`Swift4_2MetadataRewriter.swift`、`Swift3MetadataRewriter.swift`
   - 依赖：步骤 7
   - 行为：同一条遵循只差追溯标志时，不报一删一增；字段类型只差泛型参数里的追溯遵循时，不报修改；4.2 里没有名字的协议要求，在另一侧有名字时不报移除，那个有名字的也不报新增；两侧都是 5.x 时结果与现在相同
   - 验收：重跑 C2 的四个框架 → 10.14.4 那一步没有只差 `(retroactive)` 的成对增删（现有 63 对），没有前后文字相同的字段类型修改，没有另一侧有名字的 `stripped requirement` 移除
   - 证据：四个框架的比较已达到（Ultra，2026-12-30；整套测试与全量比对在定稿时再跑一次）。10.14.3 → 10.14.4 带 `(retroactive)` 的增删从 63 条降到 0；前后文字相同的字段类型修改从 1 条降到 0，StocksCore 另有 3 条文字相同的是枚举 case 的序号变了，属实；`stripped requirement` 的移除从 22 条降到 2 条，剩下的是 StocksUI 的 `MainModuleType` 与 `WelcomeModuleType`，两版文件里的要求数确实从 2 变成 1

C2. **检查点：从 10.14 起的演进可信** —— 依赖：步骤 6、7
   - 验收：StocksUI、StocksCore、CoreKnowledge、ConversationKit 从 10.14 到 10.15.7 共 15 个版本的 `evolution` → 10.14.4 那一步没有成片的假新增；随机抽 20 条变化人工核对
   - 证据：第二次达到（2026-12-30，补上 7b 之后；定稿时随全量再跑一次）。四个框架 15 个版本都能跑完，10.14.4 那一步没有成片的假增删。从这一步的 301 条变化里按固定种子抽 20 条，对着两版文件的遵循记录与符号逐条核对，错 0 条。第一次未通过（2026-12-30）。四个框架 15 个版本都能跑完，没有成片的假新增，但有假的移除与修改，见 7b。其余成批的变化核对过是真的：C 导入类型的遵循少了 163 条，与两版文件里的记录数一致（如 ConversationKit 267 → 199），推测是 5.0 编译器不再替没用到的类型生成；类里消失的私有初始化器，5.0 的优化器删了实现、只留空位；`SubSequence` 是标准库在 5.0 去掉的关联类型

8. **3.0–4.0 找类型、补父上下文** —— `Swift3/` 的类型部分
   - 依赖：步骤 5
   - 行为：没有列在类型列表里的类型也找得到；嵌套类型、extension 里的类型、私有类型的层级正确；被剥掉符号的镜像同样找得到
   - 验收：10.12.6 与 10.13.6 的 `libswiftCore` → 252 与 367 个类型描述符都读得出，少的逐个说明
   - 证据：已完成。Ultra 上归档测试 21 条全部通过、没有跳过（`swift test --filter 'LegacySwiftMetadataTests.*rchived'` 退出码 0）：10.12.6 与 10.13.6 的 `libswiftCore` 各读出 252 与 367 个类型；两版各 22 个镜像共 329 与 725 个类型，没有丢弃的记录，名字两两不同。不靠符号就能找到的有 324 与 703 个。现编样本的测试在新 Mac 上退出码 0
9. **3.0–4.0 的字段** —— `Swift3/` 的字段部分、字段打印
   - 依赖：步骤 8
   - 行为：有字段表时名字与类型都有；没有字段表时字段名都在，类型能从符号得到的印出来，得不到的印「类型没有记录」
   - 验收：10.12.6 的 `libswiftFoundation` → `NSFastEnumerationIterator` 五个字段的名字齐全；统计全部字段里类型未知的比例并记录
   - 证据：已完成（Ultra，2026-12-31，这个模块的 207 条测试退出码 0，含归档）。10.12.6 的 `NSFastEnumerationIterator` 五个字段的名字齐全。两版各 22 个镜像里，存储属性类型未知的比例：10.12.6 是 422 个里的 46 个（10.9%），其中 `libswiftCore` 346 个里 9 个；10.13.6 是 1,139 个里的 183 个（16.1%），其中 `libswiftCore` 600 个里 9 个。枚举 case 的关联值类型：10.12.6 的 37 个全都没有记录，10.13.6 的 96 个全都有
10. **3.0–4.0 的协议与遵循** —— `Swift3/` 的协议与遵循部分
    - 依赖：步骤 8
    - 行为：遵循记录的五种类型引用都能解析；协议的继承关系正确；要求没有记录时不印成空协议的样子
    - 验收：10.13.6 的 `libswiftCore` → 1,272 条遵循 0 失败；`Collection` 继承 `Sequence`
    - 证据：已完成（同一趟测试）。10.13.6 的 `libswiftCore` 1,272 条遵循、10.12.6 的 786 条都读得出，0 失败，`Collection` 继承 `Sequence`；两版有协议或遵循列表的各 21 个镜像，共 88 与 135 个协议、1,070 与 2,413 条遵循，没有丢弃的记录，每条都读得出类型名与协议名。撤掉读取端对旧符号名的处理后，「遵循引用别的镜像」的测试在两代格式上都失败。标准库的遵循列不出由哪些成员实现，5.x 的标准库也几乎不列（10.14.4 的 1,164 条里 4 条）；这 4 条会不会成假新增，在 C3 核对
11. **3.0–4.0 的符号改成新写法** —— `OldManglingNormalizer.swift`
    - 依赖：步骤 8
    - 行为：带标签的函数、初始化器、下标、静态成员改写后与新写法的节点相同；改写不了的保留原样并计数
    - 验收：10.12.6 与 10.13.6 `libswiftCore` 里都有的函数，抽 50 个 → 键相同；改写失败的不超过 1%
    - 证据：已完成（同一趟测试）。从三个系统都有的函数里抽 50 个，改写后键相同，错 0 个。`libswiftCore` 里没改成的：10.12.6 是 14,462 个里的 477 个，其中 446 个是编译器的辅助函数，其余 31 个占 0.2%（9 个闭包，22 个枚举的 value witness）；10.13.6 是 25,626 个里的 644 个，全是辅助函数

11b. **C 类型的名字与闭包是否逃逸** —— `CurrentSpellingRewriter.swift`、`Swift3/` 里新增的名字对照表、`UnrecordedSwiftFacts`、`SwiftDiffing`
    - 依赖：步骤 7b、11
    - 行为：3.0–4.0 写成 Swift 名的 C 类型，转写后是 4.2 起写的 C 名与种类（`DispatchQueue` → `OS_dispatch_queue`，`CGContext` → 类型别名 `CGContextRef`），符号、字段类型、遵循里都一样；对照表里没有的保留原名；同一个成员只差闭包参数是否逃逸时，不报一删一增；两侧都是 5.x 时结果与现在相同
    - 验收：用 `imported_name_pairs.py` 从真实文件配出对照表，互相矛盾的逐个说明；`diff` 10.13.6 与 10.14.3 的 `libswiftFoundation`、`libswiftDispatch` → 没有只差 C 类型名字或只差逃逸的成对增删
    - 证据：已完成（Ultra，2026-12-31，相关测试退出码 0，含归档）。10.13.6 与 10.14.3 的配对得出 52 个改名，加上规则能定的与只在元数据里出现的，共约 100 个名字和约 50 个只改种类的结构体；配对里两处矛盾都不是改名：`CNError` 是错误结构体与枚举同名，`NSAnimationEffect` 是误配。两版三个系统库的 `diff` 里，文字相同的成对增删从 278 对降到 0，`libswiftDispatch` 的容器增删从 124 / 128 降到 1 / 5。没有真实文件作证的 8 个错误结构体（`CLError` 等）写进已知不足

11c. **4.2 里读不出名字的成员符号** —— `Swift4_2RetroactiveConformances.swift`
    - 依赖：步骤 11
    - 行为：名字里带 4.2 写法的追溯遵循、现在解不出的成员符号，改写成能读的，地址与导出状态不变；辅助符号（`WR`）不管
    - 验收：10.14.3 全部镜像里，除 `WR` 外解不出的符号为 0；TeaUI 的 `TwoLabelButton` 印得出 `touchesBegan`
    - 证据：已完成（同上）。20 个名字全部改写，解不出的为 0；`touchesBegan`、`touchesEnded`、`touchesCancelled` 都读得到。撤掉改写后这几条测试都失败

11d. **旧名字里的遵循与受约束扩展** —— `Swift3/`、`OldManglingNormalizer.swift`
    - 依赖：步骤 11、11b
    - 行为：3.0–4.0 的名字按 4.2 起的规则改写三处：泛型类型的遵循不带签名；编译器替 C 类型生成的遵循写成属于 C；受约束扩展只写类型自己没有的约束。判断不了的保留原名
    - 验收：重跑 C3 → 10.13.6 → 10.14.3 的三个系统库里，这三类成对的增删归 0，例外逐个说明；10.13.6 的 `_JSONKeyedDecodingContainer` 遵循印得出见证成员
    - 证据：已完成（Ultra，2026-12-31，相关测试退出码 0，含归档）。10.13.6 → 10.14.3 三个库成对的增删：C 类型遵循的模块 502 → 0，多写参数个数 23 → 2，多写类型自己的约束 107 → 19。剩下的 2 对是 `Range` 的扩展，之后按标准库四个类型固定的约束改对；19 对里 17 对是标准库自己改了声明（`_Strideable` → `Strideable`），2 对是能由协议推出的约束，写进已知不足。`_JSONKeyedDecodingContainer` 等四个遵循的成员都读得到，只剩 `encodeWeak` 改名一处。撤掉规则后 14 条测试失败

C3. **检查点：从 10.12 起连成一条线** —— 依赖：步骤 7、9–11d
   - 验收：10.12.6 的 22 个镜像、10.13.6 的 29 个镜像 `interface` 全部退出码 0（10.13.6 有类型或遵循列表的是 22 个；另 7 个只有别的 Swift section，其中 `DonationAccountWatcher` 有字段表而没有类型列表，它的类要从 ObjC 类列表找到）；`libswiftCore` 从 10.12.6 到 10.15.7 的 `evolution` 能跑完，10.13 与 10.14 两步没有成片的假变化
   - 证据：已完成（Ultra，2026-12-31）。10.12.6 的 23 个文件、10.13.6 的 30 个文件 `interface` 退出码全为 0，没有失败与警告（比验收条件各多一个只有符号的文件）；三个系统库八个版本的 `evolution` 与两两 `diff` 也全为 0。10.13.6 → 10.14.3 文字相同的成对增删为 0，抽 20 条对照两版原始符号，错 0；10.12.6 → 10.13.6 抽 20 错 1，是闭包参数的标签，共 3 对，写进已知不足。试跑中查出的四类假变化（遵循所属模块、遵循签名、扩展签名、关联类型）都已修

12. **文档** —— 模块说明、账本、术语、CLI 的 skill
    - 依赖：C3
    - 行为：说明每代布局缺哪些信息、转写怎么做、怎么加新的一代
    - 验收：`swift test --skip IntegrationTests` 全量通过；skill 里的选项名与 `--help` 对得上
    - 证据：已完成（Ultra，2026-12-31，定稿的提交）。整套测试 3,602 条退出码 0；读归档旧系统的测试都跑到了，没有跳过。skill 新写到的选项与 `--help` 对得上

## 实测结果

全部在 Ultra 上、定稿的同一个提交上跑（2026-12-31）。

| 检查 | 结果 |
|---|---|
| 整套测试（不含手检套件） | 3,602 条，退出码 0 |
| 旧系统逐个文件 `interface` | 10.12.6 的 23 个、10.13.6 的 30 个、10.14.3 的 57 个文件，退出码全为 0，没有失败与警告 |
| 旧系统的演进与两两比较 | 四个 10.14 起的框架、三个 10.12.6 起的系统库，退出码全为 0，没有成片的假增删 |
| 新系统输出不变 | 归档 cache 与 iOS 模拟器 runtime 里的 72 对 `dump` / `interface`，与 `next` 逐字节相同；10.15.7 的 SwiftUI 与 26.6 的 AppKit 带地址的 `interface` 也相同 |
| 开销 | 读 26.6 的 AppKit 执行的指令与基线差 0.04%，10.15.7 的 SwiftUI 多 2.2% |
| 不支持的布局 | iOS 11.4 cache 里的 `libswiftCore` 退出码 1，写明 5.0 以前的布局在 cache 里不支持 |

自审三轮，每轮四位新审查者。第 3 轮的 1 条严重、1 条一般与值得改的建议都先写了会失败的测试再改；其中层层引用的名字，修复前 4 条测试都要靠 60 秒的上限终止。这一批没有再审一轮。

## 后续项

- iOS 10–12.1 的 cache：先把镜像解成单文件就能走同一条路，等有需要再做。
- Swift 4.1：4.0 与 4.2 之间的小变体，随 iOS 一起做。
- 层层引用前一层的特制名字（几百个字符、2⁴⁰ 条路径）在 5.x 文件上打印时也会停不下来，是原来就有的；转写这一层已改成按节点去重遍历。
- 声明在按关联类型加约束的扩展里的类型，3.x 与 4.0 的关联类型记录照字段记录的办法配对。
- swift-demangling 的两处上游问题：读 `_T` 旧名字的递归没有深度上限；调试版写回层层嵌套的扩展时，深度上限没拦住栈溢出。
- 被剥掉符号的旧框架里遵循的成员名：按见证表槽位和协议要求对应，要跨镜像读协议。
- 4.2 的重写关系：类的元数据里存着完整的方法槽，落在父类区段又指向本类函数的就是重写，可以由此补回 `override`。
- 依赖镜像也转写，让静态布局引擎能跨镜像算旧框架的字段偏移：要在 MachOKitExtensions 的依赖定位器上开接口。
- `ProtocolConformanceDescriptor.witnessTablePattern(in:)` 遇到空引用不返回 `nil`，`dump` 会给没有见证表的遵循印出假地址：与旧布局无关的老问题，另修。
- `objc interface --mark-sdk-swift-names` 与按 SDK 解析类型名（`interface` 的 `--resolve-…` 两个选项）只认 `LC_BUILD_VERSION`，macOS 10.14 之前的文件因此用不了：给出警告或照原样印，不会印错。按 SDK 解析还要用到文件记录的 SDK 版本，单换平台的读法不够。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-30 | Created as Draft | 查看系统框架演进时发现 10.14.3 及更早的文件读出 0 个类型且不报错 |
| 2026-12-30 | 先做 4.2，再做 3.0–4.0 | 4.2 离现行格式最近、内容最多，做完就能和 10.14.4 接上 |
| 2026-12-30 | 可选工序：用了带验收、做小实验，没用独立方案对比 | 步骤多且能用命令行实测；方向的关键未知由小实验回答 |
| 2026-12-30 | 转写成 5.x 布局的等价文件，不在读取时逐处兼容 | 逐处兼容要给 5.x 的热路径加判断，3.0 缺父上下文和字段表时每个使用方都要改；小实验证明转写后现有代码不改就能读 |
| 2026-12-30 | 只支持 macOS 的单文件 | 归档里 macOS 11 之前都是单文件；iOS 的旧镜像在 cache 里，留作后续 |
| 2026-12-30 | 没有记录的信息单独登记，不印成「没有」 | 否则旧格式的缺口会在演进里变成大批假变化 |
| 2026-12-30 | 用户批准，开始实现 | 12 步全部做；第 5 步要改的 `SystemImages.swift` 已随 `next` 推送 |
| 2026-12-30 | 可选工序：每步交给 subagent、第 9–11 步同时做、带验收 | 一个会话装不下 12 步；这三步互不依赖 |
| 2026-12-30 | 认不出布局代次时另报 `undeterminedLayout`，识别属性改为可抛错 | `unsupportedLayout` 要带代次，而这时恰恰不知道代次；`nil` 只留一种含义 |
| 2026-12-30 | 取表函数按三种写法解码，并核对见证表的第一个字 | 标准库与带参数的函数写法不同；核对描述符能挡住误认 |
| 2026-12-30 | 转写结果从内存打开，不落临时文件 | MachOKit 已支持；不用管清理，主可执行文件也保得住原路径 |
| 2026-12-30 | 单条记录坏了只丢这一条，登记在来源信息的 `skippedRecords` 里；列表或文件结构坏了才整体报错 | 与库里「一个定义出错只丢它自己」的约定一致，命令行要能说出丢了什么 |
| 2026-12-30 | 新 UUID 由转写后的内容派生，不由原 UUID 派生 | 测试中发现：同一文件有无依赖镜像时转写内容不同，UUID 却相同，后读的一份拿到前一份的缓存 |
| 2026-12-30 | 带关联类型的泛型约束，参数序号右移一位再用；见证表的 extra argument 并进 key argument | 编译器写的就是 `ordinal << 1`，原型没有移位会印错参数；5.x 没有 extra argument |
| 2026-12-30 | 遵循别的镜像里的弹性协议时，弹性见证表也一起转写 | 方法不在见证表里：10.14.3 有 6,161 条遵循、14,026 条见证是这样，只找见证表会静默丢掉 |
| 2026-12-30 | 关联类型的 `where` 约束另立一类「没有记录」（`associatedTypeConstraints`） | 4.2 与 3.x 的协议记录里都没有，不登记会在演进里显示成新增 |
| 2026-12-30 | 4.2 私有类型的外层依次从 `_symbolic` 符号、ObjC 运行时名、多层泛型参数取，都没有的按位置起名并登记 `enclosingTypes` | 真实文件验收发现 4.2 的记录只写到模块；不处理会读不出 20 个类型、几百个重名类型互相覆盖。按「类型列表里的前一个」猜只对约八成，不采用 |
| 2026-12-30 | 泛型名字里 4.2 写法的追溯遵循在转写时去掉 | 新的 demangler 不认；10.14.4 的同一字段也没有这一段 |
| 2026-12-30 | 真是顶层、但同模块重名的私有类，匿名上下文写上带 discriminator 的完整名字 | 真实文件有 3 对，如 TeaUI 的两个 `ConfigurableSingleton`；按名字存会互相覆盖 |
| 2026-12-30 | 没有方法表另立一类 `virtualMethods`，`UnrecordedSwiftFacts` 的底层类型放宽到 `UInt32` | 3.0–4.0 的根类会把全部方法误标成 `final`；8 位已经用满 |
| 2026-12-30 | 符号改写覆盖 3.0–4.0，不只 3.x；4.0 的访问器写法在转写时换，不改上游 demangler | 约 16% 的 4.0 符号现在解不了 |
| 2026-12-30 | 第 6 步的验收从 CoreKnowledge 换成 `libswiftFoundation` | CoreKnowledge 的成员在两个版本里都没有符号，改不改都会通过，证明不了什么 |
| 2026-12-30 | 能不能推断 `final` 由 `SwiftInspection` 的一个函数决定，声明模型与 dump 都问它 | 两条路径各写一份容易不一致；`SwiftInspection` 是它们共用的最低一层 |
| 2026-12-30 | 泛型约束里的关联类型写上所属协议，与 5.0 编译器一致 | 中途审查发现；不写的话同一条件遵循在 10.14.3 与 10.14.4 的键不同，演进会报成一删一增 |
| 2026-12-30 | `associatedTypeConstraints` 改成 `protocolConstraints`，连协议的父类约束一起算 | 4.2 编译器从不写协议的父类（源码里是 FIXME），`P: Base` 只剩 `P: AnyObject` |
| 2026-12-30 | 加一类 `superclasses`：个别类的父类读不出 | 只在坏文件上出现；不登记会把重写误标成 `final` |
| 2026-12-30 | `SwiftDiffing` 用自己的 `ABIUnrecordedFacts`，换算只在 `SwiftInterface` 一处 | 比较模块不依赖读取旧文件的模块；快照按名字存，类别重排不影响旧快照 |
| 2026-12-30 | 只差 `where` 子句的容器对成同一个，按位置起名的类型与同名类型互相看不见 | 否则第一个有记录的版本会报成一删一增 |
| 2026-12-30 | 检查点 C2 改用四个框架，不用 Tea | Tea 从 10.14.4 起不在系统里；这四个是 10.14 到 10.15.7 每版都有、类型最多的 |
| 2026-12-30 | 遵循经由槽指到 ObjC 类时，在共用的读取代码里认类名 | C1 发现 109 条遵循被丢掉；5.x 编译器一般直接写类名，所以以前没暴露 |
| 2026-12-30 | 「`where` 子句没有记录」只在旧侧容器已有的约束是另一侧的子集时，才把两者当成同一个或算看不见 | 中途审查发现只看「去掉子句后同名」会把真新增的扩展也藏起来；子句全丢与丢了一部分都是子集的特例 |
| 2026-12-30 | 3.0–4.0 里 C 导入类型的名字对不上 4.2 起的写法，放在第 11 步之后、C3 之前处理 | 4.0 写 Swift 名，4.2 起写 C 名，旧文件没有记录 C 名；它也出现在成员签名里，先在真实文件上量出范围再定对齐办法 |
| 2026-12-30 | 追溯标志不同不算变化，另立一类没有记录的信息 `retroactiveConformances` | C2 查出。编译器替 C 类型生成的遵循，4.2 按 C 模块判断是不是追溯，5.0 改成有 Swift 覆盖层时按覆盖层判断，所以同一条遵循多了标志；字段类型的泛型参数里也会多出这一段。哪些 C 模块有覆盖层，单看文件不知道，没法在转写时补；3.x 的记录里根本没有这个标志 |
| 2026-12-30 | 没有名字的协议要求只和另一侧的同一个槽位比 | C2 查出。4.2 的基协议、关联类型、关联遵循三种要求从来没有名字，非 resilient 协议的方法也没有，5.0 导出的都有；只按名字对不上，会报成移除 |
| 2026-12-30 | 读取端认旧符号名：去掉文件里多出的一个下划线再解析，并认类型元数据符号 | 4.2 之前的遵循可以经槽指到别的镜像的类型元数据，绑定名是当时的写法（`__TMSi`、`__T0SiN`）；转写不能改别的镜像的名字，读不出就会丢掉整条遵循 |
| 2026-12-31 | Swift 3 名字里被约束的类型，在本库整理树时补上 `Type` 这一层 | swift-demangling 读 Swift 3 的约束时少了这一层，Swift 自己的旧 demangler 有；不补的话，10.12.6 标准库里约 2,050 个带约束的名字改写后读回来对不上，只能保留旧名。在本库补，不必等上游发版，上游改好后也不冲突 |
| 2026-12-30 | 闭包参数是否逃逸，与 C 导入类型的名字一起在第 11 步之后定办法 | 4.2 起不逃逸的闭包在符号里另有写法，3.0–4.0 没有记录；按统计脚本，10.13.6 → 10.14.3 有 482 个成员只差这一点，会报成一删一增 |
| 2026-12-31 | C 类型的名字在转写时按对照表换成 C 名，不留给比较层去对 | 涉及的类型只有 65 个，对照能从两版都有的声明里配对得出；转写时换掉，打印、关系图与比较一起变对。比较层按占位去对只能管比较，还会有分不清的情况。表里没有的（第三方 app 自己的 C 类型）保留原名，写进已知不足 |
| 2026-12-31 | 闭包是否逃逸在比较时忽略，另立一类没有记录的信息 `escapingClosures` | 旧文件里确实没有这个信息，转写补不出来；与追溯标志同一套对齐，只在有一侧没记录时生效 |
| 2026-12-31 | `@objc` 枚举的 case 不处理，写进已知不足 | 10.13.6 只有三个这样的枚举带字段表（105、52、4 个 case），10.14 起编译器不再写；演进里会显示成 case 被删 |
| 2026-12-31 | 没有任何 Swift 数据段、但编译器版本字节是 3.0–4.0 的 x86_64 文件，也走一遍转写，只为改符号名 | C3 试跑查出：10.12.6 的 Dispatch、CoreData、GLKit、GameplayKit、IOKit、OpenCL，10.13.6 的 GLKit、IOKit、ModelIO、SafariServices、XPC 只有函数和常量，靠数据段认不出来，输出是空的，到下一版成片显示成新增。不能转写的（别的架构、cache 里的镜像）照旧原样返回，不报错：文件里没有东西说明它有旧符号 |
| 2026-12-31 | 闭包收一个元组还是收几个参数，3.0–4.0 的写法分不清，不处理，写进已知不足 | 三个系统库的 10.13.6 → 10.14.3 里只有 1 对成员（`Dictionary.filter`） |
| 2026-12-31 | 旧名字里的遵循与受约束扩展在转写时改写，不留给比较层 | C3 试跑查出，10.13.6 → 10.14.3 的三个系统库里有约 640 对成员只差这几处，另有泛型类型的遵循整批读不到成员。4.2 改了写法（`ASTMangler.cpp` 的 `appendProtocolConformance` 与 `appendGenericSignature`），需要的信息旧文件里都有：类型自己的签名写在它的遵循名字里 |
| 2026-12-31 | 编译器替 C 类型生成的遵循，靠见证表符号有没有导出来认 | 旧名字写的是 C 模块名，和同名的 Swift 库分不开。拿 10.14.3 写明的答案对回 10.13.6，能对上的 304 条没有例外：手写的 167 条都导出，生成的 137 条都不导出 |
| 2026-12-31 | 关联类型也列入「没有记录」的信息 | 10.12.6 的 21 个有遵循的文件都没有任何反射段，关联类型无从得知，演进却把 10.13 的 `typealias` 报成新增：标准库 359 条、Foundation 44 条。判据是有遵循而一个反射段都没有；10.13.6 与 10.14.3 没有这样的文件，只缺关联类型段的几个库都带着别的反射段，是真的没有关联类型 |
| 2026-12-31 | 3.0–3.1 的反射记录也读 | 自审查出。原来以为 4.0 才有反射记录，其实编译器一直默认写，只是 10.12 的系统库关掉了它；第三方 app 的字段类型都在里面，不读就全成了「没有记录」。拿 10.14 beta 1 里用 Swift 3.0.2 编的 `MRT.app` 逐条核对过 |
| 2026-12-31 | 第三轮自审后修完收工，不退回方案 | 第二、三轮的 10 条发现互不相干，没有共同的根；第三轮两条都只在坏文件上触发。这一批修改没有再审一轮 |
| 2026-12-31 | 名字的树按节点去重遍历 | 自审查出。层层引用前一层的特制名字，几百个字符就有 2⁴⁰ 条路径，打开文件时停不下来；同一类名字在 5.x 文件上打印时也会这样，记作后续项 |
| 2026-12-31 | 判断有没有反射记录时不看 `typeref` | 自审查出。4.2 把约束和被扩展类型的名字也放进这个 section，关掉反射的文件照样有它，会被当成「没有关联类型」。三个旧系统的 111 个文件都不受影响 |
| 2026-12-31 | 标准库 `Dictionary`、`Set`、`Range`、`ClosedRange` 自己的约束写成固定的小表 | 别的镜像扩展它们时，镜像里没有它们的遵循，无从知道自己的约束。这四个的约束从 3.0 到 4.0 没有变过，第三方 app 里扩展它们很常见 |
| 2026-12-31 | `T!` 改写成 `Optional<T>`，不作为比较时的例外 | 自审查出。4.2 起同一个声明就是这样写（SE-0054），系统库里只有几处，带 `@IBOutlet var x: NSView!` 的第三方 app 会成片报成修改 |
| 2026-12-31 | `x.storage` 认作 `lazy` 属性的存储，连 5.0 编译的文件一起改 | 自审查出。5.0 及更早的编译器这样起名，印出来不是合法的标识符，到 5.1 编译的版本名字又对不上。识别放在读的一侧，10.14.4–10.14.6 的输出随之改变，是有意的 |
| 2026-12-30 | `materializeForSet` 要求的符号写成 `modify` 的名字（`vMTq`），不只换后缀 | 现有代码不认识这种访问器，会把可写属性印成存储属性；与记录种类换成 `modify` 一致 |
| 2026-12-31 | 状态改为 Implemented，编号取 0129 | 用户批准合进 `next`，知道最后一批修改没有再审一轮；这次不发版。实现说明与两条新术语（转写、没有记录的信息）已随实现写好；使用指南不另写，`README.md`、`SwiftSectionKit.md`、`ObjCCommandLine.md` 与插件的 skill 已补上 |
