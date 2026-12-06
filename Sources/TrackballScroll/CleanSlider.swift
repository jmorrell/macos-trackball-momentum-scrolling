import SwiftUI

/// Minimal continuous slider with a filled capsule track and crisp pill thumb.
/// Supports click-anywhere and smooth dragging.
struct CleanSlider: View {
    let title: String
    let valueText: String
    @Binding var normalizedValue: Double

    @State private var isDragging = false

    private let trackHeight: CGFloat = 5
    private let thumbWidth: CGFloat = 20
    private let thumbHeight: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(.primary)
                Spacer()
                Text(valueText)
                    .font(.system(size: 12.5, weight: .regular).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                let usableWidth = max(geo.size.width - thumbWidth, 1)
                let clamped = min(max(normalizedValue, 0.0), 1.0)
                let thumbCenterX = (thumbWidth / 2) + CGFloat(clamped) * usableWidth

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.16))
                        .frame(height: trackHeight)

                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: max(thumbCenterX, trackHeight), height: trackHeight)

                    Capsule()
                        .fill(Color.white)
                        .frame(width: thumbWidth, height: thumbHeight)
                        .shadow(
                            color: .black.opacity(isDragging ? 0.32 : 0.22),
                            radius: isDragging ? 3 : 2,
                            x: 0,
                            y: 1
                        )
                        .scaleEffect(isDragging ? 1.05 : 1.0)
                        .position(x: thumbCenterX, y: geo.size.height / 2)
                        .animation(.easeOut(duration: 0.1), value: isDragging)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            isDragging = true
                            let x = gesture.location.x - (thumbWidth / 2)
                            normalizedValue = Double(min(max(x / usableWidth, 0), 1))
                        }
                        .onEnded { _ in
                            isDragging = false
                        }
                )
            }
            .frame(height: thumbHeight + 2)
        }
    }
}
