# 进展记录：回环状态模块（Loopback Status）

本分支基于 willfaust/Madeira `main`（`bbe835d`，madeira-0.3.31）。
上游：https://github.com/willfaust/Madeira

## 目标

以 Madeira 为主体 UI，在现有 JIT 流程旁增加"连接状态"模块：
在点"启用 JIT"之前，逐项显示 Wi-Fi / 隧道 / 回环三项是否就绪，失败项给出修复步骤与跳转。
不改变 Madeira 现有的 JIT、配对、VPN 逻辑。

## 依据（源码结论）

- JIT 只能由 Madeira 自己发起（`StikJITHelper.swift`、`docs/JIT.md`），外部 App 不能替它附加调试器。
- 回环探测沿用 `JITNetwork.swift` 的 `LoopbackProbe`：出口接口须为 utun 且地址在 10.7.0.0/16，再 TCP 连接 `10.7.0.1:62078`。
- 回环只在启用 JIT 的几秒内需要；调试器 detach 后隧道即可关闭（`BuiltinVPN.stopBlocking`）。
- SideStore 的角色：EMProxy（`127.0.0.1:51820`）应答 WireGuard 的 SideStore 隧道（本端 `10.7.0.10`，只路由 `10.7.0.1/32`）。SideStore 需在后台运行且开启 EMProxy。
- JIT 是进程级标志，Madeira 重启后需重新启用。

## 改动文件

| 文件 | 说明 |
|---|---|
| `app/Madeira/LoopbackStatus.swift` | 新增：`LoopbackStatusModel`（三项检测）、`LoopbackStatusRows`（状态行）、`LoopbackFixSheet`（修复步骤）、`LoopbackStatusSection` |
| `app/Madeira/SettingsPages.swift` | 设置 › JIT 顶部加入 Connection 分组 |
| `app/Madeira/JITSetup.swift` | JIT setup 页加入同一分组 |
| `app/Madeira/Onboarding.swift` | WireGuard / LocalDevVPN 引导页显示实时状态 |
| `app/Madeira/Info.plist` | `LSApplicationQueriesSchemes` 增加 `sidestore` |
| `app/Madeira.xcodeproj/project.pbxproj` | 注册新文件 |
| `app/Madeira/Localizable.xcstrings` | 新增 32 条文案（de/es/ko/pt-BR/ru/zh-Hans） |

配置开关：`madeira.cfg` 中 `env.MADEIRA_LOOPBACK_STATUS = 0` 隐藏该模块。
日志标签：`[jit-loopback-status]`。

## 状态

- [x] 模块代码与 UI 接入
- [x] 多语言文案
- [ ] 在 macOS / Xcode 上编译验证（本机无 Swift 工具链）
- [ ] 真机验证：Wi-Fi / 隧道 / 回环三种失败场景的检测与引导
- [ ] 可选：向 Madeira 添加 `madeira://jit?x-success=` 回调，供外部启动器显示 JIT 状态

## P0：移除非 Steam 游戏平台（仅保留 Steam）

目标：把 Madeira 改造成"Steam Deck 模拟器"，删除除 Steam 以外的所有游戏平台代码。

已删除的 40 个 Swift 文件（`git rm`，并从 `project.pbxproj` 移除条目）：

- 库/游戏/云存档页：`EpicLibrary` `EpicGames` `EpicCloud`、`GOGLibrary` `GOGGames` `GOGCloud`、`ItchLibrary` `ItchGames`、`EALibrary` `EAGames`、`AmazonLibrary` `AmazonGames`、`XboxLibrary` `XboxGames`、`GameJoltLibrary`、`BattleNet`
- 平台底层：`SwiftEpic/*`、`SwiftGOG/*`（含 `Galaxy/*`）、`SwiftItch/ItchAPI`、`SwiftEA/*`、`SwiftAmazon/*`、`SwiftGameJolt/*`

保留（非商店逻辑，Mods / GameImport 依赖）：`SwiftItch/ItchArchive.swift`、`itch_7z.c`、`itch_7z.h`，已在 pbxproj 重新登记，`Madeira-Bridging-Header.h` 恢复 `#import "SwiftItch/itch_7z.h"`。

共享代码接回的关键改动：

| 文件 | 说明 |
|---|---|
| `NewLook.swift` | `NewLookStore` 收敛为 `case steam, other` |
| `Library.swift` | 去各 store 的 upsert/remove、store 封面、启动前检查、`Page` 非 Steam case；`gogSetup` 槽改名 `redistSetup`；新增 `LibraryModel.freeSpace(at:)`、`LibraryEntry.amazonTag(_:)`（`import CryptoKit`） |
| `ContentView.swift` | `startLibraryEntry` 去掉 Epic/EA/Xbox 准备流程与 GOG 安装脚本；PhysX 走 `setRedistSetup`；`startWineLinuxEntry` 仅 custom/Steam |
| `StorageManager.swift` | `StorageRow.Kind` 仅 steam/program/clear/remove/info；新增 `StorageUsage.oldStoreRoots` 供 orphan 扫描 |
| `SettingsPages.swift` | `Page` 及全部 switch 仅留 Steam |
| `SteamGames` / `BulkGameActions` / `BatchMove` / `FluxScreens` / `ObeliskLinux` / `GameImports` / `UnityPlayerPrefs` / `GameRecommendationsApply` / `StoreArt` | 去非 Steam 分支与 `@ObservedObject` |
| `VCRedist.swift` | 新增 `RedistProgram` / `RedistSetup`（移植自 `GOGSetup`），标签 `redistsetup`→`physxsetup` |
| `GameImportCore.swift` | 新增 `enum GameImportProgram`（移植自 `ItchProgram` 的 helper/manifestAction/find/choose） |
| `ConfigCatalog.generated.swift` | 删除仅指向已删源文件的 38 行条目，保留 build/ntdll/xgameruntime 相关 |

保留兼容字段：`LibraryEntry` 的 `epicAppName`/`gogProductID`/`itchGameID`/`eaOfferID`/`xboxProductID`/`amazonProductID` 与旧 `library.json` 兼容。

校验（本机无 Swift 工具链，静态检查）：

- 40 个已删文件中提取的 281 个 store 前缀类型名，全仓库复扫仅剩 `GameRecommendations.swift` 注释里的 "BattleNet Test 9"（非类型引用）。
- 各编辑文件花括号平衡；`project.pbxproj` 圆括号/花括号平衡，无悬空 UUID 引用，无指向已删文件的条目。

- [ ] 在 macOS / Xcode 上用 `./tools/build-ipa.sh` 验证编译（本机无法执行）

## 构建

参照上游 `BUILDING.md`：

```sh
git clone --recurse-submodules https://github.com/azurer0xy/Madeira.git
cd Madeira
git checkout feature/loopback-status
./tools/build-ipa.sh
```

## 许可

与上游相同：GPL-3.0-or-later（含 Madeira Converter Exception）。
