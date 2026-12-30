package tech.intrador.tailterm.files

import androidx.core.content.FileProvider

/**
 * The app's only file-sharing surface: the private download cache, exposed to one app at a time
 * through a read-only URI grant. Subclassed rather than declared directly, as FileProvider's
 * documentation requires for reliable behaviour across devices.
 */
class DownloadFileProvider : FileProvider()