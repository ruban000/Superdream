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
        String saved = context.getSharedPreferences("graphics", Context.MODE_PRIVATE)
                .getString("folder_uri", null);
        if (saved == null) throw new IOException("Choose the graphics save folder first.");
        DocumentFile tree = DocumentFile.fromTreeUri(context, Uri.parse(saved));
        if (tree == null || !tree.isDirectory()) throw new IOException("The graphics folder is unavailable.");
        for (DocumentFile child : tree.listFiles()) {
            String name = child.getName();
            if (child.isDirectory() && name != null && name.startsWith(PREFIX + revision + "-")
                    && child.findFile(".superdream-installed") != null) return child;
        }
        throw new IOException("Emerald graphics are not extracted in the selected folder.");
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
