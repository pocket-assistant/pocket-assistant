package app.pocketassistant

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequest
import androidx.work.WorkManager
import java.util.concurrent.TimeUnit

/// One periodic wake-up, persisted by WorkManager across reboots and app kills.
/// The proactive store still decides whether a run is due: this only gives it
/// the chance when the app has been closed for hours.
object ProactiveScheduler {
    private const val NAME = "proactive"

    fun ensure(context: Context) {
        val request = PeriodicWorkRequest.Builder(ProactiveWorker::class.java, 30, TimeUnit.MINUTES)
            .setConstraints(
                Constraints.Builder()
                    .setRequiredNetworkType(NetworkType.CONNECTED)
                    .build(),
            )
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 10, TimeUnit.MINUTES)
            .build()
        WorkManager.getInstance(context)
            .enqueueUniquePeriodicWork(NAME, ExistingPeriodicWorkPolicy.KEEP, request)
    }
}