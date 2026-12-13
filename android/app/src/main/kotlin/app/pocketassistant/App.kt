package app.pocketassistant

import android.app.Application
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugins.GeneratedPluginRegistrant

/// Owns the one Flutter engine so the Dart isolate (and Pi under it) can keep
/// running when the activity is gone. The activity only attaches a view.
class App : Application() {
    override fun onCreate() {
        super.onCreate()
        // Shizuku binds ShizukuUserService in :shizuku with the shell UID. That
        // process needs no engine, plugins or scheduler: starting them there
        // would run a second, privileged copy of the app.
        if (Application.getProcessName() == "$packageName:$SHIZUKU_PROCESS") return
        val engine = FlutterEngine(this)
        GeneratedPluginRegistrant.registerWith(engine)
        RuntimeChannel(this).register(engine)
        BackgroundChannel(this).register(engine)
        ShizukuChannel(this).register(engine.dartExecutor.binaryMessenger)
        UpdateChannel(this).register(engine)
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint.createDefault()
        )
        // Persisted by WorkManager; the run itself decides whether it is due.
        ProactiveScheduler.ensure(this)
    }

    companion object {
        const val ENGINE_ID = "main"

        /// Matches Shizuku.UserServiceArgs.processNameSuffix in ShizukuChannel.
        const val SHIZUKU_PROCESS = "shizuku"
    }
}
