import SwiftUI

@main
struct AeriApp: App {
    @StateObject private var coordinator = AppCoordinator()
    @Environment(\.scenePhase) private var scenePhase

    private var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(coordinator)
                .preferredColorScheme(coordinator.themeManager.theme.preferredColorScheme)
                .tint(coordinator.themeManager.theme.accent)
                .onAppear {
                    if !isRunningTests {
                        coordinator.onAppLaunch()
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active && !isRunningTests {
                        coordinator.link.startDiscovery()
                        if coordinator.link.pairedDesktop != nil && !coordinator.link.isConnected {
                            coordinator.link.reconnectNow()
                        }
                    }
                }
        }
    }
}
