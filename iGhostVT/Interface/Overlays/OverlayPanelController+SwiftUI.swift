//
//  OverlayPanelController+SwiftUI.swift
//  iGhostVT
//

import SwiftUI

// Only the SwiftUI interface needs this. Goes away with it.

extension OverlayPanelController {
    func install(_ pane: some View) {
        let host = UIHostingController(rootView: pane.interfaceTextSize().interfaceAccent().interfaceAppearance())
        host.view.backgroundColor = .clear
        addChild(host)
        view.addSubview(host.view)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
    }
}

#if targetEnvironment(macCatalyst)
    struct AlertPane: View {
        @ObservedObject var content: AlertContent
        let actions: [AlertAction]

        var body: some View {
            AlertBackdrop {
                AlertCardView(
                    title: content.title,
                    message: content.message,
                    actions: actions,
                    progress: content.progress,
                )
            }
        }
    }
#endif
