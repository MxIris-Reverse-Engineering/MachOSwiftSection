# Accessor thunk 解析专题：`accessor function at N` 是怎么变成真实类型的

> 配套提案：[0028 离线解析不透明类型的 accessor thunk](../Evolutions/0028-offline-opaque-accessor-thunk-resolution.md)、[0029 accessor thunk 的类型构造求值](../Evolutions/0029-thunk-type-construction-evaluation.md)；按体积优化编出的 thunk（outlined helper、opaque 类型分支、re-export）见提案 [outlined-accessor-thunks](../Evolutions/0119-outlined-accessor-thunks.md)；第三方 app 与 cache 里在运行时把类型拼出来的 thunk（函数类型、元组、关联类型、ObjC 类、剥了符号的 helper 副本）见提案 [runtime-built-thunk-types](../Evolutions/0120-runtime-built-thunk-types.md)。
> 这篇是**导读**：从零讲清这个功能在做什么、为什么非得读汇编、读出来的东西怎么进输出。读者不需要懂汇编，每一段汇编都逐行翻成人话。要看当时的决策过程与备选方案，去提案；要看渲染路径的历史演进，去 [AccessorFunctionReferenceRendering.md](AccessorFunctionReferenceRendering.md)。

## 一句话

Swift 的元数据里有一类地方，编译器没有写「这个类型叫什么」，而是写了「调这个函数，它会告诉你」。离线读二进制时我们不能调函数，于是这个功能把那个函数的机器码读出来，**不执行、只推演**，算出它会返回什么类型；算不出就诚实地打 `accessor function at N`。

## 先看结果

改之前，SwiftUI 的 interface 里这一行是个裸地址，读的人一无所获：

```swift
extension SwiftUI.FeedbackGenerator: SwiftUI.ViewModifier {
    typealias Body = opaque type symbolic reference 0x….0
}
```

现在（macOS 26 的共享缓存）：

```swift
extension SwiftUI.ResolvedMenuStyle: SwiftUI.View {
    // Body is picked at run time by an availability check (SE-0360):
    //   macOS 26.0 or later: SwiftUI.ModifiedContent<SwiftUI.ModifiedContent<SwiftUI.Menu<…>, SwiftUI.AccessibilityAttachmentModifier>, SwiftUI.AllowsWindowActivationEventsModifier.Static>
    //   before macOS 26.0:   SwiftUI.ModifiedContent<SwiftUI.ModifiedContent<SwiftUI.Menu<…>, SwiftUI.AccessibilityAttachmentModifier>, SwiftUI.AllowsWindowActivationEventsModifier.Dynamic>
    typealias Body = SwiftUI.ModifiedContent<SwiftUI.ModifiedContent<SwiftUI.Menu<…>, SwiftUI.AccessibilityAttachmentModifier>, SwiftUI.AllowsWindowActivationEventsModifier.Static>
}
```

两支都在，`typealias` 那一行是最新系统上会用的那支。SwiftUI 里这样的 witness 有 17 条，现在全部解出；`dump` 里连 field record 的同类引用也解出了（`Drag.LazyItem<A>.state` 读成 `Synchronization.Mutex<Drag.LazyItem<A>.State>`）。

App 也一样。macOS 27.2 的 ControlCenter 是按体积优化编出来的，thunk 被编译器拆成了好几段（见后文「按体积优化编出的 thunk」），改之前它的 interface 有 5 行 `accessor function at N`、只有 1 组分支注释；现在 0 行、6 组。比如 `BentoBoxExpandedView.Body` 的两支读出来只差最里面一层：版本满足时是 `AllowsWindowActivationEventsModifier.Static`，不满足时是 `.Dynamic`。

第三方 app 是另一批：它们的 thunk 多半不是「版本二选一」，而是在运行时把类型一块块拼出来——函数类型、元组、关联类型、ObjC 类。宿主（macOS 27.2）上 133 个链接 SwiftUI 的第三方 app 与扩展，改之前一共 1051 处 `accessor function at N`，现在剩 2 处（Telegram 的 app 内嵌框架；TestFlight 一个 thunk 里两次调用剥了名的检查函数、三支嵌套，按首要原则不认）；比如 app 静态链接进来的 GRDB、Alamofire 里存闭包的字段，原来是占位，现在读成

```swift
var busyCallback: (@Sendable (_: Swift.Int) -> Swift.Bool)?
let migrate: @Sendable (_: GRDB.Database) throws -> ()
var httpResponseHandler: (queue: __C.OS_dispatch_queue, handler: @Sendable (__C.NSHTTPURLResponse, @escaping @Sendable (_: Alamofire.Request.ResponseDisposition) -> ()) -> ())?
```

见后文「在运行时拼类型的 thunk」。

## 问题从哪来

### 元数据里平时写的是什么

编译器为每个类型、每个字段、每条关联类型的 witness 都留了「类型名」。它不是源码里的 `Int`，而是一串编码过的名字，叫 **mangled name**（例如 `Si` 就是 `Swift.Int`）。运行时和我们的离线读取器都靠解码这串名字（demangle）知道类型是谁。这条路不需要执行任何代码，所以离线读文件也能走。

### 两种情况编译器写不出名字

有两种情况，「类型叫什么」在编译期就没有一个固定答案，或者有答案但写不出来：

1. **类型取决于运行时的系统版本**。Swift 5.7 起（SE-0360）允许 `some View` 这样的不透明返回类型在 `if #available` 的两支里返回不同的具体类型。SwiftUI 大量用这个写法。这时 `Body` 到底是哪个类型，要等到程序跑起来问过系统版本才知道。
2. **名字用到了旧系统不认识的写法**。比如一个泛型参数带 `~Copyable`。这种 mangled name 的语法是新版本 runtime 才会解码的；如果这个 framework 要向后部署到旧系统，直接写这个名字会让旧系统解码失败。

两种情况编译器的做法一样：不写名字，写一个**函数指针**——元数据里放一个字节 `0x09`，后面跟一个相对偏移，指向一个由编译器生成的小函数。运行时遇到 `0x09` 就不再解码，直接调用那个函数拿类型。这个小函数叫 **metadata accessor thunk**（下文简称 thunk）；这种引用叫 **kind-9 accessor-function symbolic reference**（`0x09` 就是 kind 9）。

离线读取器（`MachOFile`）不能执行目标二进制的代码。在这个功能之前，它只能把那个偏移原样打出来，这就是裸地址和 `accessor function at N` 的来历。

## 这个函数长什么样

thunk 都很短，几条到一百来条指令，而且只会做几件固定的事：问系统版本、查一个运行时标志、拿某个类型的 metadata、把几个类型组合成一个泛型类型、返回。下面是三段真实样本，每条指令后面的分号是人话翻译。看不懂指令本身没关系，只看翻译就够了。

### 样本一：版本二选一，再包一层（`ResolvedMenuStyle.Body`，SwiftUI）

```asm
pacibsp                            ; arm64e 的指针签名，开场例行公事
stp  x20, x19, [sp, #-0x20]!       ; 保存两个寄存器，例行公事
ldr  x19, [x0]                     ; x0 指向「泛型实参缓冲区」，取出第 0 个实参存到 x19，后面要用
mov  w0, #1                        ; 参数 1：平台编号 1 = macOS
mov  w1, #26                       ; 参数 2：主版本 26
mov  w2, #0                        ; 参数 3：次版本 0
mov  w3, #0                        ; 参数 4：补丁版本 0
bl   __isPlatformVersionAtLeast    ; 问系统：现在是 macOS 26.0 或更新吗？答案（0 或 1）回到 w0
adrp x8, … ; add x8, x8, #0x810    ; 候选 A 的 metadata 地址
adrp x9, … ; add x9, x9, #0x888    ; 候选 B 的 metadata 地址
cmp  w0, #0                        ; 看看刚才的答案是不是 0
csel x2, x9, x8, eq                ; 答案是 0（版本不够）选 B，否则选 A，放进 x2
…                                  ; 把 x19（第 0 个实参）和 x2（选中的类型）作为实参
b    ModifiedContent 的 metadata accessor   ; 跳过去让它造出 ModifiedContent<实参 0, 选中的类型>，它的返回值就是本函数的返回值
```

所以这个 thunk 的答案不是「A 或 B」，而是「`ModifiedContent<实参 0, A>` 或 `ModifiedContent<实参 0, B>`」——实测版本满足那支是 `ModifiedContent<…, AllowsWindowActivationEventsModifier.Static>`，不满足那支是 `…Dynamic`。最后那一跳很容易漏：它不是 `bl`（调用后回来）而是 `b`（跳过去不回来），叫 **tail call**。0028 第一版就是漏了它，把 A / B 本身当成了答案，报出一个真实、全限定、但错误的类型——这类错误肉眼看不出来，只有拿运行时的答案对照才能发现，后面「验证」一节会说。

### 样本二：版本二选一，两支各调一个函数（`OnModifierKeysChangedModifier.Body`，SwiftUI）

```asm
mov  w0, #1 ; mov w1, #26 ; mov w2, #4 ; mov w3, #0
bl   __isPlatformVersionAtLeast    ; macOS 26.4 或更新吗？
cbz  w0, <另一支>                  ; 答案是 0 就跳到「另一支」
bl   类型 X 的 metadata accessor    ; 满足支：拿类型 X 的 metadata
ret                                ; 返回
<另一支>:
bl   类型 Y 的 metadata accessor    ; 不满足支：拿类型 Y 的 metadata
ret
```

这里两支各自调用一个函数。函数本身在 strip 过的二进制里没有名字，但每个类型的描述符（descriptor）里记着「我的 metadata accessor 在哪」，反查一遍就知道 X、Y 是谁。

### 样本三：查运行时标志（fixture 的 `~Copyable` 字段）

```asm
adrp x8, … ; ldr x8, [x8, #…]      ; 读运行时变量 _swift_runtimeSupportsNoncopyableTypes
cbz  x8, <fallback>                ; 当前系统的 runtime 不支持 noncopyable 类型？跳 fallback
adrp x8, … ; add x8, x8, #…
add  x0, x8, #0x10                 ; 直接给出类型的 metadata 地址
ret
```

fallback 那一支通常是「用另一条旧系统认识的 mangled name 现场实例化」（调 `__swift_instantiateConcreteTypeFromMangledName`）。这个标志在任何我们关心的系统上都是「支持」，所以离线读取时把它当成 true。

## 我们怎么不执行就读出答案

离线读取器（`SwiftThunkAnalysis` 模块）分四步。

### 第一步：把机器码变成指令列表（反汇编）

从 thunk 的地址读 1024 字节，交给 Capstone（一个开源反汇编库，只启用 ARM64 后端）解码成指令，最多 160 条，遇到「函数结束」就停。什么算函数结束是个坑：ARM64e 的返回指令写作 `retab` / `retaa` 而不是 `ret`，第一版解码器不认识它，读过了函数末尾进了下一个函数；还有前面样本一里的 `b`——它跳去的地方如果是另一个已知函数，当前函数就到此为止。这两个坑都在 0029 修掉了。第三个坑是往回跳的 `b`：剥了符号的 helper 副本常把慢路径放在 `ret` 之后，最后 `b` 回快慢两路共用的收尾，这样的 `b` 不会顺序执行下去，现在也结束函数（前提同样是没有更早的分支落在它后面）；以前接着往下读，读进了下一个函数（Ducky 的 `0x1000030b0`）。

解码出来的不是 Capstone 的原始对象，而是我们自己的一小套「指令词汇表」（`ThunkInstruction`）。词汇表之外的指令有三种下场，都不是「跳过去当没看见」：条件跳转（`b.eq`、`tbz` 这类）解码时带着目标，求值器遇到就放弃这一支——唯一的例外是直行落点是 `brk` 陷阱的（arm64e 每个函数尾声验签失败就 `brk`），那时跳走是唯一活路，按跳走处理；其它不认识的指令带着「它写了哪些寄存器」，求值器把这些寄存器作废（写 `sp` 就作废整个栈模型）；给指针签名 / 验签的 `pacia` / `autda` / `xpaci` 一家保留寄存器原值，因为签过名的 accessor 指针还是那个 accessor。词汇表里有：搬数（`mov`，以及只改 16 位、保留其余位的 `movk`）、算地址（`adrp` / `add`）、读内存（`ldr`）、写内存（`str`）、比较（`cmp`）、条件选择（`csel`）、条件跳转（`cbz` / `cbnz` / `b.eq`）、调用（`bl`，以及经寄存器的 `blr`）、跳转（`b`，以及经寄存器的 `br`）、返回，以及 SIMD 寄存器按 `q` / `d` 宽度的读写（`ldr q0, [x0]`、`str d0, [sp, #0x10]`）和它与通用寄存器之间 64 位的 `fmov`（见后文「SIMD 寄存器」）。这样后面的分析层可以用手写的指令序列做单元测试，不需要真实二进制。

### 第二步：给每个调用目标起名

thunk 里每个 `bl` / `b` 都要知道「调的是谁」，否则无从推演。`MachOThunkEnvironment` 按下面的顺序认：

- **同一镜像里某个类型的 metadata accessor**：预先扫一遍 `__swift5_types`，把每个类型描述符里记录的 accessor 地址建成索引（`MetadataAccessorIndex`），地址一查就知道是哪个类型。
- **跨镜像的调用**：共享缓存里调别的 framework 不是直接跳过去，而是先跳到一小段桥接代码（stub），stub 从一个槽位（GOT 槽）里读出真正的目标地址再跳。我们解码 stub、找到槽位、读出目标，再按目标地址查它落在哪个镜像（主缓存的 image 表）、打开那个镜像查它的 accessor 索引或导出表。
- **runtime 的几个入口**按名字认：`__isPlatformVersionAtLeast`（版本检查）、`swift_getWitnessTable`（拿 protocol 的见证表）、`swift_checkMetadataState`（等 metadata 就绪，对我们来说是恒等）、`__swift_instantiateConcreteTypeFromMangledName`（按另一条 mangled name 实例化，连同它的 `V2`、`Abstract` 与 `AbstractV2` 变体）、`swift_getOpaqueTypeMetadata2` 与旧版的 `swift_getOpaqueTypeMetadata`（按 opaque 描述符取一个 opaque 类型，见后文「opaque 类型分支」），以及在运行时拼类型的那几组：`swift_getFunctionTypeMetadata*` 与 `swift_getExtendedFunctionTypeMetadata`、`swift_getTupleTypeMetadata*`、`swift_getAssociatedTypeWitness` 与 `swift_getAssociatedConformanceWitness`、`objc_opt_self` / `swift_getInitializedObjCClass` 与 `swift_getObjCClassMetadata`（见后文「在运行时拼类型的 thunk」）。`swift_getTypeByMangledNameInContext*` 四个入口也认得，但求值器不建模它们，只为了认出剥了符号的 helper 副本。
- **本镜像里、没有名字、但形状认得出的运行时 helper**：编译器给每个镜像复制一份的 `__swift_instantiateConcreteTypeFromMangledName*`，未剥符号时按本地符号认；发布的 app 剥了符号，就按指令形状认（`RuntimeHelperShapes`），兼容库链进来的 global actor 函数类型垫片也一样。见后文「剥了符号的 mangled-name 副本」与「global actor 垫片」。
- **不在任何镜像里的地址**：iOS 设备 cache 的跨镜像调用是 `bl` 到镜像之间的一段跳板——要么是读 GOT 槽的 stub，要么是 stub island（`adrp x16 / add x16 / br x16`，目标直接算出来、什么都不读，还可能再链一跳）；它的 GOT 槽也合并在镜像外的一片区域里。所以「认 stub」这一步对任何地址都做：先查本镜像索引或 cache 的镜像表，认不出就看它是不是 stub 或 island，是就对跳板的目标再认一次（最多 8 跳），认出的 accessor 记在跳板的地址名下。
- **经寄存器的调用**（`blr x3`）：看寄存器里装的是什么。从 GOT 槽读出来的值有两种：槽里已经是地址（rebase）就按地址认；槽里只有名字（bind，独立文件）就把名字按上面跨镜像的办法认成一个「函数引用」放在寄存器里。
- **认不出、但在本镜像 `__TEXT` 里的函数**：不放弃，把它的指令也解码出来交给第三步跟进去算（见「被调函数没名字怎么办」）。
- 其余认不出的：不猜，让那一支降级。

这里有一个反复踩过的坑值得单独记住：共享缓存里，`MachOSwiftSection` 用的「偏移」是 `虚拟地址 − 共享区域起始地址`，不是文件偏移。`segment.fileOffset`、`MachOFile.fileOffset(of:)`、`FullDyldCache.address(of:)` 是三套互不相同的账，混用不会报错，只会算出一个像模像样但错了几十字节的地址，最后指向隔壁 framework 的数据。同一个减法还有另一面：它对整个 cache 里的任何地址都算得出偏移，所以「这个地址在不在本镜像」不能靠它答，要按段范围判断（`ImageAddressSpace.containsAddress`，原名 `ThunkAddressSpace`，现在在 MachOKitExtensions 的 `MachOAddressResolution` 模块）——合并 accessor 那批第一版在 cache 上没解出来，就是把 rebase 出来的 libswiftSynchronization 地址当成了本镜像地址。

### 第三步：符号求值——寄存器里装的不是数，是「类型表达式」

真正执行时寄存器里放的是地址和数字。我们不执行，而是照着指令顺序走一遍，让每个寄存器和栈槽里放一个**类型表达式**（`ThunkTypeExpression`）：

| 表达式 | 意思 | 从哪来 |
|---|---|---|
| `argument(k)` | 泛型实参缓冲区的第 k 个 | `ldr xN, [x0, #8k]` 这类从参数缓冲区读出来的值 |
| `constantMetadata(address)` | 某个具体类型的 metadata，地址已知 | `adrp` + `add` 算出来的常量地址 |
| `bound(accessor, [实参…])` | 「用这些实参调这个类型的 accessor」得到的类型 | 调用一个已认出的 metadata accessor 之后，x0 里的值 |
| `instantiatedFromMangledName(…)` | 按另一条 mangled name 实例化出来的类型 | 调用 `__swift_instantiateConcreteTypeFromMangledName` 之后 |
| `witnessTable` | 一张见证表（不是类型，传参时要跳过） | 调用 `swift_getWitnessTable` 之后 |
| `opaqueType(描述符, 序号, [实参…])` | 某个声明的第「序号」个 `some` 结果，用这些实参实例化 | 调用 `swift_getOpaqueTypeMetadata2` 之后 |
| `namedByMetadataSymbol(符号名)` | 一个 metadata 数据符号所指的类型（`$sSiN` 是 `Int`，`$sytN + 8` 是 `()`） | 从按名 bind 的 GOT 槽读出、加上正确偏移的值 |
| `function(…)` | 一个函数类型：参数、结果、`async` / `throws` / `@Sendable`、isolation 等 | 调用 `swift_getFunctionTypeMetadata*` 之后 |
| `tuple([…])` | 一个元组，每个元素带可选的标签 | 调用 `swift_getTupleTypeMetadata*` 之后 |
| `associatedType(of:descriptor:)` | 某个泛型参数（或另一个关联类型）的关联类型，印出来是 `A.Element` | 调用 `swift_getAssociatedTypeWitness` 之后 |
| `objCClass(runtimeName:)` | 一个 ObjC 类，按运行时名 | 调用 `swift_getObjCClassMetadata` 之后 |

后五种是在运行时拼类型的 thunk 才有的，见后文。寄存器里还可以放一种不是类型的值：按名 bind 来的数据符号加上一个偏移（`ThunkTypeEvaluator.Value.boundDataSymbol`），`add x1, x9, #8` 只累加偏移；它什么时候变成类型，见后文「bind 来的数据符号」。

规则很朴素：`mov` 把表达式从一个寄存器搬到另一个；`str` / `ldr` 在栈槽和寄存器之间搬；调用一个 accessor 时按 ARM64 的调用约定收集实参（x1、x2、x3，超过三个从 x1 指向的栈缓冲区取），实参里的见证表按被调类型的泛型签名跳过；`ret` 或尾调用时，x0 里的表达式就是答案。

控制流也照走：函数内的 `b` 就跳过去；到已知函数的 `b` 是尾调用，等于「调它然后返回它的结果」。条件分支分两种：**能判定的**直接判定——比如样本三那个运行时标志，我们当它是 true；比较立即数也算得出来。**判定不了的**只有一种：版本检查的结果。遇到它就按两种策略各跑一遍（`BranchPolicy`：假设条件为假 / 为真），两次的结果就是 `if #available` 的两支；被判定的那条指令的种类（`cbz` / `cbnz` / `csel eq` / `csel ne`）说明哪一次对应「版本满足」。

求值器（`ThunkTypeEvaluator`）最多走 1024 步，防止死循环。

#### 被调函数没名字怎么办

编译器会把一批长得一样的函数体合并成一份（符号以 `MaTm` 结尾，demangle 出来是 `merged type metadata accessor for …`）。典型的一份是「查一下这个惰性缓存，没命中就用这个实参调这个 accessor，存回缓存」：缓存槽、实参 metadata、accessor 三样东西都变成了参数（x1、x2、x3），函数体只剩 `ldr x0, [x1]; cbz …; blr x3; stlr x0, [x19]`。SwiftUICore 里 858 个这种符号对应 260 个函数体，其中一个地址上挂着 122 个名字——所以符号名说明不了任何事，类型信息全在调用方的寄存器里。

求值器遇到一个既不是 accessor、也不是 runtime 入口、又在本镜像 `__TEXT` 里的调用目标时，就把它当成「带着现在的寄存器继续执行」：新开一个子求值器，指令换成被调函数的，寄存器表和栈模型整份复制过去，跑完后把它离开时 x0 里的值当成这次调用的结果，x1–x17 作废，x19–x28、sp 和调用方自己的栈模型保持原样（这是 ARM64 调用约定保证的）。这条规则只对开过栈帧的被调函数成立：一次也没动过栈指针的被调函数（machine outliner 拆出来的 outlined helper）是调用方函数体的一部分，它离开时的整份状态都归调用方，见后文「frameless callee：效果整份采纳」。子求值器先按调用方的分支策略跑，跑出来没类型而且它自己判定过某个条件，就换相反的策略再跑一遍，取有类型的那次（两次都没类型时，取真正离开了被调函数的那次，见后文「frameless callee：效果整份采纳」）——缓存命中那一支返回的是读不出来的缓存内容，未命中那一支才构造类型。跑出了类型、而且它判定过某个条件时，也反过来再跑一遍：两次读出不同的类型，说明被调函数在两个类型之间选，这次调用的结果按未知处理。这和分析器对无版本检查的 thunk 用的是同一条规则，见后文「没认出的选择：两遍读出不同类型」。

三个绝不：**可用性检查的调用绝不跟进**（它的结果必须保持未知，后面的 `cbz` 才轮得到策略跑两次；分析器把它的地址传给求值器。检查藏在 outlined helper 里时，跟进的是 helper，不跟的是 helper 尾调用的那个检查函数）；**同一个函数带着同样的参数不再进第二次**（递归：入口相同、而且进入时 `x0`–`x7` 与跟进栈里那一层完全相同才算；同一个 helper 带不同参数重入照常跟进，见后文「重入」）；**深度上限 4**。经寄存器的调用（`blr`）没有静态目标，分析器的单查找回退永远不会拿它当答案；被跟进的函数里发生的调用都记在进入它的那条指令名下，所以回退数调用次数时看得穿这层跟进。

顺带的好处：第二步里那条「专用 accessor 的本地符号被剥掉就走不了」的路现在也通了——剥了符号的专用 accessor 就是一个「本镜像内没名字的函数」，跟进去照样能算。

### 第四步：把表达式变回类型名

表达式要变成 demangler 的 `Node`（类型名的树）才能进渲染管线（`ThunkTypeNodeBuilder`）：

- `constantMetadata(address)`：读那块 metadata，找到它的描述符，从描述符还原类型名。只认 struct / enum / optional 三种 kind，class 的描述符不在那个位置，不猜。
- `bound(accessor, 实参)`：accessor 对应一个描述符，从描述符还原类型名，再按它的泛型参数层级把实参逐层填进去（`Outer<A>.Inner<B>` 这种嵌套要一层一层包），得到 `ModifiedContent<…, …>` 这样的节点。只有 key 参数（真正占实参位置的参数）能填，遇到非 key 参数的链拒绝。
- `argument(k)`：这是 thunk 主人的第 k 个泛型实参。它对应哪个泛型参数，要看主人的泛型上下文：参数缓冲区的布局是「每一层的 key 参数按签名顺序排，然后是见证表」，所以给 seam 传一份「每层哪些参数是 key」（`AccessorThunkOwnerLayout`），就能把第 k 个词映射成第 `(depth, index)` 个参数节点，交给既有的泛型实参替换管线换成真实实参（或未特化时打印成 `A`）。
- `instantiatedFromMangledName`：直接 demangle 那条 mangled name。
- `opaqueType(描述符, 序号, 实参)`：拼成 demangler 读 mangled name 里同一个 opaque 类型引用时得到的那个 `opaqueType` 节点，之后的实参替换与按名展开原样接手，见后文「opaque 类型分支」。
- 在运行时拼出来的五种（metadata 符号、函数类型、元组、关联类型、ObjC 类）：拼成 demangler 读同一个类型的 mangled name 时得到的那棵树，形状照运行时自己从 metadata 还原名字的 `_swift_buildDemanglingForMetadata`，见后文各小节；每一种都有测试拿真实 mangled name demangle 出的节点逐个对照（`RuntimeBuiltTypeNodeTests`）。

### 宁可不猜

整条链的原则是「宁可留占位符，不出一个真实但错误的类型」，因为后者肉眼看不出来。具体的拒绝点：调用目标认不出、`csel` 的条件码没建模、metadata 的 kind 不是 struct / enum / optional、非 key 参数的泛型链、类型实参命不了名、opaque 类型的实参分不清该放在哪一层；在运行时拼类型的那几种，flags 里任何一位认不出、标签串或描述符认不出也算（逐类见后文「在运行时拼类型的 thunk」）。没有版本检查的 thunk，一处拒绝它就留占位符；有版本检查的，任何一支被拒绝，整个 thunk 都留占位符——只读出一支时，分不清那是当前平台的类型还是旧系统的类型，印出来却是一条不带条件的 `typealias`（Eudic 的 `DictDownloadView.Body` 曾这样把 macOS 13 以前的类型印成了答案）。这条规则在 `AccessorThunkReader` 给候选起名之后统一执行，求值器的结果和单次查找回退都经过它。

## 独立文件和 cache 差在哪

上面的样本都来自 dyld shared cache。cache 里每一次跨镜像调用都已经被 dyld 解析成一个具体地址（rebase），所以第二步「给调用目标起名」只要按地址查是哪个镜像、再查那个镜像的 accessor 索引。不在 cache 里的文件不一样：第三方 app 和它内嵌的框架、iOS 26 及更早的模拟器运行时里的系统框架、我们现场编译的 fixture，它们调别的镜像时走的是一小段 stub，stub 读的 GOT 槽位里存的是一个**名字**（bind），例如 `libswiftSynchronization/_$s15Synchronization5MutexVMa`，而不是地址。从 iOS 27 beta 3 起模拟器运行时也只带自己的 `dyld_sim_shared_cache_arm64`，所以系统框架已经不需要这条路，剩下的就是第三方二进制。

2026-09-13 拿 iOS 26.5 模拟器的 SwiftUI / SwiftUICore 实测，独立文件上有三种 cache 里见不到的情况：

1. **调用目标是别的镜像里的 accessor，只有名字。** 处理办法是把名字当钥匙：先用 `MachODependencies` 按搜索路径找到根文件直接链接的那几个镜像，以及它们 re-export 的库（见下文「只链接 SwiftUI 的根：跟随 re-export」；第三方 app 通常在宿主的 cache 里找到 libswiftCore 和 SwiftUI；老模拟器运行时在它的 `RuntimeRoot` 目录树里找；iOS 27+ 模拟器在它自己的 cache 里找），在它们的导出表里查这个名字，查到就用那个镜像的 accessor 索引拿到 descriptor，后面和 cache 完全一样。搜索路径默认从文件自己的位置推断再加宿主 cache；`swift-section` 的 `--dependency-search-path` 可以手动给（模拟器里的 app 装在设备目录下、不在运行时目录里，推断不到）。找不到的名字会记在限制列表里（`calleeInUnlocatedImage`），输出保持占位。
2. **调用目标是本镜像里一个带符号的「专用」accessor。** 编译器会为某个具体实例化（比如 `Mutex<Set<String>>`）单独生成一个不带参数的 accessor，符号名就是 `type metadata accessor for Mutex<Set<String>>`。名字本身就是答案，直接 demangle 取出类型即可；只接受名字里已经绑定了全部实参的（`boundGeneric…`），没绑定的是 descriptor 自己的 accessor，归索引管。剥掉了本地符号的 App Store 二进制走不了这条路。
3. **编译器合并出来的 accessor（符号以 `MaTm` 结尾）。** 若干个长得一样的 accessor 被合成一份，真正要调的 accessor 变成了一个函数指针参数，函数体里是 `blr x3`。符号名（例如 `Optional<Any>`）和真实类型毫无关系。这一种在第二个提案里做掉了：求值器跟进那份函数体、认识 `blr`、把 GOT 里读出的 bind 名当函数引用，见上面「被调函数没名字怎么办」。SwiftUICore 里两个 `Mutex` 字段（`PlatformAccessibilitySettingsDefinition.cache`、`NamedImage.Cache.data`）就是这种，在 macOS cache 上也是同一份函数体（那里 x3 是 rebase 出来的地址，走的是同一条路）。用当前工具链也能造出这个形状：给 `swiftc` 加 `-Xfrontend -disable-concrete-type-metadata-mangled-name-accessors` 让具体类型的 `Mutex<…>` 字段走 accessor 而不是按 mangled name 实例化，三个同形的惰性 accessor 就会被优化器合并成一份 `…MaTm`（`MergedAccessorFixtureTests`）。

这次实测还抓到一个**读错**：分析器在求值器给不出某一支结果时会退回「这一支只有一次调用就取它」，但它切分支只切到两支汇合的地方，汇合之后共享的尾巴（把查到的类型塞给 `ModifiedContent` 的 accessor，用 `b` 尾调用）没算进去。cache 上求值器总能成功所以从不触发；独立文件上一触发就把中间值当答案，`OnModifierKeysChangedModifier.Body` 印成 `_TaskModifier2`，真实答案是 `ModifiedContent<_ViewModifier_Content<OnModifierKeysChangedModifier>, _TaskModifier2>`。现在求值器把整条路径上的每次调用（`bl` 和离开函数的 `b`）都记下来，回退只在「分支之后恰好一次调用、随后 `ret`」时才用；对泛型类型的 accessor 更是不允许在没有实参的情况下命名。

### 按名字引用的 opaque 类型

thunk 之外还有一种「引用」不是指针：独立文件里的 witness 用到别的镜像的 `some` 结果时（SwiftUI 的 `SidebarListBody.CollectionViewBody.Body` 是 `ModifiedContent<opaque(View.staticIf), …>`，`View.staticIf` 在 SwiftUICore 里，两者模块名都叫 `SwiftUI`），mangled name 里对那个 opaque 描述符的引用是一个 GOT bind，也就是一个符号名。demangler 只能把名字解成「某某函数的 opaque 返回类型」（`opaqueReturnTypeOf`），描述符指针在这一步就没有；cache 里同一处是 rebase 到地址，读取器顺着地址跨镜像读，所以 macOS cache 上没有这一类。同一模块内的引用也没有：编译器直接把 underlying type 代进去了。

`OpaqueTypeRewriter` 现在两种拼写都认：指针照旧；名字先查本镜像的符号索引，查不到就把描述符符号名重新 mangle 出来（`…QOMQ`），用独立文件那批的依赖镜像定位（同一套搜索路径，含 `--dependency-search-path`）找到导出它的镜像，在那个镜像里读描述符、demangle underlying type、解 thunk、展开嵌套，最后把本节点的泛型实参代进去。定位不到就原样返回。

实参代换只改类型实参，不进树里出现的声明（2026-12-09 起，`Node.substitutingGenericParameters(_:)` 与 `admitsGenericSubstitution(intoChildAt:)`，SwiftInspection）：`opaqueReturnTypeOf` 下的整个声明、函数 / 构造器 / subscript / 属性 / 闭包等声明节点除第一个子节点（context）以外的名字、标签与签名、extension context 的泛型签名，都原样保留；context 上挂的 bound parent 实参表、`opaqueType` 自己的 typeList 照常代换。声明签名里的参数属于那个声明自己的泛型上下文，`(depth, index)` 却常与外层要代换的撞上：SwiftUI 的 `popover(isPresented:…)` 展开成 `popoverCore(…)` 的 opaque 类型，后者自己的 `Content` 是 `qd__`，即 `(1, 0)`，恰好是外层 opaque 类型绑定到 client 内容 view 的那一个。以前用自底向上的 `Node.Rewriter` 代换，先改完子树才见到父节点，声明签名里的 `qd__` 也被换成了 client 的类型，重新 mangle 出的描述符名在哪个镜像里都没有，按名展开就停在这一层，interface 印出的 `@_opaqueReturnTypeOf("…")` 也是那个错名字（Luma、VMPal、Keyboard Cowboy 这类只链接 SwiftUI 的 app 最常见）。同一条边界也用在 `GenericArgumentBinding`、静态布局的 `GenericArgumentEnvironment`、wrapped property 的实参代换和进程内字段布局的代换上；共用的测试形状是 `GenericSubstitutionBoundaryShape`（SwiftSectionTestingSupport），端到端的是 `NestedOpaqueDeclarationInterfaceTests`。

### 只链接 SwiftUI 的根：跟随 re-export

上面两处按名字查找，最初都只在根文件**直接**链接的镜像里找，理由是 bind 的 ordinal 指的是根自己的 load command，更深的遍历只会加进 bind 指不到的镜像。这对 re-export 不成立。一个库可以在 load command 里用 `LC_REEXPORT_DYLIB` 声明「这个库导出的符号也算我的」，dyld 解析一条指向它的 bind 时，会连同它 re-export 的库一起找。macOS 上的 SwiftUI 就是这样：宿主 27.2 上它 re-export 了 `SwiftUICore`、`CoreTransferable`、`DeveloperToolsSupport`，而 `ModifiedContent` 的 metadata accessor（`_$s7SwiftUI15ModifiedContentVMa`）、`onChange` 一类的 opaque 描述符都由 SwiftUICore 导出，SwiftUI 自己的导出表里没有。只链接 SwiftUI 的 macOS 二进制（第三方 app、系统 app）于是两头都卡住：尾调用 `ModifiedContent` accessor 的 thunk 认不出调用目标，留 `accessor function at N`；按名引用的 `@_opaqueReturnTypeOf("$s7SwiftUI4ViewPAAE8onChange…", 0)` 找不到描述符，不展开。

现在 `DependencyImageResolver` 用 MachOKitExtensions（3.7.0 起）`DependencyTraversal` 的第三种遍历 `.directAndReexported`：根的直接依赖按 load command 顺序在前，然后是它们 re-export 的库，再往下只跟 re-export，递归到底——正好是 dyld 解析根的 bind 时会搜的那批镜像。不用 `.transitive`：SwiftUI 的传递闭包有几百个镜像，dyld 解析 bind 也不会去搜一个依赖只是普通链接的库。查找仍按名字在这批镜像里依次找，直接依赖先找。同一个 resolver 服务三处：thunk 的 bind 调用目标、按名 opaque 展开（`foreignOpaqueType(referencedBy:)`）、以及 opaque 类型分支按名 bind 的描述符（见后文）。实测：ControlCenter 的 interface 里未展开的 `onChange` 引用 15 行 → 0；iOS 26.5 模拟器的 WidgetKit（也只链接 SwiftUI）dump 与 interface 各有 7 行 `typealias Body` 带着 1–12 个未展开的 `@_opaqueReturnTypeOf`，现在都换成了具体类型；Apple 框架的其余样本逐字节不变。

## 按体积优化编出的 thunk：被 machine outliner 拆开

上面的样本都是 Apple 框架里的 thunk，从头到尾是一个完整的函数。按体积优化（`-Osize`）编出来的 app 不一样：编译器后端有一个 **machine outliner**，它在整个二进制里找重复出现的指令序列，把每一段抽成一个没有栈帧的小函数，原处换成一条 `bl` 调过去。这种抽出来的小函数本文叫 **outlined helper**（未剥符号时名字是 `_OUTLINED_FUNCTION_<n>`，发布的 app 剥掉了）。它不保存寄存器、不动栈指针，直接在调用方的栈帧里替调用方设寄存器、写栈槽，然后 `ret` 回来，或者用 `b` 尾调用别处。

thunk 里被抽走的恰好是分析最依赖的几段：版本检查的四个立即数、给 accessor 传的实参、甚至 opaque 描述符的地址。第一个 app 样本是 macOS 27.2 的 ControlCenter（arm64e），它有 4 个这样的 thunk，改之前 interface 里 5 行 `accessor function at N`。现场按 `-Osize` 编一个链接 SwiftUI、用 `if #available` 选 modifier 的小 dylib 也能复现同样的形状（14 个 `_OUTLINED_FUNCTION_*`，版本检查全进了 helper），所以这不是 ControlCenter 独有的，任何按体积优化编、用 SE-0360 写 SwiftUI 的 app 都会有。

### 样本四：ControlCenter 的 `BentoBoxExpandedView.Body`（节选）

```asm
; thunk 本体
ldr  q0, [x0]                      ; 一次读 128 位：实参缓冲区的第 0、1 个字一起进 SIMD 寄存器 q0
str  q0, [sp]                      ; 原样存到自己的栈上
bl   0x10000d750                   ; 调 outlined helper A（下面），版本检查就在它里面
cbz  w0, <另一支>                  ; 答案是 0 就跳到「另一支」
bl   0x10000d694                   ; 满足支：调 outlined helper B（下面），备好实参缓冲区，描述符放进 x16
mov  x2, x16                       ; 参数 3：opaque 描述符
add  x1, sp, #0x10                 ; 参数 2：实参缓冲区，就是 helper B 刚写好的那两个栈槽
mov  x0, #0                        ; 参数 1：metadata request
mov  x3, #0                        ; 参数 4：第 0 个 `some` 结果
bl   _swift_getOpaqueTypeMetadata2 ; 取这个 opaque 类型的 metadata
…                                  ; 不满足支同样形状，helper 换成另一个、描述符换成另一个

; outlined helper A（0x10000d750）
mov  w0, #1 ; mov w1, #0x1a ; mov w2, #0 ; mov w3, #0   ; 版本检查的四个参数：macOS 26.0
eor  x16, x30, x30, lsl #1         ; arm64e 尾调用前的返回地址校验，三条
tbz  x16, #62, <下一条 b>
brk  #0xc471
b    __isPlatformVersionAtLeast    ; 尾调用检查函数，它的答案直接回到 thunk 的 w0

; outlined helper B（0x10000d694）
ldr  q0, [sp]                      ; 读 thunk 存在栈上的两个字
str  d0, [sp, #0x10]               ; 低 64 位（第 0 个实参）写进 thunk 栈上的实参缓冲区
str  x19, [sp, #0x18]              ; 第二个字
adrp x16, … ; ldr x16, [x16, #0x9b0] ; 从 GOT 槽读 opaque 描述符；槽里是 bind 名 …staticAllowsWindowActivationEvents…QOMQ
pacda x16, x17                     ; 给指针签名，指针还是那个指针
ret
```

改之前这段读不出来，卡在四处：thunk 里没有四个立即数，认不出版本检查，分支注释随之丢失；跟进 helper 之后按调用约定丢掉了它设的 x16 和它写进 thunk 栈上的两个槽；`ldr q0` / `str q0` 是 SIMD 寄存器，词汇表里没有，两个实参字丢了；`swift_getOpaqueTypeMetadata2` 从没建模过。下面三小节分别讲前三处是怎么补上的，第四处见「opaque 类型分支」。

### 版本检查在 helper 里怎么认

分析器先按老规则找（`bl` 前面紧挨着四条写 `w0`–`w3` 的立即数）。找不到时，对 thunk 里每一条 `bl H`，只要 `H` 不是环境认得出名字的函数，就把 `H` 的指令解码出来看，下面三条全满足就认定这条 `bl H` 是版本检查：

- `H` 里没有一条指令写栈指针——自己开栈帧的函数不是调用方的一部分；
- `H` 的最后一条指令是 `b X`，`X` 落在 `H` 之外；
- 那条 `b` 之前，跳过 arm64e 的返回地址校验（只写 `x16` / `x17` 的指令、落空到 `brk` 的条件跳转、`brk` 本身），紧挨着四条依次写 `w0`–`w3` 的立即数。

检查的平台与版本从 helper 里的四个立即数读；`PlatformAvailabilityCheck.checkFunctionAddress` 记的是 `X`（真正的检查函数），不是 helper。不跟进的也是 `X`：helper 本身照常被求值器跟进，所以 helper 在四个立即数之前做的事会保留下来——现编的 `-Osize` 探针里就有一个 helper 先 `ldp x19, x21, [x0]` 取了 thunk 的实参，再设版本检查的参数。`cbz w0` 仍在 `bl H` 之后，后面看条件方向的逻辑原样适用。

四个立即数也可能一半在 thunk、一半在 helper（Rex），而且不论哪种形状，第一个参数都必须是 Mach-O 认得的平台、被调函数不能是已认出的运行时入口，见后文「拆开的版本检查与转跳 thunk」。

### frameless callee：效果整份采纳

求值器跟进一个被调函数时，原来的规则是 AAPCS64（ARM64 的过程调用约定）：被调方离开后只认它的 `x0`，`x1`–`x17` 作废，被调方往调用方栈上写的东西也不带回来。对开过栈帧的函数这是对的——前文「被调函数没名字怎么办」里的合并 accessor 就是这种函数。对 outlined helper 这条规则恰好错了：helper 存在的意义就是替调用方设寄存器和栈槽，丢掉它们等于没跟进。

所以现在按「被调函数动没动过栈指针」分两种。求值器记着自己有没有给 `sp` 赋过值、作废过 `sp`、或者执行过任何写回式访存（`[sp, #-0x20]!` 这种会顺带改基址寄存器的写法），任何一样都算动过：

- **一次也没动过**（frameless callee）：它就是调用方函数体的一段，离开时的寄存器表、SIMD 字和栈模型整份成为调用方的状态，像把它的指令就地展开一样。
- **动过**：照旧按 AAPCS 处理，只取 `x0`。开栈帧的函数在开头用写回式 `stp` 保存寄存器，结尾恢复出的 `x19` 等对求值器来说不一定还是进来时的值；如果整份采纳，反而会把 AAPCS 保证不变的值也丢掉。

序言里那条往栈上的前序写回（`stp x29, x30, [sp, #-16]!`）求值器按位移挪栈指针、保留栈上原有的内容（它仍算「动过栈指针」）：开了栈帧的被调函数照样读得到调用方放在栈上的实参缓冲区——Paste 的 Extended 回部署 helper（见后文「函数类型」）就是这样读到参数数组的。以前这条指令会清空整个栈模型。后序写回、基址不在栈上的写回仍让栈指针变未知、栈模型作废。

被调函数以尾调用离开时，它自己的那次求值已经按尾调用目标处理过：认得出的目标（accessor、runtime 入口）作废 `x0`–`x17`，`x0` 是目标的结果；既认不出也跟不进的目标（比如故意不跟的版本检查函数），现在也先作废调用方保存的寄存器，再以未知结果离开。所以 helper A 被整份采纳之后，`w0` 是未知值，而不是它设的平台编号 1，`cbz w0` 仍由分支策略决定。尾调用跟进到一个开过栈帧的函数时同样先按 AAPCS 作废 `x0`–`x17` 再写回 `x0`，否则外层被整份采纳的 helper 会把过时的 `x1`–`x17` 带回调用方。

整份采纳还有一个前提：被调函数那次求值真的**离开**了它——经 `ret`，或经尾调用（尾调用到故意不跟、认不出、或跟进后自己没离开的目标都算，版本检查 helper 就是这样离开的）。半途结束的求值不算：撞上 `brk`、遇到建模不了的条件分支（`tbz` / `tbnz` / `b.cond` 后面不是 `brk`）、跳出解码范围、步数用完。那不是程序会带回调用方的状态，整份采纳会产出真实但错误的类型——比如 helper 设了 `x1` 后停在一个建模不了的分支上，调用方先前放进 `x0` 的 metadata 地址就被当成了答案；或者策略把 helper 里的 `cbz` 判进了 `brk` 那一支，调用方随后读出的 accessor 实参是 trap 路径上设的那个。所以子求值器按策略跑完却没离开、而它判定过某个条件时，换相反策略再跑一遍，取离开了的那次；两次都没离开，就不论有没有栈帧都按 AAPCS 处理：作废 `x0`–`x17` 和调用方保存的 SIMD 字，`x0` 未知，被调方往栈上写的不带回来。

### SIMD 寄存器

ControlCenter 的 thunk 用 128 位的 `q0` 一次搬两个实参字。解码器现在把 SIMD&FP 寄存器的各种宽度（`b`、`h`、`s`、`d`、`q`、`v`）折叠成同一个寄存器（`ThunkRegister.simd(_:)`）：`ldr q0` 写进去的东西，`str d0` 要能读到。`q` / `d` 宽度的单寄存器与成对读写（`ldr`、`ldur`、`str`、`stur`、`ldp`、`stp`）解码成 `ThunkOperation.loadSIMDRegistersFromMemory` / `storeSIMDRegistersToMemory`，求值器按 64 位字记它们的值，一个 `q` 寄存器两个字，`d` 宽的读取把高位那个字作废。经过一次调用后，只有 `v8`–`v15` 的低 64 位保留（AAPCS64 规定由被调方保存的只有这些）。

只建模这两种宽度，因为只有它们装得下指针。更窄的宽度、两个寄存器宽度不同的成对读写、literal load、带索引的寻址和写回式读写仍是不认识的指令，它写到的 SIMD 寄存器照样作废。向量 `mov`、`umov` 一类不会被当成通用寄存器之间的 `mov`：取操作数时只认通用寄存器，SIMD 寄存器只经这两种读写和下面的 `fmov` 设值。

通用寄存器与 SIMD 寄存器之间只认 64 位的 `fmov`：`fmov xN, dM` 把 `vM` 的低位字（字 0）搬进 `xN`，`fmov dM, xN` 把 `xN` 写进字 0、把字 1 作废（A64 写 `d` 寄存器会把高 64 位清零，这里按作废处理，与 `d` 宽的读取一致）。outlined 的版本检查 thunk 在回退支原样返回 owner 的泛型实参时就是这样写的：`ldr q0, [sp]; fmov x0, d0`（Mist 的 `windowResizability`、macOS 27.2 的十四个 widget 扩展）。这一支读不出时，按「版本检查有一支读不出就整个留占位」的规则，整个 thunk 都是占位。

### opaque 类型分支：`swift_getOpaqueTypeMetadata2`

样本四的两支不是调某个类型的 metadata accessor，而是取 SwiftUI 的两个 opaque 类型——`View.staticAllowsWindowActivationEvents()` 与 `View.allowsWindowActivationEvents(_:)` 的 `some View` 结果。取 opaque 类型的 runtime 入口是 `swift_getOpaqueTypeMetadata2(request, arguments, descriptor, index)`：`x2` 是 opaque 描述符，`x3` 是第几个 `some` 结果，`x1` 指向实参缓冲区。求值器认出这个入口（`ThunkCallee.opaqueTypeMetadata`）后，结果是表达式 `opaqueType(descriptor:ordinal:typeArguments:)`：

- **描述符有两种来源**：本镜像里的地址（`adrp` / `add` 算出来），或者一个 GOT 槽按名字 bind 到别的镜像的 `…QOMQ` 符号（样本四就是这种）。后者以前读出来是「不认识的 bind」直接丢掉，现在求值器把槽里的名字留成一个值（`ThunkTypeEvaluator.Value.boundSymbol`），它不是类型，也不是 0。只有 bind 名 demangle 出来是 opaque 类型描述符时才这样留（环境经 `ThunkEvaluationEnvironment.opaqueTypeDescriptorName(boundInSlotAt:)` 回答，`MachOThunkEnvironment` 用非缓存的 demangle 判断）；环境分类不了的其余 bind——依赖镜像里找不到的函数、不在名单里的能力标志、可能是 weak 而为空的数据符号——一律读成未知，对它做 `cbz` / `cmp` 时交给分支策略两边都走，不当成「非零」替它猜值。描述符地址落在 cache 里别的镜像时，按那个镜像在该地址导出的名字读，见后文「cache 里别的镜像」。
- **序号**取 `x3` 里的立即数。
- **实参**从 `x1` 指向的缓冲区读：栈上的缓冲区就读对应的栈槽，指向 thunk 自己的实参缓冲区就是 `argument(0)`、`argument(1)`……缓冲区里哪几个字是类型、哪几个是见证表，由环境回答（`argumentSlots(ofOpaqueTypeDescriptor:)`），见证表跳过，任何一个类型命不了名，整个结果就不给。

#### 实参缓冲区里有几个字

`MachOThunkEnvironment` 在本镜像里、或经 `DependencyImageResolver` 定位到导出那个名字的镜像里读描述符（`opaqueTypeDescriptorOrigin(of:)`；定位不到的名字记进 `unlocatedBindNames`，限制列表里报 `calleeInUnlocatedImage`），确认它真是 opaque 类型描述符，再从它的泛型上下文数槽位。

这里不能照搬「类型的 accessor 收几个 key 参数」那一套。**opaque 描述符的泛型上下文是 opaque 类型的 interface signature：前面是声明自己的参数和要求，最后一层是 opaque 结果类型自己，挂在它们上面的 conformance 要求也算 key argument；而调用方填缓冲区时只用声明自己的签名，不含 opaque 结果那一层。**实测照搬会数错：一个非泛型 struct 的 `body`，描述符列出一个类型加一张见证表，缓冲区实际是空的；`onChange` 的描述符列出 3 个类型加 3 张见证表，缓冲区实际是 2 加 2。所以现在的数法是：取 `GenericParameterDepthLayout.make(forOpaqueType:genericContext:in:)` 的最后一层参数个数 `n`，去掉最后 `n` 个参数，再从 key 要求里去掉 `numUnderlyingTypeArguments − n` 张见证表（按规范顺序它们排在最后）。层次读不出来就不答，免得把每张见证表都放错位置。两个样本的缓冲区字数（ControlCenter 2 个、探针里 `glassEffect` 那支 4 个）都和这个数法一致。

#### 实参怎么分层

thunk 传的实参是扁平的一串，类型名却要分层：demangler 读 mangled name 里对一个 opaque 类型的引用时，得到的节点是 `opaqueType(<名字>, index(<序号>), typeList(<每层一个 typeList>))`。`ThunkTypeNodeBuilder` 要拼出一模一样的节点，下游的泛型实参替换（`OpaqueTypeGenericParameterRewriter`）和按名展开（`foreignOpaqueType(referencedBy:)`）才能原样接手，渲染层一行不用改。名字部分：按名 bind 的描述符，demangle 它的 `…QOMQ` 符号取出 `opaqueReturnTypeOf`；本镜像里的描述符，拼成 `SymbolicDemangler` 读同一个描述符的直接 symbolic reference 时得到的 `opaqueTypeDescriptorSymbolicReference` 节点。两种都有对照测试，拿编译器自己写进 mangled name 的引用当标准答案。

分层是这一步最容易错的地方。**编译器（`ASTMangler::appendBoundGenericArgs`）给声明链上的每个泛型上下文都写一个列表，没有参数的那层写空列表；描述符的层次只列出真正声明了参数的层，表达不了空层。**例如：

- 协议扩展里的非泛型函数 `probeModifier()`：按描述符的层次分得 `[[Text]]`，编译器写的是 `[[Text], []]`；
- `ProbeBox<Content>.body`：编译器写 `[[Text], []]`；
- 非泛型 struct 的 `body`：编译器写 `[[], []]`。

空层错一位，下游按位置读实参的代码就会把实参放到别的层。release 构建里，非泛型上下文中的 opaque 描述符，父 context 直接就是模块，描述符链也补不出这些空层。所以分层改从「这个 `some` 属于哪个声明」推：声明从描述符自己的符号读，剥了符号的镜像从它的 context 链读（函数经它的匿名 context 出名字）；声明链上的协议写它的 `Self` 一层，属性、非泛型函数写空层，泛型函数与 subscript 按它自己签名里新开的参数个数写，struct / enum / class 有没有参数由描述符层次的个数推断。推断不了的就不答，那一支留占位：`Outer<A>.Inner` 与 `Outer.Inner<A>` 这种光凭个数分不清的、局部声明、参数包、调用方不按一个类型传的参数（被 same-type 要求固定的）。

#### 顺带：`AbstractV2` 实例化入口

现编探针 `background` 那一支经 `___swift_instantiateConcreteTypeFromMangledNameAbstractV2` 实例化类型。入口名表原本有无后缀、`V2`、`Abstract` 三个，唯独漏了它。IRGen 用同一个生成函数产出 `V2` 与 `AbstractV2`，参数都是 `(cache, mangledNameRef)`，所以按同一种入口处理。

## 在运行时拼类型的 thunk

上面讲的 thunk 都是「问一次系统版本，二选一」。第三方 app 里剩下的大多数不是：它们在运行时把一个类型一块块拼出来——先拿到参数类型，再调 `swift_getFunctionTypeMetadata2` 拼成函数类型，再交给 `Mutex` 的 accessor。现拼还是按一条 mangled name 实例化，由编译器决定：类型里有泛型参数时只能现拼（`Mutex<((A.Element) -> ())?>`），具体类型有时也这样拼。

宿主（macOS 27.2）上的普查，用 `Scripts/AccessorThunkSurvey/survey.py` 对每个链接 SwiftUI 的二进制跑 `interface`、数 `accessor function at`：

| 范围 | 二进制数 | 改之前 | 现在 |
|---|---|---|---|
| `/Applications` 里的第三方 app 与扩展 | 133 | 1051 处（44 个二进制、793 个不同 thunk） | 2 处（Telegram，见「已知降级」里 app 内嵌框架那一行；TestFlight，一个 thunk 里两次调用剥了名的检查函数、三支嵌套） |
| 系统 app 与扩展 | 114 | 0 | 2 处（Photos，检查函数被剥了名的版本检查，见「已知降级」） |
| dyld cache 里链接 SwiftUI 的框架 | 270 | 231 处（44 个镜像、49 个不同 thunk） | 1 处（AgenticFeedbackUI，同上） |

系统 app 的「改之前」是 0、现在是 2，不是退步：那两处原来把版本检查的满足支印成了一条不带条件的 `typealias`，检查函数没有名字、版本检查没认出，现在不再取一支作答，改成留占位（见「没认出的选择：两遍读出不同类型」）。

改之前的数字已经包含 MachOKitExtensions 的两个修复：3.7.1 补读 `LC_DYLD_INFO` 里的 lazy bind 流，3.7.2 补读没有链式 fixup 的文件里的 rebase opcode。部署目标低于 macOS 12 的 app 用旧格式记录指针，没有这两个修复，调用目标和常量 metadata 都读不出，后面的建模无从谈起。

下面每一小节讲一种形状：认什么、读成什么、认不出时怎样。所有小节共用一条规则——**任何一块认不出，整个结果答 `nil`**，读取器照旧印 `accessor function at N`。一个 flag 位没建模，就不给「去掉了这一位的函数类型」；一个标签串读不准，就不给「没有标签的元组」。

### 剥了符号的 mangled-name 副本

编译器给每个镜像复制一份运行时 helper `__swift_instantiateConcreteTypeFromMangledName`（四种写法：无后缀、`V2`、`Abstract`、`AbstractV2`），thunk 调它，按一条 mangled name 实例化类型。没剥符号时它带本地符号，按名字认（前文第二步）；App Store 上的 app 都 `strip -x` 过，本地符号没了，thunk 调的是一个没有名字的函数。本文管它叫 [runtime helper copy](../Glossary.md#runtime-helper-copy运行时-helper-副本)（运行时 helper 副本）。Paste 的副本（`0x1000fafe4`）长这样：

```asm
ldr  x8, [x0]                      ; x0 是缓存槽的地址：读缓存字
cbz  x8, <慢路径>                   ; 缓存为空就去现场实例化
and  x0, x8, #~1                   ; 命中：去掉标记位，就是类型
ret
<慢路径>:
ldr  x8, [x1]                      ; x1 指向 mangled name 的引用：读出那个字
asr  x2, x8, #32                   ; 高 32 位：名字的长度
add  x1, x1, w8, sxtw              ; 低 32 位是相对偏移，加上去得到名字的地址
mov  w0, #0xff ; mov x3, #0 ; mov x4, #0   ; metadata 状态 0xff（abstract）；generic environment 与 generic arguments 都是空
bl   swift_getTypeByMangledNameInContextInMetadataState   ; 让 runtime 按名字实例化
orr  x8, x0, #1 ; str x8, [x19]    ; 打上标记位存回缓存
```

求值器本可以跟进去，但它不会算 `asr` 和带 `sxtw` 的加法，也不建模 `swift_getTypeByMangledNameInContext*`；有的副本里还有 `ccmp; b.eq`、`tbnz #63` 这种条件跳转。全部建模一遍，绕一圈得到的也只是「`x1` 指向一条 mangled name」——这正是已有路径早就会读的事实。所以改为**按形状认出它**（`RuntimeHelperShapes.isMangledNameInstantiationCopy`），认出后当作有名字的 helper，thunk 交给它的 `x0`（缓存）与 `x1`（名字引用）照旧进 `instantiatedFromMangledName`、由节点构造器 demangle。判据三条，四种写法共用：

1. 跳过至多 6 条建栈帧的指令（往栈上存寄存器、调 `sp` / `x29`、把寄存器拷进 `x19`–`x28`、给返回地址签名），第一次读内存是从入口时的 `[x0]` 读缓存字。也可以先把 `x0` 拷进别的寄存器再经任一个读：Context 的副本（`0x10049faec`）开头是 `mov x8, x0; ldr x0, [x0]`，`x8` 留着算名字的地址。读之前写了 `x0` 或它的拷贝（另搬一个值进去、就地签名）就不认。
2. 整个函数恰好一次调用（`bl`，或跳出函数的 `b`），目标是 `swift_getTypeByMangledNameInContext`、`…2`、`…InMetadataState`、`…InMetadataState2` 之一（`ThunkCallee.typeByMangledNameInContext`）。经寄存器的调用也算一次，但它本身不认。
3. 那次调用之前，generic environment 与 generic arguments 两个寄存器是立即数 0：`InMetadataState` 两个入口是 `x3`、`x4`，`InContext` 两个入口是 `x2`、`x3`。helper 实例化的是具体类型，带着调用方选的 environment 解出来的就是别的类型了。

环境只对本镜像里没有名字的地址试这个识别，先只解码开头 12 条预筛（副本的判据看前 7 条，下文垫片的看 12 条），过了才整段解码；正在识别的函数记在 `RuntimeHelperRecognition` 里，识别途中又问回自己就答 `.unknown`。认不出的照旧当没名字的函数跟进，通常就留占位。实测：RuntimeViewer 110 → 18、Rex 69 → 1，读出的是 `Synchronization.Mutex<RexSSH.Error?>`、`OSToolbox.Mutex<Swift.Task<(), Swift.Never>?>` 这类字段。

### bind 来的数据符号与 full metadata 的 +8

独立文件里，thunk 要一个标准库类型的 metadata 时常直接从 GOT 槽读：槽按名字 bind 到 `$sSiN`（`type metadata for Swift.Int`）这样的**数据符号**。以前求值器只认 bind 到函数和 opaque 描述符的槽，别的一律未知。现在环境按 demangle 结构把数据符号分成五种（`MachOThunkEnvironment.dataSymbol(named:)`，结果是 `ThunkBoundDataSymbol`）：

| 种类 | 符号 | 地址点 |
|---|---|---|
| `typeMetadata` | 编译器给名义类型（含 bound generic）发的 `…N`，如 `$sSiN`、`$ss6UInt64VN` | 符号地址本身 |
| `fullTypeMetadata` | runtime 自己定义的几块 full metadata：空元组 `$sytN`、`Any` 的 `$sypN`、`AnyObject` 的 `$syXlN`、builtin 类型的 `$sB…N` | 符号地址 + 8 |
| `associatedTypeDescriptor` | `…Tl` | — |
| `protocolRequirementsBaseDescriptor` | `…TL` | — |
| `objCClass` | `_OBJC_CLASS_$_<运行时名>` | — |

`…Mf`、`…Ma`、`…Mn` 和 C 全局符号都不认，读成未知。槽里读出的值是 `.boundDataSymbol(符号, addend: 0)`，`add` 立即数只累加 addend；只有 `typeMetadata` 加 0、或 `fullTypeMetadata` 加 8 时它才是一个类型（`namedByMetadataSymbol`），节点由 `ThunkTypeNodeBuilder.typeNode(forMetadataSymbolNamed:)` 沿 `global → typeMetadata → type` 逐级取出。

+8 那条规则不能放宽到所有符号：runtime 用 `METADATA_SYM` 定义的那几个，符号指的是 full metadata，地址点在 8 字节之后；编译器发的 `$sSiN` 本身就是地址点，`$sSiN + 8` 指进 metadata 内部，读成 `Int` 就是一个真实但错误的类型。Paste 的 `Mutex<()>`（`0x1007b1820`）把 `()` 交给 `Mutex` 的 accessor 时写的是 `ldr x9, [GOT $sytN]; add x1, x9, #8`，整个读成 `Synchronization.Mutex<()>`。对这种值做 `cbz` / `cmp` 时不判定，交给分支策略：数据符号可能是 weak import，加载时为空。

rebase 到某个地址的槽（cache 里、或本镜像内）照旧是地址；关联类型与 ObjC 类那两处需要知道地址上是什么时，再问 `dataSymbol(at:)`：本镜像查符号（查不到再看协议描述符，见「关联类型」），cache 里别的镜像查它导出的名字（见「cache 里别的镜像」）。

### 函数类型

函数类型的 metadata 由运行时按 flags 字和参数现拼。入口分四类（`ThunkCallee.FunctionTypeMetadataEntryPoint`），IRGen 按函数类型的样子选：

| 入口 | 什么时候用 | 参数在哪 |
|---|---|---|
| `swift_getFunctionTypeMetadata0`…`3`（`.parametersInRegisters`） | 0–3 个参数，没有参数 flags、global actor、扩展 flags，不可微 | `w0` flags，`x1`… 依次是参数，下一个寄存器是结果 |
| `swift_getFunctionTypeMetadata`（`.parameterBuffer`） | 其余 | `w0` flags，`x1` 栈上的参数数组，`x2` 常量参数 flags 数组，`x3` 结果 |
| `swift_getFunctionTypeMetadataGlobalActor`，及回部署用的 `…Standalone`、`…BackDeploy`（`.globalActor`） | 带 global actor | 同上，多一个 `x1` diffKind（必须是 0），`x5` 是 global actor |
| `swift_getExtendedFunctionTypeMetadata`（`.extended`） | 带扩展 flags（typed throws、isolation、`sending` 结果） | 同 global actor，再加 `w6` 扩展 flags、`x7` 抛出的错误类型 |

flags 字常用两条指令拼出：`mov w0, #2; movk w0, #0x6500, lsl #16` 得到 `0x65000002`——2 个参数，escaping、throws、async、`@Sendable`。所以解码器现在认 `movk`（`ThunkOperation.moveImmediateKeepingOtherBits`）：目标寄存器原值是已知立即数就合并，否则忘掉。参数 flags 数组是编译器放在 thunk 旁边的常量，经 `uint32Values(at:count:)` 读，要求整段在本镜像内。

解码集中在一处（`ThunkFunctionTypeDecoding`，内部类型），flags 用 ABI 层已有的 `FunctionTypeFlags`、`FunctionTypeExtendedFlags`、`FunctionParameterTypeFlags` 读。答 `nil` 的情况：任何一个 flag 字有未定义的位；可微函数（differentiable 位）与 `@noDerivative` 参数；扩展 flags 里的 inverted protocols（`~Copyable` 的函数类型）；flags 与实际传的东西对不上（参数个数、有没有参数 flags、global actor、扩展 flags、错误类型，只有一边有）；global actor 与别的 isolation 同时出现；typed throws 没设 throws；任何一个参数或结果读不出。结果是 `.function(ThunkTypeExpression.FunctionType)`，节点由 `ThunkTypeNodeBuilder.functionTypeNode(for:typeNode:)` 照 `_swift_buildDemanglingForMetadata` 的形状拼：convention 决定 `functionType` / `noEscapeFunctionType` / `objCBlock` / `cFunctionPointer` / `thinFunctionType`，参数外面依次包 ownership、isolated、sending，`@autoclosure` 照运行时不留痕迹。

Reveal 的 `0x10028cccc` 先取关联类型（见下一小节），然后（示意，寄存器之间的搬运从简）：

```asm
mov  x1, x0                        ; 参数 1：刚拿到的 A.Element
mov  w0, #2 ; movk w0, #0x6500, lsl #16   ; flags 0x65000002
mov  x2, x1 ; mov x3, x1           ; 参数 2 与结果：同一个 A.Element
b    swift_getFunctionTypeMetadata2
```

读成 `@Sendable (A.Element, A.Element) async throws -> A.Element`。

**Extended 的回部署 helper。** 只带 `nonisolated(nonsending)` 一个扩展 flag、而 `swift_getExtendedFunctionTypeMetadata` 是 weak 链接时，IRGen 生成一个 helper：先看 weak 槽是不是空，非空调 Extended，空就调通用入口、丢掉 isolation。这里不需要特判：weak 槽 bind 到一个环境认得的函数，读成函数引用、判为非零，求值器自然走 Extended 那支。Paste 的 `2421684` 读成 `nonisolated(nonsending) (PasteLicensingAppStore.Offer.Request) async -> PasteLicensingAppStore.Offer.Resolution`。这个 helper 开了栈帧，参数数组在调用方的栈上，靠的是前文「frameless callee」里讲的前序写回建模。

### global actor 垫片

部署目标上没有并发 runtime 的 app 会链进 `libswiftCompatibilityConcurrency.a`，它给 `swift_getFunctionTypeMetadataGlobalActor` 提供一个垫片（`swift_getFunctionTypeMetadataGlobalActorBackDeploy`）：保存 `x0`–`x5`，经 `dispatch_once` 跑一次初始化——`dlsym(RTLD_DEFAULT, "swift_getFunctionTypeMetadataGlobalActor")`，找不到再试 `"…Standalone"`，结果存进一个槽——恢复参数，`ldr x6, [槽]; br x6`。求值器跟不进 `dlsym`，所以整条链按形状认（`RuntimeHelperShapes.isGlobalActorFunctionTypeShim`），认出后就是 `.functionTypeMetadata(.globalActor)`：

- 每条路径都以 `br xN` 结束，`xN` 从同一个常量槽读出，`x0`–`x5` 还是进来时的值；`ret`、经寄存器的调用、`b` 出去的路径都不算；
- 函数里每次调用都是那次 once 调用：直接调 `dispatch_once`，或调一个设好 token 与 block 再尾调用它的函数（经 `importedFunctionName(calledAt:)` 认 stub 背后的名字）；
- block 的 invoke 函数只向 `dlsym` 要那两个名字（经 `cString(at:)` 读），把结果写进同一个槽，别的什么都不写：每一条存储都要说得清写到哪里——基址既不是栈指针、也不是已知地址的 `str` / `stp` / SIMD 存储直接不认（它可能写到那个槽），`dlsym` 的结果写到槽以外的任何地方（栈也算）也不认。两个 app 的 invoke 函数只写自己的栈帧和那个槽。

Arc 与 Pasteboard Viewer 的垫片带内联的 `dispatch_once` 快路径（`cmn x8, #-1; b.ne`），只有慢路径的写法也认。预筛看开头 12 条：先出现条件分支，或 `x0`–`x5` 全存进被调方保存的寄存器之后才出现调用。任何一环不符就不认。两个 app 都读成 `@Swift.MainActor @Sendable (SwiftUIIntrospect.IntrospectionPlatformViewController) -> A?`，与 swiftui-introspect 的源码一致。

### 关联类型

泛型类型的字段常要现拼 `(A.Element) -> ()` 这样的类型，`A.Element` 由 `swift_getAssociatedTypeWitness(request, wtable, conformingType, reqBase, assocType)` 拿（Reveal 那个 thunk 的前半段）：

```asm
ldp  x2, x1, [x0]                  ; 实参缓冲区：x2 = A，x1 = A: AsyncSequence 的 witness table
ldr  x3, [GOT]                     ; AsyncSequence 的要求基址描述符（…TL）
ldr  x4, [GOT]                     ; AsyncSequence.Element 的关联类型描述符（…Tl）
mov  w0, #0xff
bl   swift_getAssociatedTypeWitness   ; x0 = A.Element
```

结果是 `associatedType(of:descriptor:)`，条件是：`x2` 是泛型实参或另一个关联类型（具体类型时编译器根本不调这个入口，出现了说明读错了）；`x3` 与 `x4` 分别是要求基址与关联类型描述符，demangle 出的协议节点相同（比节点不比文本，`Tl` 把成员名写在协议前、`TL` 把协议写在最前）。witness table 不参与命名。节点是 `dependentMemberType`，里面的 `dependentAssociatedTypeRef` 只带成员名、不带协议——编译器在基类型只遵循一个声明该名字的协议时就这样 mangle，带上协议会印成 `A.Swift.AsyncSequence.Element`。`swift_getAssociatedConformanceWitness` 只产出 witness table。fixture 的 `Mutex<((Sequence.Element) -> Void)?>` 读成 `Synchronization.Mutex<Swift.Optional<(A.Element) -> ()>>`。

**剥了符号的描述符。** 静态链接进 app、又一起被剥了符号的库（Ducky、Context 里的 swift-sharing），`x3`、`x4` 是本镜像里的地址，上面没有符号。描述符本身还在 runtime 找它的地方：关联类型描述符是某个协议描述符要求表里种类为 `associatedTypeAccessFunction` 的一项，要求基址是要求表起点前一格（`getRequirementBaseDescriptor`）。`ProtocolRequirementDescriptorIndex` 扫一遍 `__swift5_protos` 建「偏移 → 要求」的表（每镜像一次，`SharedCache` 的 `.thunkResolution` 组），名字取协议描述符自己的上下文名与关联类型名表，名表与关联类型要求按表中顺序一一配对（runtime `findAssociatedTypeName` 的约定）。认出的描述符拼成编译器本来会给的符号名（`…TL` / `…Tl`），remangle 后读回核对是同一个协议、同一个成员才用，所以求值器与节点构造器的规则原样适用。数量对不上或名表读不出，整个协议都不认；名字含 ASCII 标点（raw identifier 的转义）不认；同一偏移被两项占用，两项都不认。Ducky `1063580` 读成 `@Sendable () -> A.Value`，与 swift-sharing 的 `_SharedKeyDefault.defaultValue` 一致；RuntimeViewer `5297800` 读成 `OSToolbox.Mutex<SwiftSpecialization.IndexerConformanceProvider<A.MachO>?>`。

### 元组

`swift_getTupleTypeMetadata2` / `3(request, 元素…, labels, proposedWitnesses)` 的元素在寄存器里，标签串在下一个寄存器；通用入口 `swift_getTupleTypeMetadata(request, flags, elements, labels, proposedWitnesses)` 的元素在栈上的数组里，flags 的低 16 位是元素个数。标签串由 `cString(at:)` 读，`0` 表示都没有标签；否则必须恰好是 n 个标签、每个后面跟一个空格（空串表示那一位没有标签），每个是普通标识符。答 `nil` 的情况（`ThunkTupleTypeDecoding`）：flags 除元素个数与「非常量标签」两样以外有别的位，或置了「非常量标签」（标签串运行时才拼，来自参数包）；少于 2 个元素（编译器建 `()` 和单元素元组不调 runtime）；标签数与元素数对不上；SE-0451 的 raw identifier 标签（串里保留反引号、空格写成 U+00A0，没建模）。实测读出 `(childChannelSetup: A, configuration: HummingbirdCore.ServerConfiguration, onServerRunning: (@Sendable (_: any NIOCore.Channel) async -> ())?)`；LinearMouse 的 `2422908` 两支都是 `TupleView<(A, ModifiedContent<B, SettingsDescriptionViewModifier>)>` 一类，常量元素的 metadata 要靠 MachOKitExtensions 3.7.2 读 rebase opcode。

### ObjC 类

```asm
ldr  x0, [x2]                      ; 类引用：一个指向 ObjC class object 的槽
bl   objc_opt_self                 ; 确保类已初始化，原样返回它
bl   swift_getObjCClassMetadata    ; 包成 Swift 的 metadata
```

CleanShot X 与 HapiGo（同一个开发者，都静态链接 Alamofire）的 thunk 都经这样一个剥了符号的 helper。`objc_opt_self` 与 `swift_getInitializedObjCClass` 读成 `.objCClassObject`（原样留下 `x0`），`swift_getObjCClassMetadata` 读成 `.objCClassMetadata`，`x0` 认得出运行时名时结果是 `objCClass(runtimeName:)`：类引用 bind 到 `_OBJC_CLASS_$_<名字>`（addend 必须是 0），或 rebase 到本镜像 `__objc_classlist` 里某个 class object 的地址（运行时名由 SwiftObjCInterop 的 `ObjCRuntimeNames.classRuntimeNamesByClassObjectOffset(in:)` 读，每镜像一张表），或者——本镜像的表里没有时——是环境经 `dataSymbol(at:)` 叫得出 `_OBJC_CLASS_$_<名字>` 的地址：cache 里一个类引用指向别的镜像的类时，槽里是那个类的地址，持有它的镜像以这个符号导出它（见「cache 里别的镜像」）。节点经 SwiftObjCInterop 的 `ObjCRuntimeNames.classNode(forRuntimeName:in:)` 起名：先经 `NodeTypeNaming.swiftClassNode(fromRuntimeName:)` 认 `_TtC…` 一类的 Swift 类 ObjC 名，查不到再经 `SwiftClassObjectIndex` 认本镜像里用 `@objc(Name)` 改过名的 Swift 类（探针的 `RenamedProbeObject`，运行时名 `RenamedProbeClass`），都不是才是 `__C.<名字>`。实测读出 `let provider: @Swift.MainActor () async throws -> __C.NSXPCConnection`。语料里还没有 Swift 类经 ObjC 名读回的真实样本，那条路径只有单元测试。

### 重入

Pasteboard Viewer 的 `1420724` 经一个 lazy-cache helper（`0x1000229d4`）拿类型：它收 `x1` 缓存槽、`x2` 构造函数、`x3` 外层 accessor，`blr x2` 进到 `0x10015ad98`；后者设好另一组 `x1`–`x3`，又 `b 0x1000229d4`——同一个 helper、不同参数——这次构造到 `0x1001456b0`，最里层才是 `ldr x8, [GOT $sytN]; add x1, x8, #8; mov w0, #0x64000000; bl swift_getFunctionTypeMetadata0`。以前「正在跟进的函数不再进第二次」把第二次进入当成递归拒绝，链条又要四层、超过深度上限 3。现在跟进栈的每一层记下入口地址和进入时的 `x0`–`x7`，入口相同而且 `x0`–`x7` 全等才算递归，深度上限 4。这个字段读成 `Swift.AsyncStream<@Sendable () async -> ()>.Continuation?`。

### 拆开的版本检查与转跳 thunk

machine outliner 还会把版本检查的四个立即数切成两半。Rex 的 `31028`：

```asm
mov  w0, #1 ; mov w1, #0xe ; mov w2, #5   ; thunk 里写前三个：macOS 14.5
bl   H
; H：
mov  w3, #0                        ; helper 里写第四个
b    __isPlatformVersionAtLeast
```

`availabilityCallSite` 现在试第三种形状：`bl H` 前紧挨着按顺序写 `w0`…`w(k−1)` 的立即数，`H` 在尾调用（跳过 arm64e 的返回地址校验）之前紧挨着写 `wk`…`w3`，合起来恰好四个；`k > 0` 时 `H` 在校验之前只能有这几条，免得 helper 改写 thunk 已经写好的参数、读出另一个版本号。不成立就退回「helper 写全四个」的旧规则。Rex 的 `RexDiagnostics.ActionsToolbarContent.Body` 现在是「macOS 14.5 or later」与「before macOS 14.5」两支。

三种形状都多了两条约束，因为光看四个小立即数不够特别：第一个参数必须是 Mach-O 认得的平台（MachOKit 的 `Platform`，`unknown` 与 `any` 不算），被调函数是环境认不出的或认作版本检查的。UTM 的 `592884` 在调 global actor 入口前写的 `mov w0, #0x74000000; mov x1, #0; mov x2, #0; mov x3, #0` 曾被认成版本检查，能印出 `platform 1946157056 0.0 or later` 这种假条件。

**在调用处按寄存器值认**：还有两种写法，四个立即数不集中在任何一处。一种是 outlined helper 写好 `w0`、`w1` 后 `ret`，thunk 再写 `w2`、`w3`，然后调检查函数（macOS 27.2 cache 的 GameCenterUI、HeadphoneSettingsUI、MailUI、PhotosSwiftUICore、SharingUI、WorkflowUICore）；另一种是 thunk 写好 `w1` 后 `b` 进几个 thunk 共用的函数体，函数体写其余三个、调检查函数、自己判定结果（Ghostty）。按指令形状认不出它们，于是由求值器在调用发生的那一刻认：被调的是环境已经认出名字的检查函数（`.availabilityCheck`，目标写在指令里；经寄存器、或借 GOT bind 调到的不算），`w0`–`w3` 此刻都是能放进 32 位的已知立即数，platform 合法（与形状识别共用 `AccessorThunkAnalyzer.isCheckedPlatform`），就记下这次检查，`x0` 变成一个代表「检查结果」的值（`ThunkTypeEvaluator.Value.availabilityCheckResult(_:)`）；分支策略判定一条测它的 `cbz` / `cbnz`、或 `cmp #0` 之后的 `csel` 时，记下这一遍走的是满足支还是不满足支。两遍合起来恰好看到一次检查、两遍方向相反，才分出两支；看到两次检查（或形状认出的检查之外又看到另一次）整个 thunk 答空。GameCenterUI 的 `0x21d7a02cc`：`_OUTLINED_FUNCTION_13` 写 `w0 = 1`、`w1 = 0x1a`，thunk 写 `w2 = 4`，读出「macOS 26.4 or later」`_TaskModifier2` 与回退支 `_TaskModifier`，与 `cbz` 的方向一致；Ghostty 的 `pointerStyle` 与 `onKeyPress` 分别读出 macOS 15.0 与 14.0 的两支。

检查函数没有名字时不这样认：任意一次调用之前都可能恰好放着四个小常量，确定不了被调的就是 `__isPlatformVersionAtLeast`，就不猜。Photos 的两个 thunk 与 AgenticFeedbackUI 的一个就是这样，留着占位（见「已知降级」）。

**第二次检查不总能「看到」**，所以另有两条规则兜底。检查函数被剥了名字时（第三方 app 多半如此），形状认出第一处检查之后，求值器对那个函数既不跟进、也不按寄存器值认，第二次 `bl` 到它只留下一个未知的 `x0`，后面的 `cbz` 交给策略——`if #available(A) … else if #available(B) … else …` 就读成「A：第一支，否则：最后一支」，中间那支整个丢掉。现在分析器数两遍的调用记录里目标是形状认出的检查函数的调用（跟进函数里的调用记在进入它的那条指令上，所以藏在 outlined helper 里的检查只算一处）：多于一处、或一遍里调了两次，整个 thunk 答空。另一条管有名字的检查函数：调用了它却没认成检查（某个参数不是已知立即数，或经寄存器调到），求值器记下这次调用（`unrecognizedAvailabilityCheckCallIndices`，跟进函数里的记在进入它的那条指令上，两个方向都算）；形状认出检查时它只能在那同一处，形状没认出时有一次就整个答空——否则后面测它答案的条件会被当成读不出的条件，按下一节的规则让读出类型的那一遍当唯一答案。

**转跳 thunk**：整个 thunk 只是一条 `b` 到另一个函数（LinearMouse 的 `0x1001fa340` 是 `b 0x1001f9c9c`），版本检查在被跳到的那个函数里。`AccessorThunkAnalyzer.analyze` 在 thunk 第一条指令是 `b X`、`X` 环境认不出名字又解码得出时，改为分析 `X`，最多两跳（`X` 在后面且落在解码窗口内时，解码器会把中间的相邻函数也读进来，所以看第一条，不看解码出几条）；一条单独的 `b` 原样交出全部参数寄存器，所以这样读是精确的。超过两跳整个 thunk 答空、记 `noRecognizedShape`。以前它被当成尾调用跟进去、连检查函数体一起跑，读成某一支的类型而且不带条件。

### 版本检查有一支读不出

这批 thunk 新读出的每一支都要过前文「宁可不猜」那条规则：有版本检查、但不是每一支都读出时，整个 thunk 留占位。普查时它让 14 个系统 widget 扩展各一个 thunk 暂时变回占位——回退支是 `ldr q0, [sp]; fmov x0, d0`（原样返回 owner 的泛型实参），旧输出只印了满足支、不带条件；补上 `fmov`（前文「SIMD 寄存器」）之后两支都读出。

### 没认出的选择：两遍读出不同类型

没认出版本检查的 thunk（调过有名字的检查函数却没认成检查的除外，见上一节末尾），以前取第一个带着类型离开的那一遍作答。对能力标志和缓存探测这没问题（另一遍什么也没答），但版本检查没认出来时（platform 不在 MachOKit 认得的范围、立即数写入的顺序不对，或上一小节那两种写法在能按寄存器值认之前），两遍各读出一个类型，「假定条件为假」那遍先跑，于是不满足支被当成唯一答案，印成一条不带条件的 `typealias`——给一个没人判定过的条件印出了真实的类型。现在两遍各带着一个类型离开、而且类型不同时，整个 thunk 答空，限制列表记 `selectionNotRecognized`；两遍读出同一个类型，就是一个答案。跟进叫不出名的函数时同理（前文「被调函数没名字怎么办」）。

只有一遍读出类型时，要看没答的那一遍是不是「没什么可答」（`Outcome.isAnswered(by:)`）。缓存探测的热路径把缓存里的字直接返回，它测的是读出来的字，自己也不调任何函数，这时另一遍的类型就是答案；走到 trap 的那一遍同理。没认出的版本检查不是这样：它测的是一次调用的返回值，读不出的那一支往往有自己的调用。以前两种情况一律让给另一遍，剥了名字、写法又不认识的检查只要有一支读不出，读得出的那支就被印成所有系统上的类型。现在满足「测的是没人知道的调用返回值」或「有另一遍没有的调用」任一条，就整个答空。求值器为此给「调用返回了什么没人知道」一个单独的值 `unreadCallResult`，它和未知一样不参与任何推导，只用来说明条件测的是什么、函数返回的是不是最后那次调用的结果；为此它带着调用的序号；从被调函数里带回来的结果换成这次调用自己的序号。无栈帧的被调函数返回一个从内存读出的字时记成 `wordReturnedByCall`：条件测它仍算测一个字（可能是编译器切出去的一次加载），原样返回它则算返回了这次调用的结果（没有名字的 accessor 的热路径就是这样）。尾调用一个读不出的函数也留下它，否则经无栈帧 helper 转一手的检查又成了「读出来的字」。

只有一种二选一认得出、不必答空：noncopyable 字段的门。字段类型用到 noncopyable 泛型时，编译器在 accessor 里先测 `_swift_runtimeSupportsNoncopyableTypes`，旧 runtime 上什么都不调、直接答空元组的 metadata（`$sytN + 8`），新 runtime 上才构造字段类型（`GenReflection.cpp`）。cache 里这个弱引用标志的槽是 0，也没留下名字，求值器判定不了，两遍便各读出一个类型；那支「直接答 `$sytN + 8`」的是给旧 runtime 的替身，取另一支。替身那支只要调了任何东西就不算替身。要在 cache 里认出 `$sytN` 的地址，`dataSymbol(at:)` 改成和常量 metadata 一样按 segment 找持有它的别的镜像（见「cache 里别的镜像」）。macOS 26.6 SwiftUICore 那两个合并 accessor 字段（后文「验证与怎么信它」）就是这种门：以前也答对了，只是因为「条件为假」那遍先跑、碰巧是支持的那支。

这条规则一加，三个语料里有 14 个 thunk 变回占位：第三方的 Ghostty、系统的 Photos、cache 里 7 个镜像。逐个核过机器码，都是真实的版本检查，只是写法没认出，之前印出的正是不带条件的满足支。为此加了「在调用处按寄存器值认」，读回其中 11 个；剩下 3 个的检查函数没有名字。

### cache 里别的镜像

cache 里的 GOT 槽是 dyld 填好的地址，指向的东西可能在别的镜像里。三种情况：

- **opaque 描述符在别的镜像**（SwiftUI 的 `popover` 对 `popoverCore`、`allowsWindowActivationEvents` 对 `staticAllowsWindowActivationEvents`，SE-0360 的写法）。`opaqueTypeDescriptorOrigin(of:)` 经 `CacheImageLocator` 找到所在镜像，在那里核实它是 opaque 类型描述符，再用那个镜像在这个地址**导出的名字**（`…QOMQ`）走按名路径命名——symbolic reference 的索引只在本镜像的读取上下文里有效。「地址 → 导出名」的表每镜像建一次（`SharedCache` 的 `.thunkResolution` 组），建表前按拼写只留可能有用的几种（`MQ`、`N`、`Tl`、`TL` 结尾与 `_OBJC_CLASS_$_` 开头）。没有导出名就答 `nil`。顺带收紧了单次查找回退：唯一那次调用的目标被环境认作某个运行时入口时（这里是 `swift_getOpaqueTypeMetadata2` 的 stub），不再当成 accessor。GameControllerSettingsUI 的 `4520419152` 现在按 macOS 15.1 分出 `popoverCore` 与 `popover` 两支；ImagePlaygroundInternal 一个 thunk 在输出里重复了 117 次，也一起读出。
- **常量 metadata 在别的镜像**。`MetadataNaming.typeNode(forMetadataAt:addressSpace:in:owningImage:)` 对本镜像以外的地址，经 `MachOThunkEnvironment.foreignCacheImage(holding:)` 找持有它的镜像，先查那个镜像在该地址的导出名（同一张表），再读 record。读 record 只给非泛型的 struct / enum / optional 命名：泛型类型特化出来的 record（编译器预特化的 `Box<Int>` 只有 `…ySiGMf` 这个 full metadata 符号，地址点上没有 `…N`）经描述符只读得出 `Box`，实参在 record 后面、这里不读，所以答 `nil`。不用 `CacheImageLocator` 直接答：它只看 `__TEXT`，而 cache 把所有镜像的 `__TEXT` 排成一段、数据另排一段，一个数据地址会被算到 `__TEXT` 那段最后一个镜像头上。所以先问 locator 并核对 segment，不中再到本镜像的直接依赖及其 re-export 里按 segment 找（`DependencyImageResolver.image(holding:searchPaths:)`）——槽是 dyld 按这些库的导出填的；只认与本镜像出自同一份 cache 的（比 `MachOTargetIdentifier.dyldCacheImage` 里的主 cache UUID），根在归档 cache、依赖被搜索路径找到宿主 cache 时，两份 cache 的地址范围重叠，宿主那份镜像的 segment「包含」这个地址纯属巧合。不用那个镜像的符号索引，因为建 SwiftUI 的要好几秒（AppleMediaServicesUIKitInternal 的样本会从 0.25 秒涨到 10.9 秒）。找不到持有镜像时照旧经本镜像读：cache 镜像的读取器能读整个 cache 的字节，struct 的 record 读得出，class 读不出。描述符字的 rebase 目标带最高位时不再 trap（`Int(exactly:)`），答 `nil`；求值器给出的地址本身带最高位时，MachOKitExtensions 的 `offset(forAddress:)` 同样答 `nil`（3.5.0 之前就改成了 `Int(exactly:)`）。
- **`fmov` 搬运**（`_RealityKit_SwiftUI`、PasswordManagerUI）：见前文「SIMD 寄存器」。

`_RealityKit_SwiftUI` 的 `3720132280` 现在是「macOS 26.0 or later」`rootEntityGestureResponder()` 的 opaque 返回类型与回退支 `A`；AppleMediaServicesUIKitInternal 的 `3788272724` 是「macOS 14.5 or later」`SwiftUI.LimitedAvailabilityToolbarContent`，回退支含 `TupleToolbarContent<()>`。

## 进程内怎么读

在进程内读（`MachOImage`）有两个来源，各答各能答的（提案 [in-process-accessor-thunks-from-file](../Evolutions/0123-in-process-accessor-thunks-from-file.md)）：

| 问什么 | 谁来答 |
|---|---|
| 非泛型的 struct / enum conformer，当前系统这一支的类型 | runtime 执行 thunk |
| 泛型 conformer、class conformer 的类型 | 镜像所在的磁盘文件，走前文的离线读法 |
| `if #available` 的两支 | 磁盘文件 |
| 字段记录的类型 | 磁盘文件 |

两边都答不出就留占位符。runtime 答得出的以 runtime 为准：那就是程序真正拿到的类型，关联类型也化简得最彻底（GameControllerSettingsUI 有一条，离线读法停在 `PickerOption<…>.PickerContent._IdentifiedView`，runtime 给出它代表的 `ModifiedContent<VStack<…>, …>`）。

### 问 runtime

把整条 witness 的 mangled name 连同 conforming type 的描述符和它 metadata 里的泛型实参区一起交给 `swift_getTypeByMangledNameInContext`——这正是 runtime 自己解析关联类型 witness 时的调用方式，thunk 第一条指令 `ldr x19, [x0]` 读的就是那块实参区，所以必须传真实的区，不能传空。答案通过 `_mangledTypeName` 拿回来再 demangle。它只答得出当前系统这一支；带泛型参数的 conformer 没有实参就没有 metadata，答 nil；class conformer 的实参区偏移不是常量，没接。macOS 27.2 上 SwiftUI 的 18 条 witness 里它能答 5 条。

### 从磁盘文件读

离线读取器要靠文件里的 bind 名与 rebase 认出 thunk 调了谁，进程内存里这些槽已经被 dyld 换成了地址。所以不去读内存，而是找到镜像对应的文件，把 thunk 的地址换成文件里的偏移，交给同一个读取器。

- **找文件**（`LoadedImageFile`）：先用 `dladdr` 问这个地址属于哪个已加载镜像。镜像在系统缓存里，从 `FullDyldCache.cachedHost` 按路径取；不在，就打开 dyld 加载它的那个路径（不是 install name，`@rpath/…` 找不到文件）。文件的 `LC_UUID` 必须与镜像一致：app 运行时被更新，那个路径上就是另一次构建了。FairPlay 加密的文件磁盘上是密文，也不用。
- **两种坐标**：opaque 类型的底层类型经 `.inProcess` demangle，引用里是 thunk 的绝对地址，而且常常落在别的镜像里（witness 在 SwiftUI，描述符在 SwiftUICore）；字段记录经镜像自己的上下文 demangle，引用里是到 header 的偏移。两者看数字分不出来，由调用处用 `AccessorThunkReferencePosition` 说明。
- **答案不能带着文件的坐标出去**：读出的类型里可能还有 opaque 引用，它的编号是文件偏移，进程内的 rewriter 会当成地址去读。所以先在文件一侧展开完再交出去，展开后仍带着这类编号的，整个 thunk 留占位符。答案里嵌套的 opaque 类型自己也可能带版本检查，它的两支照样记进同一个候选账本，同一个 thunk 不论从进程地址还是从文件偏移碰到都算一个（`AccessorThunkIdentity`：哪份 cache 或哪个文件，加偏移）；要的那一支展不干净就留占位符，绝不拿默认那一支顶替。
- **展开早于代入**：离线是先把引用处的实参代进答案、再展开里面的 opaque 类型，进程内反过来。展开时还是 `A.Member` 的，代入之后才变成 `Leaf.Member`，所以带着展开结果的答案（`AccessorThunkBranch.holdsExpansion`）代入后要再改写一遍，把这类成员化简掉。
- **串行**：同一个镜像可以被许多任务同时打印，`MachOFile` 的读取器没有放开并发。所有文件读取都在 `LoadedImageThunkAnswers` 的一把锁里做，每个 thunk 只读一次。锁是全进程一把，不是每个镜像一把：SwiftUI 与 SwiftUICore 的 thunk 都会读 SwiftUICore 的文件，读 cache 里的一个文件还会碰到相邻镜像。已有的答案不用拿这把锁。demangle 要大栈，换线程在拿锁之前完成，等锁的人不会等到一次换线程。
- **缓存归谁**：读文件会按文件的键建缓存（符号表、accessor 索引），而没有哪个 indexer 会 `prepare` 那个文件。每个已加载镜像的文件在进程里只开一份（`SharedLoadedImageFile`），由用到它的各张表共有，并登记成这些缓存的主人；表随镜像的符号索引一起被清掉，最后一张表没了就放手。放手要转到一个队列上做：清除是在注册表的锁里进行的，析构时直接再调注册表会卡死。读 thunk 途中按**别的**文件的键建的缓存（例如 SwiftUICore 的导出名表）没有主人，和离线读法一样：每个文件至多一份，留到宿主调 `evictImagesWithoutLiveOwners()`。
- **代价**：打开系统缓存每进程一次，约 10 毫秒，映射之后不占文件描述符（MachOKit 0.55.107 起）。SwiftUI 首次读 13 条约 0.5 秒、多占约 20 MB，主要是文件一侧的符号表。

两条路互为验证：runtime 的答案是权威的，离线的答案必须和它逐字相等——见下面的 oracle 测试。

## 读出来的答案怎么进输出

- **原位替换**。kind-9 引用可以嵌在类型树的任何位置（`FeedbackGenerator.Body` 的引用在 `ModifiedContent<ModifiedContent<…>, _AppearanceActionModifier>` 的中间），所以渲染侧是一个 `Node` 的 rewriter（`AccessorFunctionReferenceRewriter`），在树里找到引用、换成答案，外面的 `ModifiedContent<…>` 链和泛型实参照常保留。关联类型 witness 和 field record 走同一个 rewriter。
- **两支都保留**。rewriter 用满足版本检查的那一支替换（不看当前系统是哪个版本），同时把每个 thunk 的全部候选记进一个账本；要另一支时用「选第 n 支」再跑一遍 rewriter，得到整条 witness 按那一支替换后的全文。这就是模型里 `ResolvedAssociatedTypeWitness.conditionalCandidates` 的来源（每支带平台版本条件、thunk 那一支的类型、整条 witness 全文），也是 `interface` / `dump` 里 `typealias` 上方那几行注释的来源（`ConditionalWitnessComment`）。
- **diff 不看它**。哪个系统上读的二进制不是 ABI 事实，所以候选不进 ABI diff 的 key。
- **失败时**：树保留，引用位置打 `accessor function at N`（这句来自上游 `NodePrinter`，快照归一化认识它）。之前的做法是整棵树放弃、只打一个裸的描述符地址，把实参全丢了。

## 代码地图

```
Sources/Analysis/SwiftThunkAnalysis/
├── SwiftThunkAnalysis.swift                    # 模块说明
├── Instructions/
│   ├── ThunkInstruction.swift                  # 我们自己的指令词汇表（寄存器含 SIMD 寄存器、操作、条件码）
│   └── CapstoneThunkDecoder.swift              # 第一步：Capstone 解码 → 词汇表；函数边界判定（含往回跳的 b）；SIMD 的 q / d 读写与 fmov；movk
├── Analysis/
│   ├── ThunkTypeExpression.swift               # 第三步的值域：类型表达式（含 opaqueType、function、tuple、associatedType、objCClass）、被调方分类、求值环境协议、ThunkBoundDataSymbol
│   ├── ThunkTypeEvaluator.swift                # 第三步：符号求值器，照走控制流，两种分支策略；跟进本镜像内没名字的被调函数（按入口与参数判递归），没动过栈指针的整份采纳；SIMD 字；在运行时拼类型的各个入口
│   ├── ThunkFunctionTypeDecoding.swift         # 函数类型与元组的 flags、参数 flags、标签串：认不出的一律 nil（ThunkFunctionTypeDecoding、ThunkTupleTypeDecoding）
│   ├── RuntimeHelperShapes.swift               # 按形状认剥了符号的 mangled-name 副本与 global actor 垫片
│   ├── AccessorThunkAnalyzer.swift             # 认版本检查（thunk 里、outlined helper 里、拆在两边，或在调用处按寄存器值认）；转跳 thunk；两次策略求值 → 候选列表（哪次是满足支）；没认出的二选一答空
│   ├── AccessorThunkProgram.swift              # 候选、条件、版本检查、降级原因的数据结构
│   └── ThunkRegisterTracker.swift              # 0028 遗留的寄存器跟踪（单次查表读法的回落）
└── Resolution/
    ├── AccessorThunkReader.swift               # 入口：偏移 → 反汇编 → 分析 → 每支的类型节点
    ├── MachOThunkEnvironment.swift             # 第二步：给调用目标起名（accessor 索引、本地符号、形状识别、stub、槽位、跨镜像、bind 槽 → 函数引用）；数据符号分类；解码被跟进的函数；opaque 描述符的位置与实参槽位；cache 里别的镜像的导出名与持有镜像
    ├── LoadedImageFile.swift                   # 已加载镜像 → 它的磁盘文件；地址 → 文件里的偏移
    ├── DependencyImageResolver.swift           # 独立文件：bind 名 → 按搜索路径找到的依赖镜像（直接依赖加它们 re-export 的库）→ 它导出表里的位置（按根镜像共享）；按 segment 找持有某地址的依赖镜像
    ├── ProtocolRequirementDescriptorIndex.swift # 偏移 → 本镜像某协议的要求基址或关联类型要求（剥了符号的描述符靠它命名）
    ├── MetadataAccessorIndex.swift             # accessor 地址 → 类型描述符（按镜像缓存）
    ├── ThunkTypeNodeBuilder.swift              # 第四步：表达式 → 类型名节点；opaqueType 按命名声明分层；函数类型、元组、关联类型、ObjC 类照 _swift_buildDemanglingForMetadata；MetadataNaming 认别的 cache 镜像
    └── AccessorThunkOwnerLayout.swift          # thunk 主人的泛型参数布局（argument(k) 对应哪个参数）

MachOKitExtensions: Sources/MachOAddressResolution/（0.25.0 起在 MachOKitExtensions 包里；从 SwiftThunkAnalysis 抽出，交叉引用的文件模式共用）
├── ImageAddressSpace.swift                     # 共享缓存偏移与地址的换算（三套账的坑就在这里收口；导出表偏移是第四套：相对 mach header）
├── StubChainResolver.swift                     # 桩、stub island、cache 共用 selector 桩：一跳一跳读
├── SlotResolver.swift                          # 指针槽里装着谁：bind 名或 rebase 目标
└── CacheImageLocator.swift                     # cache 里按地址找镜像、读它导出的名字

MachOKitExtensions: Sources/Images/MachODependencies/（0.25.0 起在 MachOKitExtensions 包里）
├── DependencyClosure.swift                     # 依赖闭包的三种遍历：direct、directAndReexported（3.7.0 起）、transitive
├── DependencySearchPath.swift                  # 搜索路径的四种（含 system root）、从文件位置推断、按形状归类
└── FileDependencyLocator.swift                 # 按 load name 找依赖文件：显式文件 → system root → cache

Sources/Output/SwiftDeclarationRendering/
├── AccessorThunkResolution.swift               # 渲染层用的 resolver（默认就是反汇编读取器，可带搜索路径）与宿主 / 测试注入点
├── ConditionalWitnessComment.swift             # `typealias` 上方那几行分支注释
├── AccessorThunkReferenceReader.swift          # 引用在哪种坐标里；文件的直接读，进程内的转给下一个
├── LoadedImageThunkAnswers.swift               # 进程内：每个镜像一份，在锁里从磁盘文件读，记住答案，管文件一侧缓存的去留
├── InProcessAccessorFunctionResolution.swift   # 进程内问 runtime，答得出就用它的类型
└── Extensions/Node+OpaqueType.swift            # rewriter、候选账本、按支重跑
```

## 验证与怎么信它

- **合成指令序列的单元测试**（`ThunkTypeEvaluatorTests`、`AccessorThunkAnalyzerTests`）：不用二进制，手写十几条指令钉每条求值规则——accessor 链与尾调用、栈传参、见证表跳过、未知调用降级、缓存探测形态、常量 metadata、mangled name 实例化、跟进合并函数体（含递归 / 深度 / 可用性检查不跟进 / 经寄存器的调用不进回退）。
- **现场编译的 fixture**（`StandaloneFileThunkResolutionTests`、`MergedAccessorFixtureTests`）：跨镜像 bind 的泛型 `Mutex<Set<Element>>` 字段，和用前端开关造出来的合并 accessor（三个 `Mutex<本地 struct>` 字段，带符号与剥掉本地符号两份都要读成一样）。
- **fixture**（`FieldRecordThunkResolutionTests`、两套快照）：`SwiftFixture` 里 `AccessorFunctionReferences` 命名空间的 `~Copyable` 字段，要求读成源码声明的 `NoncopyableResourceTest` / `NoncopyableGenericBoxTest<Int>`，不随系统版本漂移。
- **真实框架**（`AccessorThunkReaderTests`、`OpaqueTypeRenderingTests`，归档 cache 门控的 `ArchivedMacOSCacheSwiftUICoreMergedAccessorTests` 与 `ArchivedIOSCacheThunkTests`）：SwiftUI 的 17 条 witness 全部解出、两支都在、注释打出来；SwiftUICore 两个合并 accessor 字段在 macOS 26.6 的 cache 上读成 `Mutex<…>`；iOS 26.3 设备 cache 上经 stub island 的字段与 witness 全部解出；iOS 27.0 设备 cache 里 Welcome 离 SwiftUI 超过 4 GB，它那条带版本条件的 witness 经远跳解出两支（`ArchivedIOSCacheFarJumpThunkTests`）。合并 accessor 那组原名 `HostCacheSwiftUICoreMergedAccessorTests`，读的是宿主 cache。宿主升到 macOS 26.7 / 27.0 后，SwiftUICore 这两个字段的 mangled name 直接写出 `Synchronization.Mutex<…>`，不再经 accessor，测试便无字段可读、一直红着（2026-09-17 起）。2026-09-26 改为固定读 26.6 归档并改名。
- **解码器**（`CapstoneThunkDecoderTests`，真实编码）：条件跳转带目标、`brk` 是陷阱、不认识的指令报它写的寄存器、PAC 指令保值。
- **oracle 测试**（`ConstructedThunkOracleTests`）：这是整套功能里最重要的一条。对 SwiftUI 每个非泛型 conformer 的每条 kind-9 witness，离线读出的答案必须和进程内 runtime 执行 thunk 得到的答案逐字相等（私有上下文的拼写做归一化）。它抓的正是「真实、全限定、错误」的读法——0028 第一版的两处误读（漏掉尾调用、把中间结果当答案）都是它揪出来的。
- **进程内从文件读**：`LoadedImageFileTests` 对缓存镜像与独立镜像的每个类型描述符核对「内存里的地址」与「换算出的文件偏移」读出同一个名字，并钉住文件被删、换成别的构建、加密时不用；`LoadedImageThunkAnswersTests` 钉只读一次、并发、随镜像释放；`InProcessAccessorFunctionResolutionTests` 拿 SwiftUI 的每条 witness 与离线读法、runtime 逐条比；`FieldRecordThunkResolutionTests` 比 fixture 的字段。
- **按体积优化编出的 thunk**：合成指令序列钉规则——`CapstoneThunkDecoderTests` 用 ControlCenter 里的真实编码测 SIMD 读写、用 Mist 与 widget 扩展里的真实编码测 `fmov`，`ThunkTypeEvaluatorTests` 测 SIMD 字经栈往返与经 `fmov` 进出通用寄存器、没动过栈指针的 helper 整份采纳而开栈帧的照旧作废、半途结束的 helper 不采纳（换方向重跑，两个方向都没离开就按 AAPCS）、尾调用到认不出的目标先作废寄存器、opaque 元数据调用，`AccessorThunkAnalyzerTests` 测经 helper 的版本检查（helper 先取实参、形状不对或动了栈指针时不认）。`OpaqueTypeDescriptorEnvironmentTests` 测描述符的定位与槽位数法，`OpaqueTypeNodeBuilderTests` 拿编译器自己写的引用对照节点形状（按名 bind、本镜像地址、分层），`AbstractMangledNameInstantiationTests` 钉 `AbstractV2` 入口。端到端：`OutlinedAccessorThunkFixtureTests` 把同一份探针按 `-Osize` 与 `-O` 现编两份（前提断言两份真的不同：一份经 helper、一份直接调检查函数），两个 `Body` 两支都要读出且两份一致；`ReexportedDependencyResolutionTests` 钉 SwiftUICore 里的 accessor 与 `onChange` 描述符经 re-export 找得到；`OutlinedAccessorThunkInterfaceTests`（`SwiftInterfaceTests`）看 interface 文本与分支注释；`ControlCenterOutlinedThunkTests` 按 arm64e slice 的 `LC_UUID` 门控，逐个核对四个 thunk 的版本与两支，别的构建直接跳过。
- **在运行时拼类型的 thunk**：`RuntimeBuiltThunkFixtureTests` 把一份小探针按 `-O`、macOS 15 目标现编成 dylib，再出一份 `strip -x` 的副本，每个字段（`Mutex<()>`、函数类型、元组、关联类型、ObjC 类……）一条断言，两份都要读出；非泛型字段的离线读法要与 `dlopen` 后 runtime 给的答案一致（`concreteFieldsMatchTheRuntime`），期望类型的字面量用编译器自己的 `…vpfi` 符号核对（`expectedTypeIsTheTypeTheCompilerMangled`）。规则用合成序列钉：`RuntimeHelperShapesTests`（四种写法的副本、别名、递归、垫片）、`BoundDataSymbolTests`（数据符号分类与 +8）、`ThunkTypeEvaluatorTests`（重入、`movk`、各入口、拒绝条件）、`StrippedProtocolDescriptorTests`（从协议描述符认出剥了符号的描述符）、`AccessorThunkAnalyzerTests`（拆开的版本检查、在调用处按寄存器值认的检查与它的拒绝条件、转跳 thunk 与第一条是 `b X` 的 thunk、不是版本检查的调用、没认出的二选一答空、noncopyable 字段的门、被跟进的函数在两个类型之间选）、`ForeignCacheMetadataNamingTests`（别的 cache 镜像里的常量 metadata 与 ObjC 类；别的 cache 的镜像不算持有者）、`PrespecializedMetadataNamingTests`（泛型类型预特化的 record 不命名）；节点形状由 `RuntimeBuiltTypeNodeTests` 拿真实 mangled name 对照（含用 `@objc(Name)` 改了名的 Swift 类）；读探针镜像的套件都要声明 `ExclusiveImageAccess(RuntimeBuiltProbe.moduleName)`，`ProbeImageExclusivityScanTests` 扫源码查漏。只有真实样本才有的形状（重入、垫片、拆开的检查、Ghostty 那种在共用函数体里的检查、cache 里别的镜像）由 `ThirdPartyAppThunkSampleTests` 与 `CacheFrameworkThunkSampleTests` 钉，按文件路径与 `LC_UUID` 门控，对不上就跳过。普查本身是 `Scripts/AccessorThunkSurvey/survey.py`，它的 `--compare` 把两次运行里变了的行逐行归类（`resolved`、`regressed`、`retyped`……），出现「读出变占位」（`regressed`）或「换了类型」（`retyped`）就以退出码 1 结束——这两种是改动绝不能带来的，出现了要逐条对着机器码判读；一个二进制渲染失败（基线退出码 0、这次非 0，比如崩溃或超时）、只在一边、或缺了输出文件，同样算失败，因为被截断的输出看上去只是占位变少了。
- **调查用探针**（`RealThunkShapeProbe`、`ThunkResolutionSurveyProbe`，默认禁用）：把 SwiftUI 每个不同形态的 thunk 或每条引用的解析结果打印出来，遇到新形态时临时启用看一眼。

## 已知降级

下表的「那一支留占位符」都指：thunk 有版本检查时，一支读不出，整个 thunk 留占位符（见前文「宁可不猜」）；没有版本检查的 thunk 只有一支。

| 情况 | 行为 |
|---|---|
| x86_64 | 不做，只有 ARM64 解码器；那一支留占位符 |
| thunk 调了认不出的函数 | 整个 thunk 留占位符：有版本检查时，只读出一支分不清那是不是当前平台的类型；限制列表照旧记原因 |
| 进程内，镜像没有可读的文件（路径上没有文件或已换成别的构建、FairPlay 加密、系统没有缓存文件） | 只剩 runtime 能答的那些，其余留占位符，没有分支注释 |
| 进程内的 class conformer | 不问 runtime（实参区偏移不是常量，也没有实测样本），从文件读 |
| `csel` 的条件码没建模 | 那一支留占位符（在两个真类型之间抛硬币比占位符更糟） |
| 被跟进的函数又调了认不出、也解码不了的东西；或跟进深度超过 4；或递归（同一入口、进入时 `x0`–`x7` 完全相同） | 那一支留占位符。合并 accessor 的符号名（`merged type metadata accessor for Any?`）是合并前某一份的名字，仍然绝不当答案——曾把 `Mutex<Storage>` 印成 `Array<LayoutDirection>` |
| 写回式访存里，往栈上的前序写回（`stp x29, x30, [sp, #-16]!`）以外的形式：后序写回、基址不在栈上 | 栈指针变未知、整个栈模型作废，靠栈上值的那一支留占位符。前序写回按位移挪栈指针、保留栈内容（开了栈帧的回部署 helper 靠它读到调用方的参数数组）；普查里没有遇到别的形式 |
| 遇到不认识的条件跳转（`b.cond` / `tbz` / `tbnz` / `ccmp` 之后的 `b.eq`），且直行落点不是 `brk` | 那一支放弃，限制列表记 `conditionalBranchNotModelled`。thunk 本身只有 arm64e 尾声那种，落点是 `brk`，按跳走处理；剥了符号的 mangled-name 副本里有 `ccmp; b.eq`、`tbnz #63`，靠按形状认出副本、不跟进去绕开 |
| witness 按名字引用了别的镜像的 `some` 类型（独立文件对别的镜像的 bind），而搜索路径里找不到那个镜像 | 引用留着不展开，两条路都拼成 textual interface 的 `@_opaqueReturnTypeOf("$s…", n) __<实参>`（dump 再附 `/* owner declaration */`），2026-09-18 起；之前 dump 印 `<<opaque return type of …>>`、interface 一度把节点的实参表当类型印出来（`typealias B = 那个 conformer`） |
| `_swift_runtimeSupportsNoncopyableTypes` 的 GOT 槽在 cache 文件里是 0（弱引用，cache 里没有名字留下） | 标志判定不了，两种策略各跑一遍：一支什么都不调、直接答空元组的 metadata（`$sytN + 8`），那是编译器给不支持 noncopyable 泛型的旧 runtime 的替身（`GenReflection.cpp`），取另一支作答。以前靠「条件为假」那遍先跑、碰巧是支持那一支；两支读出不同类型又认不出是这个替身时，整个 thunk 答空 |
| 独立文件的依赖镜像找不到（bind 名没有镜像导出它） | 留占位符，限制列表里记 `calleeInUnlocatedImage`；给 `--dependency-search-path` 或宿主传路径 |
| 依赖镜像里有两个导出同名符号的 | 按名字在直接依赖、再到 re-export 进来的库里依次找，取第一个；不按 bind 的 ordinal 精确解析 |
| 开栈帧的 outlined helper（outliner 在 helper 里自己保存返回地址的那种） | 照旧按 AAPCS 处理，不采纳它设的寄存器与栈槽；靠这些值的那一支留占位符。2026-12 普查的 517 个二进制里没有 |
| opaque 类型分支的描述符、或常量 metadata 落在 cache 里另一个镜像，而那个镜像在该地址没有导出名 | opaque 描述符：那一支留占位符（普查里 49 个这样的 thunk 都有导出名）。常量 metadata：退回读 record，struct / enum / optional 读得出，class 读不出 |
| opaque 类型分支的实参分不清层（`Outer<A>.Inner` 对 `Outer.Inner<A>`、局部声明、参数包、被 same-type 要求固定的参数），或描述符的层次读不出 | 那一支留占位符 |
| SIMD 寄存器的 `s` / `h` / `b` 宽度、宽度不同的成对读写、literal load、带索引或写回式的读写；`fmov` 除 `x` 与 `d` 之间搬运以外的形式（`w` / `s` / `h`、`v0.d[1]`、`d` 到 `d`、立即数） | 不建模，写到的寄存器作废 |
| app 内嵌的框架（`Contents/Frameworks` 经 `@rpath` 链接） | 默认搜索路径推不出，调用目标或描述符在那里的留占位符，限制列表记 `calleeInUnlocatedImage`；给 `--dependency-search-path` 指向那个目录能读出。第三方普查剩下的 2 处里有一处是它（Telegram 的 `SharedCore.framework`）；另一处是 TestFlight 的三支嵌套版本检查，见下面「一个 thunk 里看到两次版本检查」那一行 |
| 剥了符号的 mangled-name 副本与 global actor 垫片，形状与判据有任何一处不同（多于 6 条建栈帧指令、调用不止一次、generic environment 不是 0、垫片向 `dlsym` 要别的名字……） | 不认，当没名字的函数跟进，通常留占位符 |
| thunk 自己直接调 `swift_getTypeByMangledNameInContext*`（带 generic environment、名字指针现算） | 不建模，留占位符；普查里没有遇到 |
| 可微函数类型（`swift_getFunctionTypeMetadataDifferentiable`、differentiable 位、`@noDerivative`）、带参数包的函数类型、扩展 flags 里的 inverted protocols；任何 flag 字里未定义的位 | 答 `nil`，留占位符 |
| 元组标签是 SE-0451 的 raw identifier（反引号、U+00A0）、标签在运行时才拼（参数包）；关联类型名表里的 raw identifier | 答 `nil`，留占位符 |
| 关联类型的遵循者是具体类型，或两个描述符不属于同一个协议；剥了符号的描述符所在协议的名表与关联类型要求对不上 | 答 `nil`，留占位符 |
| `swift_getExistentialTypeMetadata`、`swift_getMetatypeMetadata`、`swift_getExistentialMetatypeMetadata` | 没建模，认作认不出的调用；普查里没有遇到 |
| 转跳 thunk 连跳超过两次 | 整个 thunk 答空，记 `noRecognizedShape` |
| zippered 构建的 8 参数版本检查（`__isPlatformOrVariantPlatformVersionAtLeast`） | 认不出；没有样本 |
| 检查函数没有名字（被剥了符号）、四个参数又分散在 helper 与 thunk 两边的版本检查 | 不按寄存器值认，检查没认出，整个 thunk 留占位（按下一行的规则）。普查里剩 3 个：Photos 的 `257468`、`258468`，AgenticFeedbackUI 的 `5607908324`。可以按函数体的形状认出被剥了名的检查函数，还没做 |
| 没认出的二选一：版本检查的 platform 不合法、立即数乱序，或别的判定不了的条件选出两个不同的类型 | 整个 thunk 答空，记 `selectionNotRecognized`；被跟进的函数这样选时，这次调用的结果按未知处理。noncopyable 字段的门是唯一认得出的例外（见上面 `_swift_runtimeSupportsNoncopyableTypes` 那一行） |
| 一个 thunk 里看到两次版本检查（形状认出一次、运行中又看到另一次，或运行中看到两次） | 整个 thunk 答空，记 `selectionNotRecognized`。第三方普查里剩 1 个：TestFlight 的 `1142412`，两次调用剥了名的检查函数，先查 macOS 26、满足支里再查 macOS 13，三支嵌套 |

## 术语对照

| 术语 | 意思 |
|---|---|
| mangled name | 编译器给类型 / 符号编码后的名字串，例如 `Si` = `Swift.Int` |
| demangle | 把 mangled name 解回可读的类型树（`Node`） |
| metadata | 运行时描述一个具体类型的数据块；泛型类型每种实参组合各一块 |
| metadata accessor | 编译器为每个类型生成的函数，给它泛型实参、它返回 metadata |
| thunk | 编译器生成的一小段代理函数；本文里特指 kind-9 引用指向的 metadata accessor thunk |
| symbolic reference | mangled name 里嵌的「指针」而不是名字；kind 9 指向函数，其它 kind 指向描述符 |
| descriptor | 类型 / protocol 的静态描述符，写在二进制里，离线可读；metadata 是它的运行时化身 |
| witness table | 某类型对某 protocol 的实现表；传给泛型 accessor 时和类型实参并排，但不是类型 |
| stub / GOT 槽 | 跨镜像调用的桥接代码和它读的地址槽位 |
| bind / rebase | GOT 槽位的两种内容：bind 是一个符号名，加载时才由 dyld 换成地址（独立文件）；rebase 是已经写好的地址（cache 里）|
| tail call | 用 `b` 跳到另一个函数、把它的返回值当自己的返回值；不会跳回来 |
| `blr` / `br` | 经寄存器的调用 / 跳转：目标不写在指令里，而是寄存器里当时的值 |
| stub island | cache 构建器塞在镜像之间的跳板，`adrp / add / br` 直接算出目标，`bl` 够不着的远调用靠它中转；iOS 设备 cache 里的跨镜像调用几乎都经它 |
| `pacia` / `autda` / `xpaci` | arm64e 给指针签名 / 验签 / 去签名的指令；对我们来说指针还是那个指针 |
| `brk` | 陷阱指令，执行到就崩；尾声验签失败走这里 |
| merged function（`…Tm`） | 编译器把若干字节相同的函数体合并成一份；符号名保留其中一份的名字，看名字猜不出调用方要的是哪一个 |
| SE-0360 | 允许 `some P` 在 `if #available` 两支返回不同类型的 Swift 提案 |
| `__isPlatformVersionAtLeast` | compiler-rt 的版本检查函数，参数是平台编号和三段版本号 |
| machine outliner | 编译器后端的体积优化：把二进制里重复出现的指令序列抽成一个小函数，原处换成 `bl`；`-Osize` 下常见 |
| outlined helper | machine outliner 抽出来的小函数。不开栈帧，在调用方的栈帧里替调用方设寄存器、写栈槽；未剥符号时叫 `_OUTLINED_FUNCTION_<n>`。见 [术语表](../Glossary.md#outlined-helper) |
| frameless callee | 一次也没动过栈指针的被调函数；求值器把它离开时的整份状态当成调用方的 |
| AAPCS64 | ARM64 的过程调用约定：`x0`–`x17` 由调用方保存（调用后不可信），`x19`–`x28` 与 `v8`–`v15` 的低 64 位由被调方保存 |
| SIMD&FP 寄存器（`q` / `d`） | ARM64 的 `v0`–`v31`，按宽度写成 `q`（128 位）、`d`（64 位）等；thunk 用 `q` 一次搬两个指针 |
| re-export（`LC_REEXPORT_DYLIB`） | 一个库声明「另一个库导出的符号也算我的」；dyld 解析指向它的 bind 时连同被 re-export 的库一起找。macOS 上 SwiftUI re-export 了 SwiftUICore |
| `swift_getOpaqueTypeMetadata2` | runtime 按 opaque 描述符、序号和实参缓冲区取一个 opaque 类型的 metadata |
| runtime helper copy（运行时 helper 副本） | 编译器复制进每个镜像的运行时 helper，例如 `__swift_instantiateConcreteTypeFromMangledName*`；剥了符号后没有名字，按形状认。见 [术语表](../Glossary.md#runtime-helper-copy运行时-helper-副本) |
| full metadata 与地址点 | metadata 指针指的位置叫地址点，它前面还有 header（value witness table 指针等），连 header 在内叫 full metadata。runtime 自己定义的 `$sytN` 一类符号指在地址点前 8 字节，编译器发的 `…N` 就指地址点 |
| `movk` | 只替换寄存器里的 16 位、保留其余位的立即数搬运；函数类型的 flags 字常用 `mov` 加 `movk` 拼出 |
| global actor 垫片 | 兼容库 `libswiftCompatibilityConcurrency.a` 给没有并发 runtime 的部署目标链进来的 `swift_getFunctionTypeMetadataGlobalActorBackDeploy`，经 `dlsym` 找到真正的入口 |
| 转跳 thunk | 整个函数只有一条 `b`，跳到真正干活的函数 |

## 延伸阅读

- 进度看板：[OpaqueTypeResolutionProgress.md](OpaqueTypeResolutionProgress.md)，三种写法的状态、样本实测、各批次与待办。
- 提案 [0028](../Evolutions/0028-offline-opaque-accessor-thunk-resolution.md)（离线反汇编读取、两支进模型、进程内路径）和 [0029](../Evolutions/0029-thunk-type-construction-evaluation.md)（符号求值器、field record 接入），决策日志里有每一步为什么这样做。
- 提案 [standalone-file-thunk-resolution](../Evolutions/0030-standalone-file-thunk-resolution.md)（独立文件：回退误判、跨镜像 bind、带符号的专用 accessor）、[merged-accessor-inline-evaluation](../Evolutions/0031-merged-accessor-inline-evaluation.md)（合并 accessor：跟进被调函数、`blr`、bind 槽当函数引用）、[cache-stub-islands-and-unmodelled-instructions](../Evolutions/0032-cache-stub-islands-and-unmodelled-instructions.md)（iOS 设备 cache 的跳板；不认识的指令不再被跳过）和 [by-name-opaque-reference-expansion](../Evolutions/0033-by-name-opaque-reference-expansion.md)（按名字引用别的镜像的 opaque 类型），[outlined-accessor-thunks](../Evolutions/0119-outlined-accessor-thunks.md)（outlined helper、opaque 类型分支、SIMD 寄存器、跟随 re-export 的依赖查找），以及 [runtime-built-thunk-types](../Evolutions/0120-runtime-built-thunk-types.md)（在运行时拼类型的 thunk；落地步骤里有每一步的普查数字与样本判读）。
- MachOKitExtensions 的 [DependencyResolution.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/DependencyResolution.md)：依赖闭包的三种遍历各给谁用。
- [AccessorFunctionReferenceRendering.md](AccessorFunctionReferenceRendering.md)：渲染路径的演进阶梯（占位 → 进程内 → 离线反汇编 → 类型构造求值）与实测数据。
- 任务报告：[2026-09-11 首批](TaskReports/2026-09-11-offline-accessor-thunk-resolution.md)、[2026-09-11 收尾](TaskReports/2026-09-11-accessor-thunk-resolution-follow-up.md)、[2026-09-12 求值器与后续](TaskReports/2026-09-12-thunk-type-construction-evaluation.md)、[2026-09-13 独立文件](TaskReports/2026-09-13-standalone-file-thunk-resolution.md)、[2026-09-13 合并 accessor](TaskReports/2026-09-13-merged-accessor-inline-evaluation.md)、[2026-09-13 stub island](TaskReports/2026-09-13-cache-stub-islands.md)、[2026-09-13 按名引用](TaskReports/2026-09-13-by-name-opaque-reference-expansion.md)。
