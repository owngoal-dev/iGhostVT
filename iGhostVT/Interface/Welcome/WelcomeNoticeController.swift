//
//  WelcomeNoticeController.swift
//  iGhostVT
//

import UIKit

/// The last page: the disclaimer of the license, and the way to all licenses.
final class WelcomeNoticeController: WelcomePageController {
    init(onProceed: @escaping () -> Void) {
        super.init(button: String(localized: "Get Started"), onProceed: onProceed)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let disclaimer = StyledLabel(.detail, color: .secondaryLabel)
        disclaimer.text = LicenseCatalog.disclaimer
        // In English whatever the language of the app: from the left, and read out as English.
        disclaimer.semanticContentAttribute = .forceLeftToRight
        disclaimer.textAlignment = .left
        disclaimer.accessibilityLanguage = "en"
        addHeading(String(localized: "License and Disclaimer"), message: disclaimer)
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
