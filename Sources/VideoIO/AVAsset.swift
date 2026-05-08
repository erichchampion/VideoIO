//
//  File.swift
//
//
//  Created by Yu Ao on 2019/12/19.
//

import Foundation
import AVFoundation

extension AVAsset {
    public func presentationVideoSize() async -> CGSize? {
        do {
            if let urlAsset = self as? AVURLAsset {
                _ = try await urlAsset.load(.tracks)
            }
            let videoTracks = try await self.loadTracks(withMediaType: AVMediaType.video)
            guard let videoTrack = videoTracks.first else { return nil }
            let naturalSize = try await videoTrack.load(.naturalSize)
            let preferredTransform = try await videoTrack.load(.preferredTransform)
            let size = naturalSize.applying(preferredTransform)
            return CGSize(width: abs(size.width), height: abs(size.height))
        } catch {
            print("VideoIO: Failed to load presentationVideoSize: \(error)")
            return nil
        }
    }

    public func naturalVideoSize() async -> CGSize? {
        do {
            if let urlAsset = self as? AVURLAsset {
                _ = try await urlAsset.load(.tracks)
            }
            let videoTracks = try await self.loadTracks(withMediaType: AVMediaType.video)
            guard let videoTrack = videoTracks.first else { return nil }
            let naturalSize = try await videoTrack.load(.naturalSize)
            return naturalSize
        } catch {
            print("VideoIO: Failed to load naturalVideoSize: \(error)")
            return nil
        }
    }
}
