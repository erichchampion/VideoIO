//
//  File.swift
//
//
//  Created by Yu Ao on 2019/12/18.
//

import Foundation
import AVFoundation

public protocol VideoCompositorProtocol: AVVideoCompositing {
    associatedtype Instruction: AVVideoCompositionInstructionProtocol
}

public final class BlockBasedVideoCompositor: NSObject, VideoCompositorProtocol, @unchecked Sendable {

    public enum Error: Swift.Error {
        case unsupportedInstruction
    }

    public final class Instruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {

        typealias Handler = @Sendable (_ request: AVAsynchronousVideoCompositionRequest) -> Void

        public let timeRange: CMTimeRange

        public let enablePostProcessing: Bool = false

        public let containsTweening: Bool = true

        public let requiredSourceTrackIDs: [NSValue]?

        public let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid

        internal let handler: Handler

        internal init(handler: @escaping Handler, timeRange: CMTimeRange, requiredSourceTrackIDs: [CMPersistentTrackID] = []) {
            self.handler = handler
            self.timeRange = timeRange
            if requiredSourceTrackIDs.count > 0 {
                self.requiredSourceTrackIDs = requiredSourceTrackIDs.map({ NSNumber(value: $0) as NSValue })
            } else {
                self.requiredSourceTrackIDs = nil
            }
        }
    }

    public var sourcePixelBufferAttributes: [String : any Sendable]? {
        let formats: [UInt32] = [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_32BGRA, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        return [kCVPixelBufferPixelFormatTypeKey as String: formats]
    }

    public var requiredPixelBufferAttributesForRenderContext: [String : any Sendable] {
        let format: UInt32 = kCVPixelFormatType_32BGRA
        return [kCVPixelBufferPixelFormatTypeKey as String: format]
    }

    public func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {

    }

    public func startRequest(_ asyncVideoCompositionRequest: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = asyncVideoCompositionRequest.videoCompositionInstruction as? Instruction else {
            assertionFailure()
            asyncVideoCompositionRequest.finish(with: Error.unsupportedInstruction)
            return
        }
        instruction.handler(asyncVideoCompositionRequest)
    }
}

private final class CompositionHolder: @unchecked Sendable {
    var composition: AVMutableVideoComposition?
}

public class VideoComposition<Compositor> where Compositor: VideoCompositorProtocol {
    public let asset: AVAsset

    public var sourceTrackIDForFrameTiming: CMPersistentTrackID {
        get { videoComposition.sourceTrackIDForFrameTiming }
        set { videoComposition.sourceTrackIDForFrameTiming = newValue }
    }

    public var frameDuration: CMTime {
        get { videoComposition.frameDuration }
        set { videoComposition.frameDuration = newValue }
    }

    public var renderSize: CGSize {
        get { videoComposition.renderSize }
        set { videoComposition.renderSize = newValue }
    }

    public var renderScale: Float {
        get { videoComposition.renderScale }
        set { videoComposition.renderScale = newValue }
    }

    public var instructions: [Compositor.Instruction] {
        get {
            guard let instructions = videoComposition.instructions as? [Compositor.Instruction] else {
                assertionFailure("VideoComposition instructions have unexpected type")
                return []
            }
            return instructions
        }
        set { videoComposition.instructions = newValue }
    }

    private let videoComposition: AVMutableVideoComposition

    public func makeAVVideoComposition() -> AVVideoComposition {
        // AVMutableVideoComposition.copy() always returns AVVideoComposition
        return videoComposition.copy() as! AVVideoComposition
    }

    // MARK: - Async factory (preferred)

    /// Creates a VideoComposition using modern async/await. Prefer this over `init(propertiesOf:)`.
    public static func create(propertiesOf asset: AVAsset) async throws -> VideoComposition<Compositor> {
        let assetCopy = asset.copy() as! AVAsset
        let videoComposition = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: assetCopy)
        videoComposition.customVideoCompositorClass = Compositor.self
        if let size = await assetCopy.presentationVideoSize() {
            videoComposition.renderSize = size
        }
        return VideoComposition(asset: assetCopy, videoComposition: videoComposition)
    }

    // MARK: - Synchronous init

    /// Synchronous initializer. Uses a dispatch semaphore and deprecated sync AVAsset APIs internally.
    @available(*, deprecated, renamed: "create(propertiesOf:)")
    public init(propertiesOf asset: AVAsset) {
        let assetCopy = asset.copy() as! AVAsset
        self.asset = assetCopy

        // videoComposition(withPropertiesOf:completionHandler:) calls its handler on a background
        // queue, so waiting on a semaphore here will not deadlock.
        let semaphore = DispatchSemaphore(value: 0)
        let holder = CompositionHolder()
        AVMutableVideoComposition.videoComposition(withPropertiesOf: assetCopy) { videoComposition, error in
            if let error = error {
                fatalError("Failed to create video composition: \(error)")
            }
            holder.composition = videoComposition
            semaphore.signal()
        }
        semaphore.wait()
        guard let videoComposition = holder.composition else {
            fatalError("Failed to create video composition: composition is nil")
        }
        self.videoComposition = videoComposition
        self.videoComposition.customVideoCompositorClass = Compositor.self

        // Synchronous init cannot use async/await. The deprecated sync API is intentional here —
        // callers who can use async should prefer VideoComposition.create(propertiesOf:).
        if let track = assetCopy.tracks(withMediaType: .video).first {
            let size = track.naturalSize.applying(track.preferredTransform)
            self.videoComposition.renderSize = CGSize(width: abs(size.width), height: abs(size.height))
        }
    }

    private init(asset: AVAsset, videoComposition: AVMutableVideoComposition) {
        self.asset = asset
        self.videoComposition = videoComposition
    }
}

extension VideoComposition where Compositor == BlockBasedVideoCompositor {
    @available(*, deprecated, renamed: "create(propertiesOf:compositionRequestHandler:)")
    public convenience init(propertiesOf asset: AVAsset, compositionRequestHandler: @escaping @Sendable (AVAsynchronousVideoCompositionRequest) -> Void) {
        self.init(propertiesOf: asset)
        self.instructions = [.init(handler: compositionRequestHandler, timeRange: CMTimeRange(start: .zero, duration: CMTime(value: CMTimeValue.max, timescale: 48000)))]
    }

    public static func create(propertiesOf asset: AVAsset, compositionRequestHandler: @escaping @Sendable (AVAsynchronousVideoCompositionRequest) -> Void) async throws -> VideoComposition<BlockBasedVideoCompositor> {
        let composition = try await create(propertiesOf: asset)
        composition.instructions = [.init(handler: compositionRequestHandler, timeRange: CMTimeRange(start: .zero, duration: CMTime(value: CMTimeValue.max, timescale: 48000)))]
        return composition
    }
}
