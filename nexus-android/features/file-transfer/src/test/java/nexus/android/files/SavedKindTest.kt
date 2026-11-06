package nexus.android.files

import org.junit.Assert.assertEquals
import org.junit.Test

class SavedKindTest {
    @Test
    fun theButtonShowsTheFolderOnThePhoneStorage() {
        assertEquals("Show in folder", SavedCopy.LABEL)
        assertEquals("primary:Download/Nexus", SavedCopy.storageId("Download/Nexus/"))
        assertEquals("primary:Download/Nexus", SavedCopy.storageId("/Download/Nexus"))
    }
}
