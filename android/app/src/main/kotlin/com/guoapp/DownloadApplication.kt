package com.guoapp

import android.app.Application
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import com.pravera.flutter_foreground_task.FlutterForegroundTaskLifecycleListener
import com.pravera.flutter_foreground_task.FlutterForegroundTaskPlugin
import com.pravera.flutter_foreground_task.FlutterForegroundTaskStarter
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

internal fun Context.downloadNetworkType(): String {
    val connectivity = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return "none"
    val network = connectivity.activeNetwork ?: return "none"
    val capabilities = connectivity.getNetworkCapabilities(network) ?: return "none"
    return when {
        capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
        capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
        capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
        else -> "other"
    }
}

class DownloadApplication : Application(), FlutterForegroundTaskLifecycleListener {
    private var deviceChannel: MethodChannel? = null

    override fun onCreate() {
        super.onCreate()
        FlutterForegroundTaskPlugin.addTaskLifecycleListener(this)
    }

    override fun onEngineCreate(flutterEngine: FlutterEngine?) {
        deviceChannel?.setMethodCallHandler(null)
        deviceChannel = null
        val messenger = flutterEngine?.dartExecutor?.binaryMessenger ?: return
        deviceChannel = MethodChannel(messenger, "duanju/device").also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "networkType") {
                    result.success(downloadNetworkType())
                } else {
                    result.notImplemented()
                }
            }
        }
    }

    override fun onEngineWillDestroy() {
        deviceChannel?.setMethodCallHandler(null)
        deviceChannel = null
    }

    override fun onTaskStart(starter: FlutterForegroundTaskStarter) = Unit
    override fun onTaskRepeatEvent() = Unit
    override fun onTaskDestroy() = Unit
}
