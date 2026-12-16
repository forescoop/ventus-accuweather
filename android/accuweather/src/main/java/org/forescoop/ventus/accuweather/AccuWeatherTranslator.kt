package org.forescoop.ventus.accuweather

import com.google.gson.JsonArray
import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.google.gson.JsonPrimitive
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.forescoop.ventus.data.model.TypeOfWeather
import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.util.Locale
import kotlin.math.acos
import kotlin.math.asin
import kotlin.math.atan
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlin.math.sin
import kotlin.math.tan

object AccuWeatherTranslator {
    const val BASE_URL = "https://dataservice.accuweather.com"
    const val KILOMETERS_PER_HOUR_PER_KNOT = 1.852
    val HOURLY_LENGTHS = listOf(120, 72, 24, 12)

    data class Location(
        val key: String,
        val name: String? = null,
        val country: String? = null,
        val region: String? = null,
        val timeZone: String? = null,
        val latitude: Double? = null,
        val longitude: Double? = null,
        val elevation: Double? = null,
    )

    private val compass = listOf("N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW")

    private fun coordinate(value: Double) = String.format(Locale.US, "%.4f", value)

    fun coordinateKey(latitude: Double, longitude: Double): String = "${coordinate(latitude)},${coordinate(longitude)}"

    fun geopositionUrl(latitude: Double, longitude: Double, language: String): HttpUrl =
        "$BASE_URL/locations/v1/cities/geoposition/search".toHttpUrl().newBuilder()
            .addQueryParameter("q", coordinateKey(latitude, longitude))
            .addQueryParameter("language", language)
            .build()

    fun hourlyUrl(locationKey: String, hours: Int, language: String): HttpUrl {
        require(locationKey.isNotEmpty()) { "Empty location key" }
        return BASE_URL.toHttpUrl().newBuilder()
            .addPathSegments("forecasts/v1/hourly/${hours}hour")
            .addPathSegment(locationKey)
            .addQueryParameter("metric", "true")
            .addQueryParameter("details", "true")
            .addQueryParameter("language", language)
            .build()
    }

    fun location(json: JsonObject): Location? {
        val key = json.get("Key")?.takeIf { it.isJsonPrimitive }?.asString?.takeIf { it.isNotEmpty() } ?: return null
        val position = json.obj("GeoPosition")
        return Location(
            key = key,
            name = json.string("LocalizedName"),
            country = json.obj("Country")?.string("LocalizedName"),
            region = json.obj("AdministrativeArea")?.string("LocalizedName"),
            timeZone = json.obj("TimeZone")?.string("Name"),
            latitude = number(position?.get("Latitude")),
            longitude = number(position?.get("Longitude")),
            elevation = value(position?.obj("Elevation")?.get("Metric")),
        )
    }

    fun spotForecastJson(
        hourly: JsonArray,
        spotId: String = "0",
        name: String? = null,
        country: String? = null,
        latitude: Double? = null,
        longitude: Double? = null,
        altitude: Double? = null,
        timeZone: String? = null,
    ): JsonObject? {
        val steps = hourly.mapNotNull { element ->
            val item = element.takeIf { it.isJsonObject }?.asJsonObject ?: return@mapNotNull null
            val time = timestamp(item) ?: return@mapNotNull null
            time to item
        }
        val start = steps.firstOrNull()?.first ?: return null
        val model = AccuWeatherModel.catalog.first()
        val fields = linkedMapOf<String, JsonObject>()
        fun set(type: TypeOfWeather, hour: Long, value: JsonPrimitive) {
            fields.getOrPut(type.name) { JsonObject() }.add(hour.toString(), value)
        }
        for ((time, item) in steps) {
            val hour = (time - start) / 3600
            if (hour < 0) continue
            val wind = item.obj("Wind")
            value(wind?.get("Speed"))?.let { set(TypeOfWeather.WINDSPD, hour, JsonPrimitive(knots(it))) }
            value(item.obj("WindGust")?.get("Speed"))?.let { set(TypeOfWeather.GUST, hour, JsonPrimitive(knots(it))) }
            number(wind?.obj("Direction")?.get("Degrees"))?.let {
                set(TypeOfWeather.WINDDIR, hour, JsonPrimitive(it))
                set(TypeOfWeather.WINDIRNAME, hour, JsonPrimitive(directionName(it)))
            }
            value(item.get("Temperature"))?.let {
                set(TypeOfWeather.TMP, hour, JsonPrimitive(it))
                set(TypeOfWeather.TMPE, hour, JsonPrimitive(it))
            }
            number(item.get("CloudCover"))?.let { set(TypeOfWeather.TCDC, hour, JsonPrimitive(it.roundToInt())) }
            number(item.get("RelativeHumidity"))?.let { set(TypeOfWeather.RH, hour, JsonPrimitive(it.roundToInt())) }
            value(item.get("TotalLiquid"))?.let { set(TypeOfWeather.APCP1, hour + 1, JsonPrimitive(it)) }
        }
        val wind = fields[TypeOfWeather.WINDSPD.name]
        if (wind == null || wind.size() == 0) return null
        val info = JsonObject().apply {
            addProperty("initstamp", start)
            addProperty("model_name", model.name)
            fields.forEach { (key, value) -> add(key, value) }
        }
        val lat = latitude ?: 0.0
        val lon = longitude ?: 0.0
        val zone = timeZone?.let { runCatching { ZoneId.of(it) }.getOrNull() }
        val startInstant = Instant.ofEpochSecond(start)
        val offsetSeconds = zone?.rules?.getOffset(startInstant)?.totalSeconds ?: ((lon / 15).roundToInt() * 3600)
        return JsonObject().apply {
            addProperty("id_spot", spotId)
            addProperty("spotname", name.orEmpty())
            addProperty("country", country.orEmpty())
            addProperty("lat", lat)
            addProperty("lon", lon)
            addProperty("alt", (altitude ?: 0.0).roundToInt())
            addProperty("gmt_hour_offset", offsetSeconds / 3600)
            add("models", JsonArray().apply { model.id.toIntOrNull()?.let { add(it) } })
            add("forecast", JsonObject().apply { add(model.id, info) })
            if (zone != null) addProperty("tz", timeZone)
            sunTime(true, startInstant, lat, lon, offsetSeconds)?.let { addProperty("sunrise", it) }
            sunTime(false, startInstant, lat, lon, offsetSeconds)?.let { addProperty("sunset", it) }
        }
    }

    fun weatherCode(icon: Int): Int? = when (icon) {
        1, 30, 31, 33 -> 0
        2, 5, 34, 37 -> 1
        3, 4, 35, 36 -> 2
        6, 7, 8, 38 -> 3
        11 -> 45
        12 -> 81
        13, 14, 39, 40 -> 80
        15, 16, 17, 41, 42 -> 95
        18 -> 63
        19 -> 71
        20, 21, 23, 43 -> 85
        22 -> 73
        44 -> 86
        24, 26 -> 67
        25, 29 -> 69
        else -> null
    }

    internal fun timestamp(item: JsonObject): Long? {
        number(item.get("EpochDateTime"))?.let { return it.toLong() }
        val text = item.string("DateTime") ?: return null
        return runCatching { OffsetDateTime.parse(text).toEpochSecond() }.getOrNull()
    }

    internal fun value(measure: JsonElement?): Double? =
        measure?.takeIf { it.isJsonObject }?.asJsonObject?.get("Value")?.let(::number)

    internal fun knots(kilometersPerHour: Double): Double = (kilometersPerHour / KILOMETERS_PER_HOUR_PER_KNOT * 10).roundToLong() / 10.0

    internal fun sunTime(rising: Boolean, instant: Instant, latitude: Double, longitude: Double, offsetSeconds: Int): String? {
        val day = instant.atOffset(ZoneOffset.ofTotalSeconds(offsetSeconds)).dayOfYear
        val radians = Math.PI / 180
        val longitudeHour = longitude / 15
        val t = day + ((if (rising) 6 else 18) - longitudeHour) / 24
        val anomaly = 0.9856 * t - 3.289
        var trueLongitude = anomaly + 1.916 * sin(anomaly * radians) + 0.020 * sin(2 * anomaly * radians) + 282.634
        trueLongitude = ((trueLongitude % 360) + 360) % 360
        var ascension = atan(0.91764 * tan(trueLongitude * radians)) / radians
        ascension = ((ascension % 360) + 360) % 360
        ascension += (floor(trueLongitude / 90) - floor(ascension / 90)) * 90
        ascension /= 15
        val sinDeclination = 0.39782 * sin(trueLongitude * radians)
        val cosDeclination = cos(asin(sinDeclination))
        val cosHour = (cos(90.833 * radians) - sinDeclination * sin(latitude * radians)) / (cosDeclination * cos(latitude * radians))
        if (cosHour < -1 || cosHour > 1) return null
        val hourAngle = (if (rising) 360 - acos(cosHour) / radians else acos(cosHour) / radians) / 15
        val local = hourAngle + ascension - 0.06571 * t - 6.622
        val universal = local - longitudeHour
        val minutes = Math.round(universal * 60 + offsetSeconds / 60.0).toInt()
        val wrapped = ((minutes % 1440) + 1440) % 1440
        return String.format(Locale.US, "%02d:%02d", wrapped / 60, wrapped % 60)
    }

    fun directionName(degrees: Double): String {
        val normalized = ((degrees % 360) + 360) % 360
        return compass[(normalized / 22.5).roundToInt() % compass.size]
    }

    fun number(value: JsonElement?): Double? {
        if (value == null || !value.isJsonPrimitive || !value.asJsonPrimitive.isNumber) return null
        return value.asDouble.takeIf { it.isFinite() }
    }

    private fun JsonObject.obj(key: String): JsonObject? = get(key)?.takeIf { it.isJsonObject }?.asJsonObject
    private fun JsonObject.string(key: String): String? = get(key)?.takeIf { it.isJsonPrimitive }?.asString
}
