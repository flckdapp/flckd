import CarPlay
import UIKit

/// The images on the car's guidance card.
///
/// `CPManeuver.h` asks for each symbol with "variants for
/// UIUserInterfaceStyleLight and UIUserInterfaceStyleDark that will be used
/// against light backgrounds and dark backgrounds", so every image here is a
/// `UIImageAsset` holding a black drawing for light cards and a white one for
/// dark cards, as CoMaps builds its adaptive maneuver symbols. The glyphs are
/// the SF Symbols the phone's turn card draws (`ManeuverType.symbolName`).
@MainActor
enum CarPlayManeuverImages {

    /// Apple's guide: the first maneuver symbol is at most 50 x 50 points on
    /// one line; the second maneuver's symbol-only image 120 x 18.
    static let symbolSize = CGSize(width: 50, height: 50)
    static let laneStripSize = CGSize(width: 120, height: 18)
    /// `CPManeuver.h`: text attachments are at most 64 x 25 points.
    static let attachmentMaximum = CGSize(width: 64, height: 25)

    /// `CPDashboardButton.h`: the image is at most 30 x 30 points.
    static let dashboardButtonSize = CGSize(width: 30, height: 30)

    /// The app's teal (`NavigationPalette.accent`), a little darker on a
    /// light card so it holds its contrast there.
    static let accentDark = UIColor(red: 0.0, green: 0.7, blue: 0.65, alpha: 1)
    static let accentLight = UIColor(red: 0.0, green: 0.55, blue: 0.51, alpha: 1)

    /// The phone map's camera marker colours (`CameraMarkerView`).
    static func markerColor(_ type: SurveillanceType) -> UIColor {
        switch type {
        case .alpr: return .systemRed
        case .camera: return .systemOrange
        case .speedCamera: return .systemYellow
        case .gunshotDetector: return .systemPurple
        default: return .systemGray
        }
    }

    /// A Dashboard shortcut button's image in the app's look: the glyph in
    /// the app's teal and, when a camera is in range, the phone map's camera
    /// marker (a white ring around the kind's colour) at its lower trailing
    /// corner. Light and dark variants, which CarPlay picks for the card.
    static func dashboardButton(_ name: String, marker: SurveillanceType?, scale: CGFloat) -> UIImage? {
        adaptiveStyled(size: dashboardButtonSize, scale: scale) { style, bounds in
            let cardTraits = Self.traits(style, scale: scale)
            let configuration = UIImage.SymbolConfiguration(pointSize: 21, weight: .semibold)
            let accent = style == .dark ? accentDark : accentLight
            guard let glyph = UIImage(systemName: name, withConfiguration: configuration)?
                .withTintColor(accent, renderingMode: .alwaysOriginal) else { return false }
            glyph.draw(in: fit(glyph.size, in: bounds.insetBy(dx: 2, dy: 2)))
            if let marker {
                let ring = CGRect(x: bounds.maxX - 13, y: bounds.maxY - 13, width: 13, height: 13)
                let outline = UIBezierPath(ovalIn: ring)
                UIColor.white.setFill()
                outline.fill()
                if style != .dark {
                    UIColor.black.withAlphaComponent(0.25).setStroke()
                    outline.lineWidth = 0.75
                    outline.stroke()
                }
                markerColor(marker).resolvedColor(with: cardTraits).setFill()
                UIBezierPath(ovalIn: ring.insetBy(dx: 2, dy: 2)).fill()
            }
            return true
        }
    }

    /// A maneuver arrow, light and dark.
    static func symbol(_ name: String, scale: CGFloat) -> UIImage? {
        adaptive(size: symbolSize, scale: scale) { color, bounds in
            let configuration = UIImage.SymbolConfiguration(pointSize: 40, weight: .semibold)
            guard let glyph = UIImage(systemName: name, withConfiguration: configuration)?
                .withTintColor(color, renderingMode: .alwaysOriginal) else { return false }
            glyph.draw(in: fit(glyph.size, in: bounds.insetBy(dx: 2, dy: 2)))
            return true
        }
    }

    /// The lanes as one strip across the card's second slot: the preferred
    /// lanes at full strength, the others dimmed (CoMaps' strip, which
    /// mirrors its Android app).
    static func laneStrip(_ lanes: [CarPlayGuidance.Lane], scale: CGFloat) -> UIImage? {
        guard !lanes.isEmpty else { return nil }
        return adaptive(size: laneStripSize, scale: scale) { color, bounds in
            let cell = min(bounds.height, bounds.width / CGFloat(lanes.count))
            let start = (bounds.width - cell * CGFloat(lanes.count)) / 2
            let configuration = UIImage.SymbolConfiguration(pointSize: cell * 0.85, weight: .semibold)
            for (index, lane) in lanes.enumerated() {
                let tint = lane.preferred ? color : color.withAlphaComponent(0.38)
                guard let glyph = UIImage(systemName: CarPlayGuidance.laneSymbolName(lane), withConfiguration: configuration)?
                    .withTintColor(tint, renderingMode: .alwaysOriginal) else { continue }
                let rect = CGRect(x: start + CGFloat(index) * cell, y: 0, width: cell, height: bounds.height)
                glyph.draw(in: fit(glyph.size, in: rect))
            }
            return true
        }
    }

    /// The exit number as a small rounded badge, for the instruction's
    /// attributed variant (the badge a highway sign carries).
    static func exitBadge(_ label: String, scale: CGFloat) -> UIImage? {
        let font = UIFont.systemFont(ofSize: 13, weight: .bold)
        let textSize = (label as NSString).size(withAttributes: [.font: font])
        let size = CGSize(width: min(attachmentMaximum.width, ceil(textSize.width) + 8),
                          height: min(attachmentMaximum.height, ceil(textSize.height) + 4))
        return adaptive(size: size, scale: scale) { color, bounds in
            let outline = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 4)
            outline.lineWidth = 1.5
            color.setStroke()
            outline.stroke()
            let origin = CGPoint(x: (bounds.width - textSize.width) / 2, y: (bounds.height - textSize.height) / 2)
            (label as NSString).draw(at: origin, withAttributes: [.font: font, .foregroundColor: color])
            return true
        }
    }

    // MARK: - Drawing

    /// One image holding a black drawing for light backgrounds and a white
    /// one for dark backgrounds.
    private static func adaptive(size: CGSize, scale: CGFloat, draw: (UIColor, CGRect) -> Bool) -> UIImage? {
        adaptiveStyled(size: size, scale: scale) { style, bounds in
            draw(style == .dark ? .white : .black, bounds)
        }
    }

    /// One image holding a drawing for light backgrounds and one for dark,
    /// each drawn knowing which it is.
    private static func adaptiveStyled(size: CGSize, scale: CGFloat,
                                       draw: (UIUserInterfaceStyle, CGRect) -> Bool) -> UIImage? {
        guard let light = render(size: size, scale: scale, style: .light, draw: draw),
              let dark = render(size: size, scale: scale, style: .dark, draw: draw) else { return nil }
        let asset = UIImageAsset()
        asset.register(light, with: traits(.light, scale: scale))
        asset.register(dark, with: traits(.dark, scale: scale))
        return asset.image(with: traits(.light, scale: scale))
    }

    private static func render(size: CGSize, scale: CGFloat, style: UIUserInterfaceStyle,
                               draw: (UIUserInterfaceStyle, CGRect) -> Bool) -> UIImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale > 0 ? scale : 2
        format.opaque = false
        var drew = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            drew = draw(style, CGRect(origin: .zero, size: size))
        }
        return drew ? image.withRenderingMode(.alwaysOriginal) : nil
    }

    private static func traits(_ style: UIUserInterfaceStyle, scale: CGFloat) -> UITraitCollection {
        UITraitCollection { traits in
            traits.userInterfaceStyle = style
            traits.displayScale = scale > 0 ? scale : 2
        }
    }

    /// `size` scaled to fit inside `rect`, centred.
    private static func fit(_ size: CGSize, in rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let factor = min(rect.width / size.width, rect.height / size.height)
        let fitted = CGSize(width: size.width * factor, height: size.height * factor)
        return CGRect(x: rect.midX - fitted.width / 2, y: rect.midY - fitted.height / 2, width: fitted.width, height: fitted.height)
    }
}
