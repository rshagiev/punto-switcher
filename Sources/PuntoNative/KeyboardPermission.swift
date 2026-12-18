import Foundation
import ApplicationServices
import CoreGraphics

enum KeyboardPermission {
    case accessibility
    case postEvents
    case inputMonitoring

    var isGranted: Bool {
        switch self {
        case .accessibility: return AXIsProcessTrusted()
        case .postEvents: return CGPreflightPostEventAccess()
        case .inputMonitoring: return CGPreflightListenEventAccess()
        }
    }

    static func firstMissing(check: (Self) -> Bool = { $0.isGranted }, canTapKeys: () -> Bool) -> Self? {
        if !check(.accessibility) { return .accessibility }
        if !check(.postEvents) { return .postEvents }
        if !check(.inputMonitoring) && !canTapKeys() { return .inputMonitoring }
        return nil
    }
}

extension KeyboardPermission {
    static func usesAppPicker(on version: OperatingSystemVersion) -> Bool {
        version.majorVersion > 27 || (version.majorVersion == 27 && version.minorVersion >= 3)
    }

    var usesOverride: Bool {
        self != .inputMonitoring && Self.usesAppPicker(on: ProcessInfo.processInfo.operatingSystemVersion)
    }

    var paneName: String {
        if self == .inputMonitoring { return "Мониторинг ввода" }
        if usesOverride { return "System & App Protection Override" }
        return ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27
            ? "Device Control and Data Access" : "Универсальный доступ"
    }
}

enum PermissionGuideLayout {
    static func frame(beside window: CGRect, in screen: CGRect, size: CGSize) -> CGRect? {
        let y = max(screen.minY, min(window.maxY - size.height, screen.maxY - size.height))
        for x in [window.maxX + 16, window.minX - size.width - 16] {
            let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            if screen.contains(frame) { return frame }
        }
        return nil
    }
}
