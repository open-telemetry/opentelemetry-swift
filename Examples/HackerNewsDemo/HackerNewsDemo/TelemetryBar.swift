/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Combine
import SwiftUI
import UIKit

/// A floating bar naming the latest span or log record. Tap it to see the recent ones.
struct TelemetryBar: View {
  @ObservedObject var timeline = TelemetryTimeline.shared
  @State private var isExpanded = false

  private static let recentCount = 6

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        if let latest = timeline.latest {
          Image(systemName: TimelineStyle.icon(for: latest.entry.kind))
            .foregroundColor(TimelineStyle.color(for: latest.entry))
          Text(TimelineStyle.headline(latest.entry))
            .fontWeight(.semibold)
            .lineLimit(1)
            .truncationMode(.middle)
          Spacer(minLength: 4)
          Text(changeLabel(latest))
            .modifier(CapsuleStyle(background: TimelineStyle.color(for: latest.entry)))
        } else {
          Image(systemName: "waveform.path.ecg")
          Text("No telemetry yet")
            .fontWeight(.semibold)
          Spacer(minLength: 4)
        }
        Text("\(timeline.entries.count)")
          .foregroundColor(.secondary)
        Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
          .foregroundColor(.secondary)
      }
      if isExpanded {
        Divider()
        ForEach(timeline.entries.prefix(Self.recentCount)) { entry in
          HStack(spacing: 6) {
            Image(systemName: TimelineStyle.icon(for: entry.kind))
              .foregroundColor(TimelineStyle.color(for: entry))
              .frame(width: 16)
            Text(TimelineStyle.headline(entry))
              .lineLimit(1)
              .truncationMode(.middle)
            Spacer(minLength: 4)
            Text(TimelineStyle.badge(for: entry))
              .foregroundColor(.secondary)
          }
        }
        Button {
          if let latest = timeline.latest { timeline.filter = timeline.filter.revealing(latest.entry) }
          timeline.showTimeline?()
          withAnimation(TimelineStyle.toggleAnimation) { isExpanded = false }
        } label: {
          Label("Open timeline", systemImage: "list.bullet.rectangle")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
      }
    }
    .font(.system(.caption, design: .monospaced))
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    .shadow(radius: 4)
    .contentShape(Rectangle())
    .onTapGesture {
      withAnimation(TimelineStyle.toggleAnimation) { isExpanded.toggle() }
    }
    .animation(TimelineStyle.toggleAnimation, value: timeline.latest)
  }

  private func changeLabel(_ latest: TelemetryTimeline.Latest) -> String {
    switch latest.change {
    case .started: "started"
    case .ended: TimelineStyle.badge(for: latest.entry)
    case .emitted: TimelineStyle.badge(for: latest.entry)
    }
  }
}

/// A window above the app that shows `TelemetryBar` and passes every other touch through.
///
/// A separate window keeps the bar above sheets and out of the app's own view hierarchy. It
/// sits above the tab bar, so it does not cover a bar pinned to the top of the screen.
final class TelemetryBarWindow: UIWindow {
  private var cancellable: AnyCancellable?
  /// The bar's frame in window coordinates. Touches outside it reach the app beneath.
  private var barFrame: CGRect = .zero

  override init(windowScene: UIWindowScene) {
    super.init(windowScene: windowScene)
    windowLevel = .alert + 1
    backgroundColor = .clear

    let host = UIHostingController(rootView: TelemetryBarContainer { [weak self] frame in
      self?.barFrame = frame
    })
    host.view.backgroundColor = .clear
    rootViewController = host

    cancellable = TelemetryTimeline.shared.$isBarEnabled
      .receive(on: DispatchQueue.main)
      .sink { [weak self] isEnabled in self?.isHidden = !isEnabled }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  // SwiftUI handles touches in the hosting view itself, so the view a hit test returns cannot
  // tell the bar from the empty space around it; the bar's frame can.
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    barFrame.contains(point) ? super.hitTest(point, with: event) : nil
  }
}

private struct TelemetryBarContainer: View {
  let onBarFrameChange: (CGRect) -> Void

  private static let margin: CGFloat = 12
  /// Keeps the bar clear of the tab bar beneath it.
  private static let tabBarClearance: CGFloat = 56

  var body: some View {
    VStack {
      Spacer()
      // Measured inside the margin, so taps beside the bar reach the app.
      TelemetryBar()
        .background(GeometryReader { proxy in
          Color.clear
            .onAppear { onBarFrameChange(proxy.frame(in: .global)) }
            .onChange(of: proxy.frame(in: .global)) { onBarFrameChange($0) }
        })
        .padding(.horizontal, Self.margin)
    }
    .padding(.bottom, Self.tabBarClearance)
    .ignoresSafeArea(.keyboard)
  }
}
