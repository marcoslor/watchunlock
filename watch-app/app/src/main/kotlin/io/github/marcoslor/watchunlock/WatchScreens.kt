package io.github.marcoslor.watchunlock

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.foundation.lazy.TransformingLazyColumn
import androidx.wear.compose.foundation.lazy.TransformingLazyColumnItemScope
import androidx.wear.compose.foundation.lazy.TransformingLazyColumnScope
import androidx.wear.compose.foundation.lazy.rememberTransformingLazyColumnState
import androidx.wear.compose.material3.AlertDialogContent
import androidx.wear.compose.material3.AlertDialogDefaults
import androidx.wear.compose.material3.AppScaffold
import androidx.wear.compose.material3.Button
import androidx.wear.compose.material3.ButtonDefaults
import androidx.wear.compose.material3.CircularProgressIndicator
import androidx.wear.compose.material3.EdgeButton
import androidx.wear.compose.material3.EdgeButtonSize
import androidx.wear.compose.material3.FilledTonalButton
import androidx.wear.compose.material3.Icon
import androidx.wear.compose.material3.IconButtonDefaults
import androidx.wear.compose.material3.ListHeader
import androidx.wear.compose.material3.MaterialTheme
import androidx.wear.compose.material3.ScreenScaffold
import androidx.wear.compose.material3.SurfaceTransformation
import androidx.wear.compose.material3.SwipeToDismissBox
import androidx.wear.compose.material3.SwitchButton
import androidx.wear.compose.material3.Text
import androidx.wear.compose.material3.TitleCard
import androidx.wear.compose.material3.lazy.TransformationSpec
import androidx.wear.compose.material3.lazy.rememberTransformationSpec
import androidx.wear.compose.material3.lazy.transformedHeight
import io.github.marcoslor.watchunlock.WatchNavMachine.Screen
import io.github.marcoslor.watchunlock.WatchUiModel.Pairing

/**
 * The watch app's screens in Wear OS Material 3 (docs/UX.md §4, docs/DESIGN.md §2).
 *
 * Each screen draws a [WatchUiModel.State] and reports taps to [WatchActions];
 * MainActivity turns those into [WatchNavMachine] events and [PairingState]
 * calls. Nothing here decides anything.
 *
 *  - Lists: [TransformingLazyColumn] in a [ScreenScaffold], with the scroll
 *    indicator and bezel or crown scrolling (WATCH-9, CONV-WEAR-01).
 *  - Swipe right goes where Back goes ([WatchUiModel.swipeBackTarget]).
 *  - Pairing prompts and Remove are full-screen ✓ / ✕ confirms.
 */
interface WatchActions {
    fun continueOnboarding()
    fun allowNearby()
    fun openScreenLockSettings()
    fun pairMac()
    fun setPaused(paused: Boolean)
    fun openMac()
    fun openAbout()
    fun remove()
    fun confirmRemove()
    fun cancelRemove()
    fun confirmReplace()
    fun confirmCode()
    fun rejectPairing()
    fun back()

    /** For a screen drawn behind a swipe: it can be seen, not tapped. */
    object None : WatchActions {
        override fun continueOnboarding() = Unit
        override fun allowNearby() = Unit
        override fun openScreenLockSettings() = Unit
        override fun pairMac() = Unit
        override fun setPaused(paused: Boolean) = Unit
        override fun openMac() = Unit
        override fun openAbout() = Unit
        override fun remove() = Unit
        override fun confirmRemove() = Unit
        override fun cancelRemove() = Unit
        override fun confirmReplace() = Unit
        override fun confirmCode() = Unit
        override fun rejectPairing() = Unit
        override fun back() = Unit
    }
}

@Composable
fun WatchApp(state: WatchUiModel.State, actions: WatchActions) {
    WatchTheme {
        AppScaffold {
            val screen = state.nav.screen
            val backTo = WatchUiModel.swipeBackTarget(state.nav, state.pairing)
            SwipeToDismissBox(
                onDismissed = actions::back,
                backgroundKey = backTo ?: "none",
                contentKey = screen,
                userSwipeEnabled = backTo != null,
            ) { isBackground ->
                if (isBackground) {
                    if (backTo != null) WatchScreen(backTo, state, WatchActions.None)
                } else {
                    WatchScreen(screen, state, actions)
                }
            }
        }
    }
}

@Composable
private fun WatchScreen(screen: Screen, state: WatchUiModel.State, actions: WatchActions) {
    when (screen) {
        Screen.ONBOARDING -> OnboardingScreen(actions)
        Screen.HOME -> HomeScreen(state.home, actions)
        Screen.PAIRING -> PairingScreen(state.pairing, actions)
        Screen.MAC_DETAIL -> MacDetailScreen(state.macName, state.home.lastUnlocked, actions)
        Screen.CONFIRM_REMOVE -> ConfirmRemoveScreen(state.macName, actions)
        Screen.ABOUT -> AboutScreen(state.version)
    }
}

// ---- Building blocks ---------------------------------------------------------

/** A round-safe scrolling list with the scroll indicator, bezel scrolling and an optional edge button. */
@Composable
private fun ListScreen(
    edgeButton: (@Composable BoxScope.() -> Unit)? = null,
    content: TransformingLazyColumnScope.(TransformationSpec) -> Unit,
) {
    val listState = rememberTransformingLazyColumnState()
    val spec = rememberTransformationSpec()
    val list: @Composable BoxScope.(PaddingValues) -> Unit = { padding ->
        TransformingLazyColumn(state = listState, contentPadding = padding) { content(spec) }
    }
    if (edgeButton != null) {
        ScreenScaffold(scrollState = listState, edgeButton = edgeButton, content = list)
    } else {
        ScreenScaffold(scrollState = listState, content = list)
    }
}

private fun Modifier.listItem(scope: TransformingLazyColumnItemScope, spec: TransformationSpec): Modifier =
    fillMaxWidth().transformedHeight(scope, spec)

@Composable
private fun CenteredText(
    text: String,
    modifier: Modifier = Modifier,
    secondary: Boolean = false,
    style: androidx.compose.ui.text.TextStyle = MaterialTheme.typography.bodyMedium,
) {
    Text(
        text = text,
        modifier = modifier.fillMaxWidth(),
        style = style,
        textAlign = TextAlign.Center,
        color = if (secondary) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface,
    )
}

@Composable
private fun Header(text: String, scope: TransformingLazyColumnItemScope, spec: TransformationSpec) {
    with(scope) {
        ListHeader(
            modifier = Modifier.listItem(scope, spec).semantics { heading() },
            transformation = SurfaceTransformation(spec),
        ) { Text(text, textAlign = TextAlign.Center) }
    }
}

/** A full-screen ✓ / ✕ confirm (DESIGN.md §2). */
@Composable
private fun ConfirmScreen(
    title: String,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
    destructive: Boolean = false,
    text: @Composable () -> Unit,
) {
    AlertDialogContent(
        title = { Text(title, textAlign = TextAlign.Center) },
        text = text,
        confirmButton = {
            AlertDialogDefaults.ConfirmButton(
                onClick = onConfirm,
                colors = if (destructive) {
                    IconButtonDefaults.filledIconButtonColors(
                        containerColor = MaterialTheme.colorScheme.error,
                        contentColor = MaterialTheme.colorScheme.onError,
                    )
                } else {
                    IconButtonDefaults.filledIconButtonColors()
                },
            )
        },
        dismissButton = { AlertDialogDefaults.DismissButton(onClick = onDismiss) },
    )
}

// ---- First open (WATCH-10) -------------------------------------------------------

@Composable
private fun OnboardingScreen(actions: WatchActions) {
    ListScreen(
        edgeButton = {
            EdgeButton(onClick = actions::continueOnboarding, buttonSize = EdgeButtonSize.Medium) {
                Text(stringResource(R.string.action_continue))
            }
        },
    ) { spec ->
        item { Header(stringResource(R.string.app_name), this, spec) }
        item { CenteredText(stringResource(R.string.onboarding_body), style = MaterialTheme.typography.bodyLarge) }
        item {
            CenteredText(
                stringResource(R.string.onboarding_permissions),
                modifier = Modifier.padding(top = 4.dp),
                secondary = true,
                style = MaterialTheme.typography.bodySmall,
            )
        }
    }
}

// ---- Home (WATCH-1, -2, -4, -10, -11) ------------------------------------------

@Composable
private fun HomeScreen(home: WatchUiModel.Home, actions: WatchActions) {
    ListScreen { spec ->
        item { StatusLine(home.status) }
        home.action?.let { action ->
            item {
                val (label, onClick) = when (action) {
                    WatchUiModel.HomeAction.ALLOW_NEARBY -> stringResource(R.string.home_allow) to actions::allowNearby
                    WatchUiModel.HomeAction.SCREEN_LOCK -> stringResource(R.string.home_screen_lock) to actions::openScreenLockSettings
                    WatchUiModel.HomeAction.PAIR_MAC -> stringResource(R.string.home_pair_mac) to actions::pairMac
                }
                Button(
                    onClick = onClick,
                    modifier = Modifier.listItem(this, spec),
                    transformation = SurfaceTransformation(spec),
                    label = { Text(label) },
                )
            }
        }
        if (home.pairedMac != null) {
            item {
                SwitchButton(
                    checked = home.paused,
                    onCheckedChange = actions::setPaused,
                    modifier = Modifier.listItem(this, spec),
                    transformation = SurfaceTransformation(spec),
                    secondaryLabel = { Text(stringResource(R.string.home_pause_detail)) },
                    label = { Text(stringResource(R.string.home_pause)) },
                )
            }
            item {
                FilledTonalButton(
                    onClick = actions::openMac,
                    modifier = Modifier.listItem(this, spec),
                    transformation = SurfaceTransformation(spec),
                    secondaryLabel = home.lastUnlocked?.let { time ->
                        { Text(stringResource(R.string.home_last_unlocked, time)) }
                    },
                    label = { Text(home.pairedMac) },
                )
            }
        }
        item {
            FilledTonalButton(
                onClick = actions::openAbout,
                modifier = Modifier.listItem(this, spec),
                transformation = SurfaceTransformation(spec),
                label = { Text(stringResource(R.string.home_about)) },
            )
        }
    }
}

/** The one status line (WATCH-1), with the lock glyph tinted green only when Ready. */
@Composable
private fun StatusLine(status: WatchStatus.Display) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(bottom = 4.dp)
            .semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Icon(
            painter = painterResource(R.drawable.ic_stat_unlock),
            contentDescription = null,
            tint = if (status.isReady) WatchTheme.ReadyGreen else MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(24.dp),
        )
        CenteredText(status.text, style = MaterialTheme.typography.titleLarge)
    }
}

// ---- Pairing (PAIR-3, PAIR-7) ----------------------------------------------------

@Composable
private fun PairingScreen(pairing: Pairing, actions: WatchActions) {
    val appName = stringResource(R.string.app_name)
    when (pairing) {
        is Pairing.Code -> ConfirmScreen(
            title = stringResource(R.string.pairing_code_title, pairing.macName),
            onConfirm = actions::confirmCode,
            onDismiss = actions::rejectPairing,
        ) { PairingCode(pairing.groupedCode) }

        is Pairing.Replace -> ConfirmScreen(
            title = stringResource(
                R.string.pairing_replace_title,
                pairing.oldMac ?: stringResource(R.string.pairing_replace_unknown_mac),
            ),
            onConfirm = actions::confirmReplace,
            onDismiss = actions::rejectPairing,
        ) { CenteredText(stringResource(R.string.pairing_replace_body)) }

        is Pairing.Waiting -> ListScreen(edgeButton = { CancelButton(actions) }) {
            item { Countdown(pairing) }
            item { CenteredText(stringResource(R.string.pairing_open_on_mac, appName)) }
        }

        Pairing.Idle -> ListScreen(edgeButton = { CancelButton(actions) }) {
            item { CenteredText(stringResource(R.string.pairing_open_on_mac, appName)) }
        }

        Pairing.Declined, Pairing.TimedOut -> ListScreen(
            edgeButton = {
                EdgeButton(onClick = actions::pairMac, buttonSize = EdgeButtonSize.Medium) {
                    Text(stringResource(R.string.pairing_try_again))
                }
            },
        ) {
            item {
                val message = if (pairing == Pairing.Declined) R.string.pairing_declined else R.string.pairing_timed_out
                CenteredText(stringResource(message), style = MaterialTheme.typography.titleMedium)
            }
        }

        is Pairing.Paired -> ListScreen {
            item {
                CenteredText(
                    stringResource(R.string.pairing_paired, pairing.macName ?: stringResource(R.string.pairing_replace_unknown_mac)),
                    style = MaterialTheme.typography.titleMedium,
                )
            }
        }
    }
}

@Composable
private fun CancelButton(actions: WatchActions) {
    EdgeButton(
        onClick = actions::back,
        buttonSize = EdgeButtonSize.Medium,
        colors = ButtonDefaults.filledTonalButtonColors(),
    ) { Text(stringResource(R.string.pairing_cancel)) }
}

/** The 120 s window as a ring, with the time left inside. */
@Composable
private fun Countdown(waiting: Pairing.Waiting) {
    val left = WatchUiModel.countdown(waiting.remainingSeconds)
    val description = stringResource(R.string.pairing_time_left, left)
    Box(
        modifier = Modifier.size(72.dp).semantics(mergeDescendants = true) { contentDescription = description },
        contentAlignment = Alignment.Center,
    ) {
        CircularProgressIndicator(progress = { waiting.fraction }, modifier = Modifier.fillMaxSize())
        Text(left, style = MaterialTheme.typography.titleMedium)
    }
}

/** "123 456" in a monospaced display style, shrinking only if the font size makes it too wide. */
@Composable
private fun PairingCode(groupedCode: String) {
    val style = MaterialTheme.typography.displayMedium.copy(
        fontFamily = FontFamily.Monospace,
        textAlign = TextAlign.Center,
        color = MaterialTheme.colorScheme.onSurface,
    )
    val spoken = stringResource(R.string.pairing_code_description, groupedCode.filter { !it.isWhitespace() }.toList().joinToString(" "))
    BasicText(
        text = groupedCode,
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 4.dp)
            .semantics { contentDescription = spoken },
        style = style,
        maxLines = 1,
        softWrap = false,
        autoSize = TextAutoSize.StepBased(minFontSize = 16.sp, maxFontSize = style.fontSize),
    )
}

// ---- Mac detail and Remove (WATCH-11) --------------------------------------------

@Composable
private fun MacDetailScreen(macName: String, lastUnlocked: String?, actions: WatchActions) {
    ListScreen { spec ->
        item { Header(macName, this, spec) }
        item {
            CenteredText(
                lastUnlocked?.let { stringResource(R.string.home_last_unlocked, it) }
                    ?: stringResource(R.string.home_not_unlocked_yet),
                secondary = true,
            )
        }
        item {
            FilledTonalButton(
                onClick = actions::pairMac,
                modifier = Modifier.listItem(this, spec),
                transformation = SurfaceTransformation(spec),
                label = { Text(stringResource(R.string.mac_pair_different)) },
            )
        }
        item {
            FilledTonalButton(
                onClick = actions::remove,
                modifier = Modifier.listItem(this, spec),
                transformation = SurfaceTransformation(spec),
                colors = ButtonDefaults.filledTonalButtonColors(contentColor = MaterialTheme.colorScheme.error),
                label = { Text(stringResource(R.string.mac_remove)) },
            )
        }
    }
}

@Composable
private fun ConfirmRemoveScreen(macName: String, actions: WatchActions) {
    ConfirmScreen(
        title = stringResource(R.string.remove_title, macName),
        onConfirm = actions::confirmRemove,
        onDismiss = actions::cancelRemove,
        destructive = true,
    ) { CenteredText(stringResource(R.string.remove_body)) }
}

// ---- About -------------------------------------------------------------------

@Composable
private fun AboutScreen(version: String) {
    ListScreen { spec ->
        item { Header(stringResource(R.string.app_name), this, spec) }
        item { CenteredText(stringResource(R.string.about_version, version), secondary = true) }
        item {
            TitleCard(
                title = { Text(stringResource(R.string.about_security)) },
                modifier = Modifier.listItem(this, spec),
                transformation = SurfaceTransformation(spec),
            ) { Text(stringResource(R.string.about_body)) }
        }
    }
}
