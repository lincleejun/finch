import AppKit
import CryptoKit
import FinchCore
import ImageIO
import Photos
import UniformTypeIdentifiers
import os

/// English / Chinese, picked from the system language. No resource bundle needed.
func L(_ en: String, _ zh: String) -> String {
    (Locale.preferredLanguages.first ?? "en").hasPrefix("zh") ? zh : en
}

/// Set FINCH_DEBUG=1 to trace decisions on stderr.
let debugLogging = ProcessInfo.processInfo.environment["FINCH_DEBUG"] != nil
func log(_ message: @autoclosure () -> String) {
    if debugLogging { FileHandle.standardError.write(Data("finch: \(message())\n".utf8)) }
}

enum SourceStatus: Sendable { case ok, offline, denied, deleted }

enum Fetch: Sendable {
    case ok(URL, CGImage)   // the local copy and its thumbnail for the menu header
    case inCloud, unavailable
}

/// The only place that touches the system wallpaper.
/// macOS has no "all Spaces" API: this sets the current Space of every screen,
/// and the coordinator calls it again whenever the active Space changes.
enum Wallpaper {
    /// False when setting it failed on every screen that needed it.
    @discardableResult
    static func apply(_ url: URL, fill: Bool, force: Bool = false) -> Bool {
        let options: [NSWorkspace.DesktopImageOptionKey: Any] = [
            .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue,
            .allowClipping: fill,
        ]
        var tried = 0, failed = 0
        for screen in NSScreen.screens
        where force || NSWorkspace.shared.desktopImageURL(for: screen)?.path != url.path {
            tried += 1
            do { try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: options) } catch {
                failed += 1
                log("setDesktopImageURL failed for \(url.lastPathComponent): \(error)")
            }
        }
        return tried == 0 || failed < tried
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
            // .withoutMounting: resolving must never bring back a volume the user has just ejected.
            if let b = source.bookmark,
               let u = try? URL(resolvingBookmarkData: b, options: .withoutMounting, bookmarkDataIsStale: &stale) {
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
            else { return ([], .deleted, nil) }
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
            var refs: [PhotoRef] = []
            PHAsset.fetchAssets(in: album, options: options).enumerateObjects { asset, _, _ in
                refs.append(.asset(asset.localIdentifier))
            }
            return (refs, .ok, nil)
        }
    }

    /// Albums that contain images, the user's own before the smart ones.
    static func albums() -> [(id: String, name: String, count: Int)] {
        let images = PHFetchOptions()
        images.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        var out: [(String, String, Int)] = []
        for type in [PHAssetCollectionType.album, .smartAlbum] {
            PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: nil).enumerateObjects { c, _, _ in
                let count = PHAsset.fetchAssets(in: c, options: images).count
                if count > 0, let name = c.localizedTitle { out.append((c.localIdentifier, name, count)) }
            }
        }
        return out
    }

    /// Starred files that left their path and whose bookmark now resolves elsewhere: old path -> new path.
    static func movedStars(_ bookmarks: [String: Data]) -> [String: String] {
        var moved: [String: String] = [:]
        for (path, b) in bookmarks where !FileManager.default.fileExists(atPath: path) {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: b, options: .withoutMounting, bookmarkDataIsStale: &stale),
               u.path != path, !u.path.contains("/.Trash"), FileManager.default.fileExists(atPath: u.path) {
                moved[path] = u.path
            }
        }
        return moved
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
            // Photos reports 0 x 0 for some assets (unknown, not portrait); advance() then checks the downloaded copy.
            guard photosAuthorized, let a = asset(p.id), a.pixelWidth > 0 else { return false }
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

    /// Cache files are named "<cacheKey>[-<modification time>-<size>].<ext>": a file edited in place
    /// gets a new copy next to the old one.
    static func cacheKey(of file: URL) -> String { String(file.lastPathComponent.prefix(16)) }

    /// The copy most recently put in the cache.
    static func newest(_ files: [URL]) -> URL? {
        func added(_ f: URL) -> Date { (try? f.resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate) ?? .distantPast }
        return files.max { added($0) < added($1) }
    }

    static func cached(_ p: PhotoRef, in dir: URL) -> URL? {
        let key = cacheKey(p)
        return newest(((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { cacheKey(of: $0) == key })
    }

    /// Put a local copy of the photo in the cache and return it, or say why not: unavailable (volume
    /// unplugged, file deleted, not a decodable image, no Photos permission) or only in iCloud.
    /// The copy keeps the wallpaper alive when the volume goes away, and gives each photo its own
    /// URL, which matters because macOS caches wallpapers by URL.
    static func materialize(_ p: PhotoRef, in dir: URL, allowNetwork: Bool) async -> Fetch {
        let fm = FileManager.default
        let hit = cached(p, in: dir)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let key = cacheKey(p)
        let url: URL
        switch p.kind {
        case .file:
            // The full modification time and the size are in the name, so a photo edited in place gets a
            // fresh copy and a fresh URL. The old copy is left for the coordinator to prune: it may still
            // be on screen. When the file cannot be reached (volume unplugged), the old copy still serves.
            let attrs = try? fm.attributesOfItem(atPath: p.id)
            if let modified = attrs?[.modificationDate] as? Date, let size = attrs?[.size] as? Int {
                let src = URL(fileURLWithPath: p.id)
                let name = "\(key)-\(String(modified.timeIntervalSince1970.bitPattern, radix: 16))-\(size)"
                url = dir.appendingPathComponent(name).appendingPathExtension(src.pathExtension.lowercased())
                if !fm.fileExists(atPath: url.path) {
                    do { try fm.copyItem(at: src, to: url) } catch { return .unavailable }
                }
            } else if let hit { url = hit } else { return .unavailable }
        case .asset:
            if let hit { url = hit; break }
            guard photosAuthorized, let a = asset(p.id), !Task.isCancelled else { return .unavailable }
            let options = PHImageRequestOptions()
            options.version = .current
            options.deliveryMode = .highQualityFormat   // one callback only
            options.isNetworkAccessAllowed = allowNetwork
            // A superseded pick cancels its task, which stops the download. Photos then still calls back.
            let request = OSAllocatedUnfairLock(initialState: PHInvalidImageRequestID)
            let result: (Data?, String?, Bool) = await withTaskCancellationHandler {
                await withCheckedContinuation { done in
                    let id = PHImageManager.default().requestImageDataAndOrientation(for: a, options: options) { data, uti, _, info in
                        done.resume(returning: (data, uti, info?[PHImageResultIsInCloudKey] as? Bool ?? false))
                    }
                    request.withLock { $0 = id }
                }
            } onCancel: {
                PHImageManager.default().cancelImageRequest(request.withLock { $0 })
            }
            guard let data = result.0 else { return result.2 ? .inCloud : .unavailable }
            let ext = UTType(result.1 ?? "public.jpeg")?.preferredFilenameExtension ?? "jpg"
            url = dir.appendingPathComponent(key).appendingPathExtension(ext)
            do { try data.write(to: url, options: .atomic) } catch { return .unavailable }
        }
        // macOS accepts any file as a wallpaper, so make sure this one is an image that decodes.
        guard let thumb = thumbnail(url, maxPixel: 320) else {
            log("not a decodable image: \(p.id)")
            try? fm.removeItem(at: url)
            return .unavailable
        }
        return .ok(url, thumb)
    }

    static func thumbnail(_ url: URL, maxPixel: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }
}
