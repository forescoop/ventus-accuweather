package org.forescoop.ventus.accuweather

import com.google.gson.Gson
import com.google.gson.GsonBuilder
import com.google.gson.JsonObject
import org.forescoop.ventus.data.location.ForecastLocations
import org.forescoop.ventus.data.model.Forecast
import org.forescoop.ventus.data.model.ForecastDeserializer
import org.forescoop.ventus.data.model.SpotForecast
import org.forescoop.ventus.data.model.SpotForecastDeserializer
import org.forescoop.ventus.data.model.TimeWeather
import org.forescoop.ventus.data.model.TimeWeatherDeserializer
import java.util.Locale

class AccuWeatherRepository(private val client: AccuWeatherClient = AccuWeatherClient()) {

    val usage: AccuWeatherUsage get() = client.usage

    suspend fun forecast(
        apiKey: String?,
        latitude: Double,
        longitude: Double,
        name: String? = null,
        country: String? = null,
        spotId: String? = null,
        timeZone: String? = null,
        language: String = Locale.getDefault().language.ifEmpty { "en" }
    ): SpotForecast {
        val key = apiKey?.trim()?.takeIf { it.isNotEmpty() } ?: throw AccuWeatherMissingKeyException()
        val place = client.location(latitude, longitude, language, key)
        val hourly = client.hourly(place.key, language, key)
        val json = AccuWeatherTranslator.spotForecastJson(
            hourly,
            spotId ?: ForecastLocations.coordinateId(latitude, longitude),
            name?.takeIf { it.isNotEmpty() } ?: place.name,
            country ?: place.country,
            latitude,
            longitude,
            place.elevation,
            timeZone ?: place.timeZone
        ) ?: throw AccuWeatherException(null, "No forecast data for this location")
        return spotForecast(json)
    }

    companion object {
        val gson: Gson = GsonBuilder()
            .registerTypeAdapter(TimeWeather::class.java, TimeWeatherDeserializer())
            .registerTypeAdapter(Forecast::class.java, ForecastDeserializer())
            .registerTypeAdapter(SpotForecast::class.java, SpotForecastDeserializer())
            .create()

        fun spotForecast(json: JsonObject): SpotForecast = gson.fromJson(json, SpotForecast::class.java)
    }
}
