package id.nhasix.kuron_native.kuron_native

import androidx.media3.common.C
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.TrackSelectionParameters
import androidx.media3.common.Tracks
import java.util.regex.Pattern

/**
 * One distinct video height offered by the current [Tracks], with the
 * [TrackSelectionOverride] that selects it.
 */
data class VideoQualityLevel(
    val height: Int,
    val override: TrackSelectionOverride,
)

/**
 * Pure Media3 track-selection helpers behind the player's Quality menu.
 *
 * Kept free of Activity state so the grouping, sorting, and override rules
 * are unit-testable on the JVM.
 */
object VideoQualitySelector {
    private val HEIGHT_IN_LABEL: Pattern =
        Pattern.compile("\\b\\d{3,4}\\s*p\\b", Pattern.CASE_INSENSITIVE)

    /**
     * Collects one level per distinct positive video height, sorted
     * descending. Only supported tracks in `C.TRACK_TYPE_VIDEO` groups are
     * considered. When several tracks share a height, the track in the
     * currently selected group wins; ties break by highest nominal
     * throughput ([peakBitrate], unknown last).
     */
    fun collectLevels(tracks: Tracks): List<VideoQualityLevel> {
        val candidates = ArrayList<Candidate>()
        for (group in tracks.groups) {
            if (group.type != C.TRACK_TYPE_VIDEO) continue
            for (index in 0 until group.length) {
                if (!group.isTrackSupported(index)) continue
                val format = group.getTrackFormat(index)
                if (format.height <= 0) continue
                candidates.add(
                    Candidate(
                        height = format.height,
                        bitrate = format.peakBitrate,
                        group = group,
                        groupSelected = group.isSelected,
                        trackIndex = index,
                    )
                )
            }
        }
        return candidates
            .groupBy { it.height }
            .map { (height, sameHeight) ->
                val chosen = sameHeight
                    .sortedWith(
                        compareByDescending<Candidate> { it.groupSelected }
                            .thenByDescending { it.bitrate }
                    )
                    .first()
                VideoQualityLevel(
                    height = height,
                    override = TrackSelectionOverride(
                        chosen.group.mediaTrackGroup,
                        chosen.trackIndex,
                    ),
                )
            }
            .sortedByDescending { it.height }
    }

    /** The Quality menu is only useful with at least two distinct heights. */
    fun hasMultipleHeights(levels: List<VideoQualityLevel>): Boolean = levels.size >= 2

    /**
     * True when a manual video-height choice is active. The selected track
     * itself also moves while in Auto, so Auto vs manual is tracked by the
     * presence of a video override, not by the active track.
     */
    fun hasVideoOverride(params: TrackSelectionParameters): Boolean =
        params.overrides.values.any { it.type == C.TRACK_TYPE_VIDEO }

    /**
     * Appends the source's known [qualityHeight] to its Sources-dialog label,
     * unless the label already carries a height (`720p`, `1080P`, ...).
     */
    fun formatSourceLabel(label: String, qualityHeight: Int?): String {
        if (qualityHeight == null || qualityHeight <= 0) return label
        if (HEIGHT_IN_LABEL.matcher(label).find()) return label
        return "$label (${qualityHeight}p)"
    }

    private data class Candidate(
        val height: Int,
        val bitrate: Int,
        val group: Tracks.Group,
        val groupSelected: Boolean,
        val trackIndex: Int,
    )
}
