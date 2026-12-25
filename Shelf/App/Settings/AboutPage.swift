import AppKit

extension SettingsWindow {
    /// The version to name in a report, and the licenses of what the app is made of (F38).
    func showAbout() {
        heading(page.title)
        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] ?? "")（ビルド \(info["CFBundleVersion"] ?? "")）"
        group([option("版", icon: "tag", control: settingsLabel(version))])
        for (name, height) in [("Okineko", 160.0), ("Sparkle", 186.0)] {
            section("\(name) のライセンス")
            content.addRow(SettingsCard(license(of: name, height: height)))
        }
    }

    private func license(of name: String, height: CGFloat) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let body = scroll.documentView as! NSTextView
        body.isEditable = false
        body.isSelectable = false
        body.isRichText = false
        body.drawsBackground = false
        body.font = .systemFont(ofSize: 11)
        body.textColor = .labelColor
        body.textContainerInset = NSSize(width: 0, height: 12)
        body.string = Bundle.main.url(forResource: "\(name)-LICENSE", withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        body.setAccessibilityLabel("\(name) のライセンス")
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.heightAnchor.constraint(equalToConstant: height).isActive = true
        return scroll
    }
}
