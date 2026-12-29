//
//  DoubleConfirm.swift
//  Tamio
//
//  Created by Lakr Aream on 2022/2/9.
//

import SwiftUI
import TamioModule

extension UIBridge {
    /// ConfirmDialog: the title names the thing, one sentence of consequence,
    /// a verb on the confirming button and Cancel.
    static func requiresConfirmation(
        message: String,
        informative: String? = nil,
        confirmTitle: String = String(localized: "Continue"),
        destructive: Bool = true,
        confirmation: @escaping (Bool) -> Void
    ) {
        if TamioStore.shared.disableConformation {
            confirmation(true)
            return
        }
        let alert = UIAlertController(title: message, message: informative, preferredStyle: .alert)
        let finish: (Bool) -> Void = { [weak alert] confirmed in
            // Wait for the alert's dismissal transition before running the
            // callback so callers that dismiss a parent sheet or present a
            // follow-up controller aren't swallowed by the dismissing alert.
            DispatchQueue.main.async {
                if let coordinator = alert?.transitionCoordinator ?? alert?.presentingViewController?.transitionCoordinator {
                    coordinator.animate(alongsideTransition: nil) { _ in
                        confirmation(confirmed)
                    }
                } else {
                    confirmation(confirmed)
                }
            }
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel, handler: { _ in
            finish(false)
        }))
        alert.addAction(UIAlertAction(title: confirmTitle, style: destructive ? .destructive : .default, handler: { _ in
            finish(true)
        }))
        UIWindow.shutUpKeyWindow?.topMostViewController?.present(alert, animated: true, completion: nil)
    }
}
