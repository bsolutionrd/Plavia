package com.music.plavia

import com.music.plavia.ui.screens.isSupportEmail
import com.music.plavia.ui.screens.supportDiagnostics
import com.music.plavia.ui.screens.supportEmailBody
import com.music.plavia.ui.screens.supportSourceName
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SupportMessageTest {

    @Test
    fun emailMustLookLikeAnAddress() {
        assertTrue(isSupportEmail("ada@perezsystems.com"))
        assertFalse(isSupportEmail("ada"))
        assertFalse(isSupportEmail("ada@"))
        assertFalse(isSupportEmail("ada@host"))
        assertFalse(isSupportEmail(""))
    }

    @Test
    fun aSourceUrlOrSecretIsNotNamed() {
        assertEquals("My FLAC", supportSourceName("My FLAC", "Addon"))
        assertEquals("Addon", supportSourceName("https://files.example/stream?token=abc", "Addon"))
        assertEquals("Addon", supportSourceName("user:pass@host", "Addon"))
        assertEquals("YouTube Music", supportSourceName("", "YouTube Music"))
    }

    @Test
    fun diagnosticsCarryNoAccountAndNoUrl() {
        val text = supportDiagnostics(
            versionName = "1.14.2",
            versionCode = 48,
            model = "samsung SM-S936B",
            androidRelease = "16",
            sdk = 36,
            language = "es",
            sources = listOf("YouTube Music", "Internet Archive"),
        )
        assertTrue(text.contains("Version: 1.14.2 (48)"))
        assertTrue(text.contains("Sources: YouTube Music, Internet Archive"))
        assertFalse(text.contains("token"))
        assertFalse(text.contains("http"))
        assertFalse(text.contains("@"))
    }

    @Test
    fun bodyMatchesTheMailTemplate() {
        val body = supportEmailBody(
            name = "Luis",
            email = "luis@example.com",
            message = "La etiqueta no aparece",
            diagnostics = "App: Plavia",
        )
        assertEquals(
            """
            Nombre: Luis
            Correo: luis@example.com

            La etiqueta no aparece

            — Información técnica —
            App: Plavia
            """.trimIndent(),
            body,
        )
        val plain = supportEmailBody("Luis", "luis@example.com", "Hola", diagnostics = null)
        assertFalse(plain.contains("Información técnica"))
    }
}
