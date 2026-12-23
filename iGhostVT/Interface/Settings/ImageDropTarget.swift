//
//  ImageDropTarget.swift
//  iGhostVT
//

#if !targetEnvironment(macCatalyst)
    import SwiftUI
    import UIKit

    extension View {
        /// Accepts an image dropped anywhere on the hosting controller's screen.
        /// SwiftUI `onDrop` on a `Form` is intercepted by the underlying `UICollectionView` drop delegate,
        /// so this installs a `UIDropInteraction` on the hosting root view and clears list drop delegates.
        func onImageDrop(perform action: @escaping (UIImage) -> Void) -> some View {
            background(ImageDropTarget(onImage: action).frame(width: 0, height: 0))
        }
    }

    private struct ImageDropTarget: UIViewRepresentable {
        let onImage: (UIImage) -> Void

        func makeUIView(context _: Context) -> AnchorView {
            AnchorView()
        }

        func updateUIView(_ view: AnchorView, context _: Context) {
            view.delegate.onImage = onImage
            // SwiftUI can reattach the collection view's drop delegate on updates.
            DispatchQueue.main.async { view.disableListDrops() }
        }

        final class AnchorView: UIView {
            let delegate = Delegate()
            private var interaction: UIDropInteraction?

            override func didMoveToWindow() {
                super.didMoveToWindow()
                if let interaction {
                    interaction.view?.removeInteraction(interaction)
                    self.interaction = nil
                }
                guard window != nil, let host = hostingView() else { return }
                let interaction = UIDropInteraction(delegate: delegate)
                host.addInteraction(interaction)
                self.interaction = interaction
                DispatchQueue.main.async { [weak self] in self?.disableListDrops() }
            }

            func disableListDrops() {
                if let host = interaction?.view {
                    Self.disableListDrops(in: host)
                }
            }

            private static func disableListDrops(in view: UIView) {
                if let list = view as? UICollectionView {
                    list.dropDelegate = nil
                }
                view.subviews.forEach(disableListDrops(in:))
            }

            private func hostingView() -> UIView? {
                var view = superview
                while let current = view {
                    if current.next is UIViewController {
                        return current
                    }
                    view = current.superview
                }
                return nil
            }
        }

        final class Delegate: NSObject, UIDropInteractionDelegate {
            var onImage: ((UIImage) -> Void)?

            func dropInteraction(_: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
                session.canLoadObjects(ofClass: UIImage.self)
            }

            func dropInteraction(_: UIDropInteraction, sessionDidUpdate _: UIDropSession) -> UIDropProposal {
                UIDropProposal(operation: .copy)
            }

            func dropInteraction(_: UIDropInteraction, performDrop session: UIDropSession) {
                guard let item = session.items.first(where: { $0.itemProvider.canLoadObject(ofClass: UIImage.self) })
                else { return }
                item.itemProvider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
                    guard let image = object as? UIImage else { return }
                    DispatchQueue.main.async {
                        self?.onImage?(image)
                    }
                }
            }
        }
    }
#endif
