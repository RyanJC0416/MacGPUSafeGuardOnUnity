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
                // 注入文件归 App 自己的 GitHub 仓库所有：只写文件，不进 P4。
                do {
                    try FileManager.default.createDirectory(
                        at: targetURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    let data = try Data(contentsOf: templateURL)
                    try data.write(to: targetURL, options: .atomic)
                    results.append(InjectorResult(basename: t.basename, action: "wrote (app-owned, not added to P4)", ok: true))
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
        return results
    }

    private static func sha256(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
