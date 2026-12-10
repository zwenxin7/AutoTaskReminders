import SwiftUI
import AppKit

enum CelebrationStyle {
    case strong
    case light
}

/// The next session offered on the celebration, with one-click Start.
struct CelebrationNextUp {
    var title: String
    var detail: String
    var start: () -> Void
}

struct CelebrationView: View {
    let title: String
    let message: String
    let style: CelebrationStyle
    var reminderListIdentifier: String? = nil
    var nextUp: CelebrationNextUp? = nil
    let onComplete: () -> Void
    @Environment(\.listTheme) private var theme
    @State private var opacity: Double = 0.0
    @State private var scale: CGFloat = 0.5
    
    var body: some View {
        ZStack {
            if style == .strong {
                ConfettiEmitterView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            
            VStack(spacing: 16) {
                if theme != nil {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 36))
                        .foregroundColor(.primaryGreen)
                }
                Text(title)
                    .font(.system(size: 28, weight: .bold))
                    .foregroundColor(theme == nil ? .white : .textPrimary)
                
                Text(message)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(theme == nil ? .white.opacity(0.8) : .textSecondary)
                if let nextUp {
                    VStack(spacing: 6) {
                        Text("Up next: \(nextUp.title)").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        Text(nextUp.detail).font(.system(size: 12)).monospacedDigit().opacity(0.8)
                        Button(action: nextUp.start) { Label("Start", systemImage: "play.fill") }
                            .buttonStyle(PillButtonStyle(size: .regular))
                            .accessibilityLabel("Start \(nextUp.title)")
                    }
                    .foregroundColor(theme == nil ? .white : .textPrimary)
                    .padding(.top, 4)
                }
            }
            .padding(32)
            .background(theme == nil ? (style == .strong ? Color.primaryGreen : Color.primaryBlue).opacity(0.9) : .clear)
            .listThemeSurface(.outer, radius: 16)
            .scaleEffect(scale)
            .opacity(opacity)
            .shadow(color: .black.opacity(0.2), radius: 20)
        }
        .listTheme(reminderListIdentifier)
        .onAppear {
            HapticFeedback.triggerCompletion()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.6)) {
                opacity = 1.0
                scale = 1.0
            }
            // With a next session offered, stay long enough to choose it.
            DispatchQueue.main.asyncAfter(deadline: .now() + (nextUp != nil ? 7.0 : style == .strong ? 3.0 : 2.0)) {
                withAnimation(.easeOut(duration: 0.3)) {
                    opacity = 0.0
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    onComplete()
                }
            }
        }
    }
}

struct ConfettiEmitterView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        
        let emitter = CAEmitterLayer()
        emitter.emitterPosition = CGPoint(x: 250, y: 200)
        emitter.emitterShape = .circle
        emitter.emitterSize = CGSize(width: 50, height: 50)
        
        let colors: [NSColor] = [
            .systemRed, .systemBlue, .systemGreen,
            .systemYellow, .systemPurple, .systemOrange,
            .systemPink, .systemTeal
        ]
        
        var cells: [CAEmitterCell] = []
        for color in colors {
            let cell = CAEmitterCell()
            cell.birthRate = 15
            cell.lifetime = 3.0
            cell.lifetimeRange = 1.0
            cell.velocity = 150
            cell.velocityRange = 80
            cell.emissionRange = .pi * 2
            cell.spin = 4
            cell.spinRange = 4
            cell.scale = 0.4
            cell.scaleRange = 0.3
            cell.scaleSpeed = -0.05
            cell.color = color.cgColor
            let confettiImage = createConfettiImage(size: CGSize(width: 8, height: 4))
            cell.contents = confettiImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
            cells.append(cell)
        }
        
        emitter.emitterCells = cells
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            emitter.birthRate = 0
        }
        
        view.layer?.addSublayer(emitter)
        return view
    }
    
    func updateNSView(_ nsView: NSView, context: Context) {}
    
    private func createConfettiImage(size: CGSize) -> NSImage {
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 2, yRadius: 2).fill()
        image.unlockFocus()
        return image
    }
}
