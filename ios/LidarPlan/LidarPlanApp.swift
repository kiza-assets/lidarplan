import SwiftUI

@main
struct LidarPlanApp: App {
    @StateObject private var store = ScanStore()

    var body: some Scene {
        WindowGroup {
            ScanListView()
                .environmentObject(store)
        }
    }
}
