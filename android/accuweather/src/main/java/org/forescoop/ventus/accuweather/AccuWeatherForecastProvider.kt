package org.forescoop.ventus.accuweather

import android.content.Context
import org.forescoop.ventus.data.model.SpotForecast
import org.forescoop.ventus.data.provider.ForecastLocation
import org.forescoop.ventus.data.provider.ForecastModelInfo
import org.forescoop.ventus.data.provider.ForecastProvider

class AccuWeatherForecastProvider(
    private val apiKey: () -> String?,
    private val repository: AccuWeatherRepository = AccuWeatherRepository()
) : ForecastProvider {
    override val id = ID
    override val name = "AccuWeather"
    override val shortName = "AW"
    override val models = AccuWeatherModel.catalog.map { ForecastModelInfo(it.id, it.name, it.provider, it.summary) }
    override val defaultModelIds = AccuWeatherModel.defaultModels

    override suspend fun forecast(location: ForecastLocation, modelIds: List<String>): SpotForecast =
        repository.forecast(apiKey(), location.latitude, location.longitude, location.name, location.country, location.spotId, location.timeZone)

    override suspend fun searchPlaces(query: String, languageCode: String): List<ForecastLocation> =
        throw AccuWeatherException(null, "AccuWeather place search is not used")

    val callsThisMonth: Int get() = repository.usage.callsThisMonth
    val monthlyLimit: Int get() = repository.usage.monthlyLimit
    val remainingFromServer: Int? get() = repository.usage.remainingFromServer

    companion object {
        const val ID = "accuweather"
        const val ATTRIBUTION = "Data from AccuWeather"
        const val ATTRIBUTION_URL = "https://www.accuweather.com"
        const val API_KEY_URL = "https://developer.accuweather.com"
        val LOGO: Int = R.drawable.accuweather_logo
        val LOGO_STACKED: Int = R.drawable.accuweather_logo_stacked

        fun create(context: Context, apiKey: () -> String?): AccuWeatherForecastProvider =
            AccuWeatherForecastProvider(
                apiKey,
                AccuWeatherRepository(AccuWeatherClient(usage = AccuWeatherUsage(SharedPreferencesAccuWeatherUsageStore.from(context))))
            )
    }
}
