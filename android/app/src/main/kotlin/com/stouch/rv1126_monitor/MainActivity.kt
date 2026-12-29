package com.stouch.rv1126_monitor

import android.Manifest
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val handler = Handler(Looper.getMainLooper())
    private var pairingResult: MethodChannel.Result? = null
    private var pairingReceiver: BroadcastReceiver? = null
    private var pairingTimeout: Runnable? = null
    private var platformChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        platformChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "rv1126/platform")
        platformChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "sdkInt" -> result.success(Build.VERSION.SDK_INT)
                "appVersion" -> {
                    @Suppress("DEPRECATION")
                    val version = packageManager.getPackageInfo(packageName, 0).versionName
                    result.success(version)
                }
                "recordingBondState", "requestRecordingPairing" -> {
                    try {
                        val device = recordingDevice(call.argument<String>("address"))
                        if (call.method == "recordingBondState") {
                            // A BR/EDR bond can report BONDED without a usable LE key.
                            // This is a safe preflight, never evidence of LE encryption.
                            result.success(device.bondState)
                        } else {
                            requestPairing(device, result)
                        }
                    } catch (error: SecurityException) {
                        result.error("pair_permission", "需要附近设备权限；未发送录制指令", null)
                    } catch (error: IllegalArgumentException) {
                        result.error("pair_address", "蓝牙设备地址无效；未发送录制指令", null)
                    } catch (error: IllegalStateException) {
                        result.error("pair_unavailable", error.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun recordingDevice(address: String?): BluetoothDevice {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED
        ) {
            throw SecurityException("BLUETOOTH_CONNECT required")
        }
        val adapter = (getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter
            ?: throw IllegalStateException("手机蓝牙不可用；未发送录制指令")
        if (!adapter.isEnabled) throw IllegalStateException("请先开启手机蓝牙；未发送录制指令")
        return adapter.getRemoteDevice(address ?: throw IllegalArgumentException("address missing"))
    }

    private fun requestPairing(device: BluetoothDevice, result: MethodChannel.Result) {
        if (pairingResult != null) {
            result.error("pair_busy", "另一个系统配对请求尚未结束；未发送录制指令", null)
            return
        }
        if (device.bondState == BluetoothDevice.BOND_BONDED) {
            result.success(BluetoothDevice.BOND_BONDED)
            return
        }
        pairingResult = result
        val address = device.address
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action != BluetoothDevice.ACTION_BOND_STATE_CHANGED) return
                val changed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE, BluetoothDevice::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra<BluetoothDevice>(BluetoothDevice.EXTRA_DEVICE)
                }
                try {
                    if (changed?.address != address) return
                    val state = intent.getIntExtra(BluetoothDevice.EXTRA_BOND_STATE, BluetoothDevice.ERROR)
                    Log.i("RV1126Pairing", "System recording bond state=$state")
                    when (state) {
                        BluetoothDevice.BOND_BONDED -> finishPairing(state)
                        BluetoothDevice.BOND_NONE -> finishPairing(
                            errorCode = "pair_failed",
                            message = "系统配对失败/已取消；未发送录制指令。请检查板端手机授权及旧绑定。"
                        )
                    }
                } catch (error: SecurityException) {
                    finishPairing(errorCode = "pair_permission", message = "附近设备权限已撤销；未发送录制指令")
                }
            }
        }
        try {
            // Bluetooth protected broadcasts can originate from a privileged
            // Bluetooth app rather than the system UID. EXPORTED is required.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(receiver, IntentFilter(BluetoothDevice.ACTION_BOND_STATE_CHANGED), Context.RECEIVER_EXPORTED)
            } else {
                registerReceiver(receiver, IntentFilter(BluetoothDevice.ACTION_BOND_STATE_CHANGED))
            }
            pairingReceiver = receiver
            val timeout = Runnable {
                finishPairing(errorCode = "pair_timeout", message = "等待系统配对超时；未发送录制指令。请检查系统蓝牙配对和板端授权。")
            }
            pairingTimeout = timeout
            handler.postDelayed(timeout, 25_000)
            // Register before checking/starting to avoid losing the transition.
            when (device.bondState) {
                BluetoothDevice.BOND_BONDED -> finishPairing(BluetoothDevice.BOND_BONDED)
                BluetoothDevice.BOND_BONDING -> Unit // Await existing system request.
                else -> if (!device.createBond()) {
                    finishPairing(errorCode = "pair_failed", message = "系统无法启动配对；未发送录制指令。请在系统蓝牙设置中配对。")
                }
            }
        } catch (error: SecurityException) {
            finishPairing(errorCode = "pair_permission", message = "需要附近设备权限；未发送录制指令")
        } catch (error: RuntimeException) {
            finishPairing(errorCode = "pair_failed", message = "系统配对请求失败；未发送录制指令：${error.message}")
        }
    }

    private fun finishPairing(state: Int? = null, errorCode: String? = null, message: String? = null) {
        val result = pairingResult ?: return
        pairingResult = null // One completion, even if timeout/broadcast/destroy race.
        pairingTimeout?.let { handler.removeCallbacks(it) }
        pairingTimeout = null
        pairingReceiver?.let {
            try { unregisterReceiver(it) } catch (_: IllegalArgumentException) { }
        }
        pairingReceiver = null
        if (errorCode == null) result.success(state) else result.error(errorCode, message, null)
    }

    override fun onDestroy() {
        finishPairing(errorCode = "pair_cancelled", message = "配对页面已关闭；未发送录制指令。系统配对可能仍在进行，请在系统设置检查。")
        platformChannel?.setMethodCallHandler(null)
        platformChannel = null
        super.onDestroy()
    }
}
