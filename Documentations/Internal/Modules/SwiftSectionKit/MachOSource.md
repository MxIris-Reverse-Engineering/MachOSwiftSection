# `MachOSource`

> 类型参考文档（type reference），属于 [SwiftSectionKit 模块](../SwiftSectionKit.md)，随代码维护。读者：维护者。
> 文件：`Sources/Commands/SwiftSectionKit/Inputs/MachOSource.swift`（含 `DyldSharedCacheImage` / `MachOSourceError`）、`Inputs/Architecture.swift`、`Inputs/SnapshotSource.swift`（含 `SnapshotSourceError` / `BinaryLoadingOptions`）、`CrossReferences/CrossReferenceInput.swift`；命令行一侧的 `Sources/Executables/swift-section/Models/CommandLineSupport.swift`（`makeMachOSource(…)`）与 `Models/SwiftSectionCommandError.swift`。

## 它是什么

`MachOSource` 是全部读单个镜像的请求共用的**唯一加载器**（原 CLI 的 `MachOFile.load`）：`dump`、`interface`、`objc dump`、`objc interface`，以及 `snapshot` / `diff` / `evolution` 的二进制输入都经它加载，胖二进制的处理与 cache 镜像的查找因此不会在请求之间走样。这一篇也讲另外两种输入：`snapshot` / `diff` / `evolution` 的 `SnapshotSource`，与交叉引用请求的 `CrossReferenceInput`。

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

## 写不进 `MachOSource` 的 flag 组合留在包装层

原 CLI 的 `SwiftSectionCommandError` 里有三种 flag 组合在 `MachOSource` 上根本写不出来：缺文件路径、`-n` 与 `-p` 同时给、`--dyld-shared-cache` 缺镜像名。它们留在包装层，由 `makeMachOSource(…)` 在调用库之前抛出，文案不变；Swift 与 ObjC 两组选项共用这个函数。原来的 `failedFetchFromSystemDyldSharedCache` 从来没被抛过，拆分时已删除。

## `SnapshotSource`

`SnapshotSource.path` 是 `snapshot` / `diff` / `evolution` 的输入：snapshot 文档（JSON）或二进制，按文件第一个非空白字节区分（`{` 即文档，Mach-O、胖文件、cache 文件都以二进制 magic 开头）。

- annotated interface 只能吃二进制：它从活模型渲染，snapshot 文档里没有可渲染的接口。`SnapshotSource.requireBinaries` 在加载任何输入之前就逐个检查，出错抛 `SnapshotSourceError.binaryRequired(path:)`；`diff` 与 `evolution` 对这个错误的措辞历来不同，包装层各自译成 `ValidationError`。
- `BinaryLoadingOptions` 只作用于二进制输入：`architecture` 挑胖二进制的切片；`dyldSharedCacheImage` 一旦给出，每个二进制输入都按 cache 文件处理、从中取同名镜像，这是跨两个系统版本的 cache 比较同一个 framework 的办法。snapshot 文档输入忽略它。
- 二进制加载成 snapshot 文档由 `ABISnapshotLoading` 统一做（ObjC 一侧是 `ObjCAPISnapshotLoading`），标签缺省时先用文档里存的标签，再用文件名。

## `CrossReferenceInput`

`refs`、`symbolicate`、`functions`、`disassemble` 读的是一批镜像的机器码，不是一个镜像的元数据，所以不走 `MachOSource`，走 `CrossReferenceInput`：

| case | 读什么 |
|---|---|
| `files(paths:architecture:)` | 一组一起读的文件，像 dyld 加载它们那样（一个 app 的可执行文件与它内嵌的 framework）。胖文件同样必须给架构，复用 `MachOSource.file(…).load()`，不默默挑切片；只有 arm64 切片能分析 |
| `dyldSharedCache(path:)` | 一个 cache 文件的全部镜像 |
| `systemDyldSharedCache` | 宿主 cache（`FullDyldCache.cachedHost`），经文件读而不是读进程，地址是未滑动的 |

进出的地址都是未滑动的：cache 自己的，或每个文件自己的。`--in-image` 按路径或文件名找镜像，一个文件名在 macOS cache 里可能对上两个（Mac Catalyst 变体），两个都算。各请求怎么用这些输入见 [`ReferencesRequest`](ReferencesRequest.md)。

## 契约与陷阱

- 新请求读单个镜像就收一个 `MachOSource`，不要自己写加载逻辑。
- 新的 flag 组合错误若在 `MachOSource` 上写不出来，留在包装层的 `makeMachOSource(…)`；库里只放中性措辞的错误。
- 胖二进制永远要求显式架构，三种输入都一样。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `MachOSourceTests`（SwiftSectionKitTests） | 三种来源的加载与错误；胖二进制是测试现场拼的单切片胖文件，不依赖宿主 |
| `ABIRequestTests`（SwiftSectionKitTests） | `SnapshotSource` 的文档与二进制两种输入、`requireBinaries` |
| `CrossReferenceRequestTests`（SwiftSectionKitTests） | 独立的胖可执行文件（TextEdit）必须给架构 |
| `CommandLineErrorTranslationTests`（SwiftSectionCommandTests） | `MachOSourceError` 与 `SnapshotSourceError` 译回历史文案与退出码 |

## 相关文档

- [SwiftSectionKit.md](../SwiftSectionKit.md)：所属模块的总结。
- [`ReferencesRequest`](ReferencesRequest.md)：`CrossReferenceInput` 的使用方。
- MachOKitExtensions 的 [DependencyResolution.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/DependencyResolution.md)：为什么宿主 cache 一律取 `FullDyldCache.cachedHost`。
