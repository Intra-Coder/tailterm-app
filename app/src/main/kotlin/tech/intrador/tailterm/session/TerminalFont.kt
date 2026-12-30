package tech.intrador.tailterm.session

import android.content.res.AssetManager
import android.graphics.Typeface
import android.graphics.fonts.Font
import android.graphics.fonts.FontFamily

/**
 * The terminal's font: JetBrains Mono 2.304 (SIL Open Font License 1.1) bundled in
 * `assets/fonts/`, where the licence text sits next to the two weights. Only the regular and
 * bold weights ship, to keep the APK small. The family holds both: the renderer resolves the
 * regular weight, and termlib draws bold cells by synthetically emboldening it
 * (`Paint.setFakeBoldText` never selects a family's 700 face, on any API level). The bold
 * weight still ships as mandated, so it is in place if a future termlib ever derives a bold
 * typeface from the family.
 *
 * `res/font` cannot hold the licence (aapt2 accepts only .xml/.ttf/.ttc/.otf there), and its
 * alternative, duplicating the fonts under a Gradle-generated resource directory, would hide
 * the truth of which file the terminal reads.
 */
object TerminalFont {
    private const val REGULAR = "fonts/jetbrains_mono_regular.ttf"
    private const val BOLD = "fonts/jetbrains_mono_bold.ttf"

    /** Builds the family from the bundled assets; the weights are cheap to cache in a remember. */
    fun load(assets: AssetManager): Typeface {
        val regular = Font.Builder(assets, REGULAR).setWeight(400).build()
        val bold = Font.Builder(assets, BOLD).setWeight(700).build()
        val family = FontFamily.Builder(regular).addFont(bold).build()
        return Typeface.CustomFallbackBuilder(family).setSystemFallback("monospace").build()
    }
}
