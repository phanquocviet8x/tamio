//
//  UIViewController.swift
//  TamioMobile
//
//  Created by Lakr Aream on 2022/3/4.
//

import UIKit

extension UIViewController {
    /// Applies iOS 18's native zoom transition from a dynamically resolved
    /// source view, falling back cleanly to the system default animation on
    /// iOS 17 or when the source view is no longer on screen.
    func applyZoomTransition(sourceViewProvider: @escaping @MainActor () -> UIView?) {
        if #available(iOS 18.0, *) {
            preferredTransition = .zoom { _ in
                sourceViewProvider()
            }
        }
    }

    func enclosingNavigationController() -> UINavigationController? {
        var current: UIResponder? = self
        while let responder = current {
            if let nav = responder as? UINavigationController { return nav }
            if let vc = responder as? UIViewController, let nav = vc.navigationController { return nav }
            current = responder.next
        }
        return nil
    }

    func present(next: UIViewController) {
        if let navigator = navigationController,
           !(next is UIAlertController),
           !(next is UIActivityViewController)
        {
            navigator.pushViewController(next, animated: true)
        } else {
            // Leave modalTransitionStyle untouched when a preferredTransition (such as .zoom) is active.
            if #available(iOS 18.0, *) {
                if next.preferredTransition == nil {
                    next.modalTransitionStyle = .coverVertical
                }
            } else {
                next.modalTransitionStyle = .coverVertical
            }
            present(next, animated: true, completion: nil)
        }
    }

    /// Dismisses this modal controller reliably even if a child alert/sheet is
    /// mid-dismissal or an editable field holds first responder.
    func dismissModalSheet(animated: Bool = true) {
        view.endEditing(true)
        let perform = { [weak self] in
            guard let self else { return }
            if let presenter = self.presentingViewController {
                presenter.dismiss(animated: animated)
            } else {
                self.dismiss(animated: animated)
            }
        }
        if isBeingPresented, let coordinator = transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { _ in perform() }
        } else {
            perform()
        }
    }

    /// Whether a present issued now would stick: the view is in a window
    /// and no transition is in flight on this controller. UIKit answers a
    /// present issued mid-transition with a console warning and drops the
    /// controller, so PresentationQueue waits for this instead of having
    /// callers guess a delay.
    var isReadyForPresentation: Bool {
        presentedViewController == nil
            && !isBeingPresented
            && !isBeingDismissed
            && !isMovingToParent
            && !isMovingFromParent
            && viewIfLoaded?.window != nil
    }
}

@MainActor
enum ZoomSourceRegistry {
    enum Channel: Hashable {
        case terminal
        case transfer
    }

    private struct Key: Hashable {
        let channel: Channel
        let id: UUID
    }

    private static var providers: [Key: @MainActor () -> UIView?] = [:]

    static func register(
        channel: Channel,
        id: UUID,
        provider: @escaping @MainActor () -> UIView?
    ) {
        providers[Key(channel: channel, id: id)] = provider
    }

    /// Returns the dynamic lookup closure once so repeated async opens don't
    /// keep stale entries around; the closure itself must capture `[weak self]`.
    static func take(channel: Channel, id: UUID) -> (@MainActor () -> UIView?)? {
        providers.removeValue(forKey: Key(channel: channel, id: id))
    }
}

/// Presents over the app's window as soon as the window can take it. The
/// two moments it cannot — the window is not in the hierarchy yet (launch),
/// or a sheet is still animating in or out — used to be covered by guessed
/// delays, and a miss was lost silently on an optional chain. Requests now
/// go up immediately when the way is clear, are replayed when a window
/// becomes key and on a short poll while a transition finishes, and a
/// request that outlives its timeout is logged rather than dropped quietly.
@MainActor
enum PresentationQueue {
    private struct Request {
        let controller: UIViewController
        let push: Bool
        let deadline: Date
        let completion: ((Bool) -> Void)?
    }

    private static var requests: [Request] = []
    private static var pollTimer: Timer?
    private static var keyWindowObserver: NSObjectProtocol?

    /// Modal present over the topmost view controller.
    static func present(
        _ controller: UIViewController,
        timeout: TimeInterval = 2,
        completion: ((Bool) -> Void)? = nil
    ) {
        enqueue(controller, push: false, timeout: timeout, completion: completion)
    }

    /// Present over the topmost view controller with
    /// UIViewController.present(next:) semantics: pushed when that
    /// controller sits inside a navigation controller, modal otherwise.
    static func present(
        next controller: UIViewController,
        timeout: TimeInterval = 2,
        completion: ((Bool) -> Void)? = nil
    ) {
        enqueue(controller, push: true, timeout: timeout, completion: completion)
    }

    private static func enqueue(
        _ controller: UIViewController,
        push: Bool,
        timeout: TimeInterval,
        completion: ((Bool) -> Void)?
    ) {
        assert(Thread.isMainThread, "PresentationQueue drives UIKit presentation and must run on the main thread")
        let request = Request(
            controller: controller,
            push: push,
            deadline: Date().addingTimeInterval(timeout),
            completion: completion
        )
        // Queued requests go first, so overlapping presents keep their
        // arrival order instead of covering one another at random.
        guard requests.isEmpty else {
            requests.append(request)
            return
        }
        guard !attempt(request) else { return }
        requests.append(request)
        startWatching()
    }

    @discardableResult
    private static func attempt(_ request: Request) -> Bool {
        guard let presenter = UIWindow.shutUpKeyWindow?.topMostViewController,
              presenter.isReadyForPresentation
        else { return false }
        if request.push {
            presenter.present(next: request.controller)
        } else {
            presenter.present(request.controller, animated: true, completion: nil)
        }
        request.completion?(true)
        return true
    }

    private static func startWatching() {
        guard pollTimer == nil else { return }
        // A window becoming key often means the way just cleared (launch,
        // a dismissed alert); a sheet transition posts no notification,
        // hence the poll alongside.
        keyWindowObserver = NotificationCenter.default.addObserver(
            forName: UIWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { _ in MainActor.assumeIsolated { flush() } }
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in MainActor.assumeIsolated { flush() } }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private static func flush() {
        assert(Thread.isMainThread)
        requests = requests.filter { request in
            if attempt(request) { return false }
            if Date() >= request.deadline {
                NSLog("PresentationQueue: no window accepted %@ in time; the present is dropped", request.controller)
                request.completion?(false)
                return false
            }
            return true
        }
        if requests.isEmpty {
            pollTimer?.invalidate()
            pollTimer = nil
            if let keyWindowObserver {
                NotificationCenter.default.removeObserver(keyWindowObserver)
                self.keyWindowObserver = nil
            }
        }
    }
}
