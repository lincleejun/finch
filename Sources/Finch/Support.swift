import AppKit
import CryptoKit
import FinchCore
import ImageIO
import Photos
import UniformTypeIdentifiers

/// English / Chinese, picked from the system language. No resource bundle needed.
func L(_ en: String, _ zh: String) -> String {
    (Locale.preferredLanguages.first ?? "en").hasPrefix("zh") ? zh : en
}

/// Set FINCH_DEBUG=1 to trace decisions on stderr.
let debugLogging = ProcessInfo.processInfo.environment["FINCH_DEBUG"] != nil
func log(_ message: @autoclosure () -> String) {
    if debugLogging { FileHandle.standardError.write(Data("finch: \(message())\n".utf8)) }
}

enum SourceStatus: Sendable { case ok, offline, denied }

/// The only place that touches the system wallpaper.
/// macOS has no "all Spaces" API: this sets the current Space of every screen,
/// and the coordinator calls it again whenever the active Space changes.
enum Wallpaper {
    static func apply(_ url: URL, fill: Bool, force: Bool = false) {
        let options: [NSWorkspace.DesktopImageOptionKey: Any] = [
            .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue,
            .allowClipping: fill,
        ]
        for screen in NSScreen.screens
        where force || NSWorkspace.shared.desktopImageURL(for: screen)?.path != url.path {
            try? NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: options)
        }
    }
}

/// Reads folders and Photos albums. Everything here is safe off the main thread.
enum Library {
    static let extensions: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff"]

    static var photosAuthorized: Bool {
        let s = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return s == .authorized || s == .limited
    }

    /// Returns the photos, the status, and the folder's current path (bookmarks follow renamed volumes).
    static func scan(_ source: Source) -> (refs: [PhotoRef], status: SourceStatus, path: String?) {
        switch source.kind {
        case .folder:
            var path = source.path
            var stale = false
            if let b = source.bookmark,
               let u = try? URL(resolvingBookmarkData: b, options: [], bookmarkDataIsStale: &stale) {
                path = u.path
            }
            var isDir: ObjCBool = false
            guard let path, FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue,
                  let walker = FileManager.default.enumerator(
                      at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil,
                      options: [.skipsHiddenFiles, .skipsPackageDescendants])
            else { return ([], .offline, source.path) }
            // The folder exists but macOS will not let us list it: privacy permission was refused.
            if (try? FileManager.default.contentsOfDirectory(atPath: path)) == nil { return ([], .denied, path) }
            var refs: [PhotoRef] = []
            for case let file as URL in walker where extensions.contains(file.pathExtension.lowercased()) {
                refs.append(.file(file.path))
            }
            return (refs, .ok, path)
        case .album:
            guard photosAuthorized else { return ([], .denied, nil) }
            guard let id = source.albumID,
                  let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
            else { return ([], .offline, nil) }
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
            var refs: [PhotoRef] = []
            PHAsset.fetchAssets(in: album, options: options).enumerateObjects { asset, _, _ in
                refs.append(.asset(asset.localIdentifier))
            }
            return (refs, .ok, nil)
        }
    }

    static func albums() -> [(id: String, name: String)] {
        var out: [(String, String)] = []
        for type in [PHAssetCollectionType.album, .smartAlbum] {
            PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: nil).enumerateObjects { c, _, _ in
                if let name = c.localizedTitle { out.append((c.localIdentifier, name)) }
            }
        }
        return out
    }

    static func asset(_ id: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    static func displayName(_ p: PhotoRef) -> String {
        switch p.kind {
        case .file: return ((p.id as NSString).lastPathComponent as NSString).deletingPathExtension
        case .asset:
            guard photosAuthorized, let a = asset(p.id) else { return L("Photo", "照片") }
            if let name = PHAssetResource.assetResources(for: a).first?.originalFilename {
                return (name as NSString).deletingPathExtension
            }
            return a.creationDate?.formatted(date: .abbreviated, time: .omitted) ?? L("Photo", "照片")
        }
    }

    /// Camera portraits are landscape pixels plus an EXIF orientation tag, so read the tag.
    static func isPortrait(_ p: PhotoRef) -> Bool {
        switch p.kind {
        case .asset:
            guard photosAuthorized, let a = asset(p.id) else { return false }
            return a.pixelHeight > a.pixelWidth
        case .file:
            guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: p.id) as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int,
                  let h = props[kCGImagePropertyPixelHeight] as? Int else { return false }
            let rotated = (5...8).contains(props[kCGImagePropertyOrientation] as? Int ?? 1)
            return rotated ? w > h : h > w
        }
    }

    static func cacheKey(_ p: PhotoRef) -> String {
        SHA256.hash(data: Data((p.kind.rawValue + p.id).utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func cached(_ p: PhotoRef, in dir: URL) -> URL? {
        let key = cacheKey(p)
        return (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .first { $0.deletingPathExtension().lastPathComponent == key }
    }

    /// Put a local copy of the photo in the cache and return it; nil when the photo is unavailable
    /// (volume unplugged, file deleted, iCloud-only with downloads off, no Photos permission).
    /// The copy keeps the wallpaper alive when the volume goes away, and gives each photo its own
    /// URL, which matters because macOS caches wallpapers by URL.
    // ponytail: a file edited in place keeps its old copy until it leaves the 20-photo history.
    static func materialize(_ p: PhotoRef, in dir: URL, allowNetwork: Bool) async -> URL? {
        if let hit = cached(p, in: dir) { return hit }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let key = cacheKey(p)
        switch p.kind {
        case .file:
            let src = URL(fileURLWithPath: p.id)
            let dst = dir.appendingPathComponent(key).appendingPathExtension(src.pathExtension.lowercased())
            do { try FileManager.default.copyItem(at: src, to: dst); return dst } catch { return nil }
        case .asset:
            guard photosAuthorized, let a = asset(p.id) else { return nil }
            let options = PHImageRequestOptions()
            options.version = .current
            options.deliveryMode = .highQualityFormat   // one callback only
            options.isNetworkAccessAllowed = allowNetwork
            let result: (Data, String)? = await withCheckedContinuation { done in
                PHImageManager.default().requestImageDataAndOrientation(for: a, options: options) { data, uti, _, _ in
                    if let data { done.resume(returning: (data, uti ?? "public.jpeg")) } else { done.resume(returning: nil) }
                }
            }
            guard let (data, uti) = result else { return nil }
            let ext = UTType(uti)?.preferredFilenameExtension ?? "jpg"
            let dst = dir.appendingPathComponent(key).appendingPathExtension(ext)
            do { try data.write(to: dst, options: .atomic); return dst } catch { return nil }
        }
    }

    static func thumbnail(_ url: URL, maxPixel: Int) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: .zero)
    }
}
