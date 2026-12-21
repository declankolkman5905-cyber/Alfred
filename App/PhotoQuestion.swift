import SwiftUI
import UIKit
import PhotosUI
import ImageIO

/// Loads a picked photo into memory only. It decodes a small version straight from the
/// file data, so a huge photo never sits in memory at full size. Nothing is written out.
enum PhotoLoader {
    static func load(_ item: PhotosPickerItem) async -> UIImage? {
        guard let data = try? await item.loadTransferable(type: Data.self) else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1280
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }.value
    }
}

/// A small removable chip showing that a photo waits for the next question.
struct PhotoAttachmentChip: View {
    let image: UIImage
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 32, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
            Text("Photo attached")
                .font(.footnote)
                .foregroundStyle(Theme.text)
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Remove photo")
        }
        .padding(.leading, 10)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.accent.opacity(0.15)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.accent.opacity(0.3)))
        .accessibilityElement(children: .contain)
    }
}
