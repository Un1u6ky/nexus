package nexus.android.files

import org.junit.Assert.assertEquals
import org.junit.Test
import java.util.Locale

class FormatBytesTest {
    @Test
    fun sizesReadTheSameAsTheOtherApps() {
        val before = Locale.getDefault()
        Locale.setDefault(Locale.forLanguageTag("ru-RU"))
        try {
            assertEquals("999 B", formatBytes(999))
            assertEquals("1.5 KB", formatBytes(1_500))
            assertEquals("a megabyte is a million bytes, with a dot", "129.0 MB", formatBytes(129_000_000))
            assertEquals("2.50 GB", formatBytes(2_500_000_000))
        } finally {
            Locale.setDefault(before)
        }
    }
}
