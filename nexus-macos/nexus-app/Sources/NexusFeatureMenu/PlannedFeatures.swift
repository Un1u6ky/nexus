import NexusActivityHandoff
import NexusCalendar
import NexusCalls
import NexusContacts
import NexusCore
import NexusDeviceControl
import NexusMediaControl
import NexusMediaStreaming
import NexusMessages
import NexusNotifications
import NexusPhotoLibrary
import NexusPresence

public extension PlannedFeature {
    static let all: [PlannedFeature] = [
        .activityHandoff,
        .mediaStreaming,
        .notifications,
        .calls,
        .messages,
        .deviceControl,
        .presence,
        .photoLibrary,
        .contacts,
        .calendar,
        .mediaControl,
    ]
}
