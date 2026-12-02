import DiceCore
import SceneKit
import SwiftUI

struct ContentView: View {
    @Environment(Game.self) private var game
    @Environment(AppSettings.self) private var settings
    @State private var showSettings = false
    @State private var showHistory = false

    var body: some View {
        ZStack {
            Backdrop(surface: settings.surface)
            VStack(spacing: 10) {
                HeaderBar(showSettings: $showSettings, showHistory: $showHistory)
                ResultStrip()
                TrayView()
                PoolBar()
                PickerBar()
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showHistory) { HistoryView() }
        .onChange(of: settings.pool) { game.poolChanged() }
        .onChange(of: settings.finishes) { game.poolChanged() }
        .onChange(of: settings.surface) { game.surfaceChanged() }
        .onChange(of: settings.diceScale) { game.diceScaleChanged() }
        .onChange(of: settings.source) { game.configureSource() }
        .onChange(of: settings.sound) { game.applyFeedbackSettings() }
        .onChange(of: settings.haptics) { game.applyFeedbackSettings() }
        .task {
            switch Demo.screen {
            case "settings", "die", "motion", "dice": showSettings = true
            case "history": showHistory = true
            default: break
            }
            if let delay = Demo.rollAfter {
                try? await Task.sleep(for: .seconds(delay))
                game.manualRoll()
            }
            if let size = Demo.resizeTo {
                try? await Task.sleep(for: .seconds(6))
                settings.diceScale = size
            }
        }
    }
}

extension Color {
    /// Warm gold used for the primary action and highlights.
    static let brand = Color(red: 0.96, green: 0.76, blue: 0.36)
}

/// Dark backdrop tinted by the surface in play.
private struct Backdrop: View {
    let surface: SurfaceKind

    var body: some View {
        let tint = Color(SurfaceArt.swatch(surface).0)
        ZStack {
            Color(red: 0.05, green: 0.06, blue: 0.07)
            RadialGradient(colors: [tint.opacity(0.30), .clear], center: .top, startRadius: 10, endRadius: 520)
            RadialGradient(colors: [tint.opacity(0.16), .clear], center: .bottom, startRadius: 10, endRadius: 420)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.4), value: surface)
    }
}

// MARK: - Header

private struct HeaderBar: View {
    @Environment(Game.self) private var game
    @Binding var showSettings: Bool
    @Binding var showHistory: Bool

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Pod Dice")
                    .font(.system(.title2, design: .rounded, weight: .heavy))
                SourceChip()
            }
            Spacer(minLength: 4)
            MotionMeter(level: game.meter, threshold: game.threshold, live: game.status == .live)
                .frame(width: 84, height: 30)
            Button { showHistory = true } label: {
                Image(systemName: "clock.arrow.circlepath")
            }
            .buttonStyle(RoundIconStyle())
            .accessibilityLabel("History")
            Button { showSettings = true } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(RoundIconStyle())
            .accessibilityLabel("Settings")
        }
        .padding(.top, 4)
    }
}

struct SourceChip: View {
    @Environment(Game.self) private var game

    private var text: String {
        switch game.status {
        case .live:
            let rate = game.sampleRate > 1 ? " · \(Int(game.sampleRate.rounded())) Hz" : ""
            return game.sourceKind.shortTitle + rate
        case .waiting:
            return game.sourceKind == .airpods ? "Waiting for AirPods" : "Starting…"
        case .denied: return "Motion access is off"
        case .unavailable: return "\(game.sourceKind.title) unavailable"
        case .inactive: return "Paused"
        }
    }

    private var color: Color {
        switch game.status {
        case .live: .green
        case .waiting: .orange
        case .denied, .unavailable: .red
        case .inactive: .gray
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Image(systemName: game.sourceKind.symbol).font(.caption2)
            Text(text).font(.caption.weight(.medium))
        }
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

/// Live motion energy with a tick where a shake starts to count.
struct MotionMeter: View {
    let level: Double
    let threshold: Double
    let live: Bool

    /// Compresses the range so a resting head, a nod and AirPods rattled in a
    /// hand all fit, along with the threshold at any sensitivity.
    private func position(_ value: Double) -> Double { min(1, (value / 4).squareRoot()) }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.08))
                Capsule()
                    .fill(LinearGradient(colors: [.teal, .green, .yellow, .orange], startPoint: .leading, endPoint: .trailing))
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: max(h * 0.35, w * position(level)))
                    }
                    .opacity(live ? 1 : 0.25)
                    .animation(.linear(duration: 0.08), value: level)
                Rectangle()
                    .fill(.white)
                    .frame(width: 2, height: h + 6)
                    .offset(x: w * position(threshold) - 1)
            }
            .frame(height: h * 0.4)
            .frame(maxHeight: .infinity)
        }
        .accessibilityLabel("Motion level")
    }
}

private struct RoundIconStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .frame(width: 40, height: 40)
            .background(.white.opacity(configuration.isPressed ? 0.22 : 0.10), in: Circle())
            .foregroundStyle(.primary)
    }
}

// MARK: - Result

private struct ResultStrip: View {
    @Environment(Game.self) private var game
    @Environment(AppSettings.self) private var settings

    var body: some View {
        ZStack {
            switch game.phase {
            case .settled where !game.results.isEmpty:
                settled.transition(.scale(scale: 0.8).combined(with: .opacity))
            case .held:
                Label("Shaking…", systemImage: "hand.raised.fingers.spread.fill")
                    .font(.system(.title3, design: .rounded, weight: .semibold))
                    .foregroundStyle(.secondary)
            case .rolling:
                Text("Rolling…")
                    .font(.system(.title3, design: .rounded, weight: .semibold))
                    .foregroundStyle(.secondary)
            case _ where needsEarDetectionHelp:
                earDetectionHelp
            default:
                Text(hint)
                    .font(.system(.subheadline, design: .rounded, weight: .medium))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.75)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 62)
        .animation(.spring(duration: 0.35), value: game.phase)
    }

    private var hint: String {
        if settings.pool.isEmpty { return "Pick some dice below" }
        switch game.sourceKind {
        case .airpods where game.status == .live:
            return settings.rollOnMotion ? "Shake your AirPods to roll, in your hand or in your ears" : "Tap Roll"
        case .airpods:
            return "Tap Roll"
        case .phone:
            return settings.rollOnMotion ? "Shake your iPhone to roll" : "Tap Roll"
        case .simulated:
            return "Tap Roll to play a simulated AirPods shake"
        }
    }

    /// AirPods only send motion while they think they are being worn, unless
    /// Automatic Ear Detection is off.
    private var needsEarDetectionHelp: Bool {
        game.sourceKind == .airpods && game.status == .waiting && !settings.pool.isEmpty
    }

    private var earDetectionHelp: some View {
        VStack(spacing: 2) {
            Text("To shake AirPods in your hand, tap them at the top of Settings and turn off Automatic Ear Detection")
                .font(.system(.footnote, design: .rounded, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
            Button {
                SystemSettings.open()
            } label: {
                Label("Open Settings", systemImage: "arrow.up.forward.app.fill")
                    .font(.system(.footnote, design: .rounded, weight: .bold))
                    .foregroundStyle(Color.brand)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var settled: some View {
        let results = game.results
        let coinsOnly = results.allSatisfy { $0.kind == .d2 }
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if coinsOnly {
                let heads = results.filter { $0.value == 1 }.count
                Text(results.count == 1 ? (heads == 1 ? "Heads" : "Tails") : "\(heads) heads · \(results.count - heads) tails")
                    .font(.system(size: results.count == 1 ? 44 : 30, weight: .heavy, design: .rounded))
            } else {
                Text("\(results.reduce(0) { $0 + $1.value })")
                    .font(.system(size: 52, weight: .heavy, design: .rounded))
                    .contentTransition(.numericText())
                if results.count > 1 {
                    Text(results.map { "\($0.value)" }.joined(separator: " + "))
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Tray

private struct TrayView: View {
    @Environment(Game.self) private var game
    @Environment(AppSettings.self) private var settings
    /// Dice size when the pinch in progress began.
    @State private var pinchFrom: Double?

    var body: some View {
        GeometryReader { geo in
            SceneContainer(table: game.table)
                .onChange(of: geo.size, initial: true) { _, size in
                    guard size.width > 10 else { return }
                    game.table.setAspect(size.height / size.width)
                }
        }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 1)
        }
        .overlay(alignment: .top) {
            if pinchFrom != nil {
                Text("Dice \(Int((settings.diceScale * 100).rounded()))%")
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 14)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: pinchFrom != nil)
        .shadow(color: .black.opacity(0.5), radius: 18, y: 10)
        .contentShape(Rectangle())
        .onTapGesture { game.manualRoll() }
        .gesture(pinch)
        .accessibilityLabel("Dice tray")
        .accessibilityHint("Tap to roll")
        .overlay(alignment: .bottomLeading) { TableButton() }
    }

    /// Pinch the table to resize the dice lying on it.
    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard game.canResizeDice else { return }
                // A full tray shows its dice smaller than the setting asks,
                // so start from what is on screen.
                let largest = game.largestDiceScale
                let from = pinchFrom ?? min(settings.diceScale, largest)
                pinchFrom = from
                let wanted = (from * value.magnification * 100).rounded() / 100
                settings.diceScale = min(largest, max(Tray.diceScaleRange.lowerBound, wanted))
            }
            .onEnded { _ in pinchFrom = nil }
    }
}

private struct SceneContainer: UIViewRepresentable {
    let table: TableScene

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = table.scene
        view.pointOfView = table.cameraNode
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = .black
        view.isPlaying = true
        view.rendersContinuously = true
        view.preferredFramesPerSecond = 60
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {}
}

// MARK: - Pool

private struct PoolBar: View {
    @Environment(Game.self) private var game
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(settings.pool.enumerated()), id: \.offset) { index, kind in
                        Button {
                            settings.pool.remove(at: index)
                        } label: {
                            HStack(spacing: 4) {
                                Text(kind.label).font(.system(.footnote, design: .rounded, weight: .bold))
                                if game.phase == .settled, index < game.results.count {
                                    Text(resultText(game.results[index]))
                                        .font(.system(.footnote, design: .rounded, weight: .heavy))
                                        .foregroundStyle(Color.brand)
                                }
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).opacity(0.5)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(.white.opacity(0.10), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(kind.label)")
                    }
                }
            }
            if settings.pool.count > 1 {
                Button("Clear") { settings.pool.removeAll() }
                    .font(.system(.footnote, design: .rounded, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(height: 32)
        .disabled(game.phase == .rolling || game.phase == .held)
    }

    private func resultText(_ r: DieResult) -> String {
        r.kind == .d2 ? (r.value == 1 ? "H" : "T") : "\(r.value)"
    }
}

private struct PickerBar: View {
    @Environment(Game.self) private var game
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let busy = game.phase == .rolling || game.phase == .held
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(DieKind.allCases) { kind in
                    Button {
                        settings.pool.append(kind)
                    } label: {
                        VStack(spacing: 3) {
                            DieGlyph(kind: kind)
                                .fill(Color(settings.finish(for: kind).body).gradient)
                                .overlay { DieGlyph(kind: kind).stroke(.white.opacity(0.5), lineWidth: 1) }
                                .frame(width: 30, height: 30)
                            Text(kind.label).font(.system(size: 11, weight: .bold, design: .rounded))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(!settings.canAdd(kind) || busy)
                    .opacity(settings.canAdd(kind) ? 1 : 0.35)
                    .accessibilityLabel("Add \(kind.label)")
                }
            }
            Button {
                game.manualRoll()
            } label: {
                Label("Roll", systemImage: "dice.fill")
                    .font(.system(.title3, design: .rounded, weight: .heavy))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color.brand.gradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .foregroundStyle(.black)
            }
            .buttonStyle(.plain)
            .disabled(busy || settings.pool.isEmpty)
            .opacity(busy || settings.pool.isEmpty ? 0.5 : 1)
        }
    }
}

/// A flat silhouette for each die.
struct DieGlyph: Shape {
    let kind: DieKind

    func path(in rect: CGRect) -> Path {
        func polygon(_ points: [(CGFloat, CGFloat)]) -> Path {
            var path = Path()
            for (i, p) in points.enumerated() {
                let point = CGPoint(x: rect.minX + p.0 * rect.width, y: rect.minY + p.1 * rect.height)
                i == 0 ? path.move(to: point) : path.addLine(to: point)
            }
            path.closeSubpath()
            return path
        }
        func regular(_ sides: Int, rotation: CGFloat = -.pi / 2) -> Path {
            polygon((0..<sides).map { k in
                let a = rotation + CGFloat(k) / CGFloat(sides) * 2 * .pi
                return (0.5 + 0.5 * cos(a), 0.5 + 0.5 * sin(a))
            })
        }
        switch kind {
        case .d2: return Path(ellipseIn: rect.insetBy(dx: rect.width * 0.04, dy: rect.height * 0.04))
        case .d4: return polygon([(0.5, 0.06), (0.98, 0.92), (0.02, 0.92)])
        case .d6: return Path(roundedRect: rect.insetBy(dx: rect.width * 0.08, dy: rect.height * 0.08), cornerRadius: rect.width * 0.16)
        case .d8: return polygon([(0.5, 0.0), (0.92, 0.5), (0.5, 1.0), (0.08, 0.5)])
        case .d10: return polygon([(0.5, 0.0), (0.98, 0.56), (0.5, 1.0), (0.02, 0.56)])
        case .d12: return regular(5)
        case .d20: return regular(6)
        case .d100:
            var path = polygon([(0.32, 0.0), (0.64, 0.5), (0.32, 0.92), (0.0, 0.5)])
            path.addPath(polygon([(0.68, 0.08), (1.0, 0.58), (0.68, 1.0), (0.36, 0.58)]))
            return path
        }
    }
}
