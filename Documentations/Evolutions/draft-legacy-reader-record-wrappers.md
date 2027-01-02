# Draft - LegacySwiftMetadata 的读取端改成 Swift 5 层的写法

- **状态**: In Progress
- **作者**: JH
- **创建日期**: 2027-01-02
- **最后更新**: 2027-01-02
- **所属愿景**: 无
- **关联提案**: [0129](0129-legacy-swift-metadata.md)（读取 Swift 3.0–4.2 的元数据，本案改的就是它建的模块）、[0057](0057-reading-context-migration.md)（读取 API 只对 `ReadingContext` 写一份）、[0018](0018-self-contained-abi-layer.md)（ABI 层自包含）
- **实现分支 / PR**: `feature/legacy-reader-record-wrappers`
- **配套文档**: [LegacySwiftMetadata.md](../Internal/Modules/LegacySwiftMetadata.md)、[LegacyImage.md](../Internal/Modules/LegacySwiftMetadata/LegacyImage.md)（落地时同批更新）
- **网页版**: 同目录同名的 `.html`

## 摘要

`LegacySwiftMetadata` 负责把 Swift 3.0–4.2 编译的旧文件转写成 5.x 布局。它读旧记录时，是拿一个只含整数的结构体算出每个字段的地址，再逐个把整数读出来，和读 5.x 元数据的 `MachOSwiftSection` 写法完全不同。本案把读取端改成后者的写法：每种旧记录一个类型，字段带类型，怎么解释一个引用由记录自己的方法回答。正常文件转写出的副本逐字节不变，使用者看不到变化；改的是维护者读到和要写的代码。

## 动机

同一件事在两个相邻模块里有两种写法，旧的那种更难读，也更容易写错。

- **布局不说明字段是什么。** `Swift4_2Layouts.swift` 与 `Swift3Layouts.swift` 里，引用一律是 `Int32`，标志位一律是 `UInt32`，指向什么、有没有间接位、标志位是哪个类型，都只写在注释里。例如 `ProtocolConformanceDescriptor` 的四个字段是三个 `Int32` 加一个 `UInt32`，5.x 的同名记录则写成 `RelativeIndirectablePointer<…>`、`ProtocolConformanceFlags`。
- **每读一个字段要写三样东西。** 读的人先构造 `RecordFields`，再用 key path 取地址，再选对读法：`Swift4_2ConformanceFlags(rawValue: try image.uint32(at: fields.address(of: \.flags)))`。字段是 16 位还是 32 位、引用有没有标志位，由调用处自己记住；读错宽度能编译通过，也不会报错。`Emission/` 之外有 109 处这样的用法。
- **解释引用的代码散在模型、列表与转写器里。** 遵循的类型引用在 `Swift4_2Conformance.swift:81` 解释，约束的内容在 `Swift4_2ContextGraph.swift:149` 与 `Swift4_2ContextRewriter.swift:268` 各解释一次，协议记录的名字在 `Swift3Protocol.swift:114` 与 `:150` 各读一次。
- **加一代布局时要照抄这种写法。** 实现说明的「加一代布局」一节现在让人照 `Swift4_2Layouts.swift` 写整数结构体。Swift 4.1 已经认得出、还没有转写器，趁它没写先把样板换掉，成本最低。

## 前期调研

### 现状代码怎么走的

- `RecordFields<Layout>`（`Image/RecordFields.swift:4`）只知道记录的地址与字段偏移，不读内容。读取经 `LegacyImage` 的 `uint16(at:)`、`uint32(at:)`、`relativeTarget(at:)`、`relativeReference(at:flagMask:)`、`pointerSlot(at:)`，它们检查是否越界。
- `LegacyImage`（`Image/LegacyImage.swift`）是可写的：转写器边读边往里写，所以读到的必须是写过之后的内容。地址一律是未滑动的虚拟地址。
- 它还给「按文件里写的个数读」的操作设了总量上限（文件大小的 2 倍，超过报 `.tooMuchRead`），防止坏文件让进程无限读下去。`recordAddresses(at:count:stride:)`、`bytes(at:count:)`、`nullTerminatedBytes(at:)`、`string(at:)` 计入，定长读取不计。
- 旧布局共 21 种：4.2 有 13 种，3.0–4.0 有 8 种。其余记录（字段、关联类型、捕获、内建类型、模块、扩展、匿名上下文、类元数据）布局没变过，今天也是用 `RecordFields<MachOSwiftSection 的 Layout>` 手读。

### Swift 5 层怎么写

- 记录是 `@ResolvableLocatableLayoutWrapper` 加一个嵌套的 `struct Layout: LayoutProtocol`，字段用带类型的相对指针与 flag 类型；整条经 `context.readWrapperElement(at:)` 读出来，字段用 `record.field` 取。
- 怎么解释引用写成记录的方法，只对 `ReadingContext` 写一份，例如 `ProtocolConformanceDescriptor.protocolDescriptor(in:)`。含义要看标志位的字段不带类型，由方法按标志位选指针：`GenericRequirementDescriptor` 的 `content` 就是一个 `RelativeOffset`。
- `LayoutProtocol` 要求 `Sendable` 与 `Equatable`，所以放进布局的 flag 类型也要遵循。
- `resolvedDirectAddress(from:in:)`（`Sources/ABI/MachOSwiftSection/Extensions/LocatableLayoutWrapper+RelativeAddress.swift`，`package`）不检查目标在不在镜像里；它的空指针判断先去掉标志位。

### 哪些现成的东西不能用

- **`MachOFile.context` 不能用**：它看不到写进 `LegacyImage` 的改动，也没有读取总量上限。
- **名字不能用 `MangledName.resolve` 读**：它逐字节读，绕过总量上限。名字仍由 `Swift4_2MangledNames` 与 `Swift3Mangling` 读。
- **5.x 里会继续往下解析的方法不能用**，例如 `TypeMetadataRecord.contextDescriptor(in:)`、`FieldDescriptor.records(in:)`：前者会把 4.2 的类按 5.x 布局读，后者不要求每条记录的大小等于标准大小。只用这些记录的布局，不用它们的解析方法。

### 整条读比逐字段读更严的地方

整条读要求记录的每个字节都在文件里。下面几处的地址可能指向别的、更短的东西，必须先读开头认出种类，再整条读：

| 位置 | 可能是什么 | 先读什么 |
|---|---|---|
| `LegacyImage.isSwiftClass(at:)`、`objectiveCClassName(at:)`、`Swift4_2Protocol.superclass(ofClassObjectAt:)` | ObjC 类对象，只有 40 字节；Swift 类元数据更长 | `AnyClassMetadataObjCInterop` |
| `Swift4_2Protocol.init?`、`Swift3Protocol.init?` | ObjC 协议，可能更短 | 只读 flags 一个字段 |
| `Swift3Protocol.isAnyObject(inSlotAt:)` | 同上 | 两种协议共有的开头 `ObjCProtocolPrefix`（`isa` 与名字） |
| `Swift4_2Context.init` | 模块、扩展、匿名上下文、结构体、枚举、类，长短不一 | `ContextDescriptor` |
| `Swift3TypeReference`、`Swift3TypeMetadata` 读元数据 | 结构体、枚举、类、C 导入类型，以及没有描述符的种类 | `Metadata`（只有种类一个字） |
| `Swift4_2ContextRewriter.subject(at:)` | 关联类型路径的结尾，一个零字 | 4 字节 |

Swift 类的元数据另有规定：两代都只取用得到的字段（父类、大小、描述符），不整条读。描述符后面还有 8 字节，本模块不用，缺了不该算坏。

### 验证过什么

- **小实验：旧镜像能不能充当 Swift 5 层的读取接口** —— 做法：给 `LegacyImage` 写一个遵循 `ReadingContext` 的 `LegacyImageContext`，把 4.2 遵循这一族记录改成经它读；结论：能。10.12.6、10.13.6、10.14.3 共 125 个旧文件转写出的副本逐字节不变，副本的 `LC_UUID` 由全部内容派生，逐一相同；证据：`spike-legacy-digest <目录> <系统根目录>…` 前后两份输出 `diff` 为空；分支 `spike/legacy-reader-abi-style-reading-context`（本地，未推送）。
- **小实验：坏文件的保护还在不在** —— 做法：4 项测试，覆盖总量上限、越界、槽位内容、只有标志位的引用；结论：总量上限对 `readElements`、`readWrapperElements`、`readString` 都成立；负数、极大值与零填充区的地址都抛 `LegacyImageError`，不会终止进程；槽位读得出绑定的符号名，也读得到写进去的新值；证据：`swift test --filter LegacySwiftMetadataTests` → 287 项通过，退出码 0；同一分支。
- **小实验：会不会变慢** —— 做法：对 `libswiftCore` 的遵循记录读 197,600 次；结论：单条从约 24 ns 变成约 148 ns，慢约 6 倍，但一条记录只读一次，三个系统全部转写一遍仍是 0.87、1.84、0.35 秒，与改前的 0.86、1.84、0.34 秒没有差别；证据：同上工具的计时输出；同一分支。
- **小实验：选定的写法能不能编译** —— 做法：把 4.2 的遵循、见证表、泛型约束与 3.x 的类型描述符、泛型样板改成「记录自己的方法」，引用写出类型；结论：能，输出不变。125 个副本仍逐字节相同，三个系统全部转写一遍用时 0.85、1.81、0.34 秒，与改前没有差别；记录的方法里取字段要写 `layout.flags`，只写 `flags` 编不过；证据：`spike-legacy-digest` 前后输出 `diff` 为空，`swift test --filter LegacySwiftMetadataTests` → 287 项通过，退出码 0；同一分支。
- **被证伪的假设：换成带类型的指针不会改变任何行为。** 有一处不同：引用的值只剩标志位、没有距离时，旧代码当成指向它自己，带类型的指针当成空。正常文件里没有这种值；处理办法见提议方案的规则 4。

## 提议方案

读取端照 `MachOSwiftSection` 的样子重写，分三层，各管一件事：

- **记录**：21 种旧记录各成一个包装类型，布局里的字段写出自己的类型。记录自己的方法回答「这个引用指向什么」，包括按标志位分情况、检查对齐、认出绑定的符号。
- **模型**：`Swift4_2Context`、`Swift4_2Conformance`、`Swift4_2Protocol`、`Swift3NominalType` 等的名字、字段与对外行为都不变，只是改成从记录取值。它们仍负责跨记录的校验与报错。
- **读取接口**：`LegacyImageContext` 让 `LegacyImage` 充当 `ReadingContext`，所有读取仍走它原有的越界检查与总量上限，读到的是写过之后的内容。

规则：

1. **指针写不写类型，看字段本身能不能说明目标。** 目标总是同一种记录或一个字符串的，写出类型，例如 `RelativeDirectPointer<ResilientWitnessesHeader?>`、`RelativeDirectPointer<String?>`。要看标志位才知道的、指向函数或字节的，用不带类型的指针（`RelativeDirectRawPointer`）。一个字里既可能是数又可能是引用的，照 5.x 的做法存 `RelativeOffset` 或一个小的专门类型。
2. **先认种类，再整条读。** 适用于上一节表里的各处。
3. **包装值是读出来那一刻的快照，不留到写入之后再用。** 写入只用地址；写过的地方要再看，就重新读。
4. **只有标志位、没有距离的引用按坏记录处理**，抛 `UnreadableRecordError`，不当成空。否则类型列表里的坏条目会被当成链接器留下的空条目悄悄跳过，少报一条。
5. **读取总量的计数范围不变。** 今天逐条读、不计数的循环（字段、捕获、关联类型），改完仍逐条读；今天经 `recordAddresses` 计数的，改完仍计数。约束列表继续只存地址、用到时再逐条读，因为坏文件里的列表可能互相重叠。
6. **布局没变过的记录直接用 `MachOSwiftSection` 的类型**，只取字段和地址，不调用它们继续往下解析的方法。
7. **写入仍用 `RecordFields`。** 它退回成写出端的工具，读取端不再出现，由一条扫描测试把关。

坏文件允许的差异只有三种，正常文件一个字节都不许变：

| 差异 | 之前 | 之后 |
|---|---|---|
| 记录没有全部落在文件里 | 原因里写的是读不到的那个字段的地址；读得到的字段仍然用 | 写的是记录开头的地址；整条记录不用。例如见证表的生成样板不完整时，遵循照样保留，但不再留着从样板开头读到的见证表 |
| 记录既不完整、字段又不合法 | 先遇到哪个报哪个 | 先报不完整 |
| 引用只有标志位、没有距离 | 当成指向自己。多数随后因为别的原因被丢弃；4.2 的 `AnyObject` 约束若是这样写它约束的关联类型，会被误当成对泛型参数本身的约束收下，例如输出一条文件里没有的 `A: AnyObject` | 记录被丢弃，原因写明引用不指向任何地方。上面那条约束因此不再输出，并登记缺了约束 |

### 非目标

- **不改写出端**（`Emission/`、各转写器的写入、`Symbols/`）：那里要写的是 5.x 记录，改用带类型的值要先给 `MachOSwiftSection` 的布局补初始化方法，是另一件更大的事。
- **不改模型的形状**：改了它们，每个转写器都要跟着改，超出「读取端」。
- **不把旧记录放进 `MachOSwiftSection`**：那一层只描述当前布局，下游也依赖它；旧布局只有本模块用。
- **不加 Swift 4.1 的转写器**：只把它要照抄的样板换好。
- **不改手写汇编样本**（`Swift4_2Assembly`、`Swift3Assembly`）：它们是独立写出的旧布局，正好用来检查本案。

## 改动地图

路径省略公共前缀 `Sources/ABI/LegacySwiftMetadata/`；测试省略 `Tests/LegacySwiftMetadataTests/`。

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `UpgradedFileSnapshots/ArchivedUpgradeSnapshotTests.swift` 与它旁边的 `__Snapshots__/`（测试） | 新增 | 125 个旧文件各记一行：副本的 UUID、缺失信息、跳过的记录数；用仓库已有的 SnapshotTesting 与文本比对 | 每一步都要能证明输出没变，以后再改本模块也用得上 | 1 |
| `Package.swift` · `LegacySwiftMetadataTests` | 修改 | 依赖加 `SnapshotTesting`，`exclude` 里加 `UpgradedFileSnapshots/__Snapshots__` | 快照文本不是源码 | 1 |
| `ArchivedSystem.swift`（测试） | 修改 | 加 `forEachMachOFile(_:)`，一次只打开一个文件 | 一个系统有上千个文件，全打开会用光描述符 | 1 |
| `Image/LegacyImageContext.swift` · `LegacyImageContext` | 新增 | `LegacyImage` 的 `ReadingContext`；`LegacyImage.context`、`record(_:at:)`、`withBytes(at:count:_:)` | 让记录照 5.x 的方式读 | 2 |
| `Image/LocatableLayoutWrapper+LegacyImage.swift` | 新增 | 记录的 `address`、`end`、`address(of:)`、`targetAddress(of:in:)`、`target(of:in:)`；context 的 `targetAddress(of:at:)` | 把未滑动地址、越界检查与规则 4 收在一处 | 2 |
| `LegacyImageContextTests.swift`（测试） | 新增 | 总量上限、越界、槽位、只有标志位的引用、写入后重读 | 这些保护以后靠它守住 | 2 |
| `SegmentEndRecordTests.swift`（测试） | 新增 | 比整条记录短的东西落在段末尾：被截断的类描述符、见证表样板、两代的类元数据，以及关联类型路径、ObjC 类对象、3.x 的协议 | 整条读在这里最容易出错 | 3、6 |
| `Swift4_2/Models/Swift4_2TypeContextDescriptorProtocol.swift` | 新增 | 两种类型描述符共用的要求：类型 flags、名字、取元数据函数 | 模型对两种只写一遍；实现各写一行，因为经协议形成的 key path 取不到偏移 | 3 |
| `Swift4_2/Models/Swift4_2ValueTypeDescriptor.swift` | 新增 | 结构体与枚举的描述符；名字、取元数据函数 | 替换 `Swift4_2Layout.ValueTypeDescriptor` | 3 |
| `Swift4_2/Models/Swift4_2ClassDescriptor.swift` | 新增 | 类的描述符；父类引用、边界、方法表位置 | 替换 `Swift4_2Layout.ClassDescriptor` | 3 |
| `Swift4_2/Models/Swift4_2TypeDescriptorFlags.swift` | 移动 | 从 `Swift4_2Layouts.swift` 移来，加 `Sendable`、`Equatable` | 两种描述符共用 | 3 |
| `Swift4_2/Models/Swift4_2VTableDescriptorHeader.swift`、`Swift4_2MethodDescriptor.swift` | 新增 | 方法表的头与每条方法 | 替换 `VTableHeader`、`Method` | 3 |
| `Swift4_2/Models/Swift4_2GenericContextDescriptorHeader.swift`、`Swift4_2TypeGenericContextDescriptorHeader.swift` | 新增 | 泛型签名的两种头；`Swift4_2GenericParameterFlags` 随第一个移来 | 替换 `GenericSignatureHeader`、`TypeGenericSignatureHeader`，名字与 5.x 对应 | 3 |
| `Swift4_2/Models/Swift4_2GenericRequirementDescriptor.swift`、`Swift4_2AssociatedTypeReference.swift` | 新增 | 约束；`parameter` 用专门类型 `Swift4_2GenericRequirementParameter`，`content` 照 5.x 存 `RelativeOffset`；flags 随之移来 | 替换 `GenericRequirement`、`AssociatedTypeReference`，约束内容只在一处解释 | 3 |
| `Swift4_2/Swift4_2Context.swift` | 修改 | 先读 `ContextDescriptor` 认种类，再读具体记录；删掉私有的取名、取父类代码 | 模型只做校验 | 3 |
| `Swift4_2/Swift4_2ContextGraph.swift`、`Swift4_2ContextRewriter.swift` | 修改 | 约束与关联类型路径从记录取 | 同上 | 3 |
| `Swift4_2/Models/Swift4_2ProtocolConformanceDescriptor.swift` | 新增 | 遵循；遵循的类型、追溯声明的模块、条件约束的地址、见证表引用；flags 随之移来 | 替换同名布局 | 4 |
| `Swift4_2/Models/Swift4_2GenericWitnessTable.swift`、`Swift4_2ResilientWitness.swift` | 新增 | 见证表的生成样板与其中每条见证 | 替换同名布局；列表头用现成的 `ResilientWitnessesHeader` | 4 |
| `Swift4_2/Swift4_2Conformance.swift`、`Swift4_2WitnessTableAccessor.swift` | 修改 | 从记录取值 | 模型只做校验 | 4 |
| `Swift4_2/Models/Swift4_2ProtocolDescriptor.swift`、`Swift4_2ProtocolRequirement.swift` | 新增 | 协议与要求；要求的种类与 flags 随之移来 | 替换同名布局 | 5 |
| `Swift4_2/Swift4_2Protocol.swift`、`Swift4_2RequirementSymbols.swift` | 修改 | 先看 flags 是不是 Swift 协议，再整条读 | 地址可能是 ObjC 协议 | 5 |
| `Swift4_2/Swift4_2TypeList.swift` | 修改 | 读 `TypeMetadataRecord`；写入处的大小改用 `TypeMetadataRecord.layoutSize` | 布局与 5.x 相同 | 5 |
| `Swift4_2/Swift4_2DescriptorList.swift` | 修改 | 协议与遵循两种列表的每一条读成 `RelativeIndirectableRawPointer` | 同上 | 5 |
| `Sources/ABI/MachOSwiftSection/…/ProtocolDescriptorFlags.swift` | 修改 | 加 `Equatable`、`Sendable` | 它要放进旧协议的 `Layout` | 5 |
| `Swift4_2/Swift4_2Layouts.swift` · `Swift4_2Layout` | 删除 | 内容已全部移走 | 不再有整数布局 | 5 |
| `Image/LegacyImage+ClassMetadata.swift` | 修改 | `swiftClassMetadata()` 改为 `swiftClassAddresses()`，返回类对象的地址，由用的人读成 `ClassMetadataObjCInterop`；认种类时只读 `AnyClassMetadataObjCInterop` | ObjC 类对象更短 | 6 |
| `Image/RecordedFieldDescriptor.swift` | 修改 | 4.0 起用 `FieldDescriptor`，3.0、3.1 用 `Swift3FieldDescriptor`；给出 `FieldRecord` | 两种头只差一格 | 6 |
| `Swift4_2/Swift4_2ReflectionRecords.swift` | 修改 | 关联类型、捕获、内建类型、字段从现成记录取；`overwriteWithEmptyRecords` 的写入仍用 `RecordFields` | 读写分开 | 6 |
| `Swift3/Models/Swift3FieldDescriptor.swift` | 新增 | 3.0、3.1 的字段描述符头 | 替换 `Swift3Layout.FieldDescriptor` | 6 |
| `Swift3/Models/Swift3TypeMetadataRecord.swift`、`Swift3ProtocolConformanceRecord.swift`、`Swift3TypeReferenceFlags.swift` | 新增 / 移动 | 两种列表条目；类型引用的种类与 flags 共用 | 替换同名布局 | 7 |
| `Swift3/Models/Swift3ValueMetadata.swift`、`Swift3GenericMetadataPattern.swift`、`Swift3ForeignMetadataHeader.swift` | 新增 | 元数据、泛型样板、C 导入类型的头；`privateDataSize` 与元数据种类随之移来 | 替换同名布局 | 7 |
| `Swift3/Models/Swift3NominalTypeDescriptor.swift` | 新增 | 类型描述符；`genericPatternAndKind` 写成 `RelativeDirectPointerIntPair`，代替手写的 `Swift3GenericPatternAndKind`；`Swift3NominalTypeKind`、`Swift3GenericParameterFlags` 随之移来 | 替换同名布局 | 7 |
| `Swift3/Swift3TypeReference.swift`、`Swift3TypeFinder.swift`、`Swift3ConformanceRecord.swift`、`Swift3NominalType.swift`、`Swift3ClassObjects.swift` | 修改 | 从记录取值 | 模型只做校验 | 7 |
| `Swift3/Models/Swift3ProtocolDescriptor.swift` | 新增 | 协议；`Swift3SpecialProtocolFlags` 随之移来 | 替换写在 `Swift3Protocol.swift` 里的布局 | 8 |
| `Swift3/Swift3Protocol.swift`、`Swift3FieldRewriter.swift`、`Swift3AssociatedTypeRecords.swift`、`Swift3SuperclassRecords.swift` | 修改 | 从记录取值；各处写入不动 | 模型只做校验 | 8 |
| `Swift3/Swift3ContextRewriter.swift` | 修改 | 只把记录大小的取法换成 `TypeMetadataRecord.layoutSize` | 不再为一个大小用到 `RecordFields` | 8 |
| `Swift3/Swift3Layouts.swift` · `Swift3Layout` | 删除 | 内容已全部移走 | 不再有整数布局 | 8 |
| `LegacyRecordReadingScanTests.swift`（测试） | 新增 | 源码扫描：`RecordFields` 只许出现在 `Emission/`、它自己的文件与列明的写入处 | 防止读取端写回手算地址 | 9 |
| `Image/RecordFields.swift` | 修改 | 只改注释：写明它是写出端用的 | 用途变了 | 9 |
| `Swift3TypeTests.swift:619`、`ArchivedSwift4_2ConformanceTests.swift`（测试） | 修改 | 改用新的记录类型 | 原布局已删 | 4、7 |
| `Documentations/Internal/Modules/LegacySwiftMetadata.md` 及 `LegacySwiftMetadata/` 下三篇 | 修改 | 组成表、「加一代布局」的第 1 步、读取规则 | 样板换了 | 9 |
| 项目 `CLAUDE.md` 的旧元数据一节 | 修改 | 加一条：旧记录经 `LegacyImageContext` 读，先认种类再整条读，`RecordFields` 只用于写入 | 不写就会照旧样板加代码 | 9 |
| `Documentations/Internal/ProjectEvolutionLog.md`、两份索引 | 修改 | 落地记录 | 项目规定 | 9 |

## 架构图

改了什么：

```text
  LegacySwiftMetadata/
    Image/
      LegacyImage                          checked reads, limit on reads, writes
+     LegacyImageContext : ReadingContext  the same reads, for records
+     LocatableLayoutWrapper+LegacyImage   address, end, targetAddress(of:in:)
~     LegacyImage+ClassMetadata            AnyClassMetadataObjCInterop first
~     RecordedFieldDescriptor              FieldDescriptor | Swift3FieldDescriptor
~     RecordFields                         for writing only
    Swift4_2/
+     Models/                              13 records, one file each
-     Swift4_2Layouts.swift                enum Swift4_2Layout of integers
~     Swift4_2Context, Swift4_2Conformance, Swift4_2Protocol, lists
      Swift4_2MetadataRewriter and the writing half of every rewriter
    Swift3/
+     Models/                              8 records, one file each
-     Swift3Layouts.swift                  enum Swift3Layout of integers
~     Swift3NominalType, Swift3Protocol, Swift3TypeReference, lists
      Swift3MetadataRewriter and the writing half of every rewriter
    Emission/                              unchanged
    Symbols/                               unchanged
```

读一条遵循记录的调用链，改前与改后：

```text
  Swift4_2Conformance.init(at:in:)
-   RecordFields<Swift4_2Layout.ProtocolConformanceDescriptor>(at:)
-   image.uint32(at: fields.address(of: \.flags))
-   Self.conformingType(at: fields.address(of: \.conformingType), kind:in:)
-     image.relativeTarget(at:)
+   image.record(at:)
+     LegacyImageContext.readWrapperElement(at:)
+       LegacyImage.fileOffset(of:count:)          bounds check, whole record
+   descriptor.conformingType(in: image.context)
+     targetAddress(of: \.conformingType, in:)
+       resolvedDirectAddress(from:in:)            MachOSwiftSection
+       LegacyImage.contains(_:)                   bounds check, target
      LegacyImage.pointerSlot(at:)
```

## 界面原型图

无：只改库内部的读取代码，没有界面，命令行的参数与输出也不变。

## 详细设计

### 读取接口

```swift
/// Reads the records of an image that is being rewritten, as the image is now.
///
/// An address, and the `offset` of a record read here, is an unslid virtual
/// address, so a relative reference is added to it as it stands. Every read
/// goes through ``LegacyImage`` and is checked there.
///
/// `@unchecked Sendable`: one rewriter owns the image, and neither leaves it.
struct LegacyImageContext: ReadingContext, @unchecked Sendable {
    typealias Runtime = RuntimeTarget64
    typealias Address = Int

    let image: LegacyImage
}

extension LegacyImage {
    var context: LegacyImageContext { get }

    /// The record at `address`.
    func record<Record: LocatableLayoutWrapper>(_ type: Record.Type = Record.self, at address: UInt64) throws -> Record
}
```

- `readElements`、`readWrapperElements` 经 `recordAddresses(at:count:stride:)`，`readString` 经 `string(at:)`，因此计入总量上限；定长读取不计，与今天相同。
- `bindRebaseResolver` 按地址回答绑定的符号名；一个槽位既绑定又滑动时回答「没有绑定」，与 `pointerSlot(at:)` 一致。它从不回答滑动后的值，让调用处直接读槽位，这样能读到写进去的新内容。
- `addressFromVirtualAddress(0)` 抛错：空指针不能当成地址 0，那里是 Mach-O 头。

### 记录共用的取值方法

```swift
extension LocatableLayoutWrapper {
    /// The unslid address of a record read from a ``LegacyImage``.
    var address: UInt64 { get }

    /// Where what follows the record starts.
    var end: UInt64 { get }

    /// Where the field is, for whoever writes to it.
    func address<Field>(of field: KeyPath<Layout, Field>) -> UInt64

    /// Where the reference in the field leads, or `nil` when it is null.
    func targetAddress<Pointer: RelativePointerProtocol>(of field: KeyPath<Layout, Pointer>, in context: LegacyImageContext) throws -> UInt64?

    /// The record the reference in the field leads to, or `nil` when it is null.
    func target<Record: LocatableLayoutWrapper & Resolvable, Pointer: RelativePointerProtocol>(
        of field: KeyPath<Layout, Pointer>,
        in context: LegacyImageContext
    ) throws -> Record? where Pointer.Pointee == Record?
}

extension LegacyImageContext {
    /// Where the reference `pointer`, read from `address`, leads, or `nil` when
    /// it is null.
    ///
    /// Throws when it leads out of the image, and when it has a flag and no
    /// distance: a null reference has no flag.
    func targetAddress<Pointer: RelativePointerProtocol>(of pointer: Pointer, at address: UInt64) throws -> UInt64?
}
```

最后一个给「一个字里既可能是数又可能是引用」的字段用：记录的方法先按标志位造出指针，再问它指向哪里。

它们是记录方法的内部零件。模型与转写器只调用记录自己的方法，写入处用 `address(of:)`。

### 一种记录的样子

```swift
@ResolvableLocatableLayoutWrapper
struct Swift4_2ProtocolConformanceDescriptor {
    struct Layout: LayoutProtocol {
        let protocolDescriptor: RelativeIndirectableRawPointer
        /// By the kind in the flags: a descriptor, a slot with the address of
        /// one, or a slot with the address of an Objective-C class.
        let conformingType: RelativeDirectRawPointer
        /// By another kind in the flags: the witness table, or a function
        /// returning it.
        let witnessTableOrAccessFunction: RelativeDirectRawPointer
        let flags: Swift4_2ConformanceFlags
    }
}

extension Swift4_2ProtocolConformanceDescriptor {
    /// The type that conforms, by the kind in the flags.
    func conformingType(in context: LegacyImageContext) throws -> Swift4_2Conformance.ConformingType

    /// The module of a retroactive conformance, `nil` for any other.
    func retroactiveContext(in context: LegacyImageContext) throws -> Swift4_2Context.Parent?

    /// Where the requirements of a conditional conformance are. They are read
    /// one by one: the lists of a damaged file may overlap.
    func conditionalRequirementAddresses(in context: LegacyImageContext) throws -> [UInt64]

    /// The witness table or the function returning it, by the kind in the flags.
    func witnessTableOrAccessFunctionAddress(in context: LegacyImageContext) throws -> UInt64?
}
```

模型随之变成：

```swift
init(at address: UInt64, in image: LegacyImage) throws {
    let descriptor: Swift4_2ProtocolConformanceDescriptor = try image.record(at: address)
    self.address = address
    protocolReferenceAddress = descriptor.address(of: \.protocolDescriptor)
    conformingType = try descriptor.conformingType(in: image.context)
    isSynthesizedNonUnique = descriptor.flags.isSynthesizedNonUnique
    retroactiveContext = try descriptor.retroactiveContext(in: image.context)
    conditionalRequirementAddresses = try descriptor.conditionalRequirementAddresses(in: image.context)
    witnesses = Self.witnesses(of: descriptor, in: image)
}
```

- **方法的参数是具体的 `LegacyImageContext`，不是 `some ReadingContext`**：旧记录只会从 `LegacyImage` 读，而对齐、越界、绑定这些检查都要问它。
- **记录自己的方法里取字段写 `layout.flags`**，与 5.x 相同；只写 `flags` 编不过，因为 `LayoutWrapper` 的动态成员查找要有明写的接收者。记录之外照写 `descriptor.flags`，那个文件要 `import MachOKit`。

### 各记录的字段类型与方法

只列类型有讲究的字段；计数与大小仍是整数，标志位一律写成 flag 类型。方法省略 `(in: context)`。

| 记录 | 有讲究的字段 | 方法 |
|---|---|---|
| `Swift4_2ValueTypeDescriptor`、`Swift4_2ClassDescriptor` | `flags: ContextDescriptorFlags`、`parent: RelativeIndirectableRawPointer`、`name: RelativeDirectPointer<String?>`、`accessFunction: RelativeDirectRawPointer`；类的 `superclass: RelativeDirectRawPointer`，`negativeSizeInWordsOrBounds: RelativeOffset`（有 resilient 父类时是引用） | `nameAddress`、`accessFunctionAddress`；类另有 `superclass`、`boundsAddress` |
| `Swift4_2GenericContextDescriptorHeader`、`Swift4_2TypeGenericContextDescriptorHeader` | 后者内嵌前者的 `Layout`，`instantiationCache`、`instantiationPattern` 是 `RelativeDirectRawPointer` | `parameters`、`requirementAddresses` |
| `Swift4_2GenericRequirementDescriptor` | `parameter: Swift4_2GenericRequirementParameter`（序号的两倍，或低位置 1 的引用），`content: RelativeOffset` | `kind`、`associatedTypePathAddress`、`typeNameAddress`、`layoutNumber` |
| `Swift4_2AssociatedTypeReference` | `protocolDescriptor: RelativeIndirectableRawPointer` | `step(at:)`（路径到头的零字答 `nil`） |
| `Swift4_2VTableDescriptorHeader`、`Swift4_2MethodDescriptor` | `implementation: RelativeDirectRawPointer`、`flags: MethodDescriptorFlags` | `methods`、`implementationAddress` |
| `Swift4_2ProtocolDescriptor` | 指针字段是 `UInt64`，取值经 `pointerSlot(at:)`，因为可能是绑定；`requirements: RelativeDirectPointer<Swift4_2ProtocolRequirement?>` | `mangledNameAddress`、`inheritedProtocolSlots`、`requirements`、`associatedTypeNamesAddress` |
| `Swift4_2ProtocolRequirement` | `dispatchThunk`、`defaultImplementation` 是 `RelativeDirectRawPointer` | `dispatchThunkAddress`、`defaultImplementationAddress` |
| `Swift4_2GenericWitnessTable`、`Swift4_2ResilientWitness` | `resilientWitnesses: RelativeDirectPointer<ResilientWitnessesHeader?>`；`requirement: RelativeIndirectRawPointer` | `witnessTableAddress`、`resilientWitnesses`；`dispatchThunkSlot`、`implementationAddress` |
| `Swift3NominalTypeDescriptor` | `name: RelativeDirectPointer<String?>`、`genericPatternAndKind: RelativeDirectPointerIntPair<Swift3GenericMetadataPattern?, Swift3NominalTypeKind>` | `kind`、`nameAddress`、`genericPatternAddress`、`accessFunctionAddress` |
| `Swift3TypeMetadataRecord`、`Swift3ProtocolConformanceRecord` | `type`、`conformingType`、`protocolDescriptor` 都是 `RelativeIndirectableRawPointer`：哪一种引用都可能隔着指针槽位；种类在 `Swift3TypeReferenceFlags` | `type`、`conformingType`、`protocolReference`、`witnessTableAddress` |
| `Swift3ValueMetadata`、`Swift3GenericMetadataPattern`、`Swift3ForeignMetadataHeader` | 8 字节的整数；描述符的位置是「从这里数的距离」，没有对应的指针类型 | `metadataAddress`（样板） |
| `Swift3ProtocolDescriptor` | 与 4.2 相同，没有要求；到 `flags` 为止，后面 8 字节与本模块无关，不列 | `mangledNameAddress`、`inheritedProtocolSlots` |
| `Swift3FieldDescriptor` | `typeName: RelativeDirectPointer<String?>`、`kind: UInt16`（未知的数不能终止进程） | 无，`RecordedFieldDescriptor` 直接取 `typeName` 指向的地址 |

- **名字字段的方法返回地址，不返回字符串**：同一个名字的地址后面还要用来改写引用，读字符串也要计入总量上限，由模型读。
- **`Swift3NominalTypeKind` 占两位、四个值都有定义**，所以 `RelativeDirectPointerIntPair.value` 里的强制解包不会失败；`Swift3GenericPatternAndKind` 与模型里 `case nil` 的报错随之删掉。
- **从文件读出来的枚举一律经可选的原始值**，不把 `enum` 直接放进 `Layout`：坏文件里未知的数值不是合法的 `enum` 值。

### 扫描测试

```swift
/// Only code that writes a record works out where its fields are.
@Suite
struct LegacyRecordReadingScanTests {
    @Test func onlyWritersUseRecordFields() throws
    /// The scan must be able to see a use, and must not invent one.
    @Test func theScanDiscriminates()
}
```

允许的位置写成一张「文件 → 出现次数」的表：`Emission/` 整个目录、`Image/RecordFields.swift`，以及 `Swift4_2ReflectionRecords.swift` 的 `overwriteWithEmptyRecords` 与 `Swift3AssociatedTypeRecords.swift` 的 `emit`、`size` 里的写入。次数只许减少。`Swift4_2TypeList.swift` 与 `Swift3ContextRewriter.swift` 的写入只用到记录的大小，改用 `TypeMetadataRecord.layoutSize`，不必进名单。

## 影响

### 源码兼容性（source compatibility）

`LegacySwiftMetadata` 里改动的类型全是 `internal`，公开接口（`upgradingSwiftMetadata()`、`unrecordedSwiftFacts`、`upgradedSwiftMetadataSource` 等）不动。

`MachOSwiftSection` 的公开类型 `ProtocolDescriptorFlags` 多了 `Equatable` 与 `Sendable`，与那一层其余的 flags 类型一致。下游自己给它写过这两个遵循的，升级后要删掉自己那份；本仓库与 RuntimeViewer 都没有写过。

### 下游影响

没有。本仓库里依赖它的 `SwiftInspection` 及以上各层只用公开接口；RuntimeViewer、MachOKitUI 不用改。转写出的副本逐字节不变，按副本 UUID 建的缓存也不受影响。

## 落地步骤

每步都能单独编译并通过测试。旧系统的归档只有 Ultra 上有，验收都在那台跑，经 `queued-build`。下文的「快照测试」指步骤 1 加的 `ArchivedUpgradeSnapshotTests`，「模块测试」指 `swift test --filter LegacySwiftMetadataTests --skip IntegrationTests`。

1. **把今天的输出记下来** —— 快照测试与它的文本
   - 依赖：无
   - 行为：每个旧系统的每个旧文件各有一行；副本内容变一个字节就失败；没有归档的机器跳过
   - 验收：在没改读取端的提交上录制，再跑一遍 → 退出码 0，共 125 行，UUID 与小实验记下的基线逐行相同；临时改一个字节的写入 → 失败
   - 证据：`swift test --filter ArchivedUpgradeSnapshotTests` → 退出码 0；共 125 行（29 + 39 + 57），UUID、缺失信息、跳过数与基线逐行相同。
     临时把追加数据的填充字节从 0 改成 `0xA5` → 退出码 1，三个系统都失败。
2. **读取接口与共用方法** —— `LegacyImageContext.swift`、`LocatableLayoutWrapper+LegacyImage.swift`、`LegacyImageContextTests.swift`
   - 依赖：步骤 1
   - 行为：记录按今天的内容读出；越界、负数与零填充区的地址抛 `LegacyImageError`；按个数读的计入总量上限；绑定的槽位答出符号名；只有标志位的引用抛 `UnreadableRecordError`
   - 验收：`LegacyImageContextTests` → 退出码 0
   - 证据：`swift test --filter "ArchivedUpgradeSnapshotTests|LegacyImageContextTests"` → 退出码 0，7 项、2 个套件通过
3. **4.2 的上下文、泛型签名与约束** —— 改动地图标 3 的各行
   - 依赖：步骤 2
   - 行为：六种上下文先认种类再整条读；约束的内容只在记录里解释；关联类型路径读到零字为止，最长 64 步；没有 resilient 父类时边界是数，有时是引用
   - 验收：模块测试与快照测试 → 退出码 0；先写两条测试：类描述符在段末尾被截断、路径以零字收在段末尾 → 前者丢弃这一条，后者照常读出
   - 证据：模块测试（含快照测试与 `SegmentEndRecordTests` 两条）→ 退出码 0，293 项、51 个套件通过
4. **4.2 的遵循与见证表** —— 改动地图标 4 的各行
   - 依赖：步骤 3
   - 行为：四种遵循类型、三种见证表引用与今天结果相同；见证读不出时遵循仍保留，并写明原因
   - 验收：模块测试与快照测试 → 退出码 0
   - 证据：与步骤 3 同一次运行 → 退出码 0，293 项、51 个套件通过
5. **4.2 的协议与类型列表，删掉 4.2 的整数布局** —— 改动地图标 5 的各行
   - 依赖：步骤 4
   - 行为：ObjC 协议只读 flags 就放行，落在段末尾的也一样；类型列表里只有标志位的条目仍报告为跳过
   - 验收：模块测试与快照测试 → 退出码 0；`grep -rn "Swift4_2Layout" Sources Tests` → 没有结果
   - 证据：模块测试（含快照测试）→ 退出码 0，294 项、51 个套件通过；`grep` 没有结果

C1. **检查点：4.2 的读取端全部换完** —— 依赖：步骤 3、4、5
   - 验收：`swift-section interface` 读 10.14.3 的 CoreKnowledge 与 `libswiftCore`，与改前的输出比较 → 逐字节相同；`Swift4_2DamagedRecordTests` 全过，改动过的期望文字都在「允许的差异」三种之内
   - 证据：CoreKnowledge（1,964 行）与 `libswiftCore`（15,292 行）用 `cmp` 比较都没有差异；`Swift4_2DamagedRecordTests` 全过，只新增用例，原有的期望一字未改

6. **两代共用的反射记录与类元数据** —— 改动地图标 6 的各行
   - 依赖：步骤 5
   - 行为：ObjC 类对象落在段末尾也认得出；3.0、3.1 的字段描述符没有父类那一格；字段大小不标准的记录仍不算数；损坏处仍从下一个读得通的地方接着读
   - 验收：模块测试与快照测试 → 退出码 0；先写一条测试：40 字节的 ObjC 类对象放在段末尾，作为 Swift 类的父类 → 父类名读得出
   - 证据：与步骤 5 同一次运行 → 退出码 0，294 项、51 个套件通过，含 `SegmentEndRecordTests.objectiveCClassObject`
7. **3.0–4.0 的类型与元数据** —— 改动地图标 7 的各行
   - 依赖：步骤 6
   - 行为：不是泛型的类型没有样板地址；描述符的距离为零时没有描述符；指向数据段之外的元数据仍被拒绝
   - 验收：模块测试与快照测试 → 退出码 0
   - 证据：与步骤 5 同一次运行 → 退出码 0，294 项、51 个套件通过
8. **3.0–4.0 的协议、字段与关联类型，删掉 3.x 的整数布局** —— 改动地图标 8 的各行
   - 依赖：步骤 7
   - 行为：继承 `AnyObject` 的协议仍认成只限于类；捕获记录仍在损坏处截断；3.x 的父类记录照旧认得出
   - 验收：模块测试与快照测试 → 退出码 0；`grep -rn "Swift3Layout" Sources Tests` → 没有结果
   - 证据：模块测试（含快照测试）→ 退出码 0，296 项、52 个套件通过；`grep` 没有结果

C2. **检查点：3.0–4.0 的读取端全部换完** —— 依赖：步骤 6、7、8
   - 验收：`swift-section interface` 读 10.12.6 与 10.13.6 的 `libswiftCore`，与改前的输出比较 → 逐字节相同；三个系统全部转写一遍的用时与改前相差不超过一成
   - 证据：`cmp` 比较 10.12.6（7,438 行）与 10.13.6（12,288 行）都没有差异；改前改后交替各跑 5 轮，最快一次分别是 0.866 → 0.858 秒、1.838 → 1.839 秒、0.340 → 0.351 秒（10.12.6、10.13.6、10.14.3），差别最大的一个慢 3%

9. **扫描测试与文档** —— 改动地图标 9 的各行
   - 依赖：步骤 8
   - 行为：读取端出现 `RecordFields` 就失败，并指出文件与行号；扫描认得出一处使用，也不会无中生有
   - 验收：扫描测试 → 退出码 0；临时在 `Swift3Protocol.swift` 加一处 `RecordFields` → 失败；模块文档「加一代布局」里提到的文件都存在
   - 证据：扫描测试随步骤 8 的同一次运行通过；加一处后退出码 1，报 `Swift3/Swift3Protocol.swift uses RecordFields on the lines [196]`，还原后工作区干净；文档提到的文件逐个核对过

C3. **检查点：可以合进 `next`** —— 依赖：全部步骤
   - 验收：`swift test --skip IntegrationTests` 整套 → 退出码 0；项目规定的渲染对照（`Scripts/run-rendering-ab-verification.py`，改前对改后）→ 今天的系统框架输出逐字节相同
   - 证据：整套测试 → 退出码 0，3,622 项、586 个套件全部通过；渲染对照 → 退出码 0，`RESULT: all 96 pairs byte-identical.`

## 实测结果

都在 Ultra 上测，最终代码与改前的 `next` 相比：

- **旧系统的文件**：10.12.6、10.13.6、10.14.3 共 125 个，转写出的副本逐字节相同，缺失信息与跳过的记录也相同。其中 10.14.3 的 CoreKnowledge 与三个系统各自的 `libswiftCore`，用改前改后两个 release 版各跑一遍 `interface` 与 `dump`，8 份输出逐字节相同。
- **今天的系统框架**：渲染对照 96 对逐字节相同，覆盖 macOS 15.5 与 26.6 的归档 cache、iOS 15.5 到 26.5 的五个模拟器 runtime，以及当前系统已加载的镜像。iOS 27.0 与 27.2 的 runtime 里没有单独的框架文件，没有比。
- **用时**（步骤 9 时量的，之后的改动只涉及坏文件）：三个系统全部转写一遍，0.866 → 0.858 秒、1.838 → 1.839 秒、0.340 → 0.351 秒，最多慢 3%。
- **测试**：本模块从 283 项增加到 303 项；整套 3,622 项全部通过。

## 后续项

- **写出端也改用带类型的值**：要先给 `MachOSwiftSection` 的布局补初始化方法；等读取端落地、看过效果再定。
- **Swift 4.1 的转写器**：照本案的样板写即可，仍要先能把镜像从 iOS 11.3–11.4 的 cache 里解成单个文件。
- **5.x 的关联类型记录坏掉时，进程会终止**：个数与大小都极大时，`AssociatedTypeDescriptor.actualSize` 的乘法溢出，`MachOFile+Swift.swift` 与 `MachOImage+Swift.swift` 走列表时直接用它。这是 `MachOSwiftSection` 原有的问题，与旧元数据无关；本模块先看大小对不对、再算总大小，不受影响。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2027-01-02 | Created as Draft | 模块的读法与 `MachOSwiftSection` 不一致，难读也难照着扩展，改成同一种写法 |
| 2027-01-02 | 范围只含读取端 | 否了「写出端一起改」（要先给 5.x 布局补初始化方法，改动面大得多）与「只拆文件、改名」（手算地址还在） |
| 2027-01-02 | 可选工序：用了带验收、独立方案对比、做小实验 | 步骤多，又要证明输出逐字节不变 |
| 2027-01-02 | 独立方案对比：差异 10 处，问用户 4 处、查证吸收 5 处、转小实验 1 处 | 吸收的是：ObjC 类对象不能整条读成 Swift 类元数据、只有标志位的引用判空不同、包装值不跨写入保存、总量上限的计数范围不变、名字不用 `MangledName.resolve` |
| 2027-01-02 | 指针写出具体类型 | 否了「一律用不带类型的指针」：实现更简单，但看字段仍不知道指向什么 |
| 2027-01-02 | 模型不改形状 | 否了「模型直接持有描述符」：更像 5.x，但每个转写器都要跟着改 |
| 2027-01-02 | 坏文件允许列明的差异 | 否了「原因一字不差」：要为整条读另加特例；仍要求丢弃的是同一条记录 |
| 2027-01-02 | 引用由记录自己的方法解释 | 否了「通用助手加字段路径」作为对外写法：改动少，但解释仍散在模型里；助手只作方法的内部零件 |
| 2027-01-02 | 4.2 与 3.0–4.0 一次做完再合进 `next` | 否了「先合 4.2」：两种写法会在 `next` 上并存 |
| 2027-01-02 | 用仓库里的快照证明输出不变 | 小实验用的是一次性工具；留成测试，以后改本模块也能直接用 |
| 2027-01-02 | Accepted，开始实现 | 用户批准；可选工序：用了带验收，没用每步交给 subagent（改法相同、文件不多），没有能同时做的步骤 |
| 2027-01-02 | 快照用仓库已有的 SnapshotTesting | 否了自己写文本比对：录制、比对、报差异都是现成的，别的快照也这样做 |
| 2027-01-02 | 类对象的列表给地址，不给读好的记录 | 列表里先丢掉读不完整的类，3.x 就没有地方报告它被跳过；给地址，由用的人读并报告 |
| 2027-01-02 | `ProtocolDescriptorFlags` 补 `Equatable`、`Sendable` | 它要放进旧协议的 `Layout`；5.x 的其余 flags 类型都已经有 |
| 2027-01-02 | 3.x 的类型引用用 `RelativeIndirectableRawPointer` | 原计划的 `RelativeDirectRawPointer` 认不出间接位，而每一种引用都可能带它 |
| 2027-01-02 | 读 3.x 的元数据先只读种类 | 没有描述符的元数据可能只有种类一个字；所以也要先认种类再整条读 |
| 2027-01-02 | 先判断记录里的个数与大小合不合理，再算整条有多大 | 自审发现：两个数都极大时乘法溢出，进程终止；改之前不会 |
| 2027-01-02 | 两代的 Swift 类元数据都只取用得到的字段，不整条读 | 自审发现：元数据在描述符之后被截断时会被悄悄跳过，留下指向旧描述符的指针；改之前不会 |
| 2027-01-02 | 没写明约束对象的 `AnyObject` 约束改为丢弃并登记 | 自审发现它是「丢弃的是同一条记录」的例外，用户定为保留新行为；否了「加特例照旧收下」：输出里会留着一条文件里没有的约束 |
| 2027-01-02 | 3.x 协议的包装到 `flags` 为止 | 自审发现：整条读会因为用不到的 8 字节缺失而丢掉整个协议 |
| 2027-01-02 | 实现完成，待用户看过后收尾 | 整套测试与渲染对照都通过；实现说明已并入模块文档，不另写；没有新术语 |
