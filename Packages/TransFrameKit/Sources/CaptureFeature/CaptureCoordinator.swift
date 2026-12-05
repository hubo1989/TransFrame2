import AppKit
import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization
import TFWorkspaceUI

@MainActor
public protocol CaptureCoordinating: AnyObject {
    func start(_ intent: CaptureIntent, trigger: CaptureTrigger, at instant: ContinuousClock.Instant)
    func start(after delay: CaptureDelay, trigger: CaptureTrigger, at instant: ContinuousClock.Instant)
    func start(ratio: CaptureAspectRatio, trigger: CaptureTrigger, at instant: ContinuousClock.Instant)
    var isActive: Bool { get }
}

@MainActor
public struct CaptureDependencies {
    public let workspace: WorkspaceServices
    public let capture: any CaptureWorkflow
    public let topology: any DisplayTopologyProviding
    public let permissions: any PermissionChecking & PermissionGuiding
    public let scroll: (any ScrollCaptureWorkflow)?
    public let sound: any SoundPlaying
    let preview: QuickAccessPreview?

    public init(
        workspace: WorkspaceServices, capture: any CaptureWorkflow, topology: any DisplayTopologyProviding,
        permissions: any PermissionChecking & PermissionGuiding, scroll: (any ScrollCaptureWorkflow)?, sound: any SoundPlaying,
        previewEncoder: (any ImageEncoding)? = nil
    ) {
        self.workspace = workspace
        self.capture = capture
        self.topology = topology
        self.permissions = permissions
        self.scroll = scroll
        self.sound = sound
        self.preview = previewEncoder.map(QuickAccessPreview.init)
    }
}

/// Entry point for every capture intent (CAP-01…CAP-22, INP-*). One session at a time (CAP-03).
@MainActor
public final class CaptureCoordinator: CaptureCoordinating {
    private let deps: CaptureDependencies
    private var controller: CaptureController?
    private var starting = false
    private var startTask: Task<Void, Never>?

    public init(dependencies: CaptureDependencies) {
        deps = dependencies
    }

    public var isActive: Bool { controller != nil || starting }

    public func start(_ intent: CaptureIntent, trigger: CaptureTrigger, at instant: ContinuousClock.Instant) {
        start(intent, trigger: trigger, at: instant, delay: nil, ratio: nil)
    }

    public func start(after delay: CaptureDelay, trigger: CaptureTrigger, at instant: ContinuousClock.Instant) {
        start(.region, trigger: trigger, at: instant, delay: delay, ratio: nil)
    }

    public func start(ratio: CaptureAspectRatio, trigger: CaptureTrigger, at instant: ContinuousClock.Instant) {
        start(.region, trigger: trigger, at: instant, delay: nil, ratio: ratio)
    }

    private func start(
        _ intent: CaptureIntent, trigger: CaptureTrigger, at instant: ContinuousClock.Instant, delay: CaptureDelay?, ratio: CaptureAspectRatio?
    ) {
        guard !isActive else { return }
        deps.preview?.dismiss()
        starting = true
        let pointer = deps.topology.pointerLocation()
        startTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.starting = false
                self.startTask = nil
            }
            guard await deps.permissions.isGranted(.screenRecording) else {
                _ = await deps.permissions.guide(.screenRecording, from: nil)
                return
            }
            var request = CaptureRequest(intent: intent, trigger: trigger, triggerInstant: instant, pointer: pointer)
            if let delay {
                do {
                    let excludedWindows = try await countdown(delay)
                    request = CaptureRequest(intent: intent, trigger: trigger, pointer: deps.topology.pointerLocation(), excludedWindows: excludedWindows)
                } catch { return }
            }
            do {
                let frames = try await deps.capture.freeze(request)
                if intent == .fullDisplay {
                    try await captureFullDisplay(frames)
                } else {
                    let controller = CaptureController(frames: frames, deps: deps, ratio: ratio) { [weak self] in
                        self?.controller = nil
                    }
                    self.controller = controller
                    starting = false
                    controller.present()
                }
            } catch {
                deps.workspace.errors.present(error, near: nil) { [weak self] in
                    self?.start(intent, trigger: trigger, at: .now, delay: delay, ratio: ratio)
                }
            }
        }
    }

    private func countdown(_ delay: CaptureDelay) async throws -> Set<WindowID> {
        let localizer = deps.workspace.localizer
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let visible = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
        defer { panel.orderOut(nil) }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(delay.rawValue)
        for seconds in stride(from: delay.rawValue, through: 1, by: -1) {
            let view = FloatingToolbar {
                Label(localizer.string(.captureTimerCountdown, seconds), systemImage: "timer")
                Button(localizer[.actionCancel]) { [weak self] in self?.startTask?.cancel() }
            }
            .padding(DS.Space.s1)
            .fixedSize()
            let hosting = NSHostingView(rootView: view)
            panel.contentView = hosting
            let size = hosting.fittingSize
            panel.setFrame(NSRect(
                x: visible.midX - size.width / 2, y: visible.maxY - size.height - DS.Space.s6,
                width: size.width, height: size.height
            ), display: true)
            panel.orderFrontRegardless()
            try await clock.sleep(until: deadline - .seconds(seconds - 1))
        }
        try Task.checkCancellation()
        return Set(UInt32(exactly: panel.windowNumber).map { [WindowID($0)] } ?? [])
    }

    /// Full screen: no selection UI; the display under the pointer is copied and opened in the editor (CAP-16).
    private func captureFullDisplay(_ frames: FrozenFrameSet) async throws(AppError) {
        guard let display = frames.topology.display(containing: frames.request.pointer) else { throw .capture(.noDisplays) }
        let geometry = SelectionGeometry(rect: display.frame, source: .display(display.id), topologyVersion: frames.topology.version)
        let services = deps.workspace
        let id = try await services.sessions.create(from: frames, selection: geometry)
        let owner = SessionOwner.capture(frames.request.id)
        await services.sessions.retain(id, by: owner)
        defer {
            Task {
                try? await Task.sleep(for: .seconds(2))
                await services.sessions.release(id, by: owner)
            }
        }
        try await services.export.copyImage(of: id, settings: services.settings.snapshot)
        services.router.route(.openEditor(id, focus: nil))
        deps.preview?.show(id, using: services)
    }
}
