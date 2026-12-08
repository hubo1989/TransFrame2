import CoreGraphics
import Foundation
import ImageIO
import os
import TFDomain

/// Vision can compile its text models on the first request for a new app build. Exercise the actual
/// accurate recognizer at launch with synthetic text; a blank bitmap only exercises the text detector.
public actor VisionTextPreparation {
    private var ready = false
    private let readyFastPath = OSAllocatedUnfairLock(initialState: false)
    private var waiters: [UUID: AsyncStream<Void>.Continuation]?

    public init() {}

    /// Give an action already queued at launch the first 100 ms to claim Vision with the real image.
    /// Otherwise a cold process has to recognize the synthetic sample and then the user's selection in series.
    public func prepareAtLaunch(hints: [LanguageCode]) async throws(AppError) {
        do { try await Task.sleep(for: .milliseconds(100)) } catch { throw .cancelled }
        try await prepare(hints: hints)
    }

    public func prepare(hints: [LanguageCode]) async throws(AppError) {
        try await prepare { () throws(AppError) in
            let image = try Self.sample()
            let lines = try await VisionOCR.lines(in: image, hints: hints)
            guard !lines.isEmpty else { throw .recognition(.imageUnreadable) }
        }
    }

    func prepare(_ work: @Sendable () async throws(AppError) -> Void) async throws(AppError) {
        guard try await claimInitialization() else { return }
        defer { releaseWaiters() }
        try await work()
        ready = true
        readyFastPath.withLock { $0 = true }
    }

    /// A real request that arrives first initializes Vision with its own image. Other callers wait
    /// just for this first successful request. Subsequent recognition can run concurrently.
    nonisolated func recognize<Line: Sendable>(_ work: @Sendable () async throws(AppError) -> [Line]) async throws(AppError) -> [Line] {
        if readyFastPath.withLock({ $0 }) { return try await work() }
        return try await serializedRecognize(work)
    }

    private func serializedRecognize<Line: Sendable>(_ work: @Sendable () async throws(AppError) -> [Line]) async throws(AppError) -> [Line] {
        guard try await claimInitialization() else { return try await work() }
        defer { releaseWaiters() }
        let lines = try await work()
        // A blank first selection can finish after text detection, before the recognizer has loaded.
        ready = !lines.isEmpty
        if ready { readyFastPath.withLock { $0 = true } }
        return lines
    }

    private func claimInitialization() async throws(AppError) -> Bool {
        while waiters != nil {
            guard !Task.isCancelled else { throw .cancelled }
            let id = UUID()
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            waiters?[id] = continuation
            var iterator = stream.makeAsyncIterator()
            _ = await iterator.next()
            waiters?[id] = nil
        }
        guard !Task.isCancelled else { throw .cancelled }
        guard !ready else { return false }
        waiters = [:]
        return true
    }

    private func releaseWaiters() {
        waiters?.values.forEach { $0.finish() }
        waiters = nil
    }

    private static func sample() throws(AppError) -> CGImage {
        guard let url = Bundle.module.url(forResource: "VisionPreparation", withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw .recognition(.imageUnreadable) }
        return image
    }
}
