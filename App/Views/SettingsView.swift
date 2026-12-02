import DiceCore
import SceneKit
import SwiftUI

struct SettingsView: View {
    @Environment(Game.self) private var game
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var path: [DieKind] = []

    var body: some View {
        @Bindable var settings = settings
        NavigationStack(path: $path) {
            Form {
                SurfaceSection()

                Section {
                    TuningSlider("Size", value: $settings.diceScale, range: Tray.diceScaleRange, format: .percent)
                    ForEach(DieKind.allCases) { kind in
                        NavigationLink(value: kind) {
                            HStack(spacing: 12) {
                                DieGlyph(kind: kind)
                                    .fill(Color(settings.finish(for: kind).body).gradient)
                                    .frame(width: 26, height: 26)
                                Text(kind.title)
                                Spacer()
                                let t = settings.tuning(for: kind)
                                Text("\(t.weight, specifier: "%.1f") g · \(Int((t.bounciness * 100).rounded()))%")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Dice")
                } footer: {
                    Text("Size applies to every die. You can also pinch the table to change it. A crowded table stops the dice growing.\n\nEach kind of die has its own weight, bounciness and finish.")
                }

                MotionSection()

                Section("Feel") {
                    Toggle("Slow motion", isOn: $settings.slowMotion)
                    Toggle("Sound", isOn: $settings.sound)
                    Toggle("Haptics", isOn: $settings.haptics)
                }

                LastRollSection()
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: DieKind.self) { DieTuningView(kind: $0) }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear {
                if Demo.screen == "die" { path = [.d20] }
            }
        }
    }
}

// MARK: - Surface

private struct SurfaceSection: View {
    @Environment(AppSettings.self) private var settings
    @State private var fineTune = Demo.screen == "settings"

    var body: some View {
        @Bindable var settings = settings
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(SurfaceKind.allCases) { kind in
                        let selected = settings.surface == kind
                        Button {
                            settings.surface = kind
                        } label: {
                            VStack(spacing: 6) {
                                SurfaceSwatch(kind: kind, selected: selected)
                                    .frame(width: 76, height: 54)
                                Text(kind.title)
                                    .font(.caption2.weight(selected ? .bold : .regular))
                                    .foregroundStyle(selected ? .primary : .secondary)
                                    .lineLimit(1)
                                    .frame(width: 84)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(kind.title)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 0))

            Text(settings.surface.blurb)
                .font(.footnote)
                .foregroundStyle(.secondary)

            DisclosureGroup("Fine-tune this surface", isExpanded: $fineTune) {
                let params = Binding(
                    get: { settings.params(for: settings.surface) },
                    set: { settings.surfaceOverrides[settings.surface] = $0 })
                TuningSlider("Bounce", value: params.restitution, range: 0.05...1, format: .percent)
                TuningSlider("Wall bounce", value: params.wallRestitution, range: 0.05...1, format: .percent)
                TuningSlider("Grip", value: params.friction, range: 0.05...1.2, format: .number)
                TuningSlider("Rolling drag", value: params.rollingResistance, range: 0...8, format: .number)
                TuningSlider("Unevenness", value: params.roughness, range: 0...0.12, format: .percentOf(0.12))
                TuningSlider("Softness", value: params.softness, range: 0...1, format: .percent)
                if settings.surfaceOverrides[settings.surface] != nil {
                    Button("Reset to standard", role: .destructive) {
                        settings.surfaceOverrides[settings.surface] = nil
                    }
                }
            }
        } header: {
            Text("Table")
        } footer: {
            Text("Soft surfaces swallow heavy dice: the heavier the die, the less it bounces and the sooner it stops.")
        }
    }
}

struct TuningSlider: View {
    enum Format {
        case percent, number, grams
        case percentOf(Double)
    }

    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: Format

    init(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, format: Format) {
        self.title = title
        _value = value
        self.range = range
        self.format = format
    }

    private var text: String {
        switch format {
        case .percent: "\(Int((value * 100).rounded()))%"
        case .percentOf(let full): "\(Int((value / full * 100).rounded()))%"
        case .number: String(format: "%.2f", value)
        case .grams: String(format: "%.1f g", value)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(text).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.subheadline)
            Slider(value: $value, in: range)
                .accessibilityLabel(title)
                .accessibilityValue(text)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Motion

private struct MotionSection: View {
    @Environment(Game.self) private var game
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Section {
            Picker("Source", selection: $settings.source) {
                ForEach(SourcePreference.allCases) { Text($0.title).tag($0) }
            }
            HStack {
                SourceChip()
                Spacer()
                MotionMeter(level: game.meter, threshold: game.threshold, live: game.status == .live)
                    .frame(width: 120, height: 26)
            }
            TuningSlider("Sensitivity", value: $settings.sensitivity, range: 0...1, format: .percent)
            Toggle("Roll when I move", isOn: $settings.rollOnMotion)
            if game.sourceKind == .airpods {
                Button {
                    SystemSettings.open()
                } label: {
                    Label("Open Settings", systemImage: "arrow.up.forward.app")
                }
            }
            if let s = game.lastSample {
                LabeledContent("Acceleration") {
                    Text(String(format: "%+.2f  %+.2f  %+.2f g", s.userAcceleration.x, s.userAcceleration.y, s.userAcceleration.z))
                        .font(.footnote.monospaced())
                }
                LabeledContent("Rotation") {
                    Text(String(format: "%+.2f  %+.2f  %+.2f rad/s", s.rotationRate.x, s.rotationRate.y, s.rotationRate.z))
                        .font(.footnote.monospaced())
                }
            }
        } header: {
            Text("Motion")
        } footer: {
            Text("The white tick on the meter is where a movement starts to count as a shake. Nod, shake your head or rattle your AirPods in your hand, then stop: the dice are thrown the moment you go still. If walking, or just picking your AirPods up, sets them off, lower the sensitivity.\n\nAirPods only send motion while they think they are being worn. To shake them in your hand, open Settings, tap your AirPods at the top and turn off Automatic Ear Detection.")
        }
    }
}

// MARK: - Last roll

private struct LastRollSection: View {
    @Environment(Game.self) private var game
    @State private var traceFile: URL?

    var body: some View {
        if let thrown = game.lastThrow {
            Section {
                LabeledContent("Seed") {
                    Text(String(thrown.seed, radix: 16, uppercase: true)).font(.footnote.monospaced())
                }
                LabeledContent("Strength", value: "\(Int((thrown.strength * 100).rounded()))%")
                LabeledContent("Shake", value: String(format: "%.2f s · %d readings", thrown.duration, thrown.sampleCount))
                if let traceFile {
                    ShareLink("Share motion trace", item: traceFile)
                }
            } header: {
                Text("Last roll")
            } footer: {
                Text("The seed is a hash of every raw sensor reading in the shake. The same trace always produces the same roll.")
            }
            .task(id: thrown.seed) { traceFile = writeTrace() }
        }
    }

    private func writeTrace() -> URL? {
        guard let trace = game.lastTrace else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(trace) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pod-dice-trace.json")
        return (try? data.write(to: url)) == nil ? nil : url
    }
}

// MARK: - One die

struct DieTuningView: View {
    @Environment(AppSettings.self) private var settings
    let kind: DieKind

    var body: some View {
        let tuning = Binding(
            get: { settings.tuning(for: kind) },
            set: { settings.tunings[kind] = $0 })
        let finish = settings.finish(for: kind)
        Form {
            Section {
                DiePreview(solid: kind.bodies[0], finish: finish)
                    .frame(height: 210)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            Section {
                TuningSlider("Weight", value: tuning.weight, range: DieTuning.weightRange, format: .grams)
                TuningSlider("Bounciness", value: tuning.bounciness, range: DieTuning.bouncinessRange, format: .percent)
            } footer: {
                Text("A heavy die leaves your hand slower, shoves lighter dice aside, lands with a deeper knock and sinks into soft surfaces. Bounciness is how much spring the die itself has; the table supplies the rest.")
            }

            Section("Finish") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 14) {
                    ForEach(DieFinish.allCases) { option in
                        Button {
                            settings.finishes[kind] = option
                        } label: {
                            VStack(spacing: 4) {
                                Circle()
                                    .fill(Color(option.body).gradient)
                                    .frame(width: 40, height: 40)
                                    .overlay {
                                        Circle().strokeBorder(option == finish ? Color.brand : .white.opacity(0.2),
                                                              lineWidth: option == finish ? 3 : 1)
                                    }
                                Text(option.title).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(option.title)
                        .accessibilityAddTraits(option == finish ? .isSelected : [])
                    }
                }
                .padding(.vertical, 6)
            }

            if settings.tunings[kind] != nil || settings.finishes[kind] != nil {
                Section {
                    Button("Reset \(kind.label) to standard", role: .destructive) {
                        settings.tunings[kind] = nil
                        settings.finishes[kind] = nil
                    }
                }
            }
        }
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A slowly turning die on a dark stage.
private struct DiePreview: UIViewRepresentable {
    let solid: BodyKind
    let finish: DieFinish

    final class Coordinator {
        var key = ""
        let holder = SCNNode()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        let scene = SCNScene()
        scene.lightingEnvironment.contents = EnvironmentArt.image
        scene.lightingEnvironment.intensity = 1.3
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 26
        camera.camera?.zNear = 0.01
        camera.position = SCNVector3(0, 0.035, 0.095)
        camera.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(camera)
        let light = SCNNode()
        light.light = SCNLight()
        light.light?.type = .directional
        light.light?.intensity = 900
        light.position = SCNVector3(-0.3, 0.6, 0.5)
        light.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(light)
        scene.rootNode.addChildNode(context.coordinator.holder)
        context.coordinator.holder.runAction(.repeatForever(.rotateBy(x: 0.9, y: 2 * .pi, z: 0.5, duration: 9)))
        view.scene = scene
        view.pointOfView = camera
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.isPlaying = true
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let key = "\(solid.rawValue)-\(finish.rawValue)"
        guard key != context.coordinator.key else { return }
        context.coordinator.key = key
        context.coordinator.holder.childNodes.forEach { $0.removeFromParentNode() }
        context.coordinator.holder.addChildNode(DieArt.node(for: solid, finish: finish))
    }
}

// MARK: - History

struct HistoryView: View {
    @Environment(Game.self) private var game
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if game.history.isEmpty {
                    ContentUnavailableView("No rolls yet", systemImage: "dice", description: Text("Rolls you make will be listed here."))
                } else {
                    List(game.history) { record in
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            Text(headline(record))
                                .font(.system(.title2, design: .rounded, weight: .heavy))
                                .frame(minWidth: 52, alignment: .leading)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(record.results.map { "\($0.kind.label) \(face($0))" }.joined(separator: "  "))
                                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                                Text("\(record.surface.title) · \(record.source) · \(Int((record.strength * 100).rounded()))% throw")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(record.date, style: .time)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                if !game.history.isEmpty {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Clear", role: .destructive) { game.clearHistory() }
                    }
                }
            }
        }
    }

    private func face(_ r: DieResult) -> String {
        r.kind == .d2 ? (r.value == 1 ? "heads" : "tails") : "\(r.value)"
    }

    private func headline(_ record: RollRecord) -> String {
        if record.results.allSatisfy({ $0.kind == .d2 }) {
            let heads = record.results.filter { $0.value == 1 }.count
            return record.results.count == 1 ? (heads == 1 ? "H" : "T") : "\(heads)H"
        }
        return "\(record.total)"
    }
}
