import Photos
import UIKit

/// Answers a trusted computer that browses this iPhone's photos. It works while Nexus is open,
/// and only when the person turned on Photos under Settings › Share from this iPhone.
@MainActor
final class PhotoSharing {
    private let images = PHCachingImageManager()
    var reply: ((String, UUID) -> Void)?
    /// Sends one exported original to the computer as an ordinary file transfer.
    var sendFile: ((URL, UUID) -> Void)?

    static var access: PHAuthorizationStatus { PHPhotoLibrary.authorizationStatus(for: .readWrite) }

    static func requestAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    static func item(_ asset: PHAsset) -> PhotoItem {
        let kind: String
        if asset.mediaType == .video {
            kind = "video"
        } else if asset.mediaSubtypes.contains(.photoLive) {
            kind = "live"
        } else {
            kind = "photo"
        }
        return PhotoItem(
            id: asset.localIdentifier,
            created: UInt64(max(0, (asset.creationDate ?? Date()).timeIntervalSince1970)),
            kind: kind,
            w: asset.pixelWidth,
            h: asset.pixelHeight,
            duration: asset.mediaType == .video ? asset.duration : nil
        )
    }

    func handle(_ json: String, kind: String, from peer: UUID, enabled: Bool) {
        let requestId = FeatureWire.envelope(json)?.requestId
        guard enabled else { return fail("disabled", requestId, peer) }
        let status = Self.access
        guard status == .authorized || status == .limited else { return fail("denied", requestId, peer) }
        switch kind {
        case "list":
            guard let request = FeatureWire.decode(ListRequest.self, json) else { return }
            list(request, to: peer)
        case "thumbs":
            guard let request = FeatureWire.decode(PhotoIdsRequest.self, json) else { return }
            thumbs(request, to: peer)
        case "fetch":
            guard let request = FeatureWire.decode(PhotoIdsRequest.self, json) else { return }
            fetch(request, to: peer)
        default:
            break
        }
    }

    private func fail(_ reason: String, _ requestId: String?, _ peer: UUID) {
        if let json = FeatureWire.encode(FeatureError(feature: FeatureName.photos, requestId: requestId, reason: reason)) { reply?(json, peer) }
    }

    private func list(_ request: ListRequest, to peer: UUID) {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "mediaType == %d || mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        let all = PHAsset.fetchAssets(with: options)
        let start = min(request.offset, all.count)
        let end = min(start + request.limit, all.count)
        var items: [PhotoItem] = []
        if start < end {
            all.enumerateObjects(at: IndexSet(integersIn: start..<end), options: []) { asset, _, _ in
                items.append(Self.item(asset))
            }
        }
        for page in FeaturePaging.pages(items) {
            let reply = PhotoItems(requestId: request.requestId, total: all.count, offset: start, items: page)
            if let json = FeatureWire.encode(reply) { self.reply?(json, peer) }
        }
    }

    private func thumbs(_ request: PhotoIdsRequest, to peer: UUID) {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: request.ids, options: nil)
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false
        // When iCloud cannot give the full picture, the small copy kept on the phone still makes a thumbnail.
        let local = PHImageRequestOptions()
        local.deliveryMode = .fastFormat
        local.resizeMode = .fast
        local.isNetworkAccessAllowed = false
        local.isSynchronous = false
        let size = CGSize(width: 320, height: 320)
        let manager = images
        assets.enumerateObjects { asset, _, _ in
            let send: (UIImage?) -> Bool = { [weak self] image in
                guard let image, let jpeg = Self.jpeg(image) else { return false }
                let thumb = PhotoThumb(requestId: request.requestId, id: asset.localIdentifier, jpeg: jpeg)
                Task { @MainActor in
                    if let json = FeatureWire.encode(thumb) { self?.reply?(json, peer) }
                }
                return true
            }
            manager.requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: options) { image, _ in
                if send(image) { return }
                manager.requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: local) { image, _ in
                    _ = send(image)
                }
            }
        }
    }

    /// A JPEG that fits the frame: lower quality first, then a smaller picture.
    nonisolated static func jpeg(_ image: UIImage) -> Data? {
        var picture = image
        // One point is one pixel: the screen's scale (3 on most iPhones) made each smaller copy three times wider in
        // pixels, so a picture that needed shrinking grew instead and its thumbnail never fit.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        // Shrink until it fits: four rounds stopped at about 400 pixels, where a detailed photo still weighs more
        // than the frame, and that photo got no thumbnail at all.
        while true {
            for quality in [0.7, 0.5, 0.35] {
                if let data = picture.jpegData(compressionQuality: quality), data.count <= PhotoThumb.maxBytes { return data }
            }
            let size = CGSize(width: picture.size.width * picture.scale * 0.7, height: picture.size.height * picture.scale * 0.7)
            guard min(size.width, size.height) >= 48 else { return nil }
            picture = UIGraphicsImageRenderer(size: size, format: format).image { _ in picture.draw(in: CGRect(origin: .zero, size: size)) }
        }
    }

    /// The name a fetched photo goes out under. Two photos of one request often share a name (IMG_0001.HEIC after
    /// the camera's count wrapped, image.jpg from a messenger): the second used to overwrite the first while it was
    /// still being sent, and the computer got the wrong photo. A name already taken becomes IMG_0001-copy.HEIC,
    /// then IMG_0001-copy-2.HEIC.
    nonisolated static func fileName(_ name: String, id: String, taken: Set<String>) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "_").trimmingCharacters(in: .whitespaces)
        let base = cleaned.isEmpty || cleaned == "." || cleaned == ".."
            ? "photo-" + id.filter { $0.isLetter || $0.isNumber }
            : cleaned
        guard taken.contains(base) else { return base }
        let ext = (base as NSString).pathExtension
        let stem = ext.isEmpty ? base : (base as NSString).deletingPathExtension
        let dotted = ext.isEmpty ? "" : "." + ext
        var copy = 1
        while true {
            let candidate = copy == 1 ? "\(stem)-copy\(dotted)" : "\(stem)-copy-\(copy)\(dotted)"
            if !taken.contains(candidate) { return candidate }
            copy += 1
        }
    }

    private func fetch(_ request: PhotoIdsRequest, to peer: UUID) {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: request.ids, options: nil)
        // The request id comes from the computer: only its letters and digits go into the path, as on Android.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-photos-\(String(request.requestId.filter { $0.isLetter || $0.isNumber }))", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var taken = Set<String>()
        assets.enumerateObjects { asset, _, _ in
            let resources = PHAssetResource.assetResources(for: asset)
            guard let resource = resources.first(where: { $0.type == .photo || $0.type == .video || $0.type == .fullSizePhoto }) ?? resources.first else { return }
            let name = Self.fileName(resource.originalFilename, id: asset.localIdentifier, taken: taken)
            taken.insert(name)
            let target = folder.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: target)
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            PHAssetResourceManager.default().writeData(for: resource, toFile: target, options: options) { [weak self] error in
                guard error == nil else { return }
                Task { @MainActor in self?.sendFile?(target, peer) }
            }
        }
    }
}
