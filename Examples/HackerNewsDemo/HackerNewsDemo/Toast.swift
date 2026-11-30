/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import UIKit

/// A label at the top of the window, above whatever screen is showing. It takes no touches.
enum Toast {
  static let height: CGFloat = 40
  static let topInset: CGFloat = 20

  static var window: UIWindow? {
    (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first
  }

  static func make(text: String, color: UIColor = .systemRed, width: CGFloat = 200,
                   topInset: CGFloat = Toast.topInset, in window: UIWindow) -> UILabel {
    let toast = UILabel()
    toast.text = text
    toast.font = .systemFont(ofSize: 16, weight: .medium)
    toast.textColor = .white
    toast.backgroundColor = color.withAlphaComponent(0.9)
    toast.textAlignment = .center
    toast.layer.cornerRadius = 8
    toast.clipsToBounds = true
    toast.translatesAutoresizingMaskIntoConstraints = false

    window.addSubview(toast)
    NSLayoutConstraint.activate([
      toast.centerXAnchor.constraint(equalTo: window.centerXAnchor),
      toast.topAnchor.constraint(equalTo: window.safeAreaLayoutGuide.topAnchor, constant: topInset),
      toast.widthAnchor.constraint(equalToConstant: width),
      toast.heightAnchor.constraint(equalToConstant: height)
    ])

    return toast
  }
}

/// A toast that stays while a test runs, with a timeline below its text.
@MainActor
final class TimelineToast {
  private let color: UIColor
  /// Which row it takes, so that toasts of tests running together don't overlap.
  private let row: Int
  private var label: UILabel?
  private var timeline: UIProgressView?
  private var hiding: DispatchWorkItem?

  init(color: UIColor, row: Int) {
    self.color = color
    self.row = row
  }

  func show(text: String, progress: Double) {
    hiding?.cancel()
    hiding = nil
    if label == nil { create() }
    label?.text = text
    timeline?.progress = Float(progress)
    // A sheet presented since would cover it.
    if let label { label.superview?.bringSubviewToFront(label) }
  }

  private func hide() {
    label?.removeFromSuperview()
    label = nil
    timeline = nil
  }

  /// Shows a last message for two seconds.
  func finish(text: String) {
    show(text: text, progress: 1)
    let hiding = DispatchWorkItem { [weak self] in self?.hide() }
    self.hiding = hiding
    DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: hiding)
  }

  private func create() {
    guard let window = Toast.window else { return }
    let label = Toast.make(text: "", color: color, width: 220,
                           topInset: Toast.topInset + CGFloat(row) * (Toast.height + 8), in: window)
    label.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
    label.adjustsFontSizeToFitWidth = true
    label.minimumScaleFactor = 0.6
    let timeline = UIProgressView(progressViewStyle: .bar)
    timeline.progressTintColor = .white
    timeline.trackTintColor = UIColor.white.withAlphaComponent(0.35)
    timeline.translatesAutoresizingMaskIntoConstraints = false
    label.addSubview(timeline)
    NSLayoutConstraint.activate([
      timeline.leadingAnchor.constraint(equalTo: label.leadingAnchor, constant: 12),
      timeline.trailingAnchor.constraint(equalTo: label.trailingAnchor, constant: -12),
      timeline.bottomAnchor.constraint(equalTo: label.bottomAnchor, constant: -4),
      timeline.heightAnchor.constraint(equalToConstant: 3)
    ])
    self.label = label
    self.timeline = timeline
  }
}
