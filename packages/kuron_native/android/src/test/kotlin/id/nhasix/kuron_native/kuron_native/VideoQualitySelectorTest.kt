package id.nhasix.kuron_native.kuron_native

import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.TrackGroup
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.TrackSelectionParameters
import androidx.media3.common.Tracks
import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class VideoQualitySelectorTest {

    @Test
    fun `collects distinct heights sorted descending`() {
        val groupA = videoGroup(
            selected = false,
            720 to 2_000_000,
            1080 to 5_000_000,
        )
        val groupB = videoGroup(
            selected = true,
            720 to 8_000_000,
            480 to 1_000_000,
        )
        val tracks = Tracks(listOf(groupA, groupB, audioGroup()))

        val levels = VideoQualitySelector.collectLevels(tracks)

        assertEquals(listOf(1080, 720, 480), levels.map { it.height })
        assertTrue(VideoQualitySelector.hasMultipleHeights(levels))
    }

    @Test
    fun `prefers selected group then highest throughput for duplicate heights`() {
        val groupA = videoGroup(
            selected = false,
            720 to 9_000_000,
        )
        val groupB = videoGroup(
            selected = true,
            720 to 1_000_000,
            1080 to 4_000_000,
        )
        val tracks = Tracks(listOf(groupA, groupB))

        val levels = VideoQualitySelector.collectLevels(tracks)
        val byHeight = levels.associateBy { it.height }

        assertEquals(
            groupB.mediaTrackGroup,
            byHeight.getValue(720).override.mediaTrackGroup,
        )
        assertEquals(
            groupB.mediaTrackGroup,
            byHeight.getValue(1080).override.mediaTrackGroup,
        )
    }

    @Test
    fun `ignores unsupported tracks and non-positive heights`() {
        val formats = listOf(
            Format.Builder().setSampleMimeType(MimeTypes.VIDEO_H264).setHeight(480)
                .setPeakBitrate(800_000).build(),
            Format.Builder().setSampleMimeType(MimeTypes.VIDEO_H264).setHeight(720)
                .setPeakBitrate(2_000_000).build(),
            Format.Builder().setSampleMimeType(MimeTypes.VIDEO_H264).setHeight(0)
                .setPeakBitrate(500_000).build(),
        )
        val group = Tracks.Group(
            TrackGroup(*formats.toTypedArray()),
            false,
            intArrayOf(
                C.FORMAT_UNSUPPORTED_TYPE,
                C.FORMAT_HANDLED,
                C.FORMAT_HANDLED,
            ),
            booleanArrayOf(false, false, false),
        )

        val levels = VideoQualitySelector.collectLevels(Tracks(listOf(group)))

        assertEquals(listOf(720), levels.map { it.height })
    }

    @Test
    fun `single track does not show quality menu`() {
        val tracks = Tracks(listOf(videoGroup(selected = true, 720 to 3_000_000)))

        val levels = VideoQualitySelector.collectLevels(tracks)

        assertEquals(1, levels.size)
        assertFalse(VideoQualitySelector.hasMultipleHeights(levels))
    }

    @Test
    fun `empty tracks collect nothing`() {
        val levels = VideoQualitySelector.collectLevels(Tracks.EMPTY)

        assertTrue(levels.isEmpty())
        assertFalse(VideoQualitySelector.hasMultipleHeights(levels))
    }

    @Test
    fun `override marks manual selection and clear restores auto`() {
        val group = videoGroup(selected = true, 720 to 3_000_000, 1080 to 6_000_000)
        val level1080 = VideoQualitySelector.collectLevels(Tracks(listOf(group)))
            .first { it.height == 1080 }

        val auto = TrackSelectionParameters.Builder().build()
        assertFalse(VideoQualitySelector.hasVideoOverride(auto))

        val manual = auto.buildUpon()
            .setOverrideForType(level1080.override)
            .build()
        assertTrue(VideoQualitySelector.hasVideoOverride(manual))

        val backToAuto = manual.buildUpon()
            .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
            .build()
        assertFalse(VideoQualitySelector.hasVideoOverride(backToAuto))
    }

    @Test
    fun `audio-only override is not a video override`() {
        val audio = audioGroup()
        val params = TrackSelectionParameters.Builder()
            .setOverrideForType(TrackSelectionOverride(audio.mediaTrackGroup, 0))
            .build()

        assertFalse(VideoQualitySelector.hasVideoOverride(params))
    }

    @Test
    fun `bare resolution labels read as resolution and source as original`() {
        assertEquals("540p", VideoQualitySelector.formatSourceLabel("540", 540))
        assertEquals("360p", VideoQualitySelector.formatSourceLabel("360", 360))
        assertEquals(
            "Source (Original)",
            VideoQualitySelector.formatSourceLabel("Source", null),
        )
        assertEquals(
            "Source (Original)",
            VideoQualitySelector.formatSourceLabel("source", 0),
        )
        assertEquals(
            "Server 1 (540p)",
            VideoQualitySelector.formatSourceLabel("Server 1", 540),
        )
        assertEquals(
            "Source (Original)",
            VideoQualitySelector.formatSourceLabel("Source (Original)", null),
        )
    }

    @Test
    fun `progressive multi-resolution sources collapse to one quality option per height`() {
        val options = VideoQualitySelector.collectProgressiveQualityOptions(
            listOf(
                entry("a", "540", 540),
                entry("b", "360", 360),
                entry("c", "Source", null),
            ),
        )
        assertEquals(listOf(540, 360, null), options.map { it.qualityHeight })
        assertEquals("540p", VideoQualitySelector.formatSourceLabel(options[0].label, options[0].qualityHeight))
        assertEquals("Source (Original)", VideoQualitySelector.formatSourceLabel(options[2].label, options[2].qualityHeight))
    }

    @Test
    fun `single resolution or server-based sources offer no quality options`() {
        assertTrue(
            VideoQualitySelector.collectProgressiveQualityOptions(
                listOf(entry("a", "720p", 720)),
            ).isEmpty(),
        )
        assertTrue(
            VideoQualitySelector.collectProgressiveQualityOptions(
                listOf(
                    entry("a", "Server 1", null, serverId = "s1"),
                    entry("b", "Server 2", null, serverId = "s2"),
                ),
            ).isEmpty(),
        )
    }

    private fun entry(
        id: String,
        label: String,
        qualityHeight: Int?,
        serverId: String? = null,
    ) = VideoStreamEntry(
        id = id,
        label = label,
        url = "https://cdn.example/$id.mp4",
        kind = "progressive",
        serverId = serverId,
        qualityHeight = qualityHeight,
    )

    @Test
    fun `source label gains height only when missing`() {
        assertEquals(
            "Server 1 (720p)",
            VideoQualitySelector.formatSourceLabel("Server 1", 720),
        )
        assertEquals(
            "Server 2 - 1080p",
            VideoQualitySelector.formatSourceLabel("Server 2 - 1080p", 1080),
        )
        assertEquals(
            "Server 3 - 720P",
            VideoQualitySelector.formatSourceLabel("Server 3 - 720P", 480),
        )
        assertEquals(
            "Server 4",
            VideoQualitySelector.formatSourceLabel("Server 4", null),
        )
        assertEquals(
            "Server 5",
            VideoQualitySelector.formatSourceLabel("Server 5", 0),
        )
    }

    private fun videoGroup(
        selected: Boolean,
        vararg heights: Pair<Int, Int>,
    ): Tracks.Group {
        val formats = heights.map { (height, bitrate) ->
            Format.Builder()
                .setSampleMimeType(MimeTypes.VIDEO_H264)
                .setHeight(height)
                .setPeakBitrate(bitrate)
                .build()
        }
        return Tracks.Group(
            TrackGroup(*formats.toTypedArray()),
            false,
            IntArray(formats.size) { C.FORMAT_HANDLED },
            BooleanArray(formats.size) { selected },
        )
    }

    private fun audioGroup(): Tracks.Group {
        val format = Format.Builder()
            .setSampleMimeType(MimeTypes.AUDIO_AAC)
            .build()
        return Tracks.Group(
            TrackGroup(format),
            false,
            intArrayOf(C.FORMAT_HANDLED),
            booleanArrayOf(true),
        )
    }
}
