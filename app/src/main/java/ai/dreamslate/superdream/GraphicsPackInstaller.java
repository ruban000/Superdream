package ai.dreamslate.superdream;
import android.content.Context;
import org.brotli.dec.BrotliInputStream;
import androidx.documentfile.provider.DocumentFile;
import org.json.*;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.util.*;

/** Streams signed pack parts into a private staging archive and validates the archive inventory. */
final class GraphicsPackInstaller {
 interface ProgressListener { void onProgress(long done,long total,String phase); }
 static DocumentFile install(Context c,GraphicsPackCatalog.Match p,DocumentFile saveFolder,ProgressListener listener)throws Exception{
  long transferTotal=p.parts.stream().mapToLong(x->x.bytes).sum(); final long[] transferred={0};
  File root=new File(c.getFilesDir(),"Graphics");if(!root.exists()&&!root.mkdirs())throw new IOException("Cannot create graphics storage");
  long need=p.bytes+Math.max(p.bytes,p.parts.stream().mapToLong(x->x.bytes).max().orElse(0))+64L*1024*1024;if(root.getUsableSpace()<need)throw new IOException("Not enough free storage");
  File stage=new File(root,".stage-"+UUID.randomUUID());if(!stage.mkdir())throw new IOException("Cannot create staging folder");File archive=new File(stage,"base.prismpack");
  try{MessageDigest all=MessageDigest.getInstance("SHA-256");try(OutputStream out=new BufferedOutputStream(new FileOutputStream(archive))){for(GraphicsPackCatalog.Part part:p.parts){File transfer=new File(stage,"part");download(part,transfer,transferred[0],transferTotal,listener);transferred[0]+=part.bytes;if(p.version==1)copy(transfer,out,all,part.decodedBytes);else expand(transfer,part.decodedBytes,out,all);transfer.delete();}}
   if(archive.length()!=p.bytes||!GraphicsPackCatalog.hex(all.digest()).equals(p.sha256))throw new SecurityException("Archive checksum mismatch");
   if(saveFolder!=null){
    if(!saveFolder.isDirectory()||!saveFolder.canWrite())throw new IOException("The selected graphics folder is no longer writable. Choose it again.");
    String name="Superdream-Emerald-"+p.revision+"-"+p.generation+".prismpack";
    DocumentFile old=saveFolder.findFile(name);if(old!=null&&!old.delete())throw new IOException("Cannot replace the previous downloaded graphics archive.");
    DocumentFile saved=saveFolder.createFile("application/octet-stream",name);if(saved==null)throw new IOException("Cannot save the downloaded archive in your selected folder.");
    try(InputStream src=new FileInputStream(archive);OutputStream dst=c.getContentResolver().openOutputStream(saved.getUri(),"w")){
     if(dst==null)throw new IOException("Cannot write the downloaded archive to your selected folder.");
     byte[] b=new byte[65536];int n;while((n=src.read(b))!=-1)dst.write(b,0,n);
    }
   }
   return activate(c,stage,archive,p,saveFolder,listener);
  }catch(Exception e){throw e;}finally{delete(stage);}
 }
 static DocumentFile importArchive(Context c,GraphicsPackCatalog.Match p,InputStream input,DocumentFile saveFolder,ProgressListener listener)throws Exception{
  File root=new File(c.getFilesDir(),"Graphics");if(!root.exists()&&!root.mkdirs())throw new IOException("Cannot create graphics storage");
  if(p.bytes>root.getUsableSpace()-64L*1024*1024)throw new IOException("Not enough free storage");
  File stage=new File(root,".stage-import-"+UUID.randomUUID());if(!stage.mkdir())throw new IOException("Cannot create import staging folder");
  File archive=new File(stage,"base.prismpack");
  try {
   MessageDigest digest=MessageDigest.getInstance("SHA-256");long total=0;
   try(InputStream in=input;OutputStream out=new BufferedOutputStream(new FileOutputStream(archive))){
    byte[] b=new byte[65536];int n;while((n=in.read(b))!=-1){total+=n;if(total>p.bytes)throw new IOException("Selected archive is larger than the signed graphics pack");digest.update(b,0,n);out.write(b,0,n);if(listener!=null)listener.onProgress(total,p.bytes,"Importing downloaded graphics pack…");}
   }
   if(total!=p.bytes||!GraphicsPackCatalog.hex(digest.digest()).equals(p.sha256))throw new SecurityException("Downloaded archive does not match the signed Emerald graphics pack");
   return activate(c,stage,archive,p,saveFolder,listener);
  } finally {delete(stage);}
 }
 private static DocumentFile activate(Context context,File stage,File archive,GraphicsPackCatalog.Match p,DocumentFile saveFolder,ProgressListener listener)throws Exception{
   if(saveFolder==null||!saveFolder.isDirectory()||!saveFolder.canWrite())throw new IOException("Choose a writable graphics folder first.");
   if(listener!=null)listener.onProgress(0,1,"Preparing selected graphics folder…");
   String folderName="Superdream-Emerald-"+p.revision+"-"+p.generation;
   DocumentFile target=saveFolder.findFile(folderName);
   if(target!=null&&!target.delete())throw new IOException("Cannot replace the previous extracted graphics folder.");
   target=saveFolder.createDirectory(folderName);
   if(target==null)throw new IOException("Cannot create the extracted graphics folder in your selected location.");
   try {
     extract(context,archive,target,p,listener);
     DocumentFile marker=target.createFile("application/octet-stream",".superdream-installed");
     if(marker==null)throw new IOException("Cannot write graphics installation marker.");
     try(OutputStream out=context.getContentResolver().openOutputStream(marker.getUri(),"w")){
       if(out==null)throw new IOException("Cannot write graphics installation marker.");
       out.write((p.revision+"\\n"+p.generation+"\\n"+p.graphicsVersion+"\\n").getBytes(StandardCharsets.UTF_8));
     }
     return target;
   } catch(Exception error) { target.delete(); throw error; }
 }
 private static void download(GraphicsPackCatalog.Part p,File f,long offset,long grandTotal,ProgressListener listener)throws Exception{
  URL u=new URL(p.url);for(int k=0;k<5;k++){HttpURLConnection c=(HttpURLConnection)u.openConnection();c.setConnectTimeout(20000);c.setReadTimeout(120000);c.setInstanceFollowRedirects(false);c.setRequestProperty("Accept-Encoding","identity");int s=c.getResponseCode();
   if(s>=300&&s<400){String l=c.getHeaderField("Location");c.disconnect();if(l==null||k==4)throw new IOException("Redirect limit");URL n=new URL(u,l);String h=n.getHost().toLowerCase(Locale.ROOT);if(!n.getProtocol().equals("https")||!(h.equals("github.com")||h.equals("release-assets.githubusercontent.com")||h.equals("objects.githubusercontent.com")))throw new SecurityException("Untrusted part redirect");u=n;continue;}
   if(s!=200){c.disconnect();throw new IOException("Pack part HTTP "+s);}MessageDigest d=MessageDigest.getInstance("SHA-256");long total=0;
   try(InputStream in=c.getInputStream();OutputStream out=new BufferedOutputStream(new FileOutputStream(f))){byte[] b=new byte[65536];int n;while((n=in.read(b))!=-1){total+=n;if(total>p.bytes)throw new IOException("Part too large");d.update(b,0,n);out.write(b,0,n);if(listener!=null)listener.onProgress(offset+total, grandTotal, "Downloading graphics pack…");}}finally{c.disconnect();}
   if(total!=p.bytes||!GraphicsPackCatalog.hex(d.digest()).equals(p.sha256))throw new SecurityException("Part checksum mismatch");return;}throw new IOException("Part unavailable");
 }
 private static void copy(File f,OutputStream o,MessageDigest d,long expected)throws Exception{try(InputStream i=new FileInputStream(f)){byte[] b=new byte[65536];int n;long total=0;while((n=i.read(b))!=-1){total+=n;if(total>expected)throw new IOException("Part length mismatch");o.write(b,0,n);d.update(b,0,n);}if(total!=expected)throw new IOException("Part length mismatch");}}
 private static int le(RandomAccessFile f)throws Exception{return f.readUnsignedByte()|f.readUnsignedByte()<<8|f.readUnsignedByte()<<16|f.readUnsignedByte()<<24;}
 private static byte[] frame(byte[] b,int mode,int expected)throws Exception{if(mode==0){if(b.length!=expected)throw new IOException("Bad literal frame");return b;}if(mode!=1&&mode!=20)throw new IOException("Unknown frame mode");ByteArrayOutputStream o=new ByteArrayOutputStream(expected);try(BrotliInputStream in=new BrotliInputStream(new ByteArrayInputStream(b))){byte[] x=new byte[32768];int n;while((n=in.read(x))!=-1){if(o.size()+n>expected)throw new IOException("Frame overflow");o.write(x,0,n);}}byte[] raw=o.toByteArray();if(raw.length!=expected)throw new IOException("Frame size mismatch");if(mode==1)return raw;byte[] out=new byte[expected];int end=expected/20*20,src=0;for(int lane=0;lane<20;lane++){int v=0;for(int dst=lane;dst<end;dst+=20){v=(v+(raw[src++]&255))&255;out[dst]=(byte)v;}}System.arraycopy(raw,end,out,end,expected-end);return out;}
 private static void expand(File f,long count,OutputStream out,MessageDigest d)throws Exception{try(RandomAccessFile in=new RandomAccessFile(f,"r")){long left=count;while(left>0){int expected=(int)Math.min(4L*1024*1024,left),mode=in.read(),len=le(in);if(len<1||len>expected)throw new IOException("Invalid frame");byte[] b=new byte[len];in.readFully(b);byte[] x=frame(b,mode,expected);out.write(x);d.update(x);left-=expected;}if(in.getFilePointer()!=in.length())throw new IOException("Part trailing data");}}
 private static void extract(Context context,File a,DocumentFile root,GraphicsPackCatalog.Match p,ProgressListener listener)throws Exception{
  try(RandomAccessFile in=new RandomAccessFile(a,"r")){
   byte[] h=new byte[12];in.readFully(h);String magic=new String(h,0,8,StandardCharsets.US_ASCII);
   if(!magic.equals("PRSMN001")&&!magic.equals("SDREAM02"))throw new IOException("Invalid archive magic");
   long n=(h[8]&255L)|(h[9]&255L)<<8|(h[10]&255L)<<16|(h[11]&255L)<<24;
   if(n<1||n>8L*1024*1024||n>in.length()-12)throw new IOException("Invalid archive index");
   byte[] bytes=new byte[(int)n];in.readFully(bytes);JSONObject idx=new JSONObject(new String(bytes,StandardCharsets.UTF_8));
   if(idx.getInt("version")!=1||!p.revision.equals(idx.getString("revision"))||!p.generation.equals(idx.getString("generation"))||!"base".equals(idx.getString("kind"))||!idx.isNull("base")||idx.getJSONArray("remove").length()!=0||idx.getJSONArray("replace").length()!=0)throw new SecurityException("Wrong ROM or archive generation");
   JSONArray files=idx.getJSONArray("files");if(files.length()<1||files.length()>32768)throw new IOException("Invalid file count");
   long[] sizes=new long[files.length()];for(int i=0;i<sizes.length;i++)sizes[i]=magic.equals("SDREAM02")?le(in):files.getJSONObject(i).getLong("bytes");
   long total=0;for(int i=0;i<files.length();i++){long size=files.getJSONObject(i).getLong("bytes");if(size<1||size>536870912L)throw new IOException("Invalid asset size");total+=size;if(total>17179869184L)throw new IOException("Pack too large");}
   long done=0;String prev="";
   Map<String,DocumentFile> directories=new HashMap<>();directories.put("",root);
   byte[] buffer=new byte[256*1024];
   for(int i=0;i<files.length();i++){
    JSONObject e=files.getJSONObject(i);String path=e.getString("path"),sha=e.getString("sha256");long logical=e.getLong("bytes"),stored=sizes[i];
    if(path.compareTo(prev)<=0||!safe(path)||!sha.matches("[0-9a-f]{64}")||logical<1||logical>536870912L||stored<1||stored>in.length()-in.getFilePointer()||(stored>logical&&!path.endsWith(".bin")))throw new IOException("Invalid file inventory");
    prev=path;String[] parts=path.split("/");StringBuilder parentKey=new StringBuilder();DocumentFile parent=root;
    for(int k=0;k<parts.length-1;k++){
     if(parentKey.length()>0)parentKey.append('/');
     parentKey.append(parts[k]);String key=parentKey.toString();DocumentFile cached=directories.get(key);
     if(cached==null){cached=parent.createDirectory(parts[k]);if(cached==null||!cached.isDirectory())throw new IOException("Cannot create asset folder: "+parts[k]);directories.put(key,cached);}
     parent=cached;
    }
    String fileName=parts[parts.length-1];String mime=fileName.endsWith(".png")?"image/png":fileName.endsWith(".json")?"application/json":"application/octet-stream";
    DocumentFile dest=parent.createFile(mime,fileName);if(dest==null)throw new IOException("Cannot create asset: "+path);
    MessageDigest d=MessageDigest.getInstance("SHA-256");
    OutputStream rawOut=context.getContentResolver().openOutputStream(dest.getUri(),"w");
    if(rawOut==null)throw new IOException("Cannot open asset output: "+path);
    try(BufferedOutputStream o=new BufferedOutputStream(rawOut,256*1024)){
     if(path.endsWith(".bin")&&stored<logical)compact(in,stored,logical,o,d);else raw(in,stored,logical,o,d);
    }
    if(!GraphicsPackCatalog.hex(d.digest()).equals(sha))throw new SecurityException("Asset checksum failed: "+path);
    done+=logical;if(listener!=null)listener.onProgress(done,total,"Extracting graphics… ("+(i+1)+"/"+files.length()+" files)");
   }
   if(in.getFilePointer()!=in.length())throw new IOException("Archive trailing data");
  }
 }
 private static void raw(RandomAccessFile in,long stored,long logical,OutputStream out,MessageDigest d)throws Exception{if(stored!=logical)throw new IOException("Invalid asset size");byte[] b=new byte[65536];long left=stored;while(left>0){int n=(int)Math.min(left,b.length);in.readFully(b,0,n);out.write(b,0,n);d.update(b,0,n);left-=n;}}
 private static void compact(RandomAccessFile in,long stored,long logical,OutputStream out,MessageDigest d)throws Exception{long start=in.getFilePointer();byte[] m=new byte[8];in.readFully(m);if(!"SDBLOCK1".equals(new String(m,StandardCharsets.US_ASCII))||le(in)!=logical)throw new IOException("Invalid compact asset");long done=0;while(done<logical){int expected=(int)Math.min(4L*1024*1024,logical-done),mode=in.read(),n=le(in);if(n<1||n>expected||in.getFilePointer()+n>start+stored)throw new IOException("Invalid compact frame");byte[] b=new byte[n];in.readFully(b);byte[] x=frame(b,mode,expected);out.write(x);d.update(x);done+=expected;}if(in.getFilePointer()!=start+stored)throw new IOException("Compact asset trailing data");}
 private static boolean safe(String p){if(p.length()>240||p.startsWith("/")||p.contains("..")||p.split("/",-1).length>8||!(p.endsWith(".bin")||p.endsWith(".png")||p.endsWith(".json")))return false;for(String x:p.split("/"))if(!x.matches("[A-Za-z0-9][A-Za-z0-9._-]{0,79}")||x.endsWith("."))return false;return true;}
 private static String generation(JSONArray a,String revision)throws Exception{if(a.length()==1)return a.getJSONObject(0).getString("sha256");TreeMap<String,JSONObject> m=new TreeMap<>();for(int i=0;i<a.length();i++){JSONObject e=a.getJSONObject(i);m.put(e.getString("path"),e);}StringBuilder b=new StringBuilder("{\"files\":{");int k=0;for(Map.Entry<String,JSONObject>x:m.entrySet()){if(k++>0)b.append(',');JSONObject e=x.getValue();b.append(JSONObject.quote(x.getKey())).append(":{\"bytes\":").append(e.getLong("bytes")).append(",\"sha256\":").append(JSONObject.quote(e.getString("sha256"))).append('}');}b.append("},\"revision\":").append(JSONObject.quote(revision)).append(",\"version\":1}");return GraphicsPackCatalog.hex(MessageDigest.getInstance("SHA-256").digest(b.toString().getBytes(StandardCharsets.UTF_8)));}
 static boolean installed(Context c,String revision,DocumentFile saveFolder){if(saveFolder==null||!saveFolder.isDirectory())return false;for(DocumentFile x:saveFolder.listFiles())if(x.isDirectory()&&x.getName()!=null&&x.getName().startsWith("Superdream-Emerald-"+revision+"-")&&x.findFile(".superdream-installed")!=null)return true;return false;}
 private static void delete(File f){if(f.isDirectory()){File[] a=f.listFiles();if(a!=null)for(File x:a)delete(x);}f.delete();}
 private GraphicsPackInstaller(){}
}