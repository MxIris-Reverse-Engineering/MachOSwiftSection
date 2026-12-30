# TypeRelationships 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 来历与取舍见提案 [0126-type-relationship-queries](../../Evolutions/0126-type-relationship-queries.md)。

## 模块定位

TypeRelationships 回答「类型之间是什么关系」：一个类继承谁、谁继承它，谁遵守一个协议，一个协议细化哪些协议。答案跨镜像，也跨 Objective-C 与 Swift 的边界。

它分两层：

- **表**：一个镜像自己的 metadata 说了什么。Swift 一侧是本模块的 `SwiftRelationshipTable`，Objective-C 一侧是 MachOObjCSection 的 `ObjCRelationshipTable`（`ObjCInterfaceIndexer` 用 `recordsRelationships: true` 建，`prepare()` 之后从 `relationshipTable` 取）。
- **图**：`RelationshipGraph` 按镜像路径收着这两种表，查询时逐镜像问。

表和图都是只装名字的值类型，不留节点、定义与索引器。宿主因此可以建完一个镜像的表就放掉它的索引，也可以取一份图的副本慢慢查，期间载入的镜像不影响结果。

上游：`SwiftIndexing`（类型与协议的清单、`ClassInheritanceTable`、`MangledNameTable`、遵守记录）、`SwiftObjCInterop`（`SwiftClassObjectIndex` 给出 Swift 类的 runtime 名，`SwiftClassWithoutClassObjectIndex` 给出没有 class object 的类在 Objective-C 一侧的名字与采纳的协议）、MachOObjCSection 的 `ObjCIndexing`。它不依赖打印与特化。

## 从哪读起

1. 读 `RelatedType`：结果和查询都用它表示一个类型，四个字段的含义是后面一切的前提。
2. 想知道某条关系从哪读来，看 `SwiftRelationshipTable+Builder.swift` 的 `recordRelationships(of:)`，五步各读一种来源。
3. 想知道「同一个类型的几种样子怎么认成一个」，看 `RelationshipGraph+Identity.swift`。
4. 想知道一个名字怎么找到类型，看 `RelationshipGraph+Names.swift` 的 `types(named:)`。
5. 想知道一棵树怎么走出来，看 `RelationshipGraph+Trees.swift`，再对照下面的「走查规则」。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 结果类型 | `RelatedType.swift`、`RelationshipNode.swift` | 种类、名字、限定名、声明它的镜像；树节点；每层的排序规则 |
| Swift 关系表 | `SwiftRelationshipTable.swift` | 表的存储与查询；对外只公开两种语言的配对，关系查询供图使用 |
| 表里的类型 | `RelatedTypeCatalog.swift` | 一张表提到的每个类型只存一份，关系只存它的位置 |
| 建表 | `SwiftRelationshipTable+Builder.swift` | 从一个 `prepare()` 过的 `SwiftDeclarationIndexer` 读声明、父类、遵守、协议细化、配对，以及没有 class object 的类在 Objective-C 一侧的事实 |
| 图的增删 | `RelationshipGraph.swift` | 按镜像路径排序存放，一种语言一张表 |
| 名字索引 | `RecordedNameIndex.swift` | 一个名字在哪些镜像的表里有记录；查询只问这些镜像 |
| 身份 | `RelationshipGraph+Identity.swift` | `representative(of:preferring:)`、`counterpart(of:)`、协议拷贝的选择 |
| 查名 | `RelationshipGraph+Names.swift` | `types(named:)` |
| 一层与继承链 | `RelationshipGraph+Queries.swift` | `directSubclasses(of:)`、`conformers(to:)`、`superclassChain(of:)` |
| 树 | `RelationshipGraph+Trees.swift`、`RelationshipWalkPath.swift` | `ancestors(of:)`、`refinedProtocols(of:)`、`descendants(of:)`；从起点到当前类型的路径 |
| 一个镜像的类型列表 | `DeclaredType.swift` | `declaredTypes(inImageAt:)`：两种语言合并，每个类型一次，带嵌套与分类 |
| 声明镜像 | `RelatedType+DeclaringImage.swift` | `declaringImage(among:)`：按导出表回答哪个镜像声明了一个类型 |
| 裁剪 | `RelationshipGraph+Scope.swift` | `nodes(_:leadingInto:)`：只留某些镜像的类型和通向它们的节点 |

## 关键契约

### 名字

- **`name` 是标识，`qualifiedName` 给人看**。Objective-C 类型的两个字段都是 runtime 名；Swift 类型的 `name` 是 `mangleAsString(_:)` 的写法，不带 `$s`。
- **没有镜像声明的 Objective-C 父类用 runtime 名**（`NSOperationQueue`），不带导入模块 `__C.`。
- **remangle 不了的 Swift 名字拿限定名顶替**，所以父类仍留在继承链里，只是按 mangled 名查不到它。
- **协议之间的关系按 mangled 名对应**。遵守记录、细化记录与声明分别从不同镜像读出，`NodeReference` 不能跨 store 比较，不作键；限定名分不清同一镜像里两个同名的私有协议（macOS 27.2 的 SwiftUI 有这样的名字，例如两个 `RootRendererHost`），只在 mangled 名没有任何镜像声明时才用，见「走查规则」。
- **绑定了泛型实参的父类记两个键**：绑定后的名字与泛型类本身的名字。`superclass(ofClassNamed:)` 给的是泛型类本身，那才是类型清单里有的名字。

### 表

- **一张表只说自己的镜像**。关系里提到别的镜像的类型时，`RelatedType.imagePath` 为 `nil`，由图去找谁声明了它；子 indexer 的内容不进表。
- **配对经 descriptor，不经名字**。Swift 类的 class object 就是它的 metadata，指向 nominal type descriptor，`@objc(自定义名)` 的类因此也配得上。泛型类和有泛型祖先或 resilient 父类的类没有 class object，配不上：`objcClassName(ofSwiftClassNamed:)`、`swiftClassName(ofObjCClassNamed:)` 与 `counterpart(of:)` 对它们都答 `nil`，宿主据此决定有没有 Objective-C 一面可看。
- **没有 class object 的类由 Swift 表记下它采纳的 Objective-C 协议和它在 Objective-C 一侧的名字**。采纳 Objective-C 协议不留 Swift 遵守记录，写在类数据（`class_ro_t`）里；类有 resilient 祖先时，同一模块里的 extension 采纳的不进类数据，编成一个指向类的 class stub 的分类，剥掉本地符号以后，只有拿 stub 的位置去对才认得出是谁的（`SwiftClassWithoutClassObjectIndex.adoptedProtocolRuntimeNamesByDescriptorOffset(in:)` 两处都读）。而 Objective-C 表有没有这些类、认不认得这种分类，取决于宿主给没给 `suppliedClasses`。由 Swift 表记，给不给答案都一样。名字是类数据里的 runtime 名（`@objc(名字)` 改过的也是它）；泛型类的类数据里没有名字，用带泛型参数的限定名（`SwiftUI.NSHostingView<A>`）。这个名字只用来认类，不是配对。（`ClassesWithoutClassObjectsTests`）
- **`@objc` 协议只在声明它的镜像里配对**。别的镜像里的拷贝不算；源码改成与 Swift 名不同的 runtime 名时，镜像里没有依据把两者对上，也不配对。
- **表按常驻内存来存，宿主会一直留着它**。每个类型在 `RelatedTypeCatalog` 里只存一份，关系存 `Position`；一种关系的全部列表首尾相接放在一个数组里（`RelatedTypeLists`），因为多数列表只有一两项，各占一个数组时头部比内容还大。`RelatedType` 在查询返回时才拼出来。`Position` 只对造它的那张表有意义，不能拿到别的表里用。建表过程（`Builder`）仍用完整的 `RelatedType`，到 `makeTable()` 才换成位置。全部内容放在一个不可变的私有对象里，表对外仍是值类型：查询会反复传递整张表，逐个复制二十多个集合的引用计数曾占祖先走查约三分之一的时间。（`RelatedTypeCatalogTests`）
- **建表整段在大栈上跑**，取消时抛 `CancellationError`；读不出的单条关系略去，不让整张表失败。

### 图

- **镜像按路径排序**，几个镜像都能回答时取第一个，所以答案与插入顺序无关。
- **查询只问记有这个名字的镜像**。每一层都要到所有镜像里找子类、分类与扩展，逐张表问的话，搜整个共享缓存时类型数和镜像数一起涨，时间成平方。`RecordedNameIndex` 随表增删，`recordedNames` 必须列出表能回答的每一种键：给表加查询时漏加键，图里的镜像就会被跳过，不报错。（`namesFollowTheTables`）
- **名字索引允许多报，不允许漏报**。它存的是名字哈希的低 32 位，两个名字偶尔会撞在一起，所以索引点到的镜像仍要由表自己确认有没有。因为会撞，移除一张表的名字时可能连带移除同一镜像另一张表的，图在移除之后要把另一张表的名字重新登记一遍。（`namesOfOneKey`、`repeatedInsertion`）
- **一个类型只有一个代表**（`representative(of:preferring:)`）：
  - 注册给 Objective-C runtime 的 Swift 类以 Swift 一面为准，模块与遵守关系都在那一面；
  - 没有 class object 的 Swift 类只有 Swift 一面，按它在 Objective-C 一侧的名字问，得到的也是 Swift 一面；
  - `@objc` 协议以 Objective-C 一面为准，采纳它的类与它细化的协议只记在 Objective-C metadata 里；图里没有 Objective-C 表时才退回 Swift 一面；
  - Objective-C 协议在每个编译时见过它的镜像里都有完整拷贝，Objective-C 写的协议看不出出自哪个镜像。先选调用方偏好的镜像，再按路径取第一个。用 Swift 声明的 `@objc` 协议例外，没有偏好时取声明它的镜像那份。
- **`counterpart(of:)` 来回走一次得到自己**，唯一的例外是别的镜像里的协议拷贝：它回到声明该协议的那个镜像。
- **两个镜像可以各声明一个同名类型，它们是两个类型**。系统缓存里 macOS 的 SwiftUI 与 iOSSupport 的 SwiftUI 就是这样，五千多个类型的 mangled 名完全相同（SwiftUICore 只有一份，两份 SwiftUI 共用）。声明它的镜像是身份的一部分，判环与同层去重也算上它（`RelationshipWalkPath.Identity`）。两种例外，各镜像的那份说的是同一个类型：Objective-C 协议的拷贝，几个镜像各自用 Swift 声明的同名 `@objc` 协议也算（macOS 与 iOSSupport 的 WidgetKit、StoreKit 里就有），因为运行时一个名字只有一个协议，采纳它的镜像也不说是谁的；从 C 导入的类型（`CGPoint`、`CGColorRef`），用到它的每个镜像都有一份描述符，宿主以 `showCImportedTypes: true` 建索引时每份都算声明。后者由建表时按节点判断（直接声明在 `__C` 模块里），不看名字的写法。两者的规矩相同：`representative(of:)` 只有一份，默认取按路径的第一份，给了偏好的镜像就取其中的；走查从手上那一份开始；`directSubclasses` 与 `conformers` 里一个类型只列一次，优先用被问类型那个镜像的。（`importedType`、`importedClasses`、`objcProtocol`）
- **`types(named:)` 三档，命中一档就不看下一档**：runtime 名或 mangled 名、限定名、类型自己的名字。每个类型只返回一次，返回的是它的代表。
  - 只被引用、没有镜像声明的类型也返回，`imagePath` 为 `nil`。类与协议分开判断，所以 `NSObject` 协议的拷贝不会挡住没被索引的 `NSObject` 类。
  - 只被扩展的类型也算被引用（`extension String` 之于 SwiftUI），没有任何关系也按名字找得到；Objective-C 类则看分类，没有采纳协议的分类也算。（`DeclaredTypesTests`、`MembersRequestTests`）
  - 类型自己的名字从节点读，不是限定名的末段：函数里声明的类型，限定名以函数签名结尾。

### 一个镜像的类型列表

`declaredTypes(inImageAt:)` 给宿主列一个镜像用，两张表合成一份：

- **每个类型一次**，`type` 是它的代表，另一面在 `counterpart`：Swift 类以 Swift 一面、`@objc` 协议以 Objective-C 一面。别的镜像用 Swift 声明的 `@objc` 协议在本镜像里的拷贝也这样配对。
- **嵌套从 Swift 表来**：表里每个声明记着外层类型的位置（四个字节，放在原来的对齐空隙里）。声明在 extension 里的挂在被扩展的类型下，前提是本镜像声明了它；扩展别的镜像的类型时，声明的类型在顶层。Objective-C 没有嵌套。
- **分类跟着类走**，类是别的镜像的就单独列在 `categoryNamesOfOtherImagesClasses`。链接器把分类并进同镜像的类，所以多半在后一处。单独的文件里，别的镜像的 Swift 类以符号出现，配得上本镜像声明的类才跟着走。
- **从 C 导入的类型与每份协议拷贝都在列**：镜像里确实有它们的描述符或拷贝，看不出出自哪里。
- **只有一张表时照样回答**，缺的是另一面才知道的。顺序不承诺，现在是 Swift 在前、只有 Objective-C 知道的在后。

### 哪个镜像声明了一个类型

`RelatedType.declaringImage(among:)` 不读 metadata、不建索引，只在候选镜像的导出表里找声明的符号：ObjC 类 `_OBJC_CLASS_$_<名>`，Swift 类型 `_$s…Mn`，Swift 协议 `_$s…Mp`（协议的 mangled 名去掉末尾的 `P`）。没有偏移的条目是转出口，不算。Objective-C 协议没有这样的符号，没有导出的类型也答不出，返回 `nil`。它只认 Swift 4.2 起的写法，Swift 3.0–4.0 的文件要先经 `upgradingSwiftMetadata()` 转写再交给它。`hierarchy` 找依赖用的就是它。

### 走查规则

查询都是同步函数，不加锁、不碰索引器、不解名字。每条规则对应 `RelationshipQueryTests` 里的用例，写在行末。

**从哪一面回答**

- **从哪一面问，答案都相同**。类与 `@objc` 协议各有两面，记录分散在两种表里：`directSubclasses` 与 `conformers` 用两面的名字查两种表，树与父类链从代表开始走。`@objc` 协议的遵守与细化只记在 Objective-C metadata 里，所以从 Swift 一面问时换到 Objective-C 一面去查。（`directSubclassesOfTheObjCSide`、`conformersOfAnObjCProtocol`、`refinedProtocolsOfAnObjCProtocol`、`descendantsOfAClass`）
- **给定某个镜像里的协议拷贝时从那一份开始**，不换成代表，因为调用方已经选过了。（`protocolCopies`）
- **图里没有镜像声明的类型照样按名字回答**：`imagePath` 为 `nil` 或指向图外的镜像时，子类、遵守者、后代，以及图里的镜像给它加的协议，仍从已有的表里查。宿主会拿别处的类型来问「我这些镜像里谁继承它」。这时只有给定的那一面的名字可用，另一面的名字要靠声明它的镜像配对。（`typesOutsideTheGraph`、`categoryOnAnUndeclaredSwiftClass`）
- **没有 class object 的类，两个方向都有它采纳的 Objective-C 协议**，不论 Objective-C 表里有没有这个类，协议写在类声明上还是同一模块的 extension 上，也不论本地符号剥没剥。（`ClassesWithoutClassObjectsTests` 的 `conformers`、`ancestors`、`suppliedClasses`、`extensionsOfTheSameImage`）
- **两个私有泛型类在 Objective-C 一侧同名时**（都叫 `Module.Homonym<A>`），`types(named:)` 两个都返回；只有这个名字的问法取第一个；Objective-C 表只留得下其中一个、也不说是哪一个，所以记在这个名字下的关系不进列表，由 Swift 表各列各的。（`classesOfOneName`、`suppliedClassesOfOneName`）
- **没有 class object 的类，父类与采纳的协议以 Swift 表为准**；Objective-C 表里同一个类的记录（宿主给了 `suppliedClasses` 才有）只在图里没有它的 Swift 表时才用。那份记录里的父类若由别的镜像声明，写的是 Swift 限定名（`SwiftUI.DefaultLayoutViewResponder`），不是 runtime 名；当成 runtime 名，按限定名就会查到一个没有镜像声明的 Objective-C 类。判断只看类在 Swift 表里的登记，不看名字的写法。（`declaredSuperclass`、`undeclaredSuperclass`）

**列表里有谁**

- **找不到 Swift 一面的 Swift 类不进列表，留在祖先链里**。列表少一条只是少一条；链断一层，上面的全都没了，所以祖先链退回 Objective-C 一面。（`classesWithoutASwiftSide`）
- **别的镜像用分类或 Swift 扩展加上的遵守也算**，两个方向都有：（`conformancesOfAnotherImage`、`categoryOnAnotherImagesClass`、`categoryOnAnotherImagesSwiftClass`、`conformersAndAncestorsAgree`）
  - `conformers` 里，记录指的类型不在记录所在的镜像时，到图里找声明它的镜像；都没有就按名字列出，`imagePath` 为 `nil`。记录在被搜的镜像里，丢掉等于瞒报。
  - `ancestors` 的每一层先列声明镜像记录的协议，再按路径列其他镜像加的。同一层里一个协议只列一次，哪怕类自己采纳、几个分类又各加一次。
  - Objective-C 类也有 Swift 遵守（`extension NSDate: Marking`），按 runtime 名记在 Swift 表里。
- **单独的文件里，分类以符号指别的镜像的 Swift 类**：一般是 metadata 符号（`_$s…CN`），有 resilient 祖先的类是 class stub 的符号（`_$s…CMs`）。有镜像声明就用它；没有时，记录镜像的 Swift 表若也提到这个类，就用那里的名字；再没有就不列，符号不能当成类名交出去。已加载的镜像里读到的是 runtime 名，照列；class stub 在内存里没有名字，类名来自分类自己的本地符号（`__CATEGORY_…`），剥掉本地符号的镜像里这样的分类读不到。（`categoryOnAnUndeclaredSwiftClass`、`categoriesOfAnotherImage`、`categoriesOnUndeclaredClasses`）
- **类的子类从 class object 与 Swift metadata 两处读，合起来去重**。泛型 Swift 类没有 class object，只有 Swift 表里有它。（`genericSubclassOfAnObjCClass`）
- **遵守子协议不算遵守父协议**，不向上推导。（`conformanceIsNotDerived`）
- **同一镜像里限定名相同的几个私有协议各算各的**：祖先、遵守者、细化、后代都按 mangled 名认，判环也是。实例是 macOS 27.2 的 `SwiftUI.NSHostingView`，它分别遵守两个都叫 `RootRendererHost` 的私有协议。（`protocolsOfOneQualifiedName`、`protocolRefiningItsHomonym`）
- **记录里的协议 mangled 名没有任何镜像声明时，才按限定名找**，两个方向用同一条规则。限定名对应几个协议时只取一个（最后声明的那个），不会把它们又并到一起。（`protocolFoundByQualifiedName`）

**走到哪为止**

- **只剪同一条路径上重复的类型**：同一个协议从两条路径走到，两处都保留；一条路径上又遇到自己才是环，只有损坏的镜像才有。（`protocolOnTwoPaths`、`cycles`）
- **最多往下 64 层**，防损坏的镜像。（`depthLimit`）
- **任务取消时抛 `CancellationError`**，每下一层查一次，不返回走了一半的结果。（`cancellation`、`cancellationDuringAWalk`）

**父类从哪读**

- **Swift 表没有给出父类时，退到类的 Objective-C 一面去问**：Swift 的父类引用可能读不出，而 class object 里照样记着父类，不退的话这个类看起来像根类。（`superclassOfTheClassObject`）

**没有镜像声明的父类**

- `superclassChain` 用最后一个有声明的类的 class object 补齐上面几层：每个 class object 都指向父类的 class object，不管那个镜像有没有索引。补出来的层如果有镜像声明，就是那个镜像的类。Swift 自己的根类 `_TtCs12_SwiftObject` 不算。没有 class object 的类补不了，单独的文件也只读得到最近的一个名字。（`levelsAboveAnUndeclaredSuperclass`）
- `ancestors` 在这样的父类处结束，不补上面几层；它底下只有图里的镜像给它加的协议。

**名字指向哪个镜像**

- **镜像 I 的记录提到类型 T，指的是 `declaration(of: T, referencedFrom: I)`**：I 自己声明了就是它的，否则按路径取第一个。每个查询都用这一条判断一条记录说的是不是被问的那个类型：子类、遵守者、细化它的协议，以及祖先树里别的镜像加上的遵守。所以 `X` 的每个直接子类，父类链第一层就是 `X`，两个方向在两个镜像声明同名类型时也一致。Swift 自己的根类 `_TtCs12_SwiftObject` 往上不算父类，往下也就没有子类。（`TwinImagesTests`、`categoryOnAHomonymousClass`、`protocolsOfOneMangledName`）
  - 被问的类型先按同一条规则认：给了图里的镜像就是那一份，没给或给了图外的镜像就取第一份；图里没有镜像声明它时按名字回答。
  - **自己不声明 T 的镜像一律落到路径最小的那一份**，可能与它实际链接的不是同一份，因为图没有依赖信息。例如只链接 iOSSupport 那份 SwiftUI 的镜像，它给 `SwiftUI.DatePicker` 这类两份都声明的类型加的遵守，会算在 macOS 那份上。
- 协议拷贝另按镜像挑选：先找记录它的镜像自己有没有，再看查询限定的镜像，最后按路径取第一个，所以答案与镜像插入顺序无关。协议的每个节点各用自己的镜像往下找：类下面的协议看类的镜像，协议拷贝细化的协议看那份拷贝的镜像。（`protocolCopies`、`protocolCopyChoice`、`answersDoNotFollowInsertionOrder`）
- 单独的文件里，父类是别的镜像的 Swift 类时，class object 绑定的是那个类的 metadata 符号（`_$s…CN`），不是 runtime 名。图从符号里取出 mangled 名找 Swift 一面，反过来找子类时两种名字都查。dyld cache 与已加载的镜像没有这种情况。（`directSubclassesOfTheObjCSide`、`superclassChain`）
- 裁剪时，落在范围外的协议拷贝先换成范围内按路径的第一份，再判断留不留，因为一个镜像带着拷贝就算有这个协议。C 类型也这样，有描述符就算。（`scopedNodes`、`scopedProtocolCopies`、`importedClasses`）

**顺序**

- 子类、遵守者、后代的每一层按限定名排序，不分大小写，同名再比原文。
- 祖先树与细化的协议保持 metadata 里的记录顺序：先是声明镜像的 Swift 遵守、类自己的 Objective-C 采纳、同镜像分类加的，再是其他镜像加的（按路径，每个镜像内同样先 Swift 后 Objective-C），父类在最后。这个顺序排序之后就找不回来了，宿主要按别的次序显示可以自己排。

## 测试锚点

`Tests/TypeRelationshipsTests/`，用 `TypeRelationshipsFixture` 现编的两个镜像，与语言边界有关的用例在两种读取器（文件与已加载镜像）上各跑一遍：

- `SwiftRelationshipTableTests`：建表后索引器可以释放、取消时抛错、五种来源各自的内容、配对。
- `RelatedTypeCatalogTests`、`RecordedNameIndexTests`：两种紧凑存储各自存进去与取出来一致，不需要镜像。
- `RelationshipGraphTests`：插入与移除、三档查名、只被引用的类型、代表与配对来回。
- `ClassesWithoutClassObjectsTests`：没有 class object 的类，用 `ClassImage` 的三个镜像（一个开了 library evolution），每条在给与不给 `suppliedClasses` 两种情形下各跑一遍。
- `TwinImagesTests`：两个声明同名类型的镜像与一个只引用的镜像（`TwinImage`），Swift 与 Objective-C 各一组；`expectDirectionsToAgree()` 在全部类型上核对两个方向。
- `DeclaredTypesTests`：类型列表的每条规则；再拿系统 cache 里的镜像，核对列表条数等于类列表、协议列表、类型记录与协议记录之和减去配对数。
- `DeclaringImageTests`：在系统 cache 的全部镜像里找三个类型，转出口不算，协议与没有导出的类型返回空。
- `RelationshipQueryTests`：上面「走查规则」的其余各条。环、深度上限与退回限定名用手填的表，编译器写不出那样的镜像；分类用 `CategoryImage` 的三个 Objective-C 镜像，其中同镜像的分类靠链接选项留着不并进类里。

## 相关文档

- [SwiftIndexing.md](SwiftIndexing.md)、[SwiftObjCInterop.md](SwiftObjCInterop.md)：本模块读的两张名字表与 class object 索引。
- MachOObjCSection 的提案 [0003](https://github.com/MxIris-Reverse-Engineering/MachOObjCSection/blob/main/Documentations/Evolutions/0003-objc-relationship-tables-return-to-application.md)：Objective-C 反向表当初为什么移出库；本提案以「调用方点名才建」的形式放回。
