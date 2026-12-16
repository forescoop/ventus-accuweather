package org.forescoop.ventus.accuweather

import com.google.gson.JsonArray
import com.google.gson.JsonElement
import com.google.gson.JsonParser
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.IOException
import java.io.InterruptedIOException
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

open class AccuWeatherException(val statusCode: Int?, message: String) : IOException(message)

class AccuWeatherMissingKeyException : AccuWeatherException(null, "No AccuWeather API key")

data class AccuWeatherResponse(val code: Int, val body: String, val expires: String? = null, val remaining: Int? = null)

class AccuWeatherCache {
    data class Entry(val body: String, val expiresMillis: Long)

    private val forecasts = ConcurrentHashMap<String, Entry>()
    private val locations = ConcurrentHashMap<String, Entry>()

    fun forecast(url: String, now: Long): String? {
        val entry = forecasts[url] ?: return null
        if (entry.expiresMillis <= now) {
            forecasts.remove(url, entry)
            return null
        }
        return entry.body
    }

    fun storeForecast(url: String, body: String, expiresMillis: Long?, now: Long) {
        forecasts.entries.removeIf { it.value.expiresMillis <= now }
        forecasts[url] = Entry(body, forecastExpiry(expiresMillis, now))
    }

    fun location(coordinate: String, now: Long): String? = locations[coordinate]?.takeIf { it.expiresMillis > now }?.body

    fun storeLocation(coordinate: String, body: String, now: Long) {
        locations[coordinate] = Entry(body, now + LOCATION_LIFETIME_MILLIS)
    }

    fun clear() {
        forecasts.clear()
        locations.clear()
    }

    companion object {
        const val MINIMUM_FORECAST_LIFETIME_MILLIS = 60 * 60 * 1000L
        const val MAXIMUM_FORECAST_LIFETIME_MILLIS = 14 * 24 * 3600 * 1000L
        const val LOCATION_LIFETIME_MILLIS = 90 * 24 * 3600 * 1000L

        val shared = AccuWeatherCache()

        fun forecastExpiry(expiresMillis: Long?, now: Long): Long =
            now + ((expiresMillis ?: now) - now).coerceIn(MINIMUM_FORECAST_LIFETIME_MILLIS, MAXIMUM_FORECAST_LIFETIME_MILLIS)
    }
}

open class AccuWeatherClient(
    private val http: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(20, TimeUnit.SECONDS)
        .readTimeout(20, TimeUnit.SECONDS)
        .build(),
    private val cache: AccuWeatherCache = AccuWeatherCache.shared,
    val usage: AccuWeatherUsage = AccuWeatherUsage(),
    private val clock: () -> Long = System::currentTimeMillis,
    private val retryDelaysMillis: List<Long> = listOf(1_000, 3_000)
) {
    suspend fun location(latitude: Double, longitude: Double, language: String, apiKey: String): AccuWeatherTranslator.Location {
        val coordinate = AccuWeatherTranslator.coordinateKey(latitude, longitude)
        cache.location(coordinate, clock())?.let { body ->
            runCatching { location(body) }.getOrNull()?.let { return it }
        }
        val body = fetch(AccuWeatherTranslator.geopositionUrl(latitude, longitude, language), apiKey).body
        val place = location(body)
        cache.storeLocation(coordinate, body, clock())
        return place
    }

    suspend fun hourly(locationKey: String, language: String, apiKey: String): JsonArray {
        val fingerprint = AccuWeatherUsage.fingerprint(apiKey)
        val known = usage.planHours(fingerprint)
        val candidates = AccuWeatherTranslator.HOURLY_LENGTHS.filter { known == null || it <= known }
        for (hours in candidates) {
            val url = AccuWeatherTranslator.hourlyUrl(locationKey, hours, language)
            val key = url.toString()
            cache.forecast(key, clock())?.let { return parseArray(it) }
            val response = try {
                fetch(url, apiKey)
            } catch (e: AccuWeatherException) {
                if (e.statusCode == 403) continue
                throw e
            }
            val items = parseArray(response.body)
            cache.storeForecast(key, response.body, httpDate(response.expires), clock())
            usage.storePlanHours(hours, fingerprint)
            return items
        }
        throw AccuWeatherException(403, "No hourly forecast in this AccuWeather plan")
    }

    suspend fun fetch(url: HttpUrl, apiKey: String): AccuWeatherResponse {
        val fingerprint = AccuWeatherUsage.fingerprint(apiKey)
        return retrying {
            usage.reserveCall(fingerprint)
            val response = send(url, apiKey)
            response.remaining?.let { usage.recordRemaining(it, fingerprint) }
            if (response.code !in 200..299) throw AccuWeatherException(response.code, message(response.code))
            response
        }
    }

    private suspend fun retrying(operation: suspend () -> AccuWeatherResponse): AccuWeatherResponse {
        var attempt = 0
        while (true) {
            try {
                return operation()
            } catch (e: AccuWeatherException) {
                if (!isRetryable(e.statusCode) || attempt >= retryDelaysMillis.size) throw e
            } catch (e: InterruptedIOException) {
                if (attempt >= retryDelaysMillis.size) throw e
            }
            delay(retryDelaysMillis[attempt++])
        }
    }

    protected open suspend fun send(url: HttpUrl, apiKey: String): AccuWeatherResponse = withContext(Dispatchers.IO) {
        val request = Request.Builder().url(url)
            .header("Authorization", "Bearer $apiKey")
            .header("Accept-Encoding", "gzip,deflate")
            .header("Accept", "application/json")
            .build()
        http.newCall(request).execute().use { response ->
            AccuWeatherResponse(
                response.code, response.body?.string().orEmpty(), response.header("Expires"),
                response.header("RateLimit-Remaining")?.trim()?.toIntOrNull()
            )
        }
    }

    companion object {
        fun isRetryable(statusCode: Int?): Boolean = statusCode == 429 || statusCode in 500..599

        fun message(statusCode: Int): String = when (statusCode) {
            401 -> "AccuWeather rejected the API key"
            403 -> "Not in this AccuWeather plan or over its limit"
            else -> "HTTP $statusCode"
        }

        fun httpDate(text: String?): Long? =
            text?.let { runCatching { ZonedDateTime.parse(it, DateTimeFormatter.RFC_1123_DATE_TIME).toInstant().toEpochMilli() }.getOrNull() }

        fun location(body: String): AccuWeatherTranslator.Location {
            val element = parse(body)
            if (!element.isJsonObject) throw AccuWeatherException(null, "No AccuWeather location here")
            return AccuWeatherTranslator.location(element.asJsonObject) ?: throw AccuWeatherException(null, "No AccuWeather location here")
        }

        fun parseArray(body: String): JsonArray {
            val element = parse(body)
            if (!element.isJsonArray) throw AccuWeatherException(null, "Invalid response")
            return element.asJsonArray
        }

        private fun parse(body: String): JsonElement =
            runCatching { JsonParser.parseString(body) }.getOrNull()?.takeUnless { it.isJsonNull }
                ?: throw AccuWeatherException(null, "Invalid response")
    }
}
