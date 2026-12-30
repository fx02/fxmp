package hr.pvt.fxmp

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import hr.pvt.fxmp.core.AddPosition
import java.time.LocalDate
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject

@Composable
fun SearchField(text: String, label: String, modifier: Modifier = Modifier, onChange: (String) -> Unit) = OutlinedTextField(
    text, onChange, modifier.fillMaxWidth(), singleLine = true, placeholder = { Text(label, maxLines = 1, overflow = TextOverflow.Ellipsis) },
    leadingIcon = { Icon(Icons.search, null) },
    trailingIcon = if (text.isEmpty()) null else ({ IconAction(Icons.close, Model.t("common.cancel")) { onChange("") } }),
)

@Composable
fun Note(text: String, modifier: Modifier = Modifier) =
    Text(text, modifier, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)

@Composable
fun Heading(text: String, modifier: Modifier = Modifier) = Text(
    text, modifier.fillMaxWidth().semantics { heading() }.padding(horizontal = 16.dp, vertical = 8.dp),
    color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.titleSmall,
)

/** A row of buttons that scrolls sideways on a narrow phone. */
@Composable
fun Buttons(content: @Composable RowScope.() -> Unit) = Row(
    Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp),
    horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically, content = content,
)

/** A line of a list: its text, something at the end, a tap and a menu on a long press. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun ListRow(
    text: String, modifier: Modifier = Modifier, detail: String = "", bold: Boolean = false, dim: Boolean = false,
    start: Int = 16, lead: @Composable () -> Unit = {}, trail: @Composable () -> Unit = {},
    menu: (@Composable (close: () -> Unit) -> Unit)? = null, clickLabel: String? = null, onClick: () -> Unit = {},
) {
    var open by remember { mutableStateOf(false) }
    Row(
        modifier.fillMaxWidth().heightIn(min = 52.dp)
            .combinedClickable(onClickLabel = clickLabel, onLongClick = if (menu != null) ({ open = true }) else null, onClick = onClick)
            .padding(start = start.dp, end = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        lead()
        Text(
            text, Modifier.weight(1f).padding(vertical = 8.dp), maxLines = 3, overflow = TextOverflow.Ellipsis,
            fontWeight = if (bold) FontWeight.Bold else null,
            color = if (dim) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface,
        )
        if (detail.isNotEmpty()) Note(detail, Modifier.padding(horizontal = 8.dp))
        trail()
        if (menu != null) Box {
            IconAction(Icons.more, Model.t("tabs.more"), MaterialTheme.colorScheme.onSurfaceVariant) { open = true }
            DropdownMenu(open, { open = false }) { menu { open = false } }
        }
    }
}

// --- genres ---

@Composable
fun GenresScreen() {
    var genres by remember { mutableStateOf<List<Genre>?>(null) }
    var query by rememberSaveable { mutableStateOf("") }
    var selected by remember { mutableStateOf(emptySet<String>()) }
    var merging by remember { mutableStateOf<Genre?>(null) }
    LaunchedEffect(Model.genresRevision, Model.l10n, Model.ready) {
        // Comes in bursts while a scan runs.
        if (genres != null) delay(300)
        Model.run({ it.genres() }) { json ->
            val read = Texts.named(JSONArray(json).items(::Genre), Model.l10n)
            genres = read
            selected = selected intersect read.map { it.key }.toSet()
        }
    }
    val all = genres.orEmpty()
    val wanted = fold(query)
    val (known, rest) = Texts.sections(all.filter { wanted in fold(it.display) })

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        SearchField(query, Model.t("genres.filter"), Modifier.padding(horizontal = 16.dp)) { query = it }
        Buttons {
            if (selected.isEmpty()) {
                FilledTonalButton({ Model.playGenres(emptyList()) }, enabled = all.isNotEmpty()) { Text(Model.t("genres.all")) }
                OutlinedButton({ Model.toggleScan() }) {
                    Text(Model.t(if (Model.scanning) "common.cancel" else "settings.refresh"))
                }
            } else {
                FilledTonalButton({ Model.playGenres(selected) }) { Text(Model.t("genres.play_selected_n", "n" to selected.size)) }
                OutlinedButton({ Model.addGenres(selected) }) { Text(Model.t("genres.add_selected_n", "n" to selected.size)) }
                TextButton({ selected = emptySet() }) { Text(Model.t("common.cancel")) }
            }
        }
        if (Model.scanText.isNotEmpty()) Note(Model.scanText, Modifier.padding(horizontal = 16.dp))
        val empty = when {
            genres == null -> ""
            all.isNotEmpty() -> if (known.isEmpty() && rest.isEmpty()) "genres.no_match" else ""
            Model.scanning -> "genres.empty_scanning"
            Model.hasServer -> "genres.empty_configured"
            else -> "genres.empty_unconfigured"
        }
        if (empty.isNotEmpty()) Note(Model.t(empty), Modifier.padding(horizontal = 16.dp))
        val row = @Composable { genre: Genre ->
            ListRow(
                genre.display, detail = L10n.count(genre.count.toLong()), start = 4,
                lead = {
                    Checkbox(genre.key in selected, { selected = if (it) selected + genre.key else selected - genre.key })
                },
                clickLabel = Model.t("genres.play", "name" to genre.display),
                menu = { close ->
                    Item(Model.t("genres.add_to_playlist")) { close(); Model.addGenres(listOf(genre.key)) }
                    // "Unknown" cannot be merged.
                    if (genre.key != UNKNOWN_GENRE) Item(Model.t("genres.merge_into")) { close(); merging = genre }
                },
            ) { Model.playGenres(listOf(genre.key)) }
        }
        LazyColumn(Modifier.weight(1f)) {
            items(known, { it.key }) { row(it) }
            if (known.isNotEmpty() && rest.isNotEmpty()) item { Heading(Model.t("genres.unsupported")) }
            items(rest, { it.key }) { row(it) }
        }
    }
    merging?.let { from -> MergeDialog(from, all) { merging = null } }
}

@Composable
private fun MergeDialog(from: Genre, genres: List<Genre>, close: () -> Unit) {
    var known by remember { mutableStateOf(emptyList<String>()) }
    var query by remember { mutableStateOf("") }
    var into by remember { mutableStateOf("") }
    LaunchedEffect(Unit) { Model.run({ it.knownGenres() }) { known = it } }
    val choices = Texts.mergeChoices(known, genres, from, query)
    AlertDialog(
        onDismissRequest = close,
        title = { Text(Model.t("merge.title", "name" to from.display)) },
        text = {
            Column {
                SearchField(query, Model.t("genres.filter")) { query = it; into = "" }
                LazyColumn(Modifier.heightIn(max = 280.dp)) {
                    items(choices, { it }) { name ->
                        ListRow(name, start = 0, lead = { RadioButton(name == into, null, Modifier.padding(12.dp)) }) { into = name }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(enabled = into.isNotEmpty(), onClick = {
                close()
                Model.run({ it.mergeGenre(from.key, into) }) {
                    Model.toast(Model.t("merge.done", "from" to from.display, "into" to into))
                }
            }) { Text(Model.t("merge.button")) }
        },
        dismissButton = { TextButton(close) { Text(Model.t("common.cancel")) } },
    )
}

// --- artists and songs ---

@Composable
fun ArtistsScreen() {
    var artists by remember { mutableStateOf<List<String>?>(null) }
    var query by rememberSaveable { mutableStateOf("") }
    var songs by remember { mutableStateOf(emptyList<Track>()) }
    var songTotal by remember { mutableIntStateOf(0) }
    var open by rememberSaveable { mutableStateOf<String?>(null) }
    LaunchedEffect(Model.libraryRevision, Model.ready) {
        Model.run({ it.artists() }) { artists = JSONArray(it).texts() }
    }
    LaunchedEffect(query, Model.libraryRevision) {
        val text = query.trim()
        if (text.length < 2) {
            songs = emptyList()
            return@LaunchedEffect
        }
        delay(250)
        Model.run({ it.searchSongs(text) }) { json ->
            // An answer to what is no longer asked.
            if (query.trim() != text) return@run
            val o = JSONObject(json)
            songs = o.getJSONArray("songs").items(::Track)
            songTotal = o.getInt("total")
        }
    }
    val all = artists.orEmpty()
    val shown = remember(all, query) { fold(query).let { wanted -> if (wanted.isEmpty()) all else all.filter { wanted in fold(it) } } }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        SearchField(query, Model.t("artists.search"), Modifier.padding(horizontal = 16.dp)) { query = it }
        if (artists != null && shown.isEmpty() && songs.isEmpty()) {
            Note(Model.t(if (all.isEmpty()) "artists.none" else "artists.no_match"), Modifier.padding(horizontal = 16.dp))
        }
        LazyColumn(Modifier.weight(1f)) {
            for (name in shown) {
                // The open artist's albums are part of its row's item.
                item(key = "a$name", contentType = "artist") {
                    Column {
                        ListRow(
                            name.ifEmpty { Model.t("artists.unknown") }, bold = open == name,
                            trail = { Icon(if (open == name) Icons.up else Icons.down, null, Modifier.padding(end = 12.dp)) },
                        ) { open = if (open == name) null else name }
                        if (open == name) Albums(name)
                    }
                }
            }
            if (songs.isNotEmpty()) item {
                Heading(
                    if (songTotal > songs.size) Model.t("artists.songs_truncated", "shown" to songs.size, "total" to songTotal)
                    else Model.t("artists.songs"),
                )
            }
            items(songs, { "s${it.id}" }, { "song" }) { SongRow(it, Texts.track(it.artist, it.title, it.year), 16) }
        }
    }
}

@Composable
private fun SongRow(song: Track, label: String, start: Int) = ListRow(
    label, detail = song.durationMs?.let { Texts.time(it) } ?: "", start = start, clickLabel = Model.t("menu.play_track"),
    menu = { close -> TrackItems(song.artist, song.title, song.year, song.id, close) },
) { Model.playTrack(song.id) }

@Composable
private fun Albums(artist: String) {
    var albums by remember { mutableStateOf<List<Album>?>(null) }
    val tracks = remember { mutableStateMapOf<String, List<Track>>() }
    LaunchedEffect(Model.libraryRevision) {
        tracks.clear()
        Model.run({ it.albums(artist) }) { albums = JSONArray(it).items(::Album) }
    }
    if (albums?.isEmpty() == true) Note(Model.t("albums.none"), Modifier.padding(start = 32.dp, bottom = 8.dp))
    for (album in albums.orEmpty()) {
        val open = tracks[album.name]
        ListRow(
            Texts.album(album, Model.l10n), start = 32, clickLabel = Model.t("albums.tracks"),
            trail = { IconAction(Icons.play, Model.t("albums.play")) { Model.playAlbum(artist, album.name) } },
            menu = { close ->
                Item(Model.t("menu.play_next")) { close(); Model.addAlbum(artist, album.name, AddPosition.NEXT) }
                Item(Model.t("menu.add_to_end")) { close(); Model.addAlbum(artist, album.name, AddPosition.END) }
            },
        ) {
            if (open != null) tracks.remove(album.name)
            else Model.run({ it.albumTracks(artist, album.name) }) { tracks[album.name] = JSONArray(it).items(::Track) }
        }
        for (track in open.orEmpty()) SongRow(track, Texts.albumTrack(track, artist), 48)
    }
}

// --- the playlist ---

private const val PAGE = 100

@Composable
fun PlaylistScreen(activity: MainActivity) {
    var title by remember { mutableStateOf("") }
    var count by remember { mutableIntStateOf(0) }
    var total by remember { mutableIntStateOf(-1) }
    var current by remember { mutableStateOf<Int?>(null) }
    val rows = remember { mutableStateMapOf<Int, PlaylistRow>() }
    var facets by remember { mutableStateOf<Facets?>(null) }
    var filtering by rememberSaveable { mutableStateOf(false) }
    var text by rememberSaveable { mutableStateOf("") }
    var genres by remember { mutableStateOf(emptySet<String>()) }
    var from by remember { mutableStateOf<Int?>(null) }
    var to by remember { mutableStateOf<Int?>(null) }
    var unknownYear by remember { mutableStateOf(false) }
    var exporting by remember { mutableStateOf<JSONObject?>(null) }
    val list = rememberLazyListState()
    val scope = rememberCoroutineScope()
    val filter = queueFilter(text, genres, from, to, unknownYear)

    fun load(offset: Int, fresh: Boolean) = Model.run({ it.playlist(offset.toULong(), PAGE.toULong(), filter) }) { json ->
        val page = JSONObject(json)
        if (fresh) rows.clear()
        title = page.getString("title")
        count = page.getInt("count")
        total = page.getInt("total")
        current = page.int("current_index")
        // Rows of a filter that changed meanwhile are thrown away by its own fresh load.
        page.getJSONArray("rows").items(::PlaylistRow).forEachIndexed { i, row -> rows[page.getInt("offset") + i] = row }
    }
    LaunchedEffect(Model.playlistRevision, filter, Model.ready) {
        if (total >= 0) delay(150)
        load(list.firstVisibleItemIndex / PAGE * PAGE, fresh = true)
    }
    LaunchedEffect(Model.playlistRevision, filtering) {
        if (filtering) Model.run({ it.playlistFacets() }) { json ->
            facets = Facets(JSONObject(json)).let { it.copy(genres = Texts.named(it.genres, Model.l10n)) }
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(
            listOf(
                title,
                if (filter != null && total >= 0) Model.t("playlist.count_filtered", "shown" to total, "n" to count)
                else Model.t("playlist.count", "n" to count),
            ).filter { it.isNotEmpty() }.joinToString(" · "),
            Modifier.padding(horizontal = 16.dp), style = MaterialTheme.typography.titleSmall,
        )
        Row(Modifier.padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            SearchField(text, Model.t("playlist.filter"), Modifier.weight(1f)) { text = it }
            IconAction(if (filtering) Icons.up else Icons.down, Model.t("playlist.genres_all")) { filtering = !filtering }
            IconAction(Icons.locate, Model.t("playlist.show_current"), enabled = current != null) {
                text = ""; genres = emptySet(); from = null; to = null; unknownYear = false
                scope.launch { current?.let { list.scrollToItem(maxOf(0, it - 2)) } }
            }
            MenuButton(Icons.more, Model.t("tabs.more")) { close ->
                Item(Model.t("playlist.randomize"), enabled = count > 1) { close(); Model.run({ it.playlistRandomize() }) }
                Item(Model.t("playlist.export"), enabled = total > 0) {
                    close()
                    Model.run({ it.playlistExportHint() }) { exporting = JSONObject(it) }
                }
                Item(Model.t("playlist.new")) {
                    close()
                    Model.ask(Model.t("playlist.new_title"), Model.t("playlist.new_text"), Model.t("playlist.new_button")) {
                        Model.run({ it.playlistNew() })
                    }
                }
            }
        }
        if (filtering) facets?.let { known ->
            Buttons {
                Choices(Texts.genres(genres, known.genres, Model.l10n)) { _ ->
                    for (genre in known.genres) DropdownMenuItem(
                        text = { Text("${genre.display} (${L10n.count(genre.count.toLong())})") },
                        leadingIcon = { Checkbox(genre.key in genres, null) },
                        onClick = { genres = if (genre.key in genres) genres - genre.key else genres + genre.key },
                    )
                }
                YearChoice(Model.t("playlist.year_from"), from, known.years) { from = it }
                YearChoice(Model.t("playlist.year_to"), to, known.years) { to = it }
                if (known.unknownYear > 0) Row(
                    Modifier.clickable { unknownYear = !unknownYear }, verticalAlignment = Alignment.CenterVertically,
                ) {
                    Checkbox(unknownYear, null, Modifier.padding(8.dp))
                    Text(Model.t("playlist.unknown_year"))
                }
            }
        }
        if (filter != null && total > 0) Buttons {
            FilledTonalButton({ Model.run({ it.playlistPlayFiltered(filter) }) }) { Text(Model.t("playlist.play_filtered")) }
        }
        if (total == 0) Note(
            Model.t(if (count == 0) "playlist.empty" else "playlist.no_match"), Modifier.padding(horizontal = 16.dp),
        )
        LazyColumn(Modifier.weight(1f).fillMaxSize(), list) {
            items(maxOf(0, total)) { at ->
                val row = rows[at]
                if (row == null) {
                    // One request for a page: by its first missing row on the screen.
                    val page = at / PAGE * PAGE
                    if (at == page || at == list.firstVisibleItemIndex || rows.containsKey(at - 1)) {
                        LaunchedEffect(page, filter) { load(page, fresh = false) }
                    }
                    ListRow("…", dim = true)
                } else ListRow(
                    "${row.index + 1}. ${Texts.track(row.artist, row.title, row.year)}",
                    detail = row.durationMs?.let { Texts.time(it) } ?: "",
                    bold = row.state == "current", dim = row.state == "played", clickLabel = Model.t("menu.play_track"),
                    menu = { close ->
                        TrackItems(row.artist, row.title, row.year, row.id, close)
                        fun move(to: Int) {
                            close()
                            Model.run({ it.playlistMove(row.index.toULong(), to.toULong(), row.id) })
                        }
                        if (filter == null) {
                            Item(Model.t("playlist.move_up"), row.index > 0) { move(row.index - 1) }
                            Item(Model.t("playlist.move_down"), row.index < count - 1) { move(row.index + 1) }
                        }
                        Item(Model.t("playlist.remove")) {
                            close()
                            Model.run({ it.playlistRemove(row.index.toULong(), row.id) })
                        }
                    },
                ) { Model.run({ it.playlistJump(row.index.toULong(), row.id) }) }
            }
        }
    }
    exporting?.let { hint -> ExportDialog(activity, hint, filter, total) { exporting = null } }
}

@Composable
private fun ExportDialog(activity: MainActivity, hint: JSONObject, filter: String?, total: Int, close: () -> Unit) {
    var filtered by remember { mutableStateOf(filter != null) }
    AlertDialog(
        onDismissRequest = close,
        title = { Text(Model.t("playlist.export_title")) },
        text = {
            Column {
                Text(Model.t("playlist.export_text", "folder" to hint.getString("music_folder")))
                if (filter != null) Row(
                    Modifier.clickable { filtered = !filtered }.padding(vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Checkbox(filtered, null, Modifier.padding(end = 8.dp))
                    Text(Model.t("playlist.export_only_filtered", "n" to total))
                }
            }
        },
        confirmButton = {
            TextButton({
                close()
                val stem = hint.getString("file_stem").ifEmpty { "Playlist" }
                activity.exportPlaylist("$stem ${LocalDate.now()}.m3u8", if (filtered) filter else null)
            }) { Text(Model.t("playlist.export_save")) }
        },
        dismissButton = { TextButton(close) { Text(Model.t("common.cancel")) } },
    )
}

/** A button that shows the choice and opens the others. */
@Composable
fun Choices(shown: String, items: @Composable (close: () -> Unit) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        OutlinedButton({ open = true }) {
            Text(shown, maxLines = 1)
            Icon(Icons.down, null, Modifier.padding(start = 4.dp))
        }
        DropdownMenu(open, { open = false }, Modifier.heightIn(max = 420.dp)) { items { open = false } }
    }
}

@Composable
private fun YearChoice(label: String, year: Int?, years: List<Int>, choose: (Int?) -> Unit) =
    Choices(if (year == null) label else "$label: $year") { close ->
        Item("—") { close(); choose(null) }
        for (each in years) Item(each.toString()) { close(); choose(each) }
    }

// --- unreadable files ---

@Composable
fun UnreadableScreen() {
    var files by remember { mutableStateOf<List<Unreadable>?>(null) }
    LaunchedEffect(Model.unreadableRevision, Model.ready) {
        Model.run({ it.unreadable() }) { files = JSONArray(it).items(::Unreadable) }
    }
    val rows = files.orEmpty()
    fun retry(id: Long?) = Model.run({ it.retryUnreadable(id) })
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Note(Model.t("unreadable.hint"), Modifier.padding(horizontal = 16.dp))
        if (rows.isNotEmpty()) Buttons {
            OutlinedButton({ retry(null) }) { Text(Model.t("unreadable.retry_all")) }
            OutlinedButton({ Model.copy(Texts.copyAll(rows, Model.l10n), Model.t("unreadable.copied")) }) {
                Text(Model.t("unreadable.copy_all"))
            }
        } else if (files != null) Note(Model.t("unreadable.empty"), Modifier.padding(horizontal = 16.dp))
        LazyColumn(Modifier.weight(1f)) {
            items(rows, { it.id }) { row ->
                Row(Modifier.padding(start = 16.dp, end = 4.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(row.path)
                        Note(Texts.unreadable(row, Model.l10n))
                    }
                    MenuButton(Icons.more, Model.t("tabs.more")) { close ->
                        Item(Model.t("unreadable.retry")) { close(); retry(row.id) }
                        Item(Model.t("unreadable.copy")) { close(); Model.copy(row.url, Model.t("unreadable.copied")) }
                    }
                }
            }
        }
    }
}
