# `GenericSpecializationFixture`

> 类型参考文档（type reference），属于 [测试支持模块](../TestSupport.md)，随代码维护。读者：维护者。
> 文件：`Sources/TestSupport/SwiftSectionTestingSupport/GenericSpecializationFixture.swift`、`GenericSpecializationFixtureIndexers.swift`、`GenericSpecializationTestingEnvironment.swift`。

## 它是什么

泛型特化（`SwiftSpecialization` 的 `GenericSpecializer`）有两条路径：进程内经 `MachOImage` 调 metadata accessor 真的实例化，离线经 `MachOFile` 只读二进制推出同样的结果（提案 [0069](../../../Evolutions/0069-offline-generic-specialization.md)）。这三个文件给特化测试提供两套环境：

- **`GenericSpecializationFixture`**：一份写在字符串里的源码，测试时编成 dylib，同一份二进制既当 `MachOFile` 读（离线路径），又 `dlopen` 进测试进程当 `MachOImage` 读（运行时路径）。两边读的是同一个二进制，测试才能把两条路径的输出逐字节对照。`GenericSpecializationFixtureIndexers` 为两条路径各备一个准备好的 indexer。
- **`GenericSpecializationTestingEnvironment`**：一个协议，遵循它的套件读的是**测试可执行文件自己**（`MachOImage.current()`），被特化的类型直接写在测试源码里（例如 `GenericSpecializationTests` 里的 `TestGenericStruct`）。只有运行时路径。

它也是本模块其余二十来个现场编译 fixture 的样板：一个 `package enum`，源码是字符串常量，经 MachOKitExtensions 的 `FixtureCompiler` 编译，提供 `machOFile()` 之类的入口。

## 用法与生命周期

```swift
// Offline and runtime side by side, as OfflineSpecializationParityTests does.
let runtimeIndexer = try await GenericSpecializationFixtureIndexers.shared.runtime()
let offlineIndexer = try await GenericSpecializationFixtureIndexers.shared.offline()

let runtimeDefinition = try GenericSpecializationFixtureIndexers.typeDefinition(
    named: "PairBox",
    in: runtimeIndexer
)
let offlineDefinition = try GenericSpecializationFixtureIndexers.typeDefinition(
    named: "PairBox",
    in: offlineIndexer
)
// Specialize both with the same selection and compare the printed interfaces.
```

```swift
// A suite over types declared in the test target itself.
struct MakeRequest: GenericSpecializationTestingEnvironment {
    @Test func basicShape() async throws {
        let descriptor = try structDescriptor(named: "TestGenericStruct")
        let specializer = GenericSpecializer(
            machO: machO,
            conformanceProvider: IndexerConformanceProvider(indexer: try await indexer)
        )
        let request = try specializer.makeRequest(for: TypeContextDescriptorWrapper.struct(descriptor))
        #expect(request.parameters.count == 3)
    }
}
```

生命周期：fixture 每个进程编一次（`FixtureCompiler.shared`，产物在进程退出时删掉的临时目录里）；`loadedImage()` `dlopen` 之后不再卸载。两个 indexer 缓存都是进程级的 actor：`GenericSpecializationFixtureIndexers.shared` 与 `GenericSpecializationTestingEnvironment` 背后的私有 `SharedSpecializationIndexerCache`，第一次请求时建好并 `prepare()`，之后所有套件拿同一个引用，到进程结束都不释放，这些镜像的每镜像缓存因此也一直活着。

## 两个 indexer

| 入口 | 主镜像 | 子 indexer |
|---|---|---|
| `GenericSpecializationFixtureIndexers.shared.runtime()` | 加载进进程的 fixture（`MachOImage`） | 进程里的 `libswiftCore` |
| `GenericSpecializationFixtureIndexers.shared.offline()` | fixture 文件（`MachOFile`，经 `HostSlice` 取本机 slice） | 本机 dyld shared cache 里的 `libswiftCore`（经 `FullDyldCache.cachedHost`） |
| `GenericSpecializationTestingEnvironment.indexer` | 测试可执行文件（`MachOImage.current()`） | `Foundation`、`libswiftCore` |

挂标准库是为了它的协议与遵循：`Hashable` 声明在那里，`String` 对它的遵循也在那里，特化找候选类型和 witness table 都要用。

## fixture 里有什么

源码分三组，注释里写着每个形态是冲着哪个问题来的：

- **泛型参数深度**：一个深度只算声明了参数的上下文。`DepthOuter<OuterElement>.Middle.Inner<InnerElement>` 里 `Middle` 不声明参数，所以 `InnerElement` 在深度 1；`extension DepthOuter.SecondMiddle where OuterElement == Int` 一个 extension 跨两个深度，里面的 `DeepConstrainedInner` 的参数在深度 2。按祖先个数数深度的读取器两处都会错，`CLAUDE.md` 的「Work in progress」记着八处这样的历史错误。`TiedParameterPair<First, Second> where First == Second` 测被绑死、不带 key argument 的参数。
- **离线与运行时一致**：离线特化能打印的每种形态各一个，struct、带泛型父类的 class、 single-payload 与 multi-payload 枚举、关联类型字段、继承或新增参数的嵌套类型、private 类型、嵌在别的模块类型的 extension 里的类型（`extension Int { struct IntExtensionBox }`），以及给 `.boundGeneric` 参数用的宿主。
- **约束检查**：离线预检查的每种 requirement 各一个类型（`ClassBound`、`BaseClassBound`、`ProtocolBound`、`ElementSameType`、`ElementHashable`），旁边配满足与不满足的实参类型。

编译参数固定为 `-swift-version 5 -Onone`：钉住语言模式，CI 与更新的本地工具链才编出同样的东西；`-Onone` 保住没人引用的 private 类型。开头那个用不上的 `FixtureAnchor` class 是为绕开 MachOKit 0.52.103 之前的越界读留下的，现在已不需要，删掉会动已钉住的结果（[FixtureTestingAndContinuousIntegration.md](../../FixtureTestingAndContinuousIntegration.md)「现场编译的 fixture 为什么都带一个 class」）。源文件名固定为 `Fixture.swift`：private discriminator 由文件名哈希得出。

## 契约与陷阱

- **按 `declaredNameForTesting` 找定义**：`typeDefinition(named:in:)` 就是这样做的。用 `currentName` 时，测试可执行文件里的函数局部类型会冒充同名候选（[ReviewAdjudications A52](../../ReviewAdjudications.md)）。
- **`GenericSpecializationTestingEnvironment` 的 `structDescriptor(named:)` 等按子串匹配，取第一个**：它扫的是整个测试可执行文件，名字要起得足够独特，不然会拿到别的类型。`inProcessStructDescriptor(named:)` 额外把描述符绑到进程内读取器上，给调用无参数读取形式的代码用。
- **fixture 的类型名都唯一**，`typeContextDescriptor(named:in:)` 只比不带限定的名字。
- **改 fixture 源码会改变所有用它的测试的输入**：新形态尽量加新类型，不改已有类型的字段。
- **离线一侧依赖本机 dyld shared cache**：没有 host cache 或里面找不到 `libswiftCore` 时 `offline()` 直接失败。

## 测试

用 `GenericSpecializationFixture` 的套件：`OfflineSpecializationParityTests`、`OfflineSpecializationTests`、`OfflineConditionalConformanceTests`、`CanonicalParameterDepthTests`、`TiedParameterInstantiationTests`、`InstantiatedTypeNameTests`、`ConcurrentSpecializationTests`、`SpecializationEntryPointExecutorTests`（SwiftSpecializationTests），`GenericParameterDepthDumpTests`（SwiftDumpTests），`GenericParameterDepthNamingTests`（SwiftInterfaceTests），`BoundInstantiationLayoutTests`、`ExtensionContextInstantiationLayoutTests`、`AccessorThunkOwnerLayoutDepthTests`（SwiftLayoutTests）。

遵循 `GenericSpecializationTestingEnvironment` 的套件：`GenericSpecializationTests`、`SpecializedRuntimeTypeNameTests`、`GenericTypeNameSubstitutionEndToEndTests`、`SpecializedExportStatusTests`（SwiftSpecializationTests），`EnumCaseRenderingParityTests`（SwiftPrintingTests）。

## 相关文档

- [TestSupport.md](../TestSupport.md)：所属模块的总结。
- [OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md)：离线特化与深度布局。
- 提案 [0069-offline-generic-specialization](../../../Evolutions/0069-offline-generic-specialization.md)。
- MachOKitExtensions 的 [TestingSupport.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/TestingSupport.md)：`FixtureCompiler`、`HostSlice`。
