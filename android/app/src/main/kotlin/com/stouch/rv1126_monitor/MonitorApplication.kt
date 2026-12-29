package com.stouch.rv1126_monitor

import android.app.Application
import android.util.Log
import io.reactivex.exceptions.UndeliverableException
import io.reactivex.plugins.RxJavaPlugins
import java.io.IOException
import java.net.SocketException

/**
 * Installs a global RxJava 2 error handler before any BLE stream starts.
 *
 * RxAndroidBle emits BleDisconnectedException (e.g. status 8 GATT_CONN_TIMEOUT)
 * asynchronously from Binder callbacks. When Dart cancels a connection or
 * operation right before that callback arrives, RxJava 2 wraps it in
 * UndeliverableException and forwards it to RxJavaPlugins.onError; without a
 * handler the default behavior crashes the Android process.
 */
class MonitorApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        installRxJavaErrorHandler()
    }

    private fun installRxJavaErrorHandler() {
        RxJavaPlugins.setErrorHandler { throwable ->
            val cause = if (throwable is UndeliverableException) throwable.cause else throwable
            when {
                throwable is UndeliverableException -> {
                    Log.w(TAG, "Swallowed undeliverable RxJava BLE error: ${cause ?: throwable}")
                }
                cause is IOException || cause is SocketException || cause is InterruptedException -> {
                    Log.w(TAG, "Swallowed transient RxJava error: $cause")
                }
                else -> {
                    Log.e(TAG, "Unhandled RxJava error (prevented process crash)", throwable)
                }
            }
        }
    }

    companion object {
        private const val TAG = "RV1126Ble"
    }
}
