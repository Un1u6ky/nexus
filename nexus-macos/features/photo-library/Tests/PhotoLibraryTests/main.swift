import Foundation
import NexusCore

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

import NexusPhotoLibrary

let page = PhotoItems(requestId: "r", total: 2, offset: 0, items: [PhotoItem(id: "A/L0/001", created: 1, kind: "photo", w: 4032, h: 3024)])
check(FeatureWire.decode(PhotoItems.self, FeatureWire.encode(page) ?? "") == page, "a page of photos round-trips")
let thumb = PhotoThumb(requestId: "r", id: "A", jpeg: Data([0xFF, 0xD8, 0xFF]))
check(Data(base64Encoded: thumb.jpeg) == Data([0xFF, 0xD8, 0xFF]), "a thumbnail carries its JPEG in base64")
check(PhotoIdsRequest(kind: "fetch", ids: Array(repeating: "x", count: 100)).ids.count == 60, "one request asks for at most sixty photos")
check(PhotoBrowserModel.explain("disabled").contains("Share from this iPhone"), "a phone that does not share photos says where to turn it on")
print("photo library tests passed")
