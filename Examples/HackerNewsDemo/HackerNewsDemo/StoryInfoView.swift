/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import ScreenInstrumentation
import SwiftUI

// A story's details in a SwiftUI sheet, which the UIKit comments screen presents.
struct StoryInfoView: View {
  @Environment(\.dismiss) private var dismiss
  let story: HNStory

  var body: some View {
    NavigationView {
      List {
        LabeledContent("Author", value: story.by)
        LabeledContent("Score", value: "\(story.score)")
        LabeledContent("Comments", value: "\(story.descendants)")
        if let url = story.url {
          LabeledContent("Link", value: url)
        }
      }
      .otelScreen("Story Info")
      .navigationTitle(story.title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
  }
}
