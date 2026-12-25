import AppKit
import Testing
import TFDesignSystem
import TFDomain
import TFDomainTestSupport
import TFLocalization
import TFPipelines
import TFWorkspaceUI
@testable import CaptureFeature

/// Window detection on the frozen screen (CAP-05, CAP-06, CAP-13) and its setting.
@Suite("Window snapping")
@MainActor
struct WindowSnapTests {
    @Test(arguments: CaptureAspectRatio.allCases)
    func ratioSelectionStaysOnStartDisplayAndResolvesAtNativePixels(ratio: CaptureAspectRatio) throws {
        let secondary = TestImages.display(2, x: -500, y: 0, width: 500, height: 400, scale: 2)
        let primary = TestImages.display(1, x: 0, y: 0, width: 500, height: 400, scale: 1)
        let anchor = QuartzPoint(x: -35, y: 310)
        let selectionFrames = TestImages.frozen([primary, secondary], pointer: anchor)
        let model = SelectionModel(frames: selectionFrames, ratio: ratio)
        model.toggleSnapping()
        #expect(!model.snapsToWindows)
        #expect(model.doubleClickTarget(at: anchor) == nil)
        model.mouseDown(at: anchor)
        let target = QuartzPoint(x: -550, y: -60)
        model.mouseDragged(to: target)
        #expect(model.mouseUp(at: target))
        let original = try #require(model.rect)
        #expect(secondary.frame.contains(original))
        try checkRatio()

        model.mouseDown(at: original.origin)
        let moved = original.origin.offsetBy(dx: 44, dy: 30)
        model.mouseDragged(to: moved)
        _ = model.mouseUp(at: moved)
        try checkRatio()

        model.nudge(dx: 1, dy: 0, resize: true)
        try checkRatio()

        func checkRatio() throws {
            let geometry = try #require(model.geometry())
            let resolved = try geometry.resolve(in: selectionFrames)
            let proportions = ratio.proportions
            #expect(resolved.outputSize.width * proportions.height == resolved.outputSize.height * proportions.width)
            #expect(resolved.slices.map(\.display) == [secondary.id])
        }
    }

    @Test func rulerMeasuresHorizontalAndVerticalDistancesInPhysicalPixels() throws {
        let standard = TestImages.display(1, x: 0, y: 0, width: 400, height: 300, scale: 1)
        let retina = TestImages.display(2, x: -350, y: -100, width: 350, height: 300, scale: 2)
        let start = QuartzPoint(x: -335, y: 7)
        let rulerFrames = TestImages.frozen([standard, retina], intent: .screenRuler, pointer: start)
        let ruler = SelectionModel(frames: rulerFrames)
        #expect(!ruler.snapsToWindows)
        ruler.mouseDown(at: start)
        let horizontalEnd = QuartzPoint(x: 50, y: 7)
        ruler.mouseDragged(to: horizontalEnd)
        #expect(ruler.mouseUp(at: horizontalEnd))
        #expect(ruler.pixelSizeLabel == "670 × 1 px")

        ruler.mouseDown(at: start)
        let verticalEnd = start.offsetBy(dx: 0, dy: -20)
        ruler.mouseDragged(to: verticalEnd)
        #expect(ruler.mouseUp(at: verticalEnd))
        #expect(ruler.pixelSizeLabel == "1 × 40 px")
    }

    private let display = DisplayDescriptor(
        id: DisplayID(1), localizedName: "Main", frame: QuartzRect(x: 0, y: 0, width: 1000, height: 800),
        pixelSize: PixelSize(width: 2000, height: 1600), scale: 2)

    private func window(_ id: UInt32, _ rect: QuartzRect, title: String) -> WindowCandidate {
        WindowCandidate(id: WindowID(id), ownerPID: 1, ownerBundleID: nil, ownerName: "App", title: title, frame: rect, layer: 0, kind: .window, isStable: true)
    }

    /// Front-to-back like the window server: the editor covers part of the browser.
    private func frames(pointer: QuartzPoint, intent: CaptureIntent = .region) -> FrozenFrameSet {
        FrozenFrameSet(
            request: CaptureRequest(intent: intent, trigger: .programmatic, pointer: pointer),
            topology: DisplayTopology(version: 1, displays: [display], primary: display.id),
            frames: [CapturedFrame(display: display, image: TestImages.solid(width: 2000, height: 1600, scale: 2), requestedAt: .now, completedAt: .now)],
            windows: [
                window(10, QuartzRect(x: 300, y: 200, width: 400, height: 300), title: "Editor"),
                window(20, QuartzRect(x: 100, y: 100, width: 500, height: 400), title: "Browser"),
            ])
    }

    @Test func hoverHighlightsTheTopWindowAndAClickSelectsIt() {
        let model = SelectionModel(frames: frames(pointer: QuartzPoint(x: 350, y: 250)))
        #expect(model.hovered?.title == "Editor")
        model.pointerMoved(to: QuartzPoint(x: 150, y: 150))
        #expect(model.hovered?.title == "Browser")
        model.mouseDown(at: QuartzPoint(x: 150, y: 150))
        #expect(model.mouseUp(at: QuartzPoint(x: 150, y: 150)))
        #expect(model.phase == .selected)
        #expect(model.rect == QuartzRect(x: 100, y: 100, width: 500, height: 400))
        #expect(model.source == .window(WindowID(20)))
    }

    @Test func doubleClickCapturesTheWindowUnderThePointer() {
        let model = SelectionModel(frames: frames(pointer: QuartzPoint(x: 350, y: 250)))
        let target = model.doubleClickTarget(at: QuartzPoint(x: 350, y: 250))
        #expect(target?.0 == QuartzRect(x: 300, y: 200, width: 400, height: 300))
        #expect(target?.1 == .window(WindowID(10)))
        // Outside every window: the whole display.
        #expect(model.doubleClickTarget(at: QuartzPoint(x: 900, y: 700))?.0 == display.frame)
    }

    @Test func aSelectedWindowTargetsCopyInsideAndClosesOnAnOutsideClick() {
        let inside = QuartzPoint(x: 350, y: 250), outside = QuartzPoint(x: 150, y: 150)
        let model = SelectionModel(frames: frames(pointer: inside))
        model.mouseDown(at: inside)
        #expect(model.mouseUp(at: inside))
        #expect(model.doubleClickTarget(at: inside)?.1 == .window(WindowID(10)))
        #expect(model.doubleClickTarget(at: outside) == nil)

        for locked in [false, true] {
            model.isLocked = locked
            model.mouseDown(at: outside)
            #expect(model.isOutsideClick(at: outside))
            #expect(!model.mouseUp(at: outside))
        }
        #expect(model.source == .window(WindowID(10)))
    }

    @Test func draggingFromOutsideCanReplaceAnUnlockedSelection() {
        let inside = QuartzPoint(x: 350, y: 250), outside = QuartzPoint(x: 150, y: 150)
        let end = QuartzPoint(x: 50, y: 50)
        let model = SelectionModel(frames: frames(pointer: inside))
        model.mouseDown(at: inside)
        #expect(model.mouseUp(at: inside))
        model.mouseDown(at: outside)
        model.mouseDragged(to: end)
        #expect(!model.isOutsideClick(at: end))
        #expect(model.mouseUp(at: end))
        #expect(model.rect == QuartzRect(x: 50, y: 50, width: 100, height: 100))

        let handle = QuartzPoint(x: 49, y: 50)
        model.mouseDown(at: handle)
        #expect(!model.isOutsideClick(at: handle))
    }

    @Test func cyclingKeepsTheHighlightedWindowAsTheCopyTarget() {
        let pointer = QuartzPoint(x: 350, y: 250)
        let model = SelectionModel(frames: frames(pointer: pointer))
        model.cycleCandidates()
        #expect(model.hovered?.source == .window(WindowID(20)))
        #expect(model.doubleClickTarget(at: pointer)?.1 == .window(WindowID(20)))
    }

    @Test func aCycledWindowSurvivesLateBlocksAndSmallPointerMovement() {
        let pointer = QuartzPoint(x: 350, y: 250)
        let model = SelectionModel(frames: frames(pointer: pointer))
        model.cycleCandidates()
        let block = SelectionCandidate(kind: .paragraph, rect: QuartzRect(x: 330, y: 230, width: 40, height: 40), score: 0.9)
        model.setBlocks([block])

        let nearby = QuartzPoint(x: 351, y: 251)
        #expect(model.hovered?.source == .window(WindowID(20)))
        #expect(model.doubleClickTarget(at: nearby)?.1 == .window(WindowID(20)))
        model.pointerMoved(to: nearby)
        #expect(model.hovered?.source == .window(WindowID(20)))
        model.cycleCandidates()
        #expect(model.hovered?.source == .window(WindowID(10)))
    }

    @Test func hoverRevealsTheWindowThroughTheScrim() throws {
        let pointer = QuartzPoint(x: 350, y: 250)
        let frozen = frames(pointer: pointer)
        let view = try OverlayView(frame: #require(frozen.frames.first))
        let model = SelectionModel(frames: frozen)
        view.render(selection: nil, candidate: model.hovered?.rect, showHandles: false, pointer: pointer, showMagnifier: false, hex: nil)
        let context = try #require(TestImages.context(width: 1000, height: 800))
        let layer = try #require(view.layer)
        layer.render(in: context)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let middleRow = 400 * context.bytesPerRow
        #expect(pixels[middleRow + 350 * 4] > pixels[middleRow + 25 * 4])
    }

    enum Gesture: CaseIterable { case windowClick, windowDoubleClick, regionDoubleClick }

    @Test(arguments: Gesture.allCases)
    func windowClickStartsScrollAndDoubleClickCopies(gesture: Gesture) async throws {
        let pointer = QuartzPoint(x: 350, y: 250)
        let frozen = frames(pointer: pointer, intent: gesture == .regionDoubleClick ? .region : .scroll)
        let sessions = DocumentSessionStore(composer: FakeFrameComposer())
        let files = FakeFileExporter(), pasteboard = FakePasteboard(), sound = FakeSound(), performance = FakePerformanceRecorder()
        let render = RenderService(
            sessions: sessions, planner: RenderPlanner(measurer: FakeTextMeasurer()), executor: FakeRenderExecutor(), performance: performance)
        let export = ExportService(
            sessions: sessions, render: render, pasteboard: pasteboard, encoder: FakeImageCodec(), files: files, sound: sound, uploader: nil,
            history: nil, namer: FileNamer(), guardian: PrivacyGuard(detector: FakeSensitiveDetector([])),
            defaultDirectory: { FileManager.default.temporaryDirectory })
        let workspace = WorkspaceServices(
            sessions: sessions, render: render, export: export, pipeline: nil, glossary: nil,
            colorPick: ColorPickService(sampler: FakeColorSampler(), pasteboard: pasteboard, history: FakeHistoryWorkflow()),
            pasteboard: pasteboard, settings: FakeSettings(), localizer: Localizer(preference: "en"), errors: CaptureTestErrors(),
            router: FakeRouter(), performance: performance)
        let scroll = RecordingScroll()
        let deps = CaptureDependencies(
            workspace: workspace, capture: CaptureService(snapshotter: FakeSnapshotter(), blocks: nil, performance: performance),
            topology: CaptureTestTopology(frames: frozen), permissions: FakePermissions(granted: [.screenRecording]), scroll: scroll, sound: sound)
        var finished = false
        let controller = CaptureController(frames: frozen, deps: deps, doubleClickInterval: .milliseconds(75), shouldPreRun: { true }) { finished = true }
        defer { controller.cancel() }

        if gesture == .regionDoubleClick {
            let start = QuartzPoint(x: 300, y: 200), end = QuartzPoint(x: 700, y: 500)
            controller.overlayMouseDown(start, clickCount: 1)
            controller.overlayMouseDragged(end)
            controller.overlayMouseUp(end)
            #expect(controller.selection.source == .freeform)
        } else {
            controller.overlayMouseDown(pointer, clickCount: 1)
            controller.overlayMouseUp(pointer)
            #expect(controller.selection.source == .window(WindowID(10)))
        }
        #expect(!controller.toolbarModel.scrollRunning)
        if gesture != .windowClick { controller.overlayMouseDown(pointer, clickCount: 2) }

        let deadline = ContinuousClock.now + .seconds(2)
        while !finished, scroll.started.calls.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        if gesture != .windowClick {
            #expect(finished)
            let contents = pasteboard.contents.current
            #expect(contents == [.image(Data(count: 800 * 600))])
            #expect(scroll.started.calls.isEmpty)
        } else {
            #expect(scroll.started.calls == [QuartzRect(x: 300, y: 200, width: 400, height: 300)])
            #expect(pasteboard.contents.current.isEmpty)
        }
        #expect(files.written.calls.isEmpty)
    }

    /// AppKit can reset `clickCount` when the two presses land on different views; the time + distance
    /// fallback must still copy the image to the clipboard (CAP-13).
    @Test(arguments: [0.0, 4.0])
    func doubleClickCopiesEvenWhenClickCountIsReset(offset: Double) async throws {
        let pointer = QuartzPoint(x: 350, y: 250)
        let frozen = frames(pointer: pointer)
        let sessions = DocumentSessionStore(composer: FakeFrameComposer())
        let files = FakeFileExporter(), pasteboard = FakePasteboard(), sound = FakeSound(), performance = FakePerformanceRecorder()
        let render = RenderService(
            sessions: sessions, planner: RenderPlanner(measurer: FakeTextMeasurer()), executor: FakeRenderExecutor(), performance: performance)
        let export = ExportService(
            sessions: sessions, render: render, pasteboard: pasteboard, encoder: FakeImageCodec(), files: files, sound: sound, uploader: nil,
            history: nil, namer: FileNamer(), guardian: PrivacyGuard(detector: FakeSensitiveDetector([])),
            defaultDirectory: { FileManager.default.temporaryDirectory })
        let workspace = WorkspaceServices(
            sessions: sessions, render: render, export: export, pipeline: nil, glossary: nil,
            colorPick: ColorPickService(sampler: FakeColorSampler(), pasteboard: pasteboard, history: FakeHistoryWorkflow()),
            pasteboard: pasteboard, settings: FakeSettings(), localizer: Localizer(preference: "en"), errors: CaptureTestErrors(),
            router: FakeRouter(), performance: performance)
        let deps = CaptureDependencies(
            workspace: workspace, capture: CaptureService(snapshotter: FakeSnapshotter(), blocks: nil, performance: performance),
            topology: CaptureTestTopology(frames: frozen), permissions: FakePermissions(granted: [.screenRecording]),
            scroll: RecordingScroll(), sound: sound)
        var finished = false
        let controller = CaptureController(frames: frozen, deps: deps, doubleClickInterval: .seconds(1), shouldPreRun: { true }) { finished = true }
        defer { controller.cancel() }
        controller.overlayMouseDown(pointer, clickCount: 1)
        controller.overlayMouseUp(pointer)
        // The second press arrives with clickCount 1 because the hit view changed after the first click.
        controller.overlayMouseDown(QuartzPoint(x: pointer.x + offset, y: pointer.y), clickCount: 1)
        let deadline = ContinuousClock.now + .seconds(2)
        while !finished, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(finished)
        #expect(pasteboard.contents.current == [.image(Data(count: 800 * 600))])
    }

    @Test func aDragIsNotTheStartOfADoubleClick() {
        var detector = DoubleClickDetector(interval: .seconds(1))
        let point = QuartzPoint(x: 350, y: 250)
        let first = detector.press(at: point, clickCount: 1)
        #expect(!first)
        detector.markDragged()
        let second = detector.press(at: point, clickCount: 1)
        #expect(!second)
    }

    @Test func microJitterDoesNotCancelDoubleClick() {
        var detector = DoubleClickDetector(interval: .seconds(1))
        let point = QuartzPoint(x: 350, y: 250)
        let first = detector.press(at: point, clickCount: 1)
        #expect(!first)
        detector.markDragged(to: QuartzPoint(x: 351, y: 251))
        let second = detector.press(at: QuartzPoint(x: 351, y: 251), clickCount: 1)
        #expect(second)
    }

    @Test func distantPressesAreNotADoubleClick() {
        var detector = DoubleClickDetector(interval: .seconds(1))
        let first = detector.press(at: QuartzPoint(x: 100, y: 100), clickCount: 1)
        #expect(!first)
        let second = detector.press(at: QuartzPoint(x: 500, y: 500), clickCount: 1)
        #expect(!second)
    }

    enum CanvasDoubleClickCase: CaseIterable {
        case plainCanvas, dragToolActive, overShapeAnnotation, inPlaceEmptySpace
    }

    @Test(arguments: CanvasDoubleClickCase.allCases)
    func doubleClickInsideAttachedCanvasCopiesAndCloses(scenario: CanvasDoubleClickCase) async throws {
        let pointer = QuartzPoint(x: 350, y: 250)
        let frozen = frames(pointer: pointer)
        let sessions = DocumentSessionStore(composer: FakeFrameComposer())
        let pasteboard = FakePasteboard(), sound = FakeSound(), performance = FakePerformanceRecorder()
        let render = RenderService(
            sessions: sessions, planner: RenderPlanner(measurer: FakeTextMeasurer()), executor: FakeRenderExecutor(), performance: performance)
        let export = ExportService(
            sessions: sessions, render: render, pasteboard: pasteboard, encoder: FakeImageCodec(), files: FakeFileExporter(), sound: sound,
            uploader: nil, history: nil, namer: FileNamer(), guardian: PrivacyGuard(detector: FakeSensitiveDetector([])),
            defaultDirectory: { FileManager.default.temporaryDirectory })
        let workspace = WorkspaceServices(
            sessions: sessions, render: render, export: export, pipeline: nil, glossary: nil,
            colorPick: ColorPickService(sampler: FakeColorSampler(), pasteboard: pasteboard, history: FakeHistoryWorkflow()),
            pasteboard: pasteboard, settings: FakeSettings(), localizer: Localizer(preference: "en"), errors: CaptureTestErrors(),
            router: FakeRouter(), performance: performance)
        let deps = CaptureDependencies(
            workspace: workspace, capture: CaptureService(snapshotter: FakeSnapshotter(), blocks: nil, performance: performance),
            topology: CaptureTestTopology(frames: frozen), permissions: FakePermissions(granted: [.screenRecording]),
            scroll: RecordingScroll(), sound: sound)
        var finished = false
        let controller = CaptureController(frames: frozen, deps: deps, doubleClickInterval: .seconds(1), shouldPreRun: { true }) { finished = true }
        defer { controller.cancel() }
        controller.present()

        controller.overlayMouseDown(QuartzPoint(x: 300, y: 200), clickCount: 1)
        controller.overlayMouseDragged(QuartzPoint(x: 700, y: 500))
        controller.overlayMouseUp(QuartzPoint(x: 700, y: 500))

        let id = try #require(await controller.ensureSession())
        let canvas = try #require(controller.canvases.first)
        let editor = try #require(controller.editor)
        let overlay = try #require(controller.overlays.first)
        let window = try #require(controller.windows.first)

        // Wait for the initial session snapshot so editor and canvas have a session.
        let sessionDeadline = ContinuousClock.now + .seconds(2)
        while canvas.session == nil, ContinuousClock.now < sessionDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }

        switch scenario {
        case .plainCanvas:
            break
        case .dragToolActive:
            editor.tool = .rectangle
        case .overShapeAnnotation:
            let rect = Annotation.rectangle(ShapeAnnotation(
                rect: DocumentRect(x: 0, y: 0, width: 400, height: 300),
                strokeColor: .black, lineWidth: 2, isFilled: true, fillColor: .black
            ))
            let tx = EditTransaction(label: "test", forward: [.insertAnnotation(rect, at: 0)], inverse: [.removeAnnotation(rect.id)])
            try await sessions.apply(tx, to: id)
            let updated = try await sessions.snapshot(of: id)
            canvas.update(updated)
        case .inPlaceEmptySpace:
            var session = try await sessions.snapshot(of: id)
            let segment = TextSegment(text: "Corner", box: DocumentRect(x: 2, y: 2, width: 40, height: 14))
            session.analysis = AnalysisResult(
                session: id, inputRevision: 0, inputFingerprint: ContentHash(sha256: Data()),
                region: DocumentRect(x: 0, y: 0, width: 800, height: 600), segments: [segment],
                provenance: Provenance(engine: .visionText, configDigest: "", locality: .onDevice, duration: .zero, sent: .nothing)
            )
            canvas.update(session)
            canvas.inPlaceTextMode = .translation
        }

        // Convert an interior selection point (500, 350) in Quartz global coordinates to window Cocoa coordinates.
        let localPoint = NSPoint(x: 500 - overlay.display.frame.minX, y: 350 - overlay.display.frame.minY)
        let windowPoint = overlay.convert(localPoint, to: nil)
        let hit = overlay.hitTest(overlay.convert(localPoint, to: overlay.superview))
        #expect(hit === canvas)

        let click1 = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: windowPoint, modifierFlags: [], timestamp: 1,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let up1 = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: windowPoint, modifierFlags: [], timestamp: 1.05,
            windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        let click2 = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: windowPoint, modifierFlags: [], timestamp: 1.1,
            windowNumber: window.windowNumber, context: nil, eventNumber: 3, clickCount: 2, pressure: 1))

        canvas.mouseDown(with: click1)
        canvas.mouseUp(with: up1)
        #expect(!finished)
        canvas.mouseDown(with: click2)

        let deadline = ContinuousClock.now + .seconds(2)
        while !finished, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(finished)
        #expect(pasteboard.contents.current == [.image(Data(count: 800 * 600))])
    }

    @Test func doubleClickOverTextAnnotationStartsEditingInsteadOfCopying() async throws {
        let pointer = QuartzPoint(x: 350, y: 250)
        let frozen = frames(pointer: pointer)
        let sessions = DocumentSessionStore(composer: FakeFrameComposer())
        let pasteboard = FakePasteboard(), sound = FakeSound(), performance = FakePerformanceRecorder()
        let render = RenderService(
            sessions: sessions, planner: RenderPlanner(measurer: FakeTextMeasurer()), executor: FakeRenderExecutor(), performance: performance)
        let export = ExportService(
            sessions: sessions, render: render, pasteboard: pasteboard, encoder: FakeImageCodec(), files: FakeFileExporter(), sound: sound,
            uploader: nil, history: nil, namer: FileNamer(), guardian: PrivacyGuard(detector: FakeSensitiveDetector([])),
            defaultDirectory: { FileManager.default.temporaryDirectory })
        let workspace = WorkspaceServices(
            sessions: sessions, render: render, export: export, pipeline: nil, glossary: nil,
            colorPick: ColorPickService(sampler: FakeColorSampler(), pasteboard: pasteboard, history: FakeHistoryWorkflow()),
            pasteboard: pasteboard, settings: FakeSettings(), localizer: Localizer(preference: "en"), errors: CaptureTestErrors(),
            router: FakeRouter(), performance: performance)
        let deps = CaptureDependencies(
            workspace: workspace, capture: CaptureService(snapshotter: FakeSnapshotter(), blocks: nil, performance: performance),
            topology: CaptureTestTopology(frames: frozen), permissions: FakePermissions(granted: [.screenRecording]),
            scroll: RecordingScroll(), sound: sound)
        var finished = false
        let controller = CaptureController(frames: frozen, deps: deps, doubleClickInterval: .seconds(1), shouldPreRun: { true }) { finished = true }
        defer { controller.cancel() }
        controller.present()

        controller.overlayMouseDown(QuartzPoint(x: 300, y: 200), clickCount: 1)
        controller.overlayMouseDragged(QuartzPoint(x: 700, y: 500))
        controller.overlayMouseUp(QuartzPoint(x: 700, y: 500))

        let id = try #require(await controller.ensureSession())
        let canvas = try #require(controller.canvases.first)
        let editor = try #require(controller.editor)
        let overlay = try #require(controller.overlays.first)
        let window = try #require(controller.windows.first)

        let text = Annotation.text(TextAnnotation(anchor: DocumentPoint(x: 50, y: 50), text: "Editable", color: .black, fontSize: 20))
        let tx = EditTransaction(label: "test", forward: [.insertAnnotation(text, at: 0)], inverse: [.removeAnnotation(text.id)])
        try await sessions.apply(tx, to: id)
        let updated = try await sessions.snapshot(of: id)
        canvas.update(updated)

        let viewPoint = canvas.viewPoint(for: DocumentPoint(x: 70, y: 60))
        let windowPoint = canvas.convert(viewPoint, to: nil)
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: windowPoint, modifierFlags: [], timestamp: 1,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 2, pressure: 1))
        _ = overlay
        canvas.mouseDown(with: click)

        try await Task.sleep(for: .milliseconds(50))
        #expect(!finished)
        #expect(editor.textEditing != nil)
        #expect(pasteboard.contents.current.isEmpty)
    }

    @Test func turnedOffNothingIsHighlightedAndDoubleClickTakesTheDisplay() {
        let model = SelectionModel(frames: frames(pointer: QuartzPoint(x: 350, y: 250)), snapsToWindows: false)
        #expect(model.hovered == nil)
        model.mouseDown(at: QuartzPoint(x: 350, y: 250))
        #expect(!model.mouseUp(at: QuartzPoint(x: 350, y: 250)))
        #expect(model.phase == .choosing)
        #expect(model.doubleClickTarget(at: QuartzPoint(x: 350, y: 250))?.0 == display.frame)
        // Space turns it on for this capture.
        model.toggleSnapping()
        #expect(model.hovered?.title == "Editor")
    }

    @Test func settingDefaultsOnAndOlderSettingsDecodeWithIt() throws {
        #expect(GeneralSettings().detectsWindows)
        let old = try JSONDecoder().decode(GeneralSettings.self, from: Data(#"{"schemaVersion":1,"playsSound":false}"#.utf8))
        #expect(old.detectsWindows)
        #expect(!old.playsSound)
    }

    @Test func confirmingASelectionCancelsAnOutstandingScreenScan() async {
        let point = QuartzPoint(x: 350, y: 250)
        let frozen = frames(pointer: point)
        let model = SelectionModel(frames: frozen)
        let detection = CaptureBlockDetection()
        let capture = PendingBlockScan()
        detection.update(for: model, frames: frozen, capture: capture) { Issue.record("Applied a cancelled screen scan") }
        for await _ in capture.started {}
        model.mouseDown(at: point)
        #expect(model.mouseUp(at: point))
        detection.update(for: model, frames: frozen, capture: capture) { Issue.record("Started a scan after selection") }
        for await _ in capture.stopped {}
        #expect(capture.wasCancelled.current)
        #expect(model.source == .window(WindowID(10)))
    }
}

private final class PendingBlockScan: CaptureWorkflow {
    private let start = AsyncStream<Void>.makeStream()
    private let stop = AsyncStream<Void>.makeStream()
    let wasCancelled = Locked(false)
    var started: AsyncStream<Void> { start.stream }
    var stopped: AsyncStream<Void> { stop.stream }
    func freeze(_ request: CaptureRequest) async throws(AppError) -> FrozenFrameSet { throw .cancelled }
    func contentBlocks(in frames: FrozenFrameSet) async -> [SelectionCandidate] {
        start.continuation.finish()
        do { try await Task.sleep(for: .seconds(3)) } catch { wasCancelled.current = Task.isCancelled }
        stop.continuation.finish()
        return []
    }
}

private struct CaptureTestTopology: DisplayTopologyProviding {
    let frames: FrozenFrameSet
    func topology() async throws(AppError) -> DisplayTopology { frames.topology }
    func pointerLocation() -> QuartzPoint { frames.request.pointer }
}

private struct RecordingScroll: ScrollCaptureWorkflow {
    let started = CallLog<QuartzRect>()
    func begin(_ rect: QuartzRect, excluding: Set<WindowID>) async throws(AppError) -> AsyncStream<ScrollCaptureEvent> {
        started.append(rect)
        return AsyncStream { $0.finish() }
    }
    func finish() async throws(AppError) -> SessionID { throw .cancelled }
    func cancel() async {}
}

private final class CaptureTestErrors: ErrorPresenting {
    func present(_ error: AppError, near anchor: CGPoint?, retry: (() -> Void)?) { Issue.record("Unexpected capture error: \(error)") }
    func toast(_ model: ToastModel, near anchor: CGPoint?, action: (() -> Void)?) {}
}
