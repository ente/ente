package io.ente.widgets

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.launch

// Keeps a pinned widget up to date while nobody has the app open. An app subclasses it, declares it
// in its manifest with the BIND_JOB_SERVICE permission, and calls keepRefreshing whenever a widget
// is pinned or removed or what it shows starts or stops needing a refresh.
public abstract class WidgetRefreshService : JobService() {
    private val scope = MainScope()
    private var run: Job? = null

    // Runs on the main thread, and is cancelled when the system stops the job.
    protected abstract suspend fun refresh()

    final override fun onStartJob(params: JobParameters): Boolean {
        run = scope.launch {
            try {
                refresh()
            } finally {
                jobFinished(params, false)
            }
        }
        return true
    }

    final override fun onStopJob(params: JobParameters): Boolean {
        run?.cancel()
        return false
    }
}

public fun Context.pinnedWidgets(provider: Class<out AppWidgetProvider>): IntArray =
    AppWidgetManager.getInstance(this).getAppWidgetIds(ComponentName(this, provider))

public fun Context.keepRefreshing(
    provider: Class<out AppWidgetProvider>,
    service: Class<out WidgetRefreshService>,
    jobID: Int,
    wanted: Boolean,
) {
    val jobs = getSystemService(JobScheduler::class.java)
    if (!wanted || pinnedWidgets(provider).isEmpty()) return jobs.cancel(jobID)
    // Scheduling it again would stop a run that is under way.
    if (jobs.getPendingJob(jobID) != null) return
    jobs.schedule(
        JobInfo.Builder(jobID, ComponentName(this, service))
            .setPeriodic(TimeUnit.HOURS.toMillis(1))
            .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
            .setPersisted(true)
            .build()
    )
}
