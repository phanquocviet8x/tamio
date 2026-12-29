//
//  OSLogo.swift
//  MachineStatusView
//
//  The server's OS logo (Simple Icons, CC0), read from the release name it
//  reports. The icons are this package's own asset catalog.
//

import SwiftUI
import TamioModule
#if canImport(AppKit)
    import AppKit
#else
    import UIKit
#endif

public struct OSLogo: View {
    @ObservedObject var session: MonitorSession
    var size: CGFloat = 13

    public init(session: MonitorSession, size: CGFloat = 13) {
        self.session = session
        self.size = size
    }

    public var body: some View {
        OSLogoView(release: session.status.system.releaseName, size: size)
    }

    /// Value-driven OS logo view that does not create an extra `MonitorSession` subscription.
    @MainActor
    public static func view(release: String, size: CGFloat = 13) -> some View {
        OSLogoView(release: release, size: size)
    }
}

public struct OSLogoView: View {
    public let release: String
    public var size: CGFloat = 13

    public init(release: String, size: CGFloat = 13) {
        self.release = release
        self.size = size
    }

    public var body: some View {
        if let asset = OSLogo.asset(for: release) {
            // An image kept per asset: Image(name) looks the asset up again
            // at every layout, which the sidebar's slide does per frame.
            OSLogo.image(asset)
                .resizable()
                .renderingMode(.template)
                .scaledToFit()
                .frame(width: size, height: size)
                .foregroundStyle(.rxInkSecondary)
                .help(release)
                .accessibilityLabel(release)
        }
    }
}

extension OSLogo {
    #if canImport(AppKit)
        private nonisolated(unsafe) static var images: [String: NSImage] = [:]

        @MainActor public static func platformImage(for release: String) -> NSImage? {
            guard let asset = asset(for: release) else { return nil }
            if let image = images[asset] { return image }
            guard let image = Bundle.module.image(forResource: asset) else { return nil }
            image.isTemplate = true
            images[asset] = image
            return image
        }

        public static func platformTintColor(for release: String) -> NSColor {
            switch asset(for: release) {
            case "os-ubuntu": NSColor(srgbRed: 0.914, green: 0.329, blue: 0.125, alpha: 1)
            case "os-debian": NSColor(srgbRed: 0.720, green: 0.145, blue: 0.255, alpha: 1)
            case "os-fedora": NSColor(srgbRed: 0.235, green: 0.431, blue: 0.706, alpha: 1)
            case "os-archlinux": NSColor(srgbRed: 0.090, green: 0.576, blue: 0.820, alpha: 1)
            case "os-alpinelinux": NSColor(srgbRed: 0.110, green: 0.420, blue: 0.560, alpha: 1)
            case "os-nixos": NSColor(srgbRed: 0.322, green: 0.467, blue: 0.765, alpha: 1)
            case "os-rockylinux": NSColor(srgbRed: 0.063, green: 0.725, blue: 0.506, alpha: 1)
            case "os-centos": NSColor(srgbRed: 0.576, green: 0.133, blue: 0.475, alpha: 1)
            case "os-freebsd": NSColor(srgbRed: 0.720, green: 0.180, blue: 0.165, alpha: 1)
            case "os-windows": NSColor(srgbRed: 0.000, green: 0.471, blue: 0.831, alpha: 1)
            case "os-apple": NSColor.labelColor
            default: NSColor(srgbRed: 0.160, green: 0.520, blue: 0.560, alpha: 1)
            }
        }

        @MainActor static func image(_ asset: String) -> Image {
            if let image = images[asset] { return Image(nsImage: image) }
            let image = Bundle.module.image(forResource: asset) ?? NSImage()
            image.isTemplate = true
            images[asset] = image
            return Image(nsImage: image)
        }
    #else
        private nonisolated(unsafe) static var images: [String: UIImage] = [:]

        @MainActor public static func platformImage(for release: String) -> UIImage? {
            guard let asset = asset(for: release) else { return nil }
            if let image = images[asset] { return image }
            guard let image = UIImage(named: asset, in: .module, with: nil)?.withRenderingMode(.alwaysTemplate) else { return nil }
            images[asset] = image
            return image
        }

        public static func platformTintColor(for release: String) -> UIColor {
            switch asset(for: release) {
            case "os-ubuntu": UIColor(red: 0.914, green: 0.329, blue: 0.125, alpha: 1)
            case "os-debian": UIColor(red: 0.720, green: 0.145, blue: 0.255, alpha: 1)
            case "os-fedora": UIColor(red: 0.235, green: 0.431, blue: 0.706, alpha: 1)
            case "os-archlinux": UIColor(red: 0.090, green: 0.576, blue: 0.820, alpha: 1)
            case "os-alpinelinux": UIColor(red: 0.110, green: 0.420, blue: 0.560, alpha: 1)
            case "os-nixos": UIColor(red: 0.322, green: 0.467, blue: 0.765, alpha: 1)
            case "os-rockylinux": UIColor(red: 0.063, green: 0.725, blue: 0.506, alpha: 1)
            case "os-centos": UIColor(red: 0.576, green: 0.133, blue: 0.475, alpha: 1)
            case "os-freebsd": UIColor(red: 0.720, green: 0.180, blue: 0.165, alpha: 1)
            case "os-windows": UIColor(red: 0.000, green: 0.471, blue: 0.831, alpha: 1)
            case "os-apple": UIColor.label
            default: UIColor(red: 0.160, green: 0.520, blue: 0.560, alpha: 1)
            }
        }

        @MainActor static func image(_ asset: String) -> Image {
            if let image = images[asset] { return Image(uiImage: image) }
            let image = UIImage(named: asset, in: .module, with: nil)?.withRenderingMode(.alwaysTemplate) ?? UIImage()
            images[asset] = image
            return Image(uiImage: image)
        }
    #endif

    /// "Ubuntu 24.04.1 LTS" → os-ubuntu, "macOS 26.6" → os-apple, any other
    /// Linux → the penguin.
    public static func asset(for release: String) -> String? {
        let name = release.lowercased()
        guard !name.isEmpty else { return nil }
        let marks: [(String, String)] = [
            ("macos", "os-apple"), ("mac os", "os-apple"), ("darwin", "os-apple"),
            ("ubuntu", "os-ubuntu"), ("debian", "os-debian"), ("fedora", "os-fedora"),
            ("arch", "os-archlinux"), ("alpine", "os-alpinelinux"), ("nixos", "os-nixos"),
            ("rocky", "os-rockylinux"), ("centos", "os-centos"), ("freebsd", "os-freebsd"),
            ("windows", "os-windows"),
        ]
        for (mark, asset) in marks where name.contains(mark) { return asset }
        return "os-linux"
    }
}
