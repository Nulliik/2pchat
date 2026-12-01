package com.example.twopchat.logging

import android.util.Log

// Keep inherited mesh diagnostics from logging addresses or packet metadata in Preview.
@Suppress("UNUSED_PARAMETER")
internal object SafeLog {
    fun d(tag: String, msg: String) = Unit
    fun i(tag: String, msg: String) = Unit
    fun w(tag: String, msg: String, error: Throwable? = null) { Log.w(tag, error?.javaClass?.simpleName ?: "Mesh warning") }
    fun e(tag: String, msg: String, error: Throwable? = null) { Log.e(tag, error?.javaClass?.simpleName ?: "Mesh error") }
}
