package ai.dreamslate.superdream;

import android.content.ContentResolver;
import android.content.Context;
import android.net.Uri;

import androidx.documentfile.provider.DocumentFile;

import java.io.IOException;
import java.io.InputStream;

/** Read-only access to the extracted pack in the user's chosen SAF folder. */
final class GraphicsPackStorage {
    private static final String PREFIX = "Superdream-Emerald-";

    static DocumentFile findRoot(Context context, String revision) throws IOException {
        String direct = context.getSharedPreferences("graphics", Context.MODE_PRIVATE)
                .getString("asset_root_uri", null);
        if (direct != null) {
            DocumentFile selected = DocumentFile.fromTreeUri(context, Uri.parse(direct));
            if (isValidRoot(selected)) return selected;
        }
        String saved = context.getSharedPreferences("graphics", Context.MODE_PRIVATE)
                .getString("folder_uri", null);
        if (saved == null) throw new IOException("Select an extracted Emerald graphics folder first.");
        DocumentFile tree = DocumentFile.fromTreeUri(context, Uri.parse(saved));
        if (tree == null || !tree.isDirectory()) throw new IOException("The graphics folder is unavailable.");
        for (DocumentFile child : tree.listFiles()) {
            String name = child.getName();
            if (child.isDirectory() && name != null && name.startsWith(PREFIX + revision + "-")
                    && child.findFile(".superdream-installed") != null) return child;
        }
        throw new IOException("Emerald graphics are not extracted in the selected folder. Use Import Extracted Assets to select the extracted pack folder.");
    }

    static boolean isValidRoot(DocumentFile root) {
        if (root == null || !root.isDirectory() || root.findFile(".superdream-installed") == null) return false;
        DocumentFile regions = root.findFile("regions");
        if (regions == null || !regions.isDirectory()) return false;
        for (DocumentFile file : regions.listFiles()) {
            String name = file.getName();
            if (file.isFile() && name != null && name.matches("[0-9]+\\.[0-9]+\\.json")) {
                String binary = name.substring(0, name.length() - 5) + ".bin";
                if (regions.findFile(binary) != null) return true;
            }
        }
        return false;
    }

    static InputStream open(Context context, String revision, String relativePath) throws IOException {
        if (relativePath == null || relativePath.isEmpty() || relativePath.startsWith("/")
                || relativePath.contains("\\") || relativePath.contains("..")) {
            throw new IOException("Invalid graphics asset path.");
        }
        DocumentFile current = findRoot(context, revision);
        String[] parts = relativePath.split("/", -1);
        for (int i = 0; i < parts.length; i++) {
            String part = parts[i];
            if (part.isEmpty() || !part.matches("[A-Za-z0-9][A-Za-z0-9._-]{0,79}") || part.endsWith(".")) {
                throw new IOException("Invalid graphics asset path.");
            }
            current = current.findFile(part);
            if (current == null || (i < parts.length - 1 && !current.isDirectory())) {
                throw new IOException("Graphics asset is missing: " + relativePath);
            }
        }
        if (!current.isFile()) throw new IOException("Graphics asset is not a file.");
        InputStream input = context.getContentResolver().openInputStream(current.getUri());
        if (input == null) throw new IOException("Cannot read graphics asset: " + relativePath);
        return input;
    }

    private GraphicsPackStorage() {}
}
