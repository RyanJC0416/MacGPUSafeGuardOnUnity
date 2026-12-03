# XYY_Mac_Helper 同事上手指南

让《逍遥游》Unity 工程及策划/客户端日常工作流在 Mac（Apple Silicon / Metal）上开箱即用。

## 准备条件

- macOS 15+，Apple Silicon
- Unity **2022.3.62f2c1**（以工程 `ProjectSettings/ProjectVersion.txt` 为准）
- 已配好 Perforce 命令行 / P4V（`p4 set` 可查到 `P4PORT` / `P4CLIENT` / `P4USER` 且已完成初始 `p4 sync`）
- （可选）`.NET 8+ SDK`（用于自动编译 macOS 原生 `BinCmd` 与启动 Unity MCP `McpServer.dll`）

## 五步上手

1. **安装 App**：从 [Releases](https://github.com/RyanJC0416/XYY_Mac_Helper/releases/latest) 下载 `XYY_Mac_Helper.app.zip`，解压后**拖入 `/Applications/`**（未放在此目录会触发系统隔离，导致应用内自动更新不可用；首次打开若提示未验证开发者，右键 → 打开）。
2. **自动识别环境**：打开 `XYY_Mac_Helper`。App 会自动读取 `p4 set`、识别 Unity 工程根目录与匹配版本的 Editor；如需微调，切到左侧 **设置（`⌘,`）→ Unity / Perforce**。
3. **一键完成 Mac 工程适配**：切到左侧 **Mac 适配（`⌘5`）**，点右上角主按钮（**注入到工程 / 立即打补丁**）：
   - 会按 6 大模块写入 5 个 Metal 运行时脚本（含 `.meta`）并给 21 个跨平台文件（体积云 Metal Shader、BinTools、编辑器与 P4、Wwise 音频、Unity MCP，共 38 处锚点规则）打上局部补丁。
   - 会自动查找（或新建）描述含「Mac 适配」的 pending CL 并纳入其中；**只 checkout，永远不提交**，防止 `p4 sync` / `clean` 将改动冲掉。
   - **全部文件可由 App 幂等重建**：即便全量 `p4 revert` 并 `sync -f` 回 depot 原样，再次点击注入即可逐字节恢复。
4. **开启守护并打开 Unity**：在 **总览（`⌘1`）** 打开 **卡死监控**（防止 Metal 卡死拖垮整机），随后打开 Unity 等待导入编译完成即可正常进 Play / 调试。
5. **日常使用导表、提交与 TAPD 看板**：
   - **导表工具（`⌘2`）**：修改 `original_excel/` 大表后，选表选 Sheet 点击 **导出并 Checkout**，即可生成零公式小表、`data.bytes` 并自动进 CL；也可开启 **BinTools 监听** 改表后 1 秒增量构建。
   - **提交工具（`⌘3`）**：选中 Pending CL 查看 CheckServer 预检规则、做 **对比入库（Reconcile）**、预设 **同步更新** 或点 **开始测试 / 开始提交**。
   - **TAPD 看板（`⌘4`）**：点击 **MCP 授权登录** 后即可拉取本人 Story / Task / Bug、一键开始/完成、复制 P4 关联描述，或点击右上角 **弹出浮窗** 常驻桌面；在提交工具中也可直接点 **关联 TAPD** 写入 CL 描述。

## 它对工程做了什么 / 没做什么

| 做了 | 没做 |
|---|---|
| 运行时给 Metal 补上 StructuredBuffer 兜底与 VG GPU 投影，修黑屏、闪物件与体积云闪烁 | 不修改 `urp_renderer.asset`、ProjectSettings 或美术资源 |
| 通过局部锚点补丁兼容 macOS（Wwise SoundBank、BinCmd arm64、P4 CLI、Unity MCP） | 锚点冲突时直接跳过告警，绝不暴力覆盖他人代码 |
| Play 结束时自动还原被项目画质系统误改的渲染资产 | 绝不在未确认时擅自提交用户 CL |

## 常见问题

- **退出 Play 后 `urp_renderer.asset` 变成可写？** 内容无变化（`p4 diff` 为空），仅是 Unity 去掉了只读位；实际内容改写已被运行时保护拦下。
- **「Mac 适配」提示有待处理条目**：App 升级更新了模板/补丁规则或工程刚同步过 depot 新代码，切到 `Mac 适配（⌘5）` 点一次右上角按钮即可。
- **导表提示缺少 macOS `BinCmd`**：先在 **Mac 适配** 中确保 `BinTools 导表工具` 补丁已打上，并确认本机已安装 `.NET 8+ SDK`，导表工具会自动触发本地编译。
