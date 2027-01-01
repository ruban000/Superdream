package ai.dreamslate.superdream;
import android.content.Context;
import android.net.*;
import org.json.*;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.security.spec.X509EncodedKeySpec;
import java.util.*;

final class GraphicsPackCatalog {
 static final String ROM="f3ae088181bf583e55daf962a92bb46f4f1d07b7";
 private static final String URL="https://github.com/achimala/superdream/releases/download/graphics/packs.json";
 private static final byte[] PREFIX={0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00};
 private static final byte[] KEY=Base64.getDecoder().decode("wfqyA51vOWW5LnkB0OGNvDVgFoyLHmTCBrcvsbt3gk0=");
 static final class Part { final String url,sha256; final long bytes,decodedBytes;
  Part(JSONObject o,int version)throws Exception {url=o.getString("url");sha256=o.getString("sha256");bytes=o.getLong("bytes");decodedBytes=version==2?o.getLong("decodedBytes"):bytes;
   java.net.URL u=new java.net.URL(url);
   if(!hex(sha256,64)||bytes<1||bytes>2147483647L||decodedBytes<1||decodedBytes>2147483647L||!u.getProtocol().equals("https")||!u.getHost().equals("github.com")||!u.getPath().startsWith("/achimala/superdream/releases/download/")||u.getQuery()!=null)throw new SecurityException("Invalid signed graphics part");}}
 static final class Match {final String revision,generation,sha256;final long bytes;final int graphicsVersion,version;final List<Part> parts;
  Match(String r,JSONObject p,int v)throws Exception {revision=r;generation=p.getString("generation");sha256=p.getString("sha256");bytes=p.getLong("bytes");graphicsVersion=p.optInt("graphicsVersion",0);version=v;
   JSONArray a=p.getJSONArray("parts");if(!hex(r,40)||!hex(generation,64)||!hex(sha256,64)||bytes<1||bytes>8589934592L||p.optInt("format",1)!=1||a.length()<1||a.length()>32)throw new SecurityException("Invalid signed pack metadata");
   parts=new ArrayList<>();long sum=0;Set<String> urls=new HashSet<>();for(int i=0;i<a.length();i++){Part q=new Part(a.getJSONObject(i),v);if(!urls.add(q.url))throw new SecurityException("Duplicate part");parts.add(q);sum=Math.addExact(sum,q.decodedBytes);}if(sum!=bytes)throw new SecurityException("Signed pack size mismatch");}}
 static boolean isUnmeteredWifi(Context c){ConnectivityManager m=(ConnectivityManager)c.getSystemService(Context.CONNECTIVITY_SERVICE);Network n=m==null?null:m.getActiveNetwork();NetworkCapabilities x=n==null?null:m.getNetworkCapabilities(n);return x!=null&&x.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)&&x.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED);}
 static String sha1(File f)throws Exception{return hash(f,"SHA-1");}
 static String hash(File f,String a)throws Exception{MessageDigest d=MessageDigest.getInstance(a);try(InputStream i=new FileInputStream(f)){byte[] b=new byte[65536];int n;while((n=i.read(b))!=-1)d.update(b,0,n);}return hex(d.digest());}
 static Match lookup(String revision)throws Exception{
  byte[] data=get(URL,262144),sig=get(URL+".sig",64);if(sig.length!=64)throw new SecurityException("Invalid catalogue signature");
  byte[] x=new byte[PREFIX.length+KEY.length];System.arraycopy(PREFIX,0,x,0,PREFIX.length);System.arraycopy(KEY,0,x,PREFIX.length,KEY.length);
  Signature v=Signature.getInstance("Ed25519");v.initVerify(KeyFactory.getInstance("Ed25519").generatePublic(new X509EncodedKeySpec(x)));v.update(data);if(!v.verify(sig))throw new SecurityException("Graphics catalogue signature failed");
  JSONObject c=new JSONObject(new String(data,StandardCharsets.UTF_8));int ver=c.getInt("version");if(ver!=1&&ver!=2)throw new IOException("Update Superdream to read this catalogue");
  JSONObject p=c.getJSONObject("packs");return p.has(revision)?new Match(revision,p.getJSONObject(revision),ver):null;
 }
 static byte[] get(String address,int limit)throws Exception{java.net.URL u=new java.net.URL(address);for(int k=0;k<5;k++){HttpURLConnection c=(HttpURLConnection)u.openConnection();c.setConnectTimeout(15000);c.setReadTimeout(30000);c.setInstanceFollowRedirects(false);c.setRequestProperty("Accept-Encoding","identity");int s=c.getResponseCode();if(s>=300&&s<400){String l=c.getHeaderField("Location");c.disconnect();if(l==null||k==4)throw new IOException("Too many redirects");java.net.URL n=new java.net.URL(u,l);String h=n.getHost().toLowerCase(Locale.ROOT);if(!n.getProtocol().equals("https")||!(h.equals("github.com")||h.equals("release-assets.githubusercontent.com")||h.equals("objects.githubusercontent.com")))throw new SecurityException("Untrusted redirect");u=n;continue;}if(s!=200){c.disconnect();throw new IOException("HTTP "+s);}try(InputStream i=c.getInputStream();ByteArrayOutputStream o=new ByteArrayOutputStream()){byte[] b=new byte[4096];int n;while((n=i.read(b))!=-1){if(o.size()+n>limit)throw new IOException("Response too large");o.write(b,0,n);}return o.toByteArray();}finally{c.disconnect();}}throw new IOException("Download unavailable");}
 static boolean hex(String s,int n){return s!=null&&s.matches("[0-9a-f]{"+n+"}");}
 static String hex(byte[] b){StringBuilder s=new StringBuilder();for(byte x:b)s.append(String.format(Locale.ROOT,"%02x",x&255));return s.toString();}
 private GraphicsPackCatalog(){}
}