# XYY_Mac_Helper 同事上手指南

让《逍遥游》Unity 工程在 Mac（Apple Silicon / Metal）上跑起来。

## 前提

- macOS 15+，Apple Silicon
- Unity **2022.3.62f2c1**（版本以工程 `ProjectSettings/ProjectVersion.txt` 为准）
- 已用 P4V 或命令行配好 workspace，并能 `p4 sync` 工程（`p4 set` 里有 P4PORT / P4CLIENT / P4USER）

## 四步

1. 从 [Releases](https://github.com/RyanJC0416/XYY_Mac_Helper/releases/latest) 下载
   `XYY_Mac_Helper.app.zip`，解压后**拖到 `/Applications/`**（不在这里会被系统隔离，自动更新用不了）。
   第一次打开若提示"无法验证开发者"：右键 → 打开。
2. 打开 App。它会自动读 `p4 set`、按 workspace 根目录找到 `client/unity`、按工程版本找 Unity。
   顶部若提示"需要重新注入"属正常。路径没认对就去 **设置 → Unity / Perforce** 手动改。
3. **设置 → 渲染适配 → 注入到工程**。
   - 会写 5 个脚本 + 6 个 `.meta` 到 `Assets/scripts/Performance/`
   - 会自动在 P4 里找一个描述含「Mac 适配」的 pending CL，没有就新建一个，把这 11 个文件 **opened for add**
   - 同时会给 4 个工程自有文件打**局部补丁**（Perforce 工具 macOS 兼容、DataUnion 多值属性、Cutscene 视频平台限制）
   - **只 checkout，永远不提交**。不要 submit 这个 CL——它的作用是让文件在 `p4 sync` / clean 时不被清掉
   - CL 里的 15 个文件**全部能由 App 重建**。已实测：把 15 个文件全 revert、`sync -f` 回 depot 原样、
     删掉注入文件之后，点一次注入就全部恢复，逐字节与原来一致。
4. 打开 Unity（第一次会导入很久），进 Play。主窗口里建议把 **卡死监控** 打开。

## 它对工程做了什么 / 没做什么

| 做了 | 没做 |
|---|---|
| 运行时给 Metal 补上引擎没绑定的 StructuredBuffer（否则石头/地形/草会按视角消失） | 不改任何引擎包、shader、`urp_renderer.asset`、ProjectSettings |
| 打包版里按档位压画质（SSGI 关、云/雾/反射/AO 降档、GPU 粒子丢弃） | Editor 里不改画质，看到的就是项目原配置 |
| Editor 里退出 Play 时，把项目画质系统在 Play 中改动的渲染资产还原 | 不 submit 任何东西 |

## 常见问题

- **退出 Play 后 `urp_renderer.asset` 变成可写了？** 内容没变（`p4 diff` 为空），只是 Unity 去掉了只读位。
  这是 Unity 自己的行为，下次 sync 会恢复。改动内容的写入已被 App 拦下（日志里会有
  "Play 期间有 N 个渲染资产被项目画质系统改动，已还原"）。
- **注入列表显示"有差异"**：App 升级了而工程里还是旧版，再点一次注入即可。状态每 9 秒自动比对，
  也可以点右上角刷新。
- **Unity 版本不一致**：先用 Hub 装工程要求的版本；App 会优先选择与工程一致的那一个。

## 已验证过的路径（v2.3.0）

在一台机器上完整走过：删掉 App 配置 → revert 注入 CL → `p4 clean` 整个 `client/unity`
（Assets / Packages / ProjectSettings / UserPackages，工程文件保持 P4 默认只读）→ App 自动识别配置 →
自动建 CL 并注入 → Unity 打开、编译 0 错误、进 Play 90 秒、Metal 丢 draw 0 次、正常退出、
渲染资产与 depot 一致。
