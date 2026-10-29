// ReturnTipOverlay.swift
// OSGKeyboard · Main App
//
// Shown after a keyboard → app handoff when we could not return to the previous
// app on our own. It does one thing: point at the system's back control.
//
// iOS draws a small "◀ <previous app>" at the top-left whenever this app was
// opened from another one. We cannot move or restyle it, so the tip is just a
// light scrim, an arrow aimed at it, and a single sentence. It names no app —
// the system control already does, and it works even when we could not tell
// which app the user came from.

import OSGKeyboardShared
import SwiftUI

struct ReturnTipOverlay: View {
    @Environment(\.themePalette) private var palette: ThemePalette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Called when the user taps anywhere on the tip.
    let onDismiss: () -> Void

    /// Drives the gentle up-and-down nudge of the arrow.
    @State private var nudge = false

    /// Veil over the page: light enough that the app stays visible underneath,
    /// opaque enough that the centred sentence remains easy to read.
    private let scrimOpacity = 0.88

    var body: some View {
        ZStack(alignment: .topLeading) {
            palette.background
                .opacity(scrimOpacity)
                .ignoresSafeArea()

            arrowGuide
                .padding(.leading, 14)
                // This stack starts at the top safe-area edge (the status bar's
                // bottom), where the system back control sits just above. A small
                // negative inset tucks the arrow's tip right under it on every device.
                .padding(.top, -6)
                .offset(y: nudge ? 4 : -2)

            Text("flow.returnTip.message")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Spacing.xl)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onDismiss)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                nudge = true
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("flow.returnTip.message"))
        .accessibilityHint(Text("flow.returnTip.a11y.hint"))
        .accessibilityAddTraits(.isButton)
    }

    // MARK: - Pieces

    /// Curved arrow plus its one-line caption, pointing up-left at the system control.
    private var arrowGuide: some View {
        VStack(alignment: .leading, spacing: 4) {
            ReturnTipArrow()
                .stroke(
                    palette.accent,
                    style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round)
                )
                .frame(width: 60, height: 50)
            Text("flow.returnTip.arrowHint")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.accent)
        }
        .accessibilityHidden(true)
    }
}

/// Hand-drawn style curved arrow whose head points up-left.
private struct ReturnTipArrow: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let start = CGPoint(x: rect.minX + 0.50 * rect.width, y: rect.maxY)
        let end = CGPoint(x: rect.minX + 0.12 * rect.width, y: rect.minY + 3)
        let control = CGPoint(x: rect.minX + 0.55 * rect.width, y: rect.minY + 0.25 * rect.height)
        path.move(to: start)
        path.addQuadCurve(to: end, control: control)

        // Arrow head: two short strokes fanned ±30° off the curve's end tangent.
        let dx = end.x - control.x
        let dy = end.y - control.y
        let length = max(hypot(dx, dy), 0.001)
        let ux = dx / length
        let uy = dy / length
        let headLength: CGFloat = 11
        for sign in [CGFloat(1), CGFloat(-1)] {
            let angle = sign * .pi / 6
            let rx = -(ux * cos(angle) - uy * sin(angle))
            let ry = -(ux * sin(angle) + uy * cos(angle))
            path.move(to: end)
            path.addLine(to: CGPoint(x: end.x + rx * headLength, y: end.y + ry * headLength))
        }
        return path
    }
}
