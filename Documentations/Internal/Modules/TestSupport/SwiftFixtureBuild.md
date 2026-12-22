# `SwiftFixtureBuild`

> 类型参考文档（type reference），属于 [测试支持模块](../TestSupport.md)，随代码维护。读者：维护者。
> 文件：`Sources/TestSupport/SwiftSectionFixtureSupport/SwiftFixtureBuild.swift`，以及同目录的 `MachOFileName+SwiftFixture.swift`、`FixtureLoadError.swift`。

## 它是什么

`SwiftFixtureBuild` 在测试运行时用 `xcrun swiftc` 编出 SwiftFixture：先编 `Tests/Projects/SwiftFixture/SwiftFixtureDependency/` 下的源码，再编链接它的 `SwiftFixture/`，拼成原来 Xcode 工程产出的 framework 布局。产物按输入的哈希缓存在磁盘上，同一份源码、同一个工具链只编一次，本进程、并行的测试进程、exit test 的子进程都复用。它取代了 2026-12 之前那个不进 git 的 Xcode 工程，经过见提案 [0117](../../../Evolutions/0117-fixture-walk-snapshots.md)。

测试代码几乎不直接碰它：`MachOFileName.SwiftFixture` 和 `.SwiftFixtureDependency` 第一次被读取时触发 `SwiftFixtureBuild.standardProducts`，之后都指向缓存里的产物。

## 用法与生命周期

```swift
// What every test does, through the fixture names:
final class SomeFixtureTests: MachOSwiftSectionFixtureTests, @unchecked Sendable {
    @Test func readsTheFixture() throws {
        let descriptors = try machOFile.swift.typeContextDescriptors
        #expect(!descriptors.isEmpty)
    }
}

// What a test of the builder itself does: its own sources and cache.
let build = SwiftFixtureBuild(
    sourceRoot: probeSourceRoot,
    cacheRoot: probeCacheRoot,
    fixtureModuleName: "FixtureBuildProbe",
    dependencyModuleName: "FixtureBuildProbeDependency"
)
let (products, didBuild) = try build.products()
```

`standardProducts` 是一个静态的 `Result`：每个进程最多算一次，编失败了也记住失败，之后每个读取者报同一个错。编不过时 `MachOFileName.SwiftFixture` 仍然指向产物本该在的位置（缓存目录下的 `unbuilt/…`），加载就以 `FixtureLoadError.fixtureFileMissing` 失败，它的描述里带着 `BuildError` 和编译器输出；同一份输出还写在缓存目录的 `<key>.failure.log`。

`products()` 的流程：

```text
products()
├─ inputs()                                   // xcrun swiftc --version, --show-sdk-version, list sources, hash the key
├─ in-process lock for this cache directory
├─ complete already? → return it              // complete = has compiler-version.txt
├─ flock <key>.lock                           // across processes
├─ complete now? → return it                  // another process finished while we waited
├─ remove <key>.partial-* left by a killed build
├─ build into <key>.partial-<pid>-<uuid>
│  ├─ swiftc SwiftFixtureDependency (+ .swiftmodule)
│  ├─ swiftc SwiftFixture, linked against it
│  └─ framework symlinks; copy the dependency into SwiftFixture's Versions/A/Frameworks/
├─ write compiler-version.txt
├─ rename the scratch directory to <key>
└─ point <cache>/latest at <key>
```

## 缓存键与缓存位置

键是 SHA-256 的前 24 个十六进制字符，哈希进去的有：两个源码目录里每个 `.swift` 文件的相对路径与内容、`compilerArguments`、`recipeVersion` 与安装名、rpath 等链接参数、`xcrun swiftc --version` 的完整输出、SDK 版本。改了源码、换了工具链或 SDK，键就变，下次读 fixture 自动重编，所以「fixture 过期」「新 worktree 里没有 fixture」这类问题不再存在。构建步骤改了而 `compilerArguments` 看不出来时（链接参数、framework 布局、嵌入什么），要把 `recipeVersion` 加一，否则旧配方的产物会被复用。

缓存默认在 `Tests/Projects/SwiftFixture/.build/<key>/`（不进 git），环境变量 `SWIFT_FIXTURE_CACHE` 可以指到别处；agent 用它把产物放进自己的构建目录。`<cache>/latest` 链到最近一次用到的构建，手动跑 `swift-section` 时用它；并发时它可能指向另一个工具链的构建，它只承诺「最近一次」。

## 编译参数为什么是这样

`compilerArguments` 照搬已删除的 Xcode 工程的构建日志：`-O`、整模块优化、library evolution、`-disable-cmo`、Swift 5 模式加 `SWIFT_APPROACHABLE_CONCURRENCY` 展开的六个 upcoming feature、`arm64-apple-macos26.0`、`-g`。几处不能随手改：

- **`-g`**：它带来的 STABS 条目让成员在 dump 快照里保持源码顺序。
- **`-num-threads`**：让整模块优化按源文件拆出多个目标文件，和 Xcode 一样。函数合并与符号顺序跟着这个拆分走，同一地址上挂着多个符号时 dump 写哪个取决于顺序；数值只影响并行度，不影响产物。
- **源文件按不区分大小写的顺序传入**：这是 Xcode 的顺序，目标文件按它链接，决定符号顺序。

两处都对齐 Xcode 后，2026-12-05 用 Xcode 27.2 对照，符号表顺序完全一致。

产物布局：两个 framework 的 install name 都是 `@rpath/<名字>.framework/Versions/A/<名字>`，`SwiftFixture` 带 `@loader_path/Frameworks` 的 rpath，`dlopen` 时 dyld 找到嵌在它自己 framework 里的那份依赖；缓存目录顶层另有一份 `SwiftFixtureDependency`，给直接读依赖文件的测试用（`MachOFileName.SwiftFixtureDependency`）。链接带 `-reproducible`。

## 契约与陷阱

- **任何测试都不该自己拼 fixture 的路径**，一律经 `MachOFileName.SwiftFixture` / `.SwiftFixtureDependency`。手拼的路径绕过了现编，也让 `ExclusiveImageAccess` 的名字版用不上。
- **`packageRoot` 从 `#filePath` 往上爬三层目录**（`SwiftSectionFixtureSupport` → `TestSupport` → `Sources`），依赖 `Sources/` 按层分组的深度（提案 [0055](../../../Evolutions/0055-group-sources-by-layer.md)）。挪动这个文件要同步改这段。
- **`Products.compilerVersion` 读的是 `compiler-version.txt`**，不是当前编译器。正常构建里两者相同（键里哈希了编译器）；手工把另一个工具链编的 fixture 放到当前键下、用来录那个工具链的快照时，报告的是文件里写的版本。录完必须删掉那个目录，否则之后所有读 fixture 的测试都悄悄读这份旧二进制。具体做法见 [FixtureTestingAndContinuousIntegration.md](../../FixtureTestingAndContinuousIntegration.md)「fixture 怎么编、怎么找」。
- **目录里没有 `compiler-version.txt` 就不算完成**：中途被打断的拷贝会被删掉重编，`<key>.partial-*` 在拿到 `flock` 后清理。
- **进程内锁按缓存目录分**：编进不同缓存的构建互不等待，`SwiftFixtureBuildTests` 靠这一点让探针模块各用各的缓存。
- **fixture 的源码约定**（每个文件一个同名 `public enum` 命名空间、不开 CoroutineAccessors）不归这个类型管，见 [FixtureTestingAndContinuousIntegration.md](../../FixtureTestingAndContinuousIntegration.md)「Fixture 源码约定」。

## 测试

| 套件（`Tests/SwiftSectionTestingSupportTests/`） | 钉住什么 |
|---|---|
| `SwiftFixtureBuildTests` | 同一源码与编译器只编一次、`latest` 指向最近一次、改源码换键、两个进程同时编共用一份、清理被杀构建留下的临时目录、不完整的目录被重编、依赖嵌进 framework、install name 与布局一致、编译错误带进 `BuildError`、`SWIFT_FIXTURE_CACHE` 生效、exit test 子进程复用缓存 |

它的大多数测试编两个一文件的探针模块（`FixtureBuildProbe` / `FixtureBuildProbeDependency`），一两秒就编完；只有 exit test 读真正的 SwiftFixture。

## 相关文档

- [TestSupport.md](../TestSupport.md)：所属模块的总结。
- [FixtureTestingAndContinuousIntegration.md](../../FixtureTestingAndContinuousIntegration.md)：fixture 的来历、源码约定、基准工具链与录制。
- 提案 [0117-fixture-walk-snapshots](../../../Evolutions/0117-fixture-walk-snapshots.md)：为什么从 Xcode 工程改成测试时现编。
