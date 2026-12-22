# `SwiftIndexEvents`

> 类型参考文档（type reference），属于 [SwiftDeclaration 模块](../SwiftDeclaration.md)，随代码维护。读者：维护者。
> 文件：`Sources/Declaration/SwiftDeclaration/Events/SwiftIndexEvents.swift`。

## 它是什么

`SwiftIndexEvents` 是降级上报的类型入口：一个命名空间，装着事件载荷 `Payload`、宿主实现的 `Handler` 协议、把事件交给 handler 的 `Dispatcher`，以及载荷用到的上下文结构（`DegradationContext`、`ConformanceContext`……）。它放在声明模型里是因为索引、打印、diff 都要发事件；事件落到哪儿（控制台、系统日志、界面）是宿主的事。现成的三个 handler 在 `SwiftIndexing`，见 [SwiftIndexing.md](../SwiftIndexing.md#重要类型)。设计见 [EventBasedDegradationReporting.md](../../EventBasedDegradationReporting.md) 与提案 [0005](../../../Evolutions/0005-event-based-degradation-reporting.md)。

## 库代码不写进程流

每一处降级——丢掉的声明、跳过的描述符、加载不了的依赖——都作为 `Payload` 分发出去，落到哪儿由**宿主**挂的 handler 决定。`Dispatcher.dispatch(_:)` 有个**兜底**：一个 handler 都没挂时它用 `#log` 报出来（subsystem `com.machoswiftsection.swift-declaration`），而不是丢掉。进度事件在兜底里有意丢弃，失败事件不丢：一个悄悄丢掉的声明，和一个比较过、结论是相等的声明看起来一模一样。

> 什么算 failure 由 `Payload.unhandledFailureDescription` 定，那是一个**故意穷举**的 `switch`——新增 failure case 必须显式登记进去，否则它会静默绕过兜底。

> 永远不要用 `FileHandle.standardError/Output.write(_:)`——这个重载在流已关闭或损坏时抛出无法捕获的 ObjC 异常，直接终止宿主。用 `fputs` / `fwrite`。（`write(contentsOf:)` 要 macOS 10.15.4，高于本包 10.15 的下限。）

`PrintFailureEventTests.libraryModulesWriteToNoProcessStream` 是一次源码扫描，带一份显式的、**只许缩短**的历史豁免名单。

## 投递：进程级串行

handler 的调用是**进程级串行**的：所有 dispatcher 共用一把递归锁。`Handler` 没有 `Sendable` 要求，而跨版本准备会让 N 个 task 上的 N 个 dispatcher 共用宿主的同一个 handler；这把锁让有状态的 handler 保持单线程、控制台的行不被打断，代价是每个事件一次无竞争的加锁。递归，所以在 `handle` 里再分发事件不会死锁。跨 dispatcher 的投递**顺序**仍是先到先得。`EventDeliverySerializationTests` 钉住。

`dispatch(_:)` 只读一次 handler 列表：`@Mutex` 每次访问各加一次锁，先判空再遍历就是两个临界区，中间列表可能被清空，事件就既到不了 handler 也到不了兜底。

**`handle(event:)` 里不能阻塞，也不能回调库**。它在分发事件的线程上、在投递锁里同步运行，有的 dispatcher 外面还套着自己的锁；等主线程、等另一个 task，或回调发事件的库，都可能和等这些锁的线程死锁。记下事件就返回，在别处处理（2026-12-04 代码体检第 14 条）。

## 够不到事件层的模块

`SwiftDeclaration` 依赖 `SwiftDeclarationRendering`，在后者里命名事件类型会成环。所以那里有两处降级不走 dispatcher：`Node+OpaqueType` 收一个注入的报告闭包（`OpaqueTypeDegradationReporter`），由上层接到事件上；`MultiPayloadEnumDescriptorCache` 直接 `#log`。两者最终都落到同一个 `#log` 兜底上。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `PrintFailureEventTests`（SwiftInterfaceTests） | 打印失败按定义上报；库模块不写进程流的源码扫描 |
| `EventDeliverySerializationTests`（SwiftInterfaceTests） | 跨 dispatcher 的投递串行 |
| `ConsoleEventHandlerLineTests`（SwiftIndexingTests） | 控制台 handler 的行格式 |

## 相关文档

- [SwiftDeclaration.md](../SwiftDeclaration.md)：所属模块的总结。
- [EventBasedDegradationReporting.md](../../EventBasedDegradationReporting.md)：事件层设计。
