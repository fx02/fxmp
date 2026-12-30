package hr.pvt.fxmp

import org.json.JSONArray
import org.json.JSONObject

// The core's JSON payloads: only the fields the app shows (apple/macos Models.swift).

const val MAIN_LIBRARY = 1L
const val UNKNOWN_GENRE = "_none"
const val TAG_GENRE = "_tag:"

/** `null` for a missing key and for the JSON null (`optString` answers "null"). */
fun JSONObject.text(key: String): String? = if (isNull(key)) null else getString(key)
fun JSONObject.int(key: String): Int? = if (isNull(key)) null else getInt(key)
fun JSONObject.long(key: String): Long? = if (isNull(key)) null else getLong(key)
fun JSONObject.child(key: String): JSONObject? = if (isNull(key)) null else getJSONObject(key)

fun <T> JSONArray?.items(read: (JSONObject) -> T): List<T> =
    if (this == null) emptyList() else (0 until length()).map { read(getJSONObject(it)) }

fun JSONArray?.texts(): List<String> = if (this == null) emptyList() else (0 until length()).map { getString(it) }

/** A payload that may be the JSON null. */
fun optionalObject(json: String): JSONObject? = if (json.trim() == "null") null else JSONObject(json)

/** A JSON string literal ("\"ok\""). */
fun jsonText(json: String): String = JSONArray("[$json]").optString(0)

data class NowPlaying(
    val id: Long,
    val artist: String,
    val title: String,
    val year: Int?,
    val genre: String,
    val paused: Boolean,
    val durationMs: Long?,
) {
    constructor(o: JSONObject) : this(
        o.getLong("id"), o.getString("artist"), o.getString("title"), o.int("year"),
        o.getString("genre_display"), o.getBoolean("paused"), o.long("duration_ms"),
    )
}

data class Position(val id: Long, val positionMs: Long, val durationMs: Long?) {
    constructor(o: JSONObject) : this(o.getLong("id"), o.getLong("position_ms"), o.long("duration_ms"))
}

data class FailedServer(
    val which: String,
    val host: String,
    val share: String,
    val root: String,
    val username: String,
) {
    constructor(o: JSONObject) : this(
        o.getString("which"), o.getString("host"), o.getString("share"), o.getString("root"), o.getString("username"),
    )
}

data class LibraryStatus(val id: Long, val name: String, val status: String, val failed: FailedServer?) {
    constructor(o: JSONObject) : this(
        o.getLong("id"), o.getString("name"), o.getString("status"), o.child("failed")?.let(::FailedServer),
    )
}

data class Status(val status: String, val libraries: List<LibraryStatus>) {
    constructor(o: JSONObject) : this(o.getString("status"), o.optJSONArray("libraries").items(::LibraryStatus))
}

data class Genre(val key: String, val display: String, val count: Int) {
    constructor(o: JSONObject) : this(o.getString("key"), o.getString("display"), o.getInt("count"))
}

data class LibraryRef(val id: Long, val name: String) {
    constructor(o: JSONObject) : this(o.getLong("id"), o.getString("name"))
}

/** A track of the artist list, a search or an album. */
data class Track(
    val id: Long,
    val number: Int?,
    val artist: String,
    val title: String,
    val year: Int?,
    val durationMs: Long?,
) {
    constructor(o: JSONObject) : this(
        o.getLong("id"), o.int("track_no"), o.getString("artist"), o.getString("title"), o.int("year"),
        o.long("duration_ms"),
    )
}

data class Album(val name: String, val year: Int?) {
    constructor(o: JSONObject) : this(o.getString("name"), o.int("year"))
}

data class PlaylistRow(
    val index: Int,
    val id: Long,
    val artist: String,
    val title: String,
    val year: Int?,
    val durationMs: Long?,
    val state: String,
) {
    constructor(o: JSONObject) : this(
        o.getInt("index"), o.getLong("id"), o.getString("artist"), o.getString("title"), o.int("year"),
        o.long("duration_ms"), o.getString("state"),
    )
}

data class Facets(val genres: List<Genre>, val years: List<Int>, val unknownYear: Int) {
    constructor(o: JSONObject) : this(
        o.optJSONArray("genres").items(::Genre), o.optJSONArray("years").items { it.getInt("year") },
        o.getInt("unknown_year"),
    )
}

data class Unreadable(
    val id: Long,
    val path: String,
    val url: String,
    val code: String?,
    val message: String?,
    val failCount: Int,
    val at: Long?,
    val excluded: Boolean,
) {
    constructor(o: JSONObject) : this(
        o.getLong("id"), o.getString("path"), o.getString("url"), o.text("code"), o.text("message"),
        o.getInt("fail_count"), o.long("at"), o.getBoolean("excluded"),
    )
}

data class Banned(val id: Long, val artist: String, val title: String, val year: Int?, val path: String) {
    constructor(o: JSONObject) : this(
        o.getLong("id"), o.getString("artist"), o.getString("title"), o.int("year"), o.getString("rel_path"),
    )
}

data class Merge(val fromKey: String, val from: String, val into: String) {
    constructor(o: JSONObject) : this(o.getString("from_key"), o.getString("from"), o.getString("into"))
}

data class Service(val id: String, val name: String) {
    constructor(o: JSONObject) : this(o.getString("id"), o.getString("name"))
}

data class Server(
    val host: String = "",
    val share: String = "",
    val root: String = "",
    val username: String = "",
    val domain: String = "",
    val enabled: Boolean = true,
) {
    constructor(o: JSONObject) : this(
        o.optString("host"), o.optString("share"), o.optString("root"), o.optString("username"),
        o.text("domain") ?: "", o.optBoolean("enabled", true),
    )

    /** As typed, without the spaces a phone's keyboard leaves behind. */
    fun json(): JSONObject = JSONObject()
        .put("host", host.trim()).put("share", share.trim()).put("root", root.trim())
        .put("username", username.trim()).put("domain", domain.trim().ifEmpty { null } ?: JSONObject.NULL)
        .put("enabled", enabled)
}

sealed interface Source {
    data class Smb(val primary: Server, val secondary: Server?) : Source
    data class Local(val path: String) : Source

    fun json(): JSONObject = when (this) {
        is Smb -> JSONObject().put("type", "smb").put("primary", primary.json())
            .put("secondary", secondary?.json() ?: JSONObject.NULL)
        is Local -> JSONObject().put("type", "local").put("path", path)
    }

    companion object {
        fun of(o: JSONObject): Source =
            if (o.getString("type") == "local") Local(o.getString("path"))
            else Smb(Server(o.getJSONObject("primary")), o.child("secondary")?.let(::Server))
    }
}

data class Library(
    val id: Long,
    val name: String,
    val enabled: Boolean,
    val source: Source,
    val location: String = "",
    val tracks: Int = 0,
) {
    constructor(o: JSONObject) : this(
        o.getLong("id"), o.getString("name"), o.getBoolean("enabled"), Source.of(o.getJSONObject("source")),
        o.getString("location"), o.getInt("tracks"),
    )

    /** What the core saves. */
    fun json(): JSONObject =
        JSONObject().put("id", id).put("name", name).put("enabled", enabled).put("source", source.json())
}

/** The settings a phone has. */
data class Settings(
    val volume: Float,
    val crossfade: Boolean,
    val crossfadeSecs: Int,
    val normalize: Boolean,
    val resume: Boolean,
    val lookup: String,
) {
    constructor(o: JSONObject) : this(
        o.getDouble("volume").toFloat(), o.getBoolean("crossfade_enabled"), o.getInt("crossfade_secs"),
        o.getBoolean("normalize"), o.getBoolean("resume_autoplay"), o.optString("lookup_service"),
    )
}

/** What the playlist's filter asks for (the core's `QueueFilter`); null when nothing is set. */
fun queueFilter(text: String, genres: Set<String>, from: Int?, to: Int?, unknownYear: Boolean): String? {
    val filter = JSONObject()
    if (text.isNotBlank()) filter.put("text", text.trim())
    if (genres.isNotEmpty()) filter.put("genres", JSONArray(genres))
    if (from != null || to != null) {
        // Open on one side: from 0 or to 9999.
        val low = from ?: 0
        val high = to ?: 9999
        filter.put("years", JSONArray(listOf(minOf(low, high), maxOf(low, high))))
    }
    if (unknownYear) filter.put("unknown_year", true)
    return if (filter.length() == 0) null else filter.toString()
}
