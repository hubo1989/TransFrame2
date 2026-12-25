import AppKit
import CoreGraphics
import Foundation
import os
@preconcurrency import ScreenCaptureKit
import TFDomain

// MARK: - Display topology (SPEC §02 §2)

/// Builds the topology from CoreGraphics (Quartz global points, primary display by CG) and bumps the version on
/// every screen-parameter change.
@MainActor
public final class DisplayTopologyService: DisplayTopologyProviding {
    private var version = 1
    private var cached: DisplayTopology?
    private var observer: (any NSObjectProtocol)?

    public init() {
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.version += 1
                self?.cached = nil
            }
        }
    }

    public func topology() async throws(AppError) -> DisplayTopology {
        if let cached { return cached }
        let topology = try Self.build(version: version)
        cached = topology
        return topology
    }

    public func pointerLocation() -> QuartzPoint {
        let mouse = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return QuartzConversion.quartzPoint(fromCocoa: mouse, primaryHeight: primaryHeight)
    }

    static func build(version: Int) throws(AppError) -> DisplayTopology {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { throw .capture(.noDisplays) }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        let names = Dictionary(NSScreen.screens.compactMap { screen -> (CGDirectDisplayID, String)? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return (CGDirectDisplayID(number.uint32Value), screen.localizedName)
        }, uniquingKeysWith: { first, _ in first })
        var displays: [DisplayDescriptor] = []
        for id in ids.prefix(Int(count)) {
            // Mirror sets keep one logical source.
            if CGDisplayIsInMirrorSet(id) != 0, CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay { continue }
            let bounds = CGDisplayBounds(id)
            let mode = CGDisplayCopyDisplayMode(id)
            let pixelWidth = mode.map { Int($0.pixelWidth) } ?? Int(bounds.width)
            let pixelHeight = mode.map { Int($0.pixelHeight) } ?? Int(bounds.height)
            let refresh = mode?.refreshRate ?? 0
            displays.append(DisplayDescriptor(
                id: DisplayID(id), localizedName: names[id] ?? "Display \(id)", frame: QuartzRect(bounds),
                pixelSize: PixelSize(width: pixelWidth, height: pixelHeight), rotationDegrees: Int(CGDisplayRotation(id)),
                refreshRateHz: refresh > 0 ? refresh : nil, isBuiltin: CGDisplayIsBuiltin(id) != 0
            ))
        }
        guard !displays.isEmpty else { throw .capture(.noDisplays) }
        return DisplayTopology(version: version, displays: displays, primary: DisplayID(CGMainDisplayID()))
    }
}

// MARK: - Window enumeration (CAP-05, CAP-22)

public struct WindowEnumerator: WindowEnumerating {
    /// System processes whose windows are never offered as candidates.
    static let excludedOwners: Set<String> = [
        "Window Server", "Dock", "WindowManager", "Control Center", "ControlCenter", "Notification Center", "NotificationCenter",
        "Spotlight", "Wallpaper", "SystemUIServer", "loginwindow", "screencaptureui", "程序坞", "控制中心", "通知中心", "聚焦", "壁纸",
    ]
    private let ownPID: Int32
    private let ownBundleID: String?

    public init(ownPID: Int32 = ProcessInfo.processInfo.processIdentifier, ownBundleID: String? = Bundle.main.bundleIdentifier) {
        self.ownPID = ownPID
        self.ownBundleID = ownBundleID
    }

    public func windows(excluding: Set<WindowID>) async -> [WindowCandidate] { list(excluding: excluding) }

    func list(excluding: Set<WindowID>) -> [WindowCandidate] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return info.compactMap { entry in
            guard let number = entry[kCGWindowNumber as String] as? UInt32,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  let pid = entry[kCGWindowOwnerPID as String] as? Int32 else { return nil }
            let id = WindowID(number)
            guard !excluding.contains(id) else { return nil }
            let alpha = entry[kCGWindowAlpha as String] as? Double ?? 1
            guard alpha > 0.01 else { return nil }
            let owner = entry[kCGWindowOwnerName as String] as? String ?? ""
            let layer = entry[kCGWindowLayer as String] as? Int ?? 0
            let title = entry[kCGWindowName as String] as? String
            return candidate(id: id, pid: pid, owner: owner, title: title, frame: QuartzRect(bounds), layer: layer)
        }
    }

    func shareableList(excluding: Set<WindowID>) async throws -> [WindowCandidate] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let candidates: [WindowCandidate] = content.windows.compactMap { window in
            let id = WindowID(window.windowID)
            guard window.isOnScreen, !excluding.contains(id), let app = window.owningApplication else { return nil }
            return candidate(id: id, pid: app.processID, owner: app.applicationName, title: window.title,
                             frame: QuartzRect(window.frame), layer: window.windowLayer)
        }
        return candidates.sorted { $0.layer > $1.layer }
    }

    func candidate(id: WindowID, pid: Int32, owner: String, title: String?, frame: QuartzRect, layer: Int) -> WindowCandidate? {
        guard frame.width >= 20, frame.height >= 20, !Self.excludedOwners.contains(owner) else { return nil }
        let isOwn = pid == ownPID
        let isPin = isOwn && title == "TF2Pin"
        guard (0..<25).contains(layer) || (!isOwn && (100..<Int(CGWindowLevelForKey(.screenSaverWindow))).contains(layer))
            || isPin else { return nil }
        let kind: WindowKind = isPin ? .ownPin : (layer == 0 ? .window : (layer >= 100 ? .popoverOrMenu : .sheet))
        let bundleID = isOwn ? ownBundleID : NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        return WindowCandidate(id: id, ownerPID: pid, ownerBundleID: bundleID, ownerName: owner, title: isPin ? nil : title,
                               frame: frame, layer: layer, kind: kind, isStable: true)
    }

    static func selectable(_ windows: [WindowCandidate], on topology: DisplayTopology) -> [WindowCandidate] {
        windows.filter { window in
            guard window.layer != 0, window.kind != .ownPin else { return true }
            return !topology.displays.contains { display in
                guard let visible = display.frame.intersection(window.frame) else { return false }
                return visible.width >= display.frame.width * 0.98 && visible.height >= display.frame.height * 0.98
            }
        }
    }

    static func compare(before: [WindowCandidate], after: [WindowCandidate]) -> [WindowCandidate] {
        let previousByID = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return after.map { window in
            let previous = previousByID[window.id]
            return WindowCandidate(
                id: window.id, ownerPID: window.ownerPID, ownerBundleID: window.ownerBundleID, ownerName: window.ownerName,
                title: window.title, frame: window.frame, layer: window.layer, kind: window.kind,
                isStable: previous?.ownerPID == window.ownerPID && previous?.frame == window.frame && previous?.layer == window.layer
            )
        }
    }

    public func frontmostContext() async -> CaptureContext? {
        await MainActor.run {
            guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
            let title = list(excluding: []).first { $0.ownerPID == app.processIdentifier && $0.layer == 0 }?.title
            return CaptureContext(appBundleID: app.bundleIdentifier, appName: app.localizedName, windowTitle: title)
        }
    }
}

// Diagnostic capture stages, separate from SPEC performance budgets.
private enum CaptureStage {
    static let topology = "capture.topology"
    static let windows = "capture.windows"
    static let windowsAfter = "capture.windows.after"
    static let windowsFallback = "capture.windows.fallback"
    static let shareable = "capture.shareable"
    static let shareableRetry = "capture.shareable.retry"
    static let displays = "capture.displays"
    static let displaysFailed = "capture.displays.failed"
    static let displaysRetry = "capture.displays.retry"
}

// MARK: - One-shot snapshot of every display (CAP-01, CAP-18)

/// ScreenCaptureKit screenshots of all displays in parallel; all-or-nothing, 2 s timeout, no cursor.
public actor ScreenSnapshotter: SnapshotCapturing, ScrollCapturing {
    private let topology: any DisplayTopologyProviding
    private let windows: WindowEnumerator
    private let hidesDesktopIcons: @MainActor @Sendable () -> Bool
    private let performance: (any PerformanceRecording)?
    private var content: SCShareableContent?
    private let logger = Logger(subsystem: "com.transframe.v2", category: "capture")

    public init(
        topology: any DisplayTopologyProviding, windows: WindowEnumerator, performance: (any PerformanceRecording)? = nil,
        hidesDesktopIcons: @MainActor @Sendable @escaping () -> Bool = { false }
    ) {
        self.topology = topology
        self.windows = windows
        self.performance = performance
        self.hidesDesktopIcons = hidesDesktopIcons
    }

    /// Warms the shareable-content cache so the first capture is not cold.
    public func prewarm() async {
        content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    public func freeze(_ request: CaptureRequest) async throws(AppError) -> FrozenFrameSet {
        guard CGPreflightScreenCaptureAccess() else { throw .permission(.screenRecordingDenied) }
        let topologyStart = ContinuousClock.now
        let topology = try await topology.topology()
        record(CaptureStage.topology, since: topologyStart, request: request)
        let windowsStart = ContinuousClock.now
        let context = await windows.frontmostContext()
        let quartzWindows = WindowEnumerator.selectable(windows.list(excluding: request.excludedWindows), on: topology)
        let useShareableWindows = quartzWindows.isEmpty && request.intent != .fullDisplay
        let before = useShareableWindows ? await shareableWindows(excluding: request.excludedWindows) : quartzWindows
        record(CaptureStage.windows, since: windowsStart, request: request)
        let frames = try await captureAll(
            topology, excluding: request.excludedWindows, hideDesktopIcons: hidesDesktopIcons(), request: request
        )
        let afterStart = ContinuousClock.now
        let after = useShareableWindows ? await shareableWindows(excluding: request.excludedWindows) : windows.list(excluding: request.excludedWindows)
        var candidates = WindowEnumerator.compare(before: before, after: WindowEnumerator.selectable(after, on: topology))
        record(CaptureStage.windowsAfter, since: afterStart, request: request)
        if !useShareableWindows, request.intent != .fullDisplay, !candidates.contains(where: \.isStable) {
            let fallbackStart = ContinuousClock.now
            let shareable = WindowEnumerator.selectable(await shareableWindows(excluding: request.excludedWindows), on: topology)
            let byID = Dictionary(shareable.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            candidates = WindowEnumerator.compare(before: before, after: before.compactMap { byID[$0.id] })
            record(CaptureStage.windowsFallback, since: fallbackStart, request: request)
        }
        return FrozenFrameSet(request: request, topology: topology, frames: frames, windows: candidates, context: context)
    }

    private func shareableWindows(excluding: Set<WindowID>) async -> [WindowCandidate] {
        do {
            return try await windows.shareableList(excluding: excluding)
        } catch {
            logger.error("window enumeration failed: \(String(describing: type(of: error)), privacy: .public)")
            return []
        }
    }

    private func record(_ stage: String, since start: ContinuousClock.Instant, request: CaptureRequest, displays: Int? = nil) {
        performance?.record(PerformanceSample(
            budget: stage, operation: request.id.shortDescription, duration: .now - start, displays: displays
        ))
    }

    private func captureAll(
        _ topology: DisplayTopology, excluding: Set<WindowID>, hideDesktopIcons: Bool, request: CaptureRequest
    ) async throws(AppError) -> [CapturedFrame] {
        let shareableStart = ContinuousClock.now
        let shareable = try await shareableContent(refresh: hideDesktopIcons || !excluding.isEmpty)
        record(CaptureStage.shareable, since: shareableStart, request: request)
        let displaysStart = ContinuousClock.now
        do {
            let frames = try await capture(topology.displays, using: shareable, excluding: excluding, hideDesktopIcons: hideDesktopIcons)
            record(CaptureStage.displays, since: displaysStart, request: request, displays: frames.count)
            return frames
        } catch where error == .capture(.displayDisconnected("")) || error == .capture(.noDisplays) {
            record(CaptureStage.displaysFailed, since: displaysStart, request: request)
            let retryRefreshStart = ContinuousClock.now
            let refreshed = try await shareableContent(refresh: true)
            record(CaptureStage.shareableRetry, since: retryRefreshStart, request: request)
            let retryStart = ContinuousClock.now
            let frames = try await capture(
                topology.displays, using: refreshed,
                excluding: excluding, hideDesktopIcons: hideDesktopIcons
            )
            record(CaptureStage.displaysRetry, since: retryStart, request: request, displays: frames.count)
            return frames
        }
    }

    private func shareableContent(refresh: Bool) async throws(AppError) -> SCShareableContent {
        if !refresh, let content { return content }
        do {
            let fresh = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            content = fresh
            return fresh
        } catch {
            throw .permission(.screenRecordingDenied)
        }
    }

    private func capture(
        _ displays: [DisplayDescriptor], using shareable: SCShareableContent, excluding: Set<WindowID>, hideDesktopIcons: Bool
    ) async throws(AppError) -> [CapturedFrame] {
        let scDisplays = Dictionary(shareable.displays.map { ($0.displayID, $0) }, uniquingKeysWith: { first, _ in first })
        let excluded = Self.excludedWindows(in: shareable, ids: excluding, hideDesktopIcons: hideDesktopIcons)
        for display in displays where scDisplays[display.id.raw] == nil { throw .capture(.displayDisconnected("")) }
        do {
            return try await withThrowingTaskGroup(of: CapturedFrame.self) { group in
                for display in displays {
                    guard let scDisplay = scDisplays[display.id.raw] else { continue }
                    let filter = SCContentFilter(display: scDisplay, excludingWindows: excluded)
                    group.addTask { try await Self.capture(display, filter: filter) }
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(2))
                    throw AppError.capture(.timedOut)
                }
                var frames: [CapturedFrame] = []
                while frames.count < displays.count, let frame = try await group.next() { frames.append(frame) }
                group.cancelAll()
                return displays.compactMap { d in frames.first { $0.display.id == d.id } }
            }
        } catch let error as AppError {
            throw error
        } catch {
            logger.error("capture failed: \(String(describing: type(of: error)), privacy: .public)")
            throw .capture(.timedOut)
        }
    }

    private static func capture(_ display: DisplayDescriptor, filter: SCContentFilter) async throws -> CapturedFrame {
        let configuration = SCStreamConfiguration()
        configuration.width = display.pixelSize.width
        configuration.height = display.pixelSize.height
        configuration.showsCursor = false
        configuration.captureResolution = .best
        configuration.scalesToFit = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        let requested = ContinuousClock.now
        let image = try await OneShotCapture.image(filter: filter, configuration: configuration, timeout: .seconds(2))
        let completed = ContinuousClock.now
        return CapturedFrame(
            display: display, image: PixelImage(cgImage: image, scale: Double(image.width) / max(display.frame.width, 1)),
            requestedAt: requested, completedAt: completed
        )
    }

    /// Live strip of one display for scrolling capture.
    public func captureStrip(_ rect: QuartzRect, excluding: Set<WindowID>) async throws(AppError) -> PixelImage {
        let topology = try await topology.topology()
        guard let display = topology.displays.first(where: { $0.frame.contains(rect) }) else { throw .capture(.selectionOutOfBounds) }
        let needsRefresh = content == nil
            || content?.displays.contains(where: { $0.displayID == display.id.raw }) != true
            || !excluding.allSatisfy { id in content?.windows.contains(where: { WindowID($0.windowID) == id }) == true }
        let shareable = try await shareableContent(refresh: needsRefresh)
        guard let scDisplay = shareable.displays.first(where: { $0.displayID == display.id.raw }) else {
            content = nil
            throw .capture(.displayDisconnected(display.localizedName))
        }
        let excluded = await Self.excludedWindows(in: shareable, ids: excluding, hideDesktopIcons: hidesDesktopIcons())
        let filter = SCContentFilter(display: scDisplay, excludingWindows: excluded)
        let configuration = SCStreamConfiguration()
        let local = rect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        configuration.sourceRect = local.raw
        configuration.width = Int((local.width * display.scale).rounded())
        configuration.height = Int((local.height * display.scale).rounded())
        configuration.showsCursor = false
        configuration.captureResolution = .best
        configuration.scalesToFit = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        do {
            let image = try await OneShotCapture.image(filter: filter, configuration: configuration, timeout: .seconds(2))
            return PixelImage(cgImage: image, scale: display.scale)
        } catch {
            content = nil
            throw .capture(.timedOut)
        }
    }

    private static func excludedWindows(in content: SCShareableContent, ids: Set<WindowID>, hideDesktopIcons: Bool) -> [SCWindow] {
        content.windows.filter { window in
            ids.contains(WindowID(window.windowID))
                || (hideDesktopIcons && Self.isDesktopIconWindow(owner: window.owningApplication?.bundleIdentifier, layer: window.windowLayer))
        }
    }

    static func isDesktopIconWindow(owner: String?, layer: Int) -> Bool {
        owner == "com.apple.finder" && layer == Int(CGWindowLevelForKey(.desktopIconWindow))
    }
}

/// Completion-handler capture with a hard deadline: resumes exactly once, late frames are dropped (review-1 P1-3).
enum OneShotCapture {
    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<CGImage, any Error>?
        init(_ continuation: CheckedContinuation<CGImage, any Error>) { self.continuation = continuation }
        func resume(_ result: Result<CGImage, any Error>) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(with: result)
        }
    }

    static func image(filter: SCContentFilter, configuration: SCStreamConfiguration, timeout: Duration) async throws -> CGImage {
        try await withCheckedThrowingContinuation { continuation in
            let gate = Gate(continuation)
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, error in
                if let image { gate.resume(.success(image)) } else { gate.resume(.failure(error ?? AppError.capture(.timedOut))) }
            }
            Task {
                try? await Task.sleep(for: timeout)
                gate.resume(.failure(AppError.capture(.timedOut)))
            }
        }
    }
}
