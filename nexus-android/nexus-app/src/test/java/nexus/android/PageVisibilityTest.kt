package nexus.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PageVisibilityTest {
    @Test
    fun visibleSharePagesDetermineEntryAndAllowedDestinations() {
        val visibility = PageVisibility().withFeature(WindowFeature.Files, false)
        assertEquals(listOf(WindowFeature.Clipboard, WindowFeature.Links), visibility.sharePages)
        assertEquals("Clipboard sync", visibility.entry(Section.Share))
        assertFalse(visibility.allows("File transfer"))
        assertTrue(visibility.allows("Clipboard sync"))
    }

    @Test
    fun savedKeysHideSpecificItemsAndLeaveNewFeaturesVisible() {
        val visibility = PageVisibility(setOf("section.Media", "feature.Files", "feature.Unknown"))
        assertFalse(visibility.shows(Section.Media))
        assertFalse(visibility.shows(WindowFeature.Files))
        assertTrue(visibility.shows(WindowFeature.Clipboard))
        assertTrue(visibility.shows(WindowFeature.Trackpad))
    }

    @Test
    fun sectionSwitchPreservesIndividualChoices() {
        val original = PageVisibility().withFeature(WindowFeature.Camera, false)
        val hidden = original.withSection(Section.Media, false)
        assertNull(hidden.entry(Section.Media))
        assertFalse(hidden.shows(WindowFeature.Microphone))
        assertEquals(original, hidden.withSection(Section.Media, true))
    }

    @Test
    fun enablingAnEmptySectionRecoversItsFeaturesAndDevicesAlwaysStayAvailable() {
        val empty = Section.Remote.features.fold(PageVisibility()) { visibility, feature ->
            visibility.withFeature(feature, false)
        }
        assertFalse(empty.shows(Section.Remote))
        assertTrue(empty.withSection(Section.Remote, true).shows(WindowFeature.Trackpad))
        assertTrue(empty.withSection(Section.Devices, false).allows("Add device"))
    }
}
