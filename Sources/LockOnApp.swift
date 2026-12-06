import SwiftUI

@main
struct LockOnApp: App {
    @StateObject private var viewModel = CameraViewModel()
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(viewModel)
                .preferredColorScheme(.dark)
                .statusBarHidden(false)
        }
    }
}
