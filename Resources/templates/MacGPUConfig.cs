using UnityEngine;

namespace Performance.MacGPU
{
    /// <summary>
    /// Mac（Metal）渲染适配配置 v2。
    ///
    /// 与 v1 的区别：v1 是"黑名单降级表"，把 SSGI/SSR/体积云/体积光/海面/雾 等
    /// 十几个 RendererFeature 一律 SetActive(false)，等于把画面整套砍掉。
    /// v2 改成两条腿：
    ///   1. 画质档位（quality level）—— 走项目自带的 GraphicQualitySettings 系统，
    ///      每个 feature 按档位降参（半分辨率、采样步数、级联层数），不整段关闭。
    ///   2. 根因修复（Metal fix）—— 只处理真正会让 Metal 丢 draw / 崩的东西，
    ///      见 MacMetalBufferGuard / MacGPUSafeGuard 的各个 Fix*。
    ///
    /// 创建：Project 右键 → Create → Performance → Mac GPU Config
    /// 挂到 MacGPUSafeGuard 的 config 字段；留空则用内置默认值（不落盘）。
    /// </summary>
    [CreateAssetMenu(fileName = "MacGPUConfig", menuName = "Performance/Mac GPU Config")]
    public class MacGPUConfig : ScriptableObject
    {
        [Header("启停")]
        [Tooltip("总开关。关闭后本组件除心跳外不干预任何渲染设置。")]
        public bool enableRenderingAdaptation = true;

        [Tooltip("【危险】允许在 Editor 的 Play 里改序列化状态（画质档位 / RenderScale / VSync / 相机 HDR）。\n"
                 + "默认 false：Editor 下只做纯运行时的事（Metal buffer 兜底、日志、报告），\n"
                 + "因为 ApplyQualityLevel / SetActive / asset.renderScale 改的都是资产里的序列化字段，\n"
                 + "Unity 退出 Play 时会把它写回 urp_renderer.asset（实测会改动 88 行，包括把\n"
                 + "[Engine]GPU Particle 的 m_Active 改成 0）。打包版（Player）不受此限制，始终完整生效。")]
        public bool allowEditorSerializedMutation = false;

        [Tooltip("仅当显存/驱动为 Metal 时生效。Windows/Linux 与 DX 路径完全不动。")]
        public bool enableOnlyOnMetal = true;

        [Header("画质封顶（0 = 该项目档位的最小值，按项目枚举填）")]
        [Tooltip("GI（SSGI）：0=关，1=低，2=中，3=高。Mac 默认 0 —— 屏幕空间光追类，按红线可以丢。")]
        [Range(0, 3)] public int maxGIQuality = 0;

        [Tooltip("反射：0=低，1=中，2=高，3=极高。Mac 默认 2（高）——\n"
                 + "注意项目的 SSR 档位表里 0/1 是 enableSSR=0（水面屏幕空间反射会被关掉），\n"
                 + "只有 >=2 才保留 SSR。按\"别全降级\"的红线，默认给 2：SSR 半分辨率 32 步 + 平面反射 0.33/4 层。")]
        [Range(0, 3)] public int maxReflectionQuality = 2;

        [Tooltip("体积云：0=低，1=中，2=高，3=极高。Mac 默认 0 —— 步数最低，云还在，不是关掉。")]
        [Range(0, 3)] public int maxCloudQuality = 0;

        [Tooltip("后处理（景深）：0=关，1=低，2=中，3=高，4=极高。Mac 默认 1 —— 1/4 分辨率。")]
        [Range(0, 4)] public int maxPostProcessingQuality = 1;

        [Tooltip("阴影：0=关，1=低，2=中，3=高，4=极高。Mac 默认 2 —— 只降附加光阴影档位与接触阴影采样。")]
        [Range(0, 4)] public int maxShadowQuality = 2;

        [Tooltip("环境光遮蔽（GTAO）：0=关，1=低，2=中，3=高。Mac 默认 1。")]
        [Range(0, 3)] public int maxAmbientOcclusionQuality = 1;

        [Tooltip("雾（高度雾/体积雾）：0=关，1=低，2=中，3=高。Mac 默认 1 —— 雾保留（低档），不再整体消失。")]
        [Range(0, 3)] public int maxFogQuality = 1;

        [Tooltip("抗锯齿（TAA 质量档）：0=低，1=中，2=高，3=极高。Mac 默认 2。TAA 同时承担时域降噪，关掉会让 SSGI/云/雾出噪点。")]
        [Range(0, 3)] public int maxAntiAliasingQuality = 2;

        [Header("体积云")]
        [Tooltip("Mac/Metal 上整体关闭体积云（VolumetricCloudsSystemRenderFeature.SetActive(false) + 关掉预计算 enable）。\n"
                 + "2.9.1 起默认 false：已通过 HLSL 补丁修复 Metal 下越界读取与 SIMDgroup CAS 死循环，\n"
                 + "并在第 1 帧前锁死低档分块预计算与 1/8 降采样追踪，完整保留四层体积云视觉。")]
        public bool disableVolumetricClouds = false;

        [Tooltip("仅关闭 WorldVDB 世界体积云层，保留穹顶云、铺底云海与物体体积云（兜底选项，一般无需开启）。")]
        public bool disableWorldVdbOnly = false;

        [Header("体积云 World VDB 预计算与追踪预算")]
        [Tooltip("世界体积云分块预计算的档位上限（只改内存里的运行时对象，不写资产）。\n"
                 + "项目画质表：低档 = 32³ 体素/块；中档 = 64³；高档 = 128³。\n"
                 + "0 = 不干预，1 = 低档（默认，32³/块），2 = 中档（64³/块）。")]
        [Range(0, 2)] public int cloudPrecomputeTier = 1;

        [Tooltip("进场景首帧使用的每帧烤块预算（避免首帧集中派发导致 WaitForPendingPresent 卡死）。\n"
                 + "之后由 cloudAdaptiveLoad 按实际帧时从这个起点自动爬坡到 cloudLoadPerFrameMax。")]
        [Range(1, 15)] public int cloudInitialLoadPerFrame = 2;

        [Tooltip("按实测帧时自动调「每帧烤几块」。超预算就减半、持续富余就 +1，下限 1 块/帧。")]
        public bool cloudAdaptiveLoad = true;

        [Tooltip("云预计算的单帧预算（毫秒）。超过 1.5 倍视为超预算（减半），低于 0.6 倍视为富余（+1）。\n"
                 + "33 ≈ 60fps 下留两帧的余量。")]
        [Range(8, 200)] public int cloudFrameBudgetMs = 33;

        [Tooltip("自适应允许的最大块数/帧。低档一块是 32³，8 块约 26 万体素，通常 20ms 以内。")]
        [Range(1, 60)] public int cloudLoadPerFrameMax = 8;

        [Tooltip("四层体积云（穹顶/铺底/WorldVDB/ObjectVDB）光步进上限，防止高档 32 步光采样拖垮 Metal 追踪。")]
        [Range(2, 16)] public int cloudMaxLightSteps = 6;

        [Tooltip("每帧最多提交几份 ObjectVDB 光照 Atlas 烘焙。")]
        [Range(1, 10)] public int cloudMaxObjectVdbBakesPerFrame = 2;

        [Header("分辨率与帧率")]
        [Tooltip("渲染比例上限。1.0 = 不缩放。低于 1 走项目 URP Asset 的上采样滤波器（FSR）。")]
        [Range(0.5f, 1.0f)] public float renderScale = 0.85f;

        [Tooltip("目标帧率。0 = 不限制（跟随 VSync）。MacBook Pro 内建屏 VSync=1 时是 120Hz，若要 60fps 目标且屏幕支持半刷新率 VSync，会自动用 VSync=2。")]
        public int targetFrameRate = 60;

        [Tooltip("垂直同步。防止无上限跑满 GPU 导致 Metal 命令缓冲超时（这是最常见的\"崩溃\"形态）。")]
        public bool enableVSync = true;

        [Tooltip("HDR。游戏角色打光与加法半透特效按 HDR+tonemap 制作，关掉会变剪影/白片。保持开启。")]
        public bool allowHDR = true;

        [Tooltip("MSAA。与 TAA 叠加在 Metal 上收益很低且翻倍带宽，默认关。")]
        public bool allowMSAA = false;

        [Header("贴图流式加载（Mip Streaming）")]
        [Tooltip("Mac 上关闭贴图 Mip 流式加载。实测（M5 Pro，大世界地图，Play 180 秒）：\n"
                 + "开着 = 平均 54.3fps、150ms 以上卡顿 57 次；关掉 = 260.3fps、卡顿 4 次。\n"
                 + "原因是渲染线程一直在做纹理上传（sample 里 UnityGfxDeviceWorker 上的\n"
                 + "agxsTwiddleAddressCommon 占 5% 采样），边跑边传就一阵一阵卡。\n"
                 + "代价：贴图常驻显存变大（本项目贴图量大，注意显存占用）。只改运行时设置，退出 Play 自动还原。")]
        public bool disableTextureStreamingOnMac = true;

        [Tooltip("关闭流式加载后仍会设置一次预算（MB）。0 = 不动。")]
        [Range(0, 4096)] public int textureStreamingBudgetMB = 1024;

        [Header("日志与掉帧诊断")]
        [Tooltip("重复日志去重：同一内容每秒最多打 1 条，被抑制的条数每 30 秒汇总一行。\n"
                 + "用途：项目里有每帧刷几百条的 Debug 断言（例如 DataUnion 类型不匹配），实测 514 条/秒、\n"
                 + "日志 44MB/分钟，光写盘和生成调用栈就把帧率拖垮。去重只影响输出，不影响逻辑。")]
        public bool dedupeRepeatedLogs = true;

        [Tooltip("同一类日志的最短输出间隔（秒）。默认 1 秒。")]
        [Range(0.2f, 30f)] public float dedupeWindowSeconds = 1f;

        [Tooltip("记录明显掉帧（单帧超过阈值）。每帧号只记一次，用于定位「突然掉帧」。")]
        public bool logFrameHitches = true;

        [Tooltip("掉帧判定阈值（毫秒）。")]
        [Range(50f, 2000f)] public float hitchThresholdMs = 150f;

        [Header("Metal 丢 draw 修复（StructuredBuffer 兜底）")]
        [Tooltip("Metal 的已验证行为：shader 声明了 StructuredBuffer，但该槽位没有绑定 buffer，"
                 + "Metal 会把整段 draw 丢掉（DX11 会照画）。EcoEngine 只在\"有数据\"时才 SetGlobalBuffer，"
                 + "空场景（无反射探针）时 g_VoxelProbeBuffer 永不绑定 → 所有 TC 光照 shader 的 draw 被丢弃。"
                 + "开启后对这些\"引擎条件绑定\"的名字挂零填充兜底 buffer。")]
        public bool enableMetalBufferFallback = true;

        [Tooltip("兜底 buffer 名单。只在引擎自己没绑时生效；引擎绑了真 buffer 时绝不会覆盖（v1 的 dummy 覆盖导致了崩溃级花屏，这里按根因避免）。"
                 + "故意不含粒子/拖尾（_MPA*/_MTR*/_DrawPositions 等）：那是 per-material 绑定，全局兜底会变成错误数据。")]
        public string[] metalFallbackBuffers = new string[]
        {
            "g_VoxelProbeBuffer",
            "_GrassWorldMatrix",
            "_GrassRenderingIds",
            "_GrassBladeStateMain",
            "_GrassBladeStateMainPrev",
            "GlobalDrawIndexMatrixBuffer",
            "GlobalInstanceDataBuffer",
            "GlobalGroupDataBuffer",
            "GlobalVisibleInstanceDataBufferSRV",
        };

        [Tooltip("兜底 buffer 的零填充元素数（乘各自 stride）。越大越安全、越费内存。\n"
                 + "草叶状态元素 64B，4096 个约 256KB；全部名字合计约 1MB。")]
        [Range(256, 16384)] public int metalFallbackElementCount = 4096;

        [Header("Metal 专项修复")]
        [Tooltip("Virtual Geometry 的可见性剔除在 Metal 上用 CPU 投影，转镜头会闪/丢；"
                 + "仅当项目实际启用了 [Engine] Virtual Geometry 时才注入修复 pass。项目已关闭 VG 时不注入。")]
        public bool enableVirtualGeometryGpuProjectionFix = true;

        [Tooltip("MagicaCloth：v1 默认整段隔离（布料全不模拟）。v2 默认不隔离，只用 MagicaCloth 自带的"
                 + "模拟频率/单帧最多次数限制来削 CPU 尖峰。真遇到布料相关硬崩再打开隔离。")]
        public bool quarantineMagicaCloth = false;

        [Tooltip("Mac 上直接屏蔽 MagicaCloth 模拟（把场景里的 MagicaCloth 组件 enabled=false，只改运行时实例，不碰资产）。\n"
                 + "布料在 Metal 上出现异常时用这个兜底；每 2 秒补扫一次，处理后续流式生成的角色。")]
        public bool disableMagicaClothOnMac = true;

        [Tooltip("MagicaCloth 全局模拟频率（Hz）。0 = 不改。低于项目设置可显著削主线程尖峰，布料外观变化很小。")]
        public int magicaSimulationFrequency = 0;

        [Tooltip("MagicaCloth 单帧最多模拟次数。0 = 不改。建议 2，掉帧时不会补跑多帧导致雪崩。")]
        public int magicaMaxSimulationCountPerFrame = 0;

        [Header("自适应（只在持续过载时动，不做 v1 的 0.9→0.5 连降）")]
        [Tooltip("开启后：连续 N 帧超过阈值才把渲染比例下调一档，且只降一次，不在同一会话反复降。")]
        public bool enableAdaptiveRenderScale = true;

        [Tooltip("单帧耗时警戒线（毫秒）。60fps 目标下 20ms 即算过载。")]
        public float frameTimeWarningThresholdMs = 20f;

        [Tooltip("连续多少帧过载才降一档。")]
        [Range(10, 240)] public int consecutiveDangerFramesToTrigger = 90;

        [Tooltip("单次最多降多少（渲染比例）。降完不低于 renderScaleFloor。")]
        [Range(0.05f, 0.3f)] public float adaptiveRenderScaleStep = 0.1f;

        [Tooltip("自适应渲染比例下限。低于这个值画面糊得不值当，宁可掉帧。")]
        [Range(0.4f, 1.0f)] public float renderScaleFloor = 0.6f;

        [Tooltip("每次进程最多降几档。")]
        [Range(0, 4)] public int maxAdaptiveSteps = 1;

        [Header("Mac Editor 流畅度（纯运行时，不写盘）")]
        [Tooltip("Editor Play Mode 期间禁止资产库自动刷新（AssetDatabase.DisallowAutoRefresh），\n"
                 + "避免从 QAGMPanel / 终端切回 Unity 时触发 18 万资产扫描导致 1~4 秒卡死。退出 Play 自动恢复。")]
        public bool disallowAutoRefreshInPlayMode = true;

        [Tooltip("Mac 上关闭普通日志（LogType.Log）的调用栈捕获（保留 Warning/Error/Exception 调用栈）。\n"
                 + "项目大量 ClientSync/Battle 普通日志在 Editor 下抓全栈会显著拖慢主线程并撑爆 Editor.log。退出 Play 自动还原。")]
        public bool disableInfoLogStackTraceOnMac = true;

        [Tooltip("Editor Play Mode 下使用纯运行时的 Application.targetFrameRate 限帧（不写 QualitySettings.vSyncCount）。\n"
                 + "避免 Editor 跑满帧空转导致发热和 GPU 队列积压。退出 Play 自动还原。")]
        public bool applyEditorTargetFrameRate = true;

        [Header("诊断")]
        [Tooltip("把每次实际生效的改动打到 Console。仅在排查时开；正式跑关掉以免刷屏。")]
        public bool verboseLog = true;

        [Tooltip("Play 时写一份一次性汇总（生效档位、被兜底的 buffer、丢掉的 feature）到 "
                 + "~/Library/Application Support/XYY_Mac_Helper/last_apply.txt，方便事后对账。")]
        public bool writeApplyReport = true;
    }
}
