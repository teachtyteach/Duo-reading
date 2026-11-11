import SwiftUI
import CoreSpotlight

@main
struct DuoReaderApp: App {
    init() {
        CloudSync.shared.start()
        LiveReading.shared.cleanUp()
    }

    var body: some Scene {
        WindowGroup {
            ReaderWebView()
                .ignoresSafeArea()
                .onOpenURL { url in
                    if url.scheme == "duoreader" {
                        NativeBridge.shared.send("window.duoContinue && window.duoContinue()")
                    } else {
                        NativeBridge.shared.importFile(url)
                    }
                }
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    NativeBridge.shared.openFromSpotlight(activity)
                }
        }
    }
}
