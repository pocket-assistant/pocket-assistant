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
/// The run is a heavier background task, so it waits for charging, a healthy
/// battery and a network; the improvement store still decides whether it is due.
object ImprovementScheduler {
    private const val NAME = "improvement"
    private const val INTERVAL_HOURS = 24L

    fun ensure(context: Context) {
        val request = PeriodicWorkRequest.Builder(
            ImprovementWorker::class.java,
            INTERVAL_HOURS,
            TimeUnit.HOURS,
        )
            .setConstraints(
                Constraints.Builder()
                    .setRequiresCharging(true)
                    .setRequiresBatteryNotLow(true)
                    .setRequiredNetworkType(NetworkType.CONNECTED)
                    .build(),
            )
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 10, TimeUnit.MINUTES)
            .build()
        WorkManager.getInstance(context)
            .enqueueUniquePeriodicWork(NAME, ExistingPeriodicWorkPolicy.KEEP, request)
    }
}
