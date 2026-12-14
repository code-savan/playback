import SwiftUI
import AppKit

let amber = Color(red: 1.0, green: 0.60, blue: 0.26)
let ember = Color(red: 1.0, green: 0.38, blue: 0.18)

struct Tile<C: View>: View {
    let content: C
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.11), Color(white: 0.02)], startPoint: .top, endPoint: .bottom))
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom), lineWidth: 2)
            content
        }
        .frame(width: 824, height: 824)
        .clipShape(RoundedRectangle(cornerRadius: 185, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: 22, y: 12)
        .frame(width: 1024, height: 1024)
    }
}

// The Playback icon: one luminous wave on black.
struct Wave: Shape {
    var phase: CGFloat; var amp: CGFloat; var freq: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path()
        for i in 0...200 {
            let t = CGFloat(i) / 200
            let env = sin(t * .pi)            // fades at both ends
            let y = r.midY + sin(t * .pi * 2 * freq + phase) * amp * env
            let pt = CGPoint(x: r.minX + t * r.width, y: y)
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        return p
    }
}
struct WaveIcon: View {
    /// Tiny sizes (16/32 px) drop the faint strands and thicken the main line so it still reads.
    var small = false
    var body: some View {
        Tile(content: ZStack {
            ForEach(0..<(small ? 1 : 6), id: \.self) { i in
                Wave(phase: CGFloat(i) * 0.55, amp: 150 - CGFloat(i) * 16, freq: 1.5)
                    .stroke(LinearGradient(colors: [ember.opacity(0.0), amber, .white, amber, ember.opacity(0.0)], startPoint: .leading, endPoint: .trailing),
                            style: StrokeStyle(lineWidth: i == 0 ? (small ? 44 : 14) : 4, lineCap: .round))
                    .opacity(i == 0 ? 1 : 0.5 - Double(i) * 0.06)
                    .frame(width: 640, height: 500)
            }
            Wave(phase: 0, amp: 150, freq: 1.5)
                .stroke(amber, style: StrokeStyle(lineWidth: small ? 60 : 30, lineCap: .round))
                .frame(width: 640, height: 500).blur(radius: 28).opacity(0.7)
        })
    }
}

/// Usage: swift scripts/make-icon.swift <out.iconset>
MainActor.assumeIsolated {
    let dir = CommandLine.arguments[1]
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for (pt, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
        let px = pt * scale
        let r = ImageRenderer(content: WaveIcon(small: px <= 32).environment(\.colorScheme, .dark))
        r.scale = CGFloat(px) / 1024
        guard let img = r.cgImage else { print("fail", px); continue }
        let name = "icon_\(pt)x\(pt)" + (scale == 2 ? "@2x" : "") + ".png"
        try! NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir + "/" + name))
    }
}
