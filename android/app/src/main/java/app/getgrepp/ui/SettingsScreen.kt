package app.getgrepp.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp

@Composable
fun SettingsScreen(model: AppModel, state: UiState, signIn: () -> Unit) {
    val c = Grepp.colors
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp)) {
        Eyebrow("Settings")
        Text("Your file", style = MaterialTheme.typography.displaySmall)
        if (state.storage != null) Text(state.place, color = c.dim, style = LogLineStyle.copy(color = c.dim))
        StatusLine(state)
        Spacer(Modifier.height(16.dp))

        StoragePicker(state) { model.chooseStorage(it) }
        Spacer(Modifier.height(16.dp))

        when (state.storage) {
            Storage.DRIVE -> DriveSection(model, state, signIn)
            Storage.GITHUB -> GitHubForm(model, state)
            Storage.LOCAL -> Card(Modifier.fillMaxWidth()) {
                Eyebrow("This phone only", color = c.dim)
                Text("The log is kept in the app's own storage and isn't synced. Switch to Google Drive or GitHub to keep it in a file you own.", color = c.dim)
            }
            null -> {}
        }

        if (state.storage != null && state.storage != Storage.GITHUB) {
            Spacer(Modifier.height(16.dp))
            PathField(state) { model.setPath(it) }
        }

        Spacer(Modifier.height(16.dp))
        Card(Modifier.fillMaxWidth()) {
            Eyebrow("Sync", color = c.dim)
            Text(if (state.pending == 0) "Everything is synced." else "${state.pending} change${if (state.pending == 1) "" else "s"} waiting to sync.")
            Spacer(Modifier.height(8.dp))
            OutlinedButton(onClick = { model.refresh() }, enabled = !state.busy && !state.needsSetup) { Text("Sync now") }
        }
        if (state.unreadable.isNotEmpty()) {
            Spacer(Modifier.height(16.dp))
            Card(Modifier.fillMaxWidth()) {
                Eyebrow("Lines the app can't read", color = c.stall)
                Text("Saving is held until these are fixed in the file, so nothing is lost:", color = c.dim)
                state.unreadable.take(10).forEach { Text("${it.number}: ${it.text}", style = LogLineStyle) }
            }
        }
        Spacer(Modifier.height(24.dp))
        Text("Newsreader, DM Sans and Roboto Mono are used under the SIL Open Font License.", color = c.dim, style = MaterialTheme.typography.bodySmall)
    }
}

@Composable
fun StoragePicker(state: UiState, choose: (Storage) -> Unit) {
    val c = Grepp.colors
    Card(Modifier.fillMaxWidth()) {
        Eyebrow("Storage", color = c.dim)
        Storage.entries.forEach { s ->
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                RadioButton(selected = state.storage == s, onClick = { choose(s) })
                Column(Modifier.weight(1f)) {
                    Text(s.label, style = MaterialTheme.typography.titleSmall)
                    Text(
                        when (s) {
                            Storage.DRIVE -> "A Grepp folder in your Google Drive. Grepp sees only the files it made."
                            Storage.GITHUB -> "A file in a repo, with a fine-grained token."
                            Storage.LOCAL -> "Try it out; nothing leaves the phone."
                        },
                        color = c.dim, style = MaterialTheme.typography.bodySmall,
                    )
                }
            }
        }
    }
}

@Composable
fun DriveSection(model: AppModel, state: UiState, signIn: () -> Unit) {
    val c = Grepp.colors
    Card(Modifier.fillMaxWidth()) {
        Eyebrow("Google Drive", color = c.dim)
        when {
            !state.driveConfigured -> Text("Google Drive isn't set up in this build.", color = c.stall)
            state.driveAccountId == null -> {
                Text("Sign in to keep the log in a Grepp folder in your Drive. Grepp asks only for the files it creates.", color = c.dim)
                Spacer(Modifier.height(8.dp))
                Button(onClick = signIn, enabled = !state.busy) { Text("Sign in with Google") }
            }
            else -> {
                Text("Signed in as ${state.driveEmail ?: state.driveName ?: "your Google account"}")
                Text("My Drive › Grepp › ${state.path}", color = c.dim, style = LogLineStyle.copy(color = c.dim))
                Spacer(Modifier.height(8.dp))
                OutlinedButton(onClick = { model.signOutDrive() }) { Text("Sign out") }
            }
        }
    }
}

@Composable
fun PathField(state: UiState, save: (String) -> Unit) {
    val c = Grepp.colors
    var path by remember(state.path) { mutableStateOf(state.path) }
    Card(Modifier.fillMaxWidth()) {
        Eyebrow("File path", color = c.dim)
        OutlinedTextField(path, { path = it }, singleLine = true, modifier = Modifier.fillMaxWidth(), label = { Text("Path inside the folder") })
        if (path != state.path) TextButton(onClick = { save(path) }) { Text("Use this path") }
    }
}

@Composable
fun GitHubForm(model: AppModel, state: UiState) {
    val c = Grepp.colors
    var owner by remember(state.owner) { mutableStateOf(state.owner) }
    var repo by remember(state.repo) { mutableStateOf(state.repo) }
    var branch by remember(state.branch) { mutableStateOf(state.branch) }
    var path by remember(state.path) { mutableStateOf(state.path) }
    var token by remember { mutableStateOf("") }
    Card(Modifier.fillMaxWidth()) {
        Eyebrow("GitHub", color = c.dim)
        Text("A fine-grained personal access token with Contents: read and write on the one repo.", color = c.dim, style = MaterialTheme.typography.bodySmall)
        Spacer(Modifier.height(8.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(owner, { owner = it }, label = { Text("Owner") }, singleLine = true, modifier = Modifier.weight(1f))
            OutlinedTextField(repo, { repo = it }, label = { Text("Repo") }, singleLine = true, modifier = Modifier.weight(1f))
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(branch, { branch = it }, label = { Text("Branch") }, singleLine = true, modifier = Modifier.weight(0.4f))
            OutlinedTextField(path, { path = it }, label = { Text("Path") }, singleLine = true, modifier = Modifier.weight(0.6f))
        }
        OutlinedTextField(
            token, { token = it }, singleLine = true, modifier = Modifier.fillMaxWidth(),
            label = { Text(if (state.hasGitHubToken) "Token (saved; paste to replace)" else "Token") },
            visualTransformation = PasswordVisualTransformation(),
        )
        Spacer(Modifier.height(8.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(
                onClick = { model.saveGitHub(owner, repo, branch, path, token.ifBlank { null }); token = "" },
                enabled = owner.isNotBlank() && repo.isNotBlank() && (state.hasGitHubToken || token.isNotBlank()),
            ) { Text("Save") }
            if (state.hasGitHubToken) OutlinedButton(onClick = { model.forgetGitHubToken() }) { Text("Forget token") }
        }
    }
}

/** The first screen: where the log lives. */
@Composable
fun FirstRunScreen(model: AppModel, state: UiState, signIn: () -> Unit) {
    val c = Grepp.colors
    var showGitHub by remember { mutableStateOf(state.storage == Storage.GITHUB) }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(24.dp)) {
        Spacer(Modifier.height(48.dp))
        Eyebrow("Welcome")
        Text("Grepp", style = MaterialTheme.typography.displaySmall)
        Spacer(Modifier.height(8.dp))
        Text("Your lifting log is one plain-text file that you own. Choose where it lives; you can change this later in Settings.", color = c.dim)
        Spacer(Modifier.height(24.dp))
        Card(Modifier.fillMaxWidth()) {
            Eyebrow("Google Drive", color = c.dim)
            if (state.driveConfigured) {
                Text("A Grepp folder in your Drive, shared with Grepp on iPhone.", color = c.dim)
                Spacer(Modifier.height(8.dp))
                Button(onClick = signIn, enabled = !state.busy) { Text("Sign in with Google") }
            } else {
                Text("Google Drive isn't set up in this build.", color = c.stall)
            }
        }
        Spacer(Modifier.height(12.dp))
        if (showGitHub) GitHubForm(model, state) else Card(Modifier.fillMaxWidth(), onClick = { showGitHub = true }) {
            Eyebrow("GitHub", color = c.dim)
            Text("Keep training.md in a repository.", color = c.dim)
        }
        Spacer(Modifier.height(12.dp))
        Card(Modifier.fillMaxWidth(), onClick = { model.useDemo() }) {
            Eyebrow("Just looking", color = c.dim)
            Text("Try it with sample data on this phone.", color = c.dim)
        }
        StatusLine(state)
    }
}
