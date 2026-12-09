# `ObjCMembers`

> 类型参考文档（type reference），属于 [SwiftThunkAnalysis 模块](../SwiftThunkAnalysis.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftThunkAnalysis/ObjCMembers/ObjCMembers.swift`、`ObjCMethodThunkReferences.swift`、`ObjCProtocolWitnesses.swift`。

## 它是什么

`ObjCMembers` 是 ObjC 成员恢复的对外入口（提案 [0047](../../../Evolutions/0047-objc-ancestor-override-recovery.md)：祖先链与 `override`；[0048](../../../Evolutions/0048-objc-member-selector-recovery.md)：成员与显式 selector）。对一个类，它把 ObjC 方法表的每一项联结到实现它的 Swift 成员，产出一张 [`ObjCMemberTable`](../SwiftObjCInterop/ObjCMemberTable.md)。这一张表同时是三个事实：

- 类的 `@objc` 成员列表；
- `override`：ObjC 继承来的成员被覆盖时，Swift 元数据看不出来，编译器为它发的是一条**新的** vtable 项，`@objc @implementation` 类干脆没有 vtable。方法表里的 selector 若有祖先也实现了，就是 override；
- 显式 selector：selector 不是编译器从 Swift 名字推导出的那个，说明源码写了 `@objc(selector)`。

为什么要它：OS 框架的 strip 会把 `To` thunk 的符号全部去掉，而类的 ObjC 方法表挺过了 strip，它是 interface 在那之后唯一的 `@objc` 证据。没有它之前，macOS 26.6 的 AppKit interface 里成员级的 `@objc` 一个都没有，`@objc dynamic` 成员还被误标成 `final`。

它放在本模块而不是挨着方法表放在 [SwiftObjCInterop](../SwiftObjCInterop.md)，是因为第二档证据要解码 thunk，而解码器在这里、在 SwiftObjCInterop 之上。

## 两个入口

```swift
// A Swift class of the image, by its Swift qualified name — the key the
// static layout engine uses too.
let table = ObjCMembers.table(
    forSwiftClassQualifiedName: "SwiftUI.SliderMarkLabels.CustomMarkedSliderCell",
    in: machO
)

// An ObjC-declared class (an `@objc @implementation` one), or the image's
// categories on a class another image defines (a Swift `extension NSView`
// with `@objc` members).
let categoryTable = ObjCMembers.table(forObjCClassNamed: "NSView", in: machO)
```

**Swift 类一律按 Swift 全名取。** 按运行时名取到的是 ObjC 类的表，它不经 thunk 代码联结任何 Swift 成员，所以在剥过符号的镜像里一条联结都不剩（`ObjCProtocolWitnesses` 踩过这个坑）。全名经 `ObjCClassMethodIndex.runtimeNames(forSwiftClassQualifiedName:in:)` 换成运行时名；几个同名 private 类让名字有歧义时，不归属任何一个，返回 `nil`。没有静态 class object 的类（泛型类）也返回 `nil`。

调用方：SwiftIndexing 给 `@objc @implementation` 类与 Swift 类的 extension 挂表（`SwiftDeclarationIndexer`），SwiftDeclaration 给 Swift 类的定义挂表（`TypeDefinition+ObjCMembers`，经 `ObjCMemberMatcher`），SwiftDump 的 `ClassDumper` 与 `ObjCImplementationClassDumper` 直接打印表。

## 类层级从哪来

`hierarchy(forClassNamed:in:)` 先问宿主注册的 `ObjCClassHierarchyProviding`（RuntimeViewer 的索引器，或 SwiftIndexing 包装 `ObjCInterfaceIndexer` 的适配器），有答案就交给 `ObjCClassMethodIndex.completingAncestors(of:in:)` 补全：宿主的 ObjC 索引器在独立文件的 bind 父类处停下，和库自己的读取器停在同一个地方，补全走同一个 `ObjCAncestorResolver`，所以两条来源在独立文件上得到同一条链。没有宿主时用库自己的 `ObjCClassMethodIndex`。两者都见 [`ObjCClassHierarchy`](../SwiftObjCInterop/ObjCClassHierarchy.md)。

## 两档联结证据

对方法表的每一项，先把 IMP 换成偏移（`ImplementationLocation` 是偏移就直接用，是地址就 `resolveOffset(at:)`），然后：

1. **第一档 `thunkSymbol`**：IMP 上就是成员自己的 `To` thunk 符号（`symbols(offset:)` 已经只留 Swift 符号）。identical code folding 可能把几个成员的 thunk 折到一个地址上：只认形状与这个 selector 对得上的那些（`ObjCMemberShape.isConsistent(withSelector:isClassMethod:)`），一个都对不上才全收。实测默认工具链不会折叠 `To` thunk，这一步是防御。
2. **第二档 `thunkReference`**：IMP 没有符号，就解码那段匿名 thunk，看它引用了哪个 Swift 实现（`ObjCMethodThunkReferences`）。双重把关：符号必须是**这个类**的成员（`ownerQualifiedName` 相等），且它的名字是 importer 对这个 selector 的拼法，因为内联进来的函数体会引用它调用的任何东西。

两档都没联结上的方法记进 `unattributedMethods`。**名字档（第三档）不在表里做**：表只列出没联结上的方法，由消费者在它们上面推断。SwiftDeclaration 的 `ObjCMemberMatcher` 总会跑这一档，把唯一一个名字拼得出 selector 的成员记成 `evidence == .selectorName`；两个候选就什么也不归属，名字从不替人挑。推断出的事实**只写进 `objcMember`，绝不写进 `attributes` 的 `@objc`**：紧接着的 `final` 恢复把这个属性当成 `@objc dynamic` 的证据，消费者没采纳的判断就会粘住。

**采不采纳名字档由消费者决定**，经 SwiftDeclaration 的 `ResolvedObjCMemberFacts`：dump 总会渲染它（dump 给每条联结标明证据），interface 只在 `SwiftDeclarationPrintConfiguration.infersObjCOverridesFromSelectorNames` 打开时采纳（CLI 的 `interface --infer-objc-overrides`，默认关）。成员定义上的 `isOverride` / `isClassMember` 只认**联结上的**两档（`ObjCMember.isJoinedOverride`），所以以前印 `static` 的地方现在印 `override class func`；名字档经 `ResolvedObjCMemberFacts` 才拿到这些关键字。fixture 的 `.optimizedStripped` 变体就是为名字档准备的：`-O` 下内联掉函数体、又剥了符号。

## 显式 selector 的判定

`hasExplicitSelector` 在三种情况下不判：

- **override**：selector 是被覆盖成员的；
- **`@objc` 协议的 witness**：selector 是协议要求的（`ObjCClassHierarchy.adoptedProtocolDeclares`，祖先采纳的协议也算，遵循是继承的）；
- **祖先链或采纳的协议没读全**（`isAncestorChainComplete && isAdoptedProtocolSetComplete` 为假）：没读到的那一个可能正是 selector 的来源。独立文件的父类或 SDK 协议是一个背后什么都没有的 bind，若照判，UIKit 的每个 override（`hitTest(_:with:)` 的 `hitTest:withEvent:`）都会被当成一个 `@objc(hitTest:withEvent:)`。dump 照样显示 selector，只是不下结论。

**`@objc @implementation` 的类体不豁免**：编译器同样从 Swift 名字推导它的 selector，并要求头文件声明的就是这个（`draw(in:)` 推出 `drawIn:`，对着写了 `drawInRect:` 的头文件会被拒绝），所以推导不出头文件里的 selector，说明 Swift 源码写了 `@objc(drawInRect:)`。

## `ObjCMethodThunkReferences`：IMP 引用了什么

OS 框架剥掉了 `To` thunk 的符号，于是 `-[NSGlassEffectView layout]` 的 IMP 是一段匿名代码，但那段代码仍然 `bl` 到 `$sSo17NSGlassEffectViewC6AppKitE6layoutyyF`；类方法的 thunk 把实现的地址算出来（`adrp` / `add`，然后 `b`）交给一个 outline 出来的 helper；初始化器的 thunk 调用初始化入口。`referencedAddresses(machineCode:startAddress:)` 收集三类地址：`bl` 目标、离开函数的尾调用 `b` 目标、`adrp` / `add` 或 `adr` 之后寄存器里的地址，再换成落在那里的 Swift 符号，按首次引用的顺序。函数体被内联掉的 thunk（单纯的 `super.viewDidHide()` 变成一个 outline 的 `objc_msgSendSuper` helper）不引用类里的任何东西，返回空列表。IMP 第一条就是 `b X` 时只引用 `X`：`X` 在后面又落在解码窗口里时，解码器把这条 `b` 当函数内跳转、接着读夹在中间的别的函数，它们的引用不是这个 IMP 的。

细节：只做 ARM64，别的架构返回空而不是解码垃圾；文件侧只读落在 `__TEXT` 里的起点、只认段范围内的地址；进程内侧窗口截在所在段的末尾，不让读窗拖进未映射的内存；实现偏移为负（另一个更低处加载的镜像加的 category 方法）直接返回空，以前它在转无符号地址的路上 trap（2026-12-04 代码库体检第 13 条）。

## `ObjCProtocolWitnesses`：`@objc` 协议的 witness

Swift 声明的 `@objc` 协议没有协议描述符，类对它的遵循也没有 conformance record（提案 [0079](../../../Evolutions/0079-swift-declared-objc-protocols.md)）。`witnesses(for:ofProtocolRuntimeName:protocolNode:in:)` 在这张成员表上替每条要求找实现它的成员：

1. 收集采纳者：直接采纳这个协议的类，以及经本镜像里细化它的协议间接采纳的类（`ObjCProtocolAdoptionIndex`），按 class list 顺序问，所有要求都有成员时停。
2. 本镜像的 Swift 类按 Swift 全名取表（经 thunk 代码联结的成员必须属于这个类）；别的镜像定义、本镜像用 category 扩展的类（ObjC 类 `__C.NSView`，或别的镜像的 Swift 类）按运行时名取，它的表是那些 category 的。
3. 只用联结上的两档证据，**从不只凭名字**；同一 selector 的几个候选按符号名排序取第一个，ICF 的孪生体也有确定的结果。
4. 把成员的声明改写成要求的形状：去掉 `@objc` thunk 的标记，初始化入口改读成打印器认得的分配入口，上下文换成协议；种类对不上的（要 getter 却找到 setter）不算 witness。
5. 要求就声明在这里，没有继承，所以 `hasExplicitSelector` 就是「编译器从 Swift 名字推导出的不是这个 selector」，推导未知时也算。

## 测试

- SwiftInterfaceTests 的 `ObjCMemberRecoveryTests` 与 SwiftDumpTests 的 `ObjCMemberDumpTests`、`ThunkOnlyObjCMemberDumpTests`：三档证据、`override`、显式 selector，含 `.optimizedStripped` 变体。
- SwiftDumpTests 的 `SwiftDeclaredObjCProtocolDumpTests`：`ObjCProtocolWitnesses` 的端到端。
- `Tests/SwiftThunkAnalysisTests/` 的 `MalformedThunkInputTests`、`ThunkRegisterTrackerTests`：`ObjCMethodThunkReferences` 在坏输入与寄存器跟踪上的行为；`ObjCMethodThunkReferencesTests`：引用止于跳回 thunk 的 `b`、第一条是 `b X` 时只引用 `X`（`aLeadingBranchAheadReferencesItsTargetAlone`）。

## 相关文档

- [SwiftThunkAnalysis.md](../SwiftThunkAnalysis.md)：所属模块的总结。
- [ObjCMemberTable](../SwiftObjCInterop/ObjCMemberTable.md)、[ObjCClassHierarchy](../SwiftObjCInterop/ObjCClassHierarchy.md)：表与层级本身。
- [SwiftDeclaration.md](../SwiftDeclaration.md)：`ObjCMemberMatcher` 与 `ResolvedObjCMemberFacts`。
- [ObjCMemberRecovery.md](../../ObjCMemberRecovery.md)、[ThunkOnlyObjCMembers.md](../../ThunkOnlyObjCMembers.md)、[SwiftDeclaredObjCProtocols.md](../../SwiftDeclaredObjCProtocols.md)。
