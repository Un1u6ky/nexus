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
import NexusRemoteAudio
import NexusRemoteCamera
import NexusSecureApproval
import NexusSharedPointer
import NexusVirtualDisplay

public extension PlannedFeature {
    static let all: [PlannedFeature] = [
        .activityHandoff,
        .remoteCamera,
        .remoteAudio,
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
        .sharedPointer,
    ]
}
