package ai.dreamslate.superdream;

import android.content.Context;
import android.opengl.GLES20;
import android.opengl.GLSurfaceView;
import android.opengl.Matrix;
import android.view.Gravity;
import android.view.View;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.widget.FrameLayout;
import android.widget.TextView;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.FloatBuffer;
import java.util.ArrayList;
import java.util.List;

final class EnhancedFieldView extends FrameLayout {
    private final FieldRenderer renderer;
    private final GLSurfaceView surface;
    private final TextView dialogue;
    private final TextView battleHud;\n    private final TextView startMenuHud;

    EnhancedFieldView(Context context) {
        super(context);
        setBackgroundColor(0xff11101c);
        surface = new GLSurfaceView(context);
        surface.setEGLContextClientVersion(2);
        renderer = new FieldRenderer(context, this);
        surface.setRenderer(renderer);
        surface.setRenderMode(GLSurfaceView.RENDERMODE_WHEN_DIRTY);
        addView(surface, new LayoutParams(-1, -1));
        TextView status = new TextView(context);
        status.setText("ENHANCED FIELD · loading live Emerald scene");
        status.setTextColor(0xffffffff);
        status.setTextSize(14);
        status.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        status.setIncludeFontPadding(false);
        status.setPadding(dp(12), 0, dp(12), 0);
        status.setGravity(Gravity.CENTER);
        status.setBackgroundColor(0x99130f22);
        LayoutParams p = new LayoutParams(-1, dp(42), Gravity.TOP);
        addView(status, p);
        renderer.status = status;

        dialogue = new TextView(context);
        dialogue.setTextColor(0xfffff5df);
        dialogue.setTextSize(17);
        dialogue.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        dialogue.setIncludeFontPadding(false);
        dialogue.setGravity(Gravity.CENTER_VERTICAL);
        dialogue.setMaxLines(2);
        dialogue.setMinLines(2);
        dialogue.setLineSpacing(dp(3), 1.0f);
        dialogue.setPadding(dp(20), dp(12), dp(42), dp(12));
        GradientDrawable panel = new GradientDrawable(
                GradientDrawable.Orientation.TOP_BOTTOM,
                new int[]{0xf02c5555, 0xf0101b2b});
        panel.setCornerRadius(dp(13));
        panel.setStroke(dp(1), 0xffd6ad63);
        panel.setDither(true);
        dialogue.setBackground(panel);
        dialogue.setElevation(dp(10));
        dialogue.setVisibility(View.GONE);
        LayoutParams dialogueParams = new LayoutParams(-1, dp(94), Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL);
        dialogueParams.leftMargin = dp(18);
        dialogueParams.rightMargin = dp(18);
        dialogueParams.bottomMargin = dp(16);
        addView(dialogue, dialogueParams);
        startMenuHud = new TextView(context);
        startMenuHud.setTextColor(0xfffff3d7);
        startMenuHud.setTextSize(17);
        startMenuHud.setTypeface(Typeface.create("sans-serif-condensed", Typeface.BOLD));
        startMenuHud.setGravity(Gravity.CENTER_VERTICAL);
        startMenuHud.setPadding(dp(22), dp(18), dp(22), dp(18));
        GradientDrawable startPanel = new GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,
                new int[]{0xf02c405c, 0xf0101929});
        startPanel.setCornerRadius(dp(15)); startPanel.setStroke(dp(1), 0xffd6ad63);
        startMenuHud.setBackground(startPanel);
        startMenuHud.setVisibility(View.GONE);
        LayoutParams startParams = new LayoutParams(dp(245), -2, Gravity.TOP | Gravity.RIGHT);
        startParams.topMargin=dp(58); startParams.rightMargin=dp(18);
        addView(startMenuHud, startParams);
        battleHud = new TextView(context);
        battleHud.setTextColor(0xfffff4df); battleHud.setTextSize(15);
        battleHud.setTypeface(Typeface.create("sans-serif-medium", Typeface.BOLD));
        battleHud.setPadding(dp(16), dp(10), dp(16), dp(10));
        GradientDrawable battlePanel = new GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,
                new int[]{0xee263d56, 0xee101827});
        battlePanel.setCornerRadius(dp(13)); battlePanel.setStroke(dp(1), 0xffd6ad63);
        battleHud.setBackground(battlePanel); battleHud.setVisibility(View.GONE);
        LayoutParams battleParams = new LayoutParams(-1, dp(78), Gravity.BOTTOM);
        battleParams.leftMargin=dp(18); battleParams.rightMargin=dp(18); battleParams.bottomMargin=dp(16);
        addView(battleHud, battleParams);
        pause();
    }

    private int dp(float v) { return Math.round(v * getResources().getDisplayMetrics().density); }

    void updateDialogue(String value) {
        if (dialogue == null) return;
        if (value == null || value.trim().isEmpty()) {
            if (dialogue.getVisibility() == View.VISIBLE) {
                dialogue.animate().alpha(0f).setDuration(100).withEndAction(() -> {
                    dialogue.setVisibility(View.GONE);
                    dialogue.setAlpha(1f);
                }).start();
            }
            return;
        }
        if (!value.contentEquals(dialogue.getText())) {
            dialogue.setText(value.replace("\\n", "\n"));
            if (dialogue.getVisibility() != View.VISIBLE) {
                dialogue.setAlpha(0f);
                dialogue.setVisibility(View.VISIBLE);
                dialogue.animate().alpha(1f).setDuration(150).start();
            }
        }
    }

    private final int[] lastStartMenu = new int[11];
    private boolean hasStartMenu = false;
    void updateStartMenu(int[] value) {
        if (value == null || value.length < 11 || value[0] != 0x5344534d) {
            if (hasStartMenu) { hasStartMenu=false; startMenuHud.setVisibility(View.GONE); }
            return;
        }
        boolean changed=!hasStartMenu;
        for(int i=0;i<11 && !changed;i++) changed=lastStartMenu[i]!=value[i];
        if(!changed) return;
        System.arraycopy(value,0,lastStartMenu,0,11); hasStartMenu=true;
        String[] labels={"POKÉDEX","POKÉMON","BAG","POKÉNAV","TRAINER CARD","SAVE","OPTIONS","EXIT","RETIRE","UNKNOWN","UNKNOWN","UNKNOWN","BAG"};
        StringBuilder out=new StringBuilder("MENU");
        int count=Math.min(8,Math.max(0,value[1]));
        for(int i=0;i<count;i++){
            int action=value[3+i];
            String label=action>=0 && action<labels.length ? labels[action] : "—";
            out.append(i==value[2] ? "\\n›  " : "\\n    ").append(label);
        }
        startMenuHud.setText(out.toString());
        startMenuHud.setVisibility(View.VISIBLE);
    }

    private final int[] lastBattleHud = new int[26];
    private boolean hasBattleHud = false;
    void updateBattle(int[] value) {
        if (value == null || value.length < 26 || value[0] != 0x53444254) {
            if (hasBattleHud) { hasBattleHud = false; renderer.setBattle(null); battleHud.setVisibility(View.GONE); }
            return;
        }
        boolean changed = !hasBattleHud;
        for (int i=0; i<26 && !changed; i++) changed = lastBattleHud[i] != value[i];
        if (!changed) return;
        System.arraycopy(value, 0, lastBattleHud, 0, 26);
        hasBattleHud = true;
        renderer.setBattle(lastBattleHud);
        StringBuilder line = new StringBuilder("ENHANCED BATTLE");
        int count=Math.min(4,Math.max(0,value[3]));
        for(int i=0;i<count;i++){
            int b=4+i*5;
            line.append(i%2==0 ? "\\nYOUR SIDE  " : "     FOE  ");
            line.append("Species ").append(value[b]).append("  Lv ").append(value[b+3])
                .append("  HP ").append(value[b+1]).append("/").append(value[b+2]);
        }
        battleHud.setText(line.toString()); battleHud.setVisibility(View.VISIBLE);
    }

    void resume() { renderer.active = true; surface.onResume(); surface.requestRender(); }
    void requestRender() { if (renderer.active) surface.requestRender(); }
    void pause() { renderer.active = false; surface.onPause(); }

    private static final class Mesh {
        final FloatBuffer data;
        final int count;
        Mesh(float[] values) {
            data = ByteBuffer.allocateDirect(values.length * 4).order(ByteOrder.nativeOrder()).asFloatBuffer();
            data.put(values).position(0);
            count = values.length / 9;
        }
    }

    private static final class FieldRenderer implements GLSurfaceView.Renderer {
        private static final int SNAPSHOT_SIZE = 8 + 16 * 8;
        private static final float[][] CUBE_FACES = {
            {-1,-1, 1, 1,-1, 1, 1,1,1, -1,1,1, 0,0,1},
            {1,-1,-1, -1,-1,-1, -1,1,-1, 1,1,-1, 0,0,-1},
            {-1,-1,-1, -1,-1,1, -1,1,1, -1,1,-1, -1,0,0},
            {1,-1,1, 1,-1,-1, 1,1,-1, 1,1,1, 1,0,0},
            {-1,1,1, 1,1,1, 1,1,-1, -1,1,-1, 0,1,0},
            {-1,-1,-1, 1,-1,-1, 1,-1,1, -1,-1,1, 0,-1,0}
        };
        private static final int[] CUBE_ORDER = {0,1,2,0,2,3};
        private final Context context;
        private final EnhancedFieldView owner;
        private final int[] snapshot = new int[SNAPSHOT_SIZE];
        private final float[] projection = new float[16], view = new float[16], vp = new float[16];
        private final float[] identity = new float[16];
        private int program, position, normal, color, mvp, loadedMap = Integer.MIN_VALUE;
        private float loadedPlayerX = Float.NaN, loadedPlayerZ = Float.NaN;
        private List<Mesh> meshes = new ArrayList<>();
        private List<Mesh> trainerModel = new ArrayList<>();
        private boolean trainerLoadAttempted = false;
        private final java.util.Map<Integer, List<Mesh>> speciesModels = new java.util.HashMap<>();
        private final java.util.Set<Integer> speciesLoadAttempted = new java.util.HashSet<>();
        private volatile boolean active = true;
        private TextView status;
        private volatile int[] battle;
        private final float[] battleP=new float[16], battleV=new float[16], battleVP=new float[16];
        private final float[] reusableModel=new float[16], reusableCombined=new float[16];
        private final float[] cubeVertices=new float[36*9];
        private final FloatBuffer cubeBuffer=ByteBuffer.allocateDirect(36*9*4).order(ByteOrder.nativeOrder()).asFloatBuffer();

        FieldRenderer(Context context, EnhancedFieldView owner) {
            this.context = context.getApplicationContext();
            this.owner = owner;
            Matrix.setIdentityM(identity, 0);
        }

        @Override public void onSurfaceCreated(javax.microedition.khronos.opengles.GL10 gl,
                                                javax.microedition.khronos.egl.EGLConfig config) {
            String vertex =
                    "uniform mat4 uMvp; attribute vec3 aPosition; attribute vec3 aNormal; attribute vec3 aColor;" +
                    "varying vec3 vColor; varying float vLight;" +
                    "void main(){gl_Position=uMvp*vec4(aPosition,1.0);vColor=aColor;" +
                    "vLight=0.38+0.62*max(dot(normalize(aNormal),normalize(vec3(-0.35,0.85,0.4))),0.0);}";
            String fragment =
                    "precision mediump float; varying vec3 vColor; varying float vLight;" +
                    "void main(){gl_FragColor=vec4(vColor*vLight,1.0);}";
            program = link(vertex, fragment);
            position = GLES20.glGetAttribLocation(program, "aPosition");
            normal = GLES20.glGetAttribLocation(program, "aNormal");
            color = GLES20.glGetAttribLocation(program, "aColor");
            mvp = GLES20.glGetUniformLocation(program, "uMvp");
            GLES20.glEnable(GLES20.GL_DEPTH_TEST);
            GLES20.glClearColor(0.055f, 0.05f, 0.09f, 1f);
        }

        @Override public void onSurfaceChanged(javax.microedition.khronos.opengles.GL10 gl, int width, int height) {
            GLES20.glViewport(0, 0, width, height);
            float aspect = Math.max(0.5f, width / (float)Math.max(1, height));
            float halfHeight = 7.5f;
            Matrix.orthoM(projection, 0, -halfHeight * aspect, halfHeight * aspect, -halfHeight, halfHeight, 0.1f, 240f);
        }

        void setBattle(int[] value) { battle = value == null ? null : value.clone(); }

        @Override public void onDrawFrame(javax.microedition.khronos.opengles.GL10 gl) {
            GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT | GLES20.GL_DEPTH_BUFFER_BIT);
            if (!active || program == 0) return;
            int[] currentBattle = battle;
            if (currentBattle != null && currentBattle.length >= 26 &&
                    currentBattle[0] == 0x53444254 && currentBattle[1] != 0) {
                drawBattle(currentBattle);
                return;
            }
            if (!MainActivity.nativeReadEmeraldField(snapshot) || snapshot[0] != 0x5344454d) {
                setStatus("Enhanced view is waiting for a supported Emerald field map");
                return;
            }
            int map = snapshot[3];
            float px = 10f, pz = 10f;
            int actors = Math.min(16, Math.max(0, snapshot[7] >>> 16));
            for (int i = 0; i < actors; i++) {
                int b = 8 + i * 8;
                if (snapshot[b] == 255) { px = snapshot[b + 1]; pz = snapshot[b + 2]; break; }
            }
            if (map != loadedMap || Float.isNaN(loadedPlayerX) ||
                    Math.abs(px-loadedPlayerX)>20f || Math.abs(pz-loadedPlayerZ)>20f) loadMap(map, px, pz);
            if (meshes.isEmpty()) return;
            // Keep the camera aligned to the map axes instead of looking diagonally across them.
            Matrix.setLookAtM(view, 0, px, 12f, pz + 9.5f, px, 0.8f, pz, 0f, 1f, 0f);
            Matrix.multiplyMM(vp, 0, projection, 0, view, 0);
            GLES20.glUseProgram(program);
            GLES20.glUniformMatrix4fv(mvp, 1, false, vp, 0);
            for (Mesh mesh : meshes) {
                FloatBuffer data = mesh.data;
                data.position(0);
                GLES20.glEnableVertexAttribArray(position);
                GLES20.glVertexAttribPointer(position, 3, GLES20.GL_FLOAT, false, 36, data);
                data.position(3);
                GLES20.glEnableVertexAttribArray(normal);
                GLES20.glVertexAttribPointer(normal, 3, GLES20.GL_FLOAT, false, 36, data);
                data.position(6);
                GLES20.glEnableVertexAttribArray(color);
                GLES20.glVertexAttribPointer(color, 3, GLES20.GL_FLOAT, false, 36, data);
                GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, mesh.count);
            }
            // The terrain pack may contain tall props at the player coordinate. Draw the
            // trainer as a foreground actor so it cannot disappear inside those meshes.
            GLES20.glDisable(GLES20.GL_DEPTH_TEST);
            drawHero(px, pz, vp);
            GLES20.glEnable(GLES20.GL_DEPTH_TEST);
            GLES20.glDisableVertexAttribArray(position);
            GLES20.glDisableVertexAttribArray(normal);
            GLES20.glDisableVertexAttribArray(color);
        }


        // Dedicated battle camera and court. Species/HP come from live game RAM;
        // body meshes remain stand-ins until the iOS rig and move-animation system is ported.
        private void drawBattle(int[] state) {
            GLES20.glEnable(GLES20.GL_DEPTH_TEST);
            Matrix.orthoM(battleP,0,-8.2f,8.2f,-5.2f,5.2f,0.1f,80f);
            Matrix.setLookAtM(battleV,0,0f,8.5f,12f,0f,0.2f,0f,0f,1f,0f);
            Matrix.multiplyMM(battleVP,0,battleP,0,battleV,0);
            GLES20.glUseProgram(program);
            GLES20.glEnableVertexAttribArray(position); GLES20.glEnableVertexAttribArray(normal);
            GLES20.glEnableVertexAttribArray(color);
            drawBodyPart(0f,0f,-0.22f,6.7f,0.22f,4.0f,0.20f,0.34f,0.30f,battleVP);
            drawBodyPart(-3.6f,0f,0.02f,2.1f,0.10f,1.25f,0.24f,0.52f,0.40f,battleVP);
            drawBodyPart(3.6f,0f,0.02f,2.1f,0.10f,1.25f,0.48f,0.30f,0.28f,battleVP);
            int count=Math.min(4,Math.max(0,state[3]));
            for(int i=0;i<count;i++){
                int b=4+i*5; float x=(i%2==0?-3.6f:3.6f)+(i>=2?(i%2==0?0.7f:-0.7f):0f);
                float z=i<2?(i%2==0?1.3f:-1.3f):(i%2==0?0.3f:-0.3f);
                float hp=state[b+2]>0?Math.max(0f,Math.min(1f,state[b+1]/(float)state[b+2])):0f;
                float red=i%2==0?0.20f:0.82f, green=i%2==0?0.68f:0.30f, blue=i%2==0?0.92f:0.24f;
                List<Mesh> authentic = loadSpeciesModel(state[b]);
                if (!authentic.isEmpty()) {
                    drawPackedModel(authentic, x, z, 0.82f, battleVP);
                } else {
                    drawBodyPart(x,z,0.90f,0.78f,0.88f,0.72f,red*Math.max(.2f,hp),green*Math.max(.2f,hp),blue*Math.max(.2f,hp),battleVP);
                    drawBodyPart(x,z,1.75f,0.58f,0.52f,0.55f,red,green,blue,battleVP);
                }
                drawBodyPart(x,z+0.92f,0.12f,0.82f,0.08f,0.10f,0.10f,0.10f,0.12f,battleVP);
                if(hp>0) drawBodyPart(x-0.82f+0.82f*hp,z+0.92f,0.14f,0.82f*hp,0.09f,0.11f,0.22f,0.88f,0.42f,battleVP);
            }
            setStatus("Enhanced battle court · live Emerald state · rig/animation port pending");
            GLES20.glDisableVertexAttribArray(position); GLES20.glDisableVertexAttribArray(normal);
            GLES20.glDisableVertexAttribArray(color);
        }

        private void loadTrainerModel() {
            trainerLoadAttempted = true;
            try {
                JSONObject scene;
                try (InputStream in = GraphicsPackStorage.open(context, GraphicsPackCatalog.ROM,
                        "humans/0/scene.json")) {
                    scene = new JSONObject(new String(readAll(in), java.nio.charset.StandardCharsets.UTF_8));
                }
                int bytes = scene.getInt("bytes");
                if (bytes < 1 || bytes > 32 * 1024 * 1024) throw new IllegalArgumentException("Invalid trainer mesh size");
                byte[] raw;
                try (InputStream in = GraphicsPackStorage.open(context, GraphicsPackCatalog.ROM,
                        "humans/0/scene.bin")) { raw = readAll(in); }
                if (raw.length != bytes) throw new IllegalArgumentException("Trainer mesh size mismatch");
                ByteBuffer data = ByteBuffer.wrap(raw).order(ByteOrder.LITTLE_ENDIAN);
                JSONArray chunks = scene.getJSONArray("chunks");
                List<Mesh> loaded = new ArrayList<>();
                for (int i = 0; i < chunks.length(); i++) {
                    JSONObject chunk = chunks.getJSONObject(i);
                    if (chunk.optInt("actor", -1) != 400) continue;
                    int vertex = chunk.getInt("vertex"), start = chunk.getInt("start"), count = chunk.getInt("count");
                    int vertexCount = (start - vertex) / 20;
                    if (vertex < 0 || start <= vertex || (start - vertex) % 20 != 0 ||
                            count < 3 || count % 3 != 0 || start > raw.length ||
                            count > (raw.length - start) / 4 || vertexCount < 1)
                        throw new IllegalArgumentException("Invalid trainer draw chunk");
                    float[] vertices = new float[count * 9];
                    int out = 0;
                    for (int k = 0; k < count; k++) {
                        int index = data.getInt(start + k * 4);
                        if (index < 0 || index >= vertexCount) throw new IllegalArgumentException("Trainer index out of range");
                        int v = vertex + index * 20;
                        vertices[out++] = data.getShort(v) / 768f;
                        vertices[out++] = data.getShort(v + 2) / 768f;
                        vertices[out++] = data.getShort(v + 4) / 768f;
                        vertices[out++] = ((data.get(v + 10) & 255) - 128) / 127f;
                        vertices[out++] = ((data.get(v + 11) & 255) - 128) / 127f;
                        vertices[out++] = ((data.get(v + 12) & 255) - 128) / 127f;
                        float r = (data.get(v + 14) & 255) / 160f;
                        float g = (data.get(v + 15) & 255) / 160f;
                        float b = (data.get(v + 16) & 255) / 160f;
                        vertices[out++] = Math.min(1f, r * r);
                        vertices[out++] = Math.min(1f, g * g);
                        vertices[out++] = Math.min(1f, b * b);
                    }
                    loaded.add(new Mesh(vertices));
                }
                trainerModel = loaded;
                setStatus(loaded.isEmpty() ? "Trainer costume not present in installed graphics pack" :
                        "Enhanced 3D field · authentic packed trainer mesh loaded");
            } catch (Exception error) {
                setStatus("Trainer model unavailable: " +
                        (error.getMessage() == null ? error.getClass().getSimpleName() : error.getMessage()));
            }
        }

        private List<Mesh> loadSpeciesModel(int species) {
            if (speciesLoadAttempted.contains(species)) return speciesModels.getOrDefault(species, java.util.Collections.emptyList());
            speciesLoadAttempted.add(species);
            List<Mesh> loaded = new ArrayList<>();
            try {
                String root = "dex/" + species + "/";
                JSONObject scene;
                try (InputStream in = GraphicsPackStorage.open(context, GraphicsPackCatalog.ROM, root + "scene.json")) {
                    scene = new JSONObject(new String(readAll(in), java.nio.charset.StandardCharsets.UTF_8));
                }
                int bytes = scene.getInt("bytes");
                if (bytes < 1 || bytes > 48 * 1024 * 1024) throw new IllegalArgumentException("Invalid Pokémon mesh size");
                byte[] raw;
                try (InputStream in = GraphicsPackStorage.open(context, GraphicsPackCatalog.ROM, root + "scene.bin")) { raw = readAll(in); }
                if (raw.length != bytes) throw new IllegalArgumentException("Pokémon mesh size mismatch");
                ByteBuffer data = ByteBuffer.wrap(raw).order(ByteOrder.LITTLE_ENDIAN);
                JSONArray chunks = scene.getJSONArray("chunks");
                for (int i=0;i<chunks.length();i++) {
                    JSONObject chunk = chunks.getJSONObject(i);
                    int actor = chunk.optInt("actor", -1);
                    if (actor != species && actor != 256) continue;
                    int vertex=chunk.getInt("vertex"), start=chunk.getInt("start"), count=chunk.getInt("count");
                    int vertexCount=(start-vertex)/20;
                    if(vertex<0||start<=vertex||(start-vertex)%20!=0||count<3||count%3!=0||
                            start>raw.length||count>(raw.length-start)/4||vertexCount<1)
                        throw new IllegalArgumentException("Invalid Pokémon draw chunk");
                    float[] vertices=new float[count*9]; int out=0;
                    for(int k=0;k<count;k++) {
                        int index=data.getInt(start+k*4);
                        if(index<0||index>=vertexCount)throw new IllegalArgumentException("Pokémon index out of range");
                        int v=vertex+index*20;
                        vertices[out++]=data.getShort(v)/768f;
                        vertices[out++]=data.getShort(v+2)/768f;
                        vertices[out++]=data.getShort(v+4)/768f;
                        vertices[out++]=((data.get(v+10)&255)-128)/127f;
                        vertices[out++]=((data.get(v+11)&255)-128)/127f;
                        vertices[out++]=((data.get(v+12)&255)-128)/127f;
                        float r=(data.get(v+14)&255)/160f, g=(data.get(v+15)&255)/160f, b=(data.get(v+16)&255)/160f;
                        vertices[out++]=Math.min(1f,r*r); vertices[out++]=Math.min(1f,g*g); vertices[out++]=Math.min(1f,b*b);
                    }
                    loaded.add(new Mesh(vertices));
                }
                if (!loaded.isEmpty()) setStatus("Enhanced battle · authentic Pokémon mesh " + species + " loaded");
            } catch (Exception ignored) {
                // The signed pack may not contain this optional appearance.
            }
            speciesModels.put(species, loaded);
            return loaded;
        }

        private void drawPackedModel(List<Mesh> parts, float x, float z, float scale, float[] camera) {
            Matrix.setIdentityM(reusableModel,0);
            Matrix.translateM(reusableModel,0,x,0f,z);
            Matrix.scaleM(reusableModel,0,scale,scale,scale);
            Matrix.multiplyMM(reusableCombined,0,camera,0,reusableModel,0);
            GLES20.glUniformMatrix4fv(mvp,1,false,reusableCombined,0);
            for(Mesh part:parts) {
                FloatBuffer data=part.data; data.position(0);
                GLES20.glVertexAttribPointer(position,3,GLES20.GL_FLOAT,false,36,data);
                data.position(3);
                GLES20.glVertexAttribPointer(normal,3,GLES20.GL_FLOAT,false,36,data);
                data.position(6);
                GLES20.glVertexAttribPointer(color,3,GLES20.GL_FLOAT,false,36,data);
                GLES20.glDrawArrays(GLES20.GL_TRIANGLES,0,part.count);
            }
        }

        private void drawHero(float x, float z, float[] matrix) {
            // The iOS pack's authored player costume is humans/0. Decode its
            // scene.bin chunks and render the real mesh instead of a cube proxy.
            if (!trainerLoadAttempted) loadTrainerModel();
            if (!trainerModel.isEmpty()) {
                Matrix.setIdentityM(reusableModel, 0);
                Matrix.translateM(reusableModel, 0, x, 0f, z);
                Matrix.multiplyMM(reusableCombined, 0, matrix, 0, reusableModel, 0);
                GLES20.glUseProgram(program);
                GLES20.glUniformMatrix4fv(mvp, 1, false, reusableCombined, 0);
                GLES20.glEnableVertexAttribArray(position);
                GLES20.glEnableVertexAttribArray(normal);
                GLES20.glEnableVertexAttribArray(color);
                for (Mesh part : trainerModel) {
                    FloatBuffer data = part.data;
                    data.position(0);
                    GLES20.glVertexAttribPointer(position, 3, GLES20.GL_FLOAT, false, 36, data);
                    data.position(3);
                    GLES20.glVertexAttribPointer(normal, 3, GLES20.GL_FLOAT, false, 36, data);
                    data.position(6);
                    GLES20.glVertexAttribPointer(color, 3, GLES20.GL_FLOAT, false, 36, data);
                    GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, part.count);
                }
                GLES20.glDisableVertexAttribArray(position);
                GLES20.glDisableVertexAttribArray(normal);
                GLES20.glDisableVertexAttribArray(color);
                return;
            }
            // Visible fallback only when the selected graphics pack has no player mesh.
            drawBodyPart(x, z, 0.92f, 0.38f, 0.48f, 0.30f,
                    0.82f, 0.18f, 0.20f, matrix); // red cap
            drawBodyPart(x, z, 0.70f, 0.42f, 0.40f, 0.24f,
                    0.92f, 0.72f, 0.48f, matrix); // face
            drawBodyPart(x, z, 0.42f, 0.50f, 0.34f, 0.42f,
                    0.12f, 0.48f, 0.92f, matrix); // jacket
            drawBodyPart(x - 0.24f, z, 0.40f, 0.15f, 0.36f, 0.16f,
                    0.92f, 0.72f, 0.48f, matrix);
            drawBodyPart(x + 0.24f, z, 0.40f, 0.12f, 0.30f, 0.12f,
                    0.92f, 0.72f, 0.48f, matrix);
            drawBodyPart(x - 0.12f, z, 0.12f, 0.16f, 0.40f, 0.18f,
                    0.12f, 0.16f, 0.28f, matrix);
            drawBodyPart(x + 0.12f, z, 0.12f, 0.13f, 0.34f, 0.14f,
                    0.12f, 0.16f, 0.28f, matrix);
        }

        private void drawBodyPart(float x, float z, float y, float sx, float sy, float sz,
                                  float red, float green, float blue, float[] matrix) {
            fillBoxVertices(red, green, blue);
            Matrix.setIdentityM(reusableModel, 0);
            Matrix.translateM(reusableModel, 0, x, y, z);
            Matrix.scaleM(reusableModel, 0, sx, sy, sz);
            Matrix.multiplyMM(reusableCombined, 0, matrix, 0, reusableModel, 0);
            GLES20.glUniformMatrix4fv(mvp, 1, false, reusableCombined, 0);
            cubeBuffer.position(0); GLES20.glVertexAttribPointer(position, 3, GLES20.GL_FLOAT, false, 36, cubeBuffer);
            cubeBuffer.position(3); GLES20.glVertexAttribPointer(normal, 3, GLES20.GL_FLOAT, false, 36, cubeBuffer);
            cubeBuffer.position(6); GLES20.glVertexAttribPointer(color, 3, GLES20.GL_FLOAT, false, 36, cubeBuffer);
            GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, 36);
        }

        private void fillBoxVertices(float r, float g, float b) {
            int n = 0;
            for (float[] face : CUBE_FACES) {
                for (int k : CUBE_ORDER) {
                    cubeVertices[n++] = face[k*3];
                    cubeVertices[n++] = face[k*3+1];
                    cubeVertices[n++] = face[k*3+2];
                    cubeVertices[n++] = face[12];
                    cubeVertices[n++] = face[13];
                    cubeVertices[n++] = face[14];
                    cubeVertices[n++] = r;
                    cubeVertices[n++] = g;
                    cubeVertices[n++] = b;
                }
            }
            cubeBuffer.position(0);
            cubeBuffer.put(cubeVertices);
            cubeBuffer.position(0);
        }

        private void loadMap(int id, float playerX, float playerZ) {
            loadedMap = id;
            loadedPlayerX = playerX; loadedPlayerZ = playerZ;
            meshes = new ArrayList<>();
            try {
                boolean townOrigin = id == 0x0900;
                int assetId = townOrigin ? 0x1000 : id;
                String stem = (assetId & 255) + "." + (assetId >>> 8);
                JSONObject header;
                try (InputStream in = GraphicsPackStorage.open(context, GraphicsPackCatalog.ROM, "regions/" + stem + ".json")) {
                    header = new JSONObject(new String(readAll(in), java.nio.charset.StandardCharsets.UTF_8));
                }
                int bytes = header.getInt("bytes");
                if (bytes < 1 || bytes > 134217728) throw new IllegalArgumentException("Invalid region mesh size");
                byte[] raw;
                try (InputStream in = GraphicsPackStorage.open(context, GraphicsPackCatalog.ROM, "regions/" + stem + ".bin")) {
                    raw = readAll(in);
                }
                if (raw.length != bytes) throw new IllegalArgumentException("Region mesh size does not match its signed metadata");
                JSONArray chunks = header.getJSONArray("chunks");
                ByteBuffer data = ByteBuffer.wrap(raw).order(ByteOrder.LITTLE_ENDIAN);

                List<Integer> order = new ArrayList<>();
                for (int i=0;i<chunks.length();i++) order.add(i);
                order.sort((a,b) -> {
                    try {
                        JSONObject ca=chunks.getJSONObject(a), cb=chunks.getJSONObject(b);
                        float ax=(float)ca.getDouble("x")-playerX, az=(float)ca.getDouble("z")-playerZ;
                        float bx=(float)cb.getDouble("x")-playerX, bz=(float)cb.getDouble("z")-playerZ;
                        return Float.compare(ax*ax+az*az,bx*bx+bz*bz);
                    } catch(Exception ignored) { return Integer.compare(a,b); }
                });

                // Keep decoded geometry bounded on phones: nearest chunks first,
                // with a 600k-index (~21.6 MiB) working-set budget.
                int remaining=600000, selected=0;
                for (int chunkIndex : order) {
                    if (remaining < 3) break;
                    JSONObject c=chunks.getJSONObject(chunkIndex);
                    float tx=(float)c.getDouble("x"), tz=(float)c.getDouble("z");
                    float dx=tx-playerX, dz=tz-playerZ;
                    if (dx*dx+dz*dz > 52f*52f) continue;
                    int start=c.getInt("start"), count=c.getInt("count"), vertex=c.getInt("vertex");
                    int vertexCount=(start-vertex)/20;
                    if(vertex<0||start<=vertex||(start-vertex)%20!=0||count<=0||count%3!=0||
                            start>raw.length||count>(raw.length-start)/4||vertexCount<=0)
                        throw new IllegalArgumentException("Invalid region chunk bounds");
                    int drawCount=Math.min(count,remaining-(remaining%3));
                    if(drawCount<3) break;
                    float scale=(float)c.getDouble("scale"), yaw=(float)c.getDouble("yaw");
                    float yOffset=(float)c.optDouble("y",0), co=(float)Math.cos(yaw), si=(float)Math.sin(yaw);
                    float[] vertices=new float[drawCount*9];
                    int out=0;
                    for(int k=0;k<drawCount;k++) {
                        int index=data.getInt(start+k*4);
                        if(index<0||index>=vertexCount)throw new IllegalArgumentException("Invalid region triangle index");
                        int v=vertex+index*20;
                        float x=data.getShort(v)/768f, py=data.getShort(v+2)/768f, z=data.getShort(v+4)/768f;
                        float wx=(x*co-z*si)*scale+tx, wz=(x*si+z*co)*scale+tz;
                        if(townOrigin)wz-=header.optInt("height",0);
                        float nx=(data.get(v+10)&255)/127.5f-1f, ny=(data.get(v+11)&255)/127.5f-1f, nz=(data.get(v+12)&255)/127.5f-1f;
                        float r=(data.get(v+14)&255)/160f, g=(data.get(v+15)&255)/160f, b=(data.get(v+16)&255)/160f;
                        vertices[out++]=wx; vertices[out++]=py*scale+yOffset; vertices[out++]=wz;
                        vertices[out++]=nx; vertices[out++]=ny; vertices[out++]=nz;
                        vertices[out++]=Math.min(1f,r*r); vertices[out++]=Math.min(1f,g*g); vertices[out++]=Math.min(1f,b*b);
                    }
                    meshes.add(new Mesh(vertices));
                    remaining-=drawCount;
                    selected++;
                }
                if(meshes.isEmpty() && !order.isEmpty()) {
                    JSONObject c=chunks.getJSONObject(order.get(0));
                    int start=c.getInt("start"), count=c.getInt("count"), vertex=c.getInt("vertex");
                    int vertexCount=(start-vertex)/20, drawCount=Math.min(count,600000);
                    if(vertex<0||start<=vertex||(start-vertex)%20!=0||count<=0||count%3!=0||
                            start>raw.length||count>(raw.length-start)/4||vertexCount<=0)
                        throw new IllegalArgumentException("Invalid nearest region chunk");
                    float tx=(float)c.getDouble("x"), tz=(float)c.getDouble("z"), scale=(float)c.getDouble("scale"), yaw=(float)c.getDouble("yaw");
                    float yOffset=(float)c.optDouble("y",0), co=(float)Math.cos(yaw), si=(float)Math.sin(yaw);
                    float[] vertices=new float[drawCount*9]; int out=0;
                    for(int k=0;k<drawCount;k++) {
                        int index=data.getInt(start+k*4); if(index<0||index>=vertexCount)throw new IllegalArgumentException("Invalid region triangle index");
                        int v=vertex+index*20;
                        float x=data.getShort(v)/768f, py=data.getShort(v+2)/768f, z=data.getShort(v+4)/768f;
                        float wx=(x*co-z*si)*scale+tx, wz=(x*si+z*co)*scale+tz;
                        if(townOrigin)wz-=header.optInt("height",0);
                        float nx=(data.get(v+10)&255)/127.5f-1f, ny=(data.get(v+11)&255)/127.5f-1f, nz=(data.get(v+12)&255)/127.5f-1f;
                        float r=(data.get(v+14)&255)/160f, g=(data.get(v+15)&255)/160f, b=(data.get(v+16)&255)/160f;
                        vertices[out++]=wx; vertices[out++]=py*scale+yOffset; vertices[out++]=wz;
                        vertices[out++]=nx; vertices[out++]=ny; vertices[out++]=nz;
                        vertices[out++]=Math.min(1f,r*r); vertices[out++]=Math.min(1f,g*g); vertices[out++]=Math.min(1f,b*b);
                    }
                    meshes.add(new Mesh(vertices)); selected=1;
                }
                setStatus("Enhanced 3D field · " + (townOrigin ? "town origin" : "map " + stem) +
                        " · " + selected + "/" + chunks.length() + " nearby chunks · live player tracking");
            } catch (Exception error) {
                setStatus("3D map unavailable: " + (error.getMessage()==null?error.getClass().getSimpleName():error.getMessage()));
            }
        }

        private void setStatus(String value) {
            TextView label=status;
            if(label!=null && !value.contentEquals(label.getText())) owner.post(() -> { if(status!=null)status.setText(value); });
        }

        private static byte[] readAll(InputStream input) throws Exception {
            ByteArrayOutputStream out=new ByteArrayOutputStream();
            byte[] buffer=new byte[65536]; int n;
            while((n=input.read(buffer))!=-1) { if(out.size()+n>160*1024*1024)throw new IllegalArgumentException("Graphics file is too large"); out.write(buffer,0,n); }
            return out.toByteArray();
        }

        private static int link(String vertex, String fragment) {
            int vs=shader(GLES20.GL_VERTEX_SHADER,vertex), fs=shader(GLES20.GL_FRAGMENT_SHADER,fragment);
            int p=GLES20.glCreateProgram(); GLES20.glAttachShader(p,vs); GLES20.glAttachShader(p,fs); GLES20.glLinkProgram(p);
            int[] status=new int[1]; GLES20.glGetProgramiv(p,GLES20.GL_LINK_STATUS,status,0);
            if(status[0]==0)throw new IllegalStateException("Enhanced field shader link failed: "+GLES20.glGetProgramInfoLog(p));
            GLES20.glDeleteShader(vs); GLES20.glDeleteShader(fs); return p;
        }
        private static int shader(int type,String source) {
            int s=GLES20.glCreateShader(type); GLES20.glShaderSource(s,source); GLES20.glCompileShader(s);
            int[] ok=new int[1]; GLES20.glGetShaderiv(s,GLES20.GL_COMPILE_STATUS,ok,0);
            if(ok[0]==0)throw new IllegalStateException("Enhanced field shader compile failed: "+GLES20.glGetShaderInfoLog(s));
            return s;
        }
    }
}
