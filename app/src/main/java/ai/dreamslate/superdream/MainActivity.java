package ai.dreamslate.superdream;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.Typeface;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.util.Arrays;
import java.util.Comparator;

public final class MainActivity extends Activity {
    private static final int PICK_ROM = 41;
    private static final int A = 1, B = 2, SELECT = 4, START = 8;
    private static final int RIGHT = 16, LEFT = 32, UP = 64, DOWN = 128, R = 256, L = 512;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private ImageView screen;
    private int buttons;
    private boolean playing;
    private int width, height;
    private Runnable frameLoop;
    private File activeRom;
    private int[] framePixels;
    private Bitmap frameBitmap;

    static { System.loadLibrary("superdream_native"); }
    private static native int nativeBoot(String rom, String save);
    private static native void nativeStep(int buttons);
    private static native boolean nativeCopyFrame(int[] destination);
    private static native int nativeWidth();
    private static native int nativeHeight();
    private static native void nativeClose();

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().setStatusBarColor(Color.rgb(15, 12, 28));
        getWindow().setNavigationBarColor(Color.rgb(15, 12, 28));
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        showLibrary();
    }

    private File gamesDir() { File f = new File(getFilesDir(), "Games"); f.mkdirs(); return f; }
    private File savesDir() { File f = new File(getFilesDir(), "Saves"); f.mkdirs(); return f; }

    private TextView text(String value, int size) {
        TextView v = new TextView(this); v.setText(value); v.setTextColor(Color.WHITE);
        v.setTextSize(size); v.setGravity(Gravity.CENTER); return v;
    }
    private int dp(float value) { return Math.round(value * getResources().getDisplayMetrics().density); }

    private Button button(String label) {
        Button b = new Button(this);
        b.setText(label); b.setAllCaps(false); b.setTextColor(Color.WHITE);
        b.setTextSize(14); b.setMinHeight(0); b.setMinimumHeight(0);
        b.setBackgroundTintList(android.content.res.ColorStateList.valueOf(Color.rgb(63, 54, 96)));
        return b;
    }

    private void setGameplaySystemUi(boolean gameplay) {
        View decor = getWindow().getDecorView();
        decor.setSystemUiVisibility(gameplay
                ? View.SYSTEM_UI_FLAG_FULLSCREEN | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                    | View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY | View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                    | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                : View.SYSTEM_UI_FLAG_LAYOUT_STABLE);
    }

    private void showLibrary() {
        playing = false;
        setGameplaySystemUi(false);
        LinearLayout root = new LinearLayout(this); root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(24, 32, 24, 24); root.setBackgroundColor(Color.rgb(15, 12, 28));
        TextView heading = text("superdream", 30); heading.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        root.addView(heading, new LinearLayout.LayoutParams(-1, 72));
        root.addView(text("Game Boy · Game Boy Color · Game Boy Advance", 14),
                new LinearLayout.LayoutParams(-1, 42));
        Button add = button("＋  Import a game"); add.setOnClickListener(v -> pickRom());
        root.addView(add, new LinearLayout.LayoutParams(-1, 58));
        ScrollView scroll = new ScrollView(this);
        LinearLayout list = new LinearLayout(this); list.setOrientation(LinearLayout.VERTICAL);
        File[] games = gamesDir().listFiles((dir, name) -> {
            String n = name.toLowerCase(); return n.endsWith(".gba") || n.endsWith(".gbc") || n.endsWith(".gb");
        });
        if (games != null) {
            Arrays.sort(games, Comparator.comparing(File::getName, String.CASE_INSENSITIVE_ORDER));
            for (File game : games) {
                Button item = button(game.getName()); item.setOnClickListener(v -> launch(game));
                list.addView(item, new LinearLayout.LayoutParams(-1, 58));
            }
        }
        if (games == null || games.length == 0) {
            TextView empty = text("Your library is empty. Import a legally obtained ROM to begin.", 15);
            empty.setPadding(12, 36, 12, 36); list.addView(empty);
        }
        scroll.addView(list); root.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));
        setContentView(root);
    }

    private void pickRom() {
        Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT);
        intent.addCategory(Intent.CATEGORY_OPENABLE); intent.setType("*/*");
        intent.putExtra(Intent.EXTRA_MIME_TYPES, new String[]{"application/octet-stream", "application/zip"});
        startActivityForResult(intent, PICK_ROM);
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request != PICK_ROM || result != RESULT_OK || data == null || data.getData() == null) return;
        Uri uri = data.getData();
        String name = "game.gba";
        String path = uri.getLastPathSegment();
        if (path != null && path.contains(":")) name = path.substring(path.lastIndexOf(':') + 1);
        if (name.contains("/")) name = name.substring(name.lastIndexOf('/') + 1);
        name = name.replaceAll("[^A-Za-z0-9._-]", "_");
        if (!name.matches("(?i).+\\.(gba|gbc|gb)")) {
            Toast.makeText(this, "Choose an uncompressed .gba, .gbc or .gb ROM", Toast.LENGTH_LONG).show(); return;
        }
        try (InputStream in = getContentResolver().openInputStream(uri)) {
            if (in == null) throw new IllegalStateException("Cannot read selected file");
            File target = new File(gamesDir(), name);
            try (FileOutputStream out = new FileOutputStream(target)) {
                byte[] buffer = new byte[65536]; int n; long total = 0;
                while ((n = in.read(buffer)) != -1) {
                    total += n; if (total > 32L * 1024 * 1024) throw new IllegalArgumentException("ROM is too large");
                    out.write(buffer, 0, n);
                }
                if (total < 192) throw new IllegalArgumentException("File is too small to be a ROM");
            }
            showLibrary();
        } catch (Exception e) { Toast.makeText(this, "Import failed: " + e.getMessage(), Toast.LENGTH_LONG).show(); }
    }

    private void launch(File rom) {
        File save = new File(savesDir(), rom.getName() + ".sav");
        if (nativeBoot(rom.getAbsolutePath(), save.getAbsolutePath()) == 0) {
            Toast.makeText(this, "This ROM could not be opened by mGBA.", Toast.LENGTH_LONG).show(); return;
        }
        activeRom = rom; width = nativeWidth(); height = nativeHeight();
        if (width <= 0 || height <= 0) { nativeClose(); return; }
        playing = true; buttons = 0;
        framePixels = new int[width * height];
        frameBitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888);
        LinearLayout root = new LinearLayout(this); root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(10, 10, 10, 10); root.setBackgroundColor(Color.rgb(15, 12, 28));
        screen = new ImageView(this); screen.setScaleType(ImageView.ScaleType.FIT_CENTER);
        root.addView(screen, new LinearLayout.LayoutParams(-1, 0, 1));
        LinearLayout controls = new LinearLayout(this);
        controls.setGravity(Gravity.CENTER_VERTICAL);
        controls.setPadding(dp(12), dp(4), dp(12), dp(4));
        LinearLayout directions = new LinearLayout(this);
        directions.setOrientation(LinearLayout.VERTICAL);
        directions.setGravity(Gravity.CENTER);
        LinearLayout top = new LinearLayout(this); top.setGravity(Gravity.CENTER);
        top.addView(pad("▲", UP), padParams(54)); directions.addView(top);
        LinearLayout middle = new LinearLayout(this); middle.setGravity(Gravity.CENTER);
        middle.addView(pad("◀", LEFT), padParams(54));
        middle.addView(pad("▼", DOWN), padParams(54));
        middle.addView(pad("▶", RIGHT), padParams(54)); directions.addView(middle);
        controls.addView(directions, new LinearLayout.LayoutParams(0, -1, 1));
        LinearLayout action = new LinearLayout(this); action.setGravity(Gravity.CENTER);
        action.addView(pad("B", B), padParams(64)); action.addView(pad("A", A), padParams(64));
        controls.addView(action, new LinearLayout.LayoutParams(0, -1, 1));
        root.addView(controls, new LinearLayout.LayoutParams(-1, dp(150)));
        LinearLayout bottom = new LinearLayout(this); bottom.setGravity(Gravity.CENTER);
        bottom.addView(pad("SELECT", SELECT), padParams(58));
        bottom.addView(pad("START", START), padParams(58));
        bottom.addView(pad("L", L), padParams(48)); bottom.addView(pad("R", R), padParams(48));
        root.addView(bottom, new LinearLayout.LayoutParams(-1, dp(48)));
        Button back = button("Library"); back.setOnClickListener(v -> stopGame());
        root.addView(back, new LinearLayout.LayoutParams(-1, 48));
        setContentView(root);
        setGameplaySystemUi(true);
        frameLoop = new Runnable() {
            @Override public void run() {
                if (!playing) return;
                nativeStep(buttons);
                if (nativeCopyFrame(framePixels)) {
                    frameBitmap.setPixels(framePixels, 0, width, 0, 0, width, height);
                    screen.setImageBitmap(frameBitmap);
                }
                handler.postDelayed(this, 16);
            }
        };
        handler.post(frameLoop);
    }

    private LinearLayout.LayoutParams padParams(int sizeDp) {
        int size = dp(sizeDp);
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(size, size);
        p.setMargins(dp(3), dp(2), dp(3), dp(2)); return p;
    }

    private Button pad(String label, int bit) {
        Button b = button(label); b.setTextSize(label.length() > 1 ? 9 : 20);
        b.setPadding(0, 0, 0, 0);
        b.setBackgroundTintList(android.content.res.ColorStateList.valueOf(
                label.equals("A") || label.equals("B") ? Color.rgb(112, 55, 85) : Color.rgb(63, 54, 96)));
        b.setOnTouchListener((v, event) -> {
            int action = event.getActionMasked();
            if (action == MotionEvent.ACTION_DOWN || action == MotionEvent.ACTION_POINTER_DOWN) {
                buttons |= bit; v.setPressed(true); return true;
            }
            if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL
                    || action == MotionEvent.ACTION_POINTER_UP) {
                buttons &= ~bit; v.setPressed(false); return true;
            }
            return true;
        });
        return b;
    }

    private void stopGame() {
        playing = false; if (frameLoop != null) handler.removeCallbacks(frameLoop);
        nativeClose(); activeRom = null; framePixels = null; frameBitmap = null; showLibrary();
    }
    @Override public void onBackPressed() { if (playing) stopGame(); else super.onBackPressed(); }
    @Override protected void onPause() { if (playing) { buttons = 0; if (frameLoop != null) handler.removeCallbacks(frameLoop); } super.onPause(); }
    @Override protected void onResume() { super.onResume(); if (playing && frameLoop != null) handler.post(frameLoop); }
    @Override protected void onDestroy() { if (playing) { playing = false; handler.removeCallbacks(frameLoop); nativeClose(); } super.onDestroy(); }
}
