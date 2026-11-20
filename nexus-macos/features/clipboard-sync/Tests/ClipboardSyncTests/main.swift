import Foundation
import NexusClipboardSync

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

final class FakeClipboard: ClipboardSurface {
    var changeCount = 1
    var text: String?
    var image: Data?
    var holdsFiles = false
    var holdsPrivate = false

    func readText() -> String? { text }

    func writeText(_ text: String) {
        self.text = text
        image = nil
        changeCount += 1
    }

    func readImage() -> Data? { image }

    func writeImage(_ data: Data) {
        image = data
        text = nil
        changeCount += 1
    }

    func userCopies(_ text: String) {
        self.text = text
        image = nil
        changeCount += 1
    }
}

var watch = ClipboardWatch()
check(watch.observe("hello") == nil, "a copy is ignored until the section is watching a trusted computer")
check(watch.receive("") == false && watch.lastText.isEmpty, "an empty network text is ignored")
check(watch.receive("from the other computer"), "network text is remembered")
check(watch.lastText == "from the other computer", "the screen shows the text that arrived")
watch.watching = true
check(watch.observe("from the other computer") == nil, "the text just written from the network is not sent back")
check(watch.suppress == nil, "the echo is consumed once")
check(watch.observe("from the other computer") == "from the other computer", "a later copy of the same text is sent")
check(watch.receive("again"), "another network text is remembered")
watch.acknowledgeWrite()
check(watch.suppress == nil && watch.observe("again") == "again", "after the write is acknowledged, copying that text sends it")
check(watch.observe("") == nil, "an empty local pasteboard is not sent")
check(watch.observe(nil) == nil, "a pasteboard without text is not sent")
check(watch.observe("second") == "second" && watch.lastText == "second", "a new local copy replaces the last text")
watch.watching = false
check(watch.observe("third") == nil && watch.lastText == "second", "closing the section stops sending")

let board = FakeClipboard()
let sync = ClipboardBoard(surface: board, pollsAutomatically: false)
var sent: [String] = []
sync.onLocalCopy = { payload in
    if case .text(let text) = payload { sent.append(text) }
}
sync.setWatching(false)
board.userCopies("while closed")
sync.poll()
check(sent.isEmpty, "a copy while the section is closed is not sent")

sync.setWatching(true)
board.userCopies("command c")
sync.setWatching(true)
sync.poll()
check(sent == ["command c"], "Command+C while clipboard sync is on is sent")
sync.poll()
check(sent == ["command c"], "the same pasteboard generation is not sent twice")

sync.receive("from windows")
check(sync.lastText == "from windows" && board.text == "from windows", "incoming text is written back to the pasteboard")
sync.poll()
check(sent == ["command c"], "writing the network text does not send it back")
board.userCopies("from windows")
sync.poll()
check(sent == ["command c", "from windows"], "copying that text again after the echo is sent")

sync.receive("")
check(board.text == "from windows", "an empty incoming text does not clear the pasteboard")

let photo = Data([9, 8, 7])
board.image = photo
board.changeCount += 1
var images: [Data] = []
sync.onLocalCopy = { payload in
    if case .image(let data) = payload { images.append(data) }
}
sync.poll()
check(images == [photo], "a copied photo is sent")
sync.receiveImage(photo)
sync.poll()
check(images == [photo], "the photo just written from the network is not sent back")
board.image = photo
board.changeCount += 1
sync.poll()
check(images == [photo, photo], "copying that photo again sends it")

sync.setWatching(false)
board.image = Data([1, 2, 3])
board.changeCount += 1
sync.poll()
check(images == [photo, photo], "a photo while clipboard sync is off is not sent")

sync.setWatching(true)
var fromFile: [ClipboardPayload] = []
sync.onLocalCopy = { fromFile.append($0) }
board.image = nil
board.text = "report.pdf"
board.holdsFiles = true
board.changeCount += 1
sync.poll()
check(fromFile.isEmpty, "a copied file is sent neither as a photo nor as its name")
board.holdsFiles = false
board.text = "482913"
board.holdsPrivate = true
board.changeCount += 1
sync.poll()
check(fromFile.isEmpty, "a private copy, such as a one-time code, is not sent")
board.holdsPrivate = false
check(ClipboardCopy.photoFile(["/tmp/a.PNG"]) == "/tmp/a.PNG", "one picture file is a photo")
check(ClipboardCopy.photoFile(["/tmp/report.pdf"]) == nil, "another file is not a photo")
check(ClipboardCopy.photoFile(["/tmp/a.png", "/tmp/b.png"]) == nil, "several files are not one photo")

check(ClipboardCopy.explanation(enabled: false, peerNames: ["Mac"]) == "Clipboard sync is off. Copies stay on this Mac.", "clipboard sync off stays on this Mac")
check(ClipboardCopy.explanation(enabled: true, peerNames: []).contains("Confirm devices"), "clipboard sync waits for a trusted device")
check(ClipboardCopy.explanation(enabled: true, peerNames: ["iPhone"]).contains("iPhone"), "one computer is named in the clipboard hint")
check(ClipboardCopy.thumbnail(Data()) == nil, "an empty photo has no thumbnail")

print("clipboard sync tests passed")
