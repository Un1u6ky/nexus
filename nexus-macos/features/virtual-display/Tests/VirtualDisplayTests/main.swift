import Foundation
import NexusRemoteDesktop
import NexusVirtualDisplay

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

// The viewer's screen is used as is up to 4K and scaled down past it.
let retina = VirtualDisplayPlan.fit(width: 2880, height: 1864)
check(retina.width == 2880 && retina.height == 1864, "a MacBook screen keeps its pixels")
let wide = VirtualDisplayPlan.fit(width: 5120, height: 2880)
check(wide.width == 3840 && wide.height == 2160, "a 5K screen is fitted to 4K")
let odd = VirtualDisplayPlan.fit(width: 1365, height: 767)
check(odd.width % 2 == 0 && odd.height % 2 == 0, "the size is even for the encoder")
let unknown = VirtualDisplayPlan.fit(width: 0, height: 0)
check(unknown.width == 1920 && unknown.height == 1080, "an unknown screen becomes 1080p")

// Refresh rate is 60 or 120 Hz, 120 by default.
check(VirtualDisplayPlan.defaultRate == 120, "the display starts at 120 Hz")
check(VirtualDisplayPlan.rate(120) == 120 && VirtualDisplayPlan.rate(144) == 120, "120 Hz and above is 120")
check(VirtualDisplayPlan.rate(60) == 60 && VirtualDisplayPlan.rate(30) == 60, "below 120 is 60")
check(VirtualDisplayPlan.rateMatches(reported: 120, wanted: 120), "120 Hz matches")
check(VirtualDisplayPlan.rateMatches(reported: 59.94, wanted: 60), "59.94 Hz counts as 60")
check(!VirtualDisplayPlan.rateMatches(reported: 60, wanted: 120), "60 Hz is not 120")
check(VirtualDisplayPlan.rateMatches(reported: 0, wanted: 120), "an unreported rate is not an error")

// Modes: full size and a 2x mode half as large.
let modes = VirtualDisplayPlan.modes(width: 2880, height: 1800)
check(modes.count == 2 && modes[0] == (2880, 1800) && modes[1] == (1440, 900), "a Retina screen offers 1x and 2x")
check(VirtualDisplayPlan.startMode(width: 2880, height: 1800) == (1440, 900), "a Retina screen starts at 2x")
check(VirtualDisplayPlan.startMode(width: 2560, height: 1440) == (2560, 1440), "a 1440p monitor starts at 1x")
check(VirtualDisplayPlan.modes(width: 1024, height: 640).count == 1, "a small screen has no 2x mode")
let size = VirtualDisplayPlan.millimeters(width: 2200, height: 1100)
check(abs(size.width - 508) < 1, "physical size follows 110 pixels per inch at 1x")

// The hello asks for a monitor with the flag and the size.
let hello = DesktopPacket(kind: .hello, flags: DesktopPacket.virtualDisplayFlag, width: 2880, height: 1800, payload: Data(repeating: 1, count: 101))
guard let parsed = DesktopPacket.decode(hello.encode()) else {
    check(false, "the hello decodes")
    exit(1)
}
check(parsed.flags & DesktopPacket.virtualDisplayFlag != 0, "the virtual display flag survives")
check(parsed.width == 2880 && parsed.height == 1800, "the screen size survives")
check(DesktopPacket.virtualDisplayFlag & (DesktopPacket.keyframeFlag | DesktopPacket.pictureFlag | DesktopPacket.naturalScrollFlag) == 0, "the flag has its own bit")

// Only computers that offer a display are listed on the page.
let id = UUID()
let offered = DesktopPeer(id: id, name: "PC", host: "192.168.1.20", port: 47623, mode: "display")
let shared = DesktopPeer(id: UUID(), name: "Other", host: "192.168.1.21", port: 47623)
let computers = [
    DesktopComputer(id: id, name: "Office PC", host: "192.168.1.20", online: true, phone: false),
    DesktopComputer(id: shared.id, name: "Other", host: "192.168.1.21", online: true, phone: false),
]
let visible = DesktopTarget.visible(discovered: [offered, shared], computers: computers)
check(visible.first(where: { $0.id == id })?.mode == "display", "the display mode is kept when merged with the device list")
check(visible.first(where: { $0.id == shared.id })?.mode == "", "a shared screen has no mode")

print("virtual display tests passed")
