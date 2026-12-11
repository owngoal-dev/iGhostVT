//
//  TerminalSessionActivityWidget.swift
//  iGhostVTWidgets
//

import ActivityKit
import Foundation
import SwiftUI
import WidgetKit

/// Display name from each target's Info.plist (`WIDGETS_DISPLAY_NAME`: iGhostVT or Ghost Remote).
enum AppName {
    static let text = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "iGhostVT"
}

enum Palette {
    static let accent = Color("WidgetAccent")
    static let starting = Color("WidgetStarting")
    static let failed = Color("WidgetFailed")
}

@available(iOS 16.2, *)
struct TerminalSessionActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TerminalSessionAttributes.self) { context in
            LockScreenView(state: context.state)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    // Same inset as IslandSummary's, so the name sits flush
                    // over the number below it.
                    Text(verbatim: AppName.text)
                        .font(.subheadline.weight(.bold))
                        .fontDesign(.rounded)
                        .padding(.leading, Spacing.line)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Image("GhostGlyph")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 22, height: 22)
                        .padding(.trailing, Spacing.line)
                        .accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    IslandSummary(state: context.state)
                }
            } compactLeading: {
                Image("GhostGlyph")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 20, height: 20)
                    .accessibilityLabel(Text(verbatim: AppName.text))
            } compactTrailing: {
                // Up for remote access alone: the network glyph, not a 0.
                if context.state.totalCount == 0, context.state.remoteAccess != nil {
                    Image(systemName: "network")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Palette.accent)
                        .accessibilityLabel("Remote access on")
                } else {
                    Text("\(context.state.totalCount)")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                }
            } minimal: {
                Image("GhostGlyph")
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel(Text(verbatim: AppName.text))
            }
        }
    }
}

@available(iOS 16.2, *)
private struct IslandSummary: View {
    let state: TerminalSessionAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.line) {
            if let summary = state.summaryLine {
                Text(summary)
                    .font(.subheadline)
                    .opacity(0.6)
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }
            if let remote = state.remoteAccess {
                RemoteAccessLine(remote: remote)
            }
            SessionRows(state: state, limit: state.remoteAccess == nil ? 2 : 1)
        }
        .padding(Spacing.line)
        .fontDesign(.rounded)
        .animation(.easeInOut(duration: 0.35), value: state)
    }
}

#if DEBUG

    /// Live Activity `#Preview` requires iOS 17.0 while the extension deploys to 15.0; scoped here because freestanding macros take no `@available`.
    @available(iOS 17.0, *)
    private enum IslandPreviews {
        #Preview("Island Expanded", as: .dynamicIsland(.expanded), using: TerminalSessionAttributes.preview) {
            TerminalSessionActivityWidget()
        } contentStates: {
            TerminalSessionAttributes.ContentState.typical
            TerminalSessionAttributes.ContentState.crowded
        }

        #Preview("Island Compact", as: .dynamicIsland(.compact), using: TerminalSessionAttributes.preview) {
            TerminalSessionActivityWidget()
        } contentStates: {
            TerminalSessionAttributes.ContentState.typical
            TerminalSessionAttributes.ContentState.crowded
        }

        #Preview("Island Minimal", as: .dynamicIsland(.minimal), using: TerminalSessionAttributes.preview) {
            TerminalSessionActivityWidget()
        } contentStates: {
            TerminalSessionAttributes.ContentState.typical
            TerminalSessionAttributes.ContentState.crowded
        }
    }

#endif
