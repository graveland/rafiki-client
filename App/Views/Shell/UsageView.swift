import RafikiKit
import SwiftUI

/// The Claude subscription's two limits as small gauges. A click tells when they reset and
/// whether the pace so far reaches one first. Draws nothing while the server knows nothing
/// current.
struct UsageView: View {
    let model: AppModel
    @State private var showsDetails = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let windows = model.usage.windows(now: context.date)
            if !windows.isEmpty {
                Button {
                    showsDetails = true
                } label: {
                    HStack(spacing: 12) {
                        ForEach(windows) { UsageGauge(window: $0, now: context.date) }
                    }
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Claude usage")
                .popover(isPresented: $showsDetails) {
                    UsageDetails(windows: windows, now: context.date)
                        .presentationCompactAdaptation(.popover)
                }
            }
        }
    }
}

/// Keeps the usage of the open server current while the view is on screen.
struct UsageFollower: ViewModifier {
    let model: AppModel

    private var following: ObjectIdentifier? {
        guard let session = model.session, session.isOnline else { return nil }
        return ObjectIdentifier(session)
    }

    func body(content: Content) -> some View {
        content.task(id: following) {
            guard following != nil, let client = model.session?.client else { return }
            await model.usage.follow(client)
        }
    }
}

extension UsageWindow.Level {
    fileprivate var tint: Color {
        switch self {
        case .normal: .green
        case .warning: .orange
        case .critical: .red
        }
    }
}

private struct UsageGauge: View {
    let window: UsageWindow
    let now: Date

    var body: some View {
        HStack(spacing: 5) {
            Text(window.id).foregroundStyle(.secondary)
            UsageMeter(window: window).frame(width: 44)
            Text(window.percent)
                .fontWeight(.semibold)
                .foregroundStyle(window.level == .normal ? Color.primary : window.level.tint)
            if let left = window.left(now: now) {
                Text(left).foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Claude \(window.id) usage \(window.percent)"
                + (window.left(now: now).map { ", resets in \($0)" } ?? ""))
    }
}

private struct UsageMeter: View {
    let window: UsageWindow

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.secondary.opacity(0.25))
                Capsule()
                    .fill(window.level.tint)
                    .frame(width: geometry.size.width * min(max(window.used, 0.03), 1))
            }
        }
        .frame(height: 5)
    }
}

private struct UsageDetails: View {
    let windows: [UsageWindow]
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Claude usage").font(.headline)
            ForEach(windows) { window in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(window.id == "5h" ? "5 hours" : "7 days")
                        Spacer()
                        Text(window.percent).fontWeight(.semibold).monospacedDigit()
                    }
                    UsageMeter(window: window)
                    if let resetAt = window.resetAt, let left = window.left(now: now) {
                        Text(
                            "Resets \(resetAt.formatted(.dateTime.weekday(.abbreviated).hour().minute())), in \(left)"
                        )
                        .foregroundStyle(.secondary)
                    }
                    if let warning = window.warning(now: now) {
                        Text(warning)
                            .foregroundStyle(window.level == .critical ? .red : .orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.callout)
            }
        }
        .padding(16)
        .frame(width: 300)
    }
}
