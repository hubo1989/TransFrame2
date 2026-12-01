import CoreGraphics
import Testing
import TFDomain
import TFDomainTestSupport
@testable import TFPipelines

@Suite("Recognition input, privacy, cache and fallback")
struct RecognitionWorkflowTests {
    private let fixture = DocumentWorkflowFixture()

    @Test func packedPixelsAndRedrawnPixelsHaveTheSameCanonicalHash() throws {
        let context = try #require(TestImages.context(width: 64, height: 16))
        context.setFillColor(red: 0.18, green: 0.32, blue: 0.91, alpha: 0.6)
        context.fill(CGRect(x: 0, y: 0, width: 42, height: 16))
        let packed = try #require(PixelImage(bitmap: context, scale: 2))
        #expect(packed.bitmapRGBA8Data != nil)
        let ordinary = PixelImage(cgImage: packed.cgImage, scale: 2)
        #expect(ordinary.bitmapRGBA8Data == nil)
        #expect(CacheKey.fingerprint(packed) == CacheKey.fingerprint(ordinary))
        let crop = try #require(packed.cgImage.cropping(to: CGRect(x: 3, y: 0, width: 52, height: 16)))
        #expect(PixelImage(cgImage: crop, scale: 2).bitmapRGBA8Data == nil)
        #expect(CacheKey.fingerprint(PixelImage(cgImage: crop, scale: 2)) != CacheKey.fingerprint(packed))
    }

    @Test func identicalPackedBytesInDifferentColorProfilesHaveDifferentFingerprints() async throws {
        func swatch(_ space: CGColorSpace) throws -> PixelImage {
            let context = try #require(CGContext(data: nil, width: 32, height: 16, bitsPerComponent: 8, bytesPerRow: 128,
                                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let color = try #require(CGColor(colorSpace: space, components: [1, 0, 0, 1]))
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 16))
            return try #require(PixelImage(bitmap: context, scale: 1))
        }
        let sRGB = try swatch(#require(CGColorSpace(name: CGColorSpace.sRGB)))
        let p3 = try swatch(#require(CGColorSpace(name: CGColorSpace.displayP3)))
        let data = try #require(p3.bitmapRGBA8Data)
        let other = try #require(sRGB.bitmapRGBA8Data)
        #expect(CFEqual(data, other))
        #expect(CacheKey.fingerprint(p3) != CacheKey.fingerprint(sRGB))
        let p3Key = try #require(await CacheKey.parallelBitmapKey(p3))
        let srgbKey = try #require(await CacheKey.parallelBitmapKey(sRGB))
        #expect(p3Key != srgbKey)
        #expect(CacheKey.fingerprint(p3) == CacheKey.fingerprint(PixelImage(cgImage: p3.cgImage, scale: 1)))
    }

    @Test func freeformSelectionFingerprintSkipsRowPaddingAndIncludesTheLastPixel() async throws {
        let width = 57, height = 19
        let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        func swatch(stride: Int, padding: UInt8, last: UInt8) throws -> PixelImage {
            let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: stride,
                                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                let row = bytes.advanced(by: y * stride)
                row.update(repeating: 255, count: width * 4)
                row.advanced(by: width * 4).update(repeating: padding, count: stride - width * 4)
            }
            bytes[(height - 1) * stride + (width - 1) * 4] = last
            return try #require(PixelImage(bitmap: context, scale: 2))
        }
        let padded = try swatch(stride: 256, padding: 91, last: 12)
        #expect(padded.bitmapRGBA8Data != nil)
        let tight = try swatch(stride: width * 4, padding: 0, last: 12)
        #expect(CacheKey.fingerprint(padded) == CacheKey.fingerprint(tight))
        let changed = try swatch(stride: 256, padding: 91, last: 13)
        #expect(CacheKey.fingerprint(padded) != CacheKey.fingerprint(changed))
        let paddedKey = try #require(await CacheKey.parallelBitmapKey(padded))
        #expect(await CacheKey.parallelBitmapKey(tight) == paddedKey)
        #expect(await CacheKey.parallelBitmapKey(changed) != paddedKey)
    }

    @Test func onlyTheExactBaseImageReusesItsFingerprint() async throws {
        let base = TestImages.pattern(width: 64, height: 40)
        let session = DocumentSession(origin: .importedFile(name: "sample"), baseImage: base)
        let id = await fixture.sessions.insert(session)
        let baseHash = CacheKey.fingerprint(base)
        let first = try await fixture.render.image(of: session, purpose: .analysisInput(.safe))
        #expect(first.cgImage === base.cgImage)
        #expect(await fixture.sessions.inputFingerprint(first, in: id) == baseHash)

        var masked = session
        masked.annotations = [.mosaic(MosaicAnnotation(rect: session.imageBounds, blockSize: 8, isPrivacy: true))]
        let safe = try await fixture.render.image(of: masked, purpose: .analysisInput(.safe))
        #expect(safe.cgImage !== base.cgImage)
        #expect(await fixture.sessions.inputFingerprint(safe, in: id) == CacheKey.fingerprint(safe))
        #expect(CacheKey.fingerprint(safe) != baseHash)
        #expect(await fixture.sessions.inputFingerprint(first, in: id) == baseHash)

        let replacement = TestImages.pattern(width: 64, height: 40, seed: 1)
        await fixture.sessions.update(id) { $0 = DocumentSession(id: id, origin: .scroll, baseImage: replacement) }
        #expect(await fixture.sessions.inputFingerprint(replacement, in: id) == CacheKey.fingerprint(replacement))
    }

    @Test func identicalGuardedPixelsCannotShareColoursFromDifferentOriginals() async throws {
        let engine = FakeRecognitionEngine(.paddleCloud, locality: .cloud) { _ in
            RawRecognition(observations: [RawObservation(text: "Sample", box: FrameRect(x: 4, y: 4, width: 20, height: 8))], sent: .image)
        }
        let finding = SensitiveFinding(category: .apiKey, box: FrameRect(x: 0, y: 0, width: 32, height: 24), confidence: 1)
        let service = fixture.recognition([engine], detector: FakeSensitiveDetector([finding]))
        let colors = [RGBA(red: 1, green: 0, blue: 0), RGBA(red: 0, green: 0, blue: 1)]
        for (index, color) in colors.enumerated() {
            let image = TestImages.solid(width: 32, height: 24, color: color)
            let id = await fixture.sessions.create(importing: image, name: "fixture")
            let result = try await service.recognize(AnalysisRequest(session: id, inputRevision: 0, engine: .paddleCloud), settings: SettingsSnapshot())
            #expect(result.segments.first?.style?.background == color)
            #expect(result.provenance.fromCache == (index == 1))
        }
        #expect(engine.calls.count == 1)
    }

    @Test func cloudUsesSafeCroppedInputAndRefreshBypassesCache() async throws {
        let engine = FakeRecognitionEngine(.paddleCloud, locality: .cloud) { _ in
            RawRecognition(
                observations: [RawObservation(text: "Document", box: FrameRect(x: 3, y: 7, width: 12, height: 8))],
                languages: [.english], sent: .image
            )
        }
        let finding = SensitiveFinding(category: .apiKey, box: FrameRect(x: 0, y: 0, width: 10, height: 10), confidence: 1)
        let detector = FakeSensitiveDetector([finding])
        let service = fixture.recognition([engine], detector: detector)
        var session = fixture.session()
        session.crop = DocumentRect(x: 10, y: 10, width: 60, height: 60)
        session.annotations = [
            .mosaic(MosaicAnnotation(rect: DocumentRect(x: 14, y: 14, width: 12, height: 12), blockSize: 4, isPrivacy: true)),
            .rectangle(ShapeAnnotation(rect: session.visibleRect, strokeColor: .black, lineWidth: 2)),
        ]
        let id = await fixture.sessions.insert(session)
        let region = DocumentRect(x: 18, y: 22, width: 32, height: 24)
        let settings = SettingsSnapshot()
        let request = AnalysisRequest(session: id, inputRevision: 0, region: region, input: .original, engine: .paddleCloud, languageHints: [.english])
        let first = try await service.recognize(request, settings: settings)
        let cached = try await service.recognize(request, settings: settings)
        #expect(engine.calls.count == 1)
        let call = try #require(engine.calls.calls.first)
        #expect(call.image.pixelSize == PixelSize(width: 32, height: 24))
        #expect(TestImages.pixel(call.image, x: 3, y: 3).r == 0)
        #expect(TestImages.pixel(call.image, x: 20, y: 20).r == 255)
        #expect(first.segments.first?.box == DocumentRect(x: 21, y: 29, width: 12, height: 8))
        #expect(first.provenance.sent == .image)
        #expect(first.provenance.privacy?.categories == [.apiKey])
        #expect(cached.provenance.fromCache)
        #expect(cached.provenance.sent == .nothing)
        #expect(cached.inputFingerprint == first.inputFingerprint)
        let plan = try #require(fixture.executor.plans.calls.first)
        #expect(plan.layers.count == 2)
        guard case .redactions(let masks) = plan.layers.last else { Issue.record("Cloud needs solid redactions"); return }
        #expect(masks.first?.style == .solid(.black))

        let refresh = AnalysisRequest(
            session: id, inputRevision: 0, region: region, engine: .paddleCloud, languageHints: [.english], cache: .forceRefresh)
        #expect(try await service.recognize(refresh, settings: settings).provenance.fromCache == false)
        #expect(engine.calls.count == 2)
        #expect(fixture.performance.samples(Budget.cacheHit).count == 1)
        #expect(fixture.performance.samples(Budget.privacyGuard).count == 3)
    }

    @Test func malformedModelOutputFallsBackToVisionWithProvenance() async throws {
        let model = FakeRecognitionEngine(.openAICompatible, locality: .cloud) { _ throws(AppError) in
            throw .engine(.invalidResponse(.openAICompatible, detail: "invalid OCR output"))
        }
        let vision = FakeRecognitionEngine(.visionText) { _ in
            RawRecognition(observations: [RawObservation(text: "Local recovery", box: FrameRect(x: 0, y: 0, width: 20, height: 10))])
        }
        let service = fixture.recognition([model, vision])
        let id = await fixture.sessions.insert(fixture.session())
        let request = AnalysisRequest(session: id, inputRevision: 0, engine: .openAICompatible, languageHints: [.english], detail: .structured)
        let result = try await service.recognize(request, settings: SettingsSnapshot(), provider: .openAI, overridePrivacy: false).result
        #expect(result.plainText == "Local recovery")
        #expect(result.provenance.engine == .visionText)
        #expect(result.provenance.fallbackFrom == .openAICompatible)
        #expect(result.provenance.sent == .image)
        #expect(vision.calls.calls.first?.hints == [.english])
        #expect(vision.calls.calls.first?.detail == .lines)
        #expect(model.calls.calls.first?.detail == .structured)
    }

    @Test func staleOrInvalidRequestsDoNotRenderOrInvokeEngine() async {
        let service = fixture.recognition([])
        let id = await fixture.sessions.insert(fixture.session())
        let settings = SettingsSnapshot()
        let outside = AnalysisRequest(
            session: id, inputRevision: 0, region: DocumentRect(x: -1, y: 0, width: 20, height: 10), engine: .visionText)
        await #expect(throws: AppError.recognition(.regionOutOfBounds)) { _ = try await service.recognize(outside, settings: settings) }
        let stale = AnalysisRequest(session: id, inputRevision: 3, engine: .visionText)
        await #expect(throws: AppError.cancelled) { _ = try await service.recognize(stale, settings: settings) }
        let unavailable = AnalysisRequest(session: id, inputRevision: 0, engine: .visionDocument)
        await #expect(throws: AppError.engine(.unavailableOnThisOS(.visionDocument, minimum: OSVersion(26)))) {
            _ = try await service.recognize(unavailable, settings: settings)
        }
        let missing = AnalysisRequest(session: id, inputRevision: 0, engine: .paddleLocal)
        await #expect(throws: AppError.engine(.notConfigured(.paddleLocal))) { _ = try await service.recognize(missing, settings: settings) }
        #expect(fixture.executor.plans.calls.isEmpty)
    }

    @Test func sizeLimitedEngineReceivesOverlappingTilesAndRestoresOutputOffsets() async throws {
        let engine = FakeRecognitionEngine(.paddleLocal, maxImageEdge: 100) { call in
            let label = call.image.pixelSize.width == 100 ? "First tile" : "Last tile"
            return RawRecognition(observations: [RawObservation(text: label, box: FrameRect(x: 1, y: 2, width: 12, height: 6))])
        }
        let session = DocumentSession(origin: .importedFile(name: "wide"), baseImage: TestImages.pattern(width: 143, height: 40))
        let id = await fixture.sessions.insert(session)
        let request = AnalysisRequest(session: id, inputRevision: 0, input: .original, engine: .paddleLocal)
        let result = try await fixture.recognition([engine]).recognize(request, settings: SettingsSnapshot())
        #expect(engine.calls.calls.map { $0.image.pixelSize.width } == [100, 91])
        #expect(result.segments.map(\.text) == ["First tile", "Last tile"])
        #expect(result.segments.map { $0.box.minX } == [1, 53])
        #expect(result.provenance.sent == .nothing)
    }

    @Test func transportFailureIsNotMistakenForEmptyModelOutput() async {
        let error = AppError.engine(.invalidResponse(.openAICompatible, detail: "network unavailable"))
        let model = FakeRecognitionEngine(.openAICompatible, locality: .cloud) { _ throws(AppError) in throw error }
        let vision = FakeRecognitionEngine(.visionText) { _ in RawRecognition(observations: []) }
        let id = await fixture.sessions.insert(fixture.session())
        let request = AnalysisRequest(session: id, inputRevision: 0, engine: .openAICompatible)
        await #expect(throws: error) {
            _ = try await fixture.recognition([model, vision]).recognize(request, settings: SettingsSnapshot(), provider: .openAI, overridePrivacy: false)
        }
        #expect(vision.calls.calls.isEmpty)
    }
}
