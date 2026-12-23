import Observation
import SwiftUI

/// Everything the island shows.
nonisolated struct IslandContent: Equatable {
    enum Activity { case counting, away, paused }
    enum Nudge: Equatable {
        enum Kind { case walk, mouth }
        case walk(snoozeMinutes: Int)
        /// The photo is a JPEG, nil when photos are off.
        case mouth(photo: Data?)

        var kind: Kind {
            switch self {
            case .walk: .walk
            case .mouth: .mouth
            }
        }
    }

    /// Your calendar, already worded.
    struct Schedule: Equatable {
        /// Beside the notch, such as "22m left". Nil keeps session time there.
        var pill: String?
        var title: String
        var detail: String
    }

    /// Whole minutes at the Mac this session.
    var minutes: Int
    var activity: Activity
    /// What the walk timer is doing, such as "Walk in 23 min".
    var detail: String
    /// Set while a nudge is waiting for an answer.
    var nudge: Nudge?
    /// Nil when Cadence isn't shown.
    var schedule: Schedule?

    var isWalkDue: Bool { nudge?.kind == .walk }

    /// The one thing beside the notch. A nudge keeps session time there.
    var pill: String { schedulePill ?? shortTime }
    var schedulePill: String? { nudge == nil ? schedule?.pill : nil }

    var shortTime: String { minutes < 1 ? "<1m" : ScheduleText.length(TimeInterval(minutes * 60)) }
    var longTime: String {
        minutes < 1 ? "less than a minute" : minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }
}

nonisolated enum IslandAction { case walk, snooze, reset, togglePause, fixed, wrongCall, dismissMouth }

@Observable
final class IslandModel {
    var presentation = NotchGeometry.Presentation.hidden
    var geometry: NotchGeometry
    var content: IslandContent
    /// Off just after it drops down, so a click meant for the app underneath can't answer it.
    var isArmed = false
    @ObservationIgnored let onAction: (IslandAction) -> Void

    init(content: IslandContent, geometry: NotchGeometry, onAction: @escaping (IslandAction) -> Void) {
        self.content = content
        self.geometry = geometry
        self.onAction = onAction
    }
}

struct IslandView: View {
    let model: IslandModel
    private static let green = Color(red: 0.36, green: 0.80, blue: 0.56)
    private static let orange = Color(red: 1.0, green: 0.66, blue: 0.28)

    var body: some View {
        let size = model.geometry.size(model.presentation)
        let isExpanded = model.presentation.isOpen
        ZStack(alignment: .top) {
            switch model.presentation {
            case .hidden: EmptyView()
            case .compact: compact.transition(.opacity)
            case .expanded, .scheduled, .photo: opened.transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .top)))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .background(.black)
        .clipShape(.rect(bottomLeadingRadius: isExpanded ? 26 : 11, bottomTrailingRadius: isExpanded ? 26 : 11))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }

    private var content: IslandContent { model.content }

    private var figureColor: Color {
        if content.isWalkDue { return Self.orange }
        return content.activity == .counting ? Self.green : .white.opacity(0.5)
    }

    private func figure(height: CGFloat) -> some View {
        WalkingFigure(isWalking: content.activity == .counting, height: height).foregroundStyle(figureColor)
    }

    private var compact: some View {
        HStack {
            figure(height: 18)
            Spacer()
            Text(content.pill)
                .monospacedDigit()
                .foregroundStyle(pillColor)
        }
        .font(.system(size: 13, weight: .semibold))
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: model.geometry.top.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
    }

    private var pillColor: Color {
        if content.isWalkDue { return Self.orange }
        // Pausing stops session time, not your calendar.
        return content.activity == .paused && content.schedulePill == nil ? .white.opacity(0.5) : .white
    }

    private var spokenLabel: String {
        let session = "At your Mac for \(content.longTime). \(content.detail)"
        guard let schedule = content.schedule else { return session }
        return "\(schedule.title). \(schedule.detail). \(session)"
    }

    private var opened: some View {
        Group {
            if case .mouth(let photo) = content.nudge {
                mouth(photo)
            } else if model.presentation == .scheduled, let schedule = content.schedule {
                VStack(spacing: 0) {
                    scheduleRow(schedule).frame(height: NotchGeometry.scheduleHeight)
                    session.frame(height: NotchGeometry.Presentation.expanded.rowHeight)
                }
            } else {
                session
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 20)
        .frame(height: model.presentation.rowHeight)
        .padding(.top, model.geometry.size(model.presentation).height - model.presentation.rowHeight)
    }

    private func mouth(_ photo: Data?) -> some View {
        HStack(spacing: 14) {
            Group {
                if let image = photo.flatMap(NSImage.init(data:)) {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "mouth").font(.system(size: 30)).foregroundStyle(Self.green)
                }
            }
            .frame(width: 88, height: 88)
            .background(.white.opacity(0.1))
            .clipShape(.rect(cornerRadius: 16))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Your mouth’s open").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                Text("Lips together").font(.system(size: 12)).foregroundStyle(.white.opacity(0.65))
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                button("Wrong call", .wrongCall)
                button("Fixed it", .fixed, isMain: true)
            }
            .fixedSize()
            .allowsHitTesting(model.isArmed)
        }
    }

    private func scheduleRow(_ schedule: IslandContent.Schedule) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "calendar")
                .font(.system(size: 18))
                .foregroundStyle(.white.opacity(0.65))
                // As wide as the figure below it, so the text lines up.
                .frame(width: 34 * 0.8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(schedule.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                Text(schedule.detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.65))
            }
            .monospacedDigit()
            Spacer(minLength: 0)
            if let pill = schedule.pill {
                Text(pill).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).monospacedDigit().fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var session: some View {
        HStack(spacing: 12) {
            figure(height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(content.isWalkDue ? "Time for a walk" : "At your Mac for \(content.longTime)")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                Text(content.isWalkDue ? "At your Mac for \(content.longTime)" : content.detail)
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.65))
            }
            .monospacedDigit()
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                button("Reset", .reset).accessibilityLabel("Reset session")
                if case .walk(let snoozeMinutes) = content.nudge {
                    button("Snooze \(snoozeMinutes) min", .snooze)
                    button("Walk", .walk, isMain: true)
                } else if content.activity == .paused {
                    button("Resume", .togglePause, isMain: true)
                } else {
                    button("Pause", .togglePause)
                }
            }
            .fixedSize()
            .allowsHitTesting(model.isArmed)
        }
    }

    private func button(_ title: String, _ action: IslandAction, isMain: Bool = false) -> some View {
        Button(title) { model.onAction(action) }
            .buttonStyle(PillButtonStyle(fill: isMain ? Self.green : .white.opacity(0.16), text: isMain ? .black : .white))
    }
}

/// The system styles turn grey in a window without keyboard focus, and this one never has it.
private struct PillButtonStyle: ButtonStyle {
    let fill: Color
    let text: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(text)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(fill, in: .capsule)
            .contentShape(.capsule)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
