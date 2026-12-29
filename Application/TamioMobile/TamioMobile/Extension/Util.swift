//
//  Util.swift
//  TamioMobile
//
//  Created by Lakr Aream on 2022/3/3.
//

import Foundation
import LocalAuthentication
import SwiftUI
import TamioModule
import UIKit

let preferredPopOverSize = CGSize(width: 700, height: 555)

enum TamioUtil {
    private static func deviceHasPassword() -> Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    typealias DeviceOwnershipCheckSuccess = Bool
    static func deviceOwnershipAuthenticate(onComplete: @escaping (DeviceOwnershipCheckSuccess) -> Void) {
        DispatchQueue.global().async {
            guard deviceHasPassword() else {
                onMainThread {
                    onComplete(true)
                }
                return
            }
            let context = LAContext()
            let reason = String(localized: "Authenticate to access sensitive credentials or unlock Tamio.")
            context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: reason
            ) { success, error in
                onMainThread {
                    if success {
                        debugPrint(#function, "success")
                        onComplete(true)
                    } else {
                        debugPrint(#function, "failure", error?.localizedDescription ?? "Unknown Error")
                        onComplete(false)
                    }
                }
            }
        }
    }

    /// Presents a SwiftUI view in a form-sheet hosting controller over the
    /// topmost view controller. Shared by all modal picker flows. When the
    /// window cannot take a modal right now — a sheet is still animating
    /// out — the present waits in PresentationQueue and `completion` hears
    /// whether it went up.
    @MainActor static func presentModalSheet(rootView: some View, completion: ((Bool) -> Void)? = nil) {
        let controller = UIHostingController(rootView: rootView)
        controller.isModalInPresentation = true
        controller.modalTransitionStyle = .coverVertical
        controller.modalPresentationStyle = .formSheet
        controller.preferredContentSize = preferredPopOverSize
        PresentationQueue.present(controller, completion: completion)
    }

    /// Presents a SwiftUI view with a direct UIKit dismiss closure so forms
    /// with active keyboards close immediately without fighting SwiftUI's
    /// Environment.dismiss bridge across a UIHostingController + NavigationStack.
    @MainActor static func presentModalSheet(
        @ViewBuilder content: @escaping (_ dismissModal: @escaping () -> Void) -> some View,
        completion: ((Bool) -> Void)? = nil
    ) {
        let controller = UIHostingController<AnyView>(rootView: AnyView(EmptyView()))
        controller.rootView = AnyView(content { [weak controller] in
            controller?.view.endEditing(true)
            controller?.dismiss(animated: true)
        })
        controller.isModalInPresentation = true
        controller.modalTransitionStyle = .coverVertical
        controller.modalPresentationStyle = .formSheet
        controller.preferredContentSize = preferredPopOverSize
        PresentationQueue.present(controller, completion: completion)
    }

    static func selectIdentity() async -> RDIdentity.ID? {
        debugPrint("Picking Identity")
        return await withCheckedContinuation { continuation in
            Task { @MainActor in
                var resumed = false
                func resumeOnce(_ value: RDIdentity.ID?) {
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: value)
                }
                let nav = UINavigationController()
                let vc = PickIdentityTableController(
                    initialSelection: nil,
                    onChange: { _ in },
                    onCancel: { [weak nav] in
                        if let nav, nav.presentingViewController != nil {
                            nav.dismissModalSheet(animated: true)
                        }
                        resumeOnce(nil)
                    },
                    onDone: { [weak nav] chosen in
                        if let nav, nav.presentingViewController != nil {
                            nav.dismissModalSheet(animated: true)
                        }
                        resumeOnce(chosen)
                    }
                )
                nav.viewControllers = [vc]
                nav.modalPresentationStyle = .formSheet
                nav.preferredContentSize = preferredPopOverSize
                nav.isModalInPresentation = false
                nav.modalTransitionStyle = .coverVertical
                nav.presentationController?.delegate = vc
                PresentationQueue.present(nav) { presented in
                    // No window took the picker: report no selection
                    // instead of leaking the continuation.
                    if !presented { resumeOnce(nil) }
                }
            }
        }
    }

    static func selectMachine(canSelectMany: Bool = true) async -> [RDMachine.ID] {
        debugPrint("Picking Machine")
        return await withCheckedContinuation { continuation in
            Task { @MainActor in
                var resumed = false
                func resumeOnce(_ value: [RDMachine.ID]) {
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: value)
                }
                let nav = UINavigationController()
                let vc = PickMachineTableController(
                    canSelectMany: canSelectMany,
                    initialSelection: [],
                    onChange: { _ in },
                    onCancel: { [weak nav] in
                        if let nav, nav.presentingViewController != nil {
                            nav.dismissModalSheet(animated: true)
                        }
                        resumeOnce([])
                    },
                    onDone: { [weak nav] chosen in
                        if let nav, nav.presentingViewController != nil {
                            nav.dismissModalSheet(animated: true)
                        }
                        resumeOnce(chosen)
                    }
                )
                nav.viewControllers = [vc]
                nav.modalPresentationStyle = .formSheet
                nav.preferredContentSize = preferredPopOverSize
                nav.isModalInPresentation = false
                nav.modalTransitionStyle = .coverVertical
                nav.presentationController?.delegate = vc
                PresentationQueue.present(nav) { presented in
                    if !presented { resumeOnce([]) }
                }
            }
        }
    }

    static func selectOneMachine() async -> [RDMachine.ID] {
        await selectMachine(canSelectMany: false)
    }

    static func createExecuteFor(snippet: RDSnippet) {
        Task {
            let machineIds = await selectMachine()
            debugPrint(machineIds)
            guard !machineIds.isEmpty else {
                return
            }
            await MainActor.run {
                let context = SnippetExecuteContext(snippet: snippet, machineGroup: machineIds.map { machineId in
                    TamioStore.shared.machineGroup[machineId]
                })
                let nav = UINavigationController()
                let vc = SnippetExecuteViewController(execContext: context) { [weak nav] in
                    nav?.dismissModalSheet(animated: true)
                }
                vc.title = snippet.name
                nav.viewControllers = [vc]
                nav.modalPresentationStyle = .formSheet
                nav.preferredContentSize = preferredPopOverSize
                nav.isModalInPresentation = true
                nav.modalTransitionStyle = .coverVertical
                // The picker sheet is still animating out when the
                // selection comes back; the queue waits it out.
                PresentationQueue.present(nav)
            }
        }
    }
}
