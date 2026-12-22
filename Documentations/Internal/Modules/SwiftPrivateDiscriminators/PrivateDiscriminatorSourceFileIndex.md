# `PrivateDiscriminatorSourceFileIndex`

> 类型参考文档（type reference），属于 [SwiftPrivateDiscriminators 模块](../SwiftPrivateDiscriminators.md)，随代码维护。读者：维护者。
> 文件：`Sources/Declaration/SwiftPrivateDiscriminators/PrivateDiscriminatorSourceFileIndex.swift`。

## 它是什么

`PrivateDiscriminatorSourceFileIndex` 是宿主拿在手里的那个对象：一个镜像一个，按需从镜像读出候选，把每个 discriminator 的答案记住，再问就是查表。搜索本身交给 [`PrivateDiscriminatorSourceFiles`](PrivateDiscriminatorSourceFiles.md)。它还遵循 `SwiftDeclarationRendering` 的 `PrivateDeclarationSourceFileProviding`，dump 与 interface 经这个协议问它。

## 宿主

- **RuntimeViewer**：侧栏的 `Private` 标签弹窗里显示 discriminator 与反推出的文件名。引擎进程按镜像持有一个 index，每次只问弹窗那一行的。
- **`swift-section dump` / `interface` 的 `--emit-private-source-files`**（`SwiftSectionKit` 的 `emitsPrivateDeclarationSourceFiles`）：打印前用 `recoverSourceFiles(ofEveryDeclarationIn:)` 把整个镜像一次求完，再经 `PrivateDeclarationSourceFileProviding` 交给 dumper 和打印器，每个声明问一次、都是查表。注释的写法和「只标外层没有的 discriminator」的规则在 `SwiftDeclarationRendering` 的 `PrivateDeclarationSourceFileComments`，两条输出共用（提案 [0074-private-declaration-source-files](../../../Evolutions/0074-private-declaration-source-files.md)）。dump 为此另建的那个索引器要活到输出完成，见 [`SwiftDeclarationIndexer`](../SwiftIndexing/SwiftDeclarationIndexer.md#用法与生命周期)。

## 用法

```swift
// RuntimeViewer: one index per image, asked one row at a time.
let index = PrivateDiscriminatorSourceFileIndex(indexer: preparedIndexer)
let sourceFiles = index.sourceFiles(forDiscriminators: row.discriminators)

// dump / interface: search the whole image once, then every question is a lookup.
index.recoverSourceFiles(ofEveryDeclarationIn: preparedIndexer)
let sourceFile = index.sourceFile(forPrivateDiscriminator: discriminator)
```

三个初始化方法：两个按已准备好的索引器建（`MachOImage` 与 `MachOFile` 各一个），一个直接给镜像路径和读名字的闭包。**`SwiftDeclarationIndexer` 是 `@_spi(Support)`**，所以按索引器建的两个初始化方法和 `recoverSourceFiles(ofEveryDeclarationIn:)` 也是 `@_spi(Support)`；不用索引器的初始化方法是公开的。

## 候选从哪来

镜像一层的候选是索引器里 Swift 类型、协议、扩展的名字（`DefinitionName.name`，即 `.interfaceTypeBuilderOnly` 拼写，不带 discriminator，每个名字带上它读得到的私有声明），加上 ObjC 类与协议名。以 `_Tt` 开头的 ObjC 名是 Swift 类型的运行时 mangled 名，Swift 名字已经覆盖，跳过。进程内的镜像里被 dyld realize 过的类，名字从 `class_rw_t` 后面的只读数据读。

和 RuntimeViewer 原来用的侧栏对象表不是同一批：

- 这里多了侧栏并进类型那一行的扩展（被扩展的类型或协议就在本镜像里），这些名字多半和类型名重复；少了侧栏列出的 C struct / union 名、ObjC 分类名和 `_Tt…` 名。
- RuntimeViewer 提案里的还原率是 macOS 26.7 上用侧栏那批候选量的，本 index 没有重新量。搜索本身没有上限，所以候选多出来只会让还原出的变多。
- 不扩大到符号表的全部标识符：RuntimeViewer 当时量过，只多三个百分点，候选却多一个数量级。

## 记住答案

**名字在第一次请求时才读，每个答案都记住**，还原不出也记。还原不出的恰恰最慢，记住之后再问只是查表。一次请求里只有以前没问过的 discriminator 才进搜索，一次请求至多搜一次（测试经 `searchCount` 数）。宿主按镜像持有，随镜像释放。

## 批量求整个镜像

**要打印整个镜像的宿主先批量求一次**：`recoverSourceFiles(ofEveryDeclarationIn:)` 把名字里的 discriminator 和符号索引里成员符号、索引器全局声明的 discriminator 一起交给一次搜索。逐个声明去问的话，每个还原不出的都要把五步候选全部算一遍；一起问时第 1、2、4 步只算一次。候选不变，只是要求的 discriminator 多了：一个只写了 `extension View { private func … }` 的文件，名字里看不到它的 discriminator。

Release 构建下一次求完整个镜像，SwiftUICore 约 15 秒、SwiftUI 约 41 秒（macOS 27.2，interface 开关前后之差，数据见[提案 0074](../../../Evolutions/0074-private-declaration-source-files.md)的「实测」），几乎全花在还原不出的那些上；第 5 步按 discriminator 各自独立，要提速可以从这里并行。

## 结果类型有两个

搜索本身返回 `PrivateDiscriminatorSourceFiles.SourceFile`，给 dump / interface 的是 `SwiftDeclarationRendering` 的 `PrivateDeclarationSourceFile`，index 遵循 `PrivateDeclarationSourceFileProviding` 时换一下。没有把前者挪下去留 typealias：RuntimeViewerCore 开了 `MemberImportVisibility`，读挪走的类型的成员可能要多 import 一个模块。

## 线程与内存

**名字在锁外读，搜索在锁内。** index 的状态全在一把 `NSLock` 下。

- 读名字要打印镜像里的每个名字，而 AGENTS.md 规定不能持锁 demangle。
- 请求可能来自 512 KB 栈的协作线程，所以整批名字放进 `StackSafeExecutor.withLargeStack` 里读，一批只切一次线程；栈够大的线程就地读。批量入口读成员与全局声明的 discriminator 也一样在锁外、在大栈上。
- 两个并发的首次请求各读一遍，后到的丢掉自己那份。搜索仍在锁内，所以同一镜像的两次请求只搜一次。

**名字读完就放掉读名字的闭包。** 按索引器建的 index 不再握着索引器：镜像缓存要等最后一个索引器释放才回收（`SharedCacheRegistry`），index 却随镜像活着。

## 测试

`Tests/SwiftPrivateDiscriminatorsTests/PrivateDiscriminatorSourceFileIndexTests.swift`，与运行的系统无关，在 CI 里跑：

- 局部类型 fixture 的 `Fixture.swift`（`MachOFile` 与进程内两条路径）；
- 名字只读一次，还原不出的不再搜（`searchCount`）；
- 名字在大栈上读；
- 两个并发的首次请求都读名字、只搜一次；
- 名字读完放掉索引器；
- 整镜像批量求只搜一次，之后每个都是查表；provider 答的就是搜到的，还原不出的答 `nil`、不再搜。

`Tests/SwiftPrivateDiscriminatorsTests/PrivateDiscriminatorSourceFileSystemImageTests.swift` 读运行中系统的 dyld shared cache，不进 CI，因为它的 discriminator 是 macOS 27.2 上取的：

- Foundation 的 `__JSONEncoder` → `JSONEncoder.swift`；
- SwiftUICore 的 `EnabledKey` → SwiftUICore 的 `Enabled.swift`，钉住模块名取镜像文件名。

## 相关文档

- [SwiftPrivateDiscriminators.md](../SwiftPrivateDiscriminators.md)：所属模块的总结。
- 提案 [0063-private-declarations](../../../Evolutions/0063-private-declarations.md)、[0074-private-declaration-source-files](../../../Evolutions/0074-private-declaration-source-files.md)。
- [SwiftDeclarationRendering.md](../SwiftDeclarationRendering.md)：`PrivateDeclarationSourceFileProviding` 与注释的写法。
