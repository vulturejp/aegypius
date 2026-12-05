import SwiftUI

@main
struct MainApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

enum AppInfo {
    /// "このiPhone" / "このiPad" / "このMac" (an iPad app on a Mac), for
    /// telling where the files are.
    static var thisDevice: String {
        if ProcessInfo.processInfo.isiOSAppOnMac { return String(localized: "このMac") }
        return UIDevice.current.userInterfaceIdiom == .phone ? String(localized: "このiPhone") : String(localized: "このiPad")
    }

    /// The Files app's place for the app's own files: "このiPad内" etc.
    static var onThisDevice: String {
        if ProcessInfo.processInfo.isiOSAppOnMac { return String(localized: "このMac内") }
        return UIDevice.current.userInterfaceIdiom == .phone ? String(localized: "このiPhone内") : String(localized: "このiPad内")
    }

    /// Display name from the bundle (set in Config/App.xcconfig).
    static var name: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ""
    }

    static var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return "\(v) (\(b))"
    }
}
