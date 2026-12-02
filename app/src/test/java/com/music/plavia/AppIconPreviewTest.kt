package com.music.plavia

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Varios crashed because the Darkify tile is a layer-list passed to
 * Compose's painterResource, which throws IllegalArgumentException unless
 * the drawable is a raster file or a `<vector>`.
 */
class AppIconPreviewTest {

    @Test
    fun rasterFilesAreSafeForPainterResource() {
        assertTrue(painterResourceCanLoad("res/mipmap-xxxhdpi/ic_liquid_glass_foreground.png", xmlRoot = null))
        assertTrue(painterResourceCanLoad("res/drawable-nodpi/ic_launcher_foreground.png", xmlRoot = "ignored"))
    }

    @Test
    fun vectorXmlIsSafeAndOtherXmlIsNot() {
        assertTrue(painterResourceCanLoad("res/drawable/ic_example.xml", xmlRoot = "vector"))
        assertFalse(painterResourceCanLoad("res/drawable/ic_darkify_preview.xml", xmlRoot = "layer-list"))
        assertFalse(painterResourceCanLoad("res/mipmap-anydpi/ic_monochrome.xml", xmlRoot = "adaptive-icon"))
        assertFalse(painterResourceCanLoad(null, xmlRoot = "vector"))
        assertFalse(painterResourceCanLoad("", xmlRoot = "vector"))
    }

    @Test
    fun darkifyPreviewOnDiskIsALayerList() {
        val file = darkifyPreviewFile()
        val root = Regex("""<(?!\?|!)([A-Za-z0-9_:-]+)""")
            .find(file.readText())
            ?.groupValues
            ?.get(1)
        assertEquals("layer-list", root)
        assertFalse(painterResourceCanLoad(file.path, root))
    }

    private fun darkifyPreviewFile(): File {
        val relative = "src/main/res/drawable/ic_darkify_preview.xml"
        val candidates = listOf(
            File(relative),
            File("app/$relative"),
        )
        return candidates.firstOrNull { it.isFile }
            ?: error("ic_darkify_preview.xml not found from ${File(".").absolutePath}")
    }
}
