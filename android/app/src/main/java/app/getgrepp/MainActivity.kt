package app.getgrepp

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.browser.customtabs.CustomTabsIntent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Icon
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.getgrepp.data.GoogleOAuth
import app.getgrepp.ui.AppModel
import app.getgrepp.ui.FirstRunScreen
import app.getgrepp.ui.Grepp
import app.getgrepp.ui.GreppTheme
import app.getgrepp.ui.HistoryScreen
import app.getgrepp.ui.LogScreen
import app.getgrepp.ui.SettingsScreen
import app.getgrepp.ui.TrendsScreen

class MainActivity : ComponentActivity() {
    private val model: AppModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (savedInstanceState == null) handleRedirect(intent)
        setContent {
            GreppTheme {
                val state by model.state.collectAsStateWithLifecycle()
                var tab by rememberSaveable { mutableIntStateOf(0) }
                val c = Grepp.colors
                if (state.needsSetup && state.storage == null) {
                    Scaffold(containerColor = c.ground) { pad ->
                        Box(Modifier.padding(pad)) { FirstRunScreen(model, state, ::signIn) }
                    }
                    return@GreppTheme
                }
                val tabs = listOf("Log" to R.drawable.ic_tab_log, "History" to R.drawable.ic_tab_history,
                    "Trends" to R.drawable.ic_tab_trends, "Settings" to R.drawable.ic_tab_settings)
                Scaffold(
                    containerColor = c.ground,
                    bottomBar = {
                        NavigationBar(containerColor = c.surface) {
                            tabs.forEachIndexed { i, (label, icon) ->
                                NavigationBarItem(
                                    selected = tab == i, onClick = { tab = i },
                                    icon = { Icon(painterResource(icon), label) }, label = { Text(label) },
                                    colors = NavigationBarItemDefaults.colors(
                                        selectedIconColor = c.accent, selectedTextColor = c.accentInk,
                                        indicatorColor = c.accent.copy(alpha = 0.14f), unselectedIconColor = c.dim, unselectedTextColor = c.dim,
                                    ),
                                )
                            }
                        }
                    },
                ) { pad ->
                    Box(Modifier.fillMaxSize().padding(pad)) {
                        // Set up but not complete (signed out of Drive, no token): Settings says what's missing.
                        when (if (state.needsSetup) 3 else tab) {
                            0 -> LogScreen(model, state)
                            1 -> HistoryScreen(state) { s -> model.setDate(s.date); tab = 0 }
                            2 -> TrendsScreen(state)
                            else -> SettingsScreen(model, state, ::signIn)
                        }
                    }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleRedirect(intent)
    }

    override fun onResume() {
        super.onResume()
        model.flushIfWaiting()
    }

    private fun signIn() {
        val url = model.startDriveSignIn() ?: return
        CustomTabsIntent.Builder().setShowTitle(true).build().launchUrl(this, Uri.parse(url))
    }

    /** Google's redirect back: `com.googleusercontent.apps.<id>:/oauth2redirect?code=…&state=…`. */
    private fun handleRedirect(intent: Intent?) {
        val data = intent?.data ?: return
        val scheme = GoogleOAuth.redirectScheme(BuildConfig.GOOGLE_CLIENT_ID) ?: return
        if (data.scheme.equals(scheme, ignoreCase = true)) {
            model.finishDriveSignIn(data.toString())
            intent.data = null
        }
    }
}
