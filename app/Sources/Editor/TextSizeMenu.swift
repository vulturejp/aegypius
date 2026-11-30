import UIKit

/// The middle item of the "A 100% A" control in the ⋯ menu.
///
/// SwiftUI builds a menu once when it opens, so while it stays open (the
/// size can be changed several steps in a row) its items are refreshed
/// here through UIKit.
enum TextSizeMenu {
    /// The current size as a number in a light gray capsule (like a text field) (menus ignore
    /// the styling of titles, but keep an image's own colors).
    static func image(percent: Int) -> UIImage {
        let asset = UIImageAsset()
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let fill = UIColor.tertiarySystemFill.resolvedColor(with: traits)
            let text = NSAttributedString(string: "\(percent)%", attributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold),
                .foregroundColor: UIColor.label.resolvedColor(with: traits),
            ])
            let textSize = text.size()
            let pad = CGSize(width: 22, height: 6)
            let size = CGSize(width: ceil(textSize.width + pad.width * 2), height: ceil(textSize.height + pad.height * 2))
            let format = UIGraphicsImageRendererFormat(for: traits)
            let img = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                fill.setFill()
                UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2).fill()
                text.draw(at: CGPoint(x: (size.width - textSize.width) / 2, y: (size.height - textSize.height) / 2))
            }
            asset.register(img.withRenderingMode(.alwaysOriginal), with: traits)
        }
        return asset.image(with: UITraitCollection.current).withRenderingMode(.alwaysOriginal)
    }

    /// Updates an open ⋯ menu to the current size.
    @MainActor
    static func refreshVisibleMenu(percent: Int, canShrink: Bool, canGrow: Bool) {
        let image = image(percent: percent)
        for scene in UIApplication.shared.connectedScenes {
            guard let scene = scene as? UIWindowScene else { continue }
            for window in scene.windows {
                forEachMenuControl(in: window) { interaction in
                    interaction.updateVisibleMenu { menu in
                        update(menu, percent: percent, image: image, canShrink: canShrink, canGrow: canGrow)
                        return menu
                    }
                }
            }
        }
    }

    private static func forEachMenuControl(in view: UIView, _ body: (UIContextMenuInteraction) -> Void) {
        for case let interaction as UIContextMenuInteraction in view.interactions {
            body(interaction)
        }
        for sub in view.subviews { forEachMenuControl(in: sub, body) }
    }

    /// Finds the row [smaller, "N%", larger] and updates it.
    private static func update(_ menu: UIMenu, percent: Int, image: UIImage, canShrink: Bool, canGrow: Bool) {
        let items = menu.children
        if items.count == 3, let a = items[0] as? UIAction, let mid = items[1] as? UIAction,
           let b = items[2] as? UIAction, mid.title.hasSuffix("%") {
            mid.title = "\(percent)%"
            mid.image = image
            a.attributes = canShrink ? [] : .disabled
            b.attributes = canGrow ? [] : .disabled
            return
        }
        for case let sub as UIMenu in items { update(sub, percent: percent, image: image, canShrink: canShrink, canGrow: canGrow) }
    }
}
