import NexusActivityHandoff
import NexusAuthentication
import NexusBattery
import NexusCalendar
import NexusCalls
import NexusContacts
import NexusCore
import NexusDeviceContext
import NexusDeviceControl
import NexusFindDevice
import NexusMediaControl
import NexusMediaStreaming
import NexusMessages
import NexusNotifications
import NexusPhotoLibrary
import NexusPresence
import NexusSecureApproval
import NexusVirtualDisplay

public extension PlannedFeature {
    static let all: [PlannedFeature] = [
        .activityHandoff,
        .virtualDisplay,
        .mediaStreaming,
        .notifications,
        .calls,
        .messages,
        .deviceContext,
        .authentication,
        .secureApproval,
        .deviceControl,
        .presence,
        .battery,
        .photoLibrary,
        .contacts,
        .calendar,
        .mediaControl,
        .findDevice,
    ]
}
