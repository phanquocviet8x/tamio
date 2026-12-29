//
//  SymbolPicker.swift
//  SymbolPicker
//
//  Virtualized pure AppKit (`NSCollectionView`) and pure UIKit
//  (`UICollectionView`) SF Symbol picker with thin SwiftUI bridge.
//

import SwiftUI

#if os(iOS) || os(tvOS)
    import UIKit
#elseif os(macOS)
    import AppKit
#endif

private enum SymbolCatalog {
    static let all: [String] = {
        guard let path = Bundle.module.path(forResource: "sfsymbols", ofType: "txt"),
              let content = try? String(contentsOfFile: path)
        else { return [] }
        return content.split(separator: "\n").map(String.init)
    }()

    static func filtered(_ query: String) -> [String] {
        guard !query.isEmpty else { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(query) }
    }
}

private func localized(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), bundle: .module)
}

public struct SymbolPicker: View {
    @Binding public var symbol: String
    @Environment(\.presentationMode) private var presentationMode

    public init(symbol: Binding<String>) {
        _symbol = symbol
    }

    public var body: some View {
        #if os(iOS) || os(tvOS)
            SymbolPickerIOSBridge(
                selected: symbol,
                onPick: { chosen in
                    symbol = chosen
                    presentationMode.wrappedValue.dismiss()
                },
                onCancel: {
                    symbol = ""
                    presentationMode.wrappedValue.dismiss()
                }
            )
            .ignoresSafeArea()
        #else
            SymbolPickerMacBridge(
                selected: symbol,
                onPick: { chosen in
                    symbol = chosen
                },
                onCancel: {
                    symbol = ""
                    presentationMode.wrappedValue.dismiss()
                },
                onDone: {
                    presentationMode.wrappedValue.dismiss()
                }
            )
            .frame(width: 520, height: 320)
        #endif
    }
}

#if os(iOS) || os(tvOS)
    private struct SymbolPickerIOSBridge: UIViewControllerRepresentable {
        let selected: String
        let onPick: (String) -> Void
        let onCancel: () -> Void

        func makeUIViewController(context _: Context) -> UINavigationController {
            let vc = SymbolPickerIOSController(selected: selected, onPick: onPick, onCancel: onCancel)
            return UINavigationController(rootViewController: vc)
        }

        func updateUIViewController(_: UINavigationController, context _: Context) {}
    }

    @MainActor
    private final class SymbolPickerIOSController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UISearchResultsUpdating {
        private var selected: String
        private let onPick: (String) -> Void
        private let onCancel: () -> Void
        private var items: [String] = SymbolCatalog.all
        private let collectionView: UICollectionView
        private let searchController = UISearchController(searchResultsController: nil)

        init(selected: String, onPick: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
            self.selected = selected
            self.onPick = onPick
            self.onCancel = onCancel
            let layout = UICollectionViewFlowLayout()
            layout.itemSize = CGSize(width: 64, height: 64)
            layout.minimumInteritemSpacing = 8
            layout.minimumLineSpacing = 8
            layout.sectionInset = UIEdgeInsets(top: 10, left: 12, bottom: 16, right: 12)
            collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override func viewDidLoad() {
            super.viewDidLoad()
            title = localized("sf_symbol_picker")
            view.backgroundColor = .systemGroupedBackground
            navigationItem.leftBarButtonItem = UIBarButtonItem(title: localized("cancel"), style: .plain, target: self, action: #selector(cancelTapped))

            searchController.obscuresBackgroundDuringPresentation = false
            searchController.searchBar.placeholder = localized("search_placeholder")
            searchController.searchBar.autocapitalizationType = .none
            searchController.searchBar.autocorrectionType = .no
            searchController.searchResultsUpdater = self
            navigationItem.searchController = searchController
            navigationItem.hidesSearchBarWhenScrolling = false

            collectionView.backgroundColor = .systemGroupedBackground
            if #available(iOS 26.0, *) {
                collectionView.topEdgeEffect.style = .soft
            }
            collectionView.keyboardDismissMode = .onDrag
            collectionView.dataSource = self
            collectionView.delegate = self
            collectionView.register(SymbolCell.self, forCellWithReuseIdentifier: SymbolCell.reuseID)
            collectionView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(collectionView)
            NSLayoutConstraint.activate([
                collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                collectionView.topAnchor.constraint(equalTo: view.topAnchor),
                collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
        }

        func updateSearchResults(for searchController: UISearchController) {
            items = SymbolCatalog.filtered(searchController.searchBar.text ?? "")
            collectionView.reloadData()
        }

        func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int { items.count }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: SymbolCell.reuseID, for: indexPath) as! SymbolCell
            let name = items[indexPath.item]
            cell.configure(symbol: name, selected: name == selected)
            return cell
        }

        func collectionView(_: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            let name = items[indexPath.item]
            selected = name
            onPick(name)
        }

        @objc private func cancelTapped() { onCancel() }

        private final class SymbolCell: UICollectionViewCell {
            static let reuseID = "SymbolCell"
            private let iconView = UIImageView()

            override init(frame: CGRect) {
                super.init(frame: frame)
                contentView.layer.cornerRadius = 8
                contentView.layer.cornerCurve = .continuous
                iconView.contentMode = .scaleAspectFit
                iconView.preferredSymbolConfiguration = .init(pointSize: 24, weight: .regular)
                iconView.translatesAutoresizingMaskIntoConstraints = false
                contentView.addSubview(iconView)
                NSLayoutConstraint.activate([
                    iconView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
                    iconView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
                    iconView.widthAnchor.constraint(equalToConstant: 40),
                    iconView.heightAnchor.constraint(equalToConstant: 40),
                ])
            }

            @available(*, unavailable)
            required init?(coder _: NSCoder) { fatalError() }

            func configure(symbol: String, selected: Bool) {
                iconView.image = UIImage(systemName: symbol)
                contentView.backgroundColor = selected ? .tintColor : .secondarySystemGroupedBackground
                iconView.tintColor = selected ? .white : .label
            }
        }
    }

#elseif os(macOS)
    private struct SymbolPickerMacBridge: NSViewControllerRepresentable {
        let selected: String
        let onPick: (String) -> Void
        let onCancel: () -> Void
        let onDone: () -> Void

        func makeNSViewController(context _: Context) -> SymbolPickerMacController {
            SymbolPickerMacController(selected: selected, onPick: onPick, onCancel: onCancel, onDone: onDone)
        }

        func updateNSViewController(_ vc: SymbolPickerMacController, context _: Context) {
            vc.updateCallbacks(onPick: onPick, onCancel: onCancel, onDone: onDone)
        }
    }

    @MainActor
    private final class SymbolPickerMacController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate, NSSearchFieldDelegate {
        private var selected: String
        private var onPick: (String) -> Void
        private var onCancel: () -> Void
        private var onDone: () -> Void
        private var items: [String] = SymbolCatalog.all

        private let searchField = NSSearchField()
        private let scrollView = NSScrollView()
        private let collectionView = NSCollectionView()

        init(selected: String, onPick: @escaping (String) -> Void, onCancel: @escaping () -> Void, onDone: @escaping () -> Void) {
            self.selected = selected
            self.onPick = onPick
            self.onCancel = onCancel
            self.onDone = onDone
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        func updateCallbacks(onPick: @escaping (String) -> Void, onCancel: @escaping () -> Void, onDone: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
            self.onDone = onDone
        }

        override func loadView() {
            let root = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 320))

            let titleLbl = NSTextField(labelWithString: localized("sf_symbol_picker"))
            titleLbl.font = .systemFont(ofSize: 13, weight: .semibold)

            let topDiv = NSBox(); topDiv.boxType = .separator
            let botDiv = NSBox(); botDiv.boxType = .separator

            searchField.placeholderString = localized("search_placeholder")
            searchField.delegate = self

            let layout = NSCollectionViewFlowLayout()
            layout.itemSize = NSSize(width: 30, height: 30)
            layout.minimumInteritemSpacing = 6
            layout.minimumLineSpacing = 6
            layout.sectionInset = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)

            collectionView.collectionViewLayout = layout
            collectionView.isSelectable = true
            collectionView.backgroundColors = [.clear]
            collectionView.dataSource = self
            collectionView.delegate = self
            collectionView.register(SymbolMacItem.self, forItemWithIdentifier: SymbolMacItem.reuseID)

            scrollView.documentView = collectionView
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            scrollView.drawsBackground = false
            scrollView.borderType = .bezelBorder

            let cancelBtn = NSButton(title: localized("cancel"), target: self, action: #selector(cancelTapped))
            cancelBtn.bezelStyle = .rounded
            cancelBtn.keyEquivalent = "\u{1b}"

            let doneBtn = NSButton(title: localized("done"), target: self, action: #selector(doneTapped))
            doneBtn.bezelStyle = .rounded
            doneBtn.keyEquivalent = "\r"

            let footer = NSStackView(views: [cancelBtn, NSView(), doneBtn])
            footer.orientation = .horizontal

            for v in [titleLbl, topDiv, searchField, scrollView, botDiv, footer] {
                v.translatesAutoresizingMaskIntoConstraints = false
                root.addSubview(v)
            }

            NSLayoutConstraint.activate([
                titleLbl.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
                titleLbl.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),

                topDiv.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 10),
                topDiv.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
                topDiv.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

                searchField.topAnchor.constraint(equalTo: topDiv.bottomAnchor, constant: 10),
                searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
                searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

                scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 10),
                scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
                scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
                scrollView.bottomAnchor.constraint(equalTo: botDiv.topAnchor, constant: -10),

                botDiv.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
                botDiv.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
                botDiv.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -10),

                footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
                footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
                footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            ])
            view = root
        }

        func controlTextDidChange(_: Notification) {
            items = SymbolCatalog.filtered(searchField.stringValue)
            collectionView.reloadData()
        }

        func numberOfSections(in _: NSCollectionView) -> Int { 1 }
        func collectionView(_: NSCollectionView, numberOfItemsInSection _: Int) -> Int { items.count }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: SymbolMacItem.reuseID, for: indexPath) as! SymbolMacItem
            let name = items[indexPath.item]
            item.configure(symbol: name, selected: name == selected)
            return item
        }

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            guard let first = indexPaths.first, items.indices.contains(first.item) else { return }
            selected = items[first.item]
            onPick(selected)
            collectionView.reloadData()
        }

        @objc private func cancelTapped() { onCancel() }
        @objc private func doneTapped() { onDone() }

        private final class SymbolMacItem: NSCollectionViewItem {
            static let reuseID = NSUserInterfaceItemIdentifier("SymbolMacItem")
            private let iconView = NSImageView()

            override func loadView() {
                let container = NSView(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
                container.wantsLayer = true
                container.layer?.cornerRadius = 4
                iconView.imageScaling = .scaleProportionallyDown
                iconView.translatesAutoresizingMaskIntoConstraints = false
                container.addSubview(iconView)
                NSLayoutConstraint.activate([
                    iconView.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                    iconView.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                    iconView.widthAnchor.constraint(equalToConstant: 18),
                    iconView.heightAnchor.constraint(equalToConstant: 18),
                ])
                view = container
            }

            func configure(symbol: String, selected: Bool) {
                iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: symbol)
                iconView.symbolConfiguration = .init(pointSize: 14, weight: .regular)
                view.layer?.backgroundColor = selected ? NSColor.controlAccentColor.cgColor : NSColor.controlBackgroundColor.cgColor
                iconView.contentTintColor = selected ? .white : .labelColor
                view.toolTip = symbol
            }
        }
    }
#endif
