import Foundation
import SwiftUI
import UIKit

enum ChaiBrand: String, CaseIterable, Identifiable, Sendable {
    case midnight, original, ocean, pureBlack, custom

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .midnight: "Chai Midnight"
        case .original: "Chai Original"
        case .ocean: "Chai Ocean"
        case .pureBlack: "Chai Pure Black"
        case .custom: "Custom Colours"
        }
    }

    var primary: UInt32 {
        switch self {
        case .midnight, .custom: 0xB29AF4
        case .original: 0xFFC08D
        case .ocean: 0x88E2EE
        case .pureBlack: 0xE3E6EF
        }
    }

    private var lightAccent: UInt32 {
        switch self {
        case .midnight, .custom: 0x5D3DA8
        case .original: 0x944713
        case .ocean: 0x006478
        case .pureBlack: 0x343A50
        }
    }

    var canvas: UInt32 {
        switch self {
        case .midnight, .custom: 0x11131D
        case .original: 0x201510
        case .ocean: 0x091923
        case .pureBlack: 0x000000
        }
    }

    var surface: UInt32 {
        switch self {
        case .midnight, .custom: 0x2A2448
        case .original: 0x48281E
        case .ocean: 0x123750
        case .pureBlack: 0x111111
        }
    }

    var tint: Color {
        let dark = primary, light = lightAccent
        return Color(uiColor: UIColor { traits in
            UIColor(chaiRGB: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }

    static func color(_ rgb: UInt32) -> Color { Color(uiColor: UIColor(chaiRGB: rgb)) }
}

private extension UIColor {
    convenience init(chaiRGB rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 255) / 255,
                  green: CGFloat((rgb >> 8) & 255) / 255,
                  blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

/// The shared container carries only the selected preset. Playback intents run in
/// the app and remain usable when the installer's signing profile omits this group.
enum ChaiWidgetAppearance {
    static let group = "group.cc.chaihome.ChaiMusic"
    private static let fileName = "WidgetAppearance.txt"

    private static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent(fileName)
    }

    static var isAvailable: Bool { file != nil }

    static var brand: ChaiBrand {
        guard let file, let value = try? String(contentsOf: file, encoding: .utf8) else { return .midnight }
        return ChaiBrand(rawValue: value) ?? .midnight
    }

    @discardableResult static func save(_ brand: ChaiBrand) -> Bool {
        guard let file else { return false }
        do {
            try brand.rawValue.write(to: file, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }
}
