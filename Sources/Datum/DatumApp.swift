import SwiftUI

@main struct DatumApp: App {
    @StateObject private var store = Store()
    var body: some Scene {
        WindowGroup {
            HomeView().environmentObject(store).tint(.orange)
                .onOpenURL { store.incoming = $0 }
        }
    }
}
