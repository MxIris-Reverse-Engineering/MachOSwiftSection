# SwiftPrivateDiscriminators 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftPrivateDiscriminators/`](SwiftPrivateDiscriminators/) 目录下。来历与取舍见提案 [0063-private-declarations](../../Evolutions/0063-private-declarations.md)；接进 dump 与 interface 见提案 [0074-private-declaration-source-files](../../Evolutions/0074-private-declaration-source-files.md)。

## 模块定位

private discriminator 是编译器给 private / fileprivate 声明的名字加的一段 `_` 加 32 位大写十六进制，值是 `MD5(模块名 + 源文件名)`（Swift `lib/AST/Module.cpp` 的 `SourceFile::getPrivateDiscriminator`）。它解不回去，但可以猜：拿候选文件名算一遍 MD5，128 位摘要对上就是确认。本模块做的就是这件事：给出一个镜像里的 discriminator，反推它们来自哪个源文件。

它只管反推。名字里读得到哪些私有声明，由 `SwiftInspection` 的 `DemanglingNode.privateDeclarations` 回答，那是所有名字都要用的轻量接口；本模块带着约 2000 个已知文件名的清单，只有要反推的宿主才依赖它。

宿主有两个：RuntimeViewer 侧栏的 `Private` 标签弹窗（按镜像持有一个 index，每次只问一行），以及 `swift-section dump` / `interface` 的 `--emit-private-source-files`（打印前整个镜像求一次，经 `SwiftDeclarationRendering` 的 `PrivateDeclarationSourceFileProviding` 逐个声明查表）。

## 从哪读起

1. 读 [`PrivateDiscriminatorSourceFileIndex`](SwiftPrivateDiscriminators/PrivateDiscriminatorSourceFileIndex.md) 的「用法」：`sourceFiles(forDiscriminators:)` 读名字、建候选、搜未答过的、记住答案，就是整个模块的调用链。
2. 想多还原出一些，去 [`PrivateDiscriminatorSourceFiles`](SwiftPrivateDiscriminators/PrivateDiscriminatorSourceFiles.md) 的「五步候选」与 `recover(into:…)`。
3. 想改 dump / interface 里那行注释，去 `SwiftDeclarationRendering` 的 `PrivateDeclarationSourceFileComments`，不在本模块。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 搜索本身（纯函数） | `PrivateDiscriminatorSourceFiles.swift` | 五步候选、`Search`（摘要比对、合成文件、一段字节两种读法）、`Candidates`（从名字里读出的模块名与标识符）、`Digest128` |
| 已知文件名 | `PrivateDiscriminatorSourceFiles+KnownFileNames.swift` | 由 `Scripts/GenerateKnownSwiftSourceFileNames.sh` 生成，不手改 |
| 按镜像的 index | `PrivateDiscriminatorSourceFileIndex.swift` | 按镜像取候选、记答案；整镜像批量求；给 dump / interface 的 provider |

## 重要类型

- [`PrivateDiscriminatorSourceFileIndex`](SwiftPrivateDiscriminators/PrivateDiscriminatorSourceFileIndex.md)：宿主持有的对象。候选从镜像哪些名字来、答案怎么记、批量入口、锁与大栈、两种结果类型。
- [`PrivateDiscriminatorSourceFiles`](SwiftPrivateDiscriminators/PrivateDiscriminatorSourceFiles.md)：搜索本身。五步候选、模块名的先后、一段字节两种读法、合成文件、已知文件名清单。

## 关键契约

- **结果只会「还原不出」，不会「还原错」**：对上的摘要就是确认，候选只决定找到多少（[结果](SwiftPrivateDiscriminators/PrivateDiscriminatorSourceFiles.md#结果)）。
- **候选按代价从低到高分五步，全部找到就停**；还原不出的要算完五步，最慢（[五步候选](SwiftPrivateDiscriminators/PrivateDiscriminatorSourceFiles.md#五步候选)）。
- **模块名候选：镜像文件名在前**，模块名互为前缀时按先后取读法（[模块名](SwiftPrivateDiscriminators/PrivateDiscriminatorSourceFiles.md#模块名)）。
- **候选与 RuntimeViewer 侧栏对象表不是同一批**（[候选从哪来](SwiftPrivateDiscriminators/PrivateDiscriminatorSourceFileIndex.md#候选从哪来)）。
- **名字在第一次请求时才读，每个答案都记住**，还原不出也记（[记住答案](SwiftPrivateDiscriminators/PrivateDiscriminatorSourceFileIndex.md#记住答案)）。
- **要打印整个镜像的宿主先批量求一次**（[批量求整个镜像](SwiftPrivateDiscriminators/PrivateDiscriminatorSourceFileIndex.md#批量求整个镜像)）。
- **名字在锁外、在大栈上读，搜索在锁内；名字读完就放掉索引器**（[线程与内存](SwiftPrivateDiscriminators/PrivateDiscriminatorSourceFileIndex.md#线程与内存)）。

## 测试锚点

- `Tests/SwiftPrivateDiscriminatorsTests/`：`PrivateDiscriminatorSourceFilesTests`（每条规则一个用例）、`PrivateDiscriminatorSourceFileIndexTests`（CI 里跑）、`PrivateDiscriminatorSourceFileSystemImageTests`（读本机 cache，不进 CI），各钉什么见两篇类型文档的「测试」。
- 注释的写法与该标哪些：`Tests/SwiftDeclarationRenderingTests/PrivateDeclarationSourceFileCommentsTests.swift`（模块名不同、合成文件、还原不出、没有名字的私有声明、一个名字两个 discriminator、外层已有的不标）。
- 两条输出端到端：`Tests/SwiftSectionKitTests/PrivateDeclarationSourceFileRequestTests.swift`，SwiftFixture 上两个同名 `PrivateDoppelganger`（第二个文件 `PrivateDoppelgangersSecondFile.swift` 拼不出，正好测还原不出的写法），加 `LocalTypeFixture` 里公开类型 `Holder` 的私有方法 `hiddenValues()`。
- 名字经过的私有声明：`Tests/SwiftInspectionTests/PrivateDeclarationsTests.swift`（逐个形状）；`Tests/SwiftIndexingTests/PrivateDeclarationsWholeTreeTests.swift`（不经过签名、也不是按位置命名的定义名，与另写的整树搜索逐个相同）。

## 相关文档

- 提案：[0063-private-declarations](../../Evolutions/0063-private-declarations.md)、[0074-private-declaration-source-files](../../Evolutions/0074-private-declaration-source-files.md)（接进 dump 与 interface）。
- 局部类型与占位名：[0062-local-type-context-names](../../Evolutions/0062-local-type-context-names.md)。
- [SwiftInspection.md](SwiftInspection.md)（`privateDeclarations`）、[SwiftDeclarationRendering.md](SwiftDeclarationRendering.md)（provider 协议与注释）、[SwiftIndexing.md](SwiftIndexing.md)（索引器）。
