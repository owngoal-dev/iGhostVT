//
//  WelcomeNoticeController.swift
//  iGhostVT
//

import UIKit

/// The last page: the license, and what nobody answers for.
final class WelcomeNoticeController: WelcomePageController {
    init(onProceed: @escaping () -> Void) {
        super.init(button: String(localized: "Get Started"), onProceed: onProceed)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addHeading(String(localized: "License and Disclaimer"))
        let items = EditionText.welcomeNotices.map(WelcomeItemView.init)
        items.forEach(column.addArrangedSubview)
        if let last = items.last {
            column.setCustomSpacing(DS.Padding.xl, after: last)
        }
        column.addArrangedSubview(WelcomeCardView(links()))
    }

    private func links() -> [WelcomeCardRow] {
        let licenses = WelcomeCardRow(
            title: String(localized: "Licenses"),
            mark: "chevron.forward",
            markColor: .tertiaryLabel
        ) { [weak self] in
            self?.navigationController?.pushViewController(LicensesController(), animated: true)
        }
        var rows = [licenses]
        #if GHOST_REMOTE
            rows.append(WelcomeCardRow(
                title: EditionText.privacyPolicy,
                mark: "arrow.up.forward",
                markColor: .tertiaryLabel
            ) {
                openInSystem(PrivacyPolicy.url)
            })
        #endif
        return rows
    }
}
