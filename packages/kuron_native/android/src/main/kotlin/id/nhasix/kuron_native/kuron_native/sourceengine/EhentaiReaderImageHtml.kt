package id.nhasix.kuron_native.kuron_native.sourceengine

import java.net.URI
import org.jsoup.Jsoup

/**
 * Pure Jsoup extraction of the actual image URL from a supplied E-Hentai
 * reader-page (`/s/...`) HTML document.
 *
 * Parity reference: `lib/core/utils/reader_image_repair_utils.dart`
 * (`extractSourceImageUrlFromHtml`, default image selector `#img`, attribute
 * order `src`, `data-src`, `data-lazy-src`, `data-original`, then the first
 * `srcset` value, resolved with `toAbsoluteRepairUrl`). Relative `src`
 * values resolve against the supplied canonical reader URL via
 * [URI.resolve], and `http://` outputs upgrade to `https://`, both matching
 * that behavior (the upgrade is pinned by
 * `test/unit/core/reader_image_repair_utils_test.dart`: "upgrades http://
 * and // to https:// in toAbsoluteRepairUrl").
 *
 * The Dart full-image anchor fallback (`a[href*="/fullimg/"]`, default link
 * selector at `reader_image_repair_utils.dart:23`, consumed by the
 * linkSelectors loop in `extractSourceImageUrlFromHtml` and by
 * `_nearestAnchorHref` for the wrapping anchor) is intentionally NOT
 * reproduced as a ready direct image here: the codebase classifies
 * `/fullimg/` as a non-direct resource that routes back through page
 * resolution (`EhentaiReaderDataSource.shouldResolve` in
 * `lib/data/datasources/remote/ehentai_reader_datasource.dart:41,56` and
 * the reader repair gate in
 * `lib/presentation/cubits/reader/reader_cubit.dart:2190,2209`). Only the
 * `#img` element (and a nested `img` within it) feeds this helper, which
 * mirrors the Dart priority of direct img attributes over any wrapping
 * anchor.
 *
 * Kept decoupled from [SourceEngine], transport, auth, cookies, and Reader
 * integration. No network, no persistence.
 */
object EhentaiReaderImageHtml {

    private const val IMAGE_SELECTOR = "#img"

    private val IMAGE_ATTRIBUTES = listOf(
        "src",
        "data-src",
        "data-lazy-src",
        "data-original",
    )

    sealed class ReaderImageResult {
        data class Success(
            val imageUrl: String,
        ) : ReaderImageResult()

        data class Failure(
            val errorCode: String = SourceEngineErrorCode.PARSE_FAILURE,
            val reason: String,
        ) : ReaderImageResult()
    }

    fun extractImageUrl(
        readerHtml: String,
        canonicalReaderUrl: String,
    ): ReaderImageResult {
        if (readerHtml.isBlank()) {
            return ReaderImageResult.Failure(reason = "Empty E-Hentai reader HTML")
        }
        val canonicalUri = parseHttpUri(canonicalReaderUrl.trim())
            ?: return ReaderImageResult.Failure(
                errorCode = SourceEngineErrorCode.INVALID_REQUEST,
                reason = "Canonical reader URL must be an absolute http(s) URL",
            )

        val element = Jsoup.parseBodyFragment(readerHtml).selectFirst(IMAGE_SELECTOR)
            ?: return ReaderImageResult.Failure(
                reason = "No $IMAGE_SELECTOR element in E-Hentai reader HTML",
            )

        val candidates = listOf(element) + element.select("img")
        for (candidate in candidates) {
            for (attribute in IMAGE_ATTRIBUTES) {
                val raw = candidate.attr(attribute).trim()
                if (raw.isNotEmpty()) {
                    return resolveImageUrl(raw, canonicalUri)
                }
            }
            val srcSet = firstSrcSetValue(candidate.attr("srcset"))
            if (srcSet != null) {
                return resolveImageUrl(srcSet, canonicalUri)
            }
        }

        return ReaderImageResult.Failure(
            reason = "No usable image source on $IMAGE_SELECTOR element",
        )
    }

    private fun firstSrcSetValue(srcSet: String): String? {
        if (srcSet.isBlank()) return null
        val first = srcSet.split(",").firstOrNull()?.trim().orEmpty()
        if (first.isEmpty()) return null
        return first.split(Regex("\\s+")).firstOrNull()?.trim()?.takeIf { it.isNotEmpty() }
    }

    private fun resolveImageUrl(
        raw: String,
        canonicalUri: URI,
    ): ReaderImageResult {
        val lowered = raw.lowercase()
        if (lowered.startsWith("data:") || lowered.startsWith("javascript:")) {
            return ReaderImageResult.Failure(
                reason = "Rejected non-http image source",
            )
        }
        val resolved: URI? = if (lowered.startsWith("http://") || lowered.startsWith("https://")) {
            runCatching { URI(raw) }.getOrNull()
        } else if (raw.startsWith("//")) {
            runCatching { URI("https:$raw") }.getOrNull()
        } else {
            runCatching { canonicalUri.resolve(raw) }.getOrNull()
        }
        if (resolved == null) {
            return ReaderImageResult.Failure(
                reason = "Invalid image URL in E-Hentai reader HTML",
            )
        }

        val scheme = resolved.scheme?.lowercase()
        if (scheme != "http" && scheme != "https") {
            return ReaderImageResult.Failure(
                reason = "Rejected non-http image scheme",
            )
        }
        if (resolved.host.isNullOrEmpty()) {
            return ReaderImageResult.Failure(
                reason = "Image URL has no host",
            )
        }
        // Parity with `toAbsoluteRepairUrl`: upgrade cleartext transport.
        val rawUrl = resolved.toString()
        val normalized = if (rawUrl.lowercase().startsWith("http://")) {
            "https://" + rawUrl.substring("http://".length)
        } else {
            rawUrl
        }
        return ReaderImageResult.Success(imageUrl = normalized)
    }

    private fun parseHttpUri(value: String): URI? {
        if (value.isEmpty()) return null
        val uri = runCatching { URI(value) }.getOrNull() ?: return null
        val scheme = uri.scheme?.lowercase() ?: return null
        if (scheme != "http" && scheme != "https") return null
        if (uri.host.isNullOrEmpty()) return null
        return uri
    }
}
