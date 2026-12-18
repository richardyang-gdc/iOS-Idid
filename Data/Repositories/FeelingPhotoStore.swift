import Foundation
import UIKit

/// 感受照片附件的本地文件存储。
///
/// - 原图与缩略图落在 `Application Support/FeelingPhotos/`，数据库只存附件 id。
/// - 写入时统一按拍摄方向摆正、等比缩放到最长边上限并重编码为 JPEG，
///   同时丢掉原始 EXIF（含定位信息）；缩略图供编辑页网格快速展示。
public struct FeelingPhotoStore: Sendable {
    /// 原图最长边上限（像素）。
    public static let maxPixelDimension: CGFloat = 2048
    /// 缩略图最长边上限（像素）。
    public static let thumbnailPixelDimension: CGFloat = 320

    public let directory: URL

    public init(directory: URL = FeelingPhotoStore.defaultDirectory) {
        self.directory = directory
    }

    /// App 沙盒内的默认照片目录（随系统备份）。
    public static var defaultDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("FeelingPhotos", isDirectory: true)
    }

    public func originalURL(for photo: FeelingPhoto) -> URL {
        directory.appendingPathComponent("\(photo.id).jpg")
    }

    public func thumbnailURL(for photo: FeelingPhoto) -> URL {
        directory.appendingPathComponent("\(photo.id)_thumb.jpg")
    }

    /// 解码、摆正、缩放并重编码为 JPEG，写原图与缩略图，返回新的附件引用。
    public func save(imageData: Data, createdAt: Date = Date()) throws -> FeelingPhoto {
        guard let image = UIImage(data: imageData) else {
            throw FeelingPhotoError.invalidImage
        }
        guard let original = Self.renderedJPEG(
            from: image,
            maxPixelDimension: Self.maxPixelDimension,
            quality: 0.8
        ), let thumbnail = Self.renderedJPEG(
            from: image,
            maxPixelDimension: Self.thumbnailPixelDimension,
            quality: 0.7
        ) else {
            throw FeelingPhotoError.processingFailed
        }

        let photo = FeelingPhoto(id: UUID().uuidString, createdAt: createdAt)
        let fileManager = FileManager.default
        let originalURL = originalURL(for: photo)
        let thumbnailURL = thumbnailURL(for: photo)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try original.write(to: originalURL, options: .atomic)
            do {
                try thumbnail.write(to: thumbnailURL, options: .atomic)
            } catch {
                // 缩略图写失败时清掉已写出的原图，避免孤儿文件。
                try? fileManager.removeItem(at: originalURL)
                throw error
            }
        } catch {
            throw FeelingPhotoError.writeFailed
        }
        return photo
    }

    public func delete(_ photo: FeelingPhoto) {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: originalURL(for: photo))
        try? fileManager.removeItem(at: thumbnailURL(for: photo))
    }

    public func delete(_ photos: [FeelingPhoto]) {
        for photo in photos {
            delete(photo)
        }
    }

    /// 清空全部附件文件（「清空足印」时调用）。
    public func deleteAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// 把图片按方向摆正绘制到目标尺寸位图，再编码为 JPEG：不会携带原始元数据。
    private static func renderedJPEG(
        from image: UIImage,
        maxPixelDimension: CGFloat,
        quality: CGFloat
    ) -> Data? {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let longest = max(pixelWidth, pixelHeight)
        guard pixelWidth > 0, pixelHeight > 0, longest > 0 else { return nil }

        let ratio = min(1, maxPixelDimension / longest)
        let targetSize = CGSize(
            width: max(1, (pixelWidth * ratio).rounded()),
            height: max(1, (pixelHeight * ratio).rounded())
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return rendered.jpegData(compressionQuality: quality)
    }
}

public enum FeelingPhotoError: Error, Equatable {
    case invalidImage
    case processingFailed
    case writeFailed
}
