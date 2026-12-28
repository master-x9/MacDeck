package com.example.macdeck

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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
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
import com.example.macdeck.ui.theme.MacDeckTheme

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
        showReleaseNotes { checkForAppUpdate() }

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
            MacDeckTheme(darkTheme = true) {
                val uiState by viewModel.uiState.collectAsState()
                var showSettings by remember { mutableStateOf(false) }

                Surface(
                    modifier = Modifier.fillMaxSize(),
                    color = Color.Black
                ) {
                    Box(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.displayCutout)) {
                        when (val state = uiState) {
                            is AppUiState.Searching -> {
                                InfoScreen("Searching for computers…", "Open MacDeck or WinDeck on the same Wi-Fi.")
                            }
                            is AppUiState.EnterAddress -> AddressDialog(state, viewModel::connectToMac, viewModel::chooseAnotherComputer)
                            is AppUiState.DiscoveryFailed -> {
                                Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.Center) {
                                    Text("Couldn’t search this network.", color = Color.White)
                                    TextButton(onClick = viewModel::startDiscovery) { Text("Try again") }
                                }
                            }
                            is AppUiState.SelectingMac -> {
                                MacPickerScreen(
                                    macs = state.macs,
                                    onSelect = { mac -> viewModel.connectToMac(mac) }
                                )
                            }
                            is AppUiState.Connecting -> {
                                InfoScreen("Connecting to ${state.hostName}...", "")
                            }
                            is AppUiState.PairingPending -> {
                                InfoScreen(
                                    "Choose this phone on ${state.hostName}",
                                    "Open Devices on the computer and select this phone."
                                )
                            }
                            is AppUiState.EnterPairingCode -> {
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
                                InfoScreen("Pairing unsuccessful", "Select this phone again in Devices and scan the new QR.")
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
                                    state.isLocked -> FullScreenGrid(
                                        LockedPage.page, 2, images, enabled = !state.isDisconnected,
                                        onTileClick = { index, _ ->
                                            view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                                            viewModel.triggerLockedSlot(index, ::authenticateThenUnlock)
                                        }
                                    )
                                    state.pages.isEmpty() -> InfoScreen("Loading pages…", "")
                                    else -> DeckPager(
                                        state, viewModel.gridRows, images,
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
                        if (searching || uiState is AppUiState.Connecting || uiState is AppUiState.PairingPending) {
                            TextButton(
                                onClick = if (searching) viewModel::enterAddress else viewModel::chooseAnotherComputer,
                                modifier = Modifier.align(Alignment.BottomStart).padding(16.dp)
                            ) { Text(if (searching) "Connect by IP" else "Cancel", color = Color.White) }
                        }
                        val paired = uiState as? AppUiState.Paired
                        val locked = paired?.isLocked == true
                        LaunchedEffect(locked) { if (locked) showSettings = false }
                        if (uiState !is AppUiState.EnterAddress && uiState !is AppUiState.EnterPairingCode &&
                            (paired == null || (!locked && paired.pages.isEmpty()))) {
                            IconButton(
                                onClick = { showSettings = true },
                                modifier = Modifier.align(Alignment.BottomEnd).padding(16.dp)
                                    .background(Color(0xCC2C2C2E), CircleShape)
                            ) {
                                Icon(Icons.Default.Settings, "Settings", tint = Color.White)
                            }
                        }

                        if (showSettings && !locked && uiState !is AppUiState.EnterPairingCode && uiState !is AppUiState.EnterAddress) {
                            SettingsDialog(
                                currentName = viewModel.deviceName,
                                currentGridRows = viewModel.gridRows,
                                onDismiss = { showSettings = false },
                                onCheckUpdates = {
                                    showSettings = false
                                    checkForAppUpdate(manual = true)
                                },
                                onChooseComputer = {
                                    showSettings = false
                                    viewModel.chooseAnotherComputer()
                                },
                                onSave = { newName, newRows ->
                                    viewModel.updateSettings(newName, newRows)
                                    showSettings = false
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
            color = Color.Gray,
            fontSize = 14.sp
        )
        Spacer(modifier = Modifier.height(36.dp))

        macs.forEach { mac ->
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 6.dp)
                    .clip(RoundedCornerShape(16.dp))
                    .background(Color(0xFF1C1C1E))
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
                            color = Color.Gray,
                            fontSize = 13.sp
                        )
                    }
                }
            }
        }
    }
}

@Composable
fun InfoScreen(title: String, subtitle: String) {
    val infiniteTransition = rememberInfiniteTransition(label = "pulse")
    val alpha by infiniteTransition.animateFloat(
        initialValue = 0.3f,
        targetValue = 1f,
        animationSpec = infiniteRepeatable(
            animation = tween(1200, easing = LinearEasing),
            repeatMode = RepeatMode.Reverse
        ),
        label = "pulse"
    )

    Column(
        modifier = Modifier.fillMaxSize(),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center
    ) {
        Box(contentAlignment = Alignment.Center) {
            CircularProgressIndicator(
                color = Color.White,
                strokeWidth = 2.dp,
                modifier = Modifier
                    .size(64.dp)
                    .graphicsLayer { this.alpha = alpha }
            )
            Box(
                modifier = Modifier
                    .size(32.dp)
                    .clip(CircleShape)
                    .background(Color.White.copy(alpha = 0.1f))
            )
        }
        Spacer(modifier = Modifier.height(32.dp))
        Text(
            text = title,
            color = Color.White,
            fontSize = 22.sp,
            fontWeight = FontWeight.Bold,
            letterSpacing = 0.5.sp
        )
        if (subtitle.isNotEmpty()) {
            Spacer(modifier = Modifier.height(12.dp))
            Text(
                text = subtitle,
                color = Color.Gray,
                fontSize = 15.sp,
                fontWeight = FontWeight.Normal
            )
        }
    }
}

@Composable
fun SettingsDialog(
    currentName: String,
    currentGridRows: Int,
    onDismiss: () -> Unit,
    onSave: (String, Int) -> Unit,
    onReset: () -> Unit,
    onCheckUpdates: () -> Unit,
    onChooseComputer: () -> Unit
) {
    var name by remember { mutableStateOf(currentName) }
    var gridRows by remember { mutableIntStateOf(currentGridRows) }
    var showConfirmReset by remember { mutableStateOf(false) }
    val uriHandler = LocalUriHandler.current

    AlertDialog(
        onDismissRequest = onDismiss,
        shape = RoundedCornerShape(28.dp),
        containerColor = Color(0xFF1C1C1E),
        title = { Text("Settings", fontWeight = FontWeight.Bold, color = Color.White) },
        text = {
            Column(modifier = Modifier.imePadding().verticalScroll(rememberScrollState())) {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it.take(64) },
                    label = { Text("Device Name") },
                    singleLine = true,
                    colors = OutlinedTextFieldDefaults.colors(
                        focusedTextColor = Color.White,
                        unfocusedTextColor = Color.White,
                        focusedBorderColor = Color.White,
                        unfocusedBorderColor = Color.Gray,
                        focusedLabelColor = Color.White,
                        unfocusedLabelColor = Color.Gray
                    ),
                    modifier = Modifier.fillMaxWidth()
                )
                Spacer(modifier = Modifier.height(16.dp))
                Text("Keys per page", color = Color.LightGray, fontSize = 14.sp)
                Spacer(modifier = Modifier.height(8.dp))
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    listOf(2, 3, 4).forEach { rows ->
                        FilterChip(
                            selected = gridRows == rows,
                            onClick = { gridRows = rows },
                            label = { Text("${rows * 5}") },
                            colors = FilterChipDefaults.filterChipColors(
                                selectedContainerColor = Color.White.copy(alpha = 0.2f),
                                selectedLabelColor = Color.White,
                                labelColor = Color.Gray
                            )
                        )
                    }
                }
                Spacer(modifier = Modifier.height(12.dp))
                Text("Hidden keys stay saved when you shrink the grid.", style = MaterialTheme.typography.bodySmall, color = Color.LightGray)
                TextButton(onClick = onChooseComputer) { Text("Choose a computer") }
                TextButton(onClick = onCheckUpdates) { Text("Check for updates") }
                TextButton(onClick = { uriHandler.openUri("https://github.com/master-x9/MacDeck/releases") }) {
                    Text("Source code · AGPL-3.0")
                }
                Button(
                    onClick = { showConfirmReset = true },
                    modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(12.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFFF3B30).copy(alpha = 0.2f), contentColor = Color(0xFFFF453A))
                ) {
                    Text("Reset Pairing", fontWeight = FontWeight.SemiBold)
                }
            }
        },
        confirmButton = {
            TextButton(enabled = name.isNotBlank() && name.length <= 64, onClick = { onSave(name, gridRows) }) {
                Text("Save", fontWeight = FontWeight.Bold, color = Color.White)
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text("Cancel", color = Color.Gray)
            }
        }
    )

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
