# `ClassDumper`

> 类型参考文档（type reference），属于 [SwiftDump 模块](../SwiftDump.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftDump/Dumper/ClassDumper.swift`、`ObjCMemberRendering.swift`、`Dumpable/Class+Dumpable.swift`。

## 它是什么

`ClassDumper<MachO>` 是类与 actor 的 dumper，遵循 [`TypedDumper`](TypedDumper.md)，`Metadata` 是 `ClassMetadataObjCInterop`。它比结构体和枚举的 dumper 多出三块：vtable（自己的方法、override、default override 三张表），能从 vtable 推出的关键字（`final`、`class`、`dynamic`、`distributed`），以及 Swift 类在 ObjC 一侧的事实（祖先链、采纳的 ObjC 协议、方法表上的 selector）。

## 用法与生命周期

经 `Class.dump(using:in:)` 进来，或经 `TypeContextWrapper.dumper(using:metadata:in:)` 带着特化 metadata 进来（见 [`TypedDumper`](TypedDumper.md#特化-metadata-怎么进来)）。`body` 的顺序就是输出顺序：

```text
body
├─ private-declaration source-file comments
├─ @objc(Name) / @_objcRuntimeName(Name)       // SwiftClassObjectIndex.customObjCClassName
├─ declaration                                  // @Observable? distributed? actor/class, name, generics, superclass
├─ "ObjC ancestor chain: …" / "ObjC protocols: …"
├─ fields                                       // final recovery for stored vars
├─ methodDescriptors                            // own vtable slots
├─ methodOverrideDescriptors                    // override slots
├─ methodDefaultOverrideDescriptors
├─ memberSymbols per MemberKind                 // + export status, ObjC member comments
├─ objcThunkMemberSymbols                       // "[ObjC Thunk] …"
└─ methodDescriptorMemberSymbols                // "[Method] …", the Tq-only members
```

## vtable 槽位的成员归属

自己的 vtable 槽位按证据强弱取名字（提案 [0020](../../../Evolutions/0020-vtable-slot-attribution-via-method-descriptor-symbols.md)）：

1. 描述符自己的 `Tq` 符号（`attributedMemberNode(in:)`）。每个成员一个、在描述符自己的地址上，identical code folding 碰不到它。
2. 退回实现地址上的符号，经 `validNode(for:visitedNodes:)` 挑第一个**直接声明上下文**就是本类、且还没被认领的。比的是直接上下文而不是树里第一个 class 节点：嵌套类型的成员（`GraphHost.Data.graph.modify`）用后者会被认成外层类的成员，而 folding 之后一个地址上全是不相干的符号。

两条都没有时印 `sub_…` 形式的地址；实现为空且没有名字时印 `<unnamed vtable slot>`。实现为空的槽位是被删成员留下的 ABI 墓碑，先印 `deletedMethodSlotComment`；没有 `Tq`、实现地址上又有多个符号时，先印 `ambiguousAttributionComment`，说明下面的名字只是候选。

**override 槽位反过来只走实现地址。** override 描述符没有 `Tq` 符号，它指向的父类描述符命名的是父类的成员；`dumpMethodDeclaration` 因此刻意不查 `Tq`，否则 `override ResilientChild.init()` 会被改名成 `override ResilientBase.init()`，还丢掉 vtable thunk 的细节。override 的槽位号由 `ParentClassVTableCache` 到父类 vtable 里查。

三张表各自用一个 `OrderedSet<StructuralNodeReferenceKey>` 记已认领的节点，一个节点只给一个槽位。

**槽号有两种起点。** 父类来自开了 library evolution 的模块时，描述符里的 `vTableOffset` 从本类自己的成员起算，加上父类那一段的长度才是 metadata 里的槽号（`GenMeta.cpp` 写的是 `getRelativeVTableOffset()`）。`VTableStart` 照运行时的算法沿父类描述符把那一段加出来（`Class.immediateMembersOffsetInWords(in:)`），不读运行时算好存下的那个字：它在类第一次被用到之前是空的，同一个镜像前后两次打印会不一样。进程内与 dyld cache 里父类读得到；单独的文件只有父类的名字，这时注释带上 `relative to the class's own members`，不把相对值当槽号印。override 占的是声明该方法的那个类的槽位，起算点也是那个类的成员，注释写 `relative to the overridden class's own members`；同一个类里两种注释下的同一个数不是同一个槽位。模型上对应 `vtableOffsetBase`。

## 从 vtable 推出的关键字

- **`final` 字段**（提案 [0006](../../../Evolutions/0006-final-keyword-and-lazy-accessor-type-recovery.md)）：一个存储 `var` 有访问器符号、而访问器不占 vtable 槽位，才印 `final`。占槽位的证据有两路，描述符的实现符号和本类的 `Tq` 符号（后者不受 folding 影响）。证据缺失时一律不标：actor、没有 vtable 头、符号被剥、`@objc` 成员（经 ObjC 运行时派发，可被 override）、SE-0400 init accessor（从不派发）。与模型路径 `TypeDefinition.index` 用同一套规则。
- **`class`**：vtable 里不是实例成员、又不是 `init` 的，就是 `class` 成员；**`dynamic`** 读描述符标志。
- **`distributed`**：本类的 `distributedThunk` 符号里的函数节点集合；类上有任何一个就印 `distributed actor`，方法节点在集合里就印 `distributed func`。
- **`@Observable`**：`ObservableMacroRecognition.isObservableClass` 认出宏展开的类时印在头部；dump 保留宏生成的全部成员，只说明是哪个宏生成的（提案 [0093](../../../Evolutions/0093-observable-macro-folding.md)）。

## ObjC 一侧

- 头部上方的 `@objc(Name)` 来自 `SwiftClassObjectIndex.customObjCClassName`（提案 [0052](../../../Evolutions/0052-objc-custom-class-name.md)）。
- 头部下面的祖先链来自 `ObjCMembers.table(forSwiftClassQualifiedName:in:)` 的 `hierarchy`，链断了会写明断在哪（提案 [0047](../../../Evolutions/0047-objc-ancestor-override-recovery.md)）。采纳的 ObjC 协议来自 `ObjCProtocolAdoptionIndex`，被某个 Swift 遵循蕴含的标 `(implied by a Swift conformance)`（提案 [0079](../../../Evolutions/0079-swift-declared-objc-protocols.md)）。
- 成员行尾的 `overrides -[…]` / `@objc -[…]` 注释由 `ObjCMemberRendering.memberComment(for:)` 拼，按成员符号名或分配器符号名在方法表里查（提案 [0048](../../../Evolutions/0048-objc-member-selector-recovery.md)）。**只按 selector 名字推出的第三层 override 在 dump 里总是印**（`ObjCMemberRendering.inferredOverrides`），因为注释写出了证据种类，读者分得清；interface 只能用 `override` 关键字表达，所以要宿主开 `infersObjCOverridesFromSelectorNames` 才用。
- 只剩 `@objc` thunk 的成员单独成组（`[ObjC Thunk] …`），只列成员自己的实现、`Tm` 合并体、初始化器的分配入口都不存在的那些（`isOnlySymbolOfItsMember`），否则同一个成员会印两次（提案 [0077](../../../Evolutions/0077-thunk-only-objc-members.md)）。

## 导出状态注释

`printExportStatus` 打开时，未导出的成员加注释。豁免与 interface 路径一致（提案 [0008](../../../Evolutions/0008-interface-header-and-export-status-annotations.md)）：override 的成员符号（外部调用方链接的是父类的 dispatch thunk；哪些成员是 override 由 `OverrideAttribution` 认，不比对描述符地址上的符号名，那里可能是 vtable thunk、async function pointer 或折叠进来的别的成员；本类给它另开了 vtable 条目的不豁免）、有 `To` thunk 的 `@objc` 成员、方法表认出或名字推出的 ObjC 成员。`[Method]` 组的行是 `Tq` 数据符号，查导出前先去掉 `Tq` 后缀，按实现名查派生符号。

## 访问级别注释

`printAccessLevel` 打开时，类的头、字段与每个成员行上面多一行 `// access: …`，写级别和依据。三个 dumper 共用 `DumpedTypeAccessLevels`；类另外交给它四样东西：覆写的与可能是覆写的成员符号、只对应一个函数的 vtable 槽位、方法表认出或名字推出的 ObjC 成员（与上一节的豁免相同），以及 method descriptor——剥掉符号的镜像里，字段的访问器只能从 `Tq` 的名字找回来。

## 契约与陷阱

- 按名字查成员、`final` 的两组证据，都带上下文节点（`…(of:for:node:in:)`）：同名 private 类型共用一个打印名的桶（issue #115），`final` 的判定也会串。
- 类级别成员的 vtable 槽位，关键字由描述符给出（`class` / `class func`），打印成员名之前先去掉 demangle 树里的 `static`（`removingStatic(from:)`）；少了这一步会印成 `class func static …`（issue #140）。vtable 之后按种类列出的成员没有描述符关键字，`static` 照留。
- `vtableAccessorFieldNames` 与 `storedAccessorFieldNames` 用 `first(of: .variable)` 整树搜变量名。成员树的第一个子节点是上下文，局部类型的上下文可能是声明它的 getter，这里理论上会拿到外层变量的名字；没见过触发它的用例，改这里时注意。
- `ProtocolConformanceDumper` 和 `ProtocolDumper` 的归属走 `SwiftSymbolIndexStore.symbols(for:ownedBy:…)` 的分组；override 表的行取 `OverrideAttribution` 的结果，说不准是谁的印成 `sub_<地址>` 并注明折叠了几个符号；default override 的行只认 `Twd` 那个桩；`ClassDumper.validNode` 仍是逐个 demangle 再打印比较，输入是一个地址上的符号，量小，但不要拿它去扫整张表。

## 测试

| 套件（`Tests/SwiftDumpTests/`） | 钉住什么 |
|---|---|
| `VTableSlotAttributionTests` | folding 后每个槽位仍是自己的成员；嵌套类型的成员不占外层类的槽位 |
| `TypeLevelVTableSlotKeywordTests` | 类方法、类属性、`async` 类方法与实现被删的槽位都只印一次关键字；成员列表里的 `static` 照留 |
| `GraphHostVTableAttributionTests` | 模拟器 SwiftUICore 上 folding 的槽位与 `Tq` 符号一致、被删的槽位标成墓碑（无模拟器 runtime 时跳过） |
| `ExportStatusDumpAnnotationTests` | override 与 `@objc dynamic` 的实现符号豁免、`[Method]` 行仍会标注、默认不标 |
| `OverrideExemptionDumpTests` | 经 vtable thunk 与 async function pointer 派发的 override 一样豁免、折叠到同一地址的别的成员不豁免、有自己 vtable 条目的 override 照标并按那一条判级别、override 表的行不印折叠进来的别的成员 |
| `ObjCMemberDumpTests` | 祖先链、override 的 selector、链断时的写法、只按名字的推断、剥掉 thunk 后仍能命名 selector |
| `ThunkOnlyObjCMemberDumpTests` | 只剩 thunk 的成员从 thunk 列出、有 Swift 入口的不重复列 |
| `CustomObjCClassNameDumpTests` | 改名类的 `@objc(Name)` 与原生类的运行时名属性 |
| `ObservableMacroDumpTests` | `@Observable` 头部在各种构建下都印出、跟随拼写选项 |

## 相关文档

- [SwiftDump.md](../SwiftDump.md)、[TypedDumper](TypedDumper.md)。
- [ObjCMemberRecovery.md](../../ObjCMemberRecovery.md)、[ThunkOnlyObjCMembers.md](../../ThunkOnlyObjCMembers.md)、[DescriptorOnlyVTableMembers.md](../../DescriptorOnlyVTableMembers.md)、[InterfaceHeaderAndExportStatusAnnotations.md](../../InterfaceHeaderAndExportStatusAnnotations.md)。
- [SwiftThunkAnalysis.md](../SwiftThunkAnalysis.md)：`ObjCMembers` 的方法表与三层归属。
