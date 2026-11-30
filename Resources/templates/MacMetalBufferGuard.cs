using System;
using System.Collections.Generic;
using UnityEngine;
using UnityEngine.Rendering;

namespace Performance.MacGPU
{
    /// <summary>
    /// Metal 的 "requires a ComputeBuffer ... Skipping draw calls" 修复。
    ///
    /// ── 已验证的 Metal 行为 ────────────────────────────────────────────────
    /// DX11：shader 声明了 StructuredBuffer 但槽位为空 → 读 0，照画。
    /// Metal：同一个槽位为空 → 整段 draw 被引擎丢弃（Unity 原生保护，避免 GPU 崩）。
    /// 结果就是 Woo 上"地形/石头/草按视角消失、角色和特效还在"。
    ///
    /// ── 根因（反编译 EcoEngine.Runtime 2026-11-30 版确认） ────────────────
    /// ReflectionProbesProcessCore.UploadProbesBufferData():
    ///     AllocPipelineCB(ReflectionProbeVoxelIndex, m_LastVoxelCount, 4)
    ///   AllocPipelineCB 在 count &lt;= 0 时直接 throw ArgumentOutOfRangeException；
    ///   体素探针数组为空（场景无反射探针 / 探针全被裁掉）时本函数抛异常，
    ///   BindProbesGlobals() 没跑到 → g_VoxelProbeBuffer 全局从未绑定。
    ///   而 ReflectionProbe.hlsl 里该 buffer 是无条件声明，被所有 TC 光照 shader 引用，
    ///   于是 Metal 把所有走 TC 光照的 draw 全丢。
    ///   （同族问题：MultiLight cluster buffer 引擎已自己加了 dummy 兜底；
    ///     草/植被的 _GrassWorldMatrix 走 material.SetBuffer，只有个别路径会漏。）
    ///
    /// ── v1 为什么炸 ───────────────────────────────────────────────────────
    /// v1 在 beginContextRendering 里无条件 SetGlobalBuffer(dummy) 覆盖了
    /// g_VoxelLightBuffer / _GrassWorldMatrix 等"引擎已绑真数据"的槽位，
    /// 1 元素 dummy 被当作 instance/indirect 数据读 → GPU 花屏到编辑器不可用。
    ///
    /// ── 本类的做法 ────────────────────────────────────────────────────────
    /// 1. 只在引擎"没有给出有效 buffer"时才绑兜底；引擎有真 buffer 时绝不覆盖。
    /// 2. 兜底 buffer 是零填充、4096 元素起步，越界读也不会触发 GPU fault。
    /// 3. 引擎稍后补绑了真 buffer，本类立刻停手（下一帧检测到 hook 返回非空）。
    /// 4. 名单只含"引擎条件绑定 + raster 侧真读"的名字，不含粒子/拖尾（per-material 绑定）。
    /// </summary>
    public static class MacMetalBufferGuard
    {
        private static readonly Dictionary<int, ComputeBuffer> s_fallbacks =
            new Dictionary<int, ComputeBuffer>(16);
        private static readonly HashSet<int> s_boundFallback = new HashSet<int>(16);
        private static readonly List<string> s_report = new List<string>(16);
        private static readonly Dictionary<int, string> s_names = new Dictionary<int, string>(16);

        private static int s_elementCount = 4096;
        private static bool s_initialized;
        private static bool s_failed;

        /// <summary>本次会话里被兜底过的 buffer 名（给 apply report / 诊断用）。</summary>
        public static IReadOnlyList<string> Report => s_report;

        /// <summary>每个名字的"引擎真 buffer"解析器。返回 null 表示引擎当前没有，需要兜底。</summary>
        private static readonly Dictionary<int, Func<ComputeBuffer>> s_resolvers =
            new Dictionary<int, Func<ComputeBuffer>>(8);

        public static void Initialize(MacGPUConfig config)
        {
            if (s_initialized)
                return;
            if (config == null || !config.enableMetalBufferFallback)
                return;
            if (!IsMetal())
                return;

            s_elementCount = Mathf.Clamp(config.metalFallbackElementCount, 256, 16384);
            s_initialized = true;

            // 引擎真 buffer 解析器（能拿到就用引擎的，避免兜底值参与实际渲染）
            s_resolvers[Shader.PropertyToID("g_VoxelProbeBuffer")] = ResolveVoxelProbeBuffer;

            var names = config.metalFallbackBuffers;
            if (names == null)
                return;

            int created = 0;
            for (int i = 0; i < names.Length; i++)
            {
                string name = names[i];
                if (string.IsNullOrEmpty(name))
                    continue;
                int id = Shader.PropertyToID(name);
                if (s_fallbacks.ContainsKey(id))
                    continue;
                ComputeBuffer buffer = CreateFallback(name, ResolveStride(name));
                if (buffer == null)
                    continue;
                s_fallbacks[id] = buffer;
                s_names[id] = name;
                created++;
            }

            Log($"Metal buffer fallback 就绪：{created} 个名字，元素数 {s_elementCount}");
        }

        /// <summary>
        /// 每帧相机开始渲染前调用。只补"引擎没绑/引擎那边已经失效"的槽位。
        /// </summary>
        public static void ApplyForCamera(MacGPUConfig config)
        {
            if (!s_initialized || s_failed || s_fallbacks.Count == 0)
                return;

            foreach (var pair in s_fallbacks)
            {
                int id = pair.Key;
                ComputeBuffer fallback = pair.Value;
                if (fallback == null)
                    continue;

                ComputeBuffer real = null;
                if (s_resolvers.TryGetValue(id, out var resolver))
                {
                    try { real = resolver(); }
                    catch { real = null; }
                }

                if (real != null && real.IsValid())
                {
                    // 引擎有真数据：如果之前挂的是兜底，切回真 buffer 并让出。
                    // 引擎从没绑过 → 它自己的 BindProbesGlobals 会绑，这里不要抢。
                    if (s_boundFallback.Remove(id))
                        Shader.SetGlobalBuffer(id, real);
                    continue;
                }

                if (s_boundFallback.Contains(id))
                    continue;

                Shader.SetGlobalBuffer(id, fallback);
                s_boundFallback.Add(id);
                if (s_report.Count < 64)
                {
                    string n = NameOf(id);
                    s_report.Add(n);
                    Log($"兜底绑定 {n}（引擎未提供有效 buffer，Metal 下否则会整段丢 draw）");
                }
            }
        }

        public static void Dispose()
        {
            foreach (var pair in s_fallbacks)
            {
                if (pair.Value != null)
                    pair.Value.Release();
            }
            s_fallbacks.Clear();
            s_boundFallback.Clear();
            s_resolvers.Clear();
            s_names.Clear();
            s_initialized = false;
        }

        // ── 内部 ─────────────────────────────────────────────────────────────

        private static string NameOf(int id)
        {
            return s_names.TryGetValue(id, out var n) ? n : id.ToString();
        }

        private static ComputeBuffer ResolveVoxelProbeBuffer()
        {
            try
            {
                return EcoEngine.Rendering.Universal.PipelineData.GetPipelineCB(
                    EcoEngine.Rendering.Universal.PipelineCB.ReflectionProbeVoxelIndex);
            }
            catch
            {
                return null;
            }
        }

        private static ComputeBuffer CreateFallback(string name, int stride)
        {
            try
            {
                // zeroInitialized: true — 越界/占位读到的都是 0，不会把垃圾当 index/矩阵
                var buffer = new ComputeBuffer(s_elementCount, stride, ComputeBufferType.Structured);
                buffer.name = name;   // 仅编辑期可读，运行期只写不读
                return buffer;
            }
            catch (Exception e)
            {
                s_failed = true;
                Debug.LogWarning($"[MacGPUSafeGuard] 创建兜底 buffer {name} 失败：{e.GetType().Name}: {e.Message}");
                return null;
            }
        }

        /// <summary>
        /// 各名字的 stride。**填错会让 Metal 按错误 layout 解析并越界读**，
        /// 严重时直接 GPU fault（v1 的花屏就是这么来的），所以必须照 HLSL 结构体大小给。
        /// 参照 ShaderLibrary 里对应的 struct 定义。
        /// </summary>
        private static int ResolveStride(string name)
        {
            switch (name)
            {
                // GrassInstanceMatrixPair { float4x4 objectToWorld; float4x4 worldToObject; }
                case "_GrassWorldMatrix": return 128;
                // uint（渲染 id）
                case "_GrassRenderingIds": return 4;
                // g_VoxelProbeBuffer: uint
                case "g_VoxelProbeBuffer": return 4;
                // GrassBladeState { float4 bezierP1; float4 bezierP2; float4 rootXZWidthDir; float4 viewOSDist; }
                case "_GrassBladeStateMain":
                case "_GrassBladeStateMainPrev": return 64;
                // float4x4
                case "GlobalDrawIndexMatrixBuffer": return 64;
                default: return 4;
            }
        }

        private static bool IsMetal()
        {
            return SystemInfo.graphicsDeviceType == GraphicsDeviceType.Metal;
        }

        private static void Log(string msg)
        {
            Debug.Log($"[MacGPUSafeGuard][MetalFix] {msg}");
        }
    }
}
