import SwiftUI

// The drawings behind and beside the focus mode timer. Each takes the share of the phase still left
// (1 at the start, 0 when time is up) and draws in its own fixed coordinate space, scaled to fit.

struct FocusRGB: Equatable {
    var red: Double, green: Double, blue: Double

    init(_ hex: String) {
        var value: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)).scanHexInt64(&value)
        red = Double((value >> 16) & 0xFF) / 255
        green = Double((value >> 8) & 0xFF) / 255
        blue = Double(value & 0xFF) / 255
    }

    init(red: Double, green: Double, blue: Double) { self.red = red; self.green = green; self.blue = blue }

    func mixed(with other: FocusRGB, _ amount: Double) -> FocusRGB {
        let t = min(max(amount, 0), 1)
        return FocusRGB(red: red + (other.red - red) * t, green: green + (other.green - green) * t,
                        blue: blue + (other.blue - blue) * t)
    }

    var color: Color { Color(red: red, green: green, blue: blue) }
}

/// Colors for one style in one appearance.
struct FocusPalette {
    var background: Color
    var text: Color
    var muted: Color
    var button: Color
    var card: Color
    var sheet: Color
    var sheetText: Color
    var sheetMuted: Color
    var sand = Color(hex: "#e2b468")
    var wood = Color(hex: "#6b4a2e")
    var glass = Color.white.opacity(0.05)
    var glassLine = Color.white.opacity(0.35)
    var wax = Color(hex: "#efe5d4")
    var waxShade = Color(hex: "#b9aa92")
    /// Text on a filled primary button, which uses `text` as its fill.
    var onText: Color = .black

    static func make(_ style: FocusModeStyle, dark: Bool) -> FocusPalette {
        var palette = dark
            ? FocusPalette(background: Color(hex: "#0c0d10"), text: Color(hex: "#f4f4f6"), muted: Color(hex: "#9a9ca6"),
                           button: .white.opacity(0.12), card: Color(hex: "#1c1d22"), sheet: Color(hex: "#222328").opacity(0.95),
                           sheetText: Color(hex: "#f4f4f6"), sheetMuted: Color(hex: "#9a9ca6"))
            : FocusPalette(background: Color(hex: "#f5f5f7"), text: Color(hex: "#1d1d1f"), muted: Color(hex: "#6e6e76"),
                           button: .black.opacity(0.07), card: .white, sheet: Color.white.opacity(0.95),
                           sheetText: Color(hex: "#1d1d1f"), sheetMuted: Color(hex: "#6e6e76"), onText: .white)
        switch style {
        case .flip: palette.background = Color(hex: dark ? "#060709" : "#e4e5e9")
        case .hourglass:
            palette.background = Color(hex: dark ? "#0f0d0b" : "#f3efe8")
            if !dark {
                palette.sand = Color(hex: "#cf9442"); palette.wood = Color(hex: "#8a6240")
                palette.glass = .white.opacity(0.55); palette.glassLine = Color(hex: "#3c2d1e").opacity(0.35)
            }
        case .tide:
            // The small text sits over water as the session goes on, so it stays readable on both.
            palette.background = Color(hex: dark ? "#040b15" : "#f1f7fc")
            palette.muted = dark ? .white.opacity(0.78) : Color(hex: "#2b4760")
        case .sunset:
            palette.text = .white; palette.muted = .white.opacity(0.85); palette.button = .white.opacity(0.2); palette.onText = .black
        case .candle:
            palette.background = Color(hex: dark ? "#0b0908" : "#f2ece4")
            if dark { palette.muted = Color(hex: "#a8998a") }
            else { palette.wax = Color(hex: "#fffaf1"); palette.waxShade = Color(hex: "#d8c9b2") }
        case .minutes: if dark { palette.background = Color(hex: "#0b0c10") }
        case .words: palette.background = Color(hex: dark ? "#0e0e10" : "#f7f6f2")
        }
        return palette
    }

    /// The timer's state colors, the same meaning as the pill's: list color while focusing,
    /// orange while paused, green on a break, red when a phase ends.
    static func accent(_ kind: FocusModeReading.Kind, dark: Bool, listAccent: Color?) -> Color {
        switch kind {
        case .work: return listAccent ?? Color(hex: dark ? "#5b9bff" : "#2f7cf6")
        case .paused: return Color(hex: dark ? "#ffb340" : "#c26a00")
        case .rest: return Color(hex: dark ? "#30d158" : "#1d9a43")
        case .alert: return Color(hex: dark ? "#ff6b6b" : "#c23b38")
        }
    }
}

// MARK: Flip

/// A split-flap card: when the digit changes, the top leaf falls and the new bottom leaf lands.
struct FlipCard: View {
    let digit: String
    let width: CGFloat
    let height: CGFloat
    let card: Color
    let text: Color
    let hinge: Color
    let animate: Bool
    @State private var current: String
    @State private var previous: String
    @State private var topAngle: Double = 0
    @State private var bottomAngle: Double = 90
    @State private var generation = 0

    init(digit: String, width: CGFloat, height: CGFloat, card: Color, text: Color, hinge: Color, animate: Bool) {
        self.digit = digit; self.width = width; self.height = height
        self.card = card; self.text = text; self.hinge = hinge; self.animate = animate
        _current = State(initialValue: digit)
        _previous = State(initialValue: digit)
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) { half(current, top: true); half(previous, top: false) }
            VStack(spacing: 0) {
                half(previous, top: true)
                    .brightness(-0.3 * min(1, abs(topAngle) / 90))
                    .rotation3DEffect(.degrees(topAngle), axis: (x: 1, y: 0, z: 0), anchor: .bottom, perspective: 0.35)
                half(current, top: false)
                    .brightness(-0.3 * min(1, bottomAngle / 90))
                    .rotation3DEffect(.degrees(bottomAngle), axis: (x: 1, y: 0, z: 0), anchor: .top, perspective: 0.35)
                    .opacity(bottomAngle > 89 ? 0 : 1)
            }
            Rectangle().fill(hinge).frame(height: max(2, height * 0.014))
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: width * 0.12, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: height * 0.06, y: height * 0.04)
        .onChange(of: digit) { flip(to: $0) }
        .accessibilityHidden(true)
    }

    private func half(_ value: String, top: Bool) -> some View {
        Text(value)
            .font(.system(size: height * 0.84, weight: .semibold))
            .monospacedDigit()
            .foregroundColor(text)
            .frame(width: width, height: height)
            .background(card)
            .frame(width: width, height: height / 2, alignment: top ? .top : .bottom)
            .clipped()
    }

    private func flip(to value: String) {
        var still = Transaction()
        still.disablesAnimations = true
        guard animate else {
            withTransaction(still) { previous = value; current = value; topAngle = 0; bottomAngle = 90 }
            return
        }
        generation += 1
        let flipID = generation
        withTransaction(still) { previous = current; current = value; topAngle = 0; bottomAngle = 90 }
        withAnimation(.easeIn(duration: 0.25)) { topAngle = -90 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard flipID == generation else { return }
            withAnimation(.easeOut(duration: 0.25)) { bottomAngle = 0 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
            guard flipID == generation else { return }
            withTransaction(still) { previous = current; topAngle = 0; bottomAngle = 90 }
        }
    }
}

struct FlipClock: View {
    let text: String
    let cardHeight: CGFloat
    let palette: FocusPalette
    let animate: Bool

    var body: some View {
        HStack(spacing: cardHeight * 0.045) {
            ForEach(Array(text.enumerated()), id: \.offset) { _, character in
                if character == ":" {
                    Text(":").font(.system(size: cardHeight * 0.57, weight: .semibold))
                        .foregroundColor(palette.text.opacity(0.35))
                        .padding(.horizontal, cardHeight * 0.02)
                } else {
                    FlipCard(digit: String(character), width: cardHeight * 0.66, height: cardHeight,
                             card: palette.card, text: palette.text, hinge: palette.background, animate: animate)
                }
            }
        }
    }
}

// MARK: Hourglass

struct HourglassFigure: View {
    let remaining: Double
    let flowing: Bool
    let palette: FocusPalette
    let animate: Bool

    static let glass: Path = {
        var path = Path()
        path.move(to: CGPoint(x: 38, y: 16))
        path.addCurve(to: CGPoint(x: 106, y: 170), control1: CGPoint(x: 38, y: 100), control2: CGPoint(x: 100, y: 140))
        path.addCurve(to: CGPoint(x: 38, y: 324), control1: CGPoint(x: 100, y: 200), control2: CGPoint(x: 38, y: 240))
        path.addLine(to: CGPoint(x: 182, y: 324))
        path.addCurve(to: CGPoint(x: 114, y: 170), control1: CGPoint(x: 182, y: 240), control2: CGPoint(x: 120, y: 200))
        path.addCurve(to: CGPoint(x: 182, y: 16), control1: CGPoint(x: 120, y: 140), control2: CGPoint(x: 182, y: 100))
        path.closeSubpath()
        return path
    }()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !(animate && flowing))) { context in
            Canvas { ctx, size in
                let k = min(size.width / 220, size.height / 340)
                ctx.translateBy(x: (size.width - 220 * k) / 2, y: (size.height - 340 * k) / 2)
                ctx.scaleBy(x: k, y: k)
                let r = min(max(remaining, 0), 1)
                var sand = ctx
                sand.clip(to: Self.glass)
                let topY = 170 - r * 118
                sand.fill(Path(CGRect(x: 0, y: topY, width: 220, height: max(0, 170 - topY))), with: .color(palette.sand))
                let h = (1 - r) * 112
                var pile = Path()
                pile.move(to: CGPoint(x: 30, y: 324))
                pile.addLine(to: CGPoint(x: 190, y: 324))
                pile.addLine(to: CGPoint(x: 190, y: 324 - h * 0.5))
                pile.addQuadCurve(to: CGPoint(x: 30, y: 324 - h * 0.5), control: CGPoint(x: 110, y: 324 - h * 1.35))
                pile.closeSubpath()
                sand.fill(pile, with: .color(palette.sand))
                if flowing, r > 0, r < 1 {
                    var stream = Path()
                    stream.move(to: CGPoint(x: 110, y: 166))
                    stream.addLine(to: CGPoint(x: 110, y: 324 - h * 0.93))
                    let phase = CGFloat(context.date.timeIntervalSinceReferenceDate * 28).truncatingRemainder(dividingBy: 10)
                    sand.stroke(stream, with: .color(palette.sand), style: StrokeStyle(lineWidth: 3, dash: [4, 6], dashPhase: -phase))
                }
                ctx.fill(Self.glass, with: .color(palette.glass))
                ctx.stroke(Self.glass, with: .color(palette.glassLine), lineWidth: 3)
                var shine = Path()
                shine.move(to: CGPoint(x: 52, y: 30))
                shine.addCurve(to: CGPoint(x: 100, y: 150), control1: CGPoint(x: 54, y: 90), control2: CGPoint(x: 92, y: 128))
                ctx.stroke(shine, with: .color(.white.opacity(0.18)), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                for rect in [CGRect(x: 25, y: 14, width: 8, height: 312), CGRect(x: 187, y: 14, width: 8, height: 312)] {
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(palette.wood))
                }
                for rect in [CGRect(x: 12, y: 2, width: 196, height: 16), CGRect(x: 12, y: 322, width: 196, height: 16)] {
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 6), with: .color(palette.wood))
                }
            }
        }
        .aspectRatio(220 / 340, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

// MARK: Candle

struct CandleFigure: View {
    enum Flame { case lit, low, out }
    let remaining: Double
    let flame: Flame
    let palette: FocusPalette
    let animate: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !animate || flame == .low)) { context in
            Canvas { ctx, size in
                let k = min(size.width / 220, size.height / 380)
                ctx.translateBy(x: (size.width - 220 * k) / 2, y: (size.height - 380 * k) / 2)
                ctx.scaleBy(x: k, y: k)
                let t = animate ? context.date.timeIntervalSinceReferenceDate : 0
                let height = 26 + min(max(remaining, 0), 1) * 250, top = 352 - height
                if flame != .out {
                    let glow = flame == .low ? 0.35 : 0.85 + 0.15 * sin(t * 2.6)
                    ctx.fill(Path(ellipseIn: CGRect(x: -10, y: top - 170, width: 240, height: 240)),
                             with: .radialGradient(Gradient(colors: [Color(hex: "#ffcf6b").opacity(0.55 * glow), Color(hex: "#ffcf6b").opacity(0)]),
                                                   center: CGPoint(x: 110, y: top - 50), startRadius: 0, endRadius: 120))
                }
                ctx.fill(Path(ellipseIn: CGRect(x: 12, y: 344, width: 196, height: 28)), with: .color(palette.waxShade.opacity(0.6)))
                ctx.fill(Path(roundedRect: CGRect(x: 70, y: top, width: 80, height: height), cornerRadius: 8),
                         with: .linearGradient(Gradient(stops: [.init(color: palette.waxShade, location: 0),
                                                                .init(color: palette.wax, location: 0.35),
                                                                .init(color: palette.waxShade, location: 1)]),
                                               startPoint: CGPoint(x: 70, y: 0), endPoint: CGPoint(x: 150, y: 0)))
                ctx.fill(Path(roundedRect: CGRect(x: 72, y: top + 2, width: 14, height: 50), cornerRadius: 7), with: .color(palette.wax))
                ctx.fill(Path(roundedRect: CGRect(x: 126, y: top + 2, width: 12, height: 30), cornerRadius: 6), with: .color(palette.wax))
                var wick = Path()
                wick.move(to: CGPoint(x: 110, y: top)); wick.addLine(to: CGPoint(x: 110, y: top - 16))
                ctx.stroke(wick, with: .color(Color(hex: "#3a2a1e")), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                switch flame {
                case .lit, .low:
                    var shape = Path()
                    shape.move(to: CGPoint(x: 0, y: -80))
                    shape.addCurve(to: CGPoint(x: 0, y: 0), control1: CGPoint(x: 16, y: -52), control2: CGPoint(x: 22, y: -26))
                    shape.addCurve(to: CGPoint(x: 0, y: -80), control1: CGPoint(x: -22, y: -26), control2: CGPoint(x: -16, y: -52))
                    let low = flame == .low
                    let sx = low ? 0.7 : 1 + 0.04 * sin(t * 5.1), sy = low ? 0.7 : 1 + 0.06 * sin(t * 3.7 + 1)
                    let skew = low ? 0 : 0.035 * sin(t * 2.3)
                    let transform = CGAffineTransform(a: sx, b: 0, c: -skew * sy, d: sy, tx: 110, ty: top - 12)
                    var lit = ctx
                    lit.opacity = low ? 0.6 : 1
                    lit.fill(shape.applying(transform),
                             with: .linearGradient(Gradient(stops: [.init(color: Color(hex: "#ff6a1a"), location: 0),
                                                                    .init(color: Color(hex: "#ffc040"), location: 0.45),
                                                                    .init(color: Color(hex: "#fff6cc"), location: 1)]),
                                                   startPoint: CGPoint(x: 110, y: top - 12), endPoint: CGPoint(x: 110, y: top - 12 - 80 * sy)))
                case .out:
                    let rise = (t / 3).truncatingRemainder(dividingBy: 1)
                    var smoke = Path()
                    smoke.move(to: CGPoint(x: 0, y: 0))
                    smoke.addCurve(to: CGPoint(x: 0, y: -55), control1: CGPoint(x: -10, y: -20), control2: CGPoint(x: 10, y: -35))
                    smoke.addCurve(to: CGPoint(x: 0, y: -95), control1: CGPoint(x: -8, y: -70), control2: CGPoint(x: 6, y: -80))
                    var wisp = ctx
                    wisp.opacity = animate ? 0.7 * (1 - rise) : 0.5
                    wisp.stroke(smoke.applying(CGAffineTransform(translationX: 110, y: top - 16 - (animate ? rise * 50 : 0))),
                                with: .color(palette.muted), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                }
            }
        }
        .aspectRatio(220 / 380, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

// MARK: Tide

struct TideBackdrop: View {
    let remaining: Double
    let onBreak: Bool
    let dark: Bool
    let animate: Bool

    private var colors: (top: Color, deep: Color) {
        switch (onBreak, dark) {
        case (false, true): return (Color(hex: "#2f86d8"), Color(hex: "#0b2c52"))
        case (false, false): return (Color(hex: "#a9dcf7"), Color(hex: "#6fb2e6"))
        case (true, true): return (Color(hex: "#33c48e"), Color(hex: "#0d4a3a"))
        case (true, false): return (Color(hex: "#a9e8cb"), Color(hex: "#5cc196"))
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !animate)) { context in
            Canvas { ctx, size in
                let r = min(max(remaining, 0), 1)
                guard r > 0 else { return }
                let t = animate ? context.date.timeIntervalSinceReferenceDate : 0
                let level = size.height * (1 - r * 0.86)
                let (top, deep) = colors
                func wave(amplitude: CGFloat, phase: Double) -> Path {
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: size.height))
                    let steps = 60
                    for step in 0...steps {
                        let x = size.width * CGFloat(step) / CGFloat(steps)
                        let y = level + amplitude * CGFloat(sin(Double(x / size.width) * 2 * .pi + phase))
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                    path.addLine(to: CGPoint(x: size.width, y: size.height))
                    path.closeSubpath()
                    return path
                }
                let unit = size.height / 1107
                var back = ctx
                back.opacity = 0.45
                back.fill(wave(amplitude: 22 * unit, phase: -t / 15 * 2 * .pi + 1.2), with: .color(top))
                ctx.fill(wave(amplitude: 15 * unit, phase: t / 9 * 2 * .pi),
                         with: .linearGradient(Gradient(colors: [top, deep]), startPoint: CGPoint(x: 0, y: level),
                                               endPoint: CGPoint(x: 0, y: size.height)))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: Sunset

struct SunsetBackdrop: View {
    let remaining: Double
    let dark: Bool

    private static let light: [(Double, FocusRGB, FocusRGB, FocusRGB)] = [
        (0, FocusRGB("#3f97e0"), FocusRGB("#bfe2fa"), FocusRGB("#fff3c4")),
        (0.6, FocusRGB("#ee9058"), FocusRGB("#fcd59a"), FocusRGB("#ffbf55")),
        (1, FocusRGB("#2a2c5e"), FocusRGB("#f2775a"), FocusRGB("#ff5a36")),
    ]
    private static let night: [(Double, FocusRGB, FocusRGB, FocusRGB)] = [
        (0, FocusRGB("#e8875a"), FocusRGB("#fbd29a"), FocusRGB("#ffd27a")),
        (0.55, FocusRGB("#4d3870"), FocusRGB("#ee7658"), FocusRGB("#ff7a45")),
        (1, FocusRGB("#070b24"), FocusRGB("#231d48"), FocusRGB("#c2402e")),
    ]
    private static let stars: [CGPoint] = [(0.08, 0.14), (0.22, 0.30), (0.37, 0.09), (0.51, 0.24), (0.64, 0.12),
                                           (0.78, 0.28), (0.90, 0.16), (0.15, 0.46), (0.70, 0.44), (0.44, 0.40),
                                           (0.30, 0.20), (0.58, 0.36)].map { CGPoint(x: $0.0, y: $0.1) }

    /// Sky top, sky at the horizon, and sun, for how far through the phase it is.
    static func colors(progress: Double, dark: Bool) -> (top: FocusRGB, horizon: FocusRGB, sun: FocusRGB) {
        let keys = dark ? night : light
        let p = min(max(progress, 0), 1)
        var index = 0
        while index < keys.count - 2, p > keys[index + 1].0 { index += 1 }
        let a = keys[index], b = keys[index + 1]
        let t = (p - a.0) / (b.0 - a.0)
        return (a.1.mixed(with: b.1, t), a.2.mixed(with: b.2, t), a.3.mixed(with: b.3, t))
    }

    var body: some View {
        GeometryReader { geo in
            let p = 1 - min(max(remaining, 0), 1)
            let c = Self.colors(progress: p, dark: dark)
            let w = geo.size.width, h = geo.size.height, horizon = h * 0.72
            let sunSize = h * 0.172, sunX = w * (0.76 + p * 0.10), sunY = h * (0.14 + p * 0.68)
            let starOpacity = dark ? max(0, (p - 0.45) / 0.55) : max(0, (p - 0.8) / 0.2) * 0.6
            ZStack(alignment: .topLeading) {
                LinearGradient(stops: [.init(color: c.top.color, location: 0), .init(color: c.horizon.color, location: 0.72)],
                               startPoint: .top, endPoint: .bottom)
                Canvas { ctx, size in
                    for star in Self.stars {
                        let d = max(1.5, size.height / 500)
                        ctx.fill(Path(ellipseIn: CGRect(x: star.x * size.width, y: star.y * size.height, width: d, height: d)), with: .color(.white))
                    }
                }.opacity(starOpacity)
                Circle()
                    .fill(RadialGradient(colors: [Color(hex: "#fffbe8"), c.sun.color], center: .init(x: 0.5, y: 0.45),
                                         startRadius: 0, endRadius: sunSize * 0.5))
                    .frame(width: sunSize, height: sunSize)
                    .shadow(color: c.sun.color.opacity(0.45), radius: sunSize * 0.5)
                    .position(x: sunX, y: sunY)
                LinearGradient(colors: [c.horizon.mixed(with: FocusRGB("#0a1430"), 0.55).color,
                                        c.top.mixed(with: FocusRGB("#03050c"), 0.7).color],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: h - horizon)
                    .offset(y: horizon)
                Canvas { ctx, size in
                    guard p < 0.99 else { return }
                    let stripe = max(2, size.height / 280), gap = size.height / 55
                    var y: CGFloat = 0
                    while y < size.height {
                        let fade = 1 - y / size.height
                        ctx.fill(Path(CGRect(x: sunX - sunSize * 0.75, y: y, width: sunSize * 1.5, height: stripe)),
                                 with: .color(c.sun.color.opacity(0.6 * fade * fade)))
                        y += gap
                    }
                }
                .frame(height: h - horizon)
                .offset(y: horizon)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: Minutes

struct PieShape: Shape {
    var fraction: Double
    var animatableData: Double { get { fraction } set { fraction = newValue } }
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        path.move(to: center)
        path.addArc(center: center, radius: min(rect.width, rect.height) / 2, startAngle: .degrees(-90),
                    endAngle: .degrees(-90 + 360 * min(max(fraction, 0), 1)), clockwise: false)
        path.closeSubpath()
        return path
    }
}

struct MinuteDots: View {
    let dots: [FocusMinuteDot]
    let size: CGFloat
    let accent: Color
    let empty: Color
    var columns = 15

    var body: some View {
        let perRow = min(columns, max(1, dots.count))
        let rows = stride(from: 0, to: dots.count, by: perRow).map { Array(dots[$0..<min($0 + perRow, dots.count)]) }
        VStack(alignment: .leading, spacing: size / 2) {
            ForEach(rows.indices, id: \.self) { row in
                HStack(spacing: size / 2) {
                    ForEach(rows[row].indices, id: \.self) { index in dot(rows[row][index]) }
                }
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func dot(_ dot: FocusMinuteDot) -> some View {
        switch dot {
        case .spent: Circle().strokeBorder(empty, lineWidth: max(1.5, size / 15)).frame(width: size, height: size)
        case .current(let remaining):
            ZStack { Circle().fill(empty); PieShape(fraction: remaining).fill(accent) }.frame(width: size, height: size)
        case .left: Circle().fill(accent).frame(width: size, height: size)
        }
    }
}

// MARK: Previews in the theme picker

struct FocusStylePreview: View {
    let style: FocusModeStyle
    let dark: Bool

    var body: some View {
        let palette = FocusPalette.make(style, dark: dark)
        let accent = FocusPalette.accent(.work, dark: dark, listAccent: nil)
        ZStack {
            palette.background
            switch style {
            case .flip:
                HStack(spacing: 3) {
                    ForEach(Array("25:00".enumerated()), id: \.offset) { _, character in
                        if character == ":" { Text(":").font(.system(size: 20, weight: .semibold)).opacity(0.4) }
                        else {
                            FlipCard(digit: String(character), width: 20, height: 32, card: palette.card,
                                     text: palette.text, hinge: palette.background, animate: false)
                        }
                    }
                }
            case .hourglass: HourglassFigure(remaining: 0.55, flowing: true, palette: palette, animate: false).padding(8)
            case .tide: TideBackdrop(remaining: 0.55, onBreak: false, dark: dark, animate: false)
            case .sunset: SunsetBackdrop(remaining: 0.45, dark: dark)
            case .candle: CandleFigure(remaining: 0.6, flame: .lit, palette: palette, animate: false).padding(8)
            case .minutes:
                MinuteDots(dots: FocusMinuteDot.dots(phaseDuration: 24 * 60, elapsed: 9.4 * 60), size: 9,
                           accent: accent, empty: palette.button.opacity(2), columns: 8)
            case .words:
                (Text("Twenty-five").foregroundColor(accent) + Text(" minutes left"))
                    .font(.system(size: 16, weight: .bold)).multilineTextAlignment(.center).padding(.horizontal, 10)
            }
        }
        .foregroundColor(palette.text)
        .environment(\.colorScheme, dark ? .dark : .light)
    }
}
