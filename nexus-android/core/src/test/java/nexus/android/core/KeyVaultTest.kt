package nexus.android.core

import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class KeyVaultTest {
    private fun dataDir(): File {
        val dir = Files.createTempDirectory("nexus-vault").toFile()
        File(dir, "identity.json").writeText("""{"deviceId":"x","privateKeyStore":"android-keystore","privateKeySealed":"AA=="}""")
        return dir
    }

    @Test
    fun aKeystoreErrorLeavesTheIdentityInPlace() {
        val dir = dataDir()
        assertFalse(KeyVault.setAsideIfKeyGone(dir) { throw java.security.KeyStoreException("not ready") })
        assertTrue(File(dir, "identity.json").isFile)
        dir.deleteRecursively()
    }

    @Test
    fun anIdentityWhoseKeyIsGoneIsSetAside() {
        val dir = dataDir()
        assertTrue(KeyVault.setAsideIfKeyGone(dir) { false })
        assertFalse(File(dir, "identity.json").exists())
        assertTrue(dir.listFiles()!!.any { it.name.startsWith("identity-unreadable-") })
        dir.deleteRecursively()
    }

    @Test
    fun anIdentityWithItsKeyStays() {
        val dir = dataDir()
        assertFalse(KeyVault.setAsideIfKeyGone(dir) { true })
        assertTrue(File(dir, "identity.json").isFile)
        dir.deleteRecursively()
    }
}
