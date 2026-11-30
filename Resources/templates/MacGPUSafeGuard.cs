using System;
using System.Collections.Generic;
using System.IO;
using System.Reflection;
using System.Text;
using System.Threading;
using UnityEngine;
using UnityEngine.Rendering;
using EcoEngine.Rendering.Universal;
using UnityEngine.SceneManagement;

// MagicaClothV2 是 autoReferenced 的运行时程序集，Player 与 Editor 都可见，
// 所以放在条件编译外面（v1 把它关在 UNITY_EDITOR 里，Player 构建会编不过）。
using MagicaCloth2;
#if UNITY_EDITOR
using UnityEditor;
#endif

namespace Performance.MacGPU
{
    /// <summary>
    /// macOS / Metal 渲染适配入口（v2）。
    ///
    /// ── v1 的问题（本次重做的原因） ─────────────────────────────────────
    /// 1. 黑名单全降级：SSGI/SSR/体积云/体积光/海面/雾/天空/SSS/GTAO… 十几个 feature 一律
    ///    SetActive(false)，等于把画面砍掉一个世代。
    /// 2. 会落盘：AutoDisableHeavyRendererFeatures 把 m_Active=0 写进 urp_renderer.asset，
    ///    "Save Project" 一次就永久生效（8 月"世界几何全没"事故的成因）。
    /// 3. dummy ComputeBuffer 覆盖式绑定 → 崩溃级花屏（已定位：覆盖了引擎的真 buffer）。
    /// 4. MagicaCloth 一律隔离 → 布料完全不模拟。
    /// 5. 每帧反射扫全部程序集 + Resources.FindObjectsOfTypeAll<GameObject>() → 自己就是卡顿源。
    /// 6. TriggerAutoReduce 会在一个会话里把 renderScale 从 0.9 连降到 0.5。
    /// 7. 关掉全局 OcclusionCulling、关 HiZ、冻结 GPU instancing 的 BoundsCheckCode →
    ///    为了"修卡顿"反而让世界按视角丢物件/多画。
    /// 8. 强行打开项目已经关闭的 [Engine] Virtual Geometry（restoreVirtualGeometryInPlay）。
    ///
    /// ── v2 的做法 ───────────────────────────────────────────────────────
    /// 1. 画质走项目自带的 GraphicQualitySettings 档位（MacQualityProfile），按档降参不关 feature；
    ///    只丢红线允许的粒子类 feature。
    /// 2. 绝不写盘：档位只在内存改，退出 Play 还原。
    /// 3. Metal 丢 draw 按根因修（MacMetalBufferGuard），且只在引擎没绑时兜底。
    /// 4. MagicaCloth 默认保留，用官方 API 限模拟频率/单帧次数；需要时才隔离。
    /// 5. 没有任何每帧反射扫描；相机 hook 只在 BeginCameraRendering 补 buffer。
    /// 6. 自适应只降一档、有下限、有次数上限。
    /// 7. 不碰剔除系统、不碰 instancing、不碰 BigWorld 分块加载。
    /// 8. VG 修复 pass 只在项目真的启用 VG 时注入。
    /// </summary>
    [DisallowMultipleComponent]
    public class MacGPUSafeGuard : MonoBehaviour
    {
        [Header("Config")]
        [Tooltip("留空则用内置默认值（不落盘、不改项目资产）。")]
        public MacGPUConfig config;

        [Header("Runtime Status (read-only)")]
        [SerializeField] private bool _isMac;
        [SerializeField] private bool _isMetal;
        [SerializeField] private bool _applied;
        [SerializeField] private int _adaptiveSteps;
        [SerializeField] private float _currentFrameTimeMs;
        [SerializeField] private float _averageFrameTimeMs;
        [SerializeField] private string _lastLog;

        private static MacGPUSafeGuard s_instance;
        private static bool s_hooked;
        private static Thread s_heartbeatThread;
        private static bool s_heartbeatRunning;

        private readonly Queue<float> _frameTimes = new Queue<float>(120);
        private int _consecutiveSlowFrames;
        private bool _vgFixInjected;
        private bool _magicaTuned;
        private bool _restored;
        private bool _editorSkipWarned;
        private float _nextMaintain;
        private readonly List<string> _applyNotes = new List<string>(16);

        // 与 XYY_Mac_Helper.app 的数据目录一致：心跳 / playmode 状态 / apply 报告都写这里，
        // watchdog 从这里读心跳。改名后三方必须同一个目录，否则 watchdog 读不到心跳。
        private const string C_STATE_DIR = "XYY_Mac_Helper";

        // ── 生命周期 ─────────────────────────────────────────────────────────

        private void Awake()
        {
            if (config == null)
                config = ScriptableObject.CreateInstance<MacGPUConfig>();

            _isMac = Application.platform == RuntimePlatform.OSXEditor
                  || Application.platform == RuntimePlatform.OSXPlayer;
            _isMetal = SystemInfo.graphicsDeviceType == GraphicsDeviceType.Metal
                    || SystemInfo.graphicsDeviceType == GraphicsDeviceType.Metal;

            if (!_isMac || (config.enableOnlyOnMetal && !_isMetal))
            {
                Log($"跳过：platform={Application.platform} graphics={SystemInfo.graphicsDeviceType}");
                enabled = false;
                return;
            }

            s_instance = this;
            DontDestroyOnLoad(gameObject);
            ApplyAll("Awake");
            HookCameraRendering();
        }

        private void OnEnable()
        {
            if (s_instance == null)
                s_instance = this;
        }

        private void OnDestroy()
        {
            if (s_instance == this)
                s_instance = null;
            UnhookCameraRendering();
        }

        private void OnApplicationQuit()
        {
            RestoreAll();
        }

        private void Update()
        {
            if (!_applied || config == null)
                return;

            ApplyMagicaTuning();

            float now = Time.unscaledTime;

            // 画质档位漂移检查（玩家设置/热更可能改回去），2s 一次，命中才写
            MacQualityProfile.Maintain(config, now);

            // 相机是运行时陆续创建的（BigWorld 分块/热更），隔一段时间补一次
            if (now >= _nextMaintain)
            {
                _nextMaintain = now + 3f;
                if (!MacQualityProfile.AllowSerializedMutation(config) && !_editorSkipWarned)
                {
                    _editorSkipWarned = true;
                    Log("Editor 下跳过画质封顶 / RenderScale / VSync / 相机 HDR（这些是资产序列化字段，"
                        + "退出 Play 会被写回 urp_renderer.asset）。纯运行时修复照常启用。"
                        + "要在 Editor 里也生效：config.allowEditorSerializedMutation = true（会写盘）。");
                }
                MacQualityProfile.Apply(config);
            }

            if (!config.enableAdaptiveRenderScale)
                return;

            float frameMs = Time.unscaledDeltaTime * 1000f;
            _currentFrameTimeMs = frameMs;
            _frameTimes.Enqueue(frameMs);
            while (_frameTimes.Count > 120)
                _frameTimes.Dequeue();

            float sum = 0f;
            foreach (float v in _frameTimes) sum += v;
            _averageFrameTimeMs = _frameTimes.Count > 0 ? sum / _frameTimes.Count : 0f;

            if (frameMs > config.frameTimeWarningThresholdMs)
                _consecutiveSlowFrames++;
            else if (_consecutiveSlowFrames > 0)
                _consecutiveSlowFrames--;

            if (_consecutiveSlowFrames >= config.consecutiveDangerFramesToTrigger)
                StepDownRenderScale();
        }

        // ── 应用 ─────────────────────────────────────────────────────────────

        private void ApplyAll(string source)
        {
            try
            {
                Log($"========== Mac 渲染适配 v2 应用（{source}）==========");
                Log($"Metal={_isMetal} device={SystemInfo.graphicsDeviceName} shaderLevel={SystemInfo.graphicsShaderLevel}");

                if (!MacQualityProfile.AllowSerializedMutation(config) && !_editorSkipWarned)
                {
                    _editorSkipWarned = true;
                    Log("Editor 下跳过画质封顶 / RenderScale / VSync / 相机 HDR（这些是资产序列化字段，"
                        + "退出 Play 会被写回 urp_renderer.asset）。纯运行时修复照常启用。"
                        + "要在 Editor 里也生效：config.allowEditorSerializedMutation = true（会写盘）。");
                }
                MacQualityProfile.Apply(config);
                MacMetalBufferGuard.Initialize(config);
                ApplyVirtualGeometryFix();
                ApplyMagicaTuning();

                _applied = true;
                _applyNotes.Add($"--- {source} @ {DateTime.Now:HH:mm:ss} ---");
                CollectReport();

                if (config.writeApplyReport)
                    WriteApplyReport(source);

                Log("=======================================================");
            }
            catch (Exception e)
            {
                Debug.LogError($"[MacGPUSafeGuard] 应用失败：{e}");
            }
        }

        /// <summary>
        /// VG（Virtual Geometry）在 Metal 上的可见性剔除用 CPU 投影，转镜头会闪/丢。
        /// 项目当前已把 [Engine] Virtual Geometry 关掉，此时不需要也不应该注入。
        /// </summary>
        private void ApplyVirtualGeometryFix()
        {
            if (!config.enableVirtualGeometryGpuProjectionFix)
                return;
            if (_vgFixInjected || !Application.isPlaying)
                return;
            if (!IsFeatureActiveByName("[Engine] Virtual Geometry"))
            {
                Log("VG 未启用，跳过 VG 投影修复（避免无意义 pass）");
                return;
            }

            try
            {
                var cameras = Camera.allCameras;
                for (int i = 0; i < cameras.Length; i++)
                {
                    var cam = cameras[i];
                    if (cam == null || cam.cameraType != CameraType.Game)
                        continue;

                    var additional = FindAdditionalCameraData(cam);
                    if (additional == null)
                        continue;

                    var prop = additional.GetType().GetProperty("scriptableRenderer",
                        BindingFlags.Public | BindingFlags.Instance);
                    var renderer = prop?.GetValue(additional);
                    if (renderer == null)
                        continue;

                    var listField = FindField(renderer.GetType(), "m_RendererFeatures");
                    if (!(listField?.GetValue(renderer) is System.Collections.IList list))
                        continue;

                    bool exists = false;
                    for (int f = 0; f < list.Count; f++)
                    {
                        if (list[f] is MacVgGpuVpFixFeature)
                        {
                            exists = true;
                            break;
                        }
                    }
                    if (exists)
                        continue;

                    var feature = ScriptableObject.CreateInstance<MacVgGpuVpFixFeature>();
                    feature.Create();
                    list.Add(feature);
                    _vgFixInjected = true;
                    Log($"注入 VG 投影修复 pass 到 {cam.name}");
                }
            }
            catch (Exception e)
            {
                Debug.LogWarning($"[MacGPUSafeGuard] VG 投影修复注入失败：{e.Message}");
            }
        }

        /// <summary>
        /// MagicaCloth：v1 一律隔离（布料全不模拟，还把 Process 标脏 dispose）。
        /// v2 默认保留模拟，只用官方 API 限频率/单帧次数削 CPU 尖峰。
        /// 隔离只在 config.quarantineMagicaCloth 打开时做（真遇到布料硬崩再用）。
        /// </summary>
        private void ApplyMagicaTuning()
        {
            if (_magicaTuned && !config.quarantineMagicaCloth)
                return;

            try
            {
                if (config.magicaSimulationFrequency > 0)
                    MagicaManager.SetSimulationFrequency(config.magicaSimulationFrequency);
                if (config.magicaMaxSimulationCountPerFrame > 0)
                    MagicaManager.SetMaxSimulationCountPerFrame(config.magicaMaxSimulationCountPerFrame);

                if (config.quarantineMagicaCloth && MacQualityProfile.AllowSerializedMutation(config))
                {
                    var cloths = FindObjectsOfType<MagicaCloth>(true);
                    int n = 0;
                    for (int i = 0; i < cloths.Length; i++)
                    {
                        var cloth = cloths[i];
                        if (cloth == null || !cloth.gameObject.scene.IsValid())
                            continue;
                        if (!cloth.enabled)
                            continue;
                        cloth.enabled = false;
                        n++;
                    }
                    if (n > 0)
                        Log($"MagicaCloth 隔离 {n} 个（config.quarantineMagicaCloth=true）");
                }

                _magicaTuned = true;
            }
            catch (Exception e)
            {
                Log($"MagicaCloth 调整跳过：{e.Message}");
            }
        }

        private void StepDownRenderScale()
        {
            _consecutiveSlowFrames = 0;

            if (_adaptiveSteps >= config.maxAdaptiveSteps)
                return;

            // 降档写的是 URP asset 的序列化字段，Editor 下不许碰（否则退出 Play 会被写盘）
            if (!MacQualityProfile.AllowSerializedMutation(config))
                return;

            var asset = UniversalRenderPipeline.asset;
            if (asset == null)
                return;

            float current = asset.renderScale;
            float next = Mathf.Max(current - config.adaptiveRenderScaleStep, config.renderScaleFloor);
            if (next >= current - 0.001f)
                return;

            asset.renderScale = next;
            _adaptiveSteps++;
            Log($"自适应：连续慢帧 -> RenderScale {current:F2} -> {next:F2}（第 {_adaptiveSteps}/{config.maxAdaptiveSteps} 档）");
        }

        // ── 相机 hook ────────────────────────────────────────────────────────

        private static void HookCameraRendering()
        {
            if (s_hooked)
                return;
            RenderPipelineManager.beginCameraRendering += OnBeginCameraRendering;
            s_hooked = true;
        }

        private static void UnhookCameraRendering()
        {
            if (!s_hooked)
                return;
            RenderPipelineManager.beginCameraRendering -= OnBeginCameraRendering;
            s_hooked = false;
        }

        private static void OnBeginCameraRendering(ScriptableRenderContext context, Camera camera)
        {
            if (camera == null || camera.cameraType != CameraType.Game)
                return;
            var inst = s_instance;
            if (inst == null || inst.config == null)
                return;
            MacMetalBufferGuard.ApplyForCamera(inst.config);
        }

        // ── 还原 ─────────────────────────────────────────────────────────────

        private void RestoreAll()
        {
            if (_restored)
                return;
            _restored = true;
            MacQualityProfile.Restore();
            MacMetalBufferGuard.Dispose();
            Log("已还原内存态改动（资产文件未被修改）");
        }

        // ── 报告 ─────────────────────────────────────────────────────────────

        private void CollectReport()
        {
            _applyNotes.AddRange(MacQualityProfile.Report);
            var dropped = MacQualityProfile.Dropped;
            if (dropped.Count > 0)
                _applyNotes.Add("dropped: " + string.Join(", ", dropped));
            if (MacMetalBufferGuard.Report.Count > 0)
                _applyNotes.Add("metal-fallback: " + string.Join(", ", MacMetalBufferGuard.Report));
        }

        private void WriteApplyReport(string source)
        {
            try
            {
                string dir = Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.Personal),
                    "Library", "Application Support", C_STATE_DIR);
                Directory.CreateDirectory(dir);

                var sb = new StringBuilder();
                sb.AppendLine($"# Mac render apply report ({source})");
                sb.AppendLine($"time: {DateTime.Now:yyyy-MM-dd HH:mm:ss}");
                sb.AppendLine($"platform: {Application.platform}  device: {SystemInfo.graphicsDeviceName}");
                sb.AppendLine($"graphics: {SystemInfo.graphicsDeviceType}  shaderLevel: {SystemInfo.graphicsShaderLevel}");
                sb.AppendLine($"unity: {Application.unityVersion}");
                sb.AppendLine();
                foreach (string line in _applyNotes)
                    sb.AppendLine(line);

                File.WriteAllText(Path.Combine(dir, "last_apply.txt"), sb.ToString());
            }
            catch { }
        }

        // ── 心跳（外部 watchdog 用）───────────────────────────────────────────

        private static void StartHeartbeat()
        {
            if (s_heartbeatThread != null || !Application.isPlaying)
                return;
            s_heartbeatRunning = true;
            s_heartbeatThread = new Thread(() =>
            {
                string dir = Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.Personal),
                    "Library", "Application Support", C_STATE_DIR);
                try { Directory.CreateDirectory(dir); } catch { }
                string beat = Path.Combine(dir, "heartbeat");
                while (s_heartbeatRunning)
                {
                    try { File.WriteAllText(beat, DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString()); }
                    catch { }
                    Thread.Sleep(3000);
                }
            })
            { IsBackground = true };
            s_heartbeatThread.Start();
        }

        private static void StopHeartbeat()
        {
            s_heartbeatRunning = false;
            s_heartbeatThread = null;
        }

        // ── 反射工具（只在初始化时用，不进每帧）─────────────────────────────────

        private static Component FindAdditionalCameraData(Camera cam)
        {
            var comps = cam.GetComponents<Component>();
            for (int i = 0; i < comps.Length; i++)
            {
                var c = comps[i];
                if (c == null)
                    continue;
                if (c.GetType().Name.IndexOf("UniversalAdditionalCameraData", StringComparison.Ordinal) >= 0)
                    return c;
            }
            return null;
        }

        private static FieldInfo FindField(Type type, string name)
        {
            while (type != null)
            {
                var f = type.GetField(name,
                    BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance | BindingFlags.DeclaredOnly);
                if (f != null)
                    return f;
                type = type.BaseType;
            }
            return null;
        }

        private static bool IsFeatureActiveByName(string match)
        {
            try
            {
                var asset = UniversalRenderPipeline.asset;
                if (asset == null)
                    return false;
                var field = typeof(UniversalRenderPipelineAsset).GetField("m_RendererDataList",
                    BindingFlags.NonPublic | BindingFlags.Public | BindingFlags.Instance);
                if (!(field?.GetValue(asset) is ScriptableRendererData[] list))
                    return false;
                for (int i = 0; i < list.Length; i++)
                {
                    var data = list[i];
                    if (data == null)
                        continue;
                    var features = data.rendererFeatures;
                    if (features == null)
                        continue;
                    for (int j = 0; j < features.Count; j++)
                    {
                        var f = features[j];
                        if (f == null || !f.isActive)
                            continue;
                        string n = (f.name ?? string.Empty) + "|" + f.GetType().Name;
                        if (n.IndexOf(match, StringComparison.OrdinalIgnoreCase) >= 0)
                            return true;
                    }
                }
            }
            catch { }
            return false;
        }

        private void Log(string msg)
        {
            _lastLog = msg;
            if (config == null || config.verboseLog)
                Debug.Log($"[MacGPUSafeGuard] {msg}");
        }

        // ── 自动安装 ─────────────────────────────────────────────────────────

        [RuntimeInitializeOnLoadMethod(RuntimeInitializeLoadType.BeforeSceneLoad)]
        private static void AutoInstall()
        {
            var platform = Application.platform;
            if (platform != RuntimePlatform.OSXEditor && platform != RuntimePlatform.OSXPlayer)
                return;

            var device = SystemInfo.graphicsDeviceType;
            if (device != GraphicsDeviceType.Metal)
                return;

            if (s_instance != null)
                return;

            var go = new GameObject("[MacGPUSafeGuard]");
            go.AddComponent<MacGPUSafeGuard>();
            Debug.Log("[MacGPUSafeGuard] 已在 Metal 上自动安装");
        }

#if UNITY_EDITOR
        // ── Editor：进 Play 前后维护生命周期与心跳 ─────────────────────────────

        [InitializeOnLoadMethod]
        private static void RegisterEditorHooks()
        {
            if (Application.platform != RuntimePlatform.OSXEditor)
                return;

            EditorApplication.playModeStateChanged -= OnPlayModeChanged;
            EditorApplication.playModeStateChanged += OnPlayModeChanged;
            EditorApplication.quitting -= RestoreRenderAssets;
            EditorApplication.quitting += RestoreRenderAssets;

            // 退出 Play 后的 domain reload 可能晚于 EnteredEditMode 事件，回调会被错过。
            // 只要已经回到 Edit 且 SessionState 里还有快照，就在这里补做一次还原。
            if (!EditorApplication.isPlayingOrWillChangePlaymode)
                EditorApplication.delayCall += RestoreRenderAssets;

            // 清掉上一次异常退出留下的标记
            try
            {
                string dir = Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.Personal),
                    "Library", "Application Support", C_STATE_DIR);
                Directory.CreateDirectory(dir);
                string state = Path.Combine(dir, "playmode_state");
                File.WriteAllText(state, "editmode");
            }
            catch { }
        }

        private static void OnPlayModeChanged(PlayModeStateChange change)
        {
            switch (change)
            {
                case PlayModeStateChange.ExitingEditMode:
                    SnapshotRenderAssets();
                    StartHeartbeat();
                    break;
                case PlayModeStateChange.ExitingPlayMode:
                    StopHeartbeat();
                    // 退出 Play 时把档位还原，别把编辑器里的内存态带走
                    try { MacQualityProfile.Restore(); } catch { }
                    break;
                case PlayModeStateChange.EnteredEditMode:
                    StopHeartbeat();
                    try { MacQualityProfile.Restore(); } catch { }
                    RestoreRenderAssets();
                    break;
            }
        }

        // ── 渲染资产护栏（仅 Mac Editor）────────────────────────────────────
        // 实测：项目自己的画质系统（GraphicsSettingsController → 各 feature 的 ApplyQualityLevel）
        // 在 Play 里按玩家存档档位改 RendererFeature 的序列化字段，Unity 退出 Play 后会把
        // urp_renderer.asset 写回磁盘（一次 52 行：体积云采样步数等），而且会把 P4 只读文件改成可写。
        // 同事会以为是 Mac 适配工具改了工程。这里进 Play 前给 URP asset 与所有 RendererData /
        // RendererFeature 拍 JSON 快照，回到 Edit 后原样写回内存并清掉 dirty 标记——资产不会被写盘。

        // 快照必须放在 SessionState：进/出 Play 都会 domain reload，静态字段会被清空
        // （第一版就是因为存在静态 List 里，退出 Play 时快照已经没了，护栏形同虚设）。
        private const string C_SNAPSHOT_KEY = "XYY_Mac_Helper.RenderAssetSnapshot";

        [Serializable] private class SnapEntry { public string gid; public string json; }
        [Serializable] private class SnapList { public List<SnapEntry> items = new List<SnapEntry>(); }

        private static void SnapshotRenderAssets()
        {
            var list = new SnapList();
            try
            {
                foreach (var o in CollectRenderAssets())
                {
                    var gid = GlobalObjectId.GetGlobalObjectIdSlow(o).ToString();
                    list.items.Add(new SnapEntry { gid = gid, json = EditorJsonUtility.ToJson(o) });
                }
            }
            catch (Exception e)
            {
                Debug.LogWarning($"[MacGPUSafeGuard] 渲染资产快照失败：{e.Message}");
            }
            SessionState.SetString(C_SNAPSHOT_KEY, JsonUtility.ToJson(list));
        }

        private static void RestoreRenderAssets()
        {
            string raw = SessionState.GetString(C_SNAPSHOT_KEY, "");
            SessionState.EraseString(C_SNAPSHOT_KEY);
            if (string.IsNullOrEmpty(raw))
                return;

            SnapList list;
            try { list = JsonUtility.FromJson<SnapList>(raw); }
            catch { return; }
            if (list?.items == null || list.items.Count == 0)
                return;

            int changed = 0;
            foreach (var e in list.items)
            {
                if (!GlobalObjectId.TryParse(e.gid, out var id)) continue;
                var obj = GlobalObjectId.GlobalObjectIdentifierToObjectSlow(id);
                if (obj == null) continue;
                try
                {
                    if (EditorJsonUtility.ToJson(obj) == e.json)
                        continue;
                    EditorJsonUtility.FromJsonOverwrite(e.json, obj);
                    EditorUtility.ClearDirty(obj);
                    changed++;
                }
                catch (Exception ex)
                {
                    Debug.LogWarning($"[MacGPUSafeGuard] 还原 {obj.name} 失败：{ex.Message}");
                }
            }
            if (changed > 0)
                Debug.Log($"[MacGPUSafeGuard] Play 期间有 {changed} 个渲染资产被项目画质系统改动，已还原为进 Play 前的状态，不会写盘。");
        }

        private static IEnumerable<UnityEngine.Object> CollectRenderAssets()
        {
            var asset = UniversalRenderPipeline.asset;
            if (asset == null)
                yield break;
            if (EditorUtility.IsPersistent(asset)) yield return asset;
            var field = typeof(UniversalRenderPipelineAsset).GetField("m_RendererDataList",
                BindingFlags.NonPublic | BindingFlags.Public | BindingFlags.Instance);
            if (!(field?.GetValue(asset) is ScriptableRendererData[] datas))
                yield break;
            foreach (var data in datas)
            {
                if (data == null) continue;
                if (EditorUtility.IsPersistent(data)) yield return data;
                var features = data.rendererFeatures;
                if (features == null) continue;
                foreach (var f in features)
                    if (f != null && EditorUtility.IsPersistent(f)) yield return f;
            }
        }
#endif
    }
}
