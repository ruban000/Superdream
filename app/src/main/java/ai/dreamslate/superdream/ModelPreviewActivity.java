package ai.dreamslate.superdream;

import android.app.Activity;
import android.graphics.Color;
import android.os.Bundle;
import android.view.Choreographer;
import android.view.Gravity;
import android.view.SurfaceView;
import android.view.View;
import android.widget.FrameLayout;
import android.widget.TextView;
import android.widget.Toast;

import com.google.android.filament.EntityManager;
import com.google.android.filament.LightManager;
import com.google.android.filament.Skybox;
import com.google.android.filament.utils.ModelViewer;
import com.google.android.filament.utils.Utils;

import java.io.File;
import java.nio.ByteBuffer;
import java.nio.file.Files;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * First Android 3D asset pipeline milestone: native Filament GLB loading,
 * orbit inspection, skeletal animation support supplied by glTF, and lighting.
 */
public final class ModelPreviewActivity extends Activity implements Choreographer.FrameCallback {
    static { Utils.init(); }

    private ModelViewer viewer;
    private SurfaceView surface;
    private TextView status;
    private final ExecutorService loader = Executors.newSingleThreadExecutor();
    private final Choreographer choreographer = Choreographer.getInstance();
    private boolean active;
    private int sunEntity;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().setStatusBarColor(Color.rgb(13, 11, 24));
        getWindow().setNavigationBarColor(Color.rgb(13, 11, 24));

        FrameLayout root = new FrameLayout(this);
        root.setBackgroundColor(Color.rgb(13, 11, 24));
        surface = new SurfaceView(this);
        root.addView(surface, new FrameLayout.LayoutParams(-1, -1));
        status = new TextView(this);
        status.setText("Preparing 3D model…");
        status.setTextColor(Color.WHITE);
        status.setTextSize(15);
        status.setGravity(Gravity.CENTER);
        status.setBackgroundColor(0xAA130F22);
        FrameLayout.LayoutParams statusParams = new FrameLayout.LayoutParams(-1, dp(64), Gravity.TOP);
        root.addView(status, statusParams);
        TextView back = new TextView(this);
        back.setText("‹  LIBRARY");
        back.setTextColor(Color.WHITE);
        back.setTextSize(14);
        back.setGravity(Gravity.CENTER);
        back.setBackgroundColor(0xCC302448);
        FrameLayout.LayoutParams backParams = new FrameLayout.LayoutParams(dp(116), dp(48), Gravity.BOTTOM | Gravity.START);
        backParams.setMargins(dp(16), 0, 0, dp(18));
        root.addView(back, backParams);
        back.setOnClickListener(v -> finish());
        setContentView(root);

        viewer = new ModelViewer(surface);
        surface.setOnTouchListener(viewer);
        configureLighting();
        String path = getIntent().getStringExtra("model_path");
        if (path == null) {
            status.setText("No GLB model was selected.");
            return;
        }
        loadModel(new File(path));
    }

    private int dp(float value) {
        return Math.round(value * getResources().getDisplayMetrics().density);
    }

    private void configureLighting() {
        if (viewer == null) return;
        viewer.getScene().setSkybox(new Skybox.Builder()
                .color(0.12f, 0.10f, 0.18f, 1.0f)
                .build(viewer.getEngine()));
        sunEntity = EntityManager.get().create();
        new LightManager.Builder(LightManager.Type.SUN)
                .color(1.0f, 0.94f, 0.84f)
                .intensity(100000.0f)
                .direction(0.0f, -1.0f, -0.35f)
                .castShadows(true)
                .build(viewer.getEngine(), sunEntity);
        viewer.getScene().addEntity(sunEntity);
    }

    private void loadModel(File file) {
        if (!file.isFile() || !file.getName().toLowerCase(java.util.Locale.ROOT).endsWith(".glb")) {
            status.setText("Only binary glTF (.glb) models are supported.");
            return;
        }
        status.setText("Loading " + file.getName() + "…");
        loader.execute(() -> {
            try {
                long length = file.length();
                if (length < 20 || length > 64L * 1024L * 1024L) {
                    throw new IllegalArgumentException("Model must be between 20 bytes and 64 MB.");
                }
                byte[] bytes = Files.readAllBytes(file.toPath());
                runOnUiThread(() -> {
                    if (isFinishing() || isDestroyed() || viewer == null) return;
                    try {
                        viewer.loadModelGlb(ByteBuffer.wrap(bytes));
                        if (viewer.getAsset() == null) {
                            status.setText("This GLB could not be decoded.");
                            return;
                        }
                        viewer.transformToUnitCube();
                        status.setText(file.getName() + "  ·  Drag to rotate  ·  Pinch to zoom");
                    } catch (RuntimeException error) {
                        status.setText("Model load failed: " + error.getMessage());
                    }
                });
            } catch (Exception error) {
                runOnUiThread(() -> status.setText("Could not read model: " + error.getMessage()));
            }
        });
    }

    @Override protected void onResume() {
        super.onResume();
        if (viewer != null) {
            active = true;
            choreographer.postFrameCallback(this);
        }
    }

    @Override public void doFrame(long frameTimeNanos) {
        if (!active || viewer == null) return;
        viewer.render(frameTimeNanos);
        choreographer.postFrameCallback(this);
    }

    @Override protected void onPause() {
        active = false;
        choreographer.removeFrameCallback(this);
        super.onPause();
    }

    @Override protected void onDestroy() {
        active = false;
        choreographer.removeFrameCallback(this);
        loader.shutdownNow();
        if (viewer != null) {
            viewer.destroyModel();
            if (sunEntity != 0) viewer.getEngine().destroyEntity(sunEntity);
            viewer.getEngine().destroy();
            viewer = null;
        }
        super.onDestroy();
    }
}
