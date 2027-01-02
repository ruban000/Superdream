package ai.dreamslate.superdream;

import android.app.Activity;
import android.content.Intent;
import android.content.pm.ActivityInfo;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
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
import android.widget.ProgressBar;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.util.Arrays;
import java.util.Comparator;
import androidx.documentfile.provider.DocumentFile;

public final class MainActivity extends Activity {
    private static final int PICK_ROM = 41, PICK_MODEL = 42, PICK_GRAPHICS_FOLDER = 43, PICK_GRAPHICS_ARCHIVE = 44, PICK_GRAPHICS_ASSETS = 45;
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
    private final int[] battleBuffer = new int[26];\n    private final int[] startMenuBuffer = new int[11];
    private int enhancedRenderTick = 0;
    private Bitmap frameBitmap;
    private EnhancedFieldView enhancedView;

    static { System.loadLibrary("superdream_native"); }
    private static native int nativeBoot(String rom, String save);
    private static native void nativeStep(int buttons);
    private static native boolean nativeCopyFrame(int[] destination);
    static native boolean nativeReadEmeraldField(int[] destination);
    private static native String nativeReadEmeraldDialogue();
    static native boolean nativeReadEmeraldBattle(int[] destination);\n    static native boolean nativeReadEmeraldStartMenu(int[] destination);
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
    private File modelsDir() { File f = new File(getFilesDir(), "Models"); f.mkdirs(); return f; }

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

    private GradientDrawable panel(int color, int radiusDp) {
        GradientDrawable d = new GradientDrawable();
        d.setColor(color); d.setCornerRadius(dp(radiusDp)); return d;
    }

    private File[] findGames() {
        File[] games = gamesDir().listFiles((dir, name) -> {
            String n = name.toLowerCase(java.util.Locale.ROOT);
            return n.endsWith(".gba") || n.endsWith(".gbc") || n.endsWith(".gb");
        });
        if (games == null) return new File[0];
        Arrays.sort(games, Comparator.comparing(File::getName, String.CASE_INSENSITIVE_ORDER));
        return games;
    }

    private String readableSize(long bytes) {
        if (bytes >= 1024L * 1024L) return String.format(java.util.Locale.ROOT, "%.1f MB", bytes / (1024.0 * 1024.0));
        return String.format(java.util.Locale.ROOT, "%.0f KB", bytes / 1024.0);
    }

    private void showLibrary() {
        playing = false;
        setGameplaySystemUi(false);
        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(dp(22), dp(28), dp(22), dp(28));
        root.setBackgroundColor(Color.rgb(15, 12, 28));

        TextView eyebrow = text("ANDROID EDITION", 11);
        eyebrow.setTextColor(Color.rgb(174, 157, 218));
        eyebrow.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        root.addView(eyebrow, new LinearLayout.LayoutParams(-1, dp(24)));

        TextView heading = text("superdream", 34);
        heading.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        root.addView(heading, new LinearLayout.LayoutParams(-1, dp(52)));
        TextView subtitle = text("Your handheld games, in one place.", 14);
        subtitle.setTextColor(Color.rgb(183, 177, 199));
        root.addView(subtitle, new LinearLayout.LayoutParams(-1, dp(30)));

        View gap = new View(this);
        root.addView(gap, new LinearLayout.LayoutParams(1, dp(22)));

        LinearLayout hero = new LinearLayout(this);
        hero.setOrientation(LinearLayout.VERTICAL);
        hero.setPadding(dp(18), dp(18), dp(18), dp(18));
        hero.setBackground(panel(Color.rgb(42, 31, 66), 20));
        TextView heroTitle = text("Ready to play?", 21);
        heroTitle.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        hero.addView(heroTitle, new LinearLayout.LayoutParams(-1, dp(34)));
        TextView heroBody = text("Import a Game Boy, Game Boy Color or Game Boy Advance ROM to add it to your library.", 13);
        heroBody.setTextColor(Color.rgb(211, 202, 230));
        hero.addView(heroBody, new LinearLayout.LayoutParams(-1, dp(40)));
        Button add = button("+   IMPORT GAME");
        add.setTextSize(14);
        add.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        add.setBackgroundTintList(android.content.res.ColorStateList.valueOf(Color.rgb(125, 83, 190)));
        LinearLayout.LayoutParams addParams = new LinearLayout.LayoutParams(-1, dp(50));
        addParams.topMargin = dp(12);
        hero.addView(add, addParams);
        add.setOnClickListener(v -> pickRom());
        root.addView(hero, new LinearLayout.LayoutParams(-1, -2));

        Button modelStudio = button("OPEN 3D MODEL STUDIO  ·  IMPORT GLB");
        modelStudio.setTextSize(13);
        modelStudio.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        modelStudio.setBackgroundTintList(android.content.res.ColorStateList.valueOf(Color.rgb(71, 86, 132)));
        LinearLayout.LayoutParams studioParams = new LinearLayout.LayoutParams(-1, dp(52));
        studioParams.topMargin = dp(12);
        root.addView(modelStudio, studioParams);
        modelStudio.setOnClickListener(v -> pickModel());

        Button graphicsCheck = button("CHECK EMERALD 3D GRAPHICS PACK");
        graphicsCheck.setTextSize(13);
        graphicsCheck.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        graphicsCheck.setBackgroundTintList(android.content.res.ColorStateList.valueOf(Color.rgb(55, 112, 105)));
        LinearLayout.LayoutParams graphicsParams = new LinearLayout.LayoutParams(-1, dp(50));
        graphicsParams.topMargin = dp(10);
        root.addView(graphicsCheck, graphicsParams);
        graphicsCheck.setOnClickListener(v -> checkEmeraldGraphics(graphicsCheck));
        Button graphicsFolder = button("CHOOSE GRAPHICS SAVE FOLDER");
        graphicsFolder.setTextSize(13);
        graphicsFolder.setBackgroundTintList(android.content.res.ColorStateList.valueOf(Color.rgb(71, 86, 132)));
        LinearLayout.LayoutParams folderParams = new LinearLayout.LayoutParams(-1, dp(46));
        folderParams.topMargin = dp(8);
        root.addView(graphicsFolder, folderParams);
        graphicsFolder.setOnClickListener(v -> pickGraphicsFolder());
        Button importGraphics = button("IMPORT DOWNLOADED GRAPHICS PACK");
        importGraphics.setTextSize(13);
        importGraphics.setBackgroundTintList(android.content.res.ColorStateList.valueOf(Color.rgb(87, 76, 132)));
        LinearLayout.LayoutParams importParams = new LinearLayout.LayoutParams(-1, dp(46));
        importParams.topMargin = dp(8);
        root.addView(importGraphics, importParams);
        importGraphics.setOnClickListener(v -> pickGraphicsArchive());
        Button useExtracted = button("IMPORT EXTRACTED ASSETS  ·  USE EXISTING FOLDER");
        useExtracted.setTextSize(13);
        useExtracted.setBackgroundTintList(android.content.res.ColorStateList.valueOf(Color.rgb(55, 112, 105)));
        LinearLayout.LayoutParams extractedParams = new LinearLayout.LayoutParams(-1, dp(46));
        extractedParams.topMargin = dp(8);
        root.addView(useExtracted, extractedParams);
        useExtracted.setOnClickListener(v -> pickExtractedGraphicsFolder());

        File[] games = findGames();
        LinearLayout section = new LinearLayout(this);
        section.setGravity(Gravity.CENTER_VERTICAL);
        TextView libraryTitle = text("YOUR LIBRARY", 12);
        libraryTitle.setTextColor(Color.rgb(174, 157, 218));
        libraryTitle.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        section.addView(libraryTitle, new LinearLayout.LayoutParams(0, dp(58), 1));
        TextView count = text(games.length + (games.length == 1 ? " GAME" : " GAMES"), 11);
        count.setTextColor(Color.rgb(183, 177, 199));
        count.setGravity(Gravity.CENTER);
        count.setPadding(dp(12), dp(6), dp(12), dp(6));
        count.setBackground(panel(Color.rgb(35, 30, 49), 14));
        section.addView(count);
        LinearLayout.LayoutParams sectionParams = new LinearLayout.LayoutParams(-1, dp(58));
        sectionParams.topMargin = dp(16);
        root.addView(section, sectionParams);

        if (games.length == 0) {
            LinearLayout empty = new LinearLayout(this);
            empty.setOrientation(LinearLayout.VERTICAL);
            empty.setGravity(Gravity.CENTER);
            empty.setPadding(dp(18), dp(24), dp(18), dp(24));
            empty.setBackground(panel(Color.rgb(27, 24, 39), 16));
            TextView emptyTitle = text("No games yet", 18);
            emptyTitle.setGravity(Gravity.CENTER);
            emptyTitle.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
            empty.addView(emptyTitle, new LinearLayout.LayoutParams(-1, dp(34)));
            TextView emptyBody = text("Your imported games will appear here.", 13);
            emptyBody.setTextColor(Color.rgb(164, 158, 180));
            emptyBody.setGravity(Gravity.CENTER);
            empty.addView(emptyBody, new LinearLayout.LayoutParams(-1, dp(32)));
            root.addView(empty, new LinearLayout.LayoutParams(-1, -2));
        } else {
            for (File game : games) {
                LinearLayout row = new LinearLayout(this);
                row.setGravity(Gravity.CENTER_VERTICAL);
                row.setPadding(dp(14), dp(8), dp(12), dp(8));
                row.setBackground(panel(Color.rgb(27, 24, 39), 15));
                TextView icon = text("G", 19);
                icon.setTextColor(Color.rgb(218, 196, 255));
                icon.setGravity(Gravity.CENTER);
                icon.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
                icon.setBackground(panel(Color.rgb(57, 43, 83), 12));
                row.addView(icon, new LinearLayout.LayoutParams(dp(44), dp(44)));
                LinearLayout info = new LinearLayout(this);
                info.setOrientation(LinearLayout.VERTICAL);
                info.setPadding(dp(12), 0, dp(6), 0);
                TextView name = text(game.getName(), 14);
                name.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
                info.addView(name, new LinearLayout.LayoutParams(-1, dp(25)));
                String fileName = game.getName();
                String ext = fileName.substring(fileName.lastIndexOf('.') + 1).toUpperCase(java.util.Locale.ROOT);
                TextView detail = text(ext + "  ·  " + readableSize(game.length()), 11);
                detail.setTextColor(Color.rgb(164, 158, 180));
                info.addView(detail, new LinearLayout.LayoutParams(-1, dp(20)));
                row.addView(info, new LinearLayout.LayoutParams(0, -2, 1));
                TextView play = text("PLAY  ›", 11);
                play.setTextColor(Color.rgb(205, 177, 255));
                play.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
                row.addView(play);
                row.setOnClickListener(v -> launch(game));
                LinearLayout.LayoutParams rowParams = new LinearLayout.LayoutParams(-1, dp(68));
                rowParams.bottomMargin = dp(10);
                root.addView(row, rowParams);
            }
        }

        TextView footer = text("SUPERDREAM  •  ANDROID", 10);
        footer.setTextColor(Color.rgb(105, 99, 124));
        footer.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams footerParams = new LinearLayout.LayoutParams(-1, dp(48));
        footerParams.topMargin = dp(12);
        root.addView(footer, footerParams);
        scroll.addView(root);
        setContentView(scroll);
    }


    private void pickGraphicsFolder() {
        Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE);
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION | Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);
        startActivityForResult(intent, PICK_GRAPHICS_FOLDER);
    }

    private void pickExtractedGraphicsFolder() {
        Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE);
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);
        startActivityForResult(intent, PICK_GRAPHICS_ASSETS);
    }

    private void copyGraphicsFolder(File source, DocumentFile destination) throws Exception {
        if (!source.isDirectory()) {
            String name = source.getName();
            String mime = name.endsWith(".png") ? "image/png" : name.endsWith(".json") ? "application/json" : "application/octet-stream";
            DocumentFile old = destination.findFile(name);
            if (old != null) old.delete();
            DocumentFile target = destination.createFile(mime, name);
            if (target == null) throw new java.io.IOException("Cannot create " + name + " in selected folder");
            try (InputStream in = new java.io.FileInputStream(source);
                 java.io.OutputStream out = getContentResolver().openOutputStream(target.getUri(), "w")) {
                if (out == null) throw new java.io.IOException("Cannot write to selected folder");
                byte[] buffer = new byte[65536]; int n;
                while ((n = in.read(buffer)) != -1) out.write(buffer, 0, n);
            }
            return;
        }
        DocumentFile dir = destination.findFile(source.getName());
        if (dir == null || !dir.isDirectory()) dir = destination.createDirectory(source.getName());
        if (dir == null) throw new java.io.IOException("Cannot create graphics subfolder");
        File[] children = source.listFiles();
        if (children != null) for (File child : children) {
            if (child.getName().equals(".superdream-installed")) continue;
            copyGraphicsFolder(child, dir);
        }
    }

    private void pickGraphicsArchive() {
        Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT);
        intent.addCategory(Intent.CATEGORY_OPENABLE);
        intent.setType("*/*");
        intent.putExtra(Intent.EXTRA_MIME_TYPES, new String[]{"application/octet-stream", "application/zip"});
        startActivityForResult(intent, PICK_GRAPHICS_ARCHIVE);
    }

    private void importGraphicsArchive(Uri uri) {
        LinearLayout layout = new LinearLayout(this);
        layout.setOrientation(LinearLayout.VERTICAL);
        layout.setPadding(dp(22), dp(12), dp(22), dp(8));
        TextView label = text("Checking downloaded Emerald graphics archive…", 13);
        layout.addView(label, new LinearLayout.LayoutParams(-1, dp(42)));
        ProgressBar bar = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal);
        bar.setMax(1000);
        layout.addView(bar, new LinearLayout.LayoutParams(-1, dp(12)));
        android.app.AlertDialog dialog = new android.app.AlertDialog.Builder(this)
                .setTitle("Import Emerald graphics").setView(layout).setNegativeButton("Run in background", (d,w)->{}).create();
        dialog.setCanceledOnTouchOutside(false);
        dialog.show();
        new Thread(() -> {
            String result;
            try {
                File rom = null;
                for (File f : findGames()) if (f.getName().toLowerCase(java.util.Locale.ROOT).endsWith(".gba")
                        && GraphicsPackCatalog.ROM.equals(GraphicsPackCatalog.sha1(f))) { rom=f; break; }
                if (rom == null) throw new IllegalStateException("Import the unmodified English revision 0 Pokémon Emerald ROM first.");
                GraphicsPackCatalog.Match match = GraphicsPackCatalog.lookup(GraphicsPackCatalog.ROM);
                if (match == null) throw new IllegalStateException("No matching public Emerald graphics pack is available.");
                String folderUri=getSharedPreferences("graphics",MODE_PRIVATE).getString("folder_uri",null);
                if(folderUri==null)throw new IllegalStateException("Choose your graphics save folder first.");
                DocumentFile saveFolder=DocumentFile.fromTreeUri(this,Uri.parse(folderUri));
                if(saveFolder==null||!saveFolder.canWrite())throw new java.io.IOException("The selected graphics folder is not writable. Choose it again.");
                InputStream in = getContentResolver().openInputStream(uri);
                if (in == null) throw new java.io.IOException("Cannot open selected graphics archive");
                DocumentFile installed = GraphicsPackInstaller.importArchive(this, match, in, saveFolder, (done,total,phase)->handler.post(()->{
                    label.setText(phase);
                    bar.setProgress(total<=0?0:(int)Math.min(1000,done*1000/total));
                }));
                result = "Graphics pack verified and extracted directly into your selected folder.\n\nLocation: " + installed.getUri() + "\n\nThe renderer integration is the next development stage; Classic mode remains available.";
            } catch (Exception e) {
                result = "Graphics import failed: " + (e.getMessage()==null?e.getClass().getSimpleName():e.getMessage());
            }
            final String message = result;
            handler.post(() -> {
                if (!isFinishing()) {
                    dialog.dismiss();
                    new android.app.AlertDialog.Builder(MainActivity.this).setTitle("Emerald enhancements")
                            .setMessage(message).setPositiveButton("OK",null).show();
                }
            });
        }, "superdream-graphics-import").start();
    }

    private void checkEmeraldGraphics(Button source) {
        File[] games=findGames(); if(games.length==0){Toast.makeText(this,"Import Pokémon Emerald first.",Toast.LENGTH_LONG).show();return;}
        source.setEnabled(false); source.setText("VERIFYING & INSTALLING…");
        LinearLayout progressLayout = new LinearLayout(this);
        progressLayout.setOrientation(LinearLayout.VERTICAL);
        progressLayout.setPadding(dp(22), dp(12), dp(22), dp(8));
        TextView progressText = text("Checking Emerald ROM and graphics catalogue…", 13);
        progressLayout.addView(progressText, new LinearLayout.LayoutParams(-1, dp(42)));
        ProgressBar progress = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal);
        progress.setMax(1000); progress.setProgress(0);
        progressLayout.addView(progress, new LinearLayout.LayoutParams(-1, dp(12)));
        android.app.AlertDialog progressDialog = new android.app.AlertDialog.Builder(this)
                .setTitle("Emerald enhancements").setView(progressLayout)
                .setNegativeButton("Run in background", (d,w) -> {}).create();
        progressDialog.setCanceledOnTouchOutside(false);
        progressDialog.show();
        new Thread(()->{String message;
            try {
                File rom=null; for(File f:games) if(f.getName().toLowerCase(java.util.Locale.ROOT).endsWith(".gba")&&GraphicsPackCatalog.ROM.equals(GraphicsPackCatalog.sha1(f))){rom=f;break;}
                if(rom==null) throw new IllegalStateException("Enhanced graphics require the unmodified English revision 0 Pokémon Emerald ROM.");
                String folder=getSharedPreferences("graphics",MODE_PRIVATE).getString("folder_uri",null);
                DocumentFile saveFolder=folder==null?null:DocumentFile.fromTreeUri(this,Uri.parse(folder));
                if(saveFolder==null||!saveFolder.canWrite())throw new IllegalStateException("Choose your graphics save folder first.");
                if(GraphicsPackInstaller.installed(this,GraphicsPackCatalog.ROM,saveFolder)) message="The verified Emerald graphics pack is already extracted in your selected folder. Superdream will read its assets from there; no repeated extraction is needed.";
                else {
                    handler.post(()->progressText.setText("Connecting to the graphics catalogue…"));
                    GraphicsPackCatalog.Match m=GraphicsPackCatalog.lookup(GraphicsPackCatalog.ROM);
                    if(m==null) throw new IllegalStateException("No matching public graphics pack is available.");
                    DocumentFile installed=GraphicsPackInstaller.install(this,m,saveFolder,(done,total,phase)->handler.post(()->{
                        progressText.setText(phase);
                        progress.setProgress(total<=0?0:(int)Math.min(1000,done*1000/total));
                    }));
                    message="Graphics pack downloaded, verified and extracted directly into your selected folder. Superdream will read the extracted assets from that location; no repeated extraction is needed.\n\nExtracted folder: "+installed.getUri()+"\n\nThe live 3D gameplay renderer is the next development stage; Classic mode remains available.";
                }
            } catch(Exception e) { message="Graphics installation failed: "+(e.getMessage()==null?e.getClass().getSimpleName():e.getMessage()); }
            final String result=message;
            handler.post(()->{
                if(!isFinishing()) {
                    progressDialog.dismiss(); source.setEnabled(true); source.setText("CHECK / INSTALL EMERALD 3D GRAPHICS");
                    new android.app.AlertDialog.Builder(MainActivity.this).setTitle("Emerald enhancements").setMessage(result).setPositiveButton("OK",null).show();
                }
            });
        },"superdream-graphics-install").start();
    }

    private void pickModel() {
        Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT);
        intent.addCategory(Intent.CATEGORY_OPENABLE);
        intent.setType("model/gltf-binary");
        intent.putExtra(Intent.EXTRA_MIME_TYPES, new String[]{"model/gltf-binary", "application/octet-stream"});
        startActivityForResult(intent, PICK_MODEL);
    }

    private void importModel(Uri uri) {
        String path = uri.getLastPathSegment();
        String name = path == null ? "model.glb" : path.substring(path.lastIndexOf(':') + 1);
        if (name.contains("/")) name = name.substring(name.lastIndexOf('/') + 1);
        name = name.replaceAll("[^A-Za-z0-9._-]", "_");
        if (!name.toLowerCase(java.util.Locale.ROOT).endsWith(".glb")) {
            Toast.makeText(this, "Choose a binary glTF .glb model.", Toast.LENGTH_LONG).show();
            return;
        }
        try (InputStream in = getContentResolver().openInputStream(uri)) {
            if (in == null) throw new IllegalStateException("Cannot read selected model");
            File target = new File(modelsDir(), System.currentTimeMillis() + "_" + name);
            try (FileOutputStream out = new FileOutputStream(target)) {
                byte[] buffer = new byte[65536];
                int n; long total = 0;
                while ((n = in.read(buffer)) != -1) {
                    total += n;
                    if (total > 64L * 1024L * 1024L) throw new IllegalArgumentException("GLB exceeds 64 MB");
                    out.write(buffer, 0, n);
                }
                if (total < 20) throw new IllegalArgumentException("GLB file is incomplete");
            }
            Intent preview = new Intent(this, ModelPreviewActivity.class);
            preview.putExtra("model_path", target.getAbsolutePath());
            startActivity(preview);
        } catch (Exception e) {
            Toast.makeText(this, "Model import failed: " + e.getMessage(), Toast.LENGTH_LONG).show();
        }
    }

    private void pickRom() {
        Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT);
        intent.addCategory(Intent.CATEGORY_OPENABLE); intent.setType("*/*");
        intent.putExtra(Intent.EXTRA_MIME_TYPES, new String[]{"application/octet-stream", "application/zip"});
        startActivityForResult(intent, PICK_ROM);
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (result != RESULT_OK || data == null || data.getData() == null) return;
        if (request == PICK_GRAPHICS_ARCHIVE) { importGraphicsArchive(data.getData()); return; }
        if (request == PICK_GRAPHICS_ASSETS) {
            Uri tree = data.getData();
            try {
                getContentResolver().takePersistableUriPermission(tree, Intent.FLAG_GRANT_READ_URI_PERMISSION);
                DocumentFile selected = DocumentFile.fromTreeUri(this, tree);
                if (!GraphicsPackStorage.isValidRoot(selected)) {
                    Toast.makeText(this, "Invalid extracted pack folder. Select the Superdream-Emerald folder containing .superdream-installed and regions.", Toast.LENGTH_LONG).show();
                    return;
                }
                getSharedPreferences("graphics", MODE_PRIVATE).edit().putString("asset_root_uri", tree.toString()).apply();
                Toast.makeText(this, "Extracted graphics assets selected. No download or extraction needed.", Toast.LENGTH_LONG).show();
            } catch (Exception e) {
                Toast.makeText(this, "Could not use extracted assets: " + e.getMessage(), Toast.LENGTH_LONG).show();
            }
            return;
        }
        if (request == PICK_GRAPHICS_FOLDER) {
            Uri tree = data.getData();
            try {
                getContentResolver().takePersistableUriPermission(tree, Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
                getSharedPreferences("graphics", MODE_PRIVATE).edit().putString("folder_uri", tree.toString()).apply();
                Toast.makeText(this, "Graphics save folder selected.", Toast.LENGTH_LONG).show();
            } catch (Exception e) { Toast.makeText(this, "Could not save folder permission: " + e.getMessage(), Toast.LENGTH_LONG).show(); }
            return;
        }
        if (request == PICK_MODEL) { importModel(data.getData()); return; }
        if (request != PICK_ROM) return;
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
        setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE);
        playing = true; buttons = 0;
        framePixels = new int[width * height];
        frameBitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888);
        FrameLayout root = new FrameLayout(this);
        root.setBackgroundColor(Color.BLACK);

        enhancedView = new EnhancedFieldView(this);
        enhancedView.setVisibility(View.VISIBLE);
        root.addView(enhancedView, new FrameLayout.LayoutParams(-1, -1));

        screen = new ImageView(this);
        screen.setScaleType(ImageView.ScaleType.FIT_CENTER);
        screen.setBackgroundColor(Color.BLACK);
        screen.setVisibility(View.GONE);
        root.addView(screen, new FrameLayout.LayoutParams(-1, -1));

        // Floating, touch-through game HUD: the game remains full-screen in
        // landscape and the controls sit over its edges like the iOS edition.
        LinearLayout topBar = new LinearLayout(this);
        topBar.setGravity(Gravity.CENTER_VERTICAL);
        topBar.setPadding(dp(8), dp(5), dp(8), dp(5));
        topBar.setBackground(panel(0xb8171424, 18));
        FrameLayout.LayoutParams topParams = new FrameLayout.LayoutParams(-2, dp(42), Gravity.TOP | Gravity.CENTER_HORIZONTAL);
        topParams.topMargin = dp(7);
        root.addView(topBar, topParams);

        Button mode = hudButton("ENHANCED 3D");
        mode.setTextSize(11);
        topBar.addView(mode, new LinearLayout.LayoutParams(dp(116), dp(34)));
        mode.setOnClickListener(v -> {
            boolean useEnhanced = enhancedView.getVisibility() != View.VISIBLE;
            enhancedView.setVisibility(useEnhanced ? View.VISIBLE : View.GONE);
            screen.setVisibility(useEnhanced ? View.GONE : View.VISIBLE);
            if (useEnhanced) enhancedView.resume(); else enhancedView.pause();
            mode.setText(useEnhanced ? "ENHANCED 3D" : "CLASSIC");
        });

        TextView gameTitle = text(rom.getName(), 11);
        gameTitle.setSingleLine(true);
        gameTitle.setTextColor(Color.rgb(255, 244, 221));
        gameTitle.setPadding(dp(9), 0, dp(9), 0);
        topBar.addView(gameTitle, new LinearLayout.LayoutParams(dp(150), dp(34)));

        Button back = hudButton("LIBRARY");
        back.setTextSize(10);
        topBar.addView(back, new LinearLayout.LayoutParams(dp(76), dp(34)));
        back.setOnClickListener(v -> stopGame());

        LinearLayout leftHud = new LinearLayout(this);
        leftHud.setOrientation(LinearLayout.VERTICAL);
        leftHud.setGravity(Gravity.CENTER);
        leftHud.setPadding(dp(7), dp(7), dp(7), dp(7));
        leftHud.setBackground(panel(0x99171424, 24));
        FrameLayout.LayoutParams leftParams = new FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM | Gravity.LEFT);
        leftParams.leftMargin = dp(12);
        leftParams.bottomMargin = dp(12);
        root.addView(leftHud, leftParams);

        LinearLayout dpadTop = new LinearLayout(this); dpadTop.setGravity(Gravity.CENTER);
        dpadTop.addView(hudPad("▲", UP), hudPadParams(43)); leftHud.addView(dpadTop);
        LinearLayout dpadMiddle = new LinearLayout(this); dpadMiddle.setGravity(Gravity.CENTER);
        dpadMiddle.addView(hudPad("◀", LEFT), hudPadParams(43));
        dpadMiddle.addView(hudPad("●", 0), hudPadParams(43));
        dpadMiddle.addView(hudPad("▶", RIGHT), hudPadParams(43)); leftHud.addView(dpadMiddle);
        LinearLayout dpadBottom = new LinearLayout(this); dpadBottom.setGravity(Gravity.CENTER);
        dpadBottom.addView(hudPad("▼", DOWN), hudPadParams(43)); leftHud.addView(dpadBottom);

        LinearLayout rightHud = new LinearLayout(this);
        rightHud.setOrientation(LinearLayout.VERTICAL);
        rightHud.setGravity(Gravity.CENTER);
        rightHud.setPadding(dp(8), dp(8), dp(8), dp(8));
        rightHud.setBackground(panel(0x99171424, 24));
        FrameLayout.LayoutParams rightParams = new FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM | Gravity.RIGHT);
        rightParams.rightMargin = dp(12);
        rightParams.bottomMargin = dp(12);
        root.addView(rightHud, rightParams);

        LinearLayout faceRow = new LinearLayout(this); faceRow.setGravity(Gravity.CENTER);
        faceRow.addView(hudPad("B", B), hudPadParams(54));
        faceRow.addView(hudPad("A", A), hudPadParams(54));
        rightHud.addView(faceRow);
        LinearLayout systemRow = new LinearLayout(this); systemRow.setGravity(Gravity.CENTER);
        systemRow.addView(hudPad("SELECT", SELECT), hudPadParams(48));
        systemRow.addView(hudPad("START", START), hudPadParams(48));
        rightHud.addView(systemRow);
        LinearLayout shoulderRow = new LinearLayout(this); shoulderRow.setGravity(Gravity.CENTER);
        shoulderRow.addView(hudPad("L", L), hudPadParams(42));
        shoulderRow.addView(hudPad("R", R), hudPadParams(42));
        rightHud.addView(shoulderRow);

        setContentView(root);
        setGameplaySystemUi(true);
        enhancedView.resume();
        frameLoop = new Runnable() {
            @Override public void run() {
                if (!playing) return;
                nativeStep(buttons);
                boolean classicVisible = screen.getVisibility() == View.VISIBLE;
                if (classicVisible && nativeCopyFrame(framePixels)) {
                    frameBitmap.setPixels(framePixels, 0, width, 0, 0, width, height);
                    screen.setImageBitmap(frameBitmap);
                }
                if (enhancedView != null && enhancedView.getVisibility() == View.VISIBLE) {
                    if ((enhancedRenderTick++ & 1) == 0) {
                        enhancedView.updateDialogue(nativeReadEmeraldDialogue());
                        enhancedView.updateBattle(nativeReadEmeraldBattle(battleBuffer) ? battleBuffer : null);\n                        enhancedView.updateStartMenu(nativeReadEmeraldStartMenu(startMenuBuffer) ? startMenuBuffer : null);
                        enhancedView.requestRender();
                    }
                }
                handler.postDelayed(this, 16);
            }
        };
        handler.post(frameLoop);
    }

    private Button hudButton(String label) {
        Button b = button(label);
        b.setTextColor(Color.rgb(255, 246, 226));
        b.setTextSize(12);
        b.setTypeface(Typeface.create("sans-serif-condensed", Typeface.BOLD));
        b.setBackground(panel(0xdd242239, 14));
        b.setPadding(dp(5), 0, dp(5), 0);
        return b;
    }

    private LinearLayout.LayoutParams hudPadParams(int sizeDp) {
        int size = dp(sizeDp);
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(size, size);
        p.setMargins(dp(3), dp(3), dp(3), dp(3));
        return p;
    }

    private Button hudPad(String label, int bit) {
        Button b = hudButton(label);
        b.setTextSize(label.length() > 1 ? 9 : 20);
        GradientDrawable shape = new GradientDrawable();
        shape.setShape(GradientDrawable.OVAL);
        shape.setColor(label.equals("A") || label.equals("B") ? 0xe6a43c58 : 0xd92d344c);
        shape.setStroke(dp(1), 0x99f2d7a0);
        b.setBackground(shape);
        b.setOnTouchListener((v, event) -> {
            int action = event.getActionMasked();
            if (action == MotionEvent.ACTION_DOWN || action == MotionEvent.ACTION_POINTER_DOWN) {
                if (bit != 0) buttons |= bit;
                v.setPressed(true);
                return true;
            }
            if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL
                    || action == MotionEvent.ACTION_POINTER_UP) {
                if (bit != 0) buttons &= ~bit;
                v.setPressed(false);
                return true;
            }
            return true;
        });
        return b;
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
        if (enhancedView != null) enhancedView.pause();
        enhancedView = null;
        nativeClose(); activeRom = null; framePixels = null; frameBitmap = null;
        setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED); showLibrary();
    }
    @Override public void onBackPressed() { if (playing) stopGame(); else super.onBackPressed(); }
    @Override protected void onPause() { if (playing) { buttons = 0; if (frameLoop != null) handler.removeCallbacks(frameLoop); if (enhancedView != null) enhancedView.pause(); } super.onPause(); }
    @Override protected void onResume() { super.onResume(); if (playing && frameLoop != null) { handler.post(frameLoop); if (enhancedView != null && enhancedView.getVisibility() == View.VISIBLE) enhancedView.resume(); } }
    @Override protected void onDestroy() { if (playing) { playing = false; handler.removeCallbacks(frameLoop); nativeClose(); } super.onDestroy(); }
}
