package tech.intrador.tailterm.session

import java.net.URI
import java.net.URISyntaxException

private const val APPROVAL_HOST = "login.tailscale.com"
private const val APPROVAL_PREFIX = "https://"
private const val TRAILING_PUNCTUATION = ".,;:!?)]}>'\""

/**
 * Finds the Approval URL in an SSH auth banner from Tailscale SSH check mode: the first word
 * that [isApprovalUrl] accepts, once trailing punctuation is removed. Null when there is none.
 *
 * Tailscale forwards the control plane's banner text verbatim and its wording is not fixed, so
 * the URL is searched for rather than matched against a sentence.
 */
internal fun approvalUrlIn(banner: String): String? =
    banner.split(' ', '\t', '\r', '\n')
        .asSequence()
        .mapNotNull(::candidate)
        .firstOrNull(::isApprovalUrl)

/** The part of [word] from `https://` on, without trailing punctuation. */
private fun candidate(word: String): String? {
    val start = word.indexOf(APPROVAL_PREFIX)
    if (start < 0) return null
    return word.substring(start).trimEnd { it in TRAILING_PUNCTUATION }
}

/**
 * The one rule for an Approval URL. The banner comes from the network and the URL is opened in
 * the browser, so only an `https` URL whose authority is exactly `login.tailscale.com` (no user
 * info, no port), with a path, and made of printable ASCII is accepted.
 */
fun isApprovalUrl(text: String): Boolean {
    if (text.any { it < '!' || it > '~' }) return false
    val uri = try {
        URI(text)
    } catch (_: URISyntaxException) {
        return false
    }
    return uri.scheme == "https" &&
        uri.rawAuthority == APPROVAL_HOST &&
        uri.host == APPROVAL_HOST &&
        uri.rawUserInfo == null &&
        uri.port == -1 &&
        uri.rawPath.orEmpty().length > 1
}
