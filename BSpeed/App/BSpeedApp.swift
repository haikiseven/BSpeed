import SwiftUI

enum Appearance: String, CaseIterable {
    case system, light, dark

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

@main
struct BSpeedApp: App {
    @StateObject private var engine: SpeedTestEngine = {
        let engine = SpeedTestEngine()
        if let data = UserDefaults.standard.data(forKey: "BSpeed.settings"),
           let saved = try? JSONDecoder().decode(SpeedTestConfiguration.self, from: data) {
            engine.configuration = saved
        }
        return engine
    }()
    @AppStorage("appearance") private var appearance = Appearance.system

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(engine)
                .preferredColorScheme(appearance.scheme)
        }
    }
}
