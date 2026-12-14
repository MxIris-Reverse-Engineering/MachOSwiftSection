# 上手指南

> 读者：第一次参与这个仓库开发的人。本文只讲「怎么开始」：环境、构建与测试、按什么顺序读文档、一次改动怎么落地。项目现在长什么样见 [ProjectMap.md](ProjectMap.md)，各模块见 [Modules/README.md](Modules/README.md)。

## 这个仓库是什么

一个 Swift 库加一个命令行工具 `swift-section`：不把二进制加载进进程，直接从 Mach-O 文件或 dyld shared cache 里读出 Swift 的类型、协议、遵循、字段布局，再生成 dump、`.swiftinterface`、两个版本之间的 ABI diff 或多个版本的 evolution。它自带 demangler（含 symbolic reference），读取逻辑照 Swift runtime 自己的实现移植。

它是**源码分发的库**：RuntimeViewer、MachOKitUI 等下游从源码重编，没有 ABI 约束，但每次改公开 API 都要评估源码兼容性。`swift-section` 是配套工具，不是对外契约。

## 环境

- Swift 6.4+、Xcode 27+（CI 与快照都在 Xcode 27.2 上录制）。
- 上游依赖大多是同一组织的兄弟仓库：`MachOKit`（fork）、`MachOKitExtensions`、`MachOObjCSection`、`swift-demangling`、`swift-semantic-string`、`swift-capstone`、`swift-type-indexing`。默认用远端发布的版本；要对着本地改动开发，把它们克隆到本仓库的**同级目录**，并在**每一次**构建的环境里设 `USING_LOCAL_DEPENDENCIES=1`。目录存在但变量没设、或者变量设了但目录不在，都会**静默**用远端版本，输出随之整片漂移。判断用的是哪边：看构建目录里 `workspace-state.json` 的 `packageRef.kind`（`fileSystem` 是本地，`remoteSourceControl` 是远端）。
- 很多底层模块（`MachOBase`、`MachOFoundation`、`MachOSymbols`、`MachODependencies`、`MachOCaches`、`MachOAddressResolution`……）已经搬到 MachOKitExtensions 包。改它们是改那个包，发版之后本仓库才能用。

## 构建、运行、测试

```bash
swift build
swift run swift-section dump <binary>
swift run swift-section interface <binary>

# All tests except the maintainer's manual-inspection target
swift test --skip IntegrationTests

# One suite — keep --skip IntegrationTests: --filter also matches same-named suites there
swift test --filter SwiftIndexingTests --skip IntegrationTests
```

- **不要跑 `Tests/IntegrationTests/`**：那是维护者手工看输出用的，没有断言，部分用例写死了偏移，跑了会 trap、看着像回归。
- **测试 fixture 自己会编**：第一个读 SwiftFixture 的测试用当前工具链的 `swiftc` 编译 `Tests/Projects/SwiftFixture/`，按源码、参数、编译器、SDK 算缓存键放进 `Tests/Projects/SwiftFixture/.build/`，源码或工具链变了才重编。不需要手动准备，也不要手写指向它的路径，用 `MachOFileName.SwiftFixture`。
- **快照**：ABI 模型快照改动是预期的时候，`SNAPSHOT_TESTING_RECORD=all swift test --filter ABIModelSnapshotTests --skip IntegrationTests` 重录，再 `git diff Tests/MachOSwiftSectionTests/ABIModelSnapshots/__Snapshots__/` 审一遍。dump 与 interface 的快照删掉对应 `.txt` 再跑才会重录。
- **快照红了先排除环境**：换了工具链或系统版本、本地兄弟依赖没生效，都会让快照大面积变红，和你的改动无关。排查顺序见 [FixtureTestingAndContinuousIntegration.md](FixtureTestingAndContinuousIntegration.md)。
- **CI 只跑一部分套件**（`.github/workflows/macOS.yml` 里的 `--filter` 列表）。CI 绿不等于全量绿，合并前在本地跑全量。
- **大重构之后要做渲染 A/B 验证**：碰了 demangling、打印、索引或读取层的大改，要证明系统框架的 `dump` 与 `interface` 输出在三种读取方式下逐字节不变。步骤见 [SystemFrameworkRenderingVerification.md](SystemFrameworkRenderingVerification.md)，脚本是 `Scripts/run-rendering-ab-verification.py`。

另有一条用 Tuist 的开发路径（`./TuistScript.sh`），只在需要 Tuist 二进制缓存时用，见 [TuistDevelopment.md](TuistDevelopment.md)。

## 按这个顺序读

1. **[ProjectMap.md](ProjectMap.md)**：产物、模块分层、`dump` / `interface` / `evolution` 三条关键流程、地标文件。先建立全局印象。
2. **仓库根的 `CLAUDE.md`**：写给 coding agent 的，但对人同样适用。前半是每个模块一两句的职责，后半的 `<important if=…>` 块是「不知道就一定会做错」的规则，按你要碰的地方挑着读（demangler 与节点树、ABI 层的 descriptor wrapper、每镜像缓存、日志、测试……）。
3. **[Modules/README.md](Modules/README.md)**：每个模块一篇总结，重要的类型另有类型文档。先读你要改的模块，再读它直接依赖的那一层。
4. **[Glossary.md](../Glossary.md)**：项目自造的词（`SymbolicDemangler`、marking mode、unobservable……）。文档里第一次碰到看不懂的词先查这里。
5. **[Evolutions/README.md](../Evolutions/README.md)**：每一次实质改动都有一份提案，状态表按编号列。想知道某个设计「为什么这样」，先在这里搜。
6. **[ProjectEvolutionLog.md](ProjectEvolutionLog.md)**：按时间顺序的演进账本，适合补「这几个月发生了什么」。

## 一次改动怎么落地

- **先判断要不要提案**：新功能、设计变更、破坏性 API 改动、大重构，先在 `Documentations/Evolutions/` 写提案（文件名 `draft-<slug>.md`，编号在合入共享分支时才分配），状态到 `Accepted` 才开始写实现。显而易见的 bug 修复、typo、依赖小版本升级不用。流程与状态机见 [Evolutions/README.md](../Evolutions/README.md)。
- **文档与代码同一批提交**：改了模块的结构、契约或行为，同批更新它的模块文档或类型文档；新加的文档登记进 [Documentations/README.md](../README.md)；新造的词登记进术语表；非平凡的一批改动在 [ProjectEvolutionLog.md](ProjectEvolutionLog.md) 记一节。判断结果是「文档不用改」也要在提交说明里说出来。
- **新 target 放进分层目录**：`Sources/` 按层分组（`Support/`、`Symbols/`、`ABI/`、`Analysis/`、`Declaration/`、`Output/`、`Commands/`、`Executables/`、`TestSupport/`），新 target 在 `Package.swift` 里写 `path: "Sources/<Group>/<Target>"`。同批更新 `CLAUDE.md` 的模块列表与 [Modules/README.md](Modules/README.md)。
- **给 ABI 模型加公开成员**：要在 ABI record walk 的 describer 里读到它并重录快照，否则 `ABIModelCoverageTests` 会红。步骤见 `CLAUDE.md` 对应的块与 [Modules/TestSupport.md](Modules/TestSupport.md)。
- **改 CLI**：逻辑写在 `SwiftSectionKit` 的 request 里，`swift-section` 只做 flag 映射、错误措辞、输出流路由和退出码；同批更新 `AgentPlugins/swift-section/` 里的 skill。见 [Modules/SwiftSectionKit.md](Modules/SwiftSectionKit.md)。
- **发版**：改 `Sources/Executables/swift-section/Version.swift` 的版本号，加 `Changelogs/<版本>.md`，两个 `plugin.json` 的 `version` 一起改，再打同名 tag；`version-check.yml` 与 `release.yml` 会校验。

## 去哪找

| 想知道 | 看哪里 |
|---|---|
| 一个模块管什么、入口在哪 | [Modules/README.md](Modules/README.md) 里该模块的总结 |
| 某个设计为什么这样 | 该模块文档的「相关文档」，或在 [Evolutions/](../Evolutions/README.md) 里搜 |
| 某个 review 发现为什么不修 | [ReviewAdjudications.md](ReviewAdjudications.md) |
| 怎么在代码里用这个库 | 仓库根 `README.md` 与 [SwiftSectionKit.md](../SwiftSectionKit.md) |
| `swift-section` 的用法 | 各子命令的 `--help`，`objc` 子命令见 [ObjCCommandLine_zh.md](../ObjCCommandLine_zh.md) |
| Swift enum 在内存里怎么排 | [SwiftEnumLayout_zh.md](../SwiftEnumLayout_zh.md) |
| 全部文档 | [Documentations/README.md](../README.md) |
