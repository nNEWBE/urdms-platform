package com.urdms.agent

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/**
 * Bounded offline ring buffer for structured activity & security log batches.
 * Survives temporary network disconnects and prevents unbounded storage growth.
 */
object ActivityLogBuffer {
    private const val PREFS = "urdms_activity_buf"
    private const val KEY_EVENTS = "events"
    private const val KEY_LAST_USAGE_MS = "lastUsageMs"
    private const val MAX_EVENTS = 400
    private val lock = Any()

    private fun prefs(c: Context) = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun lastUsageTimestamp(c: Context): Long = prefs(c).getLong(KEY_LAST_USAGE_MS, 0L)

    fun setLastUsageTimestamp(c: Context, tsMs: Long) {
        prefs(c).edit().putLong(KEY_LAST_USAGE_MS, tsMs).apply()
    }

    fun append(c: Context, items: List<JSONObject>) {
        if (items.isEmpty()) return
        synchronized(lock) {
            val arr = readArray(c)
            items.forEach { arr.put(it) }
            val trimmed = trimToMax(arr)
            prefs(c).edit().putString(KEY_EVENTS, trimmed.toString()).apply()
        }
    }

    fun peekBatch(c: Context, maxCount: Int = 50): List<JSONObject> = synchronized(lock) {
        val arr = readArray(c)
        val out = ArrayList<JSONObject>(minOf(arr.length(), maxCount))
        for (i in 0 until minOf(arr.length(), maxCount)) {
            arr.optJSONObject(i)?.let { out.add(it) }
        }
        out
    }

    fun dropFirst(c: Context, count: Int) {
        if (count <= 0) return
        synchronized(lock) {
            val arr = readArray(c)
            val next = JSONArray()
            for (i in count until arr.length()) {
                arr.optJSONObject(i)?.let { next.put(it) }
            }
            prefs(c).edit().putString(KEY_EVENTS, next.toString()).apply()
        }
    }

    fun pendingCount(c: Context): Int = synchronized(lock) { readArray(c).length() }

    private fun readArray(c: Context): JSONArray {
        val raw = prefs(c).getString(KEY_EVENTS, "[]") ?: "[]"
        return runCatching { JSONArray(raw) }.getOrElse { JSONArray() }
    }

    private fun trimToMax(arr: JSONArray): JSONArray {
        if (arr.length() <= MAX_EVENTS) return arr
        val next = JSONArray()
        val start = arr.length() - MAX_EVENTS
        for (i in start until arr.length()) {
            arr.optJSONObject(i)?.let { next.put(it) }
        }
        return next
    }
}

