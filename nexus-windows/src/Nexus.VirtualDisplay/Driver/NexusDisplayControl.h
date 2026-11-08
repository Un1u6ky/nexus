// What Nexus sends to the Nexus Display driver. Nexus.VirtualDisplay/DisplayDriver.cs keeps the same numbers.
#pragma once

#include <guiddef.h>

// Device interface the driver publishes. Nexus opens it with CreateFile and sends the two IOCTLs below.
// {1B3B55ED-7C5C-4C7E-80B0-4EA82C92626E}
DEFINE_GUID(GUID_NEXUS_DISPLAY_INTERFACE, 0x1b3b55ed, 0x7c5c, 0x4c7e, 0x80, 0xb0, 0x4e, 0xa8, 0x2c, 0x92, 0x62, 0x6e);

// CTL_CODE(FILE_DEVICE_UNKNOWN, 0x800, METHOD_BUFFERED, FILE_ANY_ACCESS): plug in one monitor with NEXUS_DISPLAY_MODE.
// A monitor that is already there is unplugged first, so the new size and rate are offered.
#define IOCTL_NEXUS_DISPLAY_ADD 0x00222000u

// CTL_CODE(FILE_DEVICE_UNKNOWN, 0x801, METHOD_BUFFERED, FILE_ANY_ACCESS): unplug the monitor. No input.
#define IOCTL_NEXUS_DISPLAY_REMOVE 0x00222004u

#define NEXUS_DISPLAY_VERSION 1u

typedef struct NEXUS_DISPLAY_MODE
{
    unsigned int Version; // NEXUS_DISPLAY_VERSION
    unsigned int Width;   // pixels, even, 640..7680
    unsigned int Height;  // pixels, even, 480..4320
    unsigned int Rate;    // Hz, 24..240
} NEXUS_DISPLAY_MODE;
