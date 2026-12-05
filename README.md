# 全支线任务提示 · MiChangSheng QuestHint

把 [BWIKI《全支线攻略指南》](https://wiki.biligame.com/michangsheng/) 收录的 **139 条支线**接入《觅长生》任务面板的「传闻」Tab，让你在游戏内直接看到：哪些支线还没做、什么时候开始、什么时候到期、哪些值得优先做。

基于 **Next** Mod 框架（BepInEx）开发，纯 Lua + JSON 数据，无额外依赖。

- 当前版本：**1.11**
- 适用游戏：觅长生（SkySwordKill）
- 作者：BigPigHaaa

---

## 功能

### 支线全部进面板
139 条支线一次性接入「传闻」Tab，不需要再翻 Wiki 对照坐标。

### 三种状态实时判定
| 状态 | 表现 |
|---|---|
| 未开始 | 只显示**最近 N 条**（默认 5，可调 1–10），按游戏时间排序，标注「即将开始」 |
| 进行中 | 标注「进行中」 |
| 已完成 / 已过期 | 自动隐藏 |

判定依据是**游戏内时间、境界、原版任务进度、唯一道具是否已获取**四项，实时计算，不需要手动标记。

### 攻略标签
按 BWIKI 攻略标注 **重要**、**推荐**、**唯一道具获取**，优先做哪些一目了然。

### 不碰原版任务
只增删本 Mod 自己注入的任务实例（ID `9000xx11` / `9000xx12`），**绝不修改游戏原有任务**。

---

## 设置项

| 设置 | 说明 | 默认 |
|---|---|---|
| 启用全支线任务提示 | 关闭后不再向任务面板注入任何内容（不会删除或修改原版任务） | 开 |
| 「即将开始」显示数量 | 按游戏时间排序，只显示最近的 N 个未开始支线 | 5（1–10） |
| 严格先决条件 | 开启：前置支线无法判定为已完成就不显示后续，避免谎报「进行中」<br>关闭：时间到了就显示，可能在没做前置时提前看到后续 | 开 |
| 无记录支线到期归档 | 约一半支线在游戏里查不到任何进度（纯场景探索、对话剧情等），无法判断做完没有。开启后这些条目一跨出本境界就不再提示；代价是跨境界后还没做的也会被收起 | 开 |

---

## 安装

1. 确认已安装 **Next** 框架（BepInEx 插件）
2. 把本仓库的文件放进游戏根目录的 `plugins\Next\mod全支线任务提示\` 下

最终结构应为：

```
游戏根目录/
└── plugins/
    └── Next/
        └── mod全支线任务提示/
            ├── Config/
            │   └── modConfig.json
            ├── Data/
            │   ├── TaskInfoJsonData.json
            │   └── TaskJsonData.json
            ├── Lua/
            │   ├── questdata.lua
            │   └── questlogic.lua
            └── NData/
                ├── DialogEvent/
                │   └── refresh.json
                └── DialogTrigger/
                    └── refresh.json
```

进入游戏后自动生效，可在 Mod 设置里调整。

---

## 文件结构说明

| 路径 | 作用 |
|---|---|
| `Config/modConfig.json` | Mod 清单：名称、版本、作者、描述、4 个设置项 |
| `Data/TaskJsonData.json` | 任务实例数据（ID、类型、显示文本等） |
| `Data/TaskInfoJsonData.json` | 任务信息数据 |
| `Lua/questdata.lua` | **139 条支线定义**：名称、起止时间、境界区间、标签、先决条件、判定条件（task / item / skill / dgn / nomel） |
| `Lua/questlogic.lua` | **运行时状态引擎**：读游戏状态 → 判定每条支线处于哪个阶段 → 增删注入的实例 |
| `NData/DialogTrigger/refresh.json` | Next 队列触发器：`EnterGame`、`EnterMapScene` 时触发刷新 |
| `NData/DialogEvent/refresh.json` | 触发后执行 `RunLua*questlogic#refresh` |
| `assets/logo.png` | 工坊图标 |

---

## 实现要点

- **触发时机**：进入游戏、切换地图时刷新。1.11 起**不再挂 `TimeChange`**——实机四轮对照证明它高频派发会打断火山口对话流程（即使函数第一行就 return 仍会卡），而 `EnterMapScene` 实测无害且能覆盖换图推进。
- **传闻 Tab**：任务定义 `Type=0`（对应任务面板 `curType=0`），实例带 `circulation=1`，使 `checkIsGuoShi` 的 Type 0 分支直接返回「未过时」，避免被系统判成「传闻已过时」而隐藏。显示与隐藏完全由本 Mod 控制。
- **差量更新**：状态未变化时不写容器、不刷新 UI，避免时间流逝时任务面板反复重建。
- **日志通道**：走 `Next.Main.LogInfo` / `LogError`（BepInEx 的 `WriteUnityLog = false`，`UnityEngine.Debug.Log` 不会写入 `LogOutput.log`）。

---

## 已知限制

1. **约一半支线没有可查进度**。纯场景探索、对话剧情类支线在游戏内没有任何可读状态，无法自动判断完成与否——这是「无记录支线到期归档」存在的理由，也是它必须牺牲一部分准确性的原因。
2. **严格先决条件关掉后可能提前剧透**。时间条件满足就会显示后续支线名。
3. **数据依赖 Wiki**。支线定义由 BWIKI 攻略整理生成，Wiki 更新后需要重新生成 `questdata.lua`。
4. **未改动原版任务判定逻辑**，因此不会影响成就或原版任务链。

---

## 打包发布

改完代码后，在仓库根目录执行：

```powershell
.\build.ps1
```

脚本会读取 `Config/modConfig.json` 里的名称与版本，生成：

```
dist\全支线任务提示_v1.11.zip
├── plugins/
│   └── Next/
│       └── mod全支线任务提示/   ← Config / Data / Lua / NData
└── logo.png
```

这个 zip 解压到游戏根目录即可用，也可以直接作为工坊/Release 的上传包。

脚本还会做两件事：检查全仓是否残留旧的作者名，以及校验 zip 内路径是否合规。

> 注：`build.ps1` 以 UTF-8 with BOM 保存。PowerShell 5.1 读无 BOM 的 UTF-8 脚本会按 GBK 解析，中文会变乱码——如果你用编辑器改过这个文件，记得保持 BOM。

## 版本号同步

版本号散落在四处（`modConfig.json`、`questlogic.lua` 的 `MOD_VERSION`、README 两处），手工改容易漏——尤其 `MOD_VERSION` 会在游戏日志里打出来，漏改就会出现「清单写 1.12、日志说 1.11」。

```powershell
.\set-version.ps1 1.12           # 一处改全
.\set-version.ps1 1.12 -DryRun   # 只看会改什么
```

按文件聚合写入，同一文件里的多处以一次写完成；**任何一处匹配失败就整体中止**，不会出现改了一半的状态。

刻意**不改**的两处属于历史记录：正文里「1.11 起不再挂 TimeChange」这类说明，以及更新日志里的 `### 1.11` 条目——升版本后请手动补一条新的。

## 数据来源与致谢

- 支线内容整理自 **BWIKI《觅长生》全支线攻略指南**，版权归原 Wiki 贡献者所有。
- Mod 框架：[Next](https://github.com/SkySwordKill-Next)（BepInEx 插件）

---

## 更新日志

### 1.11
- 移除 `TimeChange` 触发器，修复火山口对话被高频刷新打断的问题
- 改用 `EnterGame` + `EnterMapScene` 双触发，覆盖换图推进
- 状态判定改为差量更新，减少任务面板重建

### 1.0
- 首发：139 条支线接入「传闻」Tab，四种状态判定与三个攻略标签

---

## 许可协议

本项目采用 **[CC BY-NC-SA 4.0](LICENSE)**（署名—非商业性使用—相同方式共享 4.0 国际）：

- **署名**：转载或修改请保留作者署名与来源链接，并注明是否做过修改
- **非商业**：不得用于商业目的（包括打包售卖、付费墙后分发）
- **相同方式共享**：修改后的版本必须以同样协议发布

支线数据整理自 BWIKI《觅长生》全支线攻略指南，该部分同样适用此协议。Next 框架版权归其原作者所有。

如需商业授权，请单独联系作者。
