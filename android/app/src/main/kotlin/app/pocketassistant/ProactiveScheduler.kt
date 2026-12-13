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
/// The interval is the user's, the proactive store still checks the off hours;
/// WorkManager cannot go faster than 15 minutes.
object ProactiveScheduler {
    private const val NAME = "proactive"
    private const val MINUTES_FLOOR = 15L

    /// Called at startup: keep whatever the user chose last time.
    fun ensure(context: Context) = enqueue(context, null, ExistingPeriodicWorkPolicy.KEEP)

    /// Called when the setting changes: replace the schedule in place.
    fun setInterval(context: Context, minutes: Long) =
        enqueue(context, minutes, ExistingPeriodicWorkPolicy.UPDATE)

    private fun enqueue(
        context: Context,
        minutes: Long?,
        policy: ExistingPeriodicWorkPolicy,
    ) {
        val interval = (minutes ?: 60L).coerceAtLeast(MINUTES_FLOOR)
        val request = PeriodicWorkRequest.Builder(ProactiveWorker::class.java, interval, TimeUnit.MINUTES)
            .setConstraints(
                Constraints.Builder()
                    .setRequiredNetworkType(NetworkType.CONNECTED)
                    .build(),
            )
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 10, TimeUnit.MINUTES)
            .build()
        WorkManager.getInstance(context)
            .enqueueUniquePeriodicWork(NAME, policy, request)
    }
}