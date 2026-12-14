package net.wault.ui

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlin.test.fail

class BrandMarkConsistencyTest {

    private fun source(vararg candidates: String): String =
        candidates.map(::File).firstOrNull { it.isFile }?.readText()
            ?: fail("none of ${candidates.toList()} found from ${File(".").absolutePath}")

    private fun launcherPaths(name: String): String {
        val xml = source(
            "src/androidMain/res/drawable/$name.xml",
            "composeApp/src/androidMain/res/drawable/$name.xml"
        )
        return Regex("""android:pathData="([^"]+)"""").findAll(xml).joinToString("") { it.groupValues[1] }
    }

    private fun inAppWaultMarkPath(): String {
        val kotlin = source(
            "src/commonMain/kotlin/net/wault/ui/theme/BrandMarks.kt",
            "composeApp/src/commonMain/kotlin/net/wault/ui/theme/BrandMarks.kt"
        )
        val declaration = kotlin.substringAfter("private const val WAULT_MARK_PATH =", "")
            .substringBefore("\n\n")
        assertTrue(declaration.isNotBlank(), "WAULT_MARK_PATH must be declared in BrandMarks.kt")
        return Regex(""""([^"]*)"""").findAll(declaration).joinToString("") { it.groupValues[1] }
    }

    @Test
    fun theInAppWaultMarkIsTheLauncherLogo() {
        assertEquals(launcherPaths("ic_launcher_foreground"), inAppWaultMarkPath())
    }

    @Test
    fun theMonochromeLauncherIconIsTheSameLogo() {
        assertEquals(launcherPaths("ic_launcher_foreground"), launcherPaths("ic_launcher_monochrome"))
    }
}
