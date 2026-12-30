package hr.pvt.fxmp

import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The same cases as apple/macos/Tests/main.swift, with the real texts. */
class TextsTest {
    private fun texts(lang: String) = JSONObject(File("../../ui/locales/$lang.json").readText())
    private val en = L10n("en", texts("en"), texts("en"))
    private val hr = L10n("hr", texts("hr"), texts("en"))

    @Test
    fun translates() {
        assertEquals("Retry", en.t("conn.retry"))
        assertEquals("no.such.key", en.t("no.such.key"))
        assertEquals("1 file", en.t("scan.files", "n" to 1))
        assertEquals("12\u00a0340 files", en.t("scan.files", "n" to 12340))
        assertEquals("3 datoteke", hr.t("scan.files", "n" to 3))
        assertEquals("11 datoteka", hr.t("scan.files", "n" to 11))
        assertEquals("few", L10n.plural("hr", 22))
        assertEquals("other", L10n.plural("hr", 12))
        assertEquals("999", L10n.count(999))
        assertEquals("1\u00a0234\u00a0567", L10n.count(1_234_567))
    }

    @Test
    fun readsPayloads() {
        val np = NowPlaying(
            JSONObject("""{"id":7,"artist":"A","title":"T","album":"Al","year":null,"genre_display":"Rock","paused":false,"duration_ms":125000}"""),
        )
        assertEquals(NowPlaying(7, "A", "T", null, "Rock", false, 125000), np)
        assertNull(optionalObject("null"))
        assertEquals("ok", jsonText("\"ok\""))
        val library = Library(0, "x", true, Source.Smb(Server(host = " h ", share = "s"), null)).json()
        val source = library.getJSONObject("source")
        assertEquals("h", source.getJSONObject("primary").getString("host"))
        assertTrue(source.isNull("secondary") && source.getJSONObject("primary").isNull("domain"))
        assertEquals(Source.Local("/m"), Source.of(Source.Local("/m").json()))
    }

    private fun status(json: String) = Status(JSONObject(json))

    @Test
    fun saysWhatIsWrong() {
        val failed = """"failed":{"which":"primary","host":"nas","share":"/Music","root":"/MP3/","username":"zz"}"""
        fun one(status: String) = status("""{"status":"$status","libraries":[{"id":1,"name":"","status":"$status",$failed},{"id":2,"name":"","status":"ok"}]}""")
        assertEquals("nas refused the password for zz", Texts.status(one("auth"), en))
        assertEquals("Not found on the server: smb://nas/Music/MP3", Texts.status(one("notfound"), en))
        assertEquals("Connected to the backup server", Texts.status(one("secondary"), en))
        assertTrue(Texts.isConnecting(null) && !Texts.isConnecting(one("auth")))
        val gone = status("""{"status":"unreachable","libraries":[{"id":2,"name":"","status":"unreachable"}]}""")
        val known = listOf(Library(2, "", true, Source.Local("/Volumes/Disk/Music"), "/Volumes/Disk/Music"))
        assertEquals("Cannot connect to /Volumes/Disk/Music", Texts.status(gone, en, known))
        assertEquals("Cannot connect to the music share", Texts.status(gone, en))
        assertEquals("Main server", Texts.library(1, "", null, en))
        assertEquals("Music", Texts.library(known[0], en))
        assertEquals("Library 4", Texts.library(4, "  ", null, en))
    }

    @Test
    fun tellsAboutTheScan() {
        val progress = JSONObject("""{"seen":1500,"read":10,"failed":2,"current":"x","library":{"id":2,"name":"Disk"},"library_index":2,"library_count":3}""")
        assertEquals("Disk (2/3): Scanning… 1\u00a0500 files (unreadable: 2)", Texts.scanProgress(progress, en))
        assertEquals("Scanning… listing files", Texts.scanProgress(null, en))
        val done = JSONObject("""{"ok":true,"cancelled":false,"cancel_reason":null,"error":null,"total":3,"read":3,"unchanged":0,"failed":0,"removed":0,"skipped_dirs":1,"offline":[{"id":2,"name":"","error":"x"}],"from_backup":[],"looks_empty":[]}""")
        assertEquals(
            "Library refreshed: 3 files. New or changed: 3, unreadable: 0, removed: 0. 1 folder could not be read; its tracks were kept. Not reachable, their tracks were kept: Library 2.",
            Texts.scanDone(done, en),
        )
    }

    @Test
    fun writesTracksAndTimes() {
        assertEquals("skoda durda", fold(" Škoda Đurđa "))
        assertEquals("A – T (1991)", Texts.track("A ", "T", 1991))
        assertEquals("—", Texts.track("", "", null))
        assertEquals("1:23 / 4:56", Texts.position(83_000, 296_000))
        assertEquals("0:00:05 / 1:00:00", Texts.position(5_000, 3_600_000))
        assertEquals("0:05", Texts.position(5_000, null))
        assertEquals("3. T", Texts.albumTrack(Track(1, 3, "A", "T", null, null), "A"))
    }

    @Test
    fun sortsGenres() {
        val genres = listOf(Genre(UNKNOWN_GENRE, "", 1), Genre("rock", "Rock", 5), Genre("_tag:x", "X", 2), Genre("pop", "Pop", 3))
        val (known, rest) = Texts.sections(genres)
        assertEquals(listOf("rock", "pop"), known.map { it.key })
        assertEquals(listOf("_tag:x", UNKNOWN_GENRE), rest.map { it.key })
        assertEquals(listOf("Pop"), Texts.mergeChoices(listOf("Polka", "Pop"), genres, genres[1], ""))
        assertEquals(listOf("Pop", "Polka"), Texts.mergeChoices(listOf("Polka", "Pop"), genres, genres[1], "po"))
    }

    @Test
    fun filtersThePlaylist() {
        assertNull(queueFilter(" ", emptySet(), null, null, false))
        val filter = JSONObject(queueFilter("a", setOf("rock"), 1990, null, true)!!)
        assertEquals("[1990,9999]", filter.getJSONArray("years").toString())
        assertEquals(JSONArray(listOf("rock")).toString(), filter.getJSONArray("genres").toString())
        assertTrue(filter.getBoolean("unknown_year"))
        assertFalse(JSONObject(queueFilter("a", emptySet(), null, null, false)!!).has("years"))
    }
}
