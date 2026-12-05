package id.nhasix.kuron_native.kuron_native.sourceengine

import java.net.URI
import org.jsoup.Jsoup

/**
 * Pure Kotlin resolver for the `/s/...` image-page links of one selected
 * E-Hentai gallery part page.
 *
 * Parity reference: `packages/kuron_special/lib/src/ehentai/ehentai_scraper_adapter.dart`
 * (`_extractReaderLinks`, `_normalizeReaderLink`) and the `EhentaiPartSemantics`
 * identity helpers in this package. Ordering and dedupe mirror the Dart
 * baseline (document order, first occurrence wins on the raw `href` value).
 *
 * Two deliberate hardening deltas versus a raw body-text regex, both recorded
 * in review: links are read from complete anchor `href` attributes (parsed
 * with the module's existing Jsoup), so an `/s/...`-shaped suffix inside an
 * unrelated host or bare prose is never resolved against the canonical
 * origin; and origin comparison covers scheme, host, and effective port, so
 * a cross-scheme URL never passes a host-only check. Resolution keeps the
 * exact reader path (plus any query, mirroring the Dart path+query
 * normalization) against the canonical origin.
 *
 * Kept decoupled from [SourceEngine], transport, and Reader integration.
 * No network, no persistence.
 */
object EhentaiPartPageLinks {

    private val READER_PATH_REGEX = Regex(
        """^/s/[A-Za-z0-9_-]+/[0-9]+-[0-9]+$""",
        RegexOption.IGNORE_CASE,
    )
    private val CANONICAL_PAGE_REGEX = Regex(
        """[?&]p=(\d+)""",
        RegexOption.IGNORE_CASE,
    )

    data class PageLink(
        val index: Int,
        val url: String,
    )

    sealed class PageLinksResult {
        data class Success(
            val identity: EhentaiPartSemantics.GalleryIdentity,
            val galleryPageIndex: Int,
            val pageLinks: List<PageLink>,
        ) : PageLinksResult()

        data class Failure(
            val errorCode: String = SourceEngineErrorCode.PARSE_FAILURE,
            val reason: String,
        ) : PageLinksResult()
    }

    fun extractPageLinks(
        partHtml: String,
        canonicalGalleryUrl: String,
        expectedGalleryId: String,
    ): PageLinksResult {
        val identity =
            EhentaiPartSemantics.extractGalleryIdentity(expectedGalleryId)
                ?: return PageLinksResult.Failure(
                    errorCode = SourceEngineErrorCode.INVALID_REQUEST,
                    reason = "Invalid expected E-Hentai gallery identity",
                )

        val canonicalUri = parseHttpUri(canonicalGalleryUrl.trim())
            ?: return PageLinksResult.Failure(
                errorCode = SourceEngineErrorCode.INVALID_REQUEST,
                reason = "Canonical gallery URL must be an absolute http(s) URL",
            )
        if (!galleryPathMatchesIdentity(canonicalUri, identity)) {
            return PageLinksResult.Failure(
                errorCode = SourceEngineErrorCode.INVALID_REQUEST,
                reason = "Canonical gallery path disagrees with expected gallery ${identity.pathKey}",
            )
        }

        val galleryPageIndex = CANONICAL_PAGE_REGEX.find(canonicalGalleryUrl)
            ?.groupValues?.getOrNull(1)?.toIntOrNull() ?: 0

        val seenRaw = LinkedHashSet<String>()
        val links = ArrayList<PageLink>()
        for (element in Jsoup.parseBodyFragment(partHtml).select("a[href]")) {
            val raw = element.attr("href").trim()
            if (raw.isEmpty() || !seenRaw.add(raw)) continue
            val resolved = resolveSameOriginReaderLink(raw, canonicalUri, identity.gid)
                ?: continue
            links.add(PageLink(index = links.size, url = resolved))
        }

        if (links.isEmpty()) {
            return PageLinksResult.Failure(
                reason = "No same-gallery /s/ page links for gallery ${identity.pathKey}",
            )
        }

        return PageLinksResult.Success(
            identity = identity,
            galleryPageIndex = galleryPageIndex,
            pageLinks = links,
        )
    }

    private fun parseHttpUri(value: String): URI? {
        if (value.isEmpty()) return null
        val uri = runCatching { URI(value) }.getOrNull() ?: return null
        val scheme = uri.scheme?.lowercase() ?: return null
        if (scheme != "http" && scheme != "https") return null
        if (uri.host.isNullOrEmpty()) return null
        return uri
    }

    private fun galleryPathMatchesIdentity(
        canonicalUri: URI,
        identity: EhentaiPartSemantics.GalleryIdentity,
    ): Boolean {
        val segments = canonicalUri.path.orEmpty().split("/").filter { it.isNotEmpty() }
        val galleryIndex = segments.indexOf("g")
        if (galleryIndex < 0) return false
        return segments.getOrNull(galleryIndex + 1) == identity.gid &&
            segments.getOrNull(galleryIndex + 2) == identity.token
    }

    private fun effectivePort(uri: URI): Int {
        if (uri.port != -1) return uri.port
        return when (uri.scheme?.lowercase()) {
            "https" -> 443
            "http" -> 80
            else -> -1
        }
    }

    private fun resolveSameOriginReaderLink(
        rawHref: String,
        canonicalUri: URI,
        expectedGid: String,
    ): String? {
        val resolved = runCatching { canonicalUri.resolve(rawHref) }.getOrNull()
            ?: return null
        if (!resolved.scheme.equals(canonicalUri.scheme, ignoreCase = true)) return null
        val resolvedHost = resolved.host ?: return null
        val canonicalHost = canonicalUri.host ?: return null
        if (!resolvedHost.equals(canonicalHost, ignoreCase = true)) return null
        if (effectivePort(resolved) != effectivePort(canonicalUri)) return null

        val path = resolved.path.orEmpty()
        if (!READER_PATH_REGEX.matches(path)) return null
        val pageToken = path.substringAfterLast("/")
        if (pageToken.substringBefore("-") != expectedGid) return null

        val portPart = if (resolved.port != -1) ":${resolved.port}" else ""
        val queryPart = if (!resolved.query.isNullOrEmpty()) "?${resolved.query}" else ""
        return "${resolved.scheme.lowercase()}://$resolvedHost$portPart$path$queryPart"
    }
}
