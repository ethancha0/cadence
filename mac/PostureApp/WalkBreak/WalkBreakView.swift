import Observation
import SwiftUI

@Observable
final class WalkBreakModel {
    let start: Date
    let end: Date
    var isDone = false
    @ObservationIgnored let onCancel: () -> Void

    init(start: Date, end: Date, onCancel: @escaping () -> Void) {
        self.start = start
        self.end = end
        self.onCancel = onCancel
    }
}

/// Dims whatever is on screen and counts down the walk.
struct WalkBreakView: View {
    let model: WalkBreakModel

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: model.isDone ? "checkmark.circle" : "figure.walk")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Color(red: 0.36, green: 0.80, blue: 0.56))
                .accessibilityHidden(true)
            if model.isDone {
                Text("Walk done").font(.system(size: 56, weight: .semibold))
                Text("Welcome back. Your timer starts over now.").font(.title2)
            } else {
                Text(timerInterval: model.start...model.end, countsDown: true)
                    .font(.system(size: 96, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text("Go stretch your legs. Your Mac will be here when you’re back.").font(.title2)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.82))
        .overlay(alignment: .topLeading) {
            Button(action: model.onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(0.18), in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.isDone ? "Close" : "Cancel walk")
            // Clear of the menu bar and the notch.
            .padding(.top, 56)
            .padding(.leading, 32)
        }
        .ignoresSafeArea()
    }
}
