// INPUT: ProviderID or lowercase external provider slug, TokenBarPalette, optional icon size (default 14pt), and optional monochrome tint.
// OUTPUT: Authentic, Retina-sharp geometric full-color vector brand icons for all 27+ built-in and extended AI providers, plus optional ~/.config/magpie/icons/ fallback.
// POS: Unified vector brand icon catalog in Sources/TokenMonitorApp/Views/ProviderBrandIcons.swift.

import AppKit
import SwiftUI
import TokenMonitorCore

public struct ProviderBrandIcon: View {
    public let slug: String
    public let palette: TokenBarPalette
    public var size: CGFloat = 14
    public var monochromeTint: Color? = nil

    public init(provider: ProviderID, palette: TokenBarPalette, size: CGFloat = 14, monochromeTint: Color? = nil) {
        self.slug = provider.rawValue; self.palette = palette; self.size = size; self.monochromeTint = monochromeTint
    }

    public init(slug: String, palette: TokenBarPalette, size: CGFloat = 14, monochromeTint: Color? = nil) {
        self.slug = slug; self.palette = palette; self.size = size; self.monochromeTint = monochromeTint
    }

    public var body: some View {
        let key = Self.canonicalKey(for: slug)
        Group {
            if Self.knownKeys.contains(key) {
                ProviderVectorCanvas(key: key, palette: palette, tint: monochromeTint)
            } else {
                UnknownProviderLogo(slug: key, palette: palette, size: size)
            }
        }
        .frame(width: size, height: size)
    }

    public static func inferredSlug(forModelName model: String, fallbackProvider: ProviderID? = nil) -> String {
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if m.contains("claude") || m.contains("sonnet") || m.contains("opus") || m.contains("haiku") { return "claude" }
        if m.contains("gpt") || m.contains("codex") || m.hasPrefix("o1") || m.hasPrefix("o3") || m.hasPrefix("o4") { return "codex" }
        if m.contains("gemini") || m.contains("antigravity") { return "antigravity" }
        if m.contains("deepseek") { return "deepseek" }
        if m.contains("grok") { return "grok" }
        if m.contains("mistral") || m.contains("codestral") || m.contains("pixtral") { return "mistral" }
        if m.contains("glm") || m.contains("zcode") { return "zcode" }
        return fallbackProvider?.rawValue ?? m
    }

    static let knownKeys: Set<String> = [
        "claude", "codex", "antigravity", "grok", "mistral", "deepseek", "zcode", "openrouter", "copilot", "cursor",
        "kimi", "kimi-code", "moonshot", "zhipu", "zai", "minimax", "volcengine", "tencent-cloud", "stepfun",
        "siliconflow", "ollama-cloud", "opencode-go", "cline", "commandcode", "aihubmix", "new-api", "sub2api",
        "openai-billing", "custom"
    ]

    static func canonicalKey(for raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.contains("claude") || s.contains("anthropic") { return "claude" }
        if s == "openai-billing" { return "openai-billing" }
        if s.contains("codex") || s.contains("openai") || s.contains("chatgpt") { return "codex" }
        if s.contains("antigravity") || s == "agy" || s.hasPrefix("agy-") { return "antigravity" }
        if s.contains("grok") || s == "xai" || s.contains("x.ai") { return "grok" }
        if s.contains("mistral") { return "mistral" }
        if s.contains("deepseek") { return "deepseek" }
        if s == "kimi-code" || s == "kimicode" { return "kimi-code" }
        if s.contains("kimi") || s.contains("moonshot") { return "moonshot" }
        if s == "zai" || s == "z.ai" { return "zai" }
        if s == "zhipu" || s == "zhipuglm" || s.contains("bigmodel") { return "zhipu" }
        if s.contains("zcode") || s == "glm" { return "zcode" }
        if s.contains("minimax") { return "minimax" }
        if s.contains("volcengine") || s == "ark" { return "volcengine" }
        if s.contains("tencent") || s.contains("tokenhub") { return "tencent-cloud" }
        if s.contains("stepfun") { return "stepfun" }
        if s.contains("siliconflow") || s.contains("siliconcloud") { return "siliconflow" }
        if s.contains("ollama") { return "ollama-cloud" }
        if s.contains("opencode") { return "opencode-go" }
        if s.contains("cline") { return "cline" }
        if s.contains("commandcode") || s.contains("command-code") { return "commandcode" }
        if s.contains("aihubmix") { return "aihubmix" }
        if s == "new-api" || s == "newapi" || s == "one-api" { return "new-api" }
        if s == "sub2api" { return "sub2api" }
        if s.contains("openrouter") { return "openrouter" }
        if s.contains("copilot") { return "copilot" }
        if s.contains("cursor") { return "cursor" }
        if s == "custom" || s == "customhttp" { return "custom" }
        return s
    }
}

// MARK: - Compact 24×24 SVG Path Helper

private func svg24(_ d: String, in size: CGSize) -> Path {
    let sx = size.width / 24.0, sy = size.height / 24.0
    var path = Path()
    let tok = d.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\n" })
    var i = 0
    @inline(__always) func pt() -> CGPoint {
        let p = CGPoint(x: CGFloat(Double(tok[i])!) * sx, y: CGFloat(Double(tok[i + 1])!) * sy)
        i += 2; return p
    }
    while i < tok.count {
        let cmd = tok[i]; i += 1
        switch cmd {
        case "M": path.move(to: pt())
        case "L": path.addLine(to: pt())
        case "Q": let c = pt(); path.addQuadCurve(to: pt(), control: c)
        case "C": let c1 = pt(); let c2 = pt(); path.addCurve(to: pt(), control1: c1, control2: c2)
        case "Z": path.closeSubpath()
        default: break
        }
    }
    return path
}

// MARK: - Unified 24×24 Vector Canvas Renderer

private struct ProviderVectorCanvas: View {
    let key: String
    let palette: TokenBarPalette
    let tint: Color?

    private static let claudeAngles: [Double] = [-92, -62, -31, -2, 29, 59, 88, 118, 149, 178, 209, 239]
    private static let claudeLengths: [Double] = [10.6, 9.2, 10.4, 9.5, 10.5, 9.1, 10.6, 9.3, 10.4, 9.4, 10.5, 9.2]
    private static let mistralColors: [Color] = [
        Color(red: 1.0, green: 0.847, blue: 0), Color(red: 1.0, green: 0.686, blue: 0),
        Color(red: 1.0, green: 0.51, blue: 0.02), Color(red: 0.98, green: 0.314, blue: 0.059),
        Color(red: 0.882, green: 0.02, blue: 0)
    ]
    private static let mistralSpans: [[ClosedRange<Int>]] = [
        [1...1, 5...5], [1...2, 4...5], [1...5], [1...1, 3...3, 5...5], [0...2, 4...6]
    ]
    private static let openAIPath = """
    M 9.205 8.658 L 9.205 6.398 C 9.205 6.208 9.277 6.065 9.443 5.970 L 13.986 3.354 C 14.605 2.997 15.342 2.831 16.103 2.831 C 18.957 2.831 20.765 5.043 20.765 7.397 C 20.765 7.564 20.765 7.754 20.741 7.944 L 16.031 5.185 C 15.770 5.019 15.436 5.019 15.175 5.185 L 9.205 8.658 Z
    M 19.814 17.458 L 19.814 12.060 C 19.814 11.727 19.671 11.490 19.385 11.323 L 13.415 7.850 L 15.365 6.732 C 15.509 6.637 15.697 6.637 15.841 6.732 L 20.384 9.349 C 21.693 10.109 22.573 11.727 22.573 13.297 C 22.573 15.105 21.503 16.770 19.813 17.460 Z
    M 7.802 12.703 L 5.852 11.561 C 5.685 11.466 5.613 11.323 5.613 11.133 L 5.613 5.899 C 5.613 3.354 7.563 1.427 10.204 1.427 C 11.204 1.427 12.131 1.760 12.916 2.355 L 8.230 5.067 C 7.945 5.233 7.802 5.471 7.802 5.804 L 7.802 12.702 Z
    M 12.000 15.128 L 9.205 13.558 L 9.205 10.228 L 12.000 8.658 L 14.795 10.228 L 14.795 13.558 L 12.000 15.128 Z
    M 13.796 22.358 C 12.796 22.358 11.869 22.026 11.084 21.431 L 15.770 18.719 C 16.055 18.553 16.198 18.315 16.198 17.982 L 16.198 11.084 L 18.172 12.226 C 18.339 12.321 18.410 12.464 18.410 12.654 L 18.410 17.887 C 18.410 20.432 16.436 22.359 13.796 22.359 Z
    M 8.159 17.055 L 3.615 14.438 C 2.307 13.677 1.427 12.060 1.427 10.490 C 1.421 8.665 2.521 7.019 4.210 6.327 L 4.210 11.750 C 4.210 12.083 4.353 12.321 4.638 12.488 L 10.585 15.937 L 8.635 17.055 C 8.491 17.150 8.303 17.150 8.159 17.055 Z
    M 7.897 20.955 C 5.209 20.955 3.235 18.934 3.235 16.436 C 3.235 16.246 3.259 16.056 3.282 15.866 L 7.968 18.576 C 8.254 18.743 8.539 18.743 8.824 18.576 L 14.794 15.128 L 14.794 17.388 C 14.794 17.578 14.724 17.721 14.557 17.816 L 10.014 20.432 C 9.395 20.789 8.658 20.955 7.897 20.955 Z
    M 13.796 23.785 C 16.622 23.785 19.057 21.797 19.623 19.029 C 22.287 18.339 24.000 15.840 24.000 13.296 C 24.000 11.631 23.287 10.014 22.002 8.848 C 22.121 8.348 22.192 7.849 22.192 7.350 C 22.192 3.949 19.433 1.403 16.246 1.403 C 15.604 1.403 14.986 1.498 14.366 1.713 C 13.256 0.620 11.763 0.006 10.205 0.000 C 7.379 0.000 4.943 1.988 4.378 4.757 C 1.713 5.447 0.000 7.945 0.000 10.490 C 0.000 12.156 0.713 13.773 1.998 14.938 C 1.879 15.438 1.808 15.938 1.808 16.437 C 1.808 19.838 4.567 22.383 7.754 22.383 C 8.396 22.383 9.014 22.288 9.634 22.074 C 10.744 23.167 12.238 23.782 13.796 23.787 Z
    """

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height, s = min(w, h) / 24.0
            let ink92 = tint ?? palette.primaryInk.opacity(0.92)
            let ink90 = tint ?? palette.primaryInk.opacity(0.90)
            let ink88 = tint ?? palette.primaryInk.opacity(0.88)
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x / 24.0 * w, y: y / 24.0 * h) }
            func stroke(_ lw: CGFloat, minW: CGFloat = 1.3) -> StrokeStyle {
                StrokeStyle(lineWidth: max(minW, lw * s), lineCap: .round, lineJoin: .round)
            }

            switch key {
            case "claude":
                let cx = w * 0.5, cy = h * 0.5, hubR = 2.65 * s
                var path = Path(ellipseIn: CGRect(x: cx - hubR, y: cy - hubR, width: hubR * 2, height: hubR * 2))
                for i in 0..<Self.claudeAngles.count {
                    let rad = Self.claudeAngles[i] * .pi / 180.0
                    let ca = cos(rad), sa = sin(rad), px = -sa, py = ca
                    let len = Self.claudeLengths[i] * s, bw = 0.72 * s, tw = 0.92 * s
                    let tx = cx + ca * len, ty = cy + sa * len
                    var ray = Path()
                    ray.move(to: CGPoint(x: cx + px * bw, y: cy + py * bw))
                    ray.addLine(to: CGPoint(x: tx + px * tw * 0.55, y: ty + py * tw * 0.55))
                    ray.addQuadCurve(to: CGPoint(x: tx - px * tw * 0.55, y: ty - py * tw * 0.55), control: CGPoint(x: tx + ca * 1.15 * s, y: ty + sa * 1.15 * s))
                    ray.addLine(to: CGPoint(x: cx - px * bw, y: cy - py * bw)); ray.closeSubpath()
                    path.addPath(ray)
                }
                ctx.fill(path, with: .color(tint ?? Color(red: 0.851, green: 0.467, blue: 0.341)))

            case "codex":
                ctx.fill(svg24(Self.openAIPath, in: size), with: .color(ink92), style: FillStyle(eoFill: true))

            case "antigravity":
                let arch = svg24("M 12.0 2.6 C 15.2 2.6 16.2 8.6 17.6 14.0 C 18.8 17.6 21.4 19.2 20.6 20.4 C 20.0 21.4 18.8 21.3 18.0 20.5 C 16.2 18.4 14.5 13.0 12.0 13.0 C 9.5 13.0 7.8 18.4 6.0 20.5 C 5.2 21.3 4.0 21.4 3.4 20.4 C 2.6 19.2 5.2 17.6 6.4 14.0 C 7.8 8.6 8.8 2.6 12.0 2.6 Z", in: size)
                if let tint { ctx.fill(arch, with: .color(tint)); return }
                ctx.clip(to: arch)
                let full = Path(CGRect(origin: .zero, size: size))
                ctx.fill(full, with: .linearGradient(Gradient(colors: [Color(red: 0.918, green: 0.263, blue: 0.208), Color(red: 0.259, green: 0.522, blue: 0.957)]), startPoint: p(15.5, 3.0), endPoint: p(12.0, 17.5)))
                ctx.fill(full, with: .radialGradient(Gradient(colors: [Color(red: 0.984, green: 0.737, blue: 0.020).opacity(0.92), .clear]), center: p(10.8, 4.2), startRadius: 0.5, endRadius: w * 0.36))
                ctx.fill(full, with: .radialGradient(Gradient(colors: [Color(red: 0.204, green: 0.659, blue: 0.325).opacity(0.85), .clear]), center: p(7.5, 10.6), startRadius: 0.5, endRadius: w * 0.34))

            case "grok":
                let st = StrokeStyle(lineWidth: max(1.4, 2.25 * s), lineCap: .round)
                for (a0, a1) in [(-10.0, 126.0), (156.0, 302.0)] {
                    var arc = Path(); arc.addArc(center: p(11.6, 12.6), radius: 7.4 * s, startAngle: .degrees(a0), endAngle: .degrees(a1), clockwise: false)
                    ctx.stroke(arc, with: .color(ink92), style: st)
                }
                ctx.fill(svg24("M 3.2 20.8 C 7.2 16.0 11.2 12.4 15.2 9.6 L 21.4 2.6 L 17.5 10.8 C 13.0 14.2 8.4 17.6 3.2 20.8 Z", in: size), with: .color(ink92))

            case "mistral":
                let cell = w / 7.0, top = (h - cell * 5.0) * 0.5
                for (r, spans) in Self.mistralSpans.enumerated() {
                    let y = top + CGFloat(r) * cell
                    let col = tint.map { $0.opacity(0.62 + Double(r) * 0.09) } ?? Self.mistralColors[r]
                    for sp in spans { ctx.fill(Path(CGRect(x: CGFloat(sp.lowerBound) * cell, y: y, width: CGFloat(sp.count) * cell, height: cell + 0.15)), with: .color(col)) }
                }

            case "deepseek":
                let whale = svg24("M 21.2 13.6 C 21.0 8.6 17.4 6.0 13.2 6.2 C 10.0 6.4 8.5 9.2 7.4 11.4 C 6.4 8.6 4.8 6.4 3.0 6.2 C 2.4 8.2 3.4 10.6 4.6 11.8 C 3.2 12.2 2.2 13.4 2.2 14.8 C 3.8 16.0 6.0 15.8 7.6 15.2 C 9.6 18.0 12.6 19.2 15.6 18.4 C 18.6 17.8 21.2 15.8 21.2 13.6 Z", in: size)
                ctx.fill(whale, with: .color(tint ?? Color(red: 0.302, green: 0.420, blue: 0.996)))
                ctx.fill(Path(ellipseIn: CGRect(x: 16.5 / 24 * w, y: 11.2 / 24 * h, width: 1.5 / 24 * w, height: 1.5 / 24 * h)), with: .color(.white.opacity(0.92)))

            case "zcode":
                let fill = tint ?? (palette.isDark ? Color(red: 0.365, green: 0.588, blue: 0.980) : Color(red: 0.184, green: 0.435, blue: 0.929))
                ctx.fill(svg24("M 4 4.2 L 20 4.2 L 20 7.6 L 9.6 16.4 L 20 16.4 L 20 19.8 L 4 19.8 L 4 16.4 L 14.4 7.6 L 4 7.6 Z", in: size), with: .color(fill))

            case "openrouter":
                let path = svg24("M 3 12 L 7.6 12 C 11.6 12 12.2 6.2 19.6 6.2 M 7.6 12 C 11.6 12 12.2 17.8 19.6 17.8 M 16.8 3.6 L 20.4 6.2 L 16.8 8.8 M 16.8 15.2 L 20.4 17.8 L 16.8 20.4", in: size)
                ctx.stroke(path, with: .color(ink88), style: stroke(2.0))

            case "copilot":
                var frame = svg24("M 5 10.6 C 5.8 4.2 18.2 4.2 19 10.6 M 12 10 L 12 14", in: size)
                frame.addRoundedRect(in: CGRect(x: 2.6 * s, y: 10.0 * s, width: 18.8 * s, height: 8.6 * s), cornerSize: CGSize(width: 4.3 * s, height: 4.3 * s))
                ctx.stroke(frame, with: .color(ink88), style: stroke(1.85, minW: 1.25))
                for x in [6.7, 15.4] { ctx.fill(Path(roundedRect: CGRect(x: x * s, y: 12.6 * s, width: 1.9 * s, height: 3.6 * s), cornerRadius: 0.95 * s), with: .color(ink88)) }

            case "cursor":
                let base = tint ?? palette.primaryInk
                let faces: [(String, Double)] = [
                    ("M 12 2.2 L 20.6 7.2 L 12 12.2 L 3.4 7.2 Z", palette.isDark ? 0.92 : 0.42),
                    ("M 3.4 7.2 L 12 12.2 L 12 21.8 L 3.4 16.8 Z", palette.isDark ? 0.42 : 0.72),
                    ("M 20.6 7.2 L 20.6 16.8 L 12 21.8 L 12 12.2 Z", palette.isDark ? 0.66 : 0.92)
                ]
                for (d, op) in faces { ctx.fill(svg24(d, in: size), with: .color(base.opacity(op))) }

            case "kimi", "kimi-code", "moonshot":
                let acc = key == "kimi-code" ? Color(red: 0.14, green: 0.72, blue: 0.62) : Color(red: 0.28, green: 0.52, blue: 0.96)
                ctx.fill(Path(roundedRect: CGRect(x: 4.2 / 24 * w, y: 4.0 / 24 * h, width: 3.4 / 24 * w, height: 16.0 / 24 * h), cornerRadius: 1.0), with: .color(ink92))
                ctx.fill(svg24("M 17.8 4 L 13.6 4 L 7.8 11.4 L 14.2 20 L 18.6 20 L 12.2 11.4 Z", in: size), with: .color(ink92))
                ctx.fill(Path(ellipseIn: CGRect(x: 17.4 / 24 * w, y: 3.4 / 24 * h, width: 3.2 / 24 * w, height: 3.2 / 24 * h)), with: .color(acc))

            case "zhipu":
                let cx = w * 0.5, cy = h * 0.5, c = tint ?? Color(red: 0.231, green: 0.400, blue: 0.961)
                ctx.fill(Path(ellipseIn: CGRect(x: cx - 2.1 * s, y: cy - 2.1 * s, width: 4.2 * s, height: 4.2 * s)), with: .color(c))
                for i in 0..<8 {
                    let rad = Double(i) * (.pi / 4.0)
                    let p1 = CGPoint(x: cx + cos(rad) * 5.4 * s, y: cy + sin(rad) * 5.4 * s)
                    ctx.fill(Path(ellipseIn: CGRect(x: p1.x - 1.3 * s, y: p1.y - 1.3 * s, width: 2.6 * s, height: 2.6 * s)), with: .color(c.opacity(0.88)))
                    if i % 2 == 0 {
                        let p2 = CGPoint(x: cx + cos(rad) * 8.9 * s, y: cy + sin(rad) * 8.9 * s)
                        ctx.fill(Path(ellipseIn: CGRect(x: p2.x - 1.15 * s, y: p2.y - 1.15 * s, width: 2.3 * s, height: 2.3 * s)), with: .color(c.opacity(0.62)))
                    }
                }

            case "zai":
                ctx.fill(svg24("M 5 4.5 L 20.6 4.5 L 19.2 8 L 10.6 16 L 19.4 16 L 18 19.5 L 3.4 19.5 L 4.8 16 L 13.4 8 L 3.8 8 Z", in: size), with: .color(ink92))

            case "minimax":
                let hs: [CGFloat] = [6.0, 12.5, 17.5, 11.0, 16.0, 9.0]
                let barW = 2.15 * s, gap = 1.15 * s, startX = (w - (CGFloat(hs.count) * barW + CGFloat(hs.count - 1) * gap)) * 0.5
                let grad = Gradient(colors: [Color(red: 0.910, green: 0.255, blue: 0.365), Color(red: 0.988, green: 0.431, blue: 0.290)])
                for (idx, bh) in hs.enumerated() {
                    let path = Path(roundedRect: CGRect(x: startX + CGFloat(idx) * (barW + gap), y: (h - bh * s) * 0.5, width: barW, height: bh * s), cornerRadius: barW * 0.5)
                    ctx.fill(path, with: tint.map { .color($0) } ?? .linearGradient(grad, startPoint: .zero, endPoint: CGPoint(x: w, y: h)))
                }

            case "volcengine":
                let lPeak = svg24("M 3 19.2 L 9.2 5.2 L 14 19.2 Z", in: size), rPeak = svg24("M 11.4 19.2 L 15.6 8.6 L 21 19.2 Z", in: size)
                if let tint {
                    ctx.fill(lPeak, with: .color(tint)); ctx.fill(rPeak, with: .color(tint.opacity(0.68)))
                } else {
                    ctx.fill(lPeak, with: .linearGradient(Gradient(colors: [Color(red: 0.086, green: 0.392, blue: 1), Color(red: 0.149, green: 0.725, blue: 1)]), startPoint: p(9, 5), endPoint: p(9, 19)))
                    ctx.fill(rPeak, with: .linearGradient(Gradient(colors: [Color(red: 0.196, green: 0.800, blue: 0.996), Color(red: 0.094, green: 0.451, blue: 0.961)]), startPoint: p(16, 8), endPoint: p(16, 19)))
                }

            case "tencent-cloud":
                let cloud = svg24("M 6.6 18.2 C 4.1 18.2 2.6 16.4 2.6 14 C 2.6 11.7 4.2 10 6.4 9.8 C 7 7 9.3 5.4 12.2 5.4 C 15.2 5.4 17.4 7.3 17.8 10 C 19.9 10.2 21.4 11.9 21.4 14.1 C 21.4 16.5 19.7 18.2 17.4 18.2 Z", in: size)
                let sh: GraphicsContext.Shading = tint.map { .color($0) } ?? .linearGradient(Gradient(colors: [Color(red: 0, green: 0.643, blue: 1), Color(red: 0, green: 0.431, blue: 1)]), startPoint: p(4, 6), endPoint: p(20, 18))
                ctx.stroke(cloud, with: sh, style: stroke(2.0, minW: 1.4))

            case "stepfun":
                ctx.stroke(Path(ellipseIn: CGRect(x: 3 * s, y: 3 * s, width: 18 * s, height: 18 * s)), with: .color(ink90), style: StrokeStyle(lineWidth: max(1.3, 1.8 * s)))
                for (x, y) in [(9.0, 14.2), (12.0, 11.4), (15.0, 8.6), (12.0, 15.0), (15.0, 12.2)] as [(CGFloat, CGFloat)] {
                    ctx.fill(Path(ellipseIn: CGRect(x: (x - 1.2) * s, y: (y - 1.2) * s, width: 2.4 * s, height: 2.4 * s)), with: .color(ink90))
                }

            case "siliconflow":
                let hex = svg24("M 12 2.5 L 20.2 7.25 L 20.2 16.75 L 12 21.5 L 3.8 16.75 L 3.8 7.25 Z", in: size)
                let sh: GraphicsContext.Shading = tint.map { .color($0) } ?? .linearGradient(Gradient(colors: [Color(red: 0.424, green: 0.361, blue: 0.906), Color(red: 0.310, green: 0.569, blue: 0.980)]), startPoint: p(4, 4), endPoint: p(20, 20))
                ctx.fill(hex, with: sh)
                ctx.fill(svg24("M 12 6.8 L 16.4 12 L 12 17.2 L 7.6 12 Z", in: size), with: .color(.white.opacity(0.88)))

            case "ollama-cloud":
                let head = svg24("M 7.2 9.8 L 7.2 4.2 Q 9.6 4.2 10.4 8.2 L 13.6 8.2 Q 14.4 4.2 16.8 4.2 L 16.8 9.8 C 19.2 10.8 19.6 13.4 19 15.2 C 18.2 18.4 15.4 20.2 12 20.2 C 8.6 20.2 5.8 18.4 5 15.2 C 4.4 13.4 4.8 10.8 7.2 9.8", in: size)
                ctx.stroke(head, with: .color(ink90), style: stroke(1.75, minW: 1.25))
                for x in [8.6, 13.6] { ctx.fill(Path(ellipseIn: CGRect(x: x * s, y: 12.5 * s, width: 1.8 * s, height: 1.8 * s)), with: .color(ink90)) }

            case "opencode-go":
                ctx.stroke(Path(roundedRect: CGRect(x: 3.5 * s, y: 3.5 * s, width: 17 * s, height: 17 * s), cornerRadius: 3.2 * s), with: .color(ink90), style: StrokeStyle(lineWidth: max(1.4, 2.2 * s)))
                ctx.fill(Path(roundedRect: CGRect(x: 8.5 * s, y: 8.5 * s, width: 7 * s, height: 7 * s), cornerRadius: 1.2 * s), with: .color(ink90.opacity(0.65)))

            case "cline":
                var frame = Path(roundedRect: CGRect(x: 3.5 * s, y: 6.5 * s, width: 17 * s, height: 12.5 * s), cornerRadius: 4 * s)
                frame.move(to: CGPoint(x: 12 * s, y: 6.5 * s)); frame.addLine(to: CGPoint(x: 12 * s, y: 3.5 * s))
                ctx.stroke(frame, with: .color(ink90), style: stroke(1.85))
                for x in [7.5, 14.1] { ctx.fill(Path(ellipseIn: CGRect(x: x * s, y: 11.2 * s, width: 2.4 * s, height: 2.8 * s)), with: .color(ink90)) }

            case "commandcode":
                ctx.stroke(svg24("M 4.5 7 L 10.8 12 L 4.5 17 M 12.5 16.5 L 19.5 16.5", in: size), with: .color(tint ?? Color(red: 0.145, green: 0.620, blue: 0.490)), style: stroke(2.2, minW: 1.4))

            case "aihubmix":
                let pts = [CGPoint(x: 12 * s, y: 4.6 * s), CGPoint(x: 5.2 * s, y: 17.8 * s), CGPoint(x: 18.8 * s, y: 17.8 * s)]
                var links = Path(); links.move(to: pts[0]); links.addLine(to: pts[1]); links.addLine(to: pts[2]); links.closeSubpath()
                ctx.stroke(links, with: .color((tint ?? Color(red: 0.388, green: 0.400, blue: 0.945)).opacity(0.65)), style: StrokeStyle(lineWidth: max(1.2, 1.8 * s)))
                let cols = [Color(red: 0.388, green: 0.400, blue: 0.945), Color(red: 0.078, green: 0.722, blue: 0.651), Color(red: 0.961, green: 0.620, blue: 0.043)]
                for (i, pt) in pts.enumerated() { ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 2.6 * s, y: pt.y - 2.6 * s, width: 5.2 * s, height: 5.2 * s)), with: .color(tint ?? cols[i])) }

            case "new-api":
                let c = tint ?? Color(red: 0.055, green: 0.647, blue: 0.914)
                var boxes = Path()
                for y in [5.0, 13.4] { boxes.addRoundedRect(in: CGRect(x: 3.5 * s, y: y * s, width: 17 * s, height: 5.6 * s), cornerSize: CGSize(width: 2.2 * s, height: 2.2 * s)) }
                ctx.stroke(boxes, with: .color(c), style: stroke(1.9))
                for y in [6.9, 15.3] { ctx.fill(Path(ellipseIn: CGRect(x: 6.4 * s, y: y * s, width: 1.8 * s, height: 1.8 * s)), with: .color(c)) }

            case "sub2api":
                let c = tint ?? Color(red: 0.063, green: 0.725, blue: 0.506), st = StrokeStyle(lineWidth: max(1.4, 2.0 * s), lineCap: .round)
                var arc = Path(); arc.addArc(center: CGPoint(x: 12 * s, y: 13.5 * s), radius: 7.8 * s, startAngle: .degrees(160), endAngle: .degrees(380), clockwise: false)
                ctx.stroke(arc, with: .color(c), style: st)
                var needle = Path(); needle.move(to: CGPoint(x: 12 * s, y: 13.5 * s)); needle.addLine(to: CGPoint(x: 16.5 * s, y: 8.6 * s))
                ctx.stroke(needle, with: .color(c), style: st)
                ctx.fill(Path(ellipseIn: CGRect(x: 10.4 * s, y: 11.9 * s, width: 3.2 * s, height: 3.2 * s)), with: .color(c))

            case "openai-billing":
                let c = tint ?? Color(red: 0.051, green: 0.580, blue: 0.533)
                var card = Path(roundedRect: CGRect(x: 3 * s, y: 5.5 * s, width: 18 * s, height: 13 * s), cornerRadius: 2.6 * s)
                card.move(to: CGPoint(x: 3 * s, y: 10 * s)); card.addLine(to: CGPoint(x: 21 * s, y: 10 * s))
                ctx.stroke(card, with: .color(c), style: stroke(1.9))
                ctx.fill(Path(roundedRect: CGRect(x: 6.2 * s, y: 13.2 * s, width: 5.2 * s, height: 2 * s), cornerRadius: 1 * s), with: .color(c))

            default: // custom HTTP `{}`
                let braces = svg24("M 9.2 4.5 Q 6.8 4.5 6.8 7.2 L 6.8 10.2 L 4.5 12 L 6.8 13.8 L 6.8 16.8 Q 6.8 19.5 9.2 19.5 M 14.8 4.5 Q 17.2 4.5 17.2 7.2 L 17.2 10.2 L 19.5 12 L 17.2 13.8 L 17.2 16.8 Q 17.2 19.5 14.8 19.5", in: size)
                ctx.stroke(braces, with: .color(tint ?? palette.accent), style: stroke(1.95))
            }
        }
    }
}

// MARK: - Unknown Provider Fallback (~/.config/magpie/icons/ + Monogram)

private struct UnknownProviderLogo: View {
    let slug: String
    let palette: TokenBarPalette
    let size: CGFloat

    var body: some View {
        if let nsImage = MagpieIconFallbackCache.shared.image(forSlug: slug) {
            Image(nsImage: nsImage).resizable().interpolation(.high).scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 3.5, style: .continuous).fill(palette.neutralPillBg)
                Text(slug.first.map { String($0).uppercased() } ?? "?")
                    .font(.system(size: max(8, size * 0.62), weight: .bold))
                    .foregroundStyle(palette.secondaryInk)
            }
        }
    }
}

private final class MagpieIconFallbackCache: @unchecked Sendable {
    static let shared = MagpieIconFallbackCache()
    private let lock = NSLock()
    private var slugToFile: [String: String]?
    private var loadedImages: [String: NSImage] = [:]
    private var missedSlugs: Set<String> = []

    func image(forSlug slug: String) -> NSImage? {
        guard !slug.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let cached = loadedImages[slug] { return cached }
        if missedSlugs.contains(slug) { return nil }
        guard let fileName = loadMappingLocked()[slug] else { missedSlugs.insert(slug); return nil }
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/magpie/icons/\(fileName)")
        guard let img = NSImage(contentsOf: url) else { missedSlugs.insert(slug); return nil }
        loadedImages[slug] = img
        return img
    }

    private func loadMappingLocked() -> [String: String] {
        if let existing = slugToFile { return existing }
        var map: [String: String] = [:]
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/magpie/quotas.json")
        if let data = try? Data(contentsOf: url), let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for (_, val) in root {
                guard let q = (val as? [String: Any])?["quota"] as? [String: Any],
                      let prov = (q["provider"] as? String)?.lowercased(),
                      let icon = q["icon"] as? String, icon.hasPrefix("file:") else { continue }
                let fn = String(icon.dropFirst(5))
                if !fn.isEmpty { map[prov] = fn }
            }
        }
        slugToFile = map
        return map
    }
}
