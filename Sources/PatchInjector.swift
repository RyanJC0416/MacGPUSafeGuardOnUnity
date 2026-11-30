import Foundation
import CryptoKit

/// 工程自有文件的补丁注入器（不是复制模板，而是往已有文件里插一段带标记的补丁块）。
///
/// 为什么需要这条通道：
///   有些问题只能在工程自己的文件里改（例如引擎包里的 .hlsl）。这类改动按约定
///   **不能手工改工程文件**，必须做成 App 的补丁脚本：
///     - 补丁载荷放在 `Resources/patches/`，清单 `manifest.json` 描述"改哪个文件、插在哪"
///     - 注入时用 `p4 edit` 只做 checkout（本 App 永不 submit / add）
///     - 补丁块用 begin/end 标记包裹，重复 Apply 幂等，Revert 可整块摘掉
///
/// manifest.json 结构：
/// {
///   "patches": [
///     {
///       "id": "unique-id",                       // 必填，也用于标记文本
///       "target": "UserPackages/xxx/File.hlsl",   // 必填，相对 Unity 工程根
///       "payload": "file.inc",                   // 必填，Resources/patches 下的文件名
///       "anchor": "// 某行原文",                  // 必填，补丁插在该行之后
///       "note": "为什么需要这个补丁"              // 可选
///     }
///   ]
/// }
///
/// 补丁块长这样（以 hlsl 为例，注释符可配置）：
///   // >>> MacGPUSafeGuard patch:<id> begin
///   ...payload...
///   // <<< MacGPUSafeGuard patch:<id> end
struct PatchSpec: Decodable {
    let id: String
    let target: String
    let payload: String
    let anchor: String
    let note: String?
}

private struct PatchManifest: Decodable {
    let patches: [PatchSpec]
}

enum PatchStatus {
    case applied
    case notApplied
    case targetMissing
    case anchorMissing
    case payloadMissing
}

struct PatchInjector {
    let unityProjectPath: String
    let p4: P4Manager
    let patchBundleURL: URL

    static func marker(_ id: String, edge: String) -> String {
        "// >>> MacGPUSafeGuard patch:\(id) \(edge)"
    }

    static func block(_ spec: PatchSpec, payload: String) -> String {
        let body = payload.hasSuffix("\n") ? payload : payload + "\n"
        return marker(spec.id, edge: "begin") + "\n" + body + marker(spec.id, edge: "end") + "\n"
    }

    func loadSpecs() -> [PatchSpec] {
        let url = patchBundleURL.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: url) else { return [] }
        guard let manifest = try? JSONDecoder().decode(PatchManifest.self, from: data) else { return [] }
        return manifest.patches
    }

    private func payloadText(_ spec: PatchSpec) -> String? {
        let url = patchBundleURL.appendingPathComponent(spec.payload)
        return try? String(contentsOf: url, encoding: .utf8)
    }

    func status(of spec: PatchSpec) -> PatchStatus {
        guard !unityProjectPath.isEmpty else { return .targetMissing }
        let target = URL(fileURLWithPath: unityProjectPath).appendingPathComponent(spec.target)
        guard let content = try? String(contentsOf: target, encoding: .utf8) else { return .targetMissing }
        guard let payload = payloadText(spec) else { return .payloadMissing }
        if content.contains(Self.block(spec, payload: payload)) { return .applied }
        if !content.contains(spec.anchor) { return .anchorMissing }
        return .notApplied
    }

    /// 应用全部补丁。返回每条的结果文本（给 UI 用）。
    func applyAll(changelist: String) -> [(id: String, action: String, ok: Bool)] {
        guard !unityProjectPath.isEmpty else {
            return [("(all)", "ERROR: Unity project path not set", false)]
        }
        var out: [(String, String, Bool)] = []
        for spec in loadSpecs() {
            let target = URL(fileURLWithPath: unityProjectPath).appendingPathComponent(spec.target)
            let st = status(of: spec)
            switch st {
            case .applied:
                out.append((spec.id, "skipped (already patched)", true))
                continue
            case .targetMissing:
                out.append((spec.id, "ERROR: target not found (\(spec.target))", false))
                continue
            case .payloadMissing:
                out.append((spec.id, "ERROR: payload not found (\(spec.payload))", false))
                continue
            case .anchorMissing:
                out.append((spec.id, "ERROR: anchor not found — 文件版本已变，补丁需要更新", false))
                continue
            case .notApplied:
                break
            }

            guard let content = try? String(contentsOf: target, encoding: .utf8),
                  let payload = payloadText(spec) else {
                out.append((spec.id, "ERROR: read failed", false))
                continue
            }

            // 先 checkout（只 edit），再写；非 P4 跟踪文件直接写。
            let tracked = p4.isTracked(file: target.path)
            if tracked {
                let r = p4.checkout(file: target.path, changelist: changelist)
                if !r.ok {
                    let msg = (r.stderr.isEmpty ? r.stdout : r.stderr).prefix(240)
                    out.append((spec.id, "p4 edit FAILED: \(msg)", false))
                    continue
                }
            }

            guard let patched = Self.insert(block: Self.block(spec, payload: payload), after: spec.anchor, into: content) else {
                out.append((spec.id, "ERROR: insert failed", false))
                continue
            }
            do {
                try patched.write(to: target, atomically: true, encoding: .utf8)
                out.append((spec.id, tracked ? "p4 edit ok + patched" : "patched (untracked, not added to P4)", true))
            } catch {
                out.append((spec.id, "ERROR (write): \(error.localizedDescription)", false))
            }
        }
        return out
    }

    /// 整块摘掉补丁（恢复文件原状）。
    func revertAll() -> [(id: String, action: String, ok: Bool)] {
        var out: [(String, String, Bool)] = []
        for spec in loadSpecs() {
            let target = URL(fileURLWithPath: unityProjectPath).appendingPathComponent(spec.target)
            guard let content = try? String(contentsOf: target, encoding: .utf8) else {
                out.append((spec.id, "ERROR: target not found", false))
                continue
            }
            let begin = Self.marker(spec.id, edge: "begin")
            let end = Self.marker(spec.id, edge: "end")
            guard let b = content.range(of: begin), let e = content.range(of: end), b.lowerBound < e.upperBound else {
                out.append((spec.id, "skipped (no patch block)", true))
                continue
            }
            var stripped = content
            let full = b.lowerBound..<e.upperBound
            stripped.removeSubrange(full)
            // 收掉标记后可能留下的空行
            stripped = stripped.replacingOccurrences(of: "\n\n\n", with: "\n\n")
            do {
                try stripped.write(to: target, atomically: true, encoding: .utf8)
                out.append((spec.id, "reverted", true))
            } catch {
                out.append((spec.id, "ERROR (write): \(error.localizedDescription)", false))
            }
        }
        return out
    }

    private static func insert(block: String, after anchor: String, into content: String) -> String? {
        guard let r = content.range(of: anchor) else { return nil }
        var out = content
        out.insert(contentsOf: block, at: r.upperBound)
        return out
    }
}
