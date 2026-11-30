/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import OpenTelemetryApi
import protocol OpenTelemetrySdk.ReadableSpan
import SwiftUI
import Users

/// What the last change of user did, and proof of what left the app.
struct UserChange {
  let action: String
  let before: String
  let after: String
  /// `user.hash` on a span started after the change, read back from the span.
  let stamped: String?
  /// Whether any raw identifier is in the app's UserDefaults.
  let isRawStored: Bool

  var isChanged: Bool { before != after }

  /// Runs `change` and records what it did.
  static func record(_ action: String, raw: [String] = [], change: (UserManager) -> Void) -> UserChange {
    let manager = UserManagerProvider.getInstance()
    let before = manager.userHash
    change(manager)
    let span = OpenTelemetry.instance.tracerProvider.get(instrumentationName: debugScope)
      .spanBuilder(spanName: "[DEBUG] \(action)")
      .startSpan()
    let stamped = (span as? ReadableSpan)?.getAttributes()[SemanticConventions.User.hash.rawValue]?.description
    span.end()
    let defaults = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
    let stored = defaults.values.map { "\($0)" }
    return UserChange(action: action, before: before, after: manager.userHash, stamped: stamped,
                      isRawStored: raw.contains { identifier in stored.contains { $0.contains(identifier) } })
  }
}

struct UserIdEditorView: View {
  @Environment(\.dismiss) private var dismiss
  @State private var accountId = ""
  @State private var email = ""
  @State private var hash = ""
  @State private var userHash = UserManagerProvider.getInstance().userHash
  @State private var changeCount = 0
  @State private var change: UserChange?
  /// Every hash there has been since the sheet opened.
  @State private var seen: Set<String> = [UserManagerProvider.getInstance().userHash]
  @State private var isReturning = false

  private var identifiers: [String] {
    [accountId, email].filter { !$0.isEmpty }
  }

  var body: some View {
    NavigationView {
      List {
        Section("Live") {
          value("user.hash", userHash, color: .blue)
          row("Changes while open", "\(changeCount)")
        }

        if let change {
          Section("Last change: \(change.action)") {
            row("Result", result(of: change), color: color(of: change))
            value("Before", change.before, color: .secondary)
            value("After", change.after, color: color(of: change))
            row("On a new span", change.stamped == change.after ? "Same as After" : change.stamped ?? "missing",
                color: change.stamped == change.after ? .green : .red)
            row("Raw identifiers stored", change.isRawStored ? "Yes" : "None", color: change.isRawStored ? .red : .green)
          }
        }

        Section {
          field("Account ID", text: $accountId)
          field("Email", text: $email)
          Button("Hash and Set") {
            let identifiers = identifiers
            apply("setRawUserHash", raw: identifiers) { $0.setRawUserHash(identifiers) }
          }
          .disabled(identifiers.isEmpty)
        } header: {
          Text("Raw identifiers")
        } footer: {
          Text("Hashed at once with a key of this installation. Never stored, stamped or logged.")
        }

        Section {
          field("Hash", text: $hash)
          Button("Set Hash") {
            let hash = hash
            apply("setUserHash") { $0.setUserHash(hash) }
          }
          .disabled(hash.isEmpty)
        } header: {
          Text("A hash made elsewhere")
        } footer: {
          Text("Stamped exactly as given, so don't enter a raw identifier here.")
        }

        Section {
          Button("Reset", role: .destructive) {
            apply("reset") { $0.reset() }
          }
        } header: {
          Text("Sign out")
        } footer: {
          Text("Sets a new random hash. Signing in again as the same user gives the same hash as before.")
        }
      }
      .navigationTitle("Set User")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .navigationBarLeading) {
          Button("Close") { dismiss() }
        }
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: UserManager.didChangeNotification).receive(on: DispatchQueue.main)) { _ in
      userHash = UserManagerProvider.getInstance().userHash
      changeCount += 1
    }
  }

  private func apply(_ action: String, raw: [String] = [], change: (UserManager) -> Void) {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    let result = UserChange.record(action, raw: raw, change: change)
    withAnimation {
      self.change = result
      isReturning = seen.contains(result.after)
    }
    seen.insert(result.after)
  }

  private func result(of change: UserChange) -> String {
    if !change.isChanged { return "Same hash as before" }
    return isReturning ? "Back to an earlier hash" : "New hash"
  }

  private func color(of change: UserChange) -> Color {
    change.isChanged && !isReturning ? .orange : .green
  }

  private func field(_ title: String, text: Binding<String>) -> some View {
    TextField(title, text: text)
      .font(.system(.body, design: .monospaced))
      .autocorrectionDisabled()
      .textInputAutocapitalization(.never)
  }

  private func row(_ title: String, _ text: String, color: Color = .secondary) -> some View {
    HStack {
      Text(title)
        .font(.system(.caption, design: .monospaced, weight: .medium))
      Spacer()
      Text(text)
        .font(.system(.caption, design: .monospaced))
        .foregroundColor(color)
    }
  }

  private func value(_ title: String, _ text: String, color: Color) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title)
        .font(.system(.caption, design: .monospaced, weight: .medium))
      Text(text)
        .font(.system(.caption2, design: .monospaced))
        .foregroundColor(color)
        .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .combine)
  }
}
