import SwiftUI

@main
struct PocketSenseCaptureApp: App {
    var body: some Scene {
        WindowGroup {
            CaptureHome()
                .tint(Palette.teal)
        }
    }
}
