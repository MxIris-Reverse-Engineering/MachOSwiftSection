# `NodePrintable` 与节点打印器

> 类型参考文档（type reference），属于 [SwiftPrinting 模块](../SwiftPrinting.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftPrinting/NodePrintables/`（分层协议与 `NodePrintableDelegate`、`TypeNameResolving`）、`Sources/Output/SwiftPrinting/NodePrinter/`（`TypeNodePrinter`、`FunctionNodePrinter`、`VariableNodePrinter`、`SubscriptNodePrinter`、`AccessorBlockKeywords`）。

## 它是什么

`NodePrintable` 是 interface 打印器里把 demangle 出来的 `Node` 树印成 Swift 文本的那一层。它不是一个类型，而是一组按层拆开的协议：每层只认识自己那些 node kind，四个具体打印器把层组合起来。`SwiftDeclarationPrinter` 印类型引用、成员声明时建一个具体打印器，调它的 `printRoot(_:)`，拿回结果。

这一层是本库自己的，不是上游 swift-demangling 的 `NodePrinter`：上游的打印器印 demangle 结果，这里印的是 `.swiftinterface` 的写法（`consuming` 而不是 `__owned`、`some P` 换成 opaque resolver 给的约束、模块选择器与 `any`）。少数节点仍交给上游打印，见下文「委托给上游」。

## 用法与生命周期

```swift
var printer = SemanticFunctionNodePrinter(
    isOverride: objcFacts.isOverride,
    isClassMember: objcFacts.isClassMember,
    isFinal: objcFacts.isFinal,
    delegate: self
)
let declaration = try await printer.printRoot(function.node.materialize())
```

一个具体打印器只用一次：`SwiftDeclarationPrinter` 每印一个成员、每印一个类型引用都新建一个。拼写选项（`usesModuleSelectors`、`usesExistentialAny`、`cImportedTypeNameSpelling`）在构造时从 delegate 读一次存进 `Context`，之后不变，所以一次打印里缓存的片段不会混用两种拼写。delegate 是 `weak` 的。

一个成员声明的调用链：

```text
FunctionNodePrinter.printRoot(node)                  // MemberDeclarationNodePrintable
├─ write "final" / "override"
└─ unwrapAndPrintDeclaration(node, isStatic:)
   ├─ global → skip asyncFunctionPointer / mergedFunction wrappers
   ├─ static → write "class" or "static" (isClassMember), recurse
   ├─ methodDescriptor / getter / setter / borrow / mutate → recurse into the entity
   ├─ protocolWitness → recurse into its second child
   └─ declaration node → enterDeclaration(_:isStatic:) + printDeclaration(_:)
      └─ printName(typeNode, options:)              // InterfaceNodePrintable
         └─ dispatchPrintName
            ├─ printNameInBase
            ├─ printNameInBoundGeneric
            ├─ printNameInType
            ├─ printNameInDependentGeneric
            └─ printNameInFunction
```

## 分层协议

| 协议 | 负责 |
|---|---|
| `NodePrintable` | 基础层：`global`、模块、标识符、`privateDeclName`、所有权与 `isolated` 修饰、整数值泛型；递归深度上限 `maxPrintDepth`（768，与上游一致，超了印 `<<too complex>>`） |
| `BoundGenericNodePrintable` | 绑定了实参的泛型，以及 `[A]`、`A?` 这类语法糖；不碰任何遍历状态，所以没有自己的 Context 角色 |
| `TypeNodePrintable` | 名义类型（含 C 导入与搬家类型的名字、模块选择器）、元组、pack、metatype、存在类型、opaque 类型 |
| `DependentGenericNodePrintable` | 泛型签名与各种 requirement、泛型参数、依赖成员类型、pack 参数的 `each` |
| `FunctionTypeNodePrintable` | 函数类型及其修饰（`@escaping`、`@Sendable`、global actor、`sending`、block）、参数元组、`repeat` 展开、`throws` / `async` |
| `InterfaceNodePrintable` | 把上面五层组合起来，实现 `printName(_:options:)` 的缓存与派发 |
| `MemberDeclarationNodePrintable` | 成员声明的外壳：修饰词、从符号根剥到声明节点、`where` 子句与 accessor 块 |

`dispatchPrintName` 按 Base → BoundGeneric → Type → DependentGeneric → Function 的顺序问，第一个返回 `true` 的层负责这个节点。

## Context 角色与 `NodePrintOptions`

遍历状态都在 `Context` 上，不在打印器的协议要求里。每层声明一个 `…NodePrintableContext` 角色，只列它读写的属性，并把自己的 `Context` 约束到这个角色上，于是一层只看得到自己那一片；`InterfaceNodePrinterContext` 是唯一的具体 Context，每个名字一个存储属性，两个角色都声明的名字（比如 `knownPackParameterNames`）就是两层共用的同一个属性。哪层可以写某个属性由角色协议决定：类型层读 `isProtocol`，只有声明层设置它。这样拆的理由与此前九个散落在打印器上的协议要求见 [0035-node-printer-declaration-layer-and-context-roles](../../../Evolutions/0035-node-printer-declaration-layer-and-context-roles.md)。

只对当前节点有效、不能传给子节点的提示走 `NodePrintOptions` 参数，不放 Context：函数**声明**以 `isBlockOrClosure == false` 打印，所以不写 `-> ()`；它参数里的闭包类型要写 `(Int) -> ()`，存成状态就会传染给那个闭包。`asPrefixContext`、`isAllocator` 同理。

## 按节点身份缓存片段

`InterfaceNodePrintable.printName` 用 `ObjectIdentifier(node)` 作 key，把一个节点印出的片段缓存在 Context 的 `printCache` 里，下次遇到同一个节点直接拼接。它是为 `BoundGeneric` 实参列表里共享子树造成的指数膨胀准备的。

只缓存「默认上下文」下的打印：选项是 `.default`，且不在 `dependentMemberType` 链里（链里的名义类型不写限定上下文，`A.Element` 而不是 `A.Swift.Sequence.Element`），也不在 `repeat` 模式里（里面的参数印 `(each A)`，外面印 `A`）。新加一种会让同一节点印出不同文本的状态，也要加进这个判断，否则会把一种写法拿给另一处用。

缓存的 key 是对象身份，所以**交给打印器的节点要活过整次打印**：`.materialize()` 出来的临时节点要先存进局部变量再传。释放之后新节点可能分到同一地址，命中另一个节点的片段。

## 委托给上游与拼写选项

少数节点交给上游 `Node.print(using:)` 印，选项是 `DemangleOptions.default.union(spellingOptions)`：`spellingOptions` 由 `NodePrintable` 的扩展从 Context 换算成 `DemangleOptions.interfaceSpellingOptions` 里的那几项，模块选择器和 `any` 才能到达这些名字。向 opaque resolver 要约束文本时同样带上 `spellingOptions`。

`any` 在已经写了关键字的位置不再加：`any P.Type`、`any P<Int>` 里的约束经 `TypeNodePrintable.printExistentialConstraint(_:parenthesizesComposition:)` 印，各个 `printProtocolList…` 收到 `spellsAnyKeyword: false`；多个协议组合在 metatype 关键字下加括号（`any (P & Q).Type`），否则 `.Type` 只绑到 `Q` 上（[0092-existential-any](../../../Evolutions/0092-existential-any.md)）。

## 四个具体打印器

| 打印器 | 声明节点 | 自己多做的事 |
|---|---|---|
| `TypeNodePrinter` | 任何类型节点 | 只印类型；`isProtocol` 让首个泛型参数写成 `Self`。`SwiftDeclarationPrinter.printThrowingType` 与 `typeDemangleResolver` 都用它 |
| `FunctionNodePrinter` | 函数、allocator 等 | `func` / `init` 的声明形态；`init?` / `init!` 的失败性按 initializer 自己的结果判断。参数与效果由函数类型层印 |
| `VariableNodePrinter` | 变量 | 存储且没有写 accessor 时印 `let`，否则 `var`；计算属性印 accessor 块 |
| `SubscriptNodePrinter` | 下标 | 参数与 accessor 块 |

四者都有 `Semantic…NodePrinter` 这个 typealias（`Target` 取 `SemanticString`），对 `NodePrinterTarget` 泛型，纯文本 target 印出相同文本。函数、变量、下标三个打印器的声明节点集合放在文件级常量里：泛型类型不能有静态存储属性，而每次访问都重建 `Set` 的计算属性约慢四倍。

`AccessorBlockKeywords` 决定 accessor 块：`{ get }`、`{ get set }`，或 SE-0507 的 `{ borrow }`、`{ borrow mutate }`；有 SE-0400 init accessor 时前面多一行 `init`。声明了 `borrow` / `mutate` 时由它们决定整个块，旁边的 getter / setter 是编译器为满足协议合成的，不盖掉它们。

`MemberDeclarationNodePrintable` 在遇到 `static` 包装时按 `isClassMember` 写 `class` 或 `static`：符号本身分不出两者，这个布尔值来自模型（vtable method descriptor 判据，见 [ClassMemberKeywordRecovery.md](../../ClassMemberKeywordRecovery.md)）。走到不认识的包装时抛 `MemberDeclarationPrintError.unsupportedNode`，由 `SwiftDeclarationPrinter` 的成员级 catch 接住，只丢这一个成员。

## 契约与陷阱

- **没有 `case` 的 node kind 印成空串**：五层都返回 `false` 时 `dispatchPrintName` 什么都不写，不报错，输出变成 `Foo<>`、一个光秃秃的 `-> `、`var x: ` 这种残缺 Swift。新的 kind 要么加 `case`，要么证明它从不出现在类型位置。判据与 allowlist 见 [PrinterNodeKindParity.md](../../PrinterNodeKindParity.md)。
- **节点要活过整次打印**（见上文缓存一节）。
- **会让同一节点印出不同文本的状态要进缓存判断**，或者走 `NodePrintOptions`。
- **拼写选项在构造时定死**：不要在打印中途改 Context 里的这三项。
- **不要把带模块的名字当文本写**：限定名一律作为节点经这一层印出；规则的完整说法在 [`SwiftDeclarationPrinter`](SwiftDeclarationPrinter.md#带模块的名字不许当文本写)。

## 测试

| 套件（`Tests/SwiftPrintingTests/`） | 钉住什么 |
|---|---|
| `NodeKindParityTests.noTypePositionKindRendersEmpty` | 在本机 cache 的 SwiftUI 上，找出本模块印成空串、上游印得出来的 node kind；allowlist `nonTypePositionKinds` 只许缩短 |
| `NodePrinterTests` | 四个打印器的基本形态与 `final` / `override` / `class` / `static` 的组合 |
| `PackExpansionRenderingTests` | `each` / `repeat` 在函数与字段上的写法，一个展开下的标量与多个 pack |
| `InitializerFailabilityPrintingTests` | `init?` 跟随 initializer 自己的结果类型 |
| `RecordingPrinterTargetTests` | 纯文本 target 与 `SemanticString` 印出同样的文本 |
| `EnumCaseRenderingParityTests` | dump 与 interface 两条路径印出的 enum case 相同 |

`SwiftInterfaceTests` 的 `ModuleSelectorInterfaceTests`、`ExistentialAnyInterfaceTests` 在整份 interface 上检查拼写选项到达每个名字。

## 相关文档

- [SwiftPrinting.md](../SwiftPrinting.md)：所属模块的总结。
- [`SwiftDeclarationPrinter`](SwiftDeclarationPrinter.md)：唯一的 `NodePrintableDelegate`，也是建这些打印器的地方。
- [PrinterNodeKindParity.md](../../PrinterNodeKindParity.md)、[ClassMemberKeywordRecovery.md](../../ClassMemberKeywordRecovery.md)、[OpaqueReturnTypeResolution.md](../../OpaqueReturnTypeResolution.md)。
- 演进提案：[0034](../../../Evolutions/0034-interface-printer-node-kind-parity.md) node kind 对齐 · [0035](../../../Evolutions/0035-node-printer-declaration-layer-and-context-roles.md) 声明层与 Context 角色 · [0064](../../../Evolutions/0064-module-selectors.md) 模块选择器 · [0092](../../../Evolutions/0092-existential-any.md) `any` 关键字。
