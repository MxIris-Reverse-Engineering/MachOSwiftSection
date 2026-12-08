# `ABIRecordWalker`

> 类型参考文档（type reference），属于 [测试支持模块](../TestSupport.md)，随代码维护。读者：维护者。
> 文件：`Sources/TestSupport/SwiftSectionFixtureSupport/ABIRecordWalk/`（`ABIRecordWalker.swift`、`ABIRecord.swift`、`ABIRecordBuilder.swift`、`ABIRecordRenderer.swift`、`FixturePosition.swift`、`FixturePositionSymbolizer.swift`、`ABIModelSnapshotStore.swift`、`Describers/`、`Families/`）与 `Sources/TestSupport/SwiftSectionFixtureSupport/Coverage/`。

## 它是什么

`ABIRecordWalker<MachO>` 是 ABI 覆盖层的核心：经一个读取器，把 SwiftFixture 里 ABI 层（`MachOSwiftSection`）读得到的**每一条记录**读成 `ABIRecord`，每个公开成员一个字段。`ABIModelSnapshotTests` 对文件和加载进进程的镜像各遍历一次，要求渲染出的文本逐字相同，再与检入的快照比对；`ABIModelCoverageTests` 读遍历器的源码，确认 `Sources/ABI/MachOSwiftSection/Models/` 的每个公开成员都有人读。

这一套在 2026-12 取代了「每个模型类型一个基线生成器加一个套件」的四支柱方案：旧基线把位置写成固定数字，换编译器就整片变红，三件套约 3.2 万行，加一个公开方法要走六步（提案 [0117](../../../Evolutions/0117-fixture-walk-snapshots.md)）。

## 用法与生命周期

`ABIModelSnapshotTests.family(_:)` 就是全部用法：

```swift
let fileWalker = ABIRecordWalker(machO: machOFile)
let fileRecords = fileWalker.walk(family)
let imageRecords = ABIRecordWalker(machO: machOImage).walk(family)

let symbolizer = try FixturePositionSymbolizer(
    machOFile: machOFile,
    recordStarts: fileWalker.recordStarts
)
let renderer = ABIRecordRenderer(symbolizer: symbolizer)
#expect(renderer.render(fileRecords) == renderer.render(imageRecords))
// then ABIModelSnapshotStore.check(_:family:) against the checked-in text
```

遍历器是值类型，每遍历一次建一个；它边走边把「没有自己符号的段里每条记录从哪开始」记进一个共享的 `ABIRecordStartCollector`，遍历完交给符号化器。

### 加一个公开成员

1. 在 `Models/` 里加成员。
2. 在它类型的 `describe(_:)`（`Describers/` 下）里读它，**直接在 describer 的参数上读**（`descriptor.newMember(in: context)`）。位置用 `record.position`，flag 字用 `record.bits`，枚举用 `record.described`；不要输出裸的相对偏移或地址。
3. `SNAPSHOT_TESTING_RECORD=all swift test --filter ABIModelSnapshotTests --skip IntegrationTests`，review 快照 diff，再不带变量跑一遍。

## 记录族：`Families/`

`ABIRecordFamily` 的每个 case 一个快照文件，各从 `machO.swift` 的一个全镜像列表出发：`contextDescriptors`、`protocols`、`protocolConformances`、`associatedTypes`、`builtinTypes`、`fieldDescriptors`、`captureDescriptors`、`multiPayloadEnums`、`accessibleFunctions`。另有两族：

- **`symbolNamedRecords`**：没有 section 列出、只能经符号找到的记录，即 `…MV` 属性描述符与 `…Tu` async 函数指针。多个符号可能指向同一条记录（一个类型所有平凡的属性描述符共用一个字），所以每条只读一次，附带指向它的符号数。
- **`runtimeMetadata`**：fixture 里每个非泛型 struct、enum、class 经 metadata accessor 拿到的运行时 metadata。只有加载的镜像能调 accessor，文件上这一族是空的，所以 `readableFromEveryReader` 不含它；`ABIModelSnapshotTests.runtimeMetadata()` 改为在镜像上遍历两次、要求相同。它读的是宿主的 Swift 运行时，只在快照旁 `runtimeMetadata.host-macos.txt` 记下的 macOS 大小版本上与快照比对。

一个从多个族都能到达的记录（generic context、mangled name）只在它所属的记录里描述。列表本身读失败时，整族变成一条 `failure` 记录，而不是空族。

## 描述函数：`Describers/`

每个 ABI 模型类型一个 `describe(_:)`，文件大致按 `Models/` 的子目录分。函数体用 `makeRecord(_:at:)` 和 `ABIRecordBuilder` 一个成员一个字段地读：

| 构建方法 | 渲染成 | 用于 |
|---|---|---|
| `position` | 符号加偏移 | 镜像里的位置 |
| `value` | 十进制、布尔、文本、列表、嵌套记录 | 计数、大小、下标、名字 |
| `bits` | 十六进制 | flag 字和其他按位有意义的原始值 |
| `described` | `String(describing:)` | 枚举等描述稳定的值；不要用在带裸相对偏移的 struct 上 |
| `layout` | `layout.<字段>` 每个标量一行 | 经 `Mirror` 读布局 struct；相对指针与绝对指针字段跳过 |
| `child` / `children` | 缩进的子记录 | 记录持有的记录，保持顺序 |

**成员抛错不中断遍历**：每个读取都包在闭包里，抛错就记成 `<error: …>`，记录的其余字段照读。所以「某个读法开始抛错」表现为快照差异，而不是整族失败。

**指向别的镜像的引用**（`ABIRecordWalker+References.swift`）：文件把 dyld 要 bind 的指针解析成符号名，加载的镜像没有 bind 信息、会顺着指针走进另一个镜像的内存。`referenceValue(_:position:)` 和 `positionOrSymbolInAnotherImage(_:)` 让两边都写成 `symbol <名字>`，两种读取器才能逐字相同，同时也检查了指针确实指向 bind 说的地方。

## 位置的写法：`FixturePosition` 与 `FixturePositionSymbolizer`

快照里不出现裸的十六进制位置。符号化器把一个位置写成：

- 包含它的记录的符号加偏移：`$s12SwiftFixture7StructsO10StructTestVMn + 0x1c`（Swift 符号优先，`ltmp…`、`l_…` 这类汇编局部标签不用）；
- 段里的记录没有自己的符号时（`__swift5_capture`、`__swift5_types` 等），写成 `段名[第几条] + 偏移`，记录起点来自遍历器的 `recordStarts`；
- 两者都没有时写 `段名 + 偏移`，段外写 `outside sections 0x…`，零写 `none`。

这样换编译器、往 fixture 里加类型，只影响真正变了的记录。符号化器假设 fixture 是一个每个段在文件里与内存里偏移相同的 dylib，初始化时会检查。

## 渲染与快照：`ABIRecordRenderer`、`ABIModelSnapshotStore`

渲染器把顶层记录按标题排序，文本不依赖 section 里的顺序；子记录和列表保持原顺序，那是它们含义的一部分。

快照在 `Tests/MachOSwiftSectionTests/ABIModelSnapshots/__Snapshots__/ABIModelSnapshotTests/<族>.txt`，在基准工具链上录（`ABIModelSnapshotStore.baseCompilerVersion`，现为 `6.4`，即 Xcode 27.2）。`check(_:family:)` 的规则：

- 另一个工具链编出不同元数据时，只把那几条记录写进 `<族>.swift-<主>.<次>.txt`；比对前按标题替换基准里的同名记录，正文只有 `  <absent>` 表示这个工具链上没有这条。
- `SNAPSHOT_TESTING_RECORD=all`：在基准工具链上重写基准，在别的工具链上只写差异的覆盖文件；不设时只补录缺失的基准，非基准工具链上缺基准直接算失败。
- 对不上时，读到的文本留在 `<族>.swift-<版本>.actual.txt`（不进 git），CI 把它作为产物上传；对上了就删掉。

快照比对是自己实现的，因为工具链覆盖要按记录替换，swift-snapshot-testing 只能整文件比；只沿用了它的环境变量。

## 覆盖检查：`Coverage/`

`ABIModelCoverageTests` 用三个来源算覆盖：

- **期望**：`PublicMemberScanner` 用 SwiftSyntax 扫 `Models/`，收集 `public` / `open` 的 `func`、`var`、`init`、`subscript`，键是 `MethodKey`（类型名加成员基名，同名重载算一个）。跳过 `@_spi`、名为 `Layout` 的嵌套类型、`init(layout:offset:)`；`@ResolvableLocatableLayoutWrapper` 生成的 `layout` / `offset` 按原样补回。
- **遍历器读到的**：`WalkerCoverageScanner` 读 `ABIRecordWalk/` 的源码，在每个名字以 `describe` 开头、第一个参数类型为 `T` 的函数体里，收集参数上的 `value.member`（链式的只算第一段）、静态的 `T.member`、`T(label:)` 初始化器和 `value[label:]` 下标。
- **手写套件声明的**：`HandWrittenCoverageScanner` 只扫 `Tests/MachOSwiftSectionTests/`，找遵循 `HandWrittenCoverage` 的套件，读它字面量写的 `testedTypeName` 与 `coveredMemberNames`，并核对每个声明的成员确实在套件体里以 `.member` 读过。

期望减去白名单、减去前两者必须为空。另外三项检查：白名单里已被覆盖的条目必须删掉（`needsFixtureExtension` 除外，fixture 长出那种记录之前遍历器读不到东西）；手写声明里的成员名必须在 `Models/` 里真实存在（遍历器读不存在的成员编译就失败，声明只是字符串）；声明了却没读的成员要报出来。

白名单是 `Tests/MachOSwiftSectionTests/Fixtures/CoverageAllowlistEntries.swift`，每条带类型化的 `SentinelReason`：`runtimeOnly`（运行时才分配、fixture 里不会有）、`needsFixtureExtension`（fixture 缺样本）、`pureDataUtility`（纯原始值枚举、标记协议之类）。另有沿用下来的 `legacyExempt`，记扫描器的盲区（例如 `@MemberwiseInit` 合成的初始化器）。

## 契约与陷阱

- **在 describer 的参数本身上读成员**，不要先赋给局部变量：扫描器只认参数，经别名读到的不算覆盖（`WalkerCoverageScannerTests.aMemberReadThroughALocalAliasIsNotCovered`）。
- **不要往记录里写裸地址或相对偏移**：位置一律经 `position`，否则换工具链就整片变红，这正是旧基线的毛病。
- **运行时 metadata 只写 fixture 决定的东西**：kind、flag、大小、字段偏移、指针指向哪里（fixture 里的位置，或 `"outside the fixture image"`）；地址每次运行都变，绝不写。两次遍历要求相同就是在挡这个。
- **`HandWrittenCoverage` 的两个静态属性要写成字面量**，扫描器读源码，不运行代码；套件必须放在 `Tests/MachOSwiftSectionTests/` 下才会被扫到。
- **快照表达不了的关系不进遍历器**：记录的大小、实现地址等于实现偏移、从合成的原始值解码 flag，放 `Tests/MachOSwiftSectionTests/Semantics/`。
- **录完必须人工 review diff**，再不带 `SNAPSHOT_TESTING_RECORD` 跑一遍。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `ABIModelSnapshotTests`（MachOSwiftSectionTests） | 每族文件与镜像读法逐字相同并与快照一致；运行时 metadata 两次遍历相同 |
| `ABIModelCoverageTests`（MachOSwiftSectionTests） | 公开成员全部有覆盖；白名单无陈旧条目；手写声明的成员存在且被读 |
| `ABIRecordWalkSupportTests`（MachOSwiftSectionTests） | 抛错成员记成失败且遍历继续；布局按标量字段、flag 字用十六进制；工具链覆盖只替换点名的记录；非基准工具链只录差异；对不上时留下 `.actual.txt` |
| `FixturePositionSymbolizerTests`（MachOSwiftSectionTests） | 有符号的记录写成符号、尾随记录写成所属符号加偏移、无符号段写成下标、零写成 `none` |
| `PublicMemberScannerTests`、`WalkerCoverageScannerTests`（SwiftSectionTestingSupportTests） | 两个扫描器各自的收与不收 |

## 相关文档

- [TestSupport.md](../TestSupport.md)：所属模块的总结。
- [FixtureTestingAndContinuousIntegration.md](../../FixtureTestingAndContinuousIntegration.md)「ABI 覆盖层：遍历快照」：设计与工具链覆盖的来历。
- 提案 [0117-fixture-walk-snapshots](../../../Evolutions/0117-fixture-walk-snapshots.md)、[0100-fixture-suite-macro](../../../Evolutions/0100-fixture-suite-macro.md)（被它取代的 `@FixtureSuite` 宏）。
- [SelfContainedABILayer.md](../../SelfContainedABILayer.md)：被遍历的 ABI 层的边界。
