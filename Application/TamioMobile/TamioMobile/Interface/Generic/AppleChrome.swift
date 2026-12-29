//
//  AppleChrome.swift
//  TamioMobile
//
//  Lightweight Apple native HIG & iOS 26/27 Liquid Glass helpers used by the
//  remaining SwiftUI shells (`HomeView`, `ContentView`, `AssistantView`, `SettingView`).
//

import SwiftUI
import UIKit

extension View {
    @ViewBuilder
    func appleProminentButton() -> some View {
        if #available(iOS 26.0, *) {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    func appleGlassButton() -> some View {
        if #available(iOS 26.0, *) {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered)
        }
    }

    @ViewBuilder
    func appleGlassCapsule(tint: Color? = nil, interactive: Bool = true) -> some View {
        if #available(iOS 26.0, *) {
            let base: Glass = {
                var g = Glass.regular
                if let tint { g = g.tint(tint) }
                if interactive { g = g.interactive() }
                return g
            }()
            glassEffect(base, in: .capsule)
        } else {
            background(tint ?? Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
        }
    }

    @ViewBuilder
    func appleTabBarMinimize() -> some View {
        if #available(iOS 26.0, *) {
            tabBarMinimizeBehavior(.onScrollDown)
        } else {
            self
        }
    }

    func appleGroupedBackground() -> some View {
        background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }

    @ViewBuilder
    func appleSoftTopEdgeEffect() -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }
}

struct MobileStatusDot: View {
    enum State {
        case online
        case connecting
        case offline
        case idle
    }

    let state: State

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    }

    private var color: Color {
        switch state {
        case .online: .green
        case .connecting: .orange
        case .offline: .red
        case .idle: Color(uiColor: .tertiaryLabel)
        }
    }
}
