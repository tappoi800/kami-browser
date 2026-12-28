import UIKit

/// At the bottom while a part of a page is chosen, where the thumb is.
final class PickPanel: UIView {
    var onWider = {}, onNarrower = {}, onRemove = {}, onCancel = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Style.bar
        let words = UILabel()
        words.text = "消したいところを押してください"
        words.font = .systemFont(ofSize: 14, weight: .semibold)
        words.textAlignment = .center
        func button(_ title: String, _ main: Bool = false, _ run: @escaping () -> Void) -> UIButton {
            var look = main ? UIButton.Configuration.filled() : .gray()
            look.title = title
            look.cornerStyle = .capsule
            look.contentInsets = .init(top: 8, leading: 6, bottom: 8, trailing: 6)
            look.titleLineBreakMode = .byTruncatingTail
            return UIButton(configuration: look, primaryAction: UIAction { _ in run() })
        }
        let row = UIStackView(arrangedSubviews: [
            button("やめる") { [weak self] in self?.onCancel() }, button("狭く") { [weak self] in self?.onNarrower() },
            button("広く") { [weak self] in self?.onWider() }, button("消す", true) { [weak self] in self?.onRemove() },
        ])
        row.distribution = .fillEqually
        row.spacing = 8
        for part in [words, row] as [UIView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            addSubview(part)
        }
        NSLayoutConstraint.activate([
            words.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            words.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), words.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: words.bottomAnchor, constant: 9),
            row.heightAnchor.constraint(equalToConstant: 42),
            row.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -14),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Over everything while a page is photographed or saved: the scrolling below is not for reading.
final class WorkCover: UIView {
    var onStop = {}
    private let bar = UIProgressView(progressViewStyle: .default)

    init(title: String) {
        super.init(frame: .zero)
        backgroundColor = Style.page
        accessibilityViewIsModal = true
        let words = UILabel()
        words.text = title
        words.font = .systemFont(ofSize: 17, weight: .semibold)
        words.textAlignment = .center
        var look = UIButton.Configuration.gray()
        look.title = "やめる"
        look.cornerStyle = .capsule
        let stop = UIButton(configuration: look, primaryAction: UIAction { [weak self] _ in self?.onStop() })
        let all = UIStackView(arrangedSubviews: [words, bar, stop])
        all.axis = .vertical
        all.spacing = 20
        all.translatesAutoresizingMaskIntoConstraints = false
        addSubview(all)
        NSLayoutConstraint.activate([
            all.centerXAnchor.constraint(equalTo: centerXAnchor), all.centerYAnchor.constraint(equalTo: centerYAnchor),
            all.widthAnchor.constraint(equalToConstant: 240),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ part: Double) { bar.setProgress(Float(part), animated: true) }
}
