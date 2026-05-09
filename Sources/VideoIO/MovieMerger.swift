//
//  File.swift
//
//
//  Created by YuAo on 2021/3/20.
//

import Foundation
import AVFoundation

public final class MovieMerger {

    public enum Error: LocalizedError {
        case noAssets
        case cannotCreateExportSession
        case unsupportedFileType
        public var errorDescription: String? {
            switch self {
            case .noAssets:
                return "No assets to merge."
            case .cannotCreateExportSession:
                return "Cannot create export session."
            case .unsupportedFileType:
                return "Unsupported file type."
            }
        }
    }

    public static func merge(_ assets: [URL], to url: URL) async throws {
        if assets.isEmpty {
            throw Error.noAssets
        }
        let composition = AVMutableComposition()
        var current: CMTime = .zero
        var firstSegmentTransform: CGAffineTransform = .identity

        var isFirstSegmentTransformSet = false
        for segment in assets {
            let asset = AVURLAsset(url: segment, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            if !isFirstSegmentTransformSet {
                let videoTracks = try await asset.loadTracks(withMediaType: .video)
                if let videoTrack = videoTracks.first {
                    firstSegmentTransform = try await videoTrack.load(.preferredTransform)
                    isFirstSegmentTransformSet = true
                }
            }
            let duration = try await asset.load(.duration)
            let range = CMTimeRange(start: .zero, duration: duration)

            if #available(iOS 18.0, macOS 14.0, *) {
                try await composition.insertTimeRange(range, of: asset, at: current)
            } else {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Swift.Error>) in
                    composition.insertTimeRange(range, of: asset, at: current, completionHandler: { error in
                        if let error = error {
                            continuation.resume(throwing: error)
                        } else {
                            continuation.resume()
                        }
                    })
                }
            }
            current = CMTimeAdd(current, duration)
        }

        if isFirstSegmentTransformSet {
            let videoTracks = composition.tracks(withMediaType: .video)
            if let videoTrack = videoTracks.first {
                videoTrack.preferredTransform = firstSegmentTransform
            }
        }

        guard let exportSession = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw Error.cannotCreateExportSession
        }

        guard let fileType = MovieFileType.from(url: url)?.avFileType else {
            throw Error.unsupportedFileType
        }

        exportSession.outputURL = url
        exportSession.outputFileType = fileType

        if #available(iOS 18.0, macOS 14.0, *) {
            let compositionDuration = try await composition.load(.duration)
            exportSession.timeRange = CMTimeRange(start: .zero, duration: compositionDuration)
            try await exportSession.export(to: url, as: fileType)
        } else {
            exportSession.timeRange = CMTimeRange(start: .zero, duration: composition.duration)
            final class ExportSessionHolder: @unchecked Sendable {
                weak var session: AVAssetExportSession?
                init(session: AVAssetExportSession) {
                    self.session = session
                }
            }
            let sessionHolder = ExportSessionHolder(session: exportSession)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Swift.Error>) in
                guard let exportSession = sessionHolder.session else {
                    continuation.resume(throwing: Error.cannotCreateExportSession)
                    return
                }
                exportSession.exportAsynchronously {
                    guard let exportSession = sessionHolder.session else { return }
                    switch exportSession.status {
                    case .failed:
                        continuation.resume(throwing: exportSession.error ?? Error.cannotCreateExportSession)
                    case .cancelled:
                        continuation.resume(throwing: Error.cannotCreateExportSession)
                    case .completed:
                        continuation.resume()
                    default:
                        continuation.resume(throwing: Error.cannotCreateExportSession)
                    }
                }
            }
        }
    }
}
