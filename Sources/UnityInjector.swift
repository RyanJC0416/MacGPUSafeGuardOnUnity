import Foundation
import CryptoKit

/// Three bundled apply channels (independent P4 apply, shared default CL).
enum InjectorChannel: String, Sendable {
    case innerSafe = "inner-safe"
    case sceneGuard = "scene-guard"
    case sceneGuardTools = "scene-guard-tools"

    var bundleSubdirectory: String {
        switch self {
        case .innerSafe: return "templates"
        case .sceneGuard: return "scene-guard"
        case .sceneGuardTools: return "scene-guard-tools"
        }
    }

    var displayName: String {
        switch self {
        case .innerSafe: return "Mac Render Adapt"
        case .sceneGuard: return "SceneGuard"
        case .sceneGuardTools: return "SceneGuard Tools"
        }
    }
}

struct UnityInjector {
    let channel: InjectorChannel
    let unityProjectPath: String
    let p4: P4Manager

    // 1. Runtime Play-mode rendering adaptation (Metal)
    static let innerSafeSpecs: [InjectorTarget] = [
        InjectorTarget(
            id: "MacGPUSafeGuard",
            relativePath: "Assets/scripts/Performance/MacGPUSafeGuard.cs"
        ),
        InjectorTarget(
            id: "MacGPUConfig",
            relativePath: "Assets/scripts/Performance/MacGPUConfig.cs"
        ),
        InjectorTarget(
            id: "MacMetalBufferGuard",
            relativePath: "Assets/scripts/Performance/MacMetalBufferGuard.cs"
        ),
        InjectorTarget(
            id: "MacQualityProfile",
            relativePath: "Assets/scripts/Performance/MacQualityProfile.cs"
        ),
        InjectorTarget(
            id: "MacVgGpuVpFixFeature",
            relativePath: "Assets/scripts/Performance/MacVgGpuVpFixFeature.cs"
        ),
    ]

    // 2. SceneGuard core — SceneView fallback repair (P4 CL 200404)
    static let sceneGuardSpecs: [InjectorTarget] = [
        InjectorTarget(id: "SceneGuardFolder", relativePath: "Assets/Editor/SceneGuard.meta"),
        InjectorTarget(id: "SceneGuardFallback", relativePath: "Assets/Editor/SceneGuardSceneViewFallbackRenderer.cs"),
        InjectorTarget(id: "SceneGuardFallbackMeta", relativePath: "Assets/Editor/SceneGuardSceneViewFallbackRenderer.cs.meta"),
        InjectorTarget(id: "SceneGuardLitShader", relativePath: "Assets/Editor/SceneGuardSceneViewLitFallback.shader"),
        InjectorTarget(id: "SceneGuardLitShaderMeta", relativePath: "Assets/Editor/SceneGuardSceneViewLitFallback.shader.meta"),
        InjectorTarget(id: "SceneGuardSkyShader", relativePath: "Assets/Editor/SceneGuardSceneViewSkyboxFallback.shader"),
        InjectorTarget(id: "SceneGuardSkyShaderMeta", relativePath: "Assets/Editor/SceneGuardSceneViewSkyboxFallback.shader.meta"),
        InjectorTarget(id: "SceneGuardWaterShader", relativePath: "Assets/Editor/SceneGuardSceneViewWaterFallback.shader"),
        InjectorTarget(id: "SceneGuardWaterShaderMeta", relativePath: "Assets/Editor/SceneGuardSceneViewWaterFallback.shader.meta"),
        InjectorTarget(id: "SceneGuardEcoHooks", relativePath: "Assets/Editor/SceneGuard/SceneGuardSceneViewEcoEngineHooks.cs"),
        InjectorTarget(id: "SceneGuardEcoHooksMeta", relativePath: "Assets/Editor/SceneGuard/SceneGuardSceneViewEcoEngineHooks.cs.meta"),
    ]

    // 3. SceneGuard diagnostics only (P4 CL 200405)
    static let sceneGuardToolsSpecs: [InjectorTarget] = [
        InjectorTarget(id: "SceneGuardDisableFeatures", relativePath: "Assets/Editor/SceneGuardDisableAllFeatures.cs"),
        InjectorTarget(id: "SceneGuardDisableFeaturesMeta", relativePath: "Assets/Editor/SceneGuardDisableAllFeatures.cs.meta"),
        InjectorTarget(id: "SceneGuardGameTrace", relativePath: "Assets/Editor/SceneGuardGameVsSceneViewTrace.cs"),
        InjectorTarget(id: "SceneGuardGameTraceMeta", relativePath: "Assets/Editor/SceneGuardGameVsSceneViewTrace.cs.meta"),
        InjectorTarget(id: "SceneGuardPipelineTrace", relativePath: "Assets/Editor/SceneGuardSceneViewPipelineTrace.cs"),
        InjectorTarget(id: "SceneGuardPipelineTraceMeta", relativePath: "Assets/Editor/SceneGuardSceneViewPipelineTrace.cs.meta"),
    ]

    private var targetSpecs: [InjectorTarget] {
        switch channel {
        case .innerSafe: return Self.innerSafeSpecs
        case .sceneGuard: return Self.sceneGuardSpecs
        case .sceneGuardTools: return Self.sceneGuardToolsSpecs
        }
    }

    private func bundledTemplateURL(for spec: InjectorTarget) -> URL? {
        guard let base = Bundle.main.resourceURL?
            .appendingPathComponent(channel.bundleSubdirectory, isDirectory: true) else { return nil }
        switch channel {
        case .innerSafe:
            return base.appendingPathComponent(spec.basename)
        case .sceneGuard, .sceneGuardTools:
            return base.appendingPathComponent(spec.relativePath)
        }
    }

    func check() -> [InjectorTarget] {
        guard !unityProjectPath.isEmpty else { return targetSpecs }
        let projectURL = URL(fileURLWithPath: unityProjectPath)
        return targetSpecs.map { spec in
            var t = spec
            guard let templateURL = bundledTemplateURL(for: spec) else {
                t.status = .templateMissing
                return t
            }
            let targetURL = projectURL.appendingPathComponent(spec.relativePath)
            if !FileManager.default.fileExists(atPath: targetURL.path) {
                t.status = .missing
            } else {
                let a = Self.sha256(of: templateURL)
                let b = Self.sha256(of: targetURL)
                if let a, let b, a == b {
                    t.status = .inSync
                } else {
                    t.status = .drift
                }
            }
            return t
        }
    }

    func apply(changelist: String) -> [InjectorResult] {
        guard !unityProjectPath.isEmpty else {
            return [InjectorResult(basename: "(all)", action: "ERROR: Unity project path not set", ok: false)]
        }
        let projectURL = URL(fileURLWithPath: unityProjectPath)
        var results: [InjectorResult] = []
        for t in check() {
            guard let templateURL = bundledTemplateURL(for: t) else {
                results.append(InjectorResult(basename: t.basename, action: "ERROR: bundled template not found", ok: false))
                continue
            }
            let targetURL = projectURL.appendingPathComponent(t.relativePath)
            switch t.status {
            case .inSync:
                results.append(InjectorResult(basename: t.basename, action: "skipped (in sync)", ok: true))
            case .templateMissing:
                results.append(InjectorResult(basename: t.basename, action: "ERROR: bundled template not found", ok: false))
            case .missing:
                // 注入文件归 App 仓库所有（真源在 GitHub），但必须在 P4 里 opened for add：
                // 不进 P4 的文件，一次干净同步/clean 就会消失。只 add 不 submit。
                do {
                    try FileManager.default.createDirectory(
                        at: targetURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    let data = try Data(contentsOf: templateURL)
                    try data.write(to: targetURL, options: .atomic)

                    var opened: [String] = []
                    var failures: [String] = []
                    for path in Self.p4PathsFor(targetURL) {
                        guard FileManager.default.fileExists(atPath: path) else { continue }
                        if p4.isTracked(file: path) { continue }
                        let r = p4.add(file: path, changelist: changelist)
                        if r.ok || Self.isAlreadyOpened(r) {
                            opened.append((path as NSString).lastPathComponent)
                        } else {
                            let snippet = (r.stderr.isEmpty ? r.stdout : r.stderr).prefix(160)
                            failures.append("\((path as NSString).lastPathComponent): \(snippet)")
                        }
                    }

                    if failures.isEmpty {
                        let detail = opened.isEmpty ? "" : " + p4 add [\(opened.joined(separator: ", "))]"
                        results.append(InjectorResult(basename: t.basename, action: "wrote\(detail)", ok: true))
                    } else {
                        results.append(InjectorResult(
                            basename: t.basename,
                            action: "wrote but p4 add FAILED: \(failures.joined(separator: "; "))",
                            ok: false
                        ))
                    }
                } catch {
                    results.append(InjectorResult(basename: t.basename, action: "ERROR (write): \(error.localizedDescription)", ok: false))
                }
            case .drift:
                // 已存在的文件：能 checkout 就 checkout（只 edit，不 submit），否则直接覆盖。
                let tracked = p4.isTracked(file: targetURL.path)
                if tracked {
                    let editR = p4.checkout(file: targetURL.path, changelist: changelist)
                    if !editR.ok {
                        let snippet = (editR.stderr.isEmpty ? editR.stdout : editR.stderr).prefix(240)
                        results.append(InjectorResult(basename: t.basename, action: "p4 edit FAILED: \(snippet)", ok: false))
                        continue
                    }
                }
                do {
                    let data = try Data(contentsOf: templateURL)
                    try data.write(to: targetURL, options: .atomic)
                    results.append(InjectorResult(
                        basename: t.basename,
                        action: tracked ? "p4 edit ok + content overwritten" : "wrote (untracked, not added to P4)",
                        ok: true
                    ))
                } catch {
                    results.append(InjectorResult(basename: t.basename, action: "write FAILED: \(error.localizedDescription)", ok: false))
                }
            }
        }
        // 收尾：把"已经存在但还没进 P4"的产物补齐（尤其是 Unity 导入后生成的 .cs.meta）。
        // 少了 .meta，下次同步会让 Unity 重新生成 GUID，场景/预制体引用全断。
        do {
            var opened: [String] = []
            for t in check() {
                let targetURL = projectURL.appendingPathComponent(t.relativePath)
                for path in Self.p4PathsFor(targetURL) {
                    guard FileManager.default.fileExists(atPath: path) else { continue }
                    if p4.isTracked(file: path) { continue }
                    let r = p4.add(file: path, changelist: changelist)
                    if r.ok || Self.isAlreadyOpened(r) {
                        opened.append((path as NSString).lastPathComponent)
                    }
                }
            }
            if !opened.isEmpty {
                let unique = Array(Set(opened)).sorted()
                results.append(InjectorResult(
                    basename: "(p4)",
                    action: "opened for add: " + unique.joined(separator: ", "),
                    ok: true
                ))
            }
        }

        return results
    }

    /// 一个注入产物在 P4 里需要同时打开的文件：本体、Unity 生成的 .meta、以及所在目录的 .meta。
    /// 少加任何一个，下次干净同步都会缺东西（缺 .meta 会让 Unity 重新生成 GUID，引用全断）。
    static func p4PathsFor(_ url: URL) -> [String] {
        var paths = [url.path]
        let meta = url.path + ".meta"
        if FileManager.default.fileExists(atPath: meta) { paths.append(meta) }
        let parent = url.deletingLastPathComponent()
        // 目录的 meta 是**同级**的 <目录名>.meta，不是目录里面的文件
        let parentMeta = parent.deletingLastPathComponent()
            .appendingPathComponent(parent.lastPathComponent + ".meta").path
        if FileManager.default.fileExists(atPath: parentMeta) { paths.append(parentMeta) }
        return paths
    }

    static func isAlreadyOpened(_ r: ShellResult) -> Bool {
        let text = r.stderr + r.stdout
        return text.contains("already opened") || text.contains("already open for add")
    }

    private static func sha256(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
