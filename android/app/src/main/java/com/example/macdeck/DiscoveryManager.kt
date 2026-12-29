package com.example.macdeck

import android.content.Context
import android.net.ConnectivityManager
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.annotation.RequiresApi
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import java.net.Inet4Address
import java.net.InetAddress

/** One discovery session owns all of its callbacks, including late results after a rescan. */
class DiscoveryManager(
    context: Context,
    private val onServiceFound: (String) -> Unit,
    private val onServiceResolved: (DiscoveredMac) -> Unit,
    private val onServiceLost: (String) -> Unit,
    private val onFailure: () -> Unit
) {
    private val manager = context.getSystemService(Context.NSD_SERVICE) as NsdManager
    private val connectivity = context.getSystemService(ConnectivityManager::class.java)
    private val wifi = context.applicationContext.getSystemService(WifiManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private var current: Search? = null

    fun startDiscovery() {
        if (current != null) return
        val search = Search()
        current = search
        search.start()
        try {
            manager.discoverServices("_macdeck._tcp.", NsdManager.PROTOCOL_DNS_SD, search)
        } catch (_: RuntimeException) {
            search.stopBonjour()
        }
    }

    fun stopDiscovery() {
        val search = current ?: return
        current = null
        search.close()
        runCatching { manager.stopServiceDiscovery(search) }
    }

    private inner class Search : NsdManager.DiscoveryListener {
        private val registrations = mutableMapOf<String, () -> Unit>()
        private val queue = ArrayDeque<NsdServiceInfo>()
        private var resolving = false
        private var broadcasts: Job? = null
        private var multicast: WifiManager.MulticastLock? = null
        private val expired = mutableMapOf<String, Runnable>()
        private val timeout = Runnable { if (current === this) onFailure() }

        fun start() {
            multicast = runCatching { wifi?.createMulticastLock("MacDeck:Discovery")?.apply { acquire() } }.getOrNull()
            main.postDelayed(timeout, 8000)
            if (connectivity != null) broadcasts = CoroutineScope(Dispatchers.IO).launch {
                LanDiscovery.search(connectivity) { mac -> dispatch { broadcastReceived(mac) } }
            }
        }

        private fun broadcastReceived(mac: DiscoveredMac) {
            val key = mac.serviceName
            expired.remove(key)?.let(main::removeCallbacks)
            val stale = Runnable {
                expired.remove(key)
                if (current === this) onServiceLost(key)
            }
            expired[key] = stale
            main.postDelayed(stale, 13000)
            resolved(mac)
        }

        private fun resolved(mac: DiscoveredMac) {
            main.removeCallbacks(timeout)
            onServiceResolved(mac)
        }

        private fun dispatch(block: () -> Unit) {
            main.post { if (current === this) block() }
        }

        fun close() {
            broadcasts?.cancel()
            main.removeCallbacks(timeout)
            expired.values.forEach(main::removeCallbacks)
            expired.clear()
            stopBonjour()
        }

        fun stopBonjour() {
            multicast?.release()
            multicast = null
            registrations.values.forEach { it() }
            registrations.clear()
            queue.clear()
        }

        override fun onDiscoveryStarted(type: String) = Unit
        override fun onDiscoveryStopped(type: String) = dispatch { stopBonjour() }
        override fun onStartDiscoveryFailed(type: String, error: Int) = dispatch { stopBonjour() }
        override fun onStopDiscoveryFailed(type: String, error: Int) = Unit

        override fun onServiceFound(info: NsdServiceInfo) = dispatch {
            val name = info.serviceName
            if (name in registrations) return@dispatch
            this@DiscoveryManager.onServiceFound(name)
            if (Build.VERSION.SDK_INT >= 34) watch(info) else enqueue(info)
        }

        override fun onServiceLost(info: NsdServiceInfo) = dispatch {
            registrations.remove(info.serviceName)?.invoke()
            onServiceLost(info.serviceName)
        }

        @RequiresApi(34)
        private fun watch(info: NsdServiceInfo) {
            val name = info.serviceName
            lateinit var cancel: () -> Unit
            fun active() = current === this && registrations[name] === cancel
            val callback = object : NsdManager.ServiceInfoCallback {
                override fun onServiceUpdated(update: NsdServiceInfo) {
                    if (!active()) return
                    val addresses = update.hostAddresses
                    publish(name, update, addresses.firstOrNull { it is Inet4Address } ?: addresses.firstOrNull())
                }
                override fun onServiceLost() {
                    if (active()) this@DiscoveryManager.onServiceLost(name)
                }
                override fun onServiceInfoCallbackRegistrationFailed(error: Int) {
                    if (active()) enqueue(info)
                }
                override fun onServiceInfoCallbackUnregistered() = Unit
            }
            cancel = { runCatching { manager.unregisterServiceInfoCallback(callback) } }
            registrations[name] = cancel
            try {
                manager.registerServiceInfoCallback(info, { main.post(it) }, callback)
            } catch (_: RuntimeException) {
                enqueue(info)
            }
        }

        private fun enqueue(info: NsdServiceInfo) {
            registrations[info.serviceName] = { queue.remove(info) }
            queue.addLast(info)
            resolveNext()
        }

        // Older Android resolvers can reject overlapping requests. Drain one at a time.
        @Suppress("DEPRECATION")
        private fun resolveNext() {
            if (resolving) return
            val info = queue.removeFirstOrNull() ?: return
            val registration = registrations[info.serviceName]
            resolving = true
            fun finish(result: NsdServiceInfo?) = dispatch {
                resolving = false
                if (registrations[info.serviceName] === registration) {
                    if (result != null) publish(info.serviceName, result, result.host)
                    else registrations.remove(info.serviceName)
                }
                resolveNext()
            }
            try {
                manager.resolveService(info, object : NsdManager.ResolveListener {
                    override fun onResolveFailed(service: NsdServiceInfo, error: Int) = finish(null)
                    override fun onServiceResolved(service: NsdServiceInfo) = finish(service)
                })
            } catch (_: RuntimeException) {
                finish(null)
            }
        }

        private fun publish(name: String, info: NsdServiceInfo, address: InetAddress?) {
            val host = address?.hostAddress?.substringBefore('%') ?: return
            if (info.port !in 1..65535) return
            fun attribute(key: String) = info.attributes[key]?.toString(Charsets.UTF_8)?.takeIf { it.isNotBlank() }
            resolved(DiscoveredMac(attribute("name") ?: name, attribute("hostId").orEmpty(), host, info.port, name))
        }
    }
}
