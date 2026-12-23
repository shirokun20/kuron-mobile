package id.nhasix.kuron_native.kuron_native

import org.json.JSONArray
import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * Config-driven sniff trigger selectors: sanitization caps, safe JSON
 * encoding into the trigger JS (no raw interpolation), and empty/absent
 * fallback to the generic-only trigger.
 */
internal class SniffTriggerSelectorsTest {

    @Test
    fun `null and empty degrade to empty list`() {
        assertTrue(ProxyWebViewHandler.sanitizeSniffTriggerSelectors(null).isEmpty())
        assertTrue(ProxyWebViewHandler.sanitizeSniffTriggerSelectors(emptyList()).isEmpty())
        assertTrue(
            ProxyWebViewHandler.sanitizeSniffTriggerSelectors(
                listOf("", "   "),
            ).isEmpty(),
        )
    }

    @Test
    fun `trims dedupes preserves order and caps at 8 and 120 chars`() {
        val raw = listOf("  #a  ", "#a", "#b") +
            (0..9).map { "#s$it" } +
            listOf("x".repeat(121), "y".repeat(120))
        val out = ProxyWebViewHandler.sanitizeSniffTriggerSelectors(raw)
        assertEquals(8, out.size)
        assertEquals(listOf("#a", "#b") + (0..5).map { "#s$it" }, out)
        // Exactly-120-char selector survives when within cap.
        val atLimit = ProxyWebViewHandler.sanitizeSniffTriggerSelectors(
            listOf("y".repeat(120)),
        )
        assertEquals(listOf("y".repeat(120)), atLimit)
    }

    @Test
    fun `trigger js json-encodes selectors without raw breakout`() {
        val evil = listOf(
            "#vserver.play-button",
            "a\\\";alert(1);//",
            "b\\c\nd</script>",
        )
        val js = ProxyWebViewHandler.buildSniffTriggerJs(evil)
        // No raw unescaped breakout sequence from the malicious selectors.
        assertFalse(js.contains("a\";alert(1)"))
        assertFalse(js.contains("</script>"))
        // The embedded JSON array round-trips to the sanitized selectors.
        val start = js.indexOf("var configuredSels = ") +
            "var configuredSels = ".length
        val parsed = JSONArray(js.substring(start))
        assertEquals(evil.size, parsed.length())
        for (i in evil.indices) {
            assertEquals(evil[i], parsed.getString(i))
        }
        // Once-per-element guard present; generic selectors unchanged.
        assertTrue(js.contains("data-kuron-sniff-clicked"))
        assertTrue(js.contains(".jw-display-icon-container"))
        assertTrue(js.contains(".vjs-big-play-button"))
    }

    @Test
    fun `absent selectors return exact legacy generic trigger js`() {
        val legacy = """
                        (function() {
                          try {
                            function triggerDoc(doc) {
                              if (!doc) return;
                              var media = doc.querySelectorAll('video, audio');
                              for (var m = 0; m < media.length; m++) {
                                try { media[m].defaultMuted = true; media[m].muted = true; media[m].volume = 0; } catch (_) {}
                              }
                              var v = doc.querySelector('video');
                              if (v && v.paused) { v.muted = true; v.volume = 0; v.play().catch(function(){}); }
                              var sels = ['.jw-display-icon-container', '.jw-icon-display', '.plyr__control--overlaid', '.vjs-big-play-button', '#play', '.play-btn', '.btn-play', '[aria-label="Play"]', '#playback'];
                              for (var i = 0; i < sels.length; i++) {
                                var el = doc.querySelector(sels[i]);
                                if (el) { el.click(); break; }
                              }
                            }
                            triggerDoc(document);
                            var frames = document.querySelectorAll('iframe');
                            for (var j = 0; j < frames.length; j++) {
                              try { triggerDoc(frames[j].contentDocument); } catch (_) {}
                            }
                          } catch (_) {}
                        })();
                    """.trimIndent()
        assertEquals(legacy, ProxyWebViewHandler.buildSniffTriggerJs(null))
        assertEquals(legacy, ProxyWebViewHandler.buildSniffTriggerJs(emptyList()))
        // Sanitizes-to-empty (blank/oversized only) also stays legacy.
        assertEquals(
            legacy,
            ProxyWebViewHandler.buildSniffTriggerJs(listOf("", "x".repeat(121))),
        )
        assertFalse(legacy.contains("data-kuron-sniff-clicked"))
        assertFalse(legacy.contains("configuredSels"))
    }

    @Test
    fun `configured path scans all matches for first visible unclicked`() {
        val js = ProxyWebViewHandler.buildSniffTriggerJs(listOf("#vserver.play-button"))
        val allMatches = js.indexOf("doc.querySelectorAll(configuredSels[c])")
        val scanLoop = js.indexOf("for (var k = 0; k < matches.length; k++)")
        val visibleGate = js.indexOf("alreadyClicked(cel) || !isVisible(cel)")
        val click = js.indexOf("cel.click()")
        assertTrue(allMatches >= 0)
        assertTrue(scanLoop > allMatches)
        assertTrue(visibleGate > scanLoop)
        assertTrue(click > visibleGate)
        // Hidden first match must not block: the loop continues past
        // invisible/marked entries instead of breaking on index 0.
        assertTrue(js.contains("if (alreadyClicked(cel) || !isVisible(cel)) continue;"))
    }

    @Test
    fun `generic path respects shared-element dedupe marker`() {
        val js = ProxyWebViewHandler.buildSniffTriggerJs(listOf("#shared-play"))
        val genericStart = js.indexOf("var sels = [")
        assertTrue(genericStart >= 0)
        val configuredSection = js.substring(0, genericStart)
        val genericSection = js.substring(genericStart)
        // Configured path consults+sets the marker; generic path (strictly
        // in configured mode) consults it but never marks, so a shared
        // element clicked by a configured selector is not re-clicked by
        // the generic path, while generic-only legacy cadence is kept.
        assertTrue(configuredSection.contains("alreadyClicked(cel)"))
        assertTrue(configuredSection.contains("markClicked(cel)"))
        assertTrue(genericSection.contains("alreadyClicked(gel)"))
        assertFalse(genericSection.contains("markClicked(gel)"))
        assertTrue(genericSection.contains("doc.querySelectorAll(sels[i])"))
        assertTrue(genericSection.contains("for (var g = 0; g < gm.length; g++)"))
    }

    @Test
    fun `oversized list is capped inside built js`() {
        val raw = (0..20).map { "#sel$it" }
        val js = ProxyWebViewHandler.buildSniffTriggerJs(raw)
        val start = js.indexOf("var configuredSels = ") +
            "var configuredSels = ".length
        val parsed = JSONArray(js.substring(start))
        assertEquals(ProxyWebViewHandler.SNIFF_TRIGGER_SELECTOR_MAX, parsed.length())
    }
}
