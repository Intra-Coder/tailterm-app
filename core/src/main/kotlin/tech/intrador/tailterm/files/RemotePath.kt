package tech.intrador.tailterm.files

/**
 * Paths in a Machine's file namespace, as Remote files and the file browser handle them: absolute,
 * `/`-separated, and lexical only (nothing here asks the Machine). A trailing `/` is ignored: it
 * names the same folder as the path without it.
 */
object RemotePath {
    /** True for the root folder, written `/`, several slashes, or empty. */
    fun isRoot(path: String): Boolean = path.trimEnd('/').isEmpty()

    /** The folder holding [path]; the root's parent is the root itself. */
    fun parentOf(path: String): String {
        val trimmed = path.trimEnd('/')
        val slash = trimmed.lastIndexOf('/')
        return if (slash <= 0) "/" else trimmed.substring(0, slash)
    }

    /** [name] inside the folder [parent]; an empty [parent] is the root. */
    fun childPath(parent: String, name: String): String {
        val folder = parent.trimEnd('/')
        return "$folder/$name"
    }

    /** The last component of [path]; `/` for the root. */
    fun nameOf(path: String): String {
        val trimmed = path.trimEnd('/')
        return if (trimmed.isEmpty()) "/" else trimmed.substringAfterLast('/')
    }

    /** [path] with empty and `.` segments dropped, `..` applied, and `..` above the root dropped. */
    fun normalize(path: String): String {
        val segments = ArrayDeque<String>()
        for (segment in path.split('/')) {
            when (segment) {
                "", "." -> Unit
                ".." -> segments.removeLastOrNull()
                else -> segments.addLast(segment)
            }
        }
        return "/" + segments.joinToString("/")
    }

    /**
     * The lowercased extension of the file [name], without its dot; empty when there is none. A
     * leading dot (`.env`) or a trailing one (`notes.`) is not an extension.
     */
    fun extensionOf(name: String): String {
        val dot = extensionDotOf(name)
        return if (dot < 0) "" else name.substring(dot + 1).lowercase()
    }

    /**
     * Where the extension's dot sits in [name], or -1 when it has none, by [extensionOf]'s rule:
     * the one place that decides what an extension is, for the classifier and for the display.
     */
    fun extensionDotOf(name: String): Int {
        val dot = name.lastIndexOf('.')
        return if (dot <= 0 || dot == name.length - 1) -1 else dot
    }
}
