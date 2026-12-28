package com.example.macdeck

import android.app.AlertDialog
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import androidx.core.content.edit
import androidx.core.net.toUri
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.net.URL
import java.security.MessageDigest

private const val RELEASES = "https://github.com/master-x9/MacDeck/releases/"

@Suppress("DEPRECATION")
internal fun MainActivity.checkForAppUpdate(manual: Boolean = false): kotlinx.coroutines.Job = lifecycleScope.launch {
    if (packageName.endsWith(".preview")) {
        if (manual) updateMessage("Get preview builds from the MacDeck release page.")
        return@launch
    }
    val release = withContext(Dispatchers.IO) {
        runCatching {
            val connection = URL(RELEASES + "latest/download/android-update.json").openConnection()
            connection.connectTimeout = 10000
            connection.readTimeout = 10000
            connection.getInputStream().bufferedReader().use { JSONObject(it.readText()) }
        }.getOrNull()
    }
    if (release == null) {
        if (manual && !isFinishing) updateMessage("Could not check for updates. Try again later.")
        return@launch
    }
    val installed = packageManager.getPackageInfo(packageName, PackageManager.GET_SIGNATURES)
    val code = release.optInt("versionCode")
    val tag = release.optString("tag")
    val digest = release.optString("sha256")
    if (code <= installed.versionCode) {
        if (manual && !isFinishing) updateMessage("MacDeck ${installed.versionName} is up to date.")
        return@launch
    }
    if (!Regex("[A-Za-z0-9._-]+").matches(tag) ||
        !Regex("[0-9a-f]{64}").matches(digest) || isFinishing) return@launch
    val prefs = getSharedPreferences("updates", android.content.Context.MODE_PRIVATE)
    if (!manual && prefs.getInt("later", 0) == code && System.currentTimeMillis() - prefs.getLong("dismissed", 0) < 86400000L) return@launch
    AlertDialog.Builder(this@checkForAppUpdate)
        .setTitle("MacDeck " + release.optString("versionName") + " is available")
        .setMessage(release.optString("notes"))
        .setNegativeButton("Later") { _, _ -> prefs.edit { putInt("later", code).putLong("dismissed", System.currentTimeMillis()) } }
        .setPositiveButton("Download update") { _, _ ->
            lifecycleScope.launch {
                if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
                    requestUpdatePermission(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, "package:$packageName".toUri()))
                    return@launch
                }
                val progress = AlertDialog.Builder(this@checkForAppUpdate)
                    .setMessage("Downloading MacDeck…").setCancelable(false).show()
                try {
                    val apk = withContext(Dispatchers.IO) {
                        val dir = File(cacheDir, "updates").apply { mkdirs() }
                        val file = File.createTempFile("MacDeck-", ".apk", dir)
                        try {
                            val hash = MessageDigest.getInstance("SHA-256")
                            val connection = URL(RELEASES + "download/" + tag + "/MacDeck.apk").openConnection()
                            connection.connectTimeout = 15000
                            connection.readTimeout = 30000
                            connection.getInputStream().use { input ->
                                file.outputStream().use { output ->
                                    java.security.DigestInputStream(input, hash).copyTo(output)
                                }
                            }
                            require(hash.digest().joinToString("") { "%02x".format(it) } == digest)
                            val archive = packageManager.getPackageArchiveInfo(file.path, PackageManager.GET_SIGNATURES)
                            require(archive != null && archive.packageName == packageName && archive.versionCode == code &&
                                archive.signatures?.toSet() == installed.signatures?.toSet())
                            dir.listFiles()?.filter { it != file && it.lastModified() < System.currentTimeMillis()-86400000L }?.forEach { it.delete() }
                            file
                        } catch (e: Exception) { file.delete(); throw e }
                    }
                    val uri = FileProvider.getUriForFile(this@checkForAppUpdate, "$packageName.updates", apk)
                    startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/vnd.android.package-archive")
                        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
                } catch (e: kotlinx.coroutines.CancellationException) {
                    throw e
                } catch (e: Exception) {
                    AlertDialog.Builder(this@checkForAppUpdate).setMessage("The update could not be installed. Try again later.").setPositiveButton("OK", null).show()
                } finally { if (!isDestroyed) progress.dismiss() }
            }
        }.show()
}


internal fun MainActivity.showReleaseNotes(after: () -> Unit) {
    val info = packageManager.getPackageInfo(packageName, 0)
    val prefs = getSharedPreferences("updates", android.content.Context.MODE_PRIVATE)
    if (info.firstInstallTime == info.lastUpdateTime || prefs.getString("notesSeen", null) == info.versionName) {
        after()
        return
    }
    AlertDialog.Builder(this)
        .setTitle("What’s new in MacDeck ${info.versionName}")
        .setMessage(
            "Choose 10, 15 or 20 keys in Settings. Tap the page name to switch pages.\n\n" +
                "In the desktop editor, use Tools to add live readings, mixer controls and a trackpad. " +
                "Drag a dial or slider vertically to adjust volume. Tap it to mute or restore.\n\n" +
                "A hand on a key means it has extra gestures. Assign them in the desktop key editor."
        )
        .setPositiveButton("Done") { _, _ ->
            prefs.edit { putString("notesSeen", info.versionName) }
            after()
        }
        .setCancelable(false)
        .show()
}

private fun MainActivity.updateMessage(message: String) {
    AlertDialog.Builder(this).setMessage(message).setPositiveButton("OK", null).show()
}
