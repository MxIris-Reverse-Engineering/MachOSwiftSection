# `AccessLevelRecovery`

> 类型参考文档（type reference），属于 [SwiftInspection 模块](../SwiftInspection.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftInspection/AccessLevelRecovery.swift`、`RecoveredAccessLevel.swift`、`DescriptorExportVerdict.swift`；符号查询在 `Sources/Symbols/SwiftSymbols/SymbolExportLookup.swift`。

## 它是什么

从一个镜像的符号读出声明的访问级别。声明模型（索引时写进每个类型与成员）和 dump 问的是同一套规则，两边不会各说各的。为什么能读、各级别留下什么痕迹、拿苹果框架对答案的数字，在[访问级别恢复的提案](../../../Evolutions/draft-access-level-recovery.md)的「前期调研」。

| 结果 | 含义 |
|---|---|
| `public` | 模块外可见，是上限：`open`、`package`、`@usableFromInline internal` 与它没有区别，`@_spi` 不留痕迹 |
| `internal` | 模块内可见 |
| `fileprivate` | 文件内可见，含 `private`：编译器生成代码之前就把两者合并了 |
| `nonpublic` | 不公开，分不出是哪一级 |
| 没有结果（`nil`） | 没有依据，或者这个声明没有自己的级别 |

`nonpublic` 是结论，`nil` 是没有判断，不要混。

## 依据，从强到弱

1. **自己的名字带私有鉴别符** → `fileprivate`。鉴别符只在最外层的私有声明上，所以私有类型、局部类型里面的成员一律 `nil`。类型没有名字可看时，看描述符是不是直接套在匿名上下文里。
2. **有 property descriptor 符号（`…MV`）** → `public`，**不看它导不导出**。编译器只给模块外能用 key path 写到的属性发它，链接器藏掉导出时符号还在。
3. **vtable 成员只看 method descriptor（`Tq`）与 dispatch thunk（`Tj`）**，不看方法本体的符号。没开 library evolution 的 `open` 类为了让别的模块能重新生成整张 vtable，把每个方法的本体都导出，`private` 的也一样。`Tj` 只给模块外可见的方法发，存在就够了。
4. **其余成员，自己的符号导出** → `public`。
5. **有符号、都不导出** → `internal`，除非镜像藏了导出（见下）。
6. **存储属性一个访问器符号都没有** → `nonpublic`：公开的总有导出的 getter，不公开的在优化后会消失。类留着字段偏移符号（`…Wvd`），`~Copyable` 类型的属性留着 `read` 访问器，能分得更细，由 `SwiftSymbolIndexStore.storedPropertySymbols(for:node:in:)` 给出。

## 不接受否定结论的成员

- **`override` 与 `@objc`**（`isReachedThroughAnotherDeclaration`）：它们经父类的 thunk 或 `objc_msgSend` 到达，自己的符号不导出说明不了问题。
- **覆写所在的类把方法本体全部导出时**（`bodyIsExportedRegardless`）：覆写没有自己的 `Tq`，本体导出也不能算依据。同一个类里有一个「本体导出、`Tq` 不导出」的方法就能认出来，见 `exportsEveryMethodBody(ofClassWithEntryPoints:)`。
- **协议 witness**：符号写的是协议要求的名字，不是实现的。遵循 extension 里的 `==`、`hash(into:)` 因此没有级别。
- **别的模块的声明**：编译器把 `@_alwaysEmitIntoClient` 的函数复制进每个调用它的镜像，复制品从不导出，原函数却是公开的（Combine 里有 `Swift.withTaskCancellationHandler`）。镜像没有声明那个模块的任何类型，就算是复制来的（`SymbolExportLookup.isForeign(moduleNamed:)`）。

## 镜像藏了导出

`SwiftSymbolIndexStore.Storage.hidesVisibleDeclarations`：有一个 property descriptor 或 dispatch thunk 存在却不导出，或者镜像一个 Swift 符号都不导出（App 主程序常见）。这时「不导出」不能证明是 `internal`，类型、自由函数、值类型的方法给 `nonpublic`；实例属性与 resilient 类的方法仍能判 `internal`，因为它们若公开必有第 2、3 条的痕迹。

Foundation 就是这种镜像：它的 `package` 声明被链接器藏掉。剥掉了本地符号的镜像看不出藏没藏，按没藏处理。

## 契约与陷阱

- **`-enable-testing` 的库认不出来**：`internal` 的符号与 `public` 完全相同，全部判成 `public`。Xcode 的 Debug 默认如此。
- **`node.children.first?.kind == .static` 不够用**：method descriptor 的符号在外面多包一层。判断是不是类型成员用 `first(of: .static, .variable)`。
- **名字一次只查一遍**：`SymbolExportLookup` 拿着镜像的 storage，不要换回逐个调 `isExported(name:in:)`，那会每个名字取一次缓存锁。
- **调试条目不是符号**：`SymbolTable` 会给 STABS 条目的名字留一行，`presence(ofSymbolNamed:)` 已排除，直接查 `row(forName:)` 会把它当成「有这个符号」。
- **索引里的位置**：`TypeDefinition.recoverAccessLevels` 要在 `@objc` 与 `override` 都找齐之后、`orderedMembers` 复制成员之前，与 `final` 的恢复同一个位置。

## `DescriptorExportVerdict`

`ExportStatus` 的三条判定腿原来就写在声明模型里；dump 看不到那一层，所以判定搬到了这里，`ExportStatus` 只剩公开的六个值和换算。规则见 [`ExportStatus`](../SwiftDeclaration/ExportStatus.md#怎么判)。

## 测试

`AccessLevelRecoveryTests`（SwiftIndexingTests）：`AccessLevelFixture` 用四种方式编译同一份源码，声明的名字开头就是它的真实级别，逐个比对。`AccessLevelInterfaceTests`（SwiftInterfaceTests）与 `AccessLevelDumpTests`（SwiftDumpTests）查写在哪里、关掉选项时输出不变。
