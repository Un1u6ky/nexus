import NexusActivityHandoff
import NexusAuthentication
import NexusBattery
import NexusCalendar
import NexusCalls
import NexusContacts
import NexusCore
import NexusDeviceContext
import NexusDeviceControl
import NexusMediaControl
import NexusMediaStreaming
import NexusMessages
import NexusNotifications
import NexusPhotoLibrary
import NexusPresence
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
        .deviceControl,
        .presence,
        .battery,
        .photoLibrary,
        .contacts,
        .calendar,
        .mediaControl,
    ]
}
