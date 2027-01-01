import SwiftUI

/// The big mic. Hold to talk (release sends), or tap once to start and tap again (or
/// pause) to send. While speaking, a tap interrupts and listens; while thinking, it cancels.
struct MicButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pressStart: Date?
    @State private var pulse = false

    private let size: CGFloat = 128

    var body: some View {
        ZStack {
            if model.phase == .listening {
                Circle()
                    .fill(Color.red.opacity(0.25))
                    .frame(width: size * 1.35, height: size * 1.35)
                    .scaleEffect(pulse && !reduceMotion ? 1.08 : 0.92)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.8).repeatForever(autoreverses: true),
                               value: pulse)
                    .onAppear { pulse = true }
                    .onDisappear { pulse = false }
            }
            Circle()
                .fill(fill.gradient)
                .frame(width: size, height: size)
                .shadow(color: fill.opacity(0.4), radius: pressStart == nil ? 8 : 16)
                .scaleEffect(pressStart == nil ? 1 : 0.94)
            Image(systemName: symbol)
                .font(.system(size: 48, weight: .semibold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: size * 1.38, height: size * 1.38)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard pressStart == nil else { return }
                    pressStart = Date()
                    model.micDown()
                }
                .onEnded { _ in
                    let held = pressStart.map { Date().timeIntervalSince($0) } ?? 0
                    pressStart = nil
                    model.micUp(held: held)
                }
        )
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(accessibilityHint)
        .accessibilityIdentifier("mic")
        .accessibilityAction { model.micToggle() }
        .animation(.snappy, value: pressStart)
    }

    private var fill: Color {
        switch model.phase {
        case .idle: .accentColor
        case .listening: .red
        case .thinking: .orange
        case .speaking: .indigo
        }
    }

    private var symbol: String {
        switch model.phase {
        case .idle: "mic.fill"
        case .listening: "waveform"
        case .thinking: "xmark"
        case .speaking: "stop.fill"
        }
    }

    private var accessibilityLabel: String {
        switch model.phase {
        case .idle: "Talk to Mesh"
        case .listening: "Stop listening and send"
        case .thinking: "Cancel"
        case .speaking: "Interrupt"
        }
    }

    private var accessibilityHint: String {
        switch model.phase {
        case .idle: "Starts listening. Activate again to send."
        case .listening: "Sends what you said."
        case .thinking: "Cancels the request."
        case .speaking: "Stops speaking and listens."
        }
    }
}
