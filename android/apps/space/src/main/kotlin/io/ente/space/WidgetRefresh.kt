package io.ente.space

import io.ente.widgets.WidgetRefreshService
import io.ente.widgets.keepRefreshing

private const val JobID = 1

class WidgetRefresh : WidgetRefreshService() {
    override suspend fun refresh() {
        val app = application as SpaceApp
        app.account.refreshWidget()
    }

    companion object {
        internal fun keep(app: SpaceApp) {
            app.keepRefreshing(
                SpaceWidget::class.java,
                WidgetRefresh::class.java,
                JobID,
                wanted = app.hasWidgetFriends,
            )
        }
    }
}
