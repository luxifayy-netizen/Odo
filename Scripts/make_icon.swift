// INPUT: Output directory path for .iconset generation (CommandLine.arguments[1]).
// OUTPUT: Multi-resolution macOS continuous-squircle AppIcon PNG set (16x16 through 512x512@2x) modeled on CrommaCode.app & Stocker.app tactile ceramic-white hardware craft, ready for `iconutil -c icns`.
// POS: Build-time high-precision vector app icon renderer in Scripts/make_icon.swift.

import AppKit
import CoreGraphics
import Foundation

/// Builds a true Apple HIG continuous squircle (G2 superellipse approximation) inside `rect`.
func makeSquirclePath(in rect: CGRect, cornerRatio: CGFloat = 0.228) -> CGPath {
    let w = rect.width
    let h = rect.height
    let x = rect.minX
    let y = rect.minY
    let r = min(w, h) * cornerRatio
    // Continuous-corner Bézier handle extension (matches Apple macOS squircle curvature)
    let k: CGFloat = 1.528665
    let c1: CGFloat = 1.088493
    let c2: CGFloat = 0.868407
    let c3: CGFloat = 0.631494
    let c4: CGFloat = 0.372824
    let c5: CGFloat = 0.169060
    let c6: CGFloat = 0.074911

    let ext = min(r * k, min(w, h) * 0.49)
    let scale = ext / (r * k)
    let u = r * scale

    let p = CGMutablePath()
    // Start top-left straight edge (CoreGraphics Y-up)
    p.move(to: CGPoint(x: x + ext, y: y + h))
    // Top edge -> top-right corner
    p.addLine(to: CGPoint(x: x + w - ext, y: y + h))
    p.addCurve(
        to: CGPoint(x: x + w - u * c3, y: y + h - u * c6),
        control1: CGPoint(x: x + w - u * c1, y: y + h),
        control2: CGPoint(x: x + w - u * c2, y: y + h)
    )
    p.addCurve(
        to: CGPoint(x: x + w - u * c6, y: y + h - u * c3),
        control1: CGPoint(x: x + w - u * c4, y: y + h - u * c5),
        control2: CGPoint(x: x + w - u * c5, y: y + h - u * c4)
    )
    p.addCurve(
        to: CGPoint(x: x + w, y: y + h - ext),
        control1: CGPoint(x: x + w, y: y + h - u * c2),
        control2: CGPoint(x: x + w, y: y + h - u * c1)
    )
    // Right edge -> bottom-right corner
    p.addLine(to: CGPoint(x: x + w, y: y + ext))
    p.addCurve(
        to: CGPoint(x: x + w - u * c6, y: y + u * c3),
        control1: CGPoint(x: x + w, y: y + u * c1),
        control2: CGPoint(x: x + w, y: y + u * c2)
    )
    p.addCurve(
        to: CGPoint(x: x + w - u * c3, y: y + u * c6),
        control1: CGPoint(x: x + w - u * c5, y: y + u * c4),
        control2: CGPoint(x: x + w - u * c4, y: y + u * c5)
    )
    p.addCurve(
        to: CGPoint(x: x + w - ext, y: y),
        control1: CGPoint(x: x + w - u * c2, y: y),
        control2: CGPoint(x: x + w - u * c1, y: y)
    )
    // Bottom edge -> bottom-left corner
    p.addLine(to: CGPoint(x: x + ext, y: y))
    p.addCurve(
        to: CGPoint(x: x + u * c3, y: y + u * c6),
        control1: CGPoint(x: x + u * c1, y: y),
        control2: CGPoint(x: x + u * c2, y: y)
    )
    p.addCurve(
        to: CGPoint(x: x + u * c6, y: y + u * c3),
        control1: CGPoint(x: x + u * c4, y: y + u * c5),
        control2: CGPoint(x: x + u * c5, y: y + u * c4)
    )
    p.addCurve(
        to: CGPoint(x: x, y: y + ext),
        control1: CGPoint(x: x, y: y + u * c2),
        control2: CGPoint(x: x, y: y + u * c1)
    )
    // Left edge -> top-left corner
    p.addLine(to: CGPoint(x: x, y: y + h - ext))
    p.addCurve(
        to: CGPoint(x: x + u * c6, y: y + h - u * c3),
        control1: CGPoint(x: x, y: y + h - u * c1),
        control2: CGPoint(x: x, y: y + h - u * c2)
    )
    p.addCurve(
        to: CGPoint(x: x + u * c3, y: y + h - u * c6),
        control1: CGPoint(x: x + u * c5, y: y + h - u * c4),
        control2: CGPoint(x: x + u * c4, y: y + h - u * c5)
    )
    p.addCurve(
        to: CGPoint(x: x + ext, y: y + h),
        control1: CGPoint(x: x + u * c2, y: y + h),
        control2: CGPoint(x: x + u * c1, y: y + h)
    )
    p.closeSubpath()
    return p
}

func makeCGColor(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, a])!
}

/// Draws a CNC-milled recessed pill cutout with inner top shadow and crisp bottom specular lip (CrommaCode material craft).
func drawDebossedCapsule(
    in ctx: CGContext,
    rect: CGRect,
    topColor: CGColor,
    bottomColor: CGColor,
    shadowAlpha: CGFloat,
    lipAlpha: CGFloat,
    unit: CGFloat
) {
    let radius = min(rect.width, rect.height) * 0.5
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!

    // 1. Subtle lower-edge white lip highlight (only when carving directly into white ceramic)
    if lipAlpha > 0.001 {
        ctx.saveGState()
        let lipRect = rect.offsetBy(dx: 0, dy: -max(0.6, unit * 0.0045))
        let lipPath = CGPath(roundedRect: lipRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.addPath(lipPath)
        ctx.setFillColor(makeCGColor(1.0, 1.0, 1.0, lipAlpha))
        ctx.fillPath()
        ctx.restoreGState()
    }

    // 2. Main fill gradient (darker inside upper pocket, slightly lighter lower floor)
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let grad = CGGradient(colorsSpace: cs, colors: [topColor, bottomColor] as CFArray, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: rect.midX, y: rect.maxY),
        end: CGPoint(x: rect.midX, y: rect.minY),
        options: []
    )

    // 3. True inner shadow cast from top rim down into the milled pocket
    let outerBounds = rect.insetBy(dx: -unit * 0.08, dy: -unit * 0.08)
    let inverse = CGMutablePath()
    inverse.addRect(outerBounds)
    inverse.addPath(path)
    ctx.setShadow(
        offset: CGSize(width: 0, height: -max(1.0, unit * 0.012)),
        blur: max(1.2, unit * 0.019),
        color: makeCGColor(0.0, 0.0, 0.0, shadowAlpha)
    )
    ctx.addPath(inverse)
    ctx.setFillColor(makeCGColor(0.0, 0.0, 0.0, 1.0))
    ctx.fillPath(using: .evenOdd)
    ctx.restoreGState()
}

func renderIcon(px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    guard let ctx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else {
        fatalError("Failed to create CGContext")
    }

    let s = CGFloat(px)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // Apple HIG macOS icon grid: ~81% body centered with soft downward drop shadow (matches CrommaCode & Stocker)
    let margin = s * 0.096
    let bodyW = s - margin * 2
    let lipDepth = s * 0.026

    // Lower 3D extruded ceramic/stone skirt (CrommaCode + Stocker keycap thickness)
    let baseRect = CGRect(x: margin, y: margin - lipDepth * 0.35, width: bodyW, height: bodyW)
    let faceRect = CGRect(x: margin, y: margin + lipDepth * 0.65, width: bodyW, height: bodyW - lipDepth * 0.16)
    let basePath = makeSquirclePath(in: baseRect, cornerRatio: 0.234)
    let facePath = makeSquirclePath(in: faceRect, cornerRatio: 0.234)

    // 1. Soft ambient drop shadow beneath the hardware tile
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.022),
        blur: s * 0.044,
        color: makeCGColor(0.0, 0.0, 0.0, 0.24)
    )
    ctx.addPath(basePath)
    ctx.setFillColor(makeCGColor(0.49, 0.49, 0.51, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Sculpted 3D lower aluminum/stone rim gradient (visible along bottom & lower corners)
    ctx.saveGState()
    ctx.addPath(basePath)
    ctx.clip()
    let rimGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            makeCGColor(0.68, 0.68, 0.70, 1.0),
            makeCGColor(0.55, 0.55, 0.57, 1.0),
            makeCGColor(0.47, 0.47, 0.49, 1.0)
        ] as CFArray,
        locations: [0.0, 0.68, 1.0]
    )!
    ctx.drawLinearGradient(
        rimGrad,
        start: CGPoint(x: baseRect.midX, y: baseRect.maxY),
        end: CGPoint(x: baseRect.midX, y: baseRect.minY),
        options: []
    )
    ctx.restoreGState()

    // 3. Tactile satin white-ceramic top face (CrommaCode + Stocker luminous white surface)
    ctx.saveGState()
    ctx.addPath(facePath)
    ctx.clip()
    let faceGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            makeCGColor(0.996, 0.996, 0.998, 1.0), // Luminous pure white top
            makeCGColor(0.968, 0.968, 0.973, 1.0), // Subtle satin porcelain mid
            makeCGColor(0.922, 0.922, 0.930, 1.0)  // Soft cool-stone bottom
        ] as CFArray,
        locations: [0.0, 0.58, 1.0]
    )!
    ctx.drawLinearGradient(
        faceGrad,
        start: CGPoint(x: faceRect.midX, y: faceRect.maxY),
        end: CGPoint(x: faceRect.midX, y: faceRect.minY),
        options: []
    )

    // Subtle top specular sheen across upper dome
    let sheenGrad = CGGradient(
        colorsSpace: cs,
        colors: [makeCGColor(1.0, 1.0, 1.0, 0.62), makeCGColor(1.0, 1.0, 1.0, 0.0)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        sheenGrad,
        startCenter: CGPoint(x: faceRect.midX, y: faceRect.maxY + faceRect.height * 0.08),
        startRadius: 0,
        endCenter: CGPoint(x: faceRect.midX, y: faceRect.maxY - faceRect.height * 0.16),
        endRadius: faceRect.width * 0.66,
        options: []
    )
    ctx.restoreGState()

    // 4. Crisp machined inner bevel rim + hairline outer contour (ensures razor-sharp edge on Light & Dark backgrounds)
    ctx.saveGState()
    let innerBevelRect = faceRect.insetBy(dx: max(0.8, s * 0.011), dy: max(0.8, s * 0.011))
    let innerBevelPath = makeSquirclePath(in: innerBevelRect, cornerRatio: 0.234)
    ctx.addPath(innerBevelPath)
    ctx.setStrokeColor(makeCGColor(1.0, 1.0, 1.0, 0.88))
    ctx.setLineWidth(max(0.8, s * 0.011))
    ctx.strokePath()

    ctx.addPath(facePath)
    ctx.setStrokeColor(makeCGColor(0.62, 0.62, 0.65, 0.42))
    ctx.setLineWidth(max(0.6, s * 0.0045))
    ctx.strokePath()
    ctx.restoreGState()

    // 5. Center Emblem: Precision Braun/CrommaCode/Stocker 3-Channel Recessed Token Meter
    // Three generous rounded channels milled into the ceramic face:
    // - Subtle recessed stone track wells
    // - Deep CNC-debossed graphite-charcoal quota pills (rhythmic 78% / 48% / 90%)
    // - Milled circular pace/token pip in the middle open channel (unmistakable at 32px..1024px)
    let trackW = faceRect.width * 0.605
    let trackH = faceRect.height * 0.128
    let rowPitch = faceRect.height * 0.194
    let trackLeft = faceRect.midX - trackW * 0.5
    let centerY = faceRect.midY + faceRect.height * 0.008

    let rows: [(offset: CGFloat, fillFrac: CGFloat, showEndPip: Bool)] = [
        (+rowPitch, 0.76, false),  // Top quota channel
        (0.0,       0.46, true),   // Middle quota channel + flush milled token/pace pip
        (-rowPitch, 0.88, false)   // Bottom quota channel
    ]

    for row in rows {
        let trackRect = CGRect(
            x: trackLeft,
            y: centerY + row.offset - trackH * 0.5,
            width: trackW,
            height: trackH
        )

        // Recessed stone channel well milled into white ceramic (with crisp white bottom lip)
        drawDebossedCapsule(
            in: ctx,
            rect: trackRect,
            topColor: makeCGColor(0.848, 0.852, 0.866, 1.0),
            bottomColor: makeCGColor(0.896, 0.900, 0.912, 1.0),
            shadowAlpha: 0.16,
            lipAlpha: 0.92,
            unit: s
        )

        // Clip dark metering pill & pip cleanly inside the track channel (zero halo bleed!)
        ctx.saveGState()
        let trackClip = CGPath(roundedRect: trackRect, cornerWidth: trackH * 0.5, cornerHeight: trackH * 0.5, transform: nil)
        ctx.addPath(trackClip)
        ctx.clip()

        let fillW = max(trackH, trackW * row.fillFrac)
        let fillRect = CGRect(x: trackRect.minX, y: trackRect.minY, width: fillW, height: trackH)
        drawDebossedCapsule(
            in: ctx,
            rect: fillRect,
            topColor: makeCGColor(0.188, 0.196, 0.216, 1.0),
            bottomColor: makeCGColor(0.294, 0.306, 0.333, 1.0),
            shadowAlpha: 0.44,
            lipAlpha: 0.0,
            unit: s
        )

        // Flush circular milled token/pace dot at the right end of the middle channel
        if row.showEndPip {
            let pipRect = CGRect(
                x: trackRect.maxX - trackH,
                y: trackRect.minY,
                width: trackH,
                height: trackH
            )
            drawDebossedCapsule(
                in: ctx,
                rect: pipRect,
                topColor: makeCGColor(0.220, 0.228, 0.250, 1.0),
                bottomColor: makeCGColor(0.326, 0.338, 0.368, 1.0),
                shadowAlpha: 0.42,
                lipAlpha: 0.0,
                unit: s
            )
        }
        ctx.restoreGState()
    }

    return rep
}

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "dist/AppIcon.iconset"
try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let filename = (scale == 1) ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let png = renderIcon(px: base * scale).representation(using: .png, properties: [:])!
        try png.write(to: URL(fileURLWithPath: "\(outDir)/\(filename)"))
    }
}
