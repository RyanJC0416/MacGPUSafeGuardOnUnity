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

        // ── 重复日志去重 ─────────────────────────────────────────────────────
        // 项目里有每帧刷几百条的 Debug 断言（实测 DataUnion 类型不匹配 514 条/秒、日志 44MB/分钟）。
        // Debug.Log 的成本大头在"生成调用栈 + 写文件"，这些都在 handler 之前发生，
        // 所以必须换掉 logHandler 才能在源头省掉，Console 的 Collapse 按钮没用。
        private sealed class DedupeLogHandler : ILogHandler
        {
            private struct Entry { public int suppressed; public float nextAllowed; }

            private readonly ILogHandler _inner;
            private readonly float _window;
            private readonly Dictionary<string, Entry> _map = new Dictionary<string, Entry>(128);

            internal static int SuppressedTotal;
            internal static string LastKey = "";

            internal DedupeLogHandler(ILogHandler inner, float windowSeconds)
            {
                _inner = inner;
                _window = Mathf.Max(0.2f, windowSeconds);
            }

            public void LogFormat(LogType type, UnityEngine.Object context, string format, params object[] args)
            {
                string key = (int)type + "|" + format + "|" + (args == null ? "" : string.Join(",", args));
                float now = Time.realtimeSinceStartup;
                Entry e;
                if (_map.TryGetValue(key, out e))
                {
                    if (now < e.nextAllowed)
                    {
                        if (e.suppressed < 1000000) e.suppressed++;
                        _map[key] = e;
                        SuppressedTotal++;
                        // 存格式化后的消息，不然汇总里只会显示 "{0}"
                        try { LastKey = (args == null || args.Length == 0) ? format : string.Format(format, args); }
                        catch { LastKey = format; }
                        return;
                    }
                    SuppressedTotal += e.suppressed;
                    e.suppressed = 0;
                    e.nextAllowed = now + _window;
                    _map[key] = e;
                }
                else
                {
                    if (_map.Count > 4000) _map.Clear();      // 防止 key 无限膨胀
                    _map[key] = new Entry { nextAllowed = now + _window };
                }
                _inner.LogFormat(type, context, format, args);
            }

            public void LogException(Exception exception, UnityEngine.Object context)
            {
                _inner.LogException(exception, context);
            }
        }

        private static ILogHandler s_originalHandler;
        private static DedupeLogHandler s_dedupeHandler;
        private float _nextSuppressReport;
        private int _lastHitchFrame = -1;

        private void InstallLogFilter()
        {
            if (!config.dedupeRepeatedLogs || s_dedupeHandler != null)
                return;
            s_originalHandler = Debug.unityLogger.logHandler;
            s_dedupeHandler = new DedupeLogHandler(s_originalHandler, config.dedupeWindowSeconds);
            Debug.unityLogger.logHandler = s_dedupeHandler;
        }

        private static void RemoveLogFilter()
        {
            if (s_dedupeHandler == null)
                return;
            if (s_originalHandler != null)
                Debug.unityLogger.logHandler = s_originalHandler;
            s_dedupeHandler = null;
        }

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
            InstallLogFilter();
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
            RemoveLogFilter();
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
            MaintainClouds();
            ReportSuppressedLogsAndHitches();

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

        private float _nextCloudMaintain;

        private void ReportSuppressedLogsAndHitches()
        {
            // 掉帧：单帧超过阈值就记一条（同一帧只记一次），用来对"突然掉帧"归因
            if (config.logFrameHitches)
            {
                float ms = Time.unscaledDeltaTime * 1000f;
                if (ms >= config.hitchThresholdMs && _lastHitchFrame != Time.frameCount)
                {
                    _lastHitchFrame = Time.frameCount;
                    Log($"掉帧：本帧 {ms:F0}ms（帧 {Time.frameCount}）");
                }
            }

            // 被去重抑制的日志，每 30 秒汇总一行，避免"静默丢日志"
            if (config.dedupeRepeatedLogs && Time.unscaledTime >= _nextSuppressReport)
            {
                if (_nextSuppressReport > 0f && DedupeLogHandler.SuppressedTotal > 0)
                {
                    Log($"已抑制重复日志 {DedupeLogHandler.SuppressedTotal} 条（最近一条：{Trunc(DedupeLogHandler.LastKey, 80)}）");
                    DedupeLogHandler.SuppressedTotal = 0;
                }
                _nextSuppressReport = Time.unscaledTime + 30f;
            }
        }

        private static string Trunc(string s, int max)
        {
            if (string.IsNullOrEmpty(s)) return "";
            return s.Length <= max ? s : s.Substring(0, max) + "…";
        }

        private void MaintainClouds()
        {
            if (config == null) return;
            if (config.disableVolumetricClouds)
            {
                // 项目的画质系统会在 Play 中重新 SetActive(true)，所以定期压回去（字段写入，开销可忽略）
                if (Time.unscaledTime < _nextCloudMaintain) return;
                _nextCloudMaintain = Time.unscaledTime + 1f;
                ApplyCloudDisable();
                return;
            }
            TuneCloudPrecompute();
        }

        // ── 云预计算自适应（按帧时预算，而不是按死块数）──────────────────────
        // 项目把 loadPerFrame 写死成 15/30/60，但实际帧时取决于「每块体素量 × 云实例数 × 地图云密度」：
        // 轻地图 60 块/帧也就十几毫秒，重地图 15 块/帧就能顶到几百毫秒。写死的值必然对某类地图不成立。
        // 这里做反馈：超预算就减半，持续富余就 +1，下限 1 块/帧。
        // 只改 loadPerFrame —— PrecomputeWorldVDBChunkTask.Setup() 每帧都会从 settings 重新拷贝，
        // 因此下一帧生效且不会触发 pool 重建（改 qualityLevel 才会重建）。
        private int _cloudLoad;
        private float _nextCloudTune;

        private void TuneCloudPrecompute()
        {
            if (config == null || !config.cloudAdaptiveLoad || config.cloudPrecomputeTier <= 0)
                return;
            float now = Time.unscaledTime;
            if (now < _nextCloudTune)
                return;
            _nextCloudTune = now + 0.5f;              // 2 次/秒，自己别成为负担

            int cap = Mathf.Max(1, config.cloudLoadPerFrameMax);
            float budget = Mathf.Max(4, config.cloudFrameBudgetMs);
            if (_cloudLoad <= 0) _cloudLoad = Mathf.Max(1, ReadCloudLoadPerFrame(cap));

            float frameMs = Time.unscaledDeltaTime * 1000f;
            int next = _cloudLoad;
            if (frameMs > budget * 1.5f) next = Mathf.Max(1, _cloudLoad / 2);
            else if (frameMs < budget * 0.6f) next = Mathf.Min(cap, _cloudLoad + 1);
            if (next == _cloudLoad) return;

            if (ApplyCloudLoadPerFrame(next))
                Log($"云预计算自适应：每帧块数 {_cloudLoad}→{next}（当前帧 {frameMs:F0}ms，预算 {budget:F0}ms）");
            _cloudLoad = next;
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
                ApplyTextureStreaming();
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
        // ── 贴图 Mip 流式加载 ──────────────────────────────────────────────
        // 实测（M5 Pro / 大世界 / Play 180s）：开着 54.3fps、150ms 以上卡顿 57 次；
        // 关掉 260.3fps、卡顿 4 次。sample 显示渲染线程在 UnityGfxDeviceWorker 上做纹理上传
        // （agxsTwiddleAddressCommon 占 5% 采样），边跑边传 → 一阵一阵卡。
        // 只改运行时 QualitySettings，不碰资产；退出 Play 随进程结束自然还原。
        private void ApplyTextureStreaming()
        {
            if (!config.disableTextureStreamingOnMac)
                return;
            try
            {
                bool was = QualitySettings.streamingMipmapsActive;
                if (was)
                    QualitySettings.streamingMipmapsActive = false;
                if (config.textureStreamingBudgetMB > 0)
                    QualitySettings.streamingMipmapsMemoryBudget = config.textureStreamingBudgetMB;
                if (was)
                    Log($"关闭贴图 Mip 流式加载（budget → {QualitySettings.streamingMipmapsMemoryBudget}MB）："
                        + "Mac 上渲染线程的纹理上传是周期性掉帧的主因。");
            }
            catch (Exception e)
            {
                Log($"设置贴图流式加载失败：{e.Message}");
            }
        }

        private float _nextMagicaScan;
        private float _magicaScanInterval = 3f;

        private void ApplyMagicaTuning()
        {
            // 全局参数只需设一次
            if (!_magicaTuned)
            {
                try
                {
                    if (config.magicaSimulationFrequency > 0)
                        MagicaManager.SetSimulationFrequency(config.magicaSimulationFrequency);
                    if (config.magicaMaxSimulationCountPerFrame > 0)
                        MagicaManager.SetMaxSimulationCountPerFrame(config.magicaMaxSimulationCountPerFrame);
                    _magicaTuned = true;
                }
                catch (Exception e)
                {
                    Log($"MagicaCloth 参数调整跳过：{e.Message}");
                    _magicaTuned = true;
                }
            }

            if (!config.disableMagicaClothOnMac && !config.quarantineMagicaCloth)
                return;

            // 布料是随角色流式生成的，隔一段时间补扫一次；
            // 关的是场景里组件实例的 enabled，属于运行时状态，不是资产序列化字段，退出 Play 自然还原。
            if (Time.unscaledTime < _nextMagicaScan)
                return;
            // 全场景扫描有成本（大世界几万个对象），所以按实测耗时自适应：
            // 平时 3 秒一次，扫一次超过 4ms 就退到 15 秒一次，避免"为了关布料反而自己造成掉帧"。
            float scanStart = Time.realtimeSinceStartup;
            _nextMagicaScan = Time.unscaledTime + Mathf.Max(3f, _magicaScanInterval);

            try
            {
                var cloths = UnityEngine.Object.FindObjectsByType<MagicaCloth>(
                    FindObjectsInactive.Include, FindObjectsSortMode.None);
                int n = 0;
                for (int i = 0; i < cloths.Length; i++)
                {
                    var cloth = cloths[i];
                    if (cloth == null || !cloth.enabled)
                        continue;
                    if (!cloth.gameObject.scene.IsValid())
                        continue;
                    cloth.enabled = false;
                    n++;
                }
                if (n > 0)
                    Log($"Mac 屏蔽 MagicaCloth 模拟 {n} 个（disableMagicaClothOnMac）");
            }
            catch (Exception e)
            {
                Log($"MagicaCloth 屏蔽失败：{e.Message}");
            }
            float scanMs = (Time.realtimeSinceStartup - scanStart) * 1000f;
            if (scanMs > 4f && _magicaScanInterval < 15f)
            {
                _magicaScanInterval = 15f;
                Log($"MagicaCloth 扫描耗时 {scanMs:F1}ms，改为 15 秒一次");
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
#if UNITY_EDITOR
            // 项目自己的画质系统（GraphicsSettingsController）会在启动时把档位写回去。
            // 只在开头两次校正（第 120 / 300 帧），避免和它每帧来回打架 ——
            // 改 qualityLevel 会触发整个预计算池重建（2GB 级），反复重建比不降档更糟。
            if (inst.config.cloudPrecomputeTier > 0 && (Time.frameCount == 120 || Time.frameCount == 300))
            {
                try { ApplyCloudPrecomputeCap(inst.config.cloudPrecomputeTier); } catch { }
            }
#endif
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

        // ── 体积云整体关闭（Mac/Metal）────────────────────────────────────────
        // 体积云在 Metal 上不划算，直接不渲染：
        //   World VDB 预计算的单帧体素量 = loadPerFrame × node³ × 每体素 8 步三线性 × 云实例数。
        //   重地图高档 = 60 × 128³ = 1.26 亿体素/帧，M5 Pro 上一帧 7 分钟不返回，
        //   主线程卡在 GfxDeviceClient::WaitForPendingPresent、渲染线程卡在 metal::PrepareEndFrame。
        // 用公开 API ScriptableRendererFeature.SetActive(false)（纯内存写 m_Active），
        // 再把 cloudsPrecomputeSettings.enable 关掉做双保险：既不烘焙也不追踪。
        // 退出 Play 由 SessionState 里的资产快照还原（m_Active 一并写回）。
        private static readonly List<ScriptableRendererFeature> s_cloudFeatures =
            new List<ScriptableRendererFeature>(2);
        private static bool s_cloudDisabledLogged;

        private static void EnsureCloudFeatures()
        {
            s_cloudFeatures.Clear();
            var asset = UniversalRenderPipeline.asset;
            if (asset == null) return;
            var field = typeof(UniversalRenderPipelineAsset).GetField("m_RendererDataList",
                BindingFlags.NonPublic | BindingFlags.Public | BindingFlags.Instance);
            if (!(field?.GetValue(asset) is ScriptableRendererData[] datas)) return;
            foreach (var data in datas)
            {
                if (data == null || data.rendererFeatures == null) continue;
                foreach (var f in data.rendererFeatures)
                {
                    if (f == null) continue;
                    if (f.GetType().Name.Contains("VolumetricCloudsSystem"))
                        s_cloudFeatures.Add(f);
                }
            }
        }

        /// <summary>关掉体积云 feature 与它的预计算。可重复调用；返回 true 表示这次真的改了状态。</summary>
        internal static bool ApplyCloudDisable()
        {
            if (s_cloudFeatures.Count == 0) EnsureCloudFeatures();
            if (s_cloudFeatures.Count == 0) return false;

            bool changed = false;
            foreach (var f in s_cloudFeatures)
            {
                if (f == null) continue;
                try
                {
                    if (f.isActive) { f.SetActive(false); changed = true; }
                    var p = f.GetType().GetField("cloudsPrecomputeSettings",
                        BindingFlags.Public | BindingFlags.Instance);
                    object settings = p?.GetValue(f);
                    if (settings == null) continue;
                    var e = settings.GetType().GetField("enable");
                    if (e != null && (bool)e.GetValue(settings)) { e.SetValue(settings, false); changed = true; }
                }
                catch (Exception ex)
                {
                    if (!s_cloudDisabledLogged)
                        Debug.LogWarning("[MacGPUSafeGuard] 关闭体积云失败：" + ex.Message);
                }
            }
            if (changed && !s_cloudDisabledLogged)
            {
                s_cloudDisabledLogged = true;
                Debug.Log("[MacGPUSafeGuard] 已关闭体积云（VolumetricCloudsSystem）：Metal 上 World VDB 预计算"
                          + "单帧体素量过大（重地图高档 1.26 亿/帧），会卡死在 GPU present 上。天空不再有体积云。");
            }
            return changed;
        }

        // ── 体积云 World VDB 预计算降档（仅内存）──────────────────────────────
        // 项目画质表（VolumetricCloudsQualityData）：
        //   低 = 32³/块、15 块每帧；中 = 64³、30 块每帧；高 = 128³、60 块每帧。
        // 一块 128³ 就是 210 万体素，每个体素朝天 8 步、每步按云实例数做三线性采样，
        // 60 块/帧 ≈ 1.26 亿体素/帧 —— 独显能吞下，Apple GPU 吞不下。
        // 实测（M5 Pro，进大世界地图 2007）：主线程 TickTimer → GUIView::DoPaint →
        //   GfxDeviceClient::WaitForPendingPresent 永久等待，渲染线程 MetalWindow::EndRendering →
        //   metal::PrepareEndFrame 等信号量，GPU Device/Renderer Utilization 100%、Tiler 0%，
        //   7 分钟没有任何一帧结束。表现就是"进游戏卡住"。
        // 这里只改 VolumetricCloudsPrecomputeSettings（运行时对象）的四个字段，不碰资产文件；
        // 退出 Play 由 RestoreRenderAssets 按进 Play 前的快照一并写回。
        private static object s_cloudPrecompute;
        private static int s_cloudAppliedTier = -1;

        private static object FindCloudPrecomputeSettings()
        {
            var asset = UniversalRenderPipeline.asset;
            if (asset == null) return null;
            var field = typeof(UniversalRenderPipelineAsset).GetField("m_RendererDataList",
                BindingFlags.NonPublic | BindingFlags.Public | BindingFlags.Instance);
            if (!(field?.GetValue(asset) is ScriptableRendererData[] datas)) return null;
            foreach (var data in datas)
            {
                if (data == null || data.rendererFeatures == null) continue;
                foreach (var f in data.rendererFeatures)
                {
                    if (f == null) continue;
                    if (!f.GetType().Name.Contains("VolumetricCloudsSystem")) continue;
                    var p = f.GetType().GetField("cloudsPrecomputeSettings",
                        BindingFlags.Public | BindingFlags.Instance);
                    if (p != null) return p.GetValue(f);
                }
            }
            return null;
        }

        /// <summary>读当前 loadPerFrame（自适应起点用）。</summary>
        private static int ReadCloudLoadPerFrame(int fallback)
        {
            if (s_cloudPrecompute == null) s_cloudPrecompute = FindCloudPrecomputeSettings();
            object s = s_cloudPrecompute;
            if (s == null) return fallback;
            var f = s.GetType().GetField("loadPerFrame");
            if (f == null) return fallback;
            try { return Convert.ToInt32(f.GetValue(s)); } catch { return fallback; }
        }

        /// <summary>只写 loadPerFrame（不碰 qualityLevel，因此不会触发 pool 重建），供自适应调用。</summary>
        private static bool ApplyCloudLoadPerFrame(int value)
        {
            if (s_cloudPrecompute == null) s_cloudPrecompute = FindCloudPrecomputeSettings();
            object s = s_cloudPrecompute;
            if (s == null) return false;
            var f = s.GetType().GetField("loadPerFrame");
            if (f == null) return false;
            if (Convert.ToInt32(f.GetValue(s)) == value) return false;
            f.SetValue(s, value);
            return true;
        }

        /// <summary>tier: 0=不干预，1=低档，2=中档。可重复调用，值已经是目标时直接返回。</summary>
        internal static void ApplyCloudPrecomputeCap(int tier)
        {
            if (tier <= 0) return;
            if (s_cloudPrecompute == null) s_cloudPrecompute = FindCloudPrecomputeSettings();
            object s = s_cloudPrecompute;
            if (s == null) return;

            int loadPerFrame = tier == 1 ? 15 : 30;
            int nodeNums     = tier == 1 ? 32 : 64;
            const float nodeSize = 4f;                 // 低/中档的格距都是 4 米
            int quality      = tier == 1 ? 2 : 1;      // QUALITY_LEVEL: High=0, Mid=1, Low=2

            var t = s.GetType();
            var fLoad = t.GetField("loadPerFrame");
            var fNode = t.GetField("nodeNumPerChunk");
            var fSize = t.GetField("level0NodeSize");
            var fQual = t.GetField("qualityLevel");
            if (fLoad == null || fNode == null || fQual == null) return;

            int oldLoad = Convert.ToInt32(fLoad.GetValue(s));
            int oldNode = Convert.ToInt32(fNode.GetValue(s));
            int oldQual = Convert.ToInt32(fQual.GetValue(s));
            if (oldLoad == loadPerFrame && oldNode == nodeNums && oldQual == quality) return;

            fLoad.SetValue(s, loadPerFrame);
            fNode.SetValue(s, Enum.ToObject(fNode.FieldType, nodeNums));
            fSize?.SetValue(s, nodeSize);
            fQual.SetValue(s, Enum.ToObject(fQual.FieldType, quality));

            if (s_cloudAppliedTier != tier)
            {
                s_cloudAppliedTier = tier;
                Debug.Log($"[MacGPUSafeGuard] 体积云 World VDB 预计算降到{(tier == 1 ? "低" : "中")}档（仅内存）："
                          + $"每帧块数 {oldLoad}→{loadPerFrame}，每块 {oldNode}³→{nodeNums}³，格距→{nodeSize} 米，"
                          + $"画质枚举 {oldQual}→{quality}。高档在 Mac 上一帧要算上亿体素，会死在 GPU present 上。");
            }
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
                    try
                    {
                        bool disable = s_instance == null || s_instance.config == null || s_instance.config.disableVolumetricClouds;
                        if (disable) ApplyCloudDisable();
                        else ApplyCloudPrecomputeCap(s_instance.config.cloudPrecomputeTier);
                    }
                    catch { }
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
