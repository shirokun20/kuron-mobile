package id.nhasix.kuron_native.kuron_native.download

import okhttp3.HttpUrl
import java.io.IOException

internal class HlsFailure(val code: String, message: String) : IOException(message)

internal data class HlsByteRange(val offset: Long, val length: Long) {
    val end: Long get() = offset + length - 1
}

internal data class HlsResource(val url: HttpUrl, val range: HlsByteRange?)

internal sealed interface HlsPart {
    data class Tag(val line: String) : HlsPart
    data class Map(val resource: HlsResource) : HlsPart
    data class Segment(val duration: Double, val resource: HlsResource) : HlsPart
}

internal class HlsMediaPlaylist private constructor(val parts: List<HlsPart>) {
    companion object {
        private val attribute = Regex("""(?:^|,)\s*([A-Z0-9-]+)=(?:"([^"]*)"|([^,]*))""")
        private val localTags = setOf(
            "#EXT-X-TARGETDURATION",
            "#EXT-X-VERSION",
            "#EXT-X-MEDIA-SEQUENCE",
            "#EXT-X-DISCONTINUITY",
            "#EXT-X-DISCONTINUITY-SEQUENCE",
            "#EXT-X-PLAYLIST-TYPE",
        )
        private val unsupportedTags = setOf(
            "#EXT-X-STREAM-INF", "#EXT-X-MEDIA", "#EXT-X-I-FRAMES-ONLY",
            "#EXT-X-SKIP", "#EXT-X-PART", "#EXT-X-DEFINE", "#EXT-X-GAP",
            "#EXT-X-CONTENT-STEERING",
        )

        fun parse(text: String, finalUrl: HttpUrl): HlsMediaPlaylist {
            val lines = text.removePrefix("\uFEFF").lineSequence()
                .map(String::trim).filter(String::isNotEmpty).toList()
            if (lines.firstOrNull() != "#EXTM3U") unsupported()

            val parts = mutableListOf<HlsPart>()
            var lastSegment: HlsResource? = null
            var lastMap: HlsResource? = null
            var duration: Double? = null
            var pendingRange: String? = null
            var ended = false
            for (line in lines.drop(1)) {
                val tag = line.substringBefore(':')
                when {
                    tag == "#EXT-X-SESSION-KEY" ||
                        (tag == "#EXT-X-KEY" && attributes(line)["METHOD"] != "NONE") ->
                        throw HlsFailure("HLS_ENCRYPTED", "Encrypted or DRM-protected HLS is unsupported")
                    tag in unsupportedTags -> unsupported()
                    tag == "#EXT-X-ENDLIST" -> ended = true
                    tag == "#EXT-X-MAP" -> {
                        val attrs = attributes(line)
                        val url = resolve(finalUrl, attrs["URI"] ?: unsupported())
                        val map = HlsResource(url, attrs["BYTERANGE"]?.let {
                            range(it, url, lastMap ?: lastSegment)
                        })
                        parts.add(HlsPart.Map(map))
                        lastMap = map
                    }
                    tag == "#EXTINF" -> {
                        if (duration != null || ended) unsupported()
                        duration = line.substringAfter(':', "").substringBefore(',').toDoubleOrNull()
                            ?.takeIf { it.isFinite() && it >= 0 } ?: unsupported()
                    }
                    tag == "#EXT-X-BYTERANGE" -> {
                        if (pendingRange != null) unsupported()
                        pendingRange = line.substringAfter(':', "")
                    }
                    tag in localTags -> parts.add(HlsPart.Tag(line))
                    !line.startsWith('#') -> {
                        val url = resolve(finalUrl, line)
                        val resource = HlsResource(url, pendingRange?.let { range(it, url, lastSegment) })
                        parts.add(HlsPart.Segment(duration ?: unsupported(), resource))
                        lastSegment = resource
                        duration = null
                        pendingRange = null
                    }
                }
            }
            if (!ended || lastSegment == null || duration != null || pendingRange != null ||
                parts.none { it is HlsPart.Tag && it.line.startsWith("#EXT-X-TARGETDURATION:") }) {
                unsupported()
            }
            return HlsMediaPlaylist(parts)
        }

        private fun attributes(line: String): Map<String, String> =
            attribute.findAll(line.substringAfter(':', "")).associate { match ->
                match.groupValues[1] to (match.groups[2]?.value ?: match.groupValues[3])
            }

        private fun resolve(base: HttpUrl, reference: String): HttpUrl {
            if (reference.isBlank() || reference.contains("{\$")) unsupported()
            return base.resolve(reference)?.takeIf { it.username.isEmpty() && it.password.isEmpty() }
                ?: unsupported()
        }

        private fun range(raw: String, url: HttpUrl, previous: HlsResource?): HlsByteRange {
            val length = raw.substringBefore('@').toLongOrNull()?.takeIf { it > 0 } ?: unsupported()
            val offset = if ('@' in raw) {
                raw.substringAfter('@').toLongOrNull() ?: unsupported()
            } else {
                previous?.takeIf { it.url == url }?.range?.let { it.end + 1 } ?: unsupported()
            }
            if (offset < 0 || offset > Long.MAX_VALUE - length) unsupported()
            return HlsByteRange(offset, length)
        }

        private fun unsupported(): Nothing =
            throw HlsFailure("HLS_UNSUPPORTED", "Only supported, complete HLS VOD media playlists can be saved")
    }
}
