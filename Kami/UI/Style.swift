import SwiftUI
import UIKit

enum Style {
    static let accent = UIColor(named: "Accent") ?? .systemRed
    static let bar = UIColor(named: "Bar") ?? .secondarySystemBackground
    static let page = UIColor(named: "Page") ?? .systemBackground
    static let ink = UIColor.label
    static let card = UIColor(named: "Card") ?? .systemBackground
    /// Behind the cards of a list.
    static let ground = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x16171A) : UIColor(hex: 0xF3F3F1) }
    static let line = UIColor.separator
}

/// The colour of a profile's bars: which one is open shows at a glance.
enum Tone: String, Codable, CaseIterable, Identifiable {
    case plain, blue, green, violet, amber, rose
    var id: String { rawValue }

    var name: String {
        switch self {
        case .plain: return "標準"
        case .blue: return "青"
        case .green: return "緑"
        case .violet: return "紫"
        case .amber: return "黄"
        case .rose: return "桃"
        }
    }

    private var colours: (light: Int, dark: Int) {
        switch self {
        case .plain: return (0xF3F3F1, 0x222428)
        case .blue: return (0xD6E6F8, 0x1B2C42)
        case .green: return (0xD8EEDD, 0x1A3324)
        case .violet: return (0xE5DDF7, 0x2D2444)
        case .amber: return (0xF8EAC6, 0x3A2F14)
        case .rose: return (0xF9DDE5, 0x421F2B)
        }
    }

    var bar: UIColor {
        guard self != .plain else { return Style.bar }
        let colours = colours
        return UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: colours.dark) : UIColor(hex: colours.light) }
    }
}

extension UIColor {
    convenience init(hex: Int) {
        self.init(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

extension View {
    /// Lists on a ground of their own. Without it iOS shows sheets of half height as grey glass.
    func solidGround() -> some View { scrollContentBackground(.hidden).background(Color(uiColor: Style.ground).ignoresSafeArea()) }
}

extension UIWindowScene {
    /// The window of the app itself. Not the key window: that can be the one of the notices, which lets touches through.
    var ownWindow: UIWindow? { windows.first { $0.windowLevel == .normal && !$0.isHidden } }
}

extension Color {
    static let accent = Color(uiColor: Style.accent)
    static let bar = Color(uiColor: Style.bar)
    static let page = Color(uiColor: Style.page)
    static let card = Color(uiColor: Style.card)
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
