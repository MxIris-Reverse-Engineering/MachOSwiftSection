# `LegacyImage`

> 类型参考文档（type reference），属于 [LegacySwiftMetadata 模块](../LegacySwiftMetadata.md)，随代码维护。读者：维护者。
> 文件：`Sources/ABI/LegacySwiftMetadata/Image/`（`LegacyImage.swift`、`LegacyImage+References.swift`、`LegacyImage+ClassMetadata.swift`、`LegacyImage+Opening.swift`、`LegacyImageError.swift`、`LegacyImageContext.swift`、`LocatableLayoutWrapper+LegacyImage.swift`、`RecordedFieldDescriptor.swift`、`RecordFields.swift`）；配套 `LegacyDependencyProvider.swift` 与 `Symbols/`（`SymbolTableRewriter.swift`、`SymbolList.swift`、`ExportTrie.swift`）。

## 它是什么

一个 Mach-O 文件（fat 文件的一个 slice）在内存里的副本，转写器在上面按地址读、改、追加，最后把它打开成一个新的 `MachOFile`。两代转写共用它，它不认识任何一代的记录。地址一律是未滑动的虚拟地址 `UInt64`。

一个转写器独占一个 `LegacyImage`，不跨线程共享。

## 边界检查

读的是可能损坏的文件，所以：

- **越界抛 `LegacyImageError`，绝不 trap。** 交回的每个地址——引用的目标、指针、追加的记录——都落在某个段里、并且低于 `highestAddress`，给它加上记录自己的小偏移不会溢出。
- **成片的记录用 `recordAddresses(at:count:stride:)`**，个数和跨度都来自文件，乘积也要校验。
- **长度由文件说了算的读取有累计上限**，是文件大小的 2 倍：列表、字符串、字节串、mangled name 都计入，超过之后每次这样的读取都抛 `.tooMuchRead`。坏文件可以让成千上万个列表共用同一段字节，几 KB 的文件就能读出几 GB。整个 section 的列表和自己追加的数据不计。因此同一份数据要反复用时，读一次存下来，不要反复读。

## 读一条记录

记录不用逐个字段算地址，经 `image.context`（`LegacyImageContext`，遵循 `ReadingContext`）整条读成包装类型：

- **`image.record(at:)`** 读一条；每个字节都要在文件里，少一个就抛 `LegacyImageError`，报的是记录开头的地址。
- **`record.address(of:)`** 给出字段的地址，写入要用它。
- **`record.targetAddress(of:in:)`** 跟着相对引用走：全零答 `nil`，出界抛 `.outOfBounds`，只有标志位、没有距离抛 `UnreadableRecordError`。间接引用答的是槽位的地址，再用 `pointerSlot(at:)` 看里面是地址、绑定的符号还是空。
- **`record.pointerTargetAddress(of:in:)`** 对 8 字节的绝对指针做同样的事；绑定到别的镜像的符号也答 `nil`。
- **`Record.value(of:inRecordAt:in:)`** 只读一个字段，给还不知道种类的地址用。

上限怎么算与上一节相同：按个数读的（`readElements`、`readWrapperElements`、`readString`）计入，一条一条读的不计。`LegacyImageContext` 的地址就是未滑动的虚拟地址；绑定按地址查，rebase 一律答没有，因为文件里的指针存的已经是地址。

`readingRecord(at:of:_:)` 把读列表时的错误变成 `SwiftMetadataUpgradeError.malformedRecord`；单条记录的错误由 `SkippedRecordList.reading(section:address:_:)` 接住，只丢那一条。

## 追加的数据放在哪

放在 `__LINKEDIT` 的末尾：它是最后一个段，只要改大它的 `filesize` 与 `vmsize`，不需要新的 load command，文件里已有的东西也都不动。上限是 `largestAppendedSize`（256 MB）。

**起点要避开零填充区的地址。** dylib 的 `__TEXT` 在 0 时，`__LINKEDIT` 在文件里的偏移，数值上正好等于 `__DATA` 零填充区（没有初值的变量）的地址。MachOKitExtensions 把偏移换算成地址时会当它是那些变量（正常文件里没有东西指进 `__LINKEDIT`，所以平时不出事），追加记录里的相对引用就会全部从错的地方算起。`appendedFileOffset(after:segments:)` 遇到这种重叠就把起点往后挪。所以追加数据只能经 `allocate` 与 `append`，不要自己拼地址。

## section

- **旧列表就地改名**：`renameSection(_:to:)` 只改名，`moveSection(_:to:size:alignment:)` 让 section 头指到新列表。
- **旧文件里没有对应 section 的列表借用别的 section 头**：3.0–4.0 没有协议列表，而 load command 后面不保证有空位再加一个。`placeSection(_:insteadOf:at:size:)` 先用旧名字的，没有就依次借 `__unwind_info`、`__eh_frame`、`__gcc_except_tab`：它们只跟栈展开有关，读元数据的人用不到，有代码的镜像基本都有。三个都没有时，协议不进列表，但遵循仍指得到它们，逐条登记。

## 打开成新文件

`makeMachOFile()` 是对镜像做的最后一件事。结果只在内存里，不写磁盘：`url` 是 `nil`，`imagePath` 与原文件相同。

**UUID 由转写后的内容派生。** 按镜像的缓存用安装路径加 `LC_UUID` 认文件，沿用原 UUID，副本就会拿到原文件的符号索引。也不能只由原 UUID 派生：给了不同的依赖镜像，能补出的内容就不同，两份副本不能共用缓存。没有 `LC_UUID` 的文件会补一条；load command 后面没有空位时抛 `.noRoomForUUID`。

原文件的 URL、UUID、布局代次、没有记录的信息与丢弃的记录都在 `UpgradedSwiftMetadataSource` 里，挂在 MachOKit 的 `fileHandleIdentity` 上，同一次打开得到的所有 `MachOFile` 实例都查得到。要给人看路径或 UUID 时用它，不要用副本自己的：`InterfaceHeaderInfo` 与 `RelationshipGraphLoader.imagePath(of:)` 就是这样取的。

## 依赖镜像

4.2 的约束提到别的镜像的关联类型时，记录里只有「第几条要求」，名字要到声明它的协议那里读。`InstalledLegacyDependencies` 按安装路径打开那个镜像：

1. 先看调用方点名的搜索路径（`--dependency-search-path`）。
2. 再按**原文件**所在位置推断系统根目录：文件在 `<根>/usr/lib/libExample.dylib`、安装名是 `/usr/lib/libExample.dylib`，依赖就到 `<根>` 下找。经框架顶层的符号链接打开、按给的路径推不出来时，解开链接再推一次。Mac Catalyst 的文件先找 `/System/iOSSupport`，再找系统自己的。

依赖只读，按它自己的旧布局读，不转写；已经是 5.x 布局的不交出去，dyld shared cache 也跳过。找不到就丢掉那条约束并登记。3.0–4.0 的转写不需要别的镜像。

## 符号表与导出表

描述符搬了家，按地址找符号就要能落在新记录上。`SymbolTableRewriter` 把两张表各读一次，在内存里改，最后 `write()` 追加改过的表、改 load command 里的位置：

- `move(_:)`：描述符的符号跟到新地址。搬走的符号没有 section 可属，写成 `N_ABS`。
- `add(_:)`：新增符号，4.2 的协议要求用它补名字。
- `rename(definitionsWithPrefix:to:)`：换名字，3.0–4.0 的符号与 4.2 里读不出的名字用它。只改本镜像定义的，导入、re-export 与调试条目不动。

符号的下标不变，所以 `LC_DYSYMTAB` 不用改；新增的排在末尾。导出状态与原文件一致，新增符号的导出状态取自它依据的那个符号。某张表读不了就原样保留并登记（`section` 写 `LC_SYMTAB` 或 `LC_DYLD_INFO`）：没有名字的记录仍然值得读。

`write()` 之前，按地址查到的还是旧地址上的旧名字，所以要用符号推断信息的步骤都必须排在 `move` 与 `rename` 之前拿到结果。

## 测试

| 套件（`Tests/LegacySwiftMetadataTests/`） | 钉住什么 |
|---|---|
| `LegacyImageTests` | 读写、引用的标志位、追加的对齐、累计读取上限、越界 |
| `LegacyImageContextTests` | 经包装类型读出的内容、越界与极大的地址、累计上限、槽位、只有标志位的引用 |
| `SegmentEndRecordTests` | 比整条记录短的东西落在段末尾时照样认得出 |
| `UpgradingSwiftMetadataTests` | UUID 派生与补写、来源信息、只在内存里、fat 文件只转写要的那个 slice |
| `SymbolTableRewriterTests`、`ExportTrieTests` | 搬家、下标不变、坏表原样保留、几千个符号共用一个兆字节长的名字只读一次 |
| `InstalledLegacyDependencyTests` | 系统根目录的推断、符号链接、Mac Catalyst、点名的搜索路径 |
