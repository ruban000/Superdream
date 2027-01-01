package ai.dreamslate.superdream;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;

import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.Signature;
import java.security.spec.X509EncodedKeySpec;
import java.security.KeyFactory;
import java.util.Base64;

/** Verifies the publisher's signed graphics catalogue before trusting pack metadata. */
final class GraphicsPackCatalog {
    private static final String INDEX_URL =
            "https://github.com/achimala/superdream/releases/download/graphics/packs.json";
    private static final String SIGNATURE_URL = INDEX_URL + ".sig";
    private static final byte[] ED25519_PREFIX =
            new byte[]{0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00};
    private static final byte[] PUBLISHER_KEY =
            Base64.getDecoder().decode("wfqyA51vOWW5LnkB0OGNvDVgFoyLHmTCBrcvsbt3gk0=");

    static final class Match {
        final String revision, generation, sha256;
        final long bytes;
        final int graphicsVersion, partCount;
        Match(String revision, JSONObject pack) throws Exception {
            this.revision = revision;
            generation = pack.getString("generation");
            sha256 = pack.getString("sha256");
            bytes = pack.getLong("bytes");
            graphicsVersion = pack.optInt("graphicsVersion", 0);
            partCount = pack.getJSONArray("parts").length();
            if (!isHex(revision, 40) || !isHex(generation, 64) || !isHex(sha256, 64)
                    || bytes < 1 || bytes > 8L * 1024 * 1024 * 1024 || partCount < 1 || partCount > 32) {
                throw new IllegalArgumentException("The signed catalogue contains invalid pack metadata.");
            }
        }
    }

    static boolean isUnmeteredWifi(Context context) {
        ConnectivityManager cm = (ConnectivityManager) context.getSystemService(Context.CONNECTIVITY_SERVICE);
        if (cm == null) return false;
        Network active = cm.getActiveNetwork();
        NetworkCapabilities caps = active == null ? null : cm.getNetworkCapabilities(active);
        return caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
                && caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED);
    }

    static String sha1(java.io.File file) throws Exception {
        MessageDigest digest = MessageDigest.getInstance("SHA-1");
        try (InputStream in = new java.io.FileInputStream(file)) {
            byte[] buffer = new byte[65536];
            int n;
            while ((n = in.read(buffer)) != -1) digest.update(buffer, 0, n);
        }
        return hex(digest.digest());
    }

    static Match lookup(String revision) throws Exception {
        if (!isHex(revision, 40)) throw new IllegalArgumentException("Invalid ROM revision.");
        byte[] index = get(INDEX_URL, 256 * 1024);
        byte[] signature = get(SIGNATURE_URL, 64);
        if (signature.length != 64) throw new SecurityException("Invalid catalogue signature length.");
        byte[] encodedKey = new byte[ED25519_PREFIX.length + PUBLISHER_KEY.length];
        System.arraycopy(ED25519_PREFIX, 0, encodedKey, 0, ED25519_PREFIX.length);
        System.arraycopy(PUBLISHER_KEY, 0, encodedKey, ED25519_PREFIX.length, PUBLISHER_KEY.length);
        java.security.PublicKey key = KeyFactory.getInstance("Ed25519")
                .generatePublic(new X509EncodedKeySpec(encodedKey));
        Signature verifier = Signature.getInstance("Ed25519");
        verifier.initVerify(key);
        verifier.update(index);
        if (!verifier.verify(signature)) throw new SecurityException("Graphics catalogue signature did not match.");
        JSONObject catalog = new JSONObject(new String(index, StandardCharsets.UTF_8));
        int version = catalog.getInt("version");
        if (version != 1 && version != 2) throw new IllegalArgumentException("Update Superdream to read this graphics catalogue.");
        JSONObject packs = catalog.getJSONObject("packs");
        if (!packs.has(revision)) return null;
        return new Match(revision, packs.getJSONObject(revision));
    }

    private static byte[] get(String address, int limit) throws Exception {
        URL url = new URL(address);
        for (int redirects = 0; redirects <= 4; redirects++) {
            HttpURLConnection c = (HttpURLConnection) url.openConnection();
            c.setConnectTimeout(15000);
            c.setReadTimeout(30000);
            c.setInstanceFollowRedirects(false);
            c.setRequestProperty("Accept-Encoding", "identity");
            c.setRequestProperty("User-Agent", "Superdream-Android");
            int status = c.getResponseCode();
            if (status >= 300 && status < 400) {
                String location = c.getHeaderField("Location");
                c.disconnect();
                if (location == null || redirects == 4) throw new java.io.IOException("Too many redirects.");
                URL next = new URL(url, location);
                if (!"https".equals(next.getProtocol())) throw new SecurityException("Insecure download redirect.");
                String host = next.getHost().toLowerCase(java.util.Locale.ROOT);
                if (!host.equals("github.com") && !host.equals("release-assets.githubusercontent.com")
                        && !host.equals("objects.githubusercontent.com")) {
                    throw new SecurityException("Untrusted graphics download host.");
                }
                url = next;
                continue;
            }
            if (status != 200) {
                c.disconnect();
                throw new java.io.IOException("Graphics catalogue request failed (HTTP " + status + ").");
            }
            long declared = c.getContentLengthLong();
            if (declared > limit) { c.disconnect(); throw new java.io.IOException("Graphics catalogue is too large."); }
            try (InputStream in = c.getInputStream(); ByteArrayOutputStream out = new ByteArrayOutputStream()) {
                byte[] buffer = new byte[4096];
                int n;
                while ((n = in.read(buffer)) != -1) {
                    if (out.size() + n > limit) throw new java.io.IOException("Graphics catalogue is too large.");
                    out.write(buffer, 0, n);
                }
                return out.toByteArray();
            } finally { c.disconnect(); }
        }
        throw new java.io.IOException("Graphics catalogue unavailable.");
    }

    private static boolean isHex(String value, int length) {
        if (value == null || value.length() != length) return false;
        for (int i = 0; i < value.length(); i++) {
            char c = value.charAt(i);
            if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return false;
        }
        return true;
    }
    private static String hex(byte[] bytes) {
        StringBuilder out = new StringBuilder(bytes.length * 2);
        for (byte b : bytes) out.append(String.format(java.util.Locale.ROOT, "%02x", b & 255));
        return out.toString();
    }
    private GraphicsPackCatalog() {}
}
