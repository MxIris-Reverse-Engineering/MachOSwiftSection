# `MachOSource`

> 类型参考文档（type reference），属于 [SwiftSectionKit 模块](../SwiftSectionKit.md)，随代码维护。读者：维护者。
> 文件：`Sources/Commands/SwiftSectionKit/Inputs/MachOSource.swift`（含 `DyldSharedCacheImage` / `MachOSourceError`）、`Inputs/Architecture.swift`、`Inputs/SnapshotSource.swift`（含 `SnapshotSourceError` / `BinaryLoadingOptions`）；命令行一侧的 `Sources/Executables/swift-section/Models/CommandLineSupport.swift`（`makeMachOSource(…)`）与 `Models/SwiftSectionCommandError.swift`。

## 它是什么

`MachOSource` 是全部读单个镜像的请求共用的**唯一加载器**（原 CLI 的 `MachOFile.load`）：`dump`、`interface`、`objc dump`、`objc interface`，以及 `snapshot` / `diff` / `evolution` 的二进制输入都经它加载，胖二进制的处理与 cache 镜像的查找因此不会在请求之间走样。这一篇也讲另一种输入：`snapshot` / `diff` / `evolution` 的 `SnapshotSource`。

## 三种来源

```swift
public enum MachOSource {
    case file(path: String, architecture: Architecture?)
    case dyldSharedCache(cachePath: String, image: DyldSharedCacheImage)
    case systemDyldSharedCache(image: DyldSharedCacheImage)
}

let machOFile = try MachOSource.systemDyldSharedCache(image: .name("SwiftUICore")).load()
```

- **文件**：瘦二进制忽略 `architecture`；胖二进制必须给，不给抛 `fatBinaryRequiresArchitecture` 并列出有哪些切片，给了但没有对应切片抛 `architectureNotFound`。它从不默默挑一个切片。
- **指定 cache 文件里的镜像**、**宿主 cache 里的镜像**：镜像按名字（`.name("SwiftUICore")`）或 install path（`.path("/usr/lib/libobjc.A.dylib")`）找，找不到抛 `dyldSharedCacheImageNotFound`。cache 一律经 `FullDyldCache` 读，它会映射子 cache；只读主 cache 文件的 `DyldCache` 会把落在子 cache 里的镜像读出界（提案 [0036](../../../Evolutions/0036-objc-subcommands.md) 的动机之一）。宿主 cache 取 `FullDyldCache.cachedHost`，读不到（macOS 11 之前）抛 `systemDyldSharedCacheUnavailable`。

`MachOSourceError` 的措辞是中性的、不提 flag；命令行的 `CommandLineErrorTranslation` 把四种错误译回 `SwiftSectionCommandError` 的历史文案（`--architecture (-a)`、`--uses-system-dyld-shared-cache` 等）。

## Swift 5.0 之前的布局

macOS 10.14.3 及更早的框架，Swift 元数据在旧布局里，直接读会得到 0 个类型。`Inputs/MachOSource+LegacySwiftMetadata.swift` 在 `load()` 之上加了两个入口（都是模块内部的），对应两种请求：

- **没有 Swift 就没有答案的请求**（`dump`、`interface`、`snapshot`、`diff`、`evolution`）用 `loadForSwift(dependencySearchPaths:reportingTo:)`：旧布局换成内存里转写过的副本，不能转写的抛 `UnreadableSwiftMetadataError`，它带着输入的路径和原因（`SwiftMetadataUpgradeError`），输入有几个时看得出是哪一个。
- **还能从 Objective-C 一侧回答的请求**（`members`、`hierarchy`、`relationships`）用 `MachOFile.upgradingSwiftMetadataIfSupported(…)`：不能转写时给一条 `… is read without its Swift side: …` 警告，照原文件继续。搜整个 cache 时不逐个镜像报，结束时按原因各归并成一条，这些镜像计入「没读全」。
- `objc` 的请求与 `load()` 本身不变，旧文件原样读。

转写了就在进度里说一句 `<路径> has Swift metadata in the layout of Swift 4.2; reading a copy rewritten in the current one`，丢弃的记录逐条警告，超过 20 条只给总数。5.x 的文件不多说任何话。

- **路径与 UUID 报原文件的**：副本没有 `url`，UUID 是派生的。`InterfaceHeaderInfo(input:environment:explainsAccessLevels:)` 与 `RelationshipGraphLoader.imagePath(of:)` 都取 `upgradedSwiftMetadataSource` 里的。
- **依赖搜索路径有两个用途**：`dump`、`interface`、`snapshot`、`hierarchy` 把 `--dependency-search-path` 也交给转写，4.2 的约束提到别的镜像的关联类型时要去那里读名字。`diff` 与 `evolution` 没有这个选项，只按文件所在位置推断系统根目录，所以旧框架要留在它的系统目录结构里，单独拷出来会丢掉这类约束并给出警告。

转写本身见 [LegacySwiftMetadata](../LegacySwiftMetadata.md)。

## 写不进 `MachOSource` 的 flag 组合留在包装层

原 CLI 的 `SwiftSectionCommandError` 里有三种 flag 组合在 `MachOSource` 上根本写不出来：缺文件路径、`-n` 与 `-p` 同时给、`--dyld-shared-cache` 缺镜像名。它们留在包装层，由 `makeMachOSource(…)` 在调用库之前抛出，文案不变；Swift 与 ObjC 两组选项共用这个函数。原来的 `failedFetchFromSystemDyldSharedCache` 从来没被抛过，拆分时已删除。

## `SnapshotSource`

`SnapshotSource.path` 是 `snapshot` / `diff` / `evolution` 的输入：snapshot 文档（JSON）或二进制，按文件第一个非空白字节区分（`{` 即文档，Mach-O、胖文件、cache 文件都以二进制 magic 开头）。

- annotated interface 只能吃二进制：它从活模型渲染，snapshot 文档里没有可渲染的接口。`SnapshotSource.requireBinaries` 在加载任何输入之前就逐个检查，出错抛 `SnapshotSourceError.binaryRequired(path:)`；`diff` 与 `evolution` 对这个错误的措辞历来不同，包装层各自译成 `ValidationError`。
- `BinaryLoadingOptions` 只作用于二进制输入：`architecture` 挑胖二进制的切片；`dyldSharedCacheImage` 一旦给出，每个二进制输入都按 cache 文件处理、从中取同名镜像，这是跨两个系统版本的 cache 比较同一个 framework 的办法。snapshot 文档输入忽略它。
- 二进制加载成 snapshot 文档由 `ABISnapshotLoading` 统一做（ObjC 一侧是 `ObjCAPISnapshotLoading`），标签缺省时先用文档里存的标签，再用文件名。

## 契约与陷阱

- 新请求读单个镜像就收一个 `MachOSource`，不要自己写加载逻辑；要读 Swift 元数据就用 `loadForSwift`。
- 新的 flag 组合错误若在 `MachOSource` 上写不出来，留在包装层的 `makeMachOSource(…)`；库里只放中性措辞的错误。
- 胖二进制永远要求显式架构，两种输入都一样。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `MachOSourceTests`（SwiftSectionKitTests） | 三种来源的加载与错误；胖二进制是测试现场拼的单切片胖文件，不依赖宿主 |
| `LegacySwiftMetadataRequestTests`（SwiftSectionKitTests） | 旧布局的加载、诊断、错误与降级 |
| `ABIRequestTests`（SwiftSectionKitTests） | `SnapshotSource` 的文档与二进制两种输入、`requireBinaries` |
| `CommandLineErrorTranslationTests`（SwiftSectionCommandTests） | `MachOSourceError` 与 `SnapshotSourceError` 译回历史文案与退出码 |

## 相关文档

- [SwiftSectionKit.md](../SwiftSectionKit.md)：所属模块的总结。
- MachOKitExtensions 的 [DependencyResolution.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/DependencyResolution.md)：为什么宿主 cache 一律取 `FullDyldCache.cachedHost`。
