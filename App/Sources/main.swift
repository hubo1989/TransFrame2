import AppKit
import TFRecognitionInfra

// Prepare the signed app's own Vision cache during local provisioning, without opening a second menu-bar app.
if CommandLine.arguments.dropFirst().elementsEqual(["--prepare-ocr"]) {
    Task {
        let start = ContinuousClock.now
        do {
            try await VisionTextPreparation().prepare(hints: [])
            print("TF2_OCR_READY \(start.duration(to: .now))")
            exit(EXIT_SUCCESS)
        } catch {
            FileHandle.standardError.write(Data("OCR preparation failed: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }
    dispatchMain()
}

// Menu-bar app (LSUIElement): AppKit entry point, SwiftUI for window content (APP-01).
MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = AppDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) {
        application.run()
    }
}
