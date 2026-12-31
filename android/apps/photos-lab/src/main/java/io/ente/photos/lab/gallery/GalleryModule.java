package io.ente.photos.lab.gallery;

import android.app.ActivityManager;
import android.content.Context;
import androidx.annotation.NonNull;
import com.bumptech.glide.GlideBuilder;
import com.bumptech.glide.annotation.GlideModule;
import com.bumptech.glide.load.engine.cache.LruResourceCache;
import com.bumptech.glide.load.engine.executor.GlideExecutor;
import com.bumptech.glide.module.AppGlideModule;

@GlideModule
public final class GalleryModule extends AppGlideModule {
    @Override
    public void applyOptions(@NonNull Context context, @NonNull GlideBuilder builder) {
        boolean lowRam = context.getSystemService(ActivityManager.class).isLowRamDevice();
        int cores = Runtime.getRuntime().availableProcessors();
        int threads = GlideBudget.INSTANCE.sourceThreads(cores, lowRam);
        builder.setMemoryCache(new LruResourceCache(GlideBudget.INSTANCE.memoryCacheBytes(lowRam)));
        builder.setSourceExecutor(GlideExecutor.newSourceBuilder().setThreadCount(threads).build());
    }

    @Override
    public boolean isManifestParsingEnabled() {
        return false;
    }
}
