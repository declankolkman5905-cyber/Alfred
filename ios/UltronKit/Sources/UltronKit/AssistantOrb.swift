import SwiftUI

/// Live state shown by Alfred's voice interface.
/// The orb is intentionally abstract: it has no microphone glyph or text.
public enum AssistantOrbState: Sendable, Equatable {
    case idle
    case listening
    case thinking
    case speaking
}

/// A compact, animated blue energy orb for the assistant's speaking indicator.
///
/// Place it in the voice surface and update `state` as audio capture,
/// model response and speech synthesis change. It is a SwiftUI component so
/// the glow and pulse remain crisp at every iPhone display scale.
public struct AssistantOrb: View {
    public var state: AssistantOrbState
    public var diameter: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    public init(state: AssistantOrbState, diameter: CGFloat = 144) {
        self.state = state
        self.diameter = max(32, diameter)
    }

    private var pulseDuration: Double {
        switch state {
        case .idle: 3.8
        case .listening: 1.8
        case .thinking: 1.2
        case .speaking: 0.72
        }
    }

    private var pulseAmount: CGFloat {
        switch state {
        case .idle: 0.012
        case .listening: 0.035
        case .thinking: 0.025
        case .speaking: 0.055
        }
    }

    private var accessibilityText: String {
        switch state {
        case .idle: "Alfred is idle"
        case .listening: "Alfred is listening"
        case .thinking: "Alfred is thinking"
        case .speaking: "Alfred is speaking"
        }
    }

    public var body: some View {
        ZStack {
            Canvas { context, size in
                var grid = Path()
                let spacing = max(14, diameter * 0.30)
                stride(from: CGFloat.zero, through: size.width, by: spacing).forEach { x in
                    grid.move(to: CGPoint(x: x, y: 0))
                    grid.addLine(to: CGPoint(x: x, y: size.height))
                }
                stride(from: CGFloat.zero, through: size.height, by: spacing).forEach { y in
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(grid, with: .color(Color.cyan.opacity(0.035)), lineWidth: 0.5)
            }
            .frame(width: diameter * 1.55, height: diameter * 1.55)

            // Deep navy halo, with a very restrained grid like the reference.
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color(red: 0.02, green: 0.20, blue: 0.62).opacity(0.42),
                            Color(red: 0.01, green: 0.05, blue: 0.20).opacity(0.12),
                            .clear
                        ],
                        center: .center,
                        startRadius: diameter * 0.12,
                        endRadius: diameter * 0.78
                    )
                )
                .frame(width: diameter * 1.62, height: diameter * 1.62)
                .blur(radius: diameter * 0.12)

            // Outer energy ring.
            Circle()
                .stroke(
                    LinearGradient(
                        colors: [
                            Color(red: 0.42, green: 0.94, blue: 1.0),
                            Color(red: 0.12, green: 0.43, blue: 1.0),
                            Color(red: 0.48, green: 0.34, blue: 1.0),
                            Color(red: 0.18, green: 0.70, blue: 1.0)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: max(1.2, diameter * 0.012)
                )
                .frame(width: diameter * 1.025, height: diameter * 1.025)
                .blur(radius: diameter * 0.008)
                .opacity(0.9)

            // Main glass-like orb.
            Circle()
                .fill(
                    RadialGradient(
                        stops: [
                            .init(color: Color(red: 0.02, green: 0.36, blue: 0.94), location: 0.02),
                            .init(color: Color(red: 0.015, green: 0.20, blue: 0.72), location: 0.52),
                            .init(color: Color(red: 0.012, green: 0.07, blue: 0.32), location: 0.88),
                            .init(color: Color(red: 0.03, green: 0.48, blue: 0.92), location: 1.0)
                        ],
                        center: .init(x: 0.38, y: 0.36),
                        startRadius: diameter * 0.01,
                        endRadius: diameter * 0.62
                    )
                )
                .overlay {
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.66, green: 1.0, blue: 1.0),
                                    Color(red: 0.13, green: 0.48, blue: 1.0),
                                    Color(red: 0.47, green: 0.40, blue: 1.0),
                                    Color(red: 0.19, green: 0.88, blue: 1.0)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: max(1.5, diameter * 0.018)
                        )
                }
                .overlay(alignment: .topLeading) {
                    Ellipse()
                        .fill(
                            RadialGradient(
                                colors: [.white.opacity(0.72), .white.opacity(0.12), .clear],
                                center: .center,
                                startRadius: 0,
                                endRadius: diameter * 0.20
                            )
                        )
                        .frame(width: diameter * 0.48, height: diameter * 0.26)
                        .blur(radius: diameter * 0.035)
                        .rotationEffect(.degrees(-34))
                        .offset(x: diameter * 0.15, y: diameter * 0.13)
                        .allowsHitTesting(false)
                }
                .frame(width: diameter, height: diameter)
                .shadow(color: Color.blue.opacity(0.65), radius: diameter * 0.22)
                .shadow(color: Color.cyan.opacity(0.24), radius: diameter * 0.42)
                .scaleEffect(reduceMotion ? 1 : (pulsing ? 1 + pulseAmount : 1 - pulseAmount))

            // During speech, subtle concentric waves radiate from the orb.
            if state == .speaking && !reduceMotion {
                ForEach(0..<2, id: \.self) { ring in
                    Circle()
                        .stroke(Color.cyan.opacity(pulsing ? 0.06 : 0.22), lineWidth: 1)
                        .frame(
                            width: diameter * (pulsing ? 1.20 + CGFloat(ring) * 0.15 : 1.08 + CGFloat(ring) * 0.15),
                            height: diameter * (pulsing ? 1.20 + CGFloat(ring) * 0.15 : 1.08 + CGFloat(ring) * 0.15)
                        )
                        .blur(radius: 1.2)
                }
            }
        }
        .frame(width: diameter * 1.55, height: diameter * 1.55)
        .background(Color(red: 0.003, green: 0.008, blue: 0.025))
        .accessibilityElement()
        .accessibilityLabel(accessibilityText)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: pulseDuration).repeatForever(autoreverses: true)) {
                pulsing = true
            }
        }
        .onChange(of: state) { _, _ in
            guard !reduceMotion else { return }
            pulsing = false
            withAnimation(.easeInOut(duration: pulseDuration).repeatForever(autoreverses: true)) {
                pulsing = true
            }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                pulsing = false
            } else {
                withAnimation(.easeInOut(duration: pulseDuration).repeatForever(autoreverses: true)) {
                    pulsing = true
                }
            }
        }
    }
}

