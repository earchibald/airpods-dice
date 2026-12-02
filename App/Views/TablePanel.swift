import DiceCore
import SwiftUI

/// A patch of a surface's colours, ringed when it is the one in play.
struct SurfaceSwatch: View {
    let kind: SurfaceKind
    let selected: Bool

    var body: some View {
        let colors = SurfaceArt.swatch(kind)
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(LinearGradient(colors: [Color(colors.0), Color(colors.1)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? Color.brand : .white.opacity(0.15), lineWidth: selected ? 3 : 1)
            }
    }
}

/// Sits in a corner of the tray, over the rim where no die can lie, and opens
/// the table's own controls.
struct TableButton: View {
    @Environment(AppSettings.self) private var settings
    @State private var showPanel = Demo.screen == "table"

    var body: some View {
        Button {
            showPanel = true
        } label: {
            Image(systemName: "table.furniture.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(.ultraThinMaterial, in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1) }
                .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                .padding(8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Table and dice size")
        .accessibilityValue(settings.surface.title)
        .popover(isPresented: $showPanel) {
            TablePanel()
                .presentationCompactAdaptation(.popover)
        }
    }
}

/// Surface and dice size, one tap from the table they change.
private struct TablePanel: View {
    @Environment(Game.self) private var game
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(SurfaceKind.allCases) { kind in
                    let selected = settings.surface == kind
                    Button {
                        settings.surface = kind
                    } label: {
                        VStack(spacing: 4) {
                            SurfaceSwatch(kind: kind, selected: selected)
                                .frame(height: 40)
                            Text(kind.title)
                                .font(.caption2.weight(selected ? .bold : .regular))
                                .foregroundStyle(selected ? .primary : .secondary)
                                .multilineTextAlignment(.center)
                                .lineLimit(2, reservesSpace: true)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(kind.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Text(settings.surface.blurb)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true)
            Divider()
            TuningSlider("Dice size", value: $settings.diceScale, range: Tray.diceScaleRange, format: .percent)
            let largest = game.largestDiceScale
            if settings.diceScale > largest + 0.005 {
                Text("This many dice fill the table at \(Int((largest * 100).rounded()))%.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}
