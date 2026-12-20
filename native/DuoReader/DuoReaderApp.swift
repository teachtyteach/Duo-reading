import SwiftUI
import CoreText

@main
struct DuoReaderApp: App {
    init() {
        LiveReading.shared.cleanUp()
        Self.registerFonts()
    }

    var body: some Scene {
        WindowGroup {
            NativeRoot()
        }
    }

    /// Makes sure the bundled fonts are available, wherever Xcode put them in the app.
    static func registerFonts() {
        let fonts = [("InstrumentSerif-Regular", "InstrumentSerif-Regular"),
                     ("InstrumentSerif-Italic", "InstrumentSerif-Italic"),
                     ("InstrumentSans", "InstrumentSans-Regular"),
                     ("Literata-Regular", "Literata-Regular"),
                     ("Literata-Italic", "Literata-Italic")]
        for (file, postScriptName) in fonts where UIFont(name: postScriptName, size: 12) == nil {
            let url = Bundle.main.url(forResource: file, withExtension: "ttf")
                ?? Bundle.main.url(forResource: file, withExtension: "ttf", subdirectory: "Fonts")
            if let url { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }
        }
    }
}
