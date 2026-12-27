package app.reelcopy.mobile;

import android.content.ContentResolver;
import android.database.Cursor;
import android.media.ExifInterface;
import android.media.MediaMetadataRetriever;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.DocumentsContract;
import static android.provider.DocumentsContract.Document.*;
import java.io.*;
import java.text.SimpleDateFormat;
import java.util.*;
import static app.reelcopy.mobile.Media.*;

/** Only ever writes through child URIs of the user-selected target tree. */
final class Documents {
    private final ContentResolver resolver;
    private final Control control;
    private final byte[] buffer=new byte[1024*1024];
    private final Map<Uri,Map<String,Doc>> cache=new HashMap<>();
    private long lastTick;
    Documents(ContentResolver resolver,Control control){this.resolver=resolver;this.control=control;}
    interface Progress { void report(String phase,String name,int index,int total,double part,long bytes); }
    static Uri root(Uri tree) { return DocumentsContract.buildDocumentUriUsingTree(tree,DocumentsContract.getTreeDocumentId(tree)); }
    static String label(Uri tree) {
        String value=DocumentsContract.getTreeDocumentId(tree);
        String dir=value.substring(value.indexOf(':')+1);
        int colon=value.indexOf(':');
        if(colon<0)return value;
        String device=value.substring(0,colon);
        if(device.equalsIgnoreCase("primary"))return dir.isEmpty()?"本机":dir;
        return device+" / "+dir;
    }
    static String key(String s){ return s.toLowerCase(Locale.ROOT); }
    static final class Doc {
        final Uri uri; final String name; final boolean directory;
        final long size,modified;
        Doc(Uri u,String s,boolean d,long n,long t){uri=u;name=s;directory=d;size=n;modified=t;}
    }
    private static final String[] PROJECTION={COLUMN_DOCUMENT_ID,COLUMN_DISPLAY_NAME,COLUMN_MIME_TYPE,COLUMN_SIZE,COLUMN_LAST_MODIFIED};
    private Doc row(Cursor c,Uri parent) throws IOException {
        String id=c.getString(0),name=c.getString(1);
        if(id==null || name==null || name.contains("/") || name.equals("..") || name.equals(".") || name.isEmpty())
            throw new IOException("文件提供方返回了无效名称");
        return new Doc(DocumentsContract.buildDocumentUriUsingTree(parent,id),name,MIME_TYPE_DIR.equals(c.getString(2)),
            c.isNull(3)?-1:c.getLong(3),c.isNull(4)?0:c.getLong(4));
    }
    private Doc info(Uri uri) throws IOException {
        try(Cursor c=resolver.query(uri,PROJECTION,null,null,null)){
            if(c==null||!c.moveToFirst())throw new IOException("文件不可用，检查读卡器或授权");
            return row(c,uri);
        }
    }
    private List<Doc> children(Uri uri) throws IOException {
        List<Doc> docs=new ArrayList<>();
        Uri query=DocumentsContract.buildChildDocumentsUriUsingTree(uri,DocumentsContract.getDocumentId(uri));
        try(Cursor c=resolver.query(query,PROJECTION,null,null,null)){
            if(c==null)throw new IOException("无法读取目录");
            if(c.getExtras().getBoolean(DocumentsContract.EXTRA_LOADING,false))
                throw new IOException("目录仍在加载，请稍后重试");
            while(c.moveToNext()){control.check(); docs.add(row(c,uri));}
        }
        return docs;
    }
    private long shot(Doc d) {
        int type=kind(d.name);
        try {
            if(type==VIDEO) {
                MediaMetadataRetriever reader=new MediaMetadataRetriever();
                try(ParcelFileDescriptor f=resolver.openFileDescriptor(d.uri,"r")) {
                    if(f!=null){
                        reader.setDataSource(f.getFileDescriptor());
                        String raw=reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DATE);
                        if(raw!=null && raw.length()>=15) {
                            SimpleDateFormat fmt=new SimpleDateFormat("yyyyMMdd'T'HHmmss",Locale.US);
                            if(raw.endsWith("Z"))fmt.setTimeZone(TimeZone.getTimeZone("UTC"));
                            fmt.setLenient(false);
                            return fmt.parse(raw.substring(0,15)).getTime();
                        }
                    }
                } finally { reader.release(); }
            } else if(type==PHOTO||type==RAW) {
                try(InputStream stream=open(d.uri)) {
                    ExifInterface exif=new ExifInterface(stream);
                    String raw=exif.getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL);
                    if(raw==null)raw=exif.getAttribute(ExifInterface.TAG_DATETIME);
                    if(raw!=null) {
                        SimpleDateFormat fmt=new SimpleDateFormat("yyyy:MM:dd HH:mm:ss",Locale.US);
                        fmt.setLenient(false);
                        return fmt.parse(raw).getTime();
                    }
                }
            }
        }catch(Exception ignored){ /* Files without metadata retain their provider timestamp. */ }
        return d.modified;
    }
    final List<String> warnings=new ArrayList<>();
    List<Item> scan(Uri source, Progress progress) throws IOException {
        List<Item> items=new ArrayList<>();
        Set<Uri> visited=new HashSet<>();
        ArrayDeque<Doc> pending=new ArrayDeque<>();
        pending.add(new Doc(root(source),"",true,0,0));
        while(!pending.isEmpty()) {
            control.check();
            Doc folder=pending.removeFirst();
            if(!visited.add(folder.uri))continue;
            List<Doc> children;
            try {children=children(folder.uri);}
            catch(Stopped e){throw e;}
            catch(IOException|SecurityException e){
                if(folder.name.isEmpty())throw e;
                warnings.add(folder.name+"   无法读取");continue;
            }
            for(Doc d:children) {
                control.check();
                if(d.name.startsWith(".")||d.name.startsWith("ReelCopy-incomplete-"))continue;
                if(d.directory){
                    String name=safe(d.name);
                    if(name.isEmpty()){warnings.add(d.name+"   名称无效");continue;}
                    pending.add(new Doc(d.uri,folder.name.isEmpty()?name:folder.name+"/"+name,true,0,0));
                }else if(kind(d.name)>=0){
                    if(d.size==0){warnings.add(d.name+"   空文件");continue;}
                    items.add(new Item(d.uri.toString(),d.name,folder.name,d.size,d.modified,shot(d)));
                    if(items.size()%10==0)progress.report("正在扫描",d.name,items.size(),0,0,0);
                }
            }
        }
        alignSidecars(items);
        return items;
    }
    private Map<String,Doc> index(Uri folder) throws IOException {
        if(!cache.containsKey(folder)) {
            Map<String,Doc> map=new HashMap<>();
            for(Doc d:children(folder))map.put(key(d.name),d);
            cache.put(folder,map);
        }
        return cache.get(folder);
    }
    private Uri folder(Uri dest,String path) throws IOException {
        Uri current=dest;
        for(String name:path.split("/")) {
            if(name.isEmpty())continue;
            if(name.equals(".")||name.equals("..")) throw new IOException("目录名称无效");
            Map<String,Doc> map=index(current);
            Doc entry=map.get(key(name));
            if(entry==null) {
                Uri created=DocumentsContract.createDocument(resolver,current,MIME_TYPE_DIR,name);
                if(created==null)throw new IOException("无法创建文件夹 "+name);
                entry=info(created);
                if(!key(entry.name).equals(key(name)))throw new IOException("新文件夹名称已变更，请重试");
                map.put(key(name),entry);
            }
            if(!entry.directory)throw new IOException("已有同名文件，无法创建目录 "+name);
            current=entry.uri;
        }
        return current;
    }
    private InputStream open(Uri uri)throws IOException {
        InputStream in=resolver.openInputStream(uri);
        if(in==null)throw new IOException("无法打开文件");
        return in;
    }
    private Digest digest(Uri uri,long size,Counter tick)throws IOException {
        try(InputStream in=open(uri)){return transfer(in,null,size,buffer,control,tick);}
    }

    private Counter readProgress(Progress progress, String phase, Item item, int index, int total,
                                 double start, double span, long size) {
        return n->{
            long now=android.os.SystemClock.elapsedRealtime();
            if(now-lastTick>120){
                lastTick=now;
                progress.report(phase,item.name,index,total,start+(size>0?span*n/size:0),n);
            }
        };
    }
    static final class Result {
        String name, path, hash, error;
        boolean skipped;
    }
    private void ensureUnchanged(Item item) throws IOException {
        Doc current=info(Uri.parse(item.uri));
        if(current.size!=item.size || current.modified!=item.modified)
            throw new IOException("源文件已变化，请重新扫描");
    }

    Result copy(Item item, Uri target, Settings opts, int i,int total,Progress progress) throws IOException {
        control.check();
        ensureUnchanged(item);
        String path=opts.folder(item);
        Uri parent=folder(root(target),path);
        Map<String,Doc> map=index(parent);
        Result result=new Result(); result.name=item.name;
        String wanted=opts.name(item), name=wanted;
        Uri from=Uri.parse(item.uri);
        Digest known=null;
        int suffix=1;
        while(map.containsKey(key(name))) {
            control.check();
            Doc old=map.get(key(name));
            if(!old.directory && (old.size<0||item.size<0||old.size==item.size)) {
                progress.report("检查已有副本",item.name,i,total,0,0);
                if(known==null)known=digest(from,item.size,readProgress(progress,"核对来源",item,i,total,0,.45,item.size));
                Digest saved=digest(old.uri,old.size,readProgress(progress,"检查已有副本",item,i,total,.45,.54,known.length));
                if(known.matches(saved)) {
                    ensureUnchanged(item);
                    result.path=path+old.name; result.hash=saved.hash; result.skipped=true;
                    return result;
                }
            }
            name=numbered(wanted,++suffix);
        }
        String temp="ReelCopy-incomplete-"+UUID.randomUUID()+".partial";
        Uri partial=DocumentsContract.createDocument(resolver,parent,"application/octet-stream",temp);
        if(partial==null)throw new IOException("目标不支持创建文件");
        boolean owned=false,renamed=false;
        try {
            Doc fresh=info(partial);
            if(!fresh.name.startsWith(temp)||fresh.directory||fresh.size>0||partial.equals(from))
                throw new IOException("目标不支持创建独立的临时文件");
            owned=true;
            progress.report("正在拷贝",item.name,i,total,0,0);
            Digest source;
            try(InputStream in=open(from);OutputStream out=resolver.openOutputStream(partial,"w")){
                if(out==null)throw new IOException("无法写入目标");
                source=transfer(in,out,item.size,buffer,control,n->{
                    long now=android.os.SystemClock.elapsedRealtime();
                    if(now-lastTick>120){lastTick=now;
                        progress.report("正在拷贝",item.name,i,total,item.size>0?n*.66/item.size:0,n);}
                });
            }
            progress.report("校验副本",item.name,i,total,.66,source.length);
            Digest saved=digest(partial,source.length,n->{
                long now=android.os.SystemClock.elapsedRealtime();
                if(now-lastTick>120){lastTick=now;
                    progress.report("校验副本",item.name,i,total,.66+.24*n/source.length,n);}
            });
            if(!source.matches(saved))throw new IOException("校验失败，未保存正式副本");
            if(opts.strict){
                progress.report("复核来源",item.name,i,total,.90,source.length);
                if(!source.matches(digest(from,source.length,readProgress(progress,"复核来源",item,i,total,.9,.1,source.length))))throw new IOException("两次读取来源不一致");
            }
            ensureUnchanged(item);
            control.check();
            // Provider-side rename is required. Never fall back to opening the existing destination for write.
            Uri completed=DocumentsContract.renameDocument(resolver,partial,name);
            if(completed==null)throw new IOException("此位置不支持重命名，请改用本地或外接存储");
            renamed=true;
            Doc published=info(completed);
            if(published.directory || published.name.startsWith("ReelCopy-incomplete-") ||
                (published.size>=0 && published.size!=source.length)) throw new IOException("保存后的文件名或长度异常");
            map.put(key(published.name),published);
            result.path=path+published.name; result.hash=saved.hash;
            return result;
        } finally {
            if(owned && !renamed) {
                try {
                    if(info(partial).name.startsWith(temp)) DocumentsContract.deleteDocument(resolver,partial);
                }catch(Exception ignored) { /* The unique .partial never has the final media name. */ }
            }
        }
    }
}
