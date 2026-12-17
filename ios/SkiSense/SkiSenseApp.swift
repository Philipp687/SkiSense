import SwiftUI

@main struct SkiSenseApp: App {
    @StateObject private var store = SkiStore()
    var body: some Scene {
        WindowGroup { RootView().environmentObject(store) }
    }
}
