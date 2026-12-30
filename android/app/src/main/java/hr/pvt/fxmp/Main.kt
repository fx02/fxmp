package hr.pvt.fxmp

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.view.WindowCompat
import hr.pvt.fxmp.core.AddPosition

enum class Screen(val key: String) {
    Player("tabs.player"), Genres("tabs.genres"), Playlist("tabs.playlist"), Artists("tabs.artists"),
    Visual("tabs.visual"), Unreadable("tabs.unreadable"), Settings("tabs.settings"), About("settings.about"),
}

private fun title(screen: Screen) =
    if (screen == Screen.Unreadable && Model.unreadableCount > 0) Model.t("tabs.unreadable_n", "n" to Model.unreadableCount)
    else Model.t(screen.key)

/** The server form to open, and whether to go to its password at once. */
class LibraryEdit(val library: Library?, val local: Boolean, val password: String? = null)

@Composable
fun Main(activity: MainActivity) {
    var screen by rememberSaveable { mutableStateOf(Screen.Player) }
    var edit by remember { mutableStateOf<LibraryEdit?>(null) }
    var full by remember { mutableStateOf(false) }
    val go = { to: Screen -> edit = null; screen = to }

    LaunchedEffect(Model.ready) {
        if (!Model.ready) return@LaunchedEffect
        // Nothing to play from yet: the settings are where to start.
        if (!Model.hasServer) go(Screen.Settings)
        if (Model.libraries.any { it.enabled && it.source is Source.Local }) activity.withMusicPermission { granted ->
            if (granted) Model.retry()
        }
    }
    BackHandler(screen != Screen.Player && !full) { go(Screen.Player) }
    BackHandler(edit != null) { edit = null }

    val player = playerColors()
    val night = androidx.compose.foundation.isSystemInDarkTheme()
    val lightBars = if (screen == Screen.Player) !player.dark else !night
    SideEffect {
        WindowCompat.getInsetsController(activity.window, activity.window.decorView).apply {
            isAppearanceLightStatusBars = lightBars
            isAppearanceLightNavigationBars = lightBars
        }
    }

    val editing = edit
    when {
        editing != null -> LibraryForm(activity, editing) { edit = null }
        screen == Screen.Player -> PlayerScreen(player, go)
        full -> VisualScreen(activity, true) { full = it }
        else -> Page(title(screen), go, onBack = { go(Screen.Player) }) {
            when (screen) {
                Screen.Genres -> GenresScreen()
                Screen.Playlist -> PlaylistScreen(activity)
                Screen.Artists -> ArtistsScreen()
                Screen.Visual -> VisualScreen(activity, false) { full = it }
                Screen.Unreadable -> UnreadableScreen()
                Screen.About -> AboutScreen()
                else -> SettingsScreen { edit = it }
            }
        }
    }
    Dialogs { lib ->
        val library = Model.libraries.firstOrNull { it.id == lib.id }
        if (library != null) {
            screen = Screen.Settings
            edit = LibraryEdit(library, false, lib.failed?.which ?: "primary")
        }
    }
}

/** A view with its title, the menu of the other views, and the player's bar at the foot. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Page(title: String, go: (Screen) -> Unit, onBack: () -> Unit, content: @Composable () -> Unit) {
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                navigationIcon = { IconAction(Icons.back, Model.t("tabs.player"), onClick = onBack) },
                actions = { ViewsMenu(go) },
            )
        },
        bottomBar = { PlayerBar { go(Screen.Player) } },
    ) { inner -> Box(Modifier.fillMaxSize().padding(inner).imePadding()) { content() } }
}

@Composable
private fun ViewsMenu(go: (Screen) -> Unit, tint: Color = LocalContentColor.current) {
    MenuButton(Icons.menu, Model.t("tabs.more"), tint) { close ->
        for (screen in Screen.entries) {
            DropdownMenuItem(text = { Text(title(screen)) }, onClick = { close(); go(screen) })
        }
    }
}

// --- parts the views share ---

@Composable
fun IconAction(
    icon: ImageVector, label: String, tint: Color = LocalContentColor.current, enabled: Boolean = true, onClick: () -> Unit,
) = IconButton(onClick, enabled = enabled) {
    Icon(icon, label, tint = if (enabled) tint else tint.copy(alpha = 0.38f))
}

@Composable
fun MenuButton(
    icon: ImageVector, label: String, tint: Color = LocalContentColor.current,
    items: @Composable ColumnScope.(close: () -> Unit) -> Unit,
) {
    var open by remember { mutableStateOf(false) }
    Box {
        IconAction(icon, label, tint) { open = true }
        DropdownMenu(open, { open = false }) { items { open = false } }
    }
}

@Composable
fun Item(text: String, enabled: Boolean = true, onClick: () -> Unit) =
    DropdownMenuItem(text = { Text(text) }, enabled = enabled, onClick = onClick)

/** Copy, look up, then with an id Play next and Add to end. */
@Composable
fun TrackItems(artist: String, title: String, year: Int?, id: Long?, close: () -> Unit) {
    var sites by remember { mutableStateOf(false) }
    if (sites) {
        for (service in Model.services) Item(service.name) { close(); Model.lookUp(service.id, artist, title) }
        return
    }
    Item(Model.t("menu.copy_song")) { close(); Model.copyTrack(artist, title, year) }
    DropdownMenuItem(
        text = { Text(Model.t("menu.lookup_on")) }, trailingIcon = { Icon(Icons.right, null) }, onClick = { sites = true },
    )
    if (artist.isNotBlank()) Item(Model.t("menu.lookup_artist")) { close(); Model.lookUp(null, artist, null) }
    if (id != null) {
        HorizontalDivider()
        Item(Model.t("menu.play_next")) { close(); Model.addTrack(id, AddPosition.NEXT) }
        Item(Model.t("menu.add_to_end")) { close(); Model.addTrack(id, AddPosition.END) }
    }
}

// --- the player ---

/** What the player says about the connection or the scan; null when there is nothing to say. */
private fun statusText(): String? = when {
    !Model.ready -> Model.t("conn.connecting")
    !Model.hasServer -> Model.t("conn.not_set_up")
    Model.problems.isNotEmpty() -> Texts.status(Model.status, Model.l10n, Model.libraries)
    Model.connecting -> Model.t("conn.connecting")
    else -> Texts.status(Model.status, Model.l10n, Model.libraries).ifEmpty { null }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun PlayerScreen(colors: SkinColors, go: (Screen) -> Unit) {
    val np = Model.nowPlaying
    Box(Modifier.fillMaxSize().background(colors.back).safeDrawingPadding()) {
        Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            val problem = Model.problems.isNotEmpty()
            Text(
                statusText() ?: "", color = colors.muted, style = MaterialTheme.typography.bodySmall,
                maxLines = 2, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite }
                    .clickable(enabled = problem) { Model.problemOpen = true }.padding(vertical = 8.dp),
            )
            if (problem) TextButton({ Model.retry() }) { Text(Model.t("conn.retry"), color = colors.seek) }
            ViewsMenu(go, colors.text)
        }
        Column(
            Modifier.align(Alignment.Center).padding(top = 56.dp).widthIn(max = 560.dp)
                .verticalScroll(rememberScrollState()).padding(horizontal = 24.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            NowPlayingText(np, colors)
            SeekSlider(np, colors)
            FlowRow(
                Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
                verticalArrangement = Arrangement.spacedBy(12.dp), itemVerticalAlignment = Alignment.CenterVertically,
            ) {
                PlayerButton(Icons.ban, Model.t("player.ban"), colors, 48.dp, np != null) { Model.ban() }
                PlayerButton(Icons.previous, Model.t("player.previous"), colors, 56.dp) { Model.previous() }
                PlayButton(colors, 72.dp)
                PlayerButton(Icons.next, Model.t("player.next"), colors, 56.dp) { Model.next() }
                NowPlayingMenu(np, colors)
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Icon(Icons.volume, null, tint = colors.muted, modifier = Modifier.size(20.dp))
                StyledSlider(
                    Model.volume, colors, Model.t("player.volume"), volume = true, onChange = { Model.changeVolume(it) },
                )
            }
        }
    }
}

@Composable
private fun NowPlayingText(np: NowPlaying?, colors: SkinColors) {
    var menu by remember { mutableStateOf(false) }
    Box {
        Column(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(colors.radius.dp)).background(colors.box)
                .combinedClickable(
                    enabled = np != null,
                    onClickLabel = if (Model.lookupOff) null else Model.t("player.lookup_hint", "service" to Model.lookupName),
                    onLongClickLabel = Model.t("tabs.more"),
                    onLongClick = { menu = true },
                ) { if (np != null && !Model.lookupOff) Model.lookUp(null, np.artist, np.title) }
                .padding(horizontal = if (colors.box.alpha > 0) 24.dp else 0.dp, vertical = if (colors.box.alpha > 0) 24.dp else 8.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(
                when {
                    np != null -> Texts.track(np.artist, np.title, np.year)
                    Model.connecting -> Model.t("conn.connecting")
                    else -> Model.t("tray.nothing_playing")
                },
                color = colors.boxText, fontSize = 24.sp, lineHeight = 31.sp, fontWeight = FontWeight.SemiBold,
                modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
            )
            if (np != null && np.genre.isNotEmpty()) Text(
                np.genre, color = colors.chipText, style = MaterialTheme.typography.labelLarge, maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.clip(CircleShape).background(colors.chip).padding(horizontal = 12.dp, vertical = 4.dp),
            )
        }
        if (np != null) DropdownMenu(menu, { menu = false }) { NowPlayingItems(np) { menu = false } }
    }
}

@Composable
private fun NowPlayingItems(np: NowPlaying, close: () -> Unit) {
    TrackItems(np.artist, np.title, np.year, null, close)
    HorizontalDivider()
    Item(Model.t("menu.ban")) { close(); Model.ban() }
}

@Composable
private fun NowPlayingMenu(np: NowPlaying?, colors: SkinColors) {
    var open by remember { mutableStateOf(false) }
    Box {
        PlayerButton(Icons.more, Model.t("tabs.more"), colors, 48.dp, np != null) { open = true }
        if (np != null) DropdownMenu(open, { open = false }) { NowPlayingItems(np) { open = false } }
    }
}

/** The position with its time. While a finger holds it, only the time follows. */
@Composable
private fun SeekSlider(np: NowPlaying?, colors: SkinColors) {
    var held by remember(np?.id) { mutableFloatStateOf(-1f) }
    var heldUntil by remember { mutableLongStateOf(Long.MAX_VALUE) }
    val position = Model.position
    val duration = position?.durationMs ?: np?.durationMs ?: 0
    // The core's next position after a jump takes a moment.
    LaunchedEffect(position, heldUntil) { if (System.currentTimeMillis() >= heldUntil) held = -1f }
    val shown = when {
        held >= 0 -> held
        duration > 0 -> ((position?.positionMs ?: 0).toFloat() / duration).coerceIn(0f, 1f)
        else -> 0f
    }
    val ms = if (held >= 0) (held * duration).toLong() else position?.positionMs ?: 0
    val time = if (np == null) "" else Texts.position(ms, duration)
    Column {
        StyledSlider(
            shown, colors, Model.t(if (duration > 0) "player.seek" else "player.no_length"), enabled = duration > 0, said = time,
            onChange = { held = it; heldUntil = Long.MAX_VALUE },
            onDone = {
                heldUntil = System.currentTimeMillis() + 800
                Model.seek((it * duration).toLong())
            },
        )
        Text(
            time, color = colors.muted, style = MaterialTheme.typography.bodyMedium.copy(fontFeatureSettings = "tnum"),
            modifier = Modifier.align(Alignment.End),
        )
    }
}

@Composable
private fun PlayerButton(
    icon: ImageVector, label: String, colors: SkinColors, size: Dp, enabled: Boolean = true, main: Boolean = false,
    onClick: () -> Unit,
) = Surface(
    onClick, enabled = enabled, color = if (main) colors.play else colors.button,
    shape = if (main && Look.skin == Skin.Light) CircleShape else RoundedCornerShape(colors.radius.dp),
    modifier = Modifier.size(size).semantics { contentDescription = label },
) {
    val tint = if (main) colors.playText else colors.buttonText
    Box(contentAlignment = Alignment.Center) {
        Icon(icon, null, Modifier.size(size * 0.42f), tint = if (enabled) tint else tint.copy(alpha = 0.38f))
    }
}

@Composable
private fun PlayButton(colors: SkinColors, size: Dp) {
    val playing = Model.nowPlaying?.paused == false
    if (Model.connecting) Box(Modifier.size(size), Alignment.Center) { CircularProgressIndicator(color = colors.seek) }
    else PlayerButton(
        if (playing) Icons.pause else Icons.play, Model.t(if (playing) "player.pause" else "player.resume"), colors, size,
        main = true,
    ) { Model.toggle() }
}

/** The player in one row, under every other view. */
@Composable
private fun PlayerBar(open: () -> Unit) {
    val np = Model.nowPlaying
    Surface(color = MaterialTheme.colorScheme.surfaceContainer) {
        Row(
            Modifier.fillMaxWidth().navigationBarsPadding().heightIn(min = 60.dp)
                .clickable(onClickLabel = Model.t("tabs.player"), onClick = open).padding(start = 16.dp, end = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                if (np != null) Texts.track(np.artist, np.title, np.year)
                else if (Model.connecting) Model.t("conn.connecting") else Model.t("tray.nothing_playing"),
                maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium,
                modifier = Modifier.weight(1f).padding(vertical = 8.dp),
            )
            Spacer(Modifier.size(8.dp))
            val playing = np?.paused == false
            IconAction(
                if (playing) Icons.pause else Icons.play, Model.t(if (playing) "player.pause" else "player.resume"),
            ) { Model.toggle() }
            IconAction(Icons.next, Model.t("player.next")) { Model.next() }
        }
    }
}

// --- dialogs ---

@Composable
private fun Dialogs(changePassword: (LibraryStatus) -> Unit) {
    Model.question?.let { question ->
        AlertDialog(
            onDismissRequest = { Model.question = null },
            title = { Text(question.title) },
            text = { Text(question.text, Modifier.verticalScroll(rememberScrollState())) },
            confirmButton = {
                TextButton({ Model.question = null; question.action() }) { Text(question.button) }
            },
            dismissButton = { TextButton({ Model.question = null }) { Text(Model.t("common.cancel")) } },
        )
    }
    val problems = Model.problems
    if (Model.problemOpen && problems.isNotEmpty()) {
        val close = { Model.problemOpen = false }
        val auth = problems.firstOrNull { it.status == "auth" }
        AlertDialog(
            onDismissRequest = close,
            title = { Text(Model.t("conn.problem_title")) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (lib in problems) {
                        val text = Texts.problem(lib, Model.l10n, Model.libraries)
                        val library = Model.libraries.firstOrNull { it.id == lib.id }
                        val name = Texts.library(lib.id, library?.name ?: lib.name, library?.source, Model.l10n)
                        Text(if (problems.size > 1) "$name: $text" else text)
                    }
                }
            },
            confirmButton = {
                if (auth != null) TextButton({ close(); changePassword(auth) }) { Text(Model.t("conn.change_password")) }
                TextButton({ close(); Model.retry() }) { Text(Model.t("conn.retry")) }
            },
            dismissButton = { TextButton(close) { Text(Model.t("conn.close")) } },
        )
    }
    Model.errorText?.let { text ->
        AlertDialog(
            onDismissRequest = { Model.errorText = null },
            text = { Text(text, Modifier.verticalScroll(rememberScrollState())) },
            confirmButton = { TextButton({ Model.errorText = null }) { Text(Model.t("conn.close")) } },
        )
    }
}
