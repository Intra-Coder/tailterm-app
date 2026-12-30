package tech.intrador.tailterm.remoteinput

/** Decides whether the viewer must make room for an IME that overlays the window. */
object RemoteInsets {
    /**
     * True when the window height did not shrink for the IME. On Android 15+ edge-to-edge windows
     * keep their full height and report the keyboard through WindowInsets.ime; on older resize
     * behaviour the root already lost the keyboard height.
     */
    fun imeNeedsPadding(imeBottomPx: Int, rootHeightPx: Int, windowHeightPx: Int): Boolean {
        if (imeBottomPx <= 0 || rootHeightPx <= 0 || windowHeightPx <= 0) return false
        return rootHeightPx.toLong() + imeBottomPx > windowHeightPx
    }
}
