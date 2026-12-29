package com.music.plavia

import com.music.plavia.data.AppUpdateChecker
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class UpdateAssetSelectionTest {

    private val release = Json.parseToJsonElement(
        """
        {"assets":[
          {"name":"BitChord-v1.9.1.apk","browser_download_url":"https://x/universal","state":"uploaded","digest":"sha256:${"a".repeat(64)}","size":100},
          {"name":"BitChord-v1.9.1_arm64-v8a.apk","browser_download_url":"https://x/arm64","state":"uploaded","digest":"sha256:${"b".repeat(64)}","size":70},
          {"name":"BitChord-v1.9.1_armeabi-v7a.apk","browser_download_url":"https://x/arm","state":"uploaded","digest":"sha256:${"c".repeat(64)}","size":60},
          {"name":"BitChordTV-v1.9.1.apk","browser_download_url":"https://x/tv","state":"uploaded","digest":"sha256:${"d".repeat(64)}","size":90}
        ]}
        """.trimIndent(),
    ).jsonObject

    @Test
    fun `the device ABI split wins over the universal APK`() {
        val asset = AppUpdateChecker.selectUpdateApk(release, listOf("arm64-v8a", "armeabi-v7a"), "BitChord-")
        assertEquals("BitChord-v1.9.1_arm64-v8a.apk", asset?.name)
        assertEquals("https://x/arm64", asset?.url)
        assertEquals("b".repeat(64), asset?.sha256)
        assertEquals(70L, asset?.size)
    }

    @Test
    fun `the universal APK is the fallback when no ABI matches`() {
        val asset = AppUpdateChecker.selectUpdateApk(release, listOf("x86_64"), "BitChord-")
        assertEquals("BitChord-v1.9.1.apk", asset?.name)
    }

    @Test
    fun `the TV APK is never selected by the phone prefix`() {
        val asset = AppUpdateChecker.selectUpdateApk(release, listOf("arm64-v8a"), "BitChord-")
        assertEquals("BitChord-v1.9.1_arm64-v8a.apk", asset?.name)
        assertNull(AppUpdateChecker.selectUpdateApk(release, emptyList(), "NoSuchPrefix-"))
    }

    @Test
    fun `a different or unreadable package is refused, never thrown`() {
        assertEquals(true, AppUpdateChecker.isExpectedPackage("com.music.plavia", "com.music.plavia"))
        // A dev build offered the release APK.
        assertEquals(false, AppUpdateChecker.isExpectedPackage("com.music.plavia", "com.dev.bitchord"))
        assertEquals(false, AppUpdateChecker.isExpectedPackage(null, "com.music.plavia"))
    }

    private fun apk(name: String) =
        """{"name":"$name","browser_download_url":"https://x/$name","state":"uploaded"}"""

    private fun releases(vararg assetNames: List<String>) = Json.parseToJsonElement(
        assetNames.joinToString(",", "[", "]") { names -> """{"assets":[${names.joinToString(",") { apk(it) }}]}""" },
    ).jsonArray

    @Test
    fun `TV skips a newer release that has no TV APK`() {
        val update = AppUpdateChecker.findTvUpdate(
            releases(listOf("BitChord-v1.12.apk"), listOf("BitChord-v1.11.apk", "BitChordTV-v1.11.apk")),
            listOf("arm64-v8a"),
            "BitChordTV-",
        )
        assertEquals("1.11", update?.version)
        assertEquals("BitChordTV-v1.11.apk", update?.asset?.name)
    }

    @Test
    fun `TV version comes from the file name, not the release order`() {
        val update = AppUpdateChecker.findTvUpdate(
            releases(listOf("BitChordTV-v1.9.apk"), listOf("BitChordTV-v1.10.1_arm64-v8a.apk")),
            listOf("arm64-v8a"),
            "BitChordTV-",
        )
        assertEquals("1.10.1", update?.version)
    }

    @Test
    fun `TV has nothing to offer when no release has a TV APK`() {
        assertNull(AppUpdateChecker.findTvUpdate(releases(listOf("BitChord-v1.12.apk")), emptyList(), "BitChordTV-"))
    }

    private val hyphenRelease = Json.parseToJsonElement(
        """
        {"assets":[
          {"name":"Plavia-1.15.1-arm64-v8a.apk","browser_download_url":"https://x/phone-arm64","state":"uploaded"},
          {"name":"Plavia-1.15.1-armeabi-v7a.apk","browser_download_url":"https://x/phone-arm","state":"uploaded"},
          {"name":"Plavia-1.15.1-universal.apk","browser_download_url":"https://x/phone-universal","state":"uploaded"},
          {"name":"PlaviaTV-1.15.1-universal.apk","browser_download_url":"https://x/tv-universal","state":"uploaded"},
          {"name":"PlaviaTV-1.15.1-armeabi-v7a.apk","browser_download_url":"https://x/tv-arm","state":"uploaded"},
          {"name":"PlaviaTV-1.15.1-arm64-v8a.apk","browser_download_url":"https://x/tv-arm64","state":"uploaded"}
        ]}
        """.trimIndent(),
    ).jsonObject

    @Test
    fun `hyphen ABI names select the matching TV split`() {
        val arm64 = AppUpdateChecker.selectUpdateApk(hyphenRelease, listOf("arm64-v8a"), "PlaviaTV-")
        assertEquals("PlaviaTV-1.15.1-arm64-v8a.apk", arm64?.name)
        val arm = AppUpdateChecker.selectUpdateApk(hyphenRelease, listOf("armeabi-v7a"), "PlaviaTV-")
        assertEquals("PlaviaTV-1.15.1-armeabi-v7a.apk", arm?.name)
        val fallback = AppUpdateChecker.selectUpdateApk(hyphenRelease, listOf("x86"), "PlaviaTV-")
        assertEquals("PlaviaTV-1.15.1-universal.apk", fallback?.name)
    }

    @Test
    fun `hyphen ABI names select the matching phone split`() {
        val arm = AppUpdateChecker.selectUpdateApk(hyphenRelease, listOf("armeabi-v7a"), "Plavia-")
        assertEquals("Plavia-1.15.1-armeabi-v7a.apk", arm?.name)
        val x86 = AppUpdateChecker.selectUpdateApk(hyphenRelease, listOf("x86_64"), "Plavia-")
        assertEquals("Plavia-1.15.1-universal.apk", x86?.name)
    }

    @Test
    fun `TV hyphen names yield a numeric version`() {
        val update = AppUpdateChecker.findTvUpdate(
            releases(
                listOf(
                    "Plavia-1.15.1-universal.apk",
                    "PlaviaTV-1.15.1-universal.apk",
                    "PlaviaTV-1.15.1-arm64-v8a.apk",
                ),
            ),
            listOf("arm64-v8a"),
            "PlaviaTV-",
        )
        assertEquals("1.15.1", update?.version)
        assertEquals("PlaviaTV-1.15.1-arm64-v8a.apk", update?.asset?.name)
        assertEquals("1.15.1", AppUpdateChecker.versionFromApkName("PlaviaTV-1.15.1-universal.apk", "PlaviaTV-"))
        assertEquals("1.10.1", AppUpdateChecker.versionFromApkName("PlaviaTV-v1.10.1_arm64-v8a.apk", "PlaviaTV-"))
    }

    /** Exact asset names that v1.15.1 will carry once the TV APKs are attached. */
    private val release1151Assets = listOf(
        "Plavia-1.15.1-arm64-v8a.apk",
        "Plavia-1.15.1-armeabi-v7a.apk",
        "Plavia-1.15.1-universal.apk",
        "PlaviaWear-prod-release.apk",
        "PlaviaTV-1.15.1-universal.apk",
        "PlaviaTV-1.15.1-arm64-v8a.apk",
        "PlaviaTV-1.15.1-armeabi-v7a.apk",
        "PlaviaTV-1.15.1-x86_64.apk",
        "SHA256SUMS.txt",
    )

    private val release1151 = Json.parseToJsonElement(
        """{"assets":[${release1151Assets.joinToString(",") { apk(it) }}]}""",
    ).jsonObject

    @Test
    fun `phone updater on v1_15_1 assets picks only the phone ABI or universal`() {
        val arm64 = AppUpdateChecker.selectUpdateApk(release1151, listOf("arm64-v8a"), "Plavia-")
        assertEquals("Plavia-1.15.1-arm64-v8a.apk", arm64?.name)
        val arm = AppUpdateChecker.selectUpdateApk(release1151, listOf("armeabi-v7a"), "Plavia-")
        assertEquals("Plavia-1.15.1-armeabi-v7a.apk", arm?.name)
        val x86 = AppUpdateChecker.selectUpdateApk(release1151, listOf("x86_64"), "Plavia-")
        assertEquals("Plavia-1.15.1-universal.apk", x86?.name)
        val unknown = AppUpdateChecker.selectUpdateApk(release1151, listOf("x86"), "Plavia-")
        assertEquals("Plavia-1.15.1-universal.apk", unknown?.name)

        for (asset in listOf(arm64, arm, x86, unknown)) {
            val name = asset!!.name
            assertEquals(true, name.startsWith("Plavia-1.15.1-"))
            assertEquals(false, name.startsWith("PlaviaTV-"))
            assertEquals(false, name.startsWith("PlaviaWear-"))
        }
    }

    @Test
    fun `TV updater on v1_15_1 assets picks only the TV ABI split`() {
        val arm64 = AppUpdateChecker.selectUpdateApk(release1151, listOf("arm64-v8a"), "PlaviaTV-")
        assertEquals("PlaviaTV-1.15.1-arm64-v8a.apk", arm64?.name)
        val arm = AppUpdateChecker.selectUpdateApk(release1151, listOf("armeabi-v7a"), "PlaviaTV-")
        assertEquals("PlaviaTV-1.15.1-armeabi-v7a.apk", arm?.name)
        val x86 = AppUpdateChecker.selectUpdateApk(release1151, listOf("x86_64"), "PlaviaTV-")
        assertEquals("PlaviaTV-1.15.1-x86_64.apk", x86?.name)

        for (asset in listOf(arm64, arm, x86)) {
            val name = asset!!.name
            assertEquals(true, name.startsWith("PlaviaTV-1.15.1-"))
            assertEquals(false, name.startsWith("Plavia-1.15.1-"))
            assertEquals(false, name.startsWith("PlaviaWear-"))
        }

        val update = AppUpdateChecker.findTvUpdate(
            releases(release1151Assets),
            listOf("arm64-v8a"),
            "PlaviaTV-",
        )
        assertEquals("1.15.1", update?.version)
        assertEquals("PlaviaTV-1.15.1-arm64-v8a.apk", update?.asset?.name)
    }

    @Test
    fun `TV updater falls back to the TV universal when the ABI split is missing`() {
        val withoutArm64 = Json.parseToJsonElement(
            """{"assets":[${
                release1151Assets.filter { it != "PlaviaTV-1.15.1-arm64-v8a.apk" }
                    .joinToString(",") { apk(it) }
            }]}""",
        ).jsonObject
        val fallback = AppUpdateChecker.selectUpdateApk(withoutArm64, listOf("arm64-v8a"), "PlaviaTV-")
        assertEquals("PlaviaTV-1.15.1-universal.apk", fallback?.name)

        val unknownAbi = AppUpdateChecker.selectUpdateApk(release1151, listOf("x86"), "PlaviaTV-")
        assertEquals("PlaviaTV-1.15.1-universal.apk", unknownAbi?.name)
    }
}
