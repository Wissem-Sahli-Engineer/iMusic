import SwiftUI

/// Drawn artwork for genres, Liked Songs and Downloads: a rich colour blend,
/// one bold shape and clean type. Used as a square cover and as a wide tile.
struct CollectionCover: View {
    let title: String
    /// Used for collections that have no artwork of their own.
    let icon: String
    let fallback: LinearGradient
    var isTile = false
    /// Classic covers: black drawings on white, like the app icon.
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let classic = settings.classicCovers
            ZStack(alignment: isTile ? .bottomLeading : .topLeading) {
                if let art = CoverArt.named[title] {
                    if classic {
                        Rectangle().fill(.white)
                    } else {
                        MeshGradient(width: 3, height: 3, points: [
                            [0, 0], [0.5, 0], [1, 0],
                            [0, 0.45], [0.6, 0.4], [1, 0.55],
                            [0, 1], [0.45, 1], [1, 1],
                        ], colors: art.mesh)
                    }
                    Canvas { context, size in
                        art.draw(in: &context, size: size, isTile: isTile, classic: classic)
                    }
                } else {
                    if classic { Rectangle().fill(.white) } else { Rectangle().fill(fallback) }
                    Image(systemName: icon)
                        .font(.system(size: side * 0.36, weight: .semibold))
                        .foregroundStyle(classic ? Color.black : .white.opacity(0.9))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Text(title)
                    .font(.system(size: isTile ? 17 : side * 0.125, weight: .bold))
                    .foregroundStyle(classic ? Color.black : .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .shadow(color: .black.opacity(classic ? 0 : 0.25), radius: 3, y: 1)
                    .padding(isTile ? 12 : side * 0.08)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: isTile ? 12 : 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: isTile ? 12 : 14, style: .continuous)
                .strokeBorder(settings.classicCovers ? .black.opacity(0.12) : .white.opacity(0.12), lineWidth: 1)
        }
    }
}

/// The colours and shape of one cover.
struct CoverArt {
    enum Motif { case bubbles, shards, bars, arcs, record, keys, waves, strings, heart, arrow, note }

    let motif: Motif
    let light: Color
    let main: Color
    let deep: Color

    var mesh: [Color] {
        [main, main, light,
         deep, main, light,
         deep, deep, main]
    }

    static let named: [String: CoverArt] = [
        "Pop": CoverArt(motif: .bubbles, light: rgb(0xFF9A6B), main: rgb(0xFF3D7F), deep: rgb(0xB5179E)),
        "Rock": CoverArt(motif: .shards, light: rgb(0xFF7A3C), main: rgb(0xE0232E), deep: rgb(0x4A0614)),
        "Electronic": CoverArt(motif: .bars, light: rgb(0x3DF0E0), main: rgb(0x1579F2), deep: rgb(0x2A0E8F)),
        "Jazz": CoverArt(motif: .arcs, light: rgb(0xFFC24B), main: rgb(0xE8751A), deep: rgb(0x6B1D3A)),
        "Hip Hop": CoverArt(motif: .record, light: rgb(0xE07BFF), main: rgb(0x7B2FF0), deep: rgb(0x1E0B57)),
        "Classical": CoverArt(motif: .keys, light: rgb(0x8FB4FF), main: rgb(0x3F5BD9), deep: rgb(0x111C5C)),
        "Chill": CoverArt(motif: .waves, light: rgb(0xA6F0C0), main: rgb(0x1FB8A0), deep: rgb(0x0B4F6C)),
        "Acoustic": CoverArt(motif: .strings, light: rgb(0xFFD98A), main: rgb(0xD08A2E), deep: rgb(0x5A2C12)),
        "Liked Songs": CoverArt(motif: .heart, light: rgb(0xFF8FA3), main: rgb(0xFA2D55), deep: rgb(0x8E1066)),
        "My Music": CoverArt(motif: .note, light: rgb(0xFFC371), main: rgb(0xFF5F6D), deep: rgb(0x5B247A)),
        "Downloads": CoverArt(motif: .arrow, light: rgb(0x7FE3FF), main: rgb(0x1E96F0), deep: rgb(0x123C9C)),
    ]

    private static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// `classic` draws the same shape in black on white: shapes are solid ink, and the
    /// parts normally in the deep colour become white cut-outs.
    func draw(in context: inout GraphicsContext, size: CGSize, isTile: Bool, classic: Bool = false) {
        let light = classic ? Color.black : self.light
        let deep = classic ? Color.white : self.deep
        // The shape is laid out in a square: the lower right of a cover, the right of a tile.
        let s = isTile ? size.height * 1.15 : size.width
        let origin = isTile ? CGPoint(x: size.width - s * 0.95, y: -s * 0.12) : .zero
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: origin.x + x * s, y: origin.y + y * s) }
        func circle(_ x: Double, _ y: Double, _ r: Double) -> Path {
            let c = p(x, y)
            return Path(ellipseIn: CGRect(x: c.x - r * s, y: c.y - r * s, width: 2 * r * s, height: 2 * r * s))
        }
        func bar(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) -> Path {
            Path(roundedRect: CGRect(origin: p(x, y), size: CGSize(width: w * s, height: h * s)),
                 cornerRadius: r * s, style: .continuous)
        }
        /// Fades from white to a tint, so shapes look lit from above.
        func lit(_ top: Double, _ bottom: Double, tint: Color? = nil, from y0: Double = 0.3, to y1: Double = 1) -> GraphicsContext.Shading {
            // Flat ink, a little lighter for shapes that are faint in colour.
            if classic { return .color(.black.opacity(0.25 + 0.75 * max(top, bottom))) }
            return .linearGradient(Gradient(colors: [.white.opacity(top), (tint ?? .white).opacity(bottom)]),
                            startPoint: p(0.5, y0), endPoint: p(0.5, y1))
        }

        switch motif {
        case .bubbles:
            context.fill(circle(0.72, 0.74, 0.34), with: lit(0.85, 0.35, tint: light, from: 0.4))
            context.fill(circle(0.36, 0.68, 0.2), with: lit(0.5, 0.15, from: 0.48, to: 0.88))
            context.fill(circle(0.56, 0.42, 0.09), with: lit(0.75, 0.4, from: 0.33, to: 0.51))
        case .shards:
            for (i, x) in [0.2, 0.42, 0.64, 0.86].enumerated() {
                var shard = Path()
                shard.move(to: p(x + 0.26, 0.28 - Double(i) * 0.03))
                shard.addLine(to: p(x + 0.4, 0.28 - Double(i) * 0.03))
                shard.addLine(to: p(x + 0.02, 1.1))
                shard.addLine(to: p(x - 0.16, 1.1))
                shard.closeSubpath()
                context.fill(shard, with: lit(0.25 + Double(i) * 0.2, 0.1, tint: light))
            }
        case .bars:
            for (i, h) in [0.22, 0.4, 0.58, 0.34, 0.5, 0.26].enumerated() {
                context.fill(bar(0.1 + Double(i) * 0.14, 0.62 - h / 2, 0.09, h, 0.045), with: lit(0.95, 0.45, tint: light))
            }
        case .arcs:
            for (i, r) in [0.68, 0.51, 0.34, 0.17].enumerated() {
                context.fill(circle(1, 1, r), with: i.isMultiple(of: 2) ? lit(0.8, 0.45, tint: light) : .color(deep.opacity(0.75)))
            }
        case .record:
            context.fill(circle(0.66, 0.7, 0.4), with: .color(.black.opacity(classic ? 1 : 0.55)))
            for r in [0.36, 0.31, 0.26, 0.21] {
                context.stroke(circle(0.66, 0.7, r), with: classic ? .color(.white.opacity(0.35)) : lit(0.35, 0.08),
                               lineWidth: max(1, s * 0.006))
            }
            context.fill(circle(0.66, 0.7, 0.15), with: classic ? .color(.white) : lit(0.95, 0.9, tint: light, from: 0.55, to: 0.85))
            context.fill(circle(0.66, 0.7, 0.025), with: .color(classic ? .black : deep))
        case .keys:
            for i in 0..<5 {
                context.fill(bar(0.1 + Double(i) * 0.18, 0.36, 0.17, 0.9, 0.025), with: lit(0.95, 0.6, tint: light))
            }
            for i in [0, 1, 3] {
                context.fill(bar(0.22 + Double(i) * 0.18, 0.36, 0.11, 0.36, 0.02), with: .color(deep))
            }
        case .waves:
            context.fill(circle(0.7, 0.42, 0.15), with: lit(0.95, 0.6, from: 0.27, to: 0.57))
            for i in 0..<3 {
                // Waves run the full width, and sit higher on a tile so its title is on the dark one.
                let y = p(0, isTile ? 0.5 + Double(i) * 0.09 : 0.56 + Double(i) * 0.15).y
                let lift = (i.isMultiple(of: 2) ? 0.13 : -0.13) * s
                let w = size.width
                var wave = Path()
                wave.move(to: CGPoint(x: 0, y: y))
                wave.addCurve(to: CGPoint(x: w, y: y), control1: CGPoint(x: w * 0.33, y: y - lift),
                              control2: CGPoint(x: w * 0.67, y: y + lift))
                wave.addLine(to: CGPoint(x: w, y: size.height))
                wave.addLine(to: CGPoint(x: 0, y: size.height))
                wave.closeSubpath()
                let fill = i == 2 ? (classic ? Color.black : deep) : light
                context.fill(wave, with: .color(fill.opacity(i == 2 ? 0.85 : 0.35 + Double(i) * 0.15)))
            }
        case .strings:
            context.fill(circle(0.62, 0.68, 0.36), with: lit(0.55, 0.25, tint: light))
            context.fill(circle(0.62, 0.68, 0.27), with: .color(deep.opacity(0.95)))
            for i in 0..<5 {
                let x = 0.5 + Double(i) * 0.06
                var string = Path()
                string.move(to: p(x, isTile ? 0 : 0.27))
                string.addLine(to: p(x, 1.1))
                context.stroke(string, with: isTile ? .color((classic ? Color.black : .white).opacity(0.85)) : lit(0, 0.9, from: 0.27, to: 0.42), lineWidth: max(1, s * 0.008))
            }
        case .heart, .note:
            var symbol = context.resolve(Image(systemName: motif == .heart ? "heart.fill" : "music.note"))
            symbol.shading = lit(1, 0.55, tint: light, from: 0.35, to: 0.95)
            let height = 0.5 * s
            let width = height * symbol.size.width / max(symbol.size.height, 1)
            let c = p(0.6, 0.63)
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: .black.opacity(0.25), radius: s * 0.04, y: s * 0.02))
                layer.draw(symbol, in: CGRect(x: c.x - width / 2, y: c.y - height / 2, width: width, height: height))
            }
        case .arrow:
            var arrow = Path()
            arrow.move(to: p(0.6, 0.4))
            arrow.addLine(to: p(0.6, 0.84))
            arrow.move(to: p(0.41, 0.66))
            arrow.addLine(to: p(0.6, 0.85))
            arrow.addLine(to: p(0.79, 0.66))
            let solid = arrow.strokedPath(StrokeStyle(lineWidth: 0.095 * s, lineCap: .round, lineJoin: .round))
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: .black.opacity(0.25), radius: s * 0.04, y: s * 0.02))
                layer.fill(solid, with: lit(1, 0.7, tint: light, from: 0.35, to: 0.95))
            }
        }
    }
}
