package hr.pvt.fxmp

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

@Composable
private fun SwitchRow(text: String, on: Boolean, change: (Boolean) -> Unit) = Row(
    Modifier.fillMaxWidth().toggleable(on, role = Role.Switch, onValueChange = change).heightIn(min = 52.dp)
        .padding(horizontal = 16.dp),
    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp),
) {
    Text(text, Modifier.weight(1f))
    Switch(on, null)
}

@Composable
private fun <T> ChoiceRow(text: String, shown: String, choices: List<Pair<String, T>>, choose: (T) -> Unit) = Row(
    Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = 16.dp),
    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp),
) {
    Text(text, Modifier.weight(1f))
    Choices(shown) { close -> for ((name, value) in choices) Item(name) { close(); choose(value) } }
}

@Composable
fun SettingsScreen(edit: (LibraryEdit) -> Unit) {
    val settings = Model.settings ?: return
    var banned by remember { mutableStateOf(emptyList<Banned>()) }
    var merges by remember { mutableStateOf(emptyList<Merge>()) }
    var resetting by remember { mutableStateOf(false) }
    LaunchedEffect(Model.genresRevision, Model.libraryRevision) {
        delay(200)
        Model.run({ it.banned() }) { banned = JSONArray(it).items(::Banned) }
        Model.run({ it.merges() }) { merges = JSONArray(it).items(::Merge) }
    }
    LazyColumn(Modifier.fillMaxSize()) {
        item { Heading(Model.t("libraries.title")) }
        items(Model.libraries, { "l${it.id}" }) { LibraryRow(it, edit) }
        item {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Buttons {
                    OutlinedButton({ edit(LibraryEdit(null, false)) }) { Text(Model.t("libraries.add_smb")) }
                    OutlinedButton({ edit(LibraryEdit(null, true)) }) { Text(Model.t("libraries.add_local")) }
                }
                Buttons {
                    OutlinedButton({ Model.toggleScan() }) {
                        Text(Model.t(if (Model.scanning) "common.cancel" else "settings.refresh"))
                    }
                }
                if (Model.scanText.isNotEmpty()) Note(Model.scanText, Modifier.padding(horizontal = 16.dp))
                Note(Model.t("libraries.note"), Modifier.padding(horizontal = 16.dp))
            }
        }

        item { Heading(Model.t("settings.playback"), Modifier.padding(top = 16.dp)) }
        item {
            SwitchRow(Model.t("settings.crossfade"), settings.crossfade) { on ->
                Model.change { it.setCrossfade(on, settings.crossfadeSecs.toUByte()) }
            }
            if (settings.crossfade) CrossfadeLength(settings)
            SwitchRow(Model.t("settings.normalize"), settings.normalize) { on -> Model.change { it.setNormalize(on) } }
            SwitchRow(Model.t("settings.resume_autoplay"), settings.resume) { on -> Model.change { it.setResumeAutoplay(on) } }
        }

        item { Heading(Model.t("settings.general"), Modifier.padding(top = 16.dp)) }
        item {
            ChoiceRow(
                Model.t("settings.language"), Model.t("language.name"), listOf("English" to "en", "Hrvatski" to "hr"),
            ) { Model.setLanguage(it) }
            val sliders = SliderStyle.entries.map { Model.t("settings.sliders_${it.name.lowercase()}") to it }
            ChoiceRow(Model.t("settings.sliders"), sliders[Look.sliders.ordinal].first, sliders) { Look.choose(it) }
            val skins = Skin.entries.map { Model.t("settings.skin_${it.name.lowercase()}") to it }
            ChoiceRow(Model.t("settings.skin"), skins[Look.skin.ordinal].first, skins) { Look.choose(it) }
            val sites = Model.services.map { it.name to it.id } + (Model.t("settings.lookup_none") to "none")
            ChoiceRow(
                Model.t("settings.lookup_service"),
                if (Model.lookupOff) Model.t("settings.lookup_none").substringBefore(" (") else Model.lookupName, sites,
            ) { id -> Model.change { it.setLookupService(id) } }
        }

        item { Heading(Model.t("settings.banned"), Modifier.padding(top = 16.dp)) }
        if (banned.isEmpty()) item { Note(Model.t("settings.no_banned"), Modifier.padding(horizontal = 16.dp)) }
        items(banned, { "b${it.id}" }) { track ->
            RestoreRow(Texts.track(track.artist, track.title, track.year).takeIf { it != "—" } ?: track.path, Model.t("settings.restore")) {
                Model.run({ it.unban(track.id) }) { banned = banned - track }
            }
        }

        item { Heading(Model.t("settings.merges"), Modifier.padding(top = 16.dp)) }
        item {
            Note(Model.t(if (merges.isEmpty()) "settings.no_merges" else "settings.merges_note"), Modifier.padding(horizontal = 16.dp))
        }
        items(merges, { "m${it.fromKey}" }) { merge ->
            RestoreRow("${merge.from} → ${merge.into}", Model.t("libraries.remove")) {
                Model.run({ it.unmergeGenre(merge.fromKey) }) {
                    merges = merges - merge
                    Model.toast(Model.t("settings.merge_removed", "from" to merge.from))
                }
            }
        }

        item {
            HorizontalDivider(Modifier.padding(top = 24.dp))
            Heading(Model.t("settings.danger"), Modifier.padding(top = 8.dp))
            Buttons {
                OutlinedButton({ resetting = true }) { Text(Model.t("settings.reset"), color = MaterialTheme.colorScheme.error) }
                OutlinedButton({
                    Model.ask(Model.t("settings.clear_title"), Model.t("settings.clear_text"), Model.t("settings.clear_button")) {
                        Model.run({ it.clearLibrary() }) {
                            Model.libraryCleared()
                            Model.toast(Model.t("settings.clear_done"))
                        }
                    }
                }) { Text(Model.t("settings.clear"), color = MaterialTheme.colorScheme.error) }
            }
        }
        item { Text("", Modifier.padding(bottom = 16.dp)) }
    }
    if (resetting) ResetDialog { resetting = false }
}

@Composable
private fun CrossfadeLength(settings: Settings) {
    var secs by remember(settings.crossfadeSecs) { mutableFloatStateOf(settings.crossfadeSecs.toFloat()) }
    val shown = Model.t("settings.seconds", "n" to secs.roundToInt())
    Row(
        Modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        val label = Model.t("settings.crossfade_length")
        Note(label)
        Slider(
            secs, { secs = it }, Modifier.weight(1f).semantics { contentDescription = label }, valueRange = 1f..12f, steps = 10,
            onValueChangeFinished = { Model.change { it.setCrossfade(true, secs.roundToInt().toUByte()) } },
        )
        Note(shown)
    }
}

@Composable
private fun RestoreRow(text: String, button: String, action: () -> Unit) = Row(
    Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically,
) {
    Text(text, Modifier.weight(1f))
    TextButton(action) { Text(button) }
}

@Composable
private fun LibraryRow(library: Library, edit: (LibraryEdit) -> Unit) {
    val name = Texts.library(library, Model.l10n)
    val problem = Model.problems.firstOrNull { it.id == library.id }
    val local = library.source is Source.Local
    Row(
        Modifier.fillMaxWidth().clickable(onClickLabel = Model.t("libraries.edit")) { edit(LibraryEdit(library, local)) }
            .padding(start = 16.dp, end = 4.dp, top = 8.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(name)
            Note(Texts.location(library, Model.l10n))
            if (problem != null) Text(
                Texts.problem(problem, Model.l10n, Model.libraries), color = MaterialTheme.colorScheme.error,
                style = MaterialTheme.typography.bodyMedium,
            ) else Note(Model.t("libraries.tracks", "n" to library.tracks))
        }
        Switch(
            library.enabled, { on -> Model.run({ it.setLibraryEnabled(library.id, on) }) { Model.loadLibraries() } },
            Modifier.semantics { contentDescription = "$name: ${Model.t("libraries.enabled")}" },
        )
        MenuButton(Icons.more, Model.t("tabs.more")) { close ->
            Item(Model.t("libraries.edit")) { close(); edit(LibraryEdit(library, local)) }
            if (library.id != MAIN_LIBRARY) Item(Model.t("libraries.remove")) {
                close()
                Model.ask(
                    Model.t("libraries.remove_title", "name" to name),
                    Model.t("libraries.remove_text", "tracks" to Model.t("libraries.tracks", "n" to library.tracks)),
                    Model.t("libraries.remove_button"),
                ) {
                    Model.run({ it.removeLibrary(library.id) }) {
                        Model.loadLibraries()
                        Model.toast(Model.t("libraries.removed"))
                    }
                }
            }
        }
    }
}

@Composable
private fun ResetDialog(close: () -> Unit) {
    var forget by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = close,
        title = { Text(Model.t("settings.reset_title")) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(Model.t("settings.reset_text"))
                Row(Modifier.toggleable(forget, onValueChange = { forget = it }), verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(forget, null, Modifier.padding(end = 8.dp))
                    Text(Model.t("settings.reset_forget"))
                }
                Text(Model.t(if (forget) "settings.reset_forget_text" else "settings.reset_keep_servers"))
            }
        },
        confirmButton = {
            TextButton({
                close()
                // Part of it may have happened before a failure: what is saved now is shown either way.
                Model.run({ it.resetSettings(forget) }, failed = { Model.errorText = it; Model.libraryCleared() }) {
                    Model.libraryCleared()
                    Model.toast(Model.t("settings.reset_done"))
                }
            }) { Text(Model.t("settings.reset_button"), color = MaterialTheme.colorScheme.error) }
        },
        dismissButton = { TextButton(close) { Text(Model.t("common.cancel")) } },
    )
}

// --- a library's form ---

/** What a test said: good, bad, or still running (null). */
private class Answer(val text: String, val good: Boolean?)

@Composable
private fun AnswerText(answer: Answer?) {
    if (answer != null) Text(
        answer.text,
        color = when (answer.good) {
            true -> MaterialTheme.colorScheme.primary
            false -> MaterialTheme.colorScheme.error
            null -> MaterialTheme.colorScheme.onSurfaceVariant
        },
    )
}

@Composable
private fun Field(
    label: String, value: String, modifier: Modifier = Modifier, hint: String = "", password: Boolean = false,
    change: (String) -> Unit,
) = OutlinedTextField(
    value, change, modifier.fillMaxWidth(), singleLine = true, label = { Text(label) },
    placeholder = if (hint.isEmpty()) null else ({ Text(hint) }),
    supportingText = if (password && hint.isNotEmpty()) ({ Text(hint) }) else null,
    visualTransformation = if (password) PasswordVisualTransformation() else androidx.compose.ui.text.input.VisualTransformation.None,
    keyboardOptions = KeyboardOptions(
        capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false,
        keyboardType = if (password) KeyboardType.Password else KeyboardType.Text,
    ),
)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LibraryForm(activity: MainActivity, edit: LibraryEdit, close: () -> Unit) {
    val library = edit.library
    val smb = library?.source as? Source.Smb
    var name by remember { mutableStateOf(library?.name ?: "") }
    var enabled by remember { mutableStateOf(library?.enabled ?: true) }
    var path by remember { mutableStateOf((library?.source as? Source.Local)?.path ?: "") }
    var folder by remember { mutableStateOf<Answer?>(null) }
    var primary by remember { mutableStateOf(smb?.primary ?: Server()) }
    var secondary by remember { mutableStateOf(smb?.secondary ?: Server()) }
    var primaryPassword by remember { mutableStateOf("") }
    var secondaryPassword by remember { mutableStateOf("") }
    var error by remember { mutableStateOf("") }
    var saving by remember { mutableStateOf(false) }

    fun checkFolder() {
        if (path.isBlank()) {
            folder = Answer(Model.t("err.missing_folder"), false)
            return
        }
        folder = Answer(Model.t("settings.testing"), null)
        Model.run({ jsonText(it.testFolder(path.trim())) }, failed = { folder = Answer(it, false) }) { status ->
            folder = if (status == "ok") Answer(Model.t("libraries.folder_ok"), true)
            else Answer(Texts.connection(status, Model.l10n), false)
        }
    }

    fun save() {
        error = ""
        val failed = { text: String -> saving = false; error = text }
        val saved = {
            Model.loadLibraries()
            Model.loadSettings()
            Model.toast(Model.t("libraries.saved"))
            // A new library is read in straight away.
            if (library == null && enabled && !Model.scanning) Model.toggleScan()
            close()
        }
        // A backup server nobody typed is none.
        val backup = secondary.takeIf { it.host.isNotBlank() || secondaryPassword.isNotEmpty() }
        val source = if (edit.local) Source.Local(path.trim()) else Source.Smb(primary, backup)
        if (edit.local && path.isBlank()) return failed(Model.t("err.missing_folder"))
        if (!edit.local && !primary.enabled && backup?.enabled != true) return failed(Model.t("settings.no_server_on"))
        val first = primaryPassword.ifEmpty { null }
        val second = if (backup == null) null else secondaryPassword.ifEmpty { null }
        saving = true
        if (library?.id == MAIN_LIBRARY && !edit.local) Model.run({ core ->
            val all = JSONObject(core.settings()).put("primary", primary.json())
                .put("secondary", backup?.json() ?: JSONObject.NULL)
                .put("default_library_name", name.trim()).put("default_library_enabled", enabled)
            core.saveSettings(all.toString(), first, second)
        }, failed) { saved() }
        else {
            val json = Library(library?.id ?: 0, name.trim(), enabled, source).json().toString()
            Model.run({ it.saveLibrary(json, first, second) }, failed) { saved() }
        }
    }

    Scaffold(topBar = {
        TopAppBar(
            title = {
                Text(
                    if (library != null) Model.t("libraries.editing", "name" to Texts.library(library, Model.l10n))
                    else Model.t(if (edit.local) "libraries.new_local" else "libraries.new_smb"),
                    maxLines = 1,
                )
            },
            navigationIcon = { IconAction(Icons.close, Model.t("common.cancel"), onClick = close) },
            actions = { Button({ save() }, Modifier.padding(end = 8.dp), enabled = !saving) { Text(Model.t("settings.save")) } },
        )
    }) { inner ->
        Column(
            Modifier.fillMaxSize().padding(inner).imePadding().verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (error.isNotEmpty()) Text(error, color = MaterialTheme.colorScheme.error)
            if (edit.local) {
                Field(Model.t("libraries.folder"), path) { path = it; folder = null }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton({ activity.chooseFolder { path = it; checkFolder() } }) { Text(Model.t("libraries.choose_folder")) }
                    OutlinedButton({ checkFolder() }) { Text(Model.t("libraries.test_folder")) }
                }
                AnswerText(folder)
            }
            Field(
                Model.t("libraries.name"), name, hint = Model.t("settings.optional"),
            ) { name = it }
            Row(
                Modifier.fillMaxWidth().toggleable(enabled, role = Role.Switch, onValueChange = { enabled = it }),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(Model.t("libraries.enabled"), Modifier.weight(1f))
                Switch(enabled, null)
            }
            if (!edit.local) {
                val id = library?.id ?: 0
                ServerFields(
                    id, "primary", "settings.main_server", primary, smb != null && smb.primary.host.isNotEmpty(), primaryPassword,
                    edit.password == "primary", { primary = it },
                ) { primaryPassword = it }
                ServerFields(
                    id, "secondary", "settings.backup_server",
                    // Usually the same music on another server.
                    secondary, smb?.secondary != null, secondaryPassword, edit.password == "secondary",
                    { new ->
                        secondary = if (secondary.host.isEmpty() && new.host.isNotEmpty() && new.share.isEmpty()) {
                            new.copy(share = primary.share, root = primary.root, username = new.username.ifEmpty { primary.username })
                        } else new
                    },
                ) { secondaryPassword = it }
            }
        }
    }
}

@Composable
private fun ServerFields(
    library: Long, which: String, title: String, server: Server, saved: Boolean, password: String, focus: Boolean,
    change: (Server) -> Unit, changePassword: (String) -> Unit,
) {
    var answer by remember { mutableStateOf<Answer?>(null) }
    val focused = remember { FocusRequester() }
    LaunchedEffect(Unit) { if (focus) focused.requestFocus() }
    HorizontalDivider(Modifier.padding(vertical = 8.dp))
    Text(Model.t(title), style = MaterialTheme.typography.titleMedium)
    Row(
        Modifier.fillMaxWidth().toggleable(server.enabled, role = Role.Switch, onValueChange = { change(server.copy(enabled = it)) }),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(Model.t("settings.server_on"), Modifier.weight(1f))
        Switch(server.enabled, null)
    }
    Field(Model.t("settings.server"), server.host, hint = Model.t("settings.host_example")) { change(server.copy(host = it)) }
    Field(Model.t("settings.share"), server.share, hint = Model.t("settings.share_example")) { change(server.copy(share = it)) }
    Field(Model.t("settings.path"), server.root, hint = Model.t("settings.root_example")) { change(server.copy(root = it)) }
    Field(Model.t("settings.username"), server.username) { change(server.copy(username = it)) }
    Field(
        Model.t("settings.password"), password, Modifier.focusRequester(focused),
        hint = if (saved) Model.t("settings.password_keep") else "", password = true, change = changePassword,
    )
    Field(Model.t("settings.domain"), server.domain, hint = Model.t("settings.optional")) { change(server.copy(domain = it)) }
    OutlinedButton({
        if (server.host.isBlank() || server.username.isBlank()) {
            answer = Answer(Model.t("settings.test_missing"), false)
            return@OutlinedButton
        }
        answer = Answer(Model.t("settings.testing"), null)
        // A new library (0) has no saved password to fall back on.
        Model.run(
            { jsonText(it.testConnection(library, which, server.json().toString(), password.ifEmpty { null })) },
            failed = { answer = Answer(it, false) },
        ) { status ->
            answer = if (status == "ok") Answer(Model.t("settings.test_ok"), true)
            else Answer(Texts.connection(status, Model.l10n), false)
        }
    }) { Text(Model.t("settings.test")) }
    AnswerText(answer)
}

// --- about ---

@Composable
fun AboutScreen() {
    val context = LocalContext.current
    var usage by remember { mutableStateOf("") }
    var licenses by remember { mutableStateOf<List<String>?>(null) }
    var showLicenses by remember { mutableStateOf(false) }
    LaunchedEffect(Model.ready) {
        while (true) {
            Model.run({ it.usageText() }, failed = {}) { usage = it ?: "" }
            delay(2000)
        }
    }
    LaunchedEffect(showLicenses) {
        if (showLicenses && licenses == null) licenses = withContext(Dispatchers.IO) {
            context.assets.open("third-party-licenses.txt").use { it.readBytes().decodeToString() }.split("\n\n")
        }
    }
    LazyColumn(Modifier.fillMaxSize().padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        item {
            Text("fxmp", style = MaterialTheme.typography.headlineMedium)
            Note(Model.t("about.long_name"))
        }
        item {
            Text(Model.t("about.version", "version" to BuildConfig.VERSION_NAME))
            if (BuildConfig.COMMIT.isNotEmpty()) {
                Note(Model.t("about.build", "commit" to BuildConfig.COMMIT, "date" to BuildConfig.DATE))
            }
            if (usage.isNotEmpty()) Note(usage)
        }
        item {
            // Lined up with the text above.
            val flat = PaddingValues(0.dp)
            TextButton({ Model.open("https://github.com/fx02/fxmp") }, contentPadding = flat) { Text(Model.t("about.github")) }
            TextButton({ showLicenses = !showLicenses }, contentPadding = flat) { Text(Model.t("about.licenses")) }
        }
        if (showLicenses) items(licenses.orEmpty()) { Text(it, fontFamily = FontFamily.Monospace, fontSize = 11.sp) }
    }
}
