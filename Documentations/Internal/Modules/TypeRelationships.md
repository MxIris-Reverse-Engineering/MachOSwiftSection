# TypeRelationships 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 来历与取舍见提案 `type-relationship-queries`（落地前是 [draft-type-relationship-queries](../../Evolutions/draft-type-relationship-queries.md)）。

## 模块定位

TypeRelationships 回答「类型之间是什么关系」：一个类继承谁、谁继承它，谁遵守一个协议，一个协议细化哪些协议。答案跨镜像，也跨 Objective-C 与 Swift 的边界。

它分两层：

- **表**：一个镜像自己的 metadata 说了什么。Swift 一侧是本模块的 `SwiftRelationshipTable`，Objective-C 一侧是 MachOObjCSection 的 `ObjCRelationshipTable`（`ObjCInterfaceIndexer` 用 `recordsRelationships: true` 建，`prepare()` 之后从 `relationshipTable` 取）。
- **图**：`RelationshipGraph` 按镜像路径收着这两种表，查询时逐镜像问。

表和图都是只装名字的值类型，不留节点、定义与索引器。宿主因此可以建完一个镜像的表就放掉它的索引，也可以取一份图的副本慢慢查，期间载入的镜像不影响结果。

上游：`SwiftIndexing`（类型与协议的清单、`ClassInheritanceTable`、`MangledNameTable`、遵守记录）、`SwiftObjCInterop`（`SwiftClassObjectIndex` 给出 Swift 类的 runtime 名）、MachOObjCSection 的 `ObjCIndexing`。它不依赖打印与特化。

## 从哪读起

1. 读 `RelatedType`：结果和查询都用它表示一个类型，四个字段的含义是后面一切的前提。
2. 想知道某条关系从哪读来，看 `SwiftRelationshipTable+Builder.swift` 的 `recordRelationships(of:)`，五步各读一种来源。
3. 想知道「同一个类型的几种样子怎么认成一个」，看 `RelationshipGraph+Identity.swift`。
4. 想知道一个名字怎么找到类型，看 `RelationshipGraph+Names.swift` 的 `types(named:)`。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 结果类型 | `RelatedType.swift`、`RelationshipNode.swift` | 种类、名字、限定名、声明它的镜像；树节点；每层的排序规则 |
| Swift 关系表 | `SwiftRelationshipTable.swift` | 表的存储与查询；对外只公开两种语言的配对，关系查询供图使用 |
| 建表 | `SwiftRelationshipTable+Builder.swift` | 从一个 `prepare()` 过的 `SwiftDeclarationIndexer` 读声明、父类、遵守、协议细化、配对 |
| 图的增删 | `RelationshipGraph.swift` | 按镜像路径排序存放，一种语言一张表 |
| 身份 | `RelationshipGraph+Identity.swift` | `representative(of:preferring:)`、`counterpart(of:)`、协议拷贝的选择 |
| 查名 | `RelationshipGraph+Names.swift` | `types(named:)` |

## 关键契约

### 名字

- **`name` 是标识，`qualifiedName` 给人看**。Objective-C 类型的两个字段都是 runtime 名；Swift 类型的 `name` 是 `mangleAsString(_:)` 的写法，不带 `$s`。
- **没有镜像声明的 Objective-C 父类用 runtime 名**（`NSOperationQueue`），不带导入模块 `__C.`。
- **remangle 不了的 Swift 名字拿限定名顶替**，所以父类仍留在继承链里，只是按 mangled 名查不到它。
- **协议之间的关系按限定名对应**。遵守记录、细化记录与声明分别从不同镜像读出，限定名是三者共有的写法；`NodeReference` 不能跨 store 比较，不作键。代价是同一镜像里两个同名的私有协议会合在一起（macOS 27.2 的 SwiftUI 有四个这样的名字，AppKit 没有）。
- **绑定了泛型实参的父类记两个键**：绑定后的名字与泛型类本身的名字。`superclass(ofClassNamed:)` 给的是泛型类本身，那才是类型清单里有的名字。

### 表

- **一张表只说自己的镜像**。关系里提到别的镜像的类型时，`RelatedType.imagePath` 为 `nil`，由图去找谁声明了它；子 indexer 的内容不进表。
- **配对经 descriptor，不经名字**。Swift 类的 class object 就是它的 metadata，指向 nominal type descriptor，`@objc(自定义名)` 的类因此也配得上。泛型类和有泛型祖先或 resilient 父类的类没有 class object，配不上。
- **`@objc` 协议只在声明它的镜像里配对**。别的镜像里的拷贝不算；源码改成与 Swift 名不同的 runtime 名时，镜像里没有依据把两者对上，也不配对。
- **建表整段在大栈上跑**，取消时抛 `CancellationError`；读不出的单条关系略去，不让整张表失败。

### 图

- **镜像按路径排序**，几个镜像都能回答时取第一个，所以答案与插入顺序无关。
- **一个类型只有一个代表**（`representative(of:preferring:)`）：
  - 注册给 Objective-C runtime 的 Swift 类以 Swift 一面为准，模块与遵守关系都在那一面；
  - `@objc` 协议以 Objective-C 一面为准，采纳它的类与它细化的协议只记在 Objective-C metadata 里；图里没有 Objective-C 表时才退回 Swift 一面；
  - Objective-C 协议在每个编译时见过它的镜像里都有完整拷贝，没有哪个镜像拥有它。先选调用方偏好的镜像，再按路径取第一个。
- **`counterpart(of:)` 来回走一次得到自己**，唯一的例外是别的镜像里的协议拷贝：它回到声明该协议的那个镜像。
- **`types(named:)` 三档，命中一档就不看下一档**：runtime 名或 mangled 名、限定名、类型自己的名字。每个类型只返回一次，返回的是它的代表。
  - 只被引用、没有镜像声明的类型也返回，`imagePath` 为 `nil`。类与协议分开判断，所以 `NSObject` 协议的拷贝不会挡住没被索引的 `NSObject` 类。
  - 类型自己的名字从节点读，不是限定名的末段：函数里声明的类型，限定名以函数签名结尾。

## 测试锚点

`Tests/TypeRelationshipsTests/`，用 `TypeRelationshipsFixture` 现编的两个镜像，与语言边界有关的用例在两种读取器（文件与已加载镜像）上各跑一遍：

- `SwiftRelationshipTableTests`：建表后索引器可以释放、取消时抛错、五种来源各自的内容、配对。
- `RelationshipGraphTests`：插入与移除、三档查名、只被引用的类型、代表与配对来回。

## 相关文档

- [SwiftIndexing.md](SwiftIndexing.md)、[SwiftObjCInterop.md](SwiftObjCInterop.md)：本模块读的两张名字表与 class object 索引。
- MachOObjCSection 的提案 [0003](https://github.com/MxIris-Reverse-Engineering/MachOObjCSection/blob/main/Documentations/Evolutions/0003-objc-relationship-tables-return-to-application.md)：Objective-C 反向表当初为什么移出库；本提案以「调用方点名才建」的形式放回。
