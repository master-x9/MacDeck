package com.example.macdeck

import android.content.pm.ActivityInfo
import android.os.Build
import android.os.Bundle
import android.view.HapticFeedbackConstants
import android.view.WindowManager
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.compose.animation.core.*
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.fragment.app.FragmentActivity
import com.example.macdeck.ui.theme.*

internal fun unlockPrompt(): BiometricPrompt.PromptInfo {
    val builder = BiometricPrompt.PromptInfo.Builder()
        .setTitle("Unlock Mac")
        .setSubtitle("Confirm it's you before unlocking your Mac")
    // Android 9 and 10 reject the strong biometric + device credential combination.
    val strong = BiometricManager.Authenticators.BIOMETRIC_STRONG
    if (Build.VERSION.SDK_INT in 28..29) {
        builder.setAllowedAuthenticators(strong).setNegativeButtonText("Cancel")
    } else {
        builder.setAllowedAuthenticators(strong or BiometricManager.Authenticators.DEVICE_CREDENTIAL)
    }
    return builder.build()
}

class MainActivity : FragmentActivity() {
    private var waitingForInstallPermission = false

    internal fun requestUpdatePermission(intent: android.content.Intent) {
        waitingForInstallPermission = true
        startActivity(intent)
    }

    override fun onResume() {
        super.onResume()
        if (waitingForInstallPermission) {
            waitingForInstallPermission = false
            if (Build.VERSION.SDK_INT >= 26 && packageManager.canRequestPackageInstalls()) checkForAppUpdate()
        }
    }

    private val viewModel: AppViewModel by viewModels()

    private val pairingScanner = registerForActivityResult(com.journeyapps.barcodescanner.ScanContract()) { result ->
        val paired = viewModel.finishPairingScan(result.contents)
        if (result.contents != null && !paired) {
            android.widget.Toast.makeText(this, "Scan the current QR in desktop Devices.", android.widget.Toast.LENGTH_SHORT).show()
        }
    }

    private fun scanPairingQR() {
        viewModel.beginPairingScan()
        pairingScanner.launch(com.journeyapps.barcodescanner.ScanOptions()
            .setDesiredBarcodeFormats(com.journeyapps.barcodescanner.ScanOptions.QR_CODE)
            .setBeepEnabled(false)
            .setPrompt("Scan the QR shown in desktop Devices"))
    }

    private fun authenticateThenUnlock(onSuccess: () -> Unit) {
        val promptInfo = unlockPrompt()
        val canAuthenticate = BiometricManager.from(this).canAuthenticate(promptInfo.allowedAuthenticators)
        if (canAuthenticate != BiometricManager.BIOMETRIC_SUCCESS) {
            val message = if (Build.VERSION.SDK_INT in 28..29) "Unlock Mac requires strong biometrics on this Android version."
                else "Set up device authentication to unlock the Mac."
            android.widget.Toast.makeText(this, message, android.widget.Toast.LENGTH_LONG).show()
            return
        }

        val prompt = BiometricPrompt(
            this,
            ContextCompat.getMainExecutor(this),
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    onSuccess()
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    // Includes user-cancel and lockout — no unlock is sent either way.
                    android.util.Log.d("MainActivity", "Unlock auth error: $errString")
                }

                override fun onAuthenticationFailed() {
                    // A single failed attempt; the prompt stays open for retry.
                }
            }
        )
        prompt.authenticate(promptInfo)
    }

    override fun onStart() {
        super.onStart()
        viewModel.setVisible(true)
    }

    override fun onStop() {
        viewModel.setVisible(false)
        super.onStop()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (viewModel.allowPortrait) requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        showReleaseNotes()
        checkForAppUpdate()

        enableEdgeToEdge()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.attributes.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }

        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        val windowInsetsController = WindowCompat.getInsetsController(window, window.decorView)
        windowInsetsController.hide(WindowInsetsCompat.Type.systemBars())
        windowInsetsController.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE

        setContent {
            MacDeckTheme {
                val uiState by viewModel.uiState.collectAsState()
                var showSettings by rememberSaveable { mutableStateOf(false) }

                Surface(
                    modifier = Modifier.fillMaxSize(),
                    color = Chassis
                ) {
                    val deck = uiState as? AppUiState.Paired
                    val networkDeck = viewModel.networkDeck
                    val display = networkDeck?.display
                    var enableElgato by remember { mutableStateOf(false) }
                    fun switchDeck(selected: Boolean) {
                        if (selected && !viewModel.streamDeckEnabled) enableElgato = true
                        else viewModel.selectElgato(selected)
                    }
                    if (enableElgato && deck != null && !deck.isLocked && !deck.isDisconnected) {
                        AlertDialog(
                            onDismissRequest = { enableElgato = false },
                            title = { Text("Use Elgato Stream Deck?") },
                            text = { Text("This makes your device available to Stream Deck on your paired computer. Use trusted Wi-Fi because Elgato key images and presses are unencrypted.") },
                            confirmButton = { Button(onClick = {
                                enableElgato = false
                                viewModel.selectElgato(true)
                            }) { Text("Enable") } },
                            dismissButton = { TextButton(onClick = { enableElgato = false }) { Text("Cancel") } }
                        )
                    }
                    val insets = if (deck != null && (deck.isLocked || deck.pages.isNotEmpty() || display != null))
                        WindowInsets.displayCutout.only(WindowInsetsSides.Vertical) else WindowInsets.displayCutout
                    Box(Modifier.fillMaxSize().windowInsetsPadding(insets)) {
                        when (val state = uiState) {
                            is AppUiState.Searching -> {
                                InfoScreen("Looking for your computer", "Open MacDeck or WinDeck on the same Wi-Fi.")
                            }
                            is AppUiState.EnterAddress -> AddressDialog(state, viewModel::connectToMac, viewModel::chooseAnotherComputer)
                            is AppUiState.DiscoveryFailed -> {
                                Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.Center) {
                                    Text("Still looking for your computer", color = Color.White)
                                    Text("Keep MacDeck or WinDeck open on the same Wi-Fi.", color = Color.LightGray)
                                    TextButton(onClick = viewModel::startDiscovery) { Text("Search again") }
                                }
                            }
                            is AppUiState.SelectingMac -> {
                                MacPickerScreen(
                                    macs = state.macs,
                                    onSelect = { mac -> viewModel.connectToMac(mac) }
                                )
                            }
                            is AppUiState.Connecting -> {
                                InfoScreen("Connecting to ${state.hostName}…", "")
                            }
                            is AppUiState.PairingPending -> {
                                InfoScreen(
                                    "Pair with ${state.hostName}",
                                    "Open Devices on the computer and select this device."
                                )
                            }
                            is AppUiState.EnterPairingCode -> if (state.digits != null) {
                                CompareCode(state, { viewModel.confirmPairing(state) }, viewModel::chooseAnotherComputer)
                            } else {
                                var code by remember(state.hostName) { mutableStateOf("") }
                                var submitted by remember(state.hostName) { mutableStateOf(false) }
                                var manual by remember(state.hostName) { mutableStateOf(false) }
                                val validCode = Regex("[0-9a-fA-F]{32}").matches(code.filterNot(Char::isWhitespace))
                                fun pair() {
                                    if (validCode && !submitted) submitted = viewModel.submitPairingCode(code)
                                }
                                AlertDialog(
                                    onDismissRequest = viewModel::chooseAnotherComputer,
                                    title = { Text("Pair with ${state.hostName}") },
                                    text = {
                                        Column(Modifier.verticalScroll(rememberScrollState())) {
                                            if (!manual) Text("Scan the QR shown for this phone in Devices.")
                                            TextButton(onClick = { manual = !manual }) { Text(if (manual) "Use camera" else "Enter code instead") }
                                            if (manual) OutlinedTextField(
                                                value = code,
                                                onValueChange = { code = it },
                                                label = { Text("Code shown on the computer") },
                                                singleLine = true,
                                                enabled = !submitted,
                                                keyboardOptions = connectionKeyboard,
                                                keyboardActions = KeyboardActions(onGo = { pair() })
                                            )
                                        }
                                    },
                                    confirmButton = {
                                        TextButton(
                                            enabled = !submitted && (!manual || validCode),
                                            onClick = { if (manual) pair() else scanPairingQR() }
                                        ) { Text(if (submitted) "Verifying…" else if (manual) "Pair" else "Scan QR") }
                                    },
                                    dismissButton = {
                                        TextButton(onClick = viewModel::chooseAnotherComputer) { Text("Cancel") }
                                    }
                                )
                            }
                            is AppUiState.PairingDenied -> {
                                InfoScreen("Pairing unsuccessful", "Select this device again in Devices to try again.", busy = false)
                            }
                            is AppUiState.VersionMismatch -> {
                                Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.Center) {
                                    Text("Update both MacDeck apps to pair.", color = Color.White)
                                    TextButton(onClick = { checkForAppUpdate(manual = true) }) { Text("Check for updates") }
                                    TextButton(onClick = viewModel::chooseAnotherComputer) { Text("Choose a computer") }
                                }
                            }
                            is AppUiState.Paired -> {
                                val view = LocalView.current
                                val images = rememberDeckImages()
                                when {
                                    state.isLocked -> DeckPager(
                                        state.copy(pages = listOf(LockedPage.page)), viewModel.gridRows, images,
                                        onPageShown = {}, onSync = {}, onSettings = {},
                                        showNames = viewModel.showKeyNames,
                                        onTileClick = { _, index, _ ->
                                            view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                                            viewModel.triggerLockedSlot(index, ::authenticateThenUnlock)
                                        }
                                    )
                                    !state.hasSnapshot -> InfoScreen("Loading your deck…", "")
                                    state.pages.isEmpty() && networkDeck == null -> InfoScreen("Add your first key",
                                        "Add a key on your computer in the first " + viewModel.gridRows * MACDECK_COLUMNS +
                                            " slots. Your page will appear here.", busy = false)
                                    else -> DeckPager(
                                        state, viewModel.gridRows, images,
                                        display = display,
                                        deviceStatus = networkDeck?.status,
                                        preferElgato = viewModel.preferElgato,
                                        onDeckChange = ::switchDeck,
                                        onArtwork = viewModel::requestArtwork,
                                        deviceRows = viewModel.streamDeckRows,
                                        onLayoutChange = viewModel::selectStreamDeckLayout,
                                        showNames = viewModel.showKeyNames,
                                        onTileClick = { pageID, index, key ->
                                            view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                                            viewModel.triggerSlot(pageID, index, key)
                                        },
                                        onLevel = viewModel::setLevel,
                                        onInput = viewModel::keyInput,
                                        onVisible = viewModel::pageVisible,
                                        onPageShown = viewModel::pageSwitchHandled,
                                        onSync = viewModel::requestSync,
                                        onSettings = { showSettings = true }
                                    )
                                }
                                if (state.isDisconnected) {
                                    Surface(Modifier.align(Alignment.Center), shape = RoundedCornerShape(14.dp),
                                        color = Color(0xFFFFCE73)) {
                                        Text("Disconnected · Reconnecting…", color = Color.Black,
                                            modifier = Modifier.padding(horizontal = 18.dp, vertical = 10.dp))
                                    }
                                }
                                LaunchedEffect(state.error) {
                                    state.error?.let {
                                        android.widget.Toast.makeText(this@MainActivity, it, android.widget.Toast.LENGTH_LONG).show()
                                        viewModel.clearError()
                                    }
                                }
                            }
                        }

                        val searching = uiState is AppUiState.Searching || uiState is AppUiState.DiscoveryFailed ||
                            uiState is AppUiState.SelectingMac
                        val paired = uiState as? AppUiState.Paired
                        if (paired != null && !paired.isLocked && paired.pages.isEmpty() && networkDeck == null) {
                            if (paired.hasSnapshot && !paired.isDisconnected) {
                                TextButton(onClick = { switchDeck(true) }, modifier = Modifier.align(Alignment.BottomCenter)) {
                                    Text("Elgato")
                                }
                            }
                            TextButton(onClick = viewModel::requestSync, enabled = !paired.isDisconnected,
                                modifier = Modifier.align(Alignment.BottomStart).padding(12.dp)) {
                                Icon(Icons.Default.Refresh, null, Modifier.size(20.dp))
                                Spacer(Modifier.width(6.dp))
                                Text("Sync deck")
                            }
                        } else if (searching || uiState is AppUiState.Connecting || uiState is AppUiState.PairingPending) {
                            TextButton(
                                onClick = if (searching) viewModel::enterAddress else viewModel::chooseAnotherComputer,
                                modifier = Modifier.align(Alignment.BottomStart).padding(16.dp)
                            ) { Text(if (searching) "Connect by IP" else "Cancel") }
                        }
                        val locked = paired?.isLocked == true
                        LaunchedEffect(locked) { if (locked) showSettings = false }
                        if (uiState !is AppUiState.EnterAddress && uiState !is AppUiState.EnterPairingCode &&
                            (paired == null || (!locked && paired.pages.isEmpty() && networkDeck == null))) {
                            IconButton(
                                onClick = { showSettings = true },
                                modifier = Modifier.align(Alignment.BottomEnd).padding(16.dp)
                                    .background(Panel, CircleShape)
                            ) {
                                Icon(Icons.Default.Settings, "Settings", tint = SecondaryText)
                            }
                        }

                        if (showSettings && !locked && uiState !is AppUiState.EnterPairingCode && uiState !is AppUiState.EnterAddress) {
                            SettingsDialog(
                                currentName = viewModel.deviceName,
                                currentGridRows = viewModel.gridRows,
                                allowPortrait = viewModel.allowPortrait,
                                showKeyNames = viewModel.showKeyNames,
                                streamDeckEnabled = viewModel.streamDeckEnabled,
                                deviceStatus = if (display != null) display.model.product + " connected" else networkDeck?.setup ?: networkDeck?.status,
                                onDismiss = { showSettings = false },
                                onCheckUpdates = {
                                    showSettings = false
                                    checkForAppUpdate(manual = true)
                                },
                                onChooseComputer = {
                                    showSettings = false
                                    viewModel.chooseAnotherComputer()
                                },
                                onSave = { newName, newRows, portrait, names, device ->
                                    viewModel.updateSettings(newName, newRows, portrait, names, device)
                                    showSettings = false
                                    requestedOrientation = if (viewModel.allowPortrait) ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
                                        else ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                                },
                                onReset = {
                                    viewModel.resetPairing()
                                    showSettings = false
                                }
                            )
                        }
                    }
                }
            }
        }
    }
}

private val connectionKeyboard = KeyboardOptions(
    keyboardType = KeyboardType.Ascii, imeAction = ImeAction.Go, autoCorrectEnabled = false
)

@Composable
internal fun AddressDialog(state: AppUiState.EnterAddress, connect: (DiscoveredMac) -> Unit, cancel: () -> Unit) {
    var address by remember(state) { mutableStateOf(state.initial) }
    val computer = remember(address) { localComputer(address) }
    AlertDialog(
        onDismissRequest = cancel,
        title = { Text("Connect by IP") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Text(if (state.failed) "Couldn’t connect. Check the address and open MacDeck or WinDeck on the same Wi-Fi."
                     else "Enter the local IPv4 address of the Mac or PC on your Wi-Fi.")
                Spacer(Modifier.height(12.dp))
                OutlinedTextField(
                    value = address, onValueChange = { address = it },
                    label = { Text("Computer IP address") },
                    placeholder = { Text("192.168.1.10") },
                    keyboardOptions = connectionKeyboard,
                    keyboardActions = KeyboardActions(onGo = { computer?.let(connect) }),
                    isError = address.isNotBlank() && computer == null,
                    singleLine = true
                )
            }
        },
        confirmButton = {
            TextButton(enabled = computer != null, onClick = { computer?.let(connect) }) { Text("Connect") }
        },
        dismissButton = { TextButton(onClick = cancel) { Text("Cancel") } }
    )
}

@Composable
fun MacPickerScreen(
    macs: List<DiscoveredMac>,
    onSelect: (DiscoveredMac) -> Unit
) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(bottom = 72.dp)
            .verticalScroll(rememberScrollState()).padding(horizontal = 32.dp, vertical = 16.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center
    ) {
        Text(
            text = "Choose a computer",
            color = Color.White,
            fontSize = 26.sp,
            fontWeight = FontWeight.Bold,
            letterSpacing = 0.5.sp
        )
        Spacer(modifier = Modifier.height(8.dp))
        Text(
            text = "Computers on this network",
            color = SecondaryText,
            fontSize = 14.sp
        )
        Spacer(modifier = Modifier.height(18.dp))

        macs.forEach { mac ->
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 6.dp)
                    .clip(RoundedCornerShape(16.dp))
                    .background(Panel)
                    .border(1.dp, Color.White.copy(alpha = 0.08f), RoundedCornerShape(16.dp))
                    .clickable { onSelect(mac) }
                    .padding(horizontal = 20.dp, vertical = 18.dp)
            ) {
                Column {
                    Text(
                        text = mac.name,
                        color = Color.White,
                        fontSize = 17.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                    if (mac.host.isNotEmpty()) {
                        Spacer(modifier = Modifier.height(4.dp))
                        Text(
                            text = mac.host,
                            color = SecondaryText,
                            fontSize = 13.sp
                        )
                    }
                }
            }
        }
    }
}

@Composable
internal fun InfoScreen(title: String, subtitle: String, busy: Boolean = true) {
    Column(Modifier.fillMaxSize().padding(start = 24.dp, end = 24.dp, bottom = 60.dp)
        .verticalScroll(rememberScrollState()).padding(top = 32.dp),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        val lights = remember { listOf(Ice, Mint, Color(0xFFFFC76A), Color(0xFFFF8585)) }
        val phase = if (busy) rememberInfiniteTransition(label = "Connection").animateFloat(
            0f, 4f, infiniteRepeatable(tween(1800, easing = LinearEasing)), label = "Key light"
        ) else null
        Canvas(Modifier.size(72.dp, 58.dp)) {
            val gap = 5.dp.toPx()
            val cell = Size((size.width - gap) / 2, (size.height - gap) / 2)
            lights.forEachIndexed { i, light ->
                val intensity = phase?.let { (it.value - i + 4) % 4 }
                drawRoundRect(light, Offset((i % 2) * (cell.width + gap), (i / 2) * (cell.height + gap)),
                    cell, CornerRadius(7.dp.toPx()), alpha = if (intensity == null) 1f
                    else 0.46f + 0.54f * (1f - kotlin.math.abs(2f - intensity) / 2f))
            }
        }
        Spacer(Modifier.height(22.dp))
        Text(title, fontSize = 24.sp, lineHeight = 28.sp, fontWeight = FontWeight.Bold,
            textAlign = TextAlign.Center, letterSpacing = (-0.45).sp)
        if (subtitle.isNotEmpty()) {
            Spacer(Modifier.height(8.dp))
            Text(subtitle, Modifier.widthIn(max = 390.dp), color = SecondaryText, fontSize = 15.sp,
                lineHeight = 21.sp, textAlign = TextAlign.Center)
        }
    }
}

@Composable
private fun SettingsSwitch(label: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp)
        .toggleable(checked, role = Role.Switch, onValueChange = onChange).padding(horizontal = 8.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f), color = Color.White, fontWeight = FontWeight.Medium, fontSize = 14.sp)
        Switch(checked = checked, onCheckedChange = null)
    }
}

@Composable
fun SettingsDialog(
    currentName: String,
    currentGridRows: Int,
    allowPortrait: Boolean,
    showKeyNames: Boolean,
    onDismiss: () -> Unit,
    onSave: (String, Int, Boolean, Boolean, Boolean) -> Unit,
    onReset: () -> Unit,
    onCheckUpdates: () -> Unit,
    onChooseComputer: () -> Unit,
    streamDeckEnabled: Boolean = false,
    deviceStatus: String? = null
) {
    var name by rememberSaveable { mutableStateOf(currentName) }
    var gridRows by rememberSaveable(currentGridRows) { mutableIntStateOf(currentGridRows) }
    var portrait by rememberSaveable { mutableStateOf(allowPortrait) }
    var names by rememberSaveable { mutableStateOf(showKeyNames) }
    var device by rememberSaveable { mutableStateOf(streamDeckEnabled) }
    var showConfirmReset by remember { mutableStateOf(false) }
    val uriHandler = LocalUriHandler.current

    Dialog(onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(modifier = Modifier.safeDrawingPadding().imePadding().padding(12.dp)
            .widthIn(max = 680.dp).fillMaxWidth(), color = Panel, shape = RoundedCornerShape(24.dp)) {
            Column(Modifier.padding(horizontal = 20.dp, vertical = 12.dp)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text("Settings", Modifier.weight(1f), color = Color.White, fontSize = 22.sp,
                        fontWeight = FontWeight.Bold)
                    TextButton(onClick = onDismiss) { Text("Cancel", color = SecondaryText) }
                    Button(enabled = name.isNotBlank() && name.length <= 64,
                        onClick = { onSave(name, gridRows, portrait, names, device) }) { Text("Save", fontWeight = FontWeight.Bold) }
                }
                BoxWithConstraints(Modifier.weight(1f, fill = false)) {
                    val wide = maxWidth >= 530.dp
                    val fields: @Composable () -> Unit = {
                        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            OutlinedTextField(name, { name = it.take(64) }, Modifier.fillMaxWidth(),
                                singleLine = true, label = { Text("Device name") },
                                shape = RoundedCornerShape(12.dp),
                                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done))
                            Text("Key layout", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                            Row(Modifier.fillMaxWidth().selectableGroup(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                for (rows in 2..4) {
                                    val selected = rows == gridRows
                                    val columns = MACDECK_COLUMNS
                                    val ink = if (selected) Color.White else SecondaryText
                                    val shape = RoundedCornerShape(12.dp)
                                    Column(Modifier.weight(1f).height(66.dp).clip(shape)
                                        .background(if (selected) Color.White.copy(alpha = 0.1f) else Chassis)
                                        .border(1.dp, if (selected) Color.White else Color.Transparent, shape)
                                        .selectable(selected, role = Role.RadioButton) { gridRows = rows },
                                        horizontalAlignment = Alignment.CenterHorizontally,
                                        verticalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterVertically)) {
                                        Row(verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                                            Canvas(Modifier.size((columns * 6 - 2).dp, (rows * 6 - 2).dp)) {
                                                val step = 6.dp.toPx()
                                                val block = 4.dp.toPx()
                                                repeat(rows * columns) { i ->
                                                    drawRoundRect(ink, Offset(i % columns * step, i / columns * step),
                                                        Size(block, block), CornerRadius(1.dp.toPx()))
                                                }
                                            }
                                            Text((rows * columns).toString(), color = ink, fontWeight = FontWeight.Bold)
                                        }
                                        Text("5 × $rows",
                                            color = ink, fontSize = 12.sp, maxLines = 1)
                                    }
                                }
                            }
                            Text("Swipe between pages. Tap the dots for settings.", color = SecondaryText,
                                style = MaterialTheme.typography.bodySmall)
                        }
                    }
                    val actions: @Composable () -> Unit = {
                        Column {
                            SettingsSwitch("Stream Deck device", device) { device = it }
                            if (device) {
                                val status = deviceStatus?.takeIf { gridRows == currentGridRows }
                                Text(status ?: "Open Stream Deck on your paired computer. Use trusted Wi-Fi only. Key images and presses are unencrypted.",
                                    color = SecondaryText, style = MaterialTheme.typography.bodySmall)
                            }
                            SettingsSwitch("Allow portrait", portrait) { portrait = it }
                            SettingsSwitch("Show key names", names) { names = it }
                            SettingsAction("Choose a computer", Icons.Default.Computer, onClick = onChooseComputer)
                            SettingsAction("Check for updates", Icons.Default.SystemUpdate, onClick = onCheckUpdates)
                            SettingsAction("Source code · AGPL-3.0", Icons.Default.Code) {
                                uriHandler.openUri("https://github.com/master-x9/MacDeck/releases")
                            }
                            SettingsAction("Reset pairing", Icons.Default.LinkOff, MaterialTheme.colorScheme.error) {
                                showConfirmReset = true
                            }
                        }
                    }
                    Column(Modifier.verticalScroll(rememberScrollState()).padding(vertical = 10.dp)) {
                        if (wide) Row(horizontalArrangement = Arrangement.spacedBy(24.dp)) {
                            Box(Modifier.weight(1.15f)) { fields() }
                            Box(Modifier.weight(1f)) { actions() }
                        } else {
                            fields()
                            HorizontalDivider(Modifier.padding(vertical = 14.dp), color = Color.White.copy(0.1f))
                            actions()
                        }
                    }
                }
            }
        }
    }

    if (showConfirmReset) {
        AlertDialog(
            onDismissRequest = { showConfirmReset = false },
            title = { Text("Confirm Reset") },
            text = { Text("This removes remembered pairing codes. Pair again from Devices on your computer.") },
            confirmButton = {
                TextButton(onClick = {
                    onReset()
                    showConfirmReset = false
                }) {
                    Text("Reset", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                TextButton(onClick = { showConfirmReset = false }) {
                    Text("Cancel")
                }
            }
        )
    }
}

@Composable
private fun SettingsAction(text: String, icon: androidx.compose.ui.graphics.vector.ImageVector,
    color: Color = Color.White, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clip(RoundedCornerShape(10.dp))
        .clickable(role = Role.Button, onClick = onClick).padding(horizontal = 8.dp, vertical = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, Modifier.size(21.dp), tint = if (color == Color.White) SecondaryText else color)
        Text(text, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = color)
    }
}

@Composable
internal fun CompareCode(state: AppUiState.EnterPairingCode, confirm: () -> Unit, cancel: () -> Unit) {
    AlertDialog(
        onDismissRequest = cancel,
        title = { Text("Do the codes match?") },
        text = {
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(requireNotNull(state.digits), fontSize = 38.sp, letterSpacing = 4.sp,
                    fontWeight = FontWeight.SemiBold, maxLines = 1)
                Text(if (state.confirmed) "Confirm on your computer." else "Check all six digits on ${state.hostName}.",
                    textAlign = TextAlign.Center)
            }
        },
        confirmButton = { if (!state.confirmed) Button(onClick = confirm) { Text("Codes match") } },
        dismissButton = { TextButton(onClick = cancel) { Text(if (state.confirmed) "Cancel" else "Don’t match") } }
    )
}
