package hr.pvt.fxmp

import java.text.DateFormat
import java.text.Normalizer
import java.util.Date
import java.util.Locale
import kotlin.math.abs
import org.json.JSONObject

/** The interface's texts from ui/locales: `{name}` places, plural forms, grouped numbers. */
class L10n(val lang: String, private val dict: JSONObject, private val fallback: JSONObject) {
    fun t(key: String, vararg params: Pair<String, Any?>): String {
        val own = dict.has(key)
        var text = when (val value = if (own) dict.get(key) else fallback.opt(key)) {
            is String -> value
            is JSONObject -> {
                val n = (params.firstOrNull { it.first == "n" }?.second as? Number)?.toInt() ?: 0
                value.optString(plural(if (own) lang else "en", n), value.optString("other", key))
            }
            else -> return key
        }
        for ((name, value) in params) {
            text = text.replace("{$name}", if (value is Int || value is Long) count((value as Number).toLong()) else "$value")
        }
        return text
    }

    companion object {
        fun plural(lang: String, n: Int): String {
            if (lang != "hr") return if (n == 1) "one" else "other"
            val d = n % 10
            val dd = n % 100
            return when {
                d == 1 && dd != 11 -> "one"
                d in 2..4 && dd !in 12..14 -> "few"
                else -> "other"
            }
        }

        /** 12340 as "12 340", with a no-break space. */
        fun count(n: Long): String {
            val digits = abs(n).toString().reversed().chunked(3).joinToString("\u00a0").reversed()
            return if (n < 0) "-$digits" else digits
        }
    }
}

/** Lowercase, no diacritics, trimmed: "Škoda" and "skoda" match. */
fun fold(text: String): String =
    Normalizer.normalize(text.replace('đ', 'd').replace('Đ', 'D'), Normalizer.Form.NFD)
        .replace(Regex("\\p{Mn}+"), "").lowercase(Locale.ROOT).trim()

// The wording rules of ui/lib.mjs, as ported in apple/macos Texts.swift and Browse.swift.
object Texts {
    private val problems = setOf("unreachable", "auth", "notfound", "timeout", "noroute", "missing")
    private val statuses = problems + setOf("ok", "secondary")
    private val failCodes = setOf("not_found", "timeout", "unreachable", "decode", "unsupported", "tag", "io")

    fun track(artist: String, title: String, year: Int?): String {
        val label = listOf(artist, title).map { it.trim() }.filter { it.isNotEmpty() }.joinToString(" – ")
        return when {
            label.isEmpty() -> "—"
            year != null && year != 0 -> "$label ($year)"
            else -> label
        }
    }

    /** "3. Title (1999)"; the artist only when it is not the album's. */
    fun albumTrack(track: Track, artist: String): String {
        val label = track(if (track.artist == artist) "" else track.artist, track.title, track.year)
        return if (track.number != null && track.number > 0) "${track.number}. $label" else label
    }

    fun album(album: Album, l: L10n): String {
        val name = album.name.ifEmpty { l.t("albums.unknown") }
        return if (album.year == null || album.year == 0) name
        else l.t("albums.year", "name" to name, "year" to album.year.toString())
    }

    fun time(ms: Long, hours: Boolean = false): String {
        val total = ms / 1000
        val (h, m, s) = Triple(total / 3600, total % 3600 / 60, total % 60)
        fun two(v: Long) = v.toString().padStart(2, '0')
        return if (hours || h > 0) "$h:${two(m)}:${two(s)}" else "$m:${two(s)}"
    }

    fun position(ms: Long, duration: Long?): String {
        if (duration == null || duration <= 0) return time(ms)
        val hours = duration >= 3_600_000
        return "${time(minOf(ms, duration), hours)} / ${time(duration, hours)}"
    }

    fun library(id: Long, name: String, source: Source?, l: L10n): String {
        if (name.isNotBlank()) return name.trim()
        if (id == MAIN_LIBRARY) return l.t("libraries.main")
        val own = when (source) {
            is Source.Local -> source.path.split('/').lastOrNull { it.isNotEmpty() }
            is Source.Smb -> source.primary.host.trim().ifEmpty { null }
            null -> null
        }
        return own ?: l.t("libraries.number", "id" to id.toString())
    }

    fun library(library: Library, l: L10n) = library(library.id, library.name, library.source, l)

    /** Where a library is; one without a server says so. */
    fun location(library: Library, l: L10n): String =
        if (library.source is Source.Smb && library.source.primary.host.isBlank()) l.t("conn.not_set_up")
        else library.location

    fun connection(status: String, l: L10n): String = if (status in statuses) l.t("conn.$status") else ""

    fun isProblem(status: String): Boolean = status in problems

    /** No answer yet, or one that is tried again on its own. */
    fun isConnecting(status: Status?): Boolean =
        status == null || status.status in setOf("unreachable", "timeout", "noroute")

    private fun address(f: FailedServer): String =
        "smb://" + listOf(f.host, f.share, f.root).map { it.trim('/', '\\') }.filter { it.isNotEmpty() }.joinToString("/")

    /** What is wrong with one library, in words that say what to fix. */
    fun problem(lib: LibraryStatus, l: L10n, known: List<Library> = emptyList()): String {
        val f = lib.failed
        val full = known.firstOrNull { it.id == lib.id }
        val where = f?.let(::address) ?: full?.location ?: ""
        return when (lib.status) {
            "auth" -> f?.let { l.t("conn.auth_to", "user" to it.username, "host" to it.host) }
            "notfound" -> if (where.isEmpty()) null else l.t("conn.notfound_to", "where" to where)
            "timeout" -> f?.let { l.t("conn.timeout_to", "host" to it.host) }
            "noroute" -> f?.let { l.t("conn.noroute_to", "host" to it.host) }
            "secondary" -> f?.let { l.t("conn.secondary_from", "host" to it.host) }
            "unreachable" -> {
                val name = where.ifEmpty {
                    if (full == null && lib.name.isEmpty()) ""
                    else library(lib.id, lib.name.ifEmpty { full?.name ?: "" }, full?.source, l)
                }
                if (name.isEmpty()) null else l.t("conn.unreachable_to", "where" to name)
            }
            else -> null
        } ?: connection(lib.status, l)
    }

    /** The status line: what is wrong with each library in the worst state. */
    fun status(status: Status?, l: L10n, known: List<Library> = emptyList()): String {
        if (status == null) return ""
        if (!isProblem(status.status)) return connection(status.status, l)
        return status.libraries.filter { it.status == status.status }.map { problem(it, l, known) }
            .filter { it.isNotEmpty() }.distinct().joinToString("; ").ifEmpty { connection(status.status, l) }
    }

    fun scanProgress(p: JSONObject?, l: L10n): String {
        var text = l.t("scan.listing")
        if (p == null) return text
        if (p.getInt("seen") > 0) {
            text = l.t("scan.progress", "files" to l.t("scan.files", "n" to p.getInt("seen")))
            if (p.getInt("failed") > 0) text = l.t("scan.unreadable", "text" to text, "n" to p.getInt("failed"))
        }
        val library = p.child("library")?.let(::LibraryRef) ?: return text
        if (p.getInt("library_count") < 2) return text
        return l.t(
            "scan.library_progress", "library" to library(library.id, library.name, null, l),
            "index" to p.getInt("library_index"), "count" to p.getInt("library_count"), "text" to text,
        )
    }

    fun scanDone(d: JSONObject, l: L10n): String {
        if (d.getBoolean("cancelled")) return d.text("cancel_reason") ?: l.t("scan.cancelled")
        d.text("error")?.let { return l.t("scan.failed", "error" to it) }
        val parts = mutableListOf(
            l.t(
                "scan.done", "files" to l.t("scan.files", "n" to d.getInt("total")), "read" to d.getInt("read"),
                "failed" to d.getInt("failed"), "removed" to d.getInt("removed"),
            ),
        )
        if (d.getInt("skipped_dirs") > 0) parts += l.t("scan.skipped_dirs", "n" to d.getInt("skipped_dirs"))
        for (key in listOf("offline", "from_backup", "looks_empty")) {
            val names = d.optJSONArray(key).items(::LibraryRef).joinToString(", ") { library(it.id, it.name, null, l) }
            if (names.isNotEmpty()) parts += l.t("scan.$key", "names" to names)
        }
        return parts.joinToString(" ")
    }

    private fun reason(code: String?, l: L10n) =
        l.t("unreadable.reason_" + if (code in failCodes) code else "unknown")

    /** The line under an unreadable file: reason · failures · when [· skipped]. */
    fun unreadable(row: Unreadable, l: L10n): String {
        val time = row.at?.takeIf { it != 0L }?.let {
            DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT, Locale.forLanguageTag(l.lang))
                .format(Date(it * 1000))
        }
        return listOfNotNull(
            reason(row.code, l), l.t("unreadable.fails", "n" to row.failCount), time,
            if (row.excluded) l.t("unreadable.excluded") else null,
        ).joinToString(" · ")
    }

    /** "Copy all": a line per file, "url<TAB>reason (message)". */
    fun copyAll(rows: List<Unreadable>, l: L10n): String = rows.joinToString("\n") {
        "${it.url}\t${reason(it.code, l)}" + if (it.message.isNullOrEmpty()) "" else " (${it.message})"
    }

    /** "Unknown" in the app's language. */
    fun named(genres: List<Genre>, l: L10n): List<Genre> =
        genres.map { if (it.key == UNKNOWN_GENRE) it.copy(display = l.t("genres.unknown")) else it }

    /** The known genres, and those under "Unsupported genres": tags' own names, then Unknown. */
    fun sections(genres: List<Genre>): Pair<List<Genre>, List<Genre>> {
        val (known, rest) = genres.partition { it.key != UNKNOWN_GENRE && !it.key.startsWith(TAG_GENRE) }
        return known to rest.sortedBy { it.key == UNKNOWN_GENRE }
    }

    /** What `from` can be merged into: genres with tracks; while searching, the other known ones too. */
    fun mergeChoices(known: List<String>, genres: List<Genre>, from: Genre, query: String): List<String> {
        val wanted = fold(query)
        val present = sections(genres).first.map { it.display }
        val withTracks = present.filter { it != from.display && wanted in fold(it) }.sortedBy(::fold)
        if (wanted.isEmpty()) return withTracks
        return withTracks + (known - present.toSet()).filter { wanted in fold(it) }.sortedBy(::fold)
    }

    fun genres(selected: Set<String>, genres: List<Genre>, l: L10n): String = when (selected.size) {
        0 -> l.t("playlist.genres_all")
        1 -> genres.firstOrNull { it.key in selected }?.display ?: selected.first()
        else -> l.t("playlist.genres_n", "n" to selected.size)
    }
}
