# Project Patches

工程自有文件（例如 `UserPackages/` 下引擎包里的 `.hlsl`）如果需要改，**不要手工改工程文件**。
放到这里，由 App 注入：

- 补丁块用 `// >>> MacGPUSafeGuard patch:<id> begin` / `end` 包裹
- 重复 Apply 幂等；Revert 整块摘掉
- P4 只做 `p4 edit`（checkout），App 永不 `submit` / `add`
- 注入文件（`Resources/templates`）归本仓库所有，不进工程 P4

## manifest.json

```json
{
  "patches": [
    {
      "id": "unique-id",
      "target": "UserPackages/com.unity.render-pipelines.universal@14.0.12/ShaderLibrary/xxx.hlsl",
      "payload": "unique-id.hlsl.inc",
      "anchor": "// 原文中的某一行（补丁插在该行之后）",
      "note": "为什么需要这个补丁"
    }
  ]
}
```

`anchor` 是幂等与安全的锚点：文件版本变更导致锚点消失时，App 会报
`anchor missing` 而不是盲插，避免把补丁插到错误位置。

## 当前状态

manifest 为空：v2.0.0 的 Mac 适配全部在运行时完成（见 `Resources/templates/`），
没有修改工程自有文件。
