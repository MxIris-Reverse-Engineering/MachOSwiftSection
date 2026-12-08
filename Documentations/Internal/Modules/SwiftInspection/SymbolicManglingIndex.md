# `SymbolicManglingIndex`

> 类型参考文档（type reference），属于 [SwiftInspection 模块](../SwiftInspection.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftInspection/SymbolicManglingIndex.swift`、`AnonymousContextNameIndex.swift`、`SharedCacheEvictionGroup+SwiftInspection.swift`。本文也讲 `AnonymousContextNameIndex`，它是这张索引唯一的库内消费者。

## 它是什么

一个 symbolic reference 只有五个字节，mangled name 知道被引用者**在哪**，不知道它**叫什么**。编译器给每个带 symbolic reference 的 mangled name 一个符号（`_symbolic …`，以及 `_default assoc type …`），符号名把每个被引用者的名字写全了：模块、外层类型、private discriminator、外层函数，一样不少。这些符号在 strip 后依然存在，dyld shared cache 里的 OS 框架也有。

`SymbolicManglingIndex` 把两边接起来（提案 [0050](../../../Evolutions/0050-symbolic-mangling-symbol-index.md)）：读出每个符号所在的 mangled name，把其中的引用按顺序与符号名里的 referent 配对，再按「指向哪里」排序以便查找。格式事实、取舍和实测在实现说明 [SymbolicManglingSymbols.md](../../SymbolicManglingSymbols.md)，本文只讲类型的形状和契约。

符号本身由 `SwiftSymbols` 在符号表那一趟扫描里收进一张单独的表（`SwiftSymbolIndexStore.symbolicManglingSymbols(in:)`），按偏移、按名字的查询都看不到它们（[SwiftSymbols.md](../SwiftSymbols.md)）。

两个类型都是 `package` 级，进程内单例 `shared`。

## 用法与生命周期

```swift
let index = SymbolicManglingIndex.shared

// Every reference pointing at a descriptor, with the compiler's spelling of it.
for reference in index.references(to: descriptorOffset, in: machO) {
    let referentNode = index.referentNode(of: reference, in: machO)
}

// The shortcut: the first direct context reference that demangles.
let compilerSpelledName = index.referentNode(forContextDescriptorAt: descriptorOffset, in: machO)
```

**按需构建，随符号 store 一起清。** 第一次查询时从符号 store 的 `_symbolic` 表建一次（`storage(in:)`，构建闭包用 `swiftSectionReader` 把读取器换成能读描述符的类型）。`Storage` 持有那张表，所以缓存的驱逐组 `.symbolicMangling` follows `.swiftSymbolStore`：`SwiftDeclarationIndexer` 认领的符号 store 被驱逐时它一起走。

## 存储形状

- `SymbolicManglingReference` 一条 24 字节：控制字节的位置（`referenceOffset`）、指向的位置（`referencedOffset`，与所有描述符同一套偏移口径）、符号在表里的位置、referent 序号、控制字节 `kind`。**不存 `String` 也不存 `Node`**，referent 在被问到时才临时 demangle。
- `kind` 按读到的原样保存。IRGen 只往这些名字里写五种：`0x01` 直接 context、`0x02` 间接 context（经指针槽）、`0x0A` / `0x0B` 两种 extended existential shape、`0x0C` ObjC 协议（Swift 声明的 `@objc` 协议也走这个）。出现别的值会照样记下，不会被丢掉。
- `references` 按符号顺序、符号内按引用顺序；另有一份按 `referencedOffset` 排序的下标数组，`references(to:)` 二分查找。

**配对失败的符号整个不收。** 引用数与 referent 数不等、出现绝对引用（编译器不会往这里写）、或符号值是负的，都算未配对，`#log` 一条并计入 `unpairedSymbolCount(in:)`，正常应为零。负的符号值（独立文件里 `n_value` 不小于 2^63，或 cache 镜像里低于 shared region）在读之前就拒掉：文件读取器把偏移转成 `UInt64` 时会 trap，`try?` 接不住，被分析的二进制不能决定宿主进程的生死（`MalformedSymbolValueTests.symbolicManglingSymbolWhoseValueIsNoOffsetIsSkipped`）。

## referent 是一个 mangling

**一个符号的所有 referent 是同一个 mangler 依次写下的，后面的会复用前面的 substitution 和 word。** AppKit 里有 `7SwiftUI19_ConditionalContentV` 后面跟着 `AA08ModifiedD0V`，`AA` 是 `SwiftUI`，`0` 和 `D` 是指回前一个名字里单词的 word reference；单独 demangle 后者要么失败、要么得到别的东西。

所以 referent 只能**一起** demangle：`demangleTogether(_:)` 在所有 referent 前面加一个 `$s` 拼成一个串，demangler 按 mangler 填表的顺序重建 substitution 与 word 表，返回每个 referent 一个顶层节点；个数对不上就整体答 `nil`。取第 n 个 referent 时也要把前 n 个一起 demangle，`referentNode(of:)` 就是这样做的。

同理，**不要把 referent 当文本拼回 mangled name 里**：拼接会让两边的 substitution 编号全部错位，所以这里也没有「展开后的 mangled name」这种东西。

## `AnonymousContextNameIndex`

[`SymbolicDemangler`](SymbolicDemangler.md#匿名上下文局部类型与私有类型) 给匿名上下文找名字的第三个来源。编译器把 `private` / `fileprivate` 类型（为了它不稳定的身份）和函数体里的局部类型（为了描述符说不出名字的函数或闭包）各自挂在一个匿名上下文下。debug 构建在匿名上下文的描述符里写了名字，带 local 符号的镜像在它上面有 `$s…MXX` 符号；OS 框架两样都没有，私有类型就 demangle 成了 internal 的样子（`AppKit.FontPanelBIUSPopUpButton`，而 ObjC runtime 名里明明写着 discriminator），局部类型成了外层类型的成员（提案 [0062](../../../Evolutions/0062-local-type-context-names.md)）。

但有字段描述符的类型一定有 `_symbolic` 符号（字段描述符自己的类型名就引用了这个类型）。于是：一条**直接** context 引用指向的类型描述符，若父上下文是匿名上下文，它的 referent 就是这个匿名上下文给类型起的名字。符号挂在 `__swift5_typeref` 里的 mangled name 上，不在任何一个描述符上，所以按偏移在匿名上下文那里查不到，只能经引用绕过来。

构建（`build(in:)`）对每条直接 context 引用：

1. 读被引用的描述符，父上下文不是匿名上下文就跳过；每个描述符只读一次。
2. 取 referent 的 nominal，**它的名字必须就是被引用描述符的名字**，否则不信它。
3. 名字是 `privateDeclName` 记 discriminator 文本；是 `localDeclName` 记整个类型的 mangling（不带 `$s`），被问到时再 demangle。
4. 某条引用的 referent demangle 失败时，同一描述符的下一条引用还会再试。

只收直接引用：间接引用（`0x02`）经指针指到别的镜像，那边的匿名上下文归那个镜像去命名。

**它与 `SymbolicManglingIndex` 的缓存分属两组。** `AnonymousContextNameIndex` 只有极少的 demangle 会用到（匿名上下文既没有名字也没有符号时），驱逐组是 `.demangleMemo`，随 `SymbolicDemangler` 的 memo 一起清；它不保留 `SymbolicManglingIndex` 的任何东西，只存文本，所以后者随符号 store 被清时它不受牵连。

## 契约与陷阱

- **referent 一起 demangle、不拼文本**，见上。从别处拿到 `_symbolic` 符号名时也一样，经 `referentNode(of:in:)` 或 `referentNodes(ofSymbolAt:in:)` 取，不要自己切开。
- **`reference` 必须来自同一个镜像的索引**：它只记了符号在本镜像表里的位置。
- **从这里来的名字是编译器的拼法，描述符建出的名字要与之一致**：`SymbolicManglingIndexTests.descriptorBuiltNamesAgreeWithTheCompilersSpelling` 就是拿它当基准对照 `SymbolicDemangler`。
- **这一层在事件层之下**：失败只 `#log` 和计数，不发 `SwiftIndexEvents`。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `SymbolicManglingIndexTests`（`Tests/SwiftInspectionTests/`） | 锚点符号在系统 cache 与进程内都能配对；每个符号都与它的 mangled name 配上；系统 cache 镜像的引用普查；每个符号的 referent 能一起 demangle；描述符建的名字与编译器拼法一致 |
| `MalformedSymbolValueTests` | 符号值为负时计为未配对而不是去读，旁边正常的符号照样配对 |
| `AnonymousContextPrivateDiscriminatorTests` | 系统 cache 里 AppKit 私有类的 discriminator 经这条路找回，与 ObjC runtime 名一致 |
| `LocalTypeContextNameTests` | 只有 `_symbolic` 符号可用时，局部类型仍得到编译器的拼法 |
| `PerImageCacheEvictionTests.symbolicManglingIndexGoesWithTheSymbolStore`（SwiftIndexingTests） | 符号 store 被驱逐时索引一起走 |

## 相关文档

- [SwiftInspection.md](../SwiftInspection.md)：所属模块的总结。
- [SymbolicManglingSymbols.md](../../SymbolicManglingSymbols.md)：符号格式、落地取舍、实测数字。
- [`SymbolicDemangler`](SymbolicDemangler.md)、[SwiftSymbols.md](../SwiftSymbols.md)。
- 提案：[0050](../../../Evolutions/0050-symbolic-mangling-symbol-index.md)、[0062](../../../Evolutions/0062-local-type-context-names.md)。
