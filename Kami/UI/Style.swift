import SwiftUI
import UIKit

enum Style {
    static let accent = UIColor(named: "Accent") ?? .systemRed
    static let bar = UIColor(named: "Bar") ?? .secondarySystemBackground
    static let page = UIColor(named: "Page") ?? .systemBackground
    static let ink = UIColor.label
    static let line = UIColor.separator
}

extension Color {
    static let accent = Color(uiColor: Style.accent)
    static let bar = Color(uiColor: Style.bar)
    static let page = Color(uiColor: Style.page)
}

extension UIButton {
    static func symbol(_ name: String, label: String, size: CGFloat = 19, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .medium)), for: .normal)
        button.tintColor = Style.ink
        button.accessibilityLabel = label
        button.accessibilityIdentifier = label
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }
}

extension UIView {
    func pin(_ child: UIView, _ insets: UIEdgeInsets = .zero) {
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            child.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
            child.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right),
            child.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insets.bottom),
        ])
    }
}

/// A picture of a page showing its top, or the first letter of its title when there is no picture.
struct Thumbnail: View {
    var image: UIImage?
    var title: String

    var body: some View {
        Color.bar.overlay(alignment: .top) {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            }
        }
        .overlay {
            if image == nil {
                Text(title.prefix(1)).font(.system(size: 34, weight: .bold)).foregroundStyle(.secondary)
            }
        }
        .clipped()
    }
}

struct SiteIcon: View {
    var image: UIImage?
    var title: String
    var size: CGFloat = 40

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text(title.prefix(1)).font(.system(size: size * 0.45, weight: .bold))
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.bar)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
        .accessibilityHidden(true)
    }
}
