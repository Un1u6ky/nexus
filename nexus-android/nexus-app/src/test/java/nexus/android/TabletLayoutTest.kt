package nexus.android

import org.junit.Assert.*
import org.junit.Test

class TabletLayoutTest {
    @Test fun foldsAndTabletsUseTheAvailableWindow() {
        assertFalse(tabletWindow(390, 844, false))
        assertFalse(tabletWindow(844, 390, false))
        assertTrue(tabletWindow(800, 1280, false))
        assertTrue(tabletWindow(1280, 800, false))
        assertFalse(tabletWindow(400, 880, true))
        assertTrue(tabletWindow(585, 700, true))
        assertFalse(tabletWindow(400, 700, false))
    }

    @Test fun tabletWorkspaceHasSixSectionsInIPadOrderAndCompactDestinations() {
        assertEquals(6, TabletSection.entries.size)
        assertEquals(listOf("Share", "Screen", "Phone", "Media", "Remote"), TabletSection.entries.drop(1).map { it.label })
        assertEquals(listOf("Remote desktop", "Virtual display"), TabletSection.Screen.visiblePages(PageVisibility()))
        assertEquals(listOf("Notifications", "Calls", "Phone data"), TabletSection.Phone.visiblePages(PageVisibility()))
        assertEquals("Confirm devices", TabletSection.compactArea("Phone data"))
        assertEquals("Remote camera", TabletSection.compactArea("Virtual display"))
        assertEquals("Clipboard sync", TabletSection.compactArea("Clipboard sync"))
    }

    @Test fun tabletSidebarCanExpandOnPortraitAndCollapseToIcons() {
        assertEquals(200, tabletSidebarWidth(800, false))
        assertEquals(176, tabletSidebarWidth(585, false))
        assertEquals(64, tabletSidebarWidth(585, true))
        assertEquals(64, tabletSidebarWidth(1200, true))
    }

    @Test fun deviceDetailsFitBesideTheListOnlyWhenThereIsRoom() {
        assertFalse(tabletSplitDevices(800 - tabletSidebarWidth(800, false), landscape = false))
        assertFalse(tabletSplitDevices(800 - tabletSidebarWidth(800, true), landscape = false))
        assertTrue(tabletSplitDevices(1280 - tabletSidebarWidth(1280, false), landscape = true))
        assertFalse(tabletSplitDevices(585 - tabletSidebarWidth(585, false), landscape = true))
        assertEquals(240, tabletDeviceListWidth(560))
        assertEquals(340, tabletDeviceListWidth(1000))
    }

    @Test fun tabletScreenVisibilityIsIndependentFromPhoneMedia() {
        val hiddenMedia = PageVisibility().withSection(Section.Media, false)
        assertTrue(TabletSection.Media.visiblePages(hiddenMedia).isEmpty())
        assertEquals(2, TabletSection.Screen.visiblePages(hiddenMedia).size)
        val hiddenPhone = hiddenMedia.withTabletSection(TabletSection.Phone, false)
        assertFalse(hiddenPhone.allows("Calls"))
        assertTrue(hiddenPhone.withTabletSection(TabletSection.Phone, true).allows("Calls"))
    }
}
